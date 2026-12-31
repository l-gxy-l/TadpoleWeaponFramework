#include "twf_aim_resolver_runtime.hpp"
#include "twf_aim_resolver_v1.h"

#include <LuaLibrary.hpp>
#include <DynamicOutput/Output.hpp>
#include <Unreal/UObjectGlobals.hpp>
#include <Unreal/UObject.hpp>
#include <Unreal/FWeakObjectPtr.hpp>
#include <Unreal/AActor.hpp>
#include <Unreal/World.hpp>
#include <Unreal/CoreUObject/UObject/Class.hpp>
#include <Unreal/CoreUObject/UObject/UnrealType.hpp>
#include <Unreal/Hooks/Hooks.hpp>
#include <Unreal/Rotator.hpp>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cwctype>
#include <sstream>
#include <string>
#include <unordered_map>
#include <vector>

using namespace RC;
using namespace RC::Unreal;
using namespace RC::Unreal::Hook;

namespace
{
    constexpr const char* kLuaModName = "TadpoleWeaponFramework";
    constexpr double kPi = 3.14159265358979323846;
    constexpr float kFullRefreshSeconds = 0.100f;
    constexpr float kPublishSeconds = 0.066f;
    constexpr double kBroadPhasePaddingCm = 500.0;
    constexpr size_t kMaxCandidateRefreshPerTick = 24;
    constexpr uint64_t kVisibilityCacheMicroseconds = 66000ull;

    struct Vec3
    {
        double x{}, y{}, z{};
    };
    struct Axes
    {
        Vec3 forward{}, right{}, up{};
    };
    struct RawArray
    {
        void* data{};
        int32_t num{};
        int32_t max{};
    };

    auto add(const Vec3& a, const Vec3& b) -> Vec3 { return {a.x + b.x, a.y + b.y, a.z + b.z}; }
    auto sub(const Vec3& a, const Vec3& b) -> Vec3 { return {a.x - b.x, a.y - b.y, a.z - b.z}; }
    auto mul(const Vec3& a, double s) -> Vec3 { return {a.x * s, a.y * s, a.z * s}; }
    auto dot(const Vec3& a, const Vec3& b) -> double { return a.x * b.x + a.y * b.y + a.z * b.z; }
    auto length(const Vec3& a) -> double { return std::sqrt(dot(a, a)); }
    auto normalize(const Vec3& a) -> Vec3
    {
        const double l = length(a);
        return l > 1e-9 ? mul(a, 1.0 / l) : Vec3{};
    }
    auto finite(const Vec3& a) -> bool { return std::isfinite(a.x) && std::isfinite(a.y) && std::isfinite(a.z); }
    auto to_vec(FVector v) -> Vec3 { return {v.GetX(), v.GetY(), v.GetZ()}; }
    auto monotonic_us() -> uint64_t
    {
        return static_cast<uint64_t>(std::chrono::duration_cast<std::chrono::microseconds>(
            std::chrono::steady_clock::now().time_since_epoch()).count());
    }

    // Matches Launch.basis(FRotator) in the Lua launch layer.
    auto rotation_axes(double pitch_degrees, double yaw_degrees, double roll_degrees) -> Axes
    {
        const double pitch = pitch_degrees * kPi / 180.0;
        const double yaw = yaw_degrees * kPi / 180.0;
        const double roll = roll_degrees * kPi / 180.0;
        const double cp = std::cos(pitch), sp = std::sin(pitch);
        const double cy = std::cos(yaw), sy = std::sin(yaw);
        const double cr = std::cos(roll), sr = std::sin(roll);
        return {
            {cp * cy, cp * sy, sp},
            {sr * sp * cy - cr * sy, sr * sp * sy + cr * cy, -sr * cp},
            {-(cr * sp * cy + sr * sy), cy * sr - cr * sp * sy, cr * cp},
        };
    }

    auto cone_intersects_sphere(const Vec3& forward, const Vec3& offset, double radius, double half_angle, double max_distance) -> bool
    {
        const auto f = normalize(forward);
        radius = std::max(0.0, radius);
        const double axial = dot(offset, f);
        const double distance = length(offset);
        if (axial <= radius || axial - radius > max_distance) return false;
        if (distance <= radius) return true;
        const double angle = std::acos(std::clamp(axial / distance, -1.0, 1.0));
        const double silhouette = std::asin(std::min(1.0, radius / distance));
        return angle <= half_angle + silhouette;
    }

    auto read_numeric(FProperty* property, const void* address) -> double
    {
        if (!property || !address) return 0.0;
        if (CastField<FFloatProperty>(property)) return *reinterpret_cast<const float*>(address);
        if (CastField<FDoubleProperty>(property)) return *reinterpret_cast<const double*>(address);
        if (CastField<FIntProperty>(property)) return static_cast<double>(*reinterpret_cast<const int32_t*>(address));
        if (CastField<FInt64Property>(property)) return static_cast<double>(*reinterpret_cast<const int64_t*>(address));
        if (CastField<FUInt64Property>(property)) return static_cast<double>(*reinterpret_cast<const uint64_t*>(address));
        if (CastField<FUInt32Property>(property)) return static_cast<double>(*reinterpret_cast<const uint32_t*>(address));
        if (CastField<FByteProperty>(property)) return static_cast<double>(*reinterpret_cast<const uint8_t*>(address));
        return 0.0;
    }

    // Buffers are sized from UFunction::ParmsSize and addressed using the live
    // FProperty offsets of the installed game build, avoiding guessed layouts.
    class ReflectedCall
    {
    public:
        UObject* target{};
        UFunction* function{};
        std::vector<uint8_t> parms;

        ReflectedCall(UObject* in_target, const TCHAR* name) : target(in_target)
        {
            if (target) function = target->GetFunctionByNameInChain(name);
            if (function) parms.assign(std::max<size_t>(16, function->GetParmsSize()), 0);
        }

        explicit ReflectedCall(UFunction* in_function) : function(in_function)
        {
            if (function) parms.assign(std::max<size_t>(16, function->GetParmsSize()), 0);
        }

        auto valid() const -> bool { return function && !parms.empty(); }
        auto property(const TCHAR* name) const -> FProperty*
        {
            return valid() ? function->GetPropertyByNameInChain(name) : nullptr;
        }
        auto address(const TCHAR* name) -> void*
        {
            auto* p = property(name);
            return p ? p->ContainerPtrToValuePtr<void>(parms.data()) : nullptr;
        }
        auto set_object(const TCHAR* name, UObject* value) -> bool
        {
            auto* p = property(name);
            auto* ptr = address(name);
            if (!p || !ptr || !CastField<FObjectPropertyBase>(p)) return false;
            *reinterpret_cast<UObject**>(ptr) = value;
            return true;
        }
        auto set_bool(const TCHAR* name, bool value) -> bool
        {
            auto* p = CastField<FBoolProperty>(property(name));
            if (!p) return false;
            p->SetPropertyValueInContainer(parms.data(), value);
            return true;
        }
        auto set_byte(const TCHAR* name, uint8_t value) -> bool
        {
            auto* ptr = address(name);
            if (!ptr) return false;
            *reinterpret_cast<uint8_t*>(ptr) = value;
            return true;
        }
        auto set_float(const TCHAR* name, float value) -> bool
        {
            auto* ptr = address(name);
            if (!ptr) return false;
            *reinterpret_cast<float*>(ptr) = value;
            return true;
        }
        auto set_vec(const TCHAR* name, const Vec3& value) -> bool
        {
            auto* ptr = address(name);
            if (!ptr) return false;
            auto* d = reinterpret_cast<double*>(ptr);
            d[0] = value.x; d[1] = value.y; d[2] = value.z;
            return true;
        }
        auto set_linear_color(const TCHAR* name, float r, float g, float b, float a) -> bool
        {
            auto* ptr = address(name);
            if (!ptr) return false;
            auto* f = reinterpret_cast<float*>(ptr);
            f[0] = r; f[1] = g; f[2] = b; f[3] = a;
            return true;
        }
        auto set_raw_array(const TCHAR* name, void* data, int32_t count) -> bool
        {
            auto* ptr = address(name);
            if (!ptr) return false;
            auto* array = reinterpret_cast<RawArray*>(ptr);
            array->data = data; array->num = count; array->max = count;
            return true;
        }
        auto run() -> bool
        {
            if (!valid() || !target) return false;
            target->ProcessEvent(function, parms.data());
            return true;
        }
        auto read_vec(const TCHAR* name) const -> Vec3
        {
            auto* p = property(name);
            if (!p) return {};
            auto* ptr = p->ContainerPtrToValuePtr<void>(const_cast<uint8_t*>(parms.data()));
            if (!ptr) return {};
            const auto* d = reinterpret_cast<const double*>(ptr);
            return {d[0], d[1], d[2]};
        }
        auto read_bool(const TCHAR* name) const -> bool
        {
            auto* p = CastField<FBoolProperty>(property(name));
            return p ? p->GetPropertyValueInContainer(parms.data()) : false;
        }
        auto read_object(const TCHAR* name) const -> UObject*
        {
            auto* p = property(name);
            auto* ptr = p ? p->ContainerPtrToValuePtr<void>(const_cast<uint8_t*>(parms.data())) : nullptr;
            return ptr ? *reinterpret_cast<UObject**>(ptr) : nullptr;
        }
        auto return_property() const -> FProperty*
        {
            return valid() ? function->GetReturnProperty() : nullptr;
        }
        auto return_address() const -> void*
        {
            auto* p = return_property();
            return p ? p->ContainerPtrToValuePtr<void>(const_cast<uint8_t*>(parms.data())) : nullptr;
        }
        auto return_number() const -> double
        {
            return read_numeric(return_property(), return_address());
        }
        auto return_bool() const -> bool
        {
            auto* p = CastField<FBoolProperty>(return_property());
            return p ? p->GetPropertyValueInContainer(parms.data()) : false;
        }
        auto return_vec() const -> Vec3
        {
            auto* ptr = return_address();
            if (!ptr) return {};
            const auto* d = reinterpret_cast<const double*>(ptr);
            return {d[0], d[1], d[2]};
        }
        auto return_object() const -> UObject*
        {
            auto* ptr = return_address();
            return ptr ? *reinterpret_cast<UObject**>(ptr) : nullptr;
        }
    };

    auto object_property(UObject* object, const TCHAR* name, FObjectPropertyBase** out_property = nullptr) -> UObject*
    {
        if (out_property) *out_property = nullptr;
        if (!object) return nullptr;
        auto* property = CastField<FObjectPropertyBase>(object->GetPropertyByNameInChain(name));
        if (!property) return nullptr;
        if (out_property) *out_property = property;
        auto* address = property->ContainerPtrToValuePtr<void>(object);
        return address ? *reinterpret_cast<UObject**>(address) : nullptr;
    }

    auto lower_name(UObject* object) -> std::wstring
    {
        if (!object) return {};
        std::wstring name = object->GetName();
        for (auto& ch : name) ch = static_cast<wchar_t>(std::towlower(ch));
        return name;
    }

    struct Candidate
    {
        FWeakObjectPtr actor;
        uint64_t token{};
        FObjectPropertyBase* health_property{};
        UFunction* is_alive_function{};
        UFunction* max_health_function{};
        bool health_lookup_done{};
        bool max_health_resolved{};
        double max_health{};
        // Bounds are expensive reflected calls and refresh at 10 Hz. Between
        // refreshes the actor's cheap location delta moves this cached center,
        // while selection/visibility still runs on every GameThread tick.
        Vec3 bounds_center{};
        Vec3 bounds_actor_location{};
        double radius{};
        bool bounds_cached{};
        bool alive{true};
        Vec3 velocity{};
        uint64_t velocity_epoch{};
        bool sampled{};
        FBoolProperty* is_alive_return{};
        bool last_visible{};
        uint64_t visibility_valid_until_us{};
    };

    struct AimSlot
    {
        int32_t index{};
        std::wstring key;
        double forward{};
        double right{};
        double up{};
        double yaw_degrees{};
        double pitch_degrees{};
        double cone_degrees{45.0};
    };

    struct Published
    {
        uint32_t status{TWF_AIM_NO_TARGET};
        uint64_t target{};
        uint32_t rank{};
        Vec3 direction{}, center{}, velocity{};
        double radius{}, max_health{};
        bool valid{};
    };

    struct BoundsCallCache
    {
        UObject* kismet{};
        UFunction* function{};
        std::vector<uint8_t> parms;
        int32_t actor_offset{ -1 };
        int32_t origin_offset{ -1 };
        int32_t extent_offset{ -1 };
    };

    struct TraceCallCache
    {
        enum class HitBinding : uint8_t { None, WeakTop, StrongTop, NestedWeak, NestedStrong };
        UObject* kismet{};
        UFunction* function{};
        std::vector<uint8_t> parms;
        int32_t world_offset{ -1 };
        int32_t start_offset{ -1 };
        int32_t end_offset{ -1 };
        int32_t channel_offset{ -1 };
        FBoolProperty* trace_complex_property{};
        int32_t actors_offset{ -1 };
        int32_t debug_offset{ -1 };
        FBoolProperty* ignore_self_property{};
        int32_t color_offset{ -1 };
        int32_t hit_color_offset{ -1 };
        int32_t draw_time_offset{ -1 };
        FStructProperty* out_hit_property{};
        FBoolProperty* return_bool_property{};
        HitBinding hit_binding{ HitBinding::None };
        int32_t hit_outer_offset{ -1 };
        int32_t hit_inner_offset{ -1 };
    };

    struct FastCandidate
    {
        AActor* actor{};
        Candidate* source{};
        uint64_t token{};
        Vec3 center{};
        double radius{};
        double distance{};
        double angle{};
        double max_health{ -1.0 };
        bool visible{};
    };
}

class TwfAimResolverRuntimeImpl
{
    FWeakObjectPtr m_player_controller;
    FWeakObjectPtr m_tadpole;
    UObject* m_kismet{};
    UClass* m_creature_classes[4]{};
    bool m_enabled{};
    bool m_context_valid{};
    double m_reticle_half_angle_radians{1.0 * kPi / 180.0};
    double m_max_distance_cm{12000.0};
    float m_publish_accumulator{};
    uint64_t m_publish_epoch{};
    bool m_initial_refresh_needed{true};
    size_t m_refresh_cursor{};
    std::vector<Candidate> m_candidates;
    std::vector<AimSlot> m_slots;
    std::vector<Published> m_published;
    std::vector<UObject*> m_ignore;
    std::vector<FastCandidate> m_fast_candidates;
    uint32_t m_dispatches{};
    uint64_t m_last_refresh_candidates{};
    uint64_t m_last_refresh_visible{};
    bool m_lua_dispatch_warned{};
    uint64_t m_refreshs{};
    bool m_camera_failure_logged{};
    bool m_pose_failure_logged{};
    bool m_kismet_failure_logged{};
    std::wstring m_last_blocked_hint;
    BoundsCallCache m_bounds_cache;
    TraceCallCache m_trace_cache;
    std::vector<uint8_t> m_is_alive_parms;
    std::unordered_map<UClass*, UFunction*> m_owner_functions;
    uint64_t m_metrics_started_us{};
    uint64_t m_metrics_ticks{};
    uint64_t m_metrics_candidates_refreshed{};
    uint64_t m_metrics_fast_visits{};
    uint64_t m_metrics_broad_skips{};
    uint64_t m_metrics_traces{};
    uint64_t m_metrics_changed_slots{};
    double m_metrics_total_us{};
    double m_metrics_max_tick_us{};
    double m_metrics_max_camera_us{};
    double m_metrics_max_candidate_us{};
    double m_metrics_max_fast_us{};
    double m_metrics_max_slot_us{};
    double m_metrics_max_publish_us{};
    double m_metrics_camera_us{};
    double m_metrics_candidate_us{};
    double m_metrics_fast_us{};
    double m_metrics_slot_us{};
    double m_metrics_publish_us{};

    auto resolve_creature_classes() -> bool
    {
        if (m_creature_classes[0] && m_creature_classes[1] && m_creature_classes[2] && m_creature_classes[3]) return true;
        static const TCHAR* paths[] = {
            STR("/Script/UWEAI.UWEAIPawn"), STR("/Script/UWEAI.UWEAICharacter"),
            STR("/Script/UWEAI.UWEAISmallFish"), STR("/Script/UWEAI.UWEAILargeFish"),
        };
        for (int i = 0; i < 4; ++i)
        {
            m_creature_classes[i] = UObjectGlobals::StaticFindObject<UClass*>(nullptr, nullptr, paths[i]);
        }
        return m_creature_classes[0] || m_creature_classes[1] || m_creature_classes[2] || m_creature_classes[3];
    }

    auto is_creature(UObject* object) const -> bool
    {
        if (!object) return false;
        auto* cls = object->GetClassPrivate();
        if (!cls) return false;
        for (auto* base : m_creature_classes)
        {
            if (base && cls->IsChildOf(base)) return true;
        }
        return false;
    }

    auto remember_actor(UObject* object) -> void
    {
        if (!object || !is_creature(object)) return;
        if (!static_cast<AActor*>(object)->GetWorld()) return;
        for (const auto& existing : m_candidates)
        {
            if (existing.actor.Get() == object) return;
        }
        if (m_candidates.size() >= 512) return;
        Candidate candidate;
        candidate.actor = object;
        candidate.token = static_cast<uint64_t>(reinterpret_cast<uintptr_t>(object));
        m_candidates.push_back(candidate);
    }

    auto scan_existing() -> void
    {
        if (!resolve_creature_classes()) return;
        // FindAllOf by each loaded short class name, as the proven Lua path did.
        // This runs only when AutoAim is switched on, never on the poll tick.
        for (const TCHAR* name : { STR("UWEAIPawn"), STR("UWEAICharacter"), STR("UWEAISmallFish"), STR("UWEAILargeFish") })
        {
            std::vector<UObject*> found;
            UObjectGlobals::FindAllOf(name, found);
            for (auto* object : found) remember_actor(object);
        }
        Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native AimResolver candidate cache populated: {}\n"), m_candidates.size());
    }

    auto kismet() -> UObject*
    {
        if (!m_kismet) m_kismet = UObjectGlobals::StaticFindObject<UObject*>(nullptr, nullptr, STR("/Script/Engine.Default__KismetSystemLibrary"));
        if (!m_kismet && !m_kismet_failure_logged)
        {
            m_kismet_failure_logged = true;
            Output::send<LogLevel::Warning>(STR("[TadpoleWeaponFramework] native AimResolver could not resolve Default__KismetSystemLibrary\n"));
        }
        return m_kismet;
    }

    auto read_camera(UObject* pc, Vec3& origin, Vec3& forward) -> bool
    {
        auto* manager = object_property(pc, STR("PlayerCameraManager"));
        if (!manager) return false;
        ReflectedCall location(manager, STR("GetCameraLocation"));
        ReflectedCall rotation(manager, STR("GetCameraRotation"));
        if (!location.valid() || !rotation.valid() || !location.run() || !rotation.run()) return false;
        origin = location.return_vec();
        auto* ptr = rotation.return_address();
        if (!ptr) return false;
        const auto* d = reinterpret_cast<const double*>(ptr);
        // FRotator storage is Pitch, Yaw, Roll.
        forward = rotation_axes(d[0], d[1], d[2]).forward;
        return finite(origin) && finite(forward) && length(forward) > 0.5;
    }

    auto read_tadpole_pose(AActor* tadpole, Vec3& location, Axes& axes) -> bool
    {
        if (!tadpole) return false;
        location = to_vec(tadpole->K2_GetActorLocation());
        const FRotator rotation = tadpole->K2_GetActorRotation();
        axes = rotation_axes(rotation.GetPitch(), rotation.GetYaw(), rotation.GetRoll());
        return finite(location) && finite(axes.forward) && length(axes.forward) > 0.5;
    }

    auto read_velocity(AActor* actor) -> Vec3
    {
        ReflectedCall call(actor, STR("GetVelocity"));
        Vec3 value{};
        if (call.valid() && call.run()) value = call.return_vec();
        if (finite(value) && length(value) > 1e-4) return value;
        if (auto* movement = object_property(actor, STR("MovementComponent")))
        {
            ReflectedCall movement_call(movement, STR("GetVelocity"));
            if (movement_call.valid() && movement_call.run())
            {
                const auto fallback = movement_call.return_vec();
                if (finite(fallback)) return fallback;
            }
        }
        return finite(value) ? value : Vec3{};
    }

    auto read_bounds(AActor* actor, Vec3& center, double& radius) -> bool
    {
        auto* ks = kismet();
        if (!ks) return false;
        auto& cache = m_bounds_cache;
        if (cache.kismet != ks || !cache.function)
        {
            cache = BoundsCallCache{};
            cache.kismet = ks;
            cache.function = ks->GetFunctionByNameInChain(STR("GetActorBounds"));
            if (!cache.function) return false;
            cache.parms.assign(std::max<size_t>(16, cache.function->GetParmsSize()), 0);
            auto* actor_prop = cache.function->GetPropertyByNameInChain(STR("Actor"));
            auto* origin_prop = cache.function->GetPropertyByNameInChain(STR("Origin"));
            auto* extent_prop = cache.function->GetPropertyByNameInChain(STR("BoxExtent"));
            if (!actor_prop || !origin_prop || !extent_prop) { cache.function = nullptr; return false; }
            cache.actor_offset = actor_prop->GetOffset_Internal();
            cache.origin_offset = origin_prop->GetOffset_Internal();
            cache.extent_offset = extent_prop->GetOffset_Internal();
        }
        std::fill(cache.parms.begin(), cache.parms.end(), 0);
        *reinterpret_cast<UObject**>(cache.parms.data() + cache.actor_offset) = actor;
        ks->ProcessEvent(cache.function, cache.parms.data());
        const auto* origin_data = reinterpret_cast<const double*>(cache.parms.data() + cache.origin_offset);
        const auto* extent_data = reinterpret_cast<const double*>(cache.parms.data() + cache.extent_offset);
        center = {origin_data[0], origin_data[1], origin_data[2]};
        const Vec3 extent{extent_data[0], extent_data[1], extent_data[2]};
        if (!finite(center) || !finite(extent)) return false;
        radius = std::max({std::fabs(extent.x), std::fabs(extent.y), std::fabs(extent.z)});
        if (!std::isfinite(radius) || radius <= 1.0) radius = 0.0;
        return true;
    }

    auto refresh_health(AActor* actor, Candidate& candidate, bool& alive) -> void
    {
        alive = true;
        if (!candidate.health_lookup_done)
        {
            candidate.health_lookup_done = true;
            UObject* health = object_property(actor, STR("HealthComponent"), &candidate.health_property);
            (void)health;
        }
        if (!candidate.health_property) return;
        auto* address = candidate.health_property->ContainerPtrToValuePtr<void>(actor);
        auto* health = address ? *reinterpret_cast<UObject**>(address) : nullptr;
        if (!health) return;
        if (!candidate.is_alive_function)
        {
            candidate.is_alive_function = health->GetFunctionByNameInChain(STR("IsAlive"));
            if (candidate.is_alive_function)
                candidate.is_alive_return = CastField<FBoolProperty>(candidate.is_alive_function->GetReturnProperty());
        }
        if (candidate.is_alive_function)
        {
            const size_t bytes = std::max<size_t>(16, candidate.is_alive_function->GetParmsSize());
            m_is_alive_parms.assign(bytes, 0);
            health->ProcessEvent(candidate.is_alive_function, m_is_alive_parms.data());
            if (candidate.is_alive_return)
                alive = candidate.is_alive_return->GetPropertyValueInContainer(m_is_alive_parms.data());
        }
        if (!candidate.max_health_resolved)
        {
            candidate.max_health_resolved = true;
            if (!candidate.max_health_function) candidate.max_health_function = health->GetFunctionByNameInChain(STR("GetMaxHealth"));
            if (candidate.max_health_function)
            {
                ReflectedCall max_health(candidate.max_health_function);
                max_health.target = health;
                if (max_health.run()) candidate.max_health = max_health.return_number();
            }
        }
    }

    auto rebuild_ignore(UObject* pc, AActor* tadpole) -> void
    {
        m_ignore.clear();
        auto add_unique = [&](UObject* object)
        {
            if (object && std::find(m_ignore.begin(), m_ignore.end(), object) == m_ignore.end()) m_ignore.push_back(object);
        };
        add_unique(tadpole);
        add_unique(object_property(pc, STR("Pawn")));
        for (const TCHAR* name : { STR("GetCurrentChassis"), STR("GetCurrentDeployedChassis") })
        {
            ReflectedCall call(tadpole, name);
            if (call.valid() && call.run()) add_unique(call.return_object());
        }
    }

    auto hit_actor_from_handle(UScriptStruct* handle_struct, uint8_t* handle_address) -> UObject*
    {
        if (!handle_struct || !handle_address) return nullptr;
#pragma warning(push)
#pragma warning(disable: 4996)
        for (auto* property : handle_struct->ForEachPropertyInChain())
        {
            if (property->GetName() != STR("ReferenceObject") && property->GetName() != STR("Actor")) continue;
            auto* address = handle_address + property->GetOffset_Internal();
            if (auto* weak = CastField<FWeakObjectProperty>(property))
            {
                (void)weak;
                return reinterpret_cast<FWeakObjectPtr*>(address)->Get();
            }
            if (CastField<FObjectPropertyBase>(property)) return *reinterpret_cast<UObject**>(address);
        }
#pragma warning(pop)
        return nullptr;
    }

    auto resolve_hit_actor(UScriptStruct* hit_struct, uint8_t* hit_address) -> UObject*
    {
        if (!hit_struct || !hit_address) return nullptr;
#pragma warning(push)
#pragma warning(disable: 4996)
        for (auto* property : hit_struct->ForEachPropertyInChain())
        {
            const auto name = property->GetName();
            auto* address = hit_address + property->GetOffset_Internal();
            if (auto* nested = CastField<FStructProperty>(property))
            {
                if (name == STR("HitObjectHandle") || name == STR("Actor"))
                {
                    if (auto* actor = hit_actor_from_handle(nested->GetStruct().Get(), address)) return actor;
                }
                continue;
            }
            if (name != STR("Actor") && name != STR("HitActor")) continue;
            if (CastField<FWeakObjectProperty>(property)) return reinterpret_cast<FWeakObjectPtr*>(address)->Get();
            if (CastField<FObjectPropertyBase>(property)) return *reinterpret_cast<UObject**>(address);
        }
#pragma warning(pop)
        return nullptr;
    }

    auto ensure_trace_cache(UObject* ks) -> bool
    {
        auto& c = m_trace_cache;
        if (c.kismet == ks && c.function && c.return_bool_property) return true;
        c = TraceCallCache{};
        c.kismet = ks;
        c.function = ks->GetFunctionByNameInChain(STR("LineTraceSingle"));
        if (!c.function) return false;
        c.parms.assign(std::max<size_t>(16, c.function->GetParmsSize()), 0);
        auto offset_of = [&](const TCHAR* name) -> int32_t
        {
            auto* p = c.function->GetPropertyByNameInChain(name);
            return p ? p->GetOffset_Internal() : -1;
        };
        c.world_offset = offset_of(STR("WorldContextObject"));
        c.start_offset = offset_of(STR("Start"));
        c.end_offset = offset_of(STR("End"));
        c.channel_offset = offset_of(STR("TraceChannel"));
        c.trace_complex_property = CastField<FBoolProperty>(c.function->GetPropertyByNameInChain(STR("bTraceComplex")));
        c.actors_offset = offset_of(STR("ActorsToIgnore"));
        c.debug_offset = offset_of(STR("DrawDebugType"));
        c.ignore_self_property = CastField<FBoolProperty>(c.function->GetPropertyByNameInChain(STR("bIgnoreSelf")));
        c.color_offset = offset_of(STR("TraceColor"));
        c.hit_color_offset = offset_of(STR("TraceHitColor"));
        c.draw_time_offset = offset_of(STR("DrawTime"));
        c.out_hit_property = CastField<FStructProperty>(c.function->GetPropertyByNameInChain(STR("OutHit")));
        c.return_bool_property = CastField<FBoolProperty>(c.function->GetReturnProperty());
        if (c.world_offset < 0 || c.start_offset < 0 || c.end_offset < 0 || c.actors_offset < 0
            || !c.out_hit_property || !c.return_bool_property)
        {
            c.function = nullptr;
            return false;
        }

        // Cache FHitResult's actor-reference layout once. This avoids walking
        // nested reflected structs/property chains for every visibility trace.
        auto* hit_struct = c.out_hit_property->GetStruct().Get();
#pragma warning(push)
#pragma warning(disable: 4996)
        for (auto* property : hit_struct->ForEachPropertyInChain())
        {
            const auto name = property->GetName();
            if (auto* nested = CastField<FStructProperty>(property))
            {
                if (name != STR("HitObjectHandle") && name != STR("Actor")) continue;
                auto* handle_struct = nested->GetStruct().Get();
                for (auto* inner : handle_struct->ForEachPropertyInChain())
                {
                    const auto inner_name = inner->GetName();
                    if (inner_name != STR("ReferenceObject") && inner_name != STR("Actor")) continue;
                    if (CastField<FWeakObjectProperty>(inner))
                    {
                        c.hit_binding = TraceCallCache::HitBinding::NestedWeak;
                        c.hit_outer_offset = property->GetOffset_Internal();
                        c.hit_inner_offset = inner->GetOffset_Internal();
                    }
                    else if (CastField<FObjectPropertyBase>(inner))
                    {
                        c.hit_binding = TraceCallCache::HitBinding::NestedStrong;
                        c.hit_outer_offset = property->GetOffset_Internal();
                        c.hit_inner_offset = inner->GetOffset_Internal();
                    }
                    if (c.hit_binding != TraceCallCache::HitBinding::None) break;
                }
                if (c.hit_binding != TraceCallCache::HitBinding::None) break;
            }
            if (name != STR("Actor") && name != STR("HitActor")) continue;
            if (CastField<FWeakObjectProperty>(property))
            {
                c.hit_binding = TraceCallCache::HitBinding::WeakTop;
                c.hit_inner_offset = property->GetOffset_Internal();
                break;
            }
            if (CastField<FObjectPropertyBase>(property))
            {
                c.hit_binding = TraceCallCache::HitBinding::StrongTop;
                c.hit_inner_offset = property->GetOffset_Internal();
                break;
            }
        }
#pragma warning(pop)
        return true;
    }

    auto cached_hit_object(uint8_t* hit_address) -> UObject*
    {
        const auto& c = m_trace_cache;
        if (!hit_address) return nullptr;
        switch (c.hit_binding)
        {
        case TraceCallCache::HitBinding::WeakTop:
            return reinterpret_cast<FWeakObjectPtr*>(hit_address + c.hit_inner_offset)->Get();
        case TraceCallCache::HitBinding::StrongTop:
            return *reinterpret_cast<UObject**>(hit_address + c.hit_inner_offset);
        case TraceCallCache::HitBinding::NestedWeak:
            return reinterpret_cast<FWeakObjectPtr*>(hit_address + c.hit_outer_offset + c.hit_inner_offset)->Get();
        case TraceCallCache::HitBinding::NestedStrong:
            return *reinterpret_cast<UObject**>(hit_address + c.hit_outer_offset + c.hit_inner_offset);
        default:
            return c.out_hit_property
                ? resolve_hit_actor(c.out_hit_property->GetStruct().Get(), hit_address)
                : nullptr;
        }
    }

    auto cached_owner(UObject* object) -> UObject*
    {
        if (!object) return nullptr;
        UClass* cls = object->GetClassPrivate();
        if (!cls) return nullptr;
        UFunction* function = nullptr;
        if (const auto found = m_owner_functions.find(cls); found != m_owner_functions.end())
        {
            function = found->second;
        }
        else
        {
            function = object->GetFunctionByNameInChain(STR("GetOwner"));
            m_owner_functions.emplace(cls, function);
        }
        if (!function) return nullptr;
        m_is_alive_parms.assign(std::max<size_t>(16, function->GetParmsSize()), 0);
        object->ProcessEvent(function, m_is_alive_parms.data());
        auto* return_prop = function->GetReturnProperty();
        if (!return_prop) return nullptr;
        return *reinterpret_cast<UObject**>(m_is_alive_parms.data() + return_prop->GetOffset_Internal());
    }

    auto trace_visible(AActor* target, const Vec3& start, const Vec3& end) -> bool
    {
        ++m_metrics_traces;
        auto* ks = kismet();
        if (!ks || !ensure_trace_cache(ks)) return false;
        auto& cache = m_trace_cache;
        std::fill(cache.parms.begin(), cache.parms.end(), 0);
        *reinterpret_cast<UObject**>(cache.parms.data() + cache.world_offset) = m_tadpole.Get();
        auto write_vec = [&](int32_t offset, const Vec3& v)
        {
            auto* d = reinterpret_cast<double*>(cache.parms.data() + offset);
            d[0] = v.x; d[1] = v.y; d[2] = v.z;
        };
        write_vec(cache.start_offset, start);
        write_vec(cache.end_offset, end);
        if (cache.channel_offset >= 0) cache.parms[cache.channel_offset] = 0;
        if (cache.trace_complex_property) cache.trace_complex_property->SetPropertyValueInContainer(cache.parms.data(), false);
        auto* actors = reinterpret_cast<RawArray*>(cache.parms.data() + cache.actors_offset);
        actors->data = m_ignore.empty() ? nullptr : m_ignore.data();
        actors->num = actors->max = static_cast<int32_t>(m_ignore.size());
        if (cache.debug_offset >= 0) cache.parms[cache.debug_offset] = 0;
        if (cache.ignore_self_property) cache.ignore_self_property->SetPropertyValueInContainer(cache.parms.data(), true);
        if (cache.color_offset >= 0)
        {
            auto* f = reinterpret_cast<float*>(cache.parms.data() + cache.color_offset);
            f[0] = 1.0f; f[1] = 0.0f; f[2] = 0.0f; f[3] = 1.0f;
        }
        if (cache.hit_color_offset >= 0)
        {
            auto* f = reinterpret_cast<float*>(cache.parms.data() + cache.hit_color_offset);
            f[0] = 0.0f; f[1] = 1.0f; f[2] = 0.0f; f[3] = 1.0f;
        }
        if (cache.draw_time_offset >= 0) *reinterpret_cast<float*>(cache.parms.data() + cache.draw_time_offset) = 0.0f;
        ks->ProcessEvent(cache.function, cache.parms.data());
        if (!cache.return_bool_property->GetPropertyValueInContainer(cache.parms.data())) return true;
        auto* address = cache.parms.data() + cache.out_hit_property->GetOffset_Internal();
        auto* hit_object = cached_hit_object(address);
        if (!hit_object)
        {
            if (m_last_blocked_hint != STR("(unresolved hit actor)"))
            {
                m_last_blocked_hint = STR("(unresolved hit actor)");
                Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native aim blocked by: unresolved visibility hit actor\n"));
            }
            return false;
        }
        // FHitResult may reference the hit primitive/component rather than its
        // Actor (in practice this surfaces as "skeletalmesh"). Normalize via
        // the reflected GetOwner() exactly like the old successful Lua path;
        // otherwise a creature's own mesh blocks visibility of that creature.
        UObject* hit_actor = hit_object;
        if (auto* owner = cached_owner(hit_object)) hit_actor = owner;
        if (hit_actor == target) return true;
        if (is_creature(hit_actor)) return true;
        for (auto* ignored : m_ignore) if (hit_actor == ignored) return true;
        // In-flight rounds have many unrelated visual class names (for example
        // Syn's carrier is "BP_SynCarrier_C" and contains no "projectile"
        // substring). They are transient effects, never terrain visibility
        // blockers. Detect the movement component instead of guessing names.
        if (object_property(hit_actor, STR("ProjectileMovement"))
            || object_property(hit_actor, STR("ProjectileMovementComponent")))
        {
            return true;
        }
        const auto name = lower_name(hit_actor);
        if (name.find(STR("projectile")) != std::wstring::npos || name.find(STR("sonicbubble")) != std::wstring::npos) return true;
        if (m_last_blocked_hint != name)
        {
            m_last_blocked_hint = name;
            Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native aim blocked by: {}\n"), name);
        }
        return false;
    }

    auto refresh_one_candidate(Candidate& candidate) -> void
    {
        auto* actor = static_cast<AActor*>(candidate.actor.Get());
        if (!actor || !is_creature(actor))
        {
            candidate.alive = false;
            candidate.sampled = true;
            candidate.radius = 0.0;
            return;
        }
        bool alive = true;
        refresh_health(actor, candidate, alive);
        candidate.alive = alive;
        candidate.sampled = true;
        if (!alive) return;
        const Vec3 actor_location = to_vec(actor->K2_GetActorLocation());
        Vec3 center{};
        double radius{};
        candidate.bounds_cached = read_bounds(actor, center, radius);
        if (!candidate.bounds_cached) center = actor_location;
        candidate.bounds_center = center;
        candidate.bounds_actor_location = actor_location;
        candidate.radius = radius;
        ++m_metrics_candidates_refreshed;
    }

    // Bounds/liveness are sampled once per ~100ms per candidate, but spread
    // across frames in proportion to frame delta instead of creating a 10 Hz
    // all-candidate spike on the GameThread.
    auto refresh_candidate_slice(float dt, bool initial) -> void
    {
        const size_t count = m_candidates.size();
        if (count == 0)
        {
            m_initial_refresh_needed = false;
            m_refresh_cursor = 0;
            return;
        }
        if (initial)
        {
            m_candidates.erase(std::remove_if(m_candidates.begin(), m_candidates.end(), [&](const Candidate& candidate)
            {
                auto* actor = static_cast<AActor*>(candidate.actor.Get());
                return !actor || !is_creature(actor);
            }), m_candidates.end());
            m_refresh_cursor = 0;
            m_initial_refresh_needed = false;
        }
        size_t budget = static_cast<size_t>(std::ceil(static_cast<double>(m_candidates.size()) * std::max(0.001f, dt) / kFullRefreshSeconds));
        budget = std::clamp<size_t>(budget, 1, std::min(m_candidates.size(), kMaxCandidateRefreshPerTick));
        for (size_t i = 0; i < budget; ++i)
        {
            if (m_candidates.empty()) break;
            m_refresh_cursor %= m_candidates.size();
            refresh_one_candidate(m_candidates[m_refresh_cursor]);
            m_refresh_cursor = (m_refresh_cursor + 1) % m_candidates.size();
        }
    }

    auto slot_reaches(const FastCandidate& candidate, const AimSlot& slot,
        const Vec3& tadpole_location, const Axes& axes) const -> bool
    {
        const Vec3 muzzle = add(tadpole_location, add(mul(axes.forward, slot.forward),
            add(mul(axes.right, slot.right), mul(axes.up, slot.up))));
        const Vec3 direction = normalize(sub(candidate.center, muzzle));
        if (length(direction) <= 0.5) return false;
        if (slot.yaw_degrees > 0.0 && slot.pitch_degrees > 0.0)
        {
            const double facing = dot(direction, axes.forward);
            if (facing <= 0.0) return false;
            const double right_dot = dot(direction, axes.right);
            const double yaw = std::atan2(right_dot, facing) * 180.0 / kPi;
            const double pitch = std::atan2(dot(direction, axes.up),
                std::sqrt(std::max(0.0, facing * facing + right_dot * right_dot))) * 180.0 / kPi;
            return std::fabs(yaw) <= slot.yaw_degrees + 1e-4 && std::fabs(pitch) <= slot.pitch_degrees + 1e-4;
        }
        const double cone = slot.cone_degrees * kPi / 180.0;
        return cone > 0.0 && std::acos(std::clamp(dot(direction, axes.forward), -1.0, 1.0)) <= cone + 1e-9;
    }

    auto submit_candidates(const Vec3& camera_origin, const Vec3& camera_forward,
        const Vec3& tadpole_location, const Axes& axes) -> void
    {
        TwfAimResolverClearV1();
        uint64_t alive_count = 0, visible_count = 0;
        m_fast_candidates.clear();
        m_candidates.erase(std::remove_if(m_candidates.begin(), m_candidates.end(), [](const Candidate& candidate)
        {
            return candidate.actor.Get() == nullptr;
        }), m_candidates.end());
        for (auto& candidate_entry : m_candidates)
        {
            auto* it = &candidate_entry;
            auto* actor = static_cast<AActor*>(it->actor.Get());
            if (!actor) continue;
            if (!it->alive)
            {
                continue;
            }
            ++alive_count;
            Vec3 actor_location{}, center{};
            double radius = it->radius;
            if (it->sampled)
            {
                const Vec3 cached_center = it->bounds_cached ? it->bounds_center : it->bounds_actor_location;
                const double broad_radius = radius + kBroadPhasePaddingCm;
                if (!cone_intersects_sphere(camera_forward, sub(cached_center, camera_origin), broad_radius,
                    m_reticle_half_angle_radians, m_max_distance_cm + kBroadPhasePaddingCm))
                {
                    ++m_metrics_broad_skips;
                    ++it;
                    continue;
                }
                actor_location = to_vec(actor->K2_GetActorLocation());
                center = it->bounds_cached ? add(actor_location, sub(it->bounds_center, it->bounds_actor_location)) : actor_location;
                // Advance the cached center for near-reticle candidates so the
                // broad phase stays warm between coarse health/bounds slices.
                it->bounds_center = center;
                it->bounds_actor_location = actor_location;
            }
            else
            {
                actor_location = to_vec(actor->K2_GetActorLocation());
                center = actor_location;
                radius = 0.0;
            }
            ++m_metrics_fast_visits;
            const Vec3 offset = sub(center, camera_origin);
            const double distance = length(offset);
            const double angle = distance > 1e-6 ? std::acos(std::clamp(dot(offset, normalize(camera_forward)) / distance, -1.0, 1.0)) : 0.0;
            const bool in_cone = distance > 1e-6 && cone_intersects_sphere(camera_forward, offset, radius, m_reticle_half_angle_radians, m_max_distance_cm);
            if (in_cone)
            {
                FastCandidate fast{};
                fast.actor = actor;
                fast.source = it;
                fast.token = it->token;
                fast.center = center;
                fast.radius = radius;
                fast.distance = distance;
                fast.angle = angle;
                fast.max_health = it->max_health_resolved && std::isfinite(it->max_health) ? it->max_health : -1.0;
                m_fast_candidates.push_back(fast);
            }
        }

        // Trace in the same priority order used by native resolution. A slot
        // stops paying for later traces once a higher-ranked visible candidate
        // is reachable. Remaining candidates stay visible=false and cannot win
        // over an already-visible higher-ranked candidate for that slot.
        std::sort(m_fast_candidates.begin(), m_fast_candidates.end(), [](const FastCandidate& a, const FastCandidate& b)
        {
            const bool a_size = a.radius > 0.0, b_size = b.radius > 0.0;
            if (a_size != b_size) return a_size;
            if (a_size && std::fabs(a.radius - b.radius) > 1e-7) return a.radius > b.radius;
            if (!a_size && std::fabs(a.max_health - b.max_health) > 1e-7) return a.max_health > b.max_health;
            if (std::fabs(a.angle - b.angle) > 1e-7) return a.angle < b.angle;
            if (std::fabs(a.distance - b.distance) > 1e-7) return a.distance < b.distance;
            return a.token < b.token;
        });
        const bool track_slots = !m_slots.empty() && m_slots.size() <= 64;
        uint64_t resolved_slots = 0;
        const uint64_t all_slots = track_slots && m_slots.size() == 64
            ? ~uint64_t{0} : (track_slots ? ((uint64_t{1} << m_slots.size()) - 1) : 0);
        const uint64_t now_us = monotonic_us();
        for (auto& candidate : m_fast_candidates)
        {
            if (!m_slots.empty() && (!track_slots || resolved_slots != all_slots))
            {
                const bool cached = candidate.source && candidate.source->visibility_valid_until_us > now_us;
                if (cached)
                {
                    candidate.visible = candidate.source->last_visible;
                }
                else
                {
                    candidate.visible = trace_visible(candidate.actor, camera_origin, candidate.center);
                    if (candidate.source)
                    {
                        candidate.source->last_visible = candidate.visible;
                        candidate.source->visibility_valid_until_us = now_us + kVisibilityCacheMicroseconds;
                    }
                }
                if (candidate.visible && track_slots)
                {
                    for (size_t i = 0; i < m_slots.size(); ++i)
                    {
                        if ((resolved_slots & (uint64_t{1} << i)) != 0) continue;
                        if (slot_reaches(candidate, m_slots[i], tadpole_location, axes))
                            resolved_slots |= (uint64_t{1} << i);
                    }
                }
            }
            if (candidate.visible) ++visible_count;
        }

        for (const auto& candidate : m_fast_candidates)
        {
            TwfAimCandidateV1 native{};
            native.struct_size = sizeof(native);
            native.flags = TWF_AIM_CAND_ALIVE | (candidate.radius > 0.0 ? TWF_AIM_CAND_SIZE_KNOWN : 0u)
                | (candidate.visible ? TWF_AIM_CAND_VISIBLE : 0u);
            native.target_token = candidate.token;
            native.center = {candidate.center.x, candidate.center.y, candidate.center.z};
            native.velocity = {};
            native.radius = candidate.radius;
            native.max_health = candidate.max_health;
            native.distance = candidate.distance;
            native.angle = candidate.angle;
            TwfAimResolverSubmitCandidateV1(&native);
        }
        m_last_refresh_candidates = alive_count;
        m_last_refresh_visible = visible_count;
    }

    auto velocity_for_token(uint64_t token, bool force_refresh) -> Vec3
    {
        for (auto& candidate : m_candidates)
        {
            if (candidate.token != token) continue;
            if (force_refresh || candidate.velocity_epoch != m_publish_epoch)
            {
                if (auto* actor = static_cast<AActor*>(candidate.actor.Get())) candidate.velocity = read_velocity(actor);
                candidate.velocity_epoch = m_publish_epoch;
            }
            return candidate.velocity;
        }
        return {};
    }

    auto append_double(std::string& out, double value) -> void
    {
        if (!std::isfinite(value)) value = 0.0;
        char buffer[64];
        std::snprintf(buffer, sizeof(buffer), "%.9g", value);
        out += buffer;
    }

    auto dispatch_batch(const std::vector<int32_t>& changed_indices) -> void
    {
        if (changed_indices.empty()) return;
        std::string script =
            "local f=rawget(_G,'TWFNativeAimBatch');"
            "if type(f)~='function' then print('[TadpoleWeaponFramework] native aim dispatch failed: TWFNativeAimBatch is '..type(f)); return false end;"
            "local ok,result=xpcall(f,debug.traceback,{";
        bool first = true;
        for (auto index : changed_indices)
        {
            if (index < 0 || static_cast<size_t>(index) >= m_published.size()) continue;
            const auto& p = m_published[index];
            if (!first) script += ',';
            first = false;
            char prefix[256];
            std::snprintf(prefix, sizeof(prefix), "{idx=%d,status=%u,target=%llu,rank=%u,dx=", index + 1,
                p.status, static_cast<unsigned long long>(p.target), p.rank);
            script += prefix;
            append_double(script, p.direction.x); script += ",dy="; append_double(script, p.direction.y); script += ",dz="; append_double(script, p.direction.z);
            script += ",cx="; append_double(script, p.center.x); script += ",cy="; append_double(script, p.center.y); script += ",cz="; append_double(script, p.center.z);
            script += ",vx="; append_double(script, p.velocity.x); script += ",vy="; append_double(script, p.velocity.y); script += ",vz="; append_double(script, p.velocity.z);
            script += ",radius="; append_double(script, p.radius); script += ",maxHealth="; append_double(script, p.max_health); script += '}';
        }
        script += "});if not ok then print('[TadpoleWeaponFramework] native aim callback failed: '..tostring(result)) end;return ok";
        char output[1024]{};
        const char* error = RC::LuaLibrary::execute_lua_in_mod(kLuaModName, script.c_str(), output);
        if (error && !m_lua_dispatch_warned)
        {
            m_lua_dispatch_warned = true;
            Output::send<LogLevel::Warning>(STR("[TadpoleWeaponFramework] native AimResolver Lua dispatch failed\n"));
        }
        else if (!error) ++m_dispatches;
    }

    auto same_state(const Published& a, const Published& b) const -> bool
    {
        if (a.status != b.status || a.target != b.target || a.rank != b.rank) return false;
        if (a.status == TWF_AIM_OK)
        {
            // Ignore sub-shot-resolution changes (about 0.03 degrees at long
            // range and a few centimetres of predicted target motion). Target
            // gain/loss is still published immediately outside this test.
            return length(sub(a.direction, b.direction)) <= 5e-4 && length(sub(a.center, b.center)) <= 5.0
                && length(sub(a.velocity, b.velocity)) <= 10.0 && std::fabs(a.radius - b.radius) <= 0.5;
        }
        const bool a_fallback = length(a.direction) > 0.5;
        const bool b_fallback = length(b.direction) > 0.5;
        if (!a_fallback && !b_fallback) return true;
        return a_fallback && b_fallback && length(sub(a.direction, b.direction)) <= 1e-4
            && length(sub(a.center, b.center)) <= 0.5;
    }

    auto publish_slot(size_t index, const TwfAimSolutionV1& solution, bool allow_direction_update, std::vector<int32_t>& changed) -> void
    {
        Published next;
        next.valid = true;
        next.status = solution.status;
        next.target = solution.target_token;
        next.rank = solution.rank;
        next.direction = {solution.direction.x, solution.direction.y, solution.direction.z};
        next.center = {solution.target_center.x, solution.target_center.y, solution.target_center.z};
        next.velocity = {solution.target_velocity.x, solution.target_velocity.y, solution.target_velocity.z};
        next.radius = solution.target_radius;
        next.max_health = solution.target_max_health;
        const bool had_previous = index < m_published.size() && m_published[index].valid;
        const bool target_changed = !had_previous || m_published[index].status != next.status || m_published[index].target != next.target;
        // Target gain/loss is immediate. Continuous direction/target kinematics
        // refresh at ~15 Hz so per-frame native tracking never floods Lua.
        if (!target_changed && !allow_direction_update) return;
        if (next.status == TWF_AIM_OK)
        {
            next.velocity = velocity_for_token(next.target, target_changed);
        }
        if (had_previous && same_state(m_published[index], next)) return;
        m_published[index] = next;
        changed.push_back(static_cast<int32_t>(index));
        if (target_changed)
        {
            const auto key = index < m_slots.size() ? m_slots[index].key : std::wstring(STR("unknown"));
            if (next.status == TWF_AIM_OK)
            {
                Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native aim selected slot={} target=0x{:x} rank={} radius={} visible={} slots={}\n"),
                    key, next.target, next.rank, next.radius, m_last_refresh_visible, m_slots.size());
            }
            else if (next.status == TWF_AIM_NEUTRAL)
            {
                Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native aim default slot={} neutral vehicle-forward static point distanceMeters={}\n"),
                    key, m_max_distance_cm / 100.0);
            }
            else
            {
                Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native aim cleared slot={} candidates={} visible={} slots={}\n"),
                    key, m_last_refresh_candidates, m_last_refresh_visible, m_slots.size());
            }
        }
    }

    auto report_metrics(bool force = false) -> void
    {
        const uint64_t now = monotonic_us();
        if (m_metrics_started_us == 0) m_metrics_started_us = now;
        const uint64_t elapsed = now - m_metrics_started_us;
        if (!force && elapsed < 5000000ull) return;
        if (m_metrics_ticks == 0)
        {
            m_metrics_started_us = now;
            return;
        }
        const double ticks = static_cast<double>(m_metrics_ticks);
        Output::send<LogLevel::Normal>(
            STR("[TadpoleWeaponFramework] native aim metrics windowMs={} ticks={} avgTickUs={:.1f} maxTickUs={:.1f} cameraAvgUs={:.1f} candidateAvgUs={:.1f} fastAvgUs={:.1f} slotAvgUs={:.1f} publishAvgUs={:.1f} candidates={} refreshedPerTick={:.1f} visitedPerTick={:.1f} skippedPerTick={:.1f} tracesPerTick={:.1f} changedSlots={}\n"),
            elapsed / 1000ull, m_metrics_ticks, m_metrics_total_us / ticks, m_metrics_max_tick_us,
            m_metrics_camera_us / ticks, m_metrics_candidate_us / ticks, m_metrics_fast_us / ticks,
            m_metrics_slot_us / ticks, m_metrics_publish_us / ticks, m_candidates.size(),
            m_metrics_candidates_refreshed / ticks, m_metrics_fast_visits / ticks,
            m_metrics_broad_skips / ticks, m_metrics_traces / ticks, m_metrics_changed_slots);
        Output::send<LogLevel::Normal>(
            STR("[TadpoleWeaponFramework] native aim metrics max: cameraUs={:.1f} candidateUs={:.1f} fastUs={:.1f} slotUs={:.1f} publishUs={:.1f}\n"),
            m_metrics_max_camera_us, m_metrics_max_candidate_us, m_metrics_max_fast_us,
            m_metrics_max_slot_us, m_metrics_max_publish_us);
        m_metrics_started_us = now;
        m_metrics_ticks = 0;
        m_metrics_candidates_refreshed = 0;
        m_metrics_fast_visits = 0;
        m_metrics_broad_skips = 0;
        m_metrics_traces = 0;
        m_metrics_changed_slots = 0;
        m_metrics_total_us = m_metrics_max_tick_us = m_metrics_camera_us = 0.0;
        m_metrics_candidate_us = m_metrics_fast_us = m_metrics_slot_us = m_metrics_publish_us = 0.0;
        m_metrics_max_camera_us = m_metrics_max_candidate_us = m_metrics_max_fast_us = 0.0;
        m_metrics_max_slot_us = m_metrics_max_publish_us = 0.0;
    }

    auto refresh_all(bool initial_refresh, bool allow_direction_update, float dt) -> void
    {
        const uint64_t tick_started = monotonic_us();
        auto* pc = static_cast<UObject*>(m_player_controller.Get());
        auto* tadpole = static_cast<AActor*>(m_tadpole.Get());
        if (!pc || !tadpole) return;
        const uint64_t camera_started = monotonic_us();
        Vec3 camera_origin{}, camera_forward{};
        if (!read_camera(pc, camera_origin, camera_forward))
        {
            if (!m_camera_failure_logged)
            {
                m_camera_failure_logged = true;
                Output::send<LogLevel::Warning>(STR("[TadpoleWeaponFramework] native aim waiting: camera unavailable\n"));
            }
            return;
        }
        m_camera_failure_logged = false;
        const double camera_us = static_cast<double>(monotonic_us() - camera_started);
        m_metrics_camera_us += camera_us;
        if (camera_us > m_metrics_max_camera_us) m_metrics_max_camera_us = camera_us;
        Vec3 tadpole_location{};
        Axes axes{};
        if (!read_tadpole_pose(tadpole, tadpole_location, axes))
        {
            if (!m_pose_failure_logged)
            {
                m_pose_failure_logged = true;
                Output::send<LogLevel::Warning>(STR("[TadpoleWeaponFramework] native aim waiting: tadpole pose unavailable\n"));
            }
            return;
        }
        m_pose_failure_logged = false;
        const uint64_t candidates_started = monotonic_us();
        if (initial_refresh)
        {
            rebuild_ignore(pc, tadpole);
        }
        refresh_candidate_slice(dt, initial_refresh);
        const double candidate_us = static_cast<double>(monotonic_us() - candidates_started);
        m_metrics_candidate_us += candidate_us;
        if (candidate_us > m_metrics_max_candidate_us) m_metrics_max_candidate_us = candidate_us;
        const uint64_t fast_started = monotonic_us();
        submit_candidates(camera_origin, camera_forward, tadpole_location, axes);
        const double fast_us = static_cast<double>(monotonic_us() - fast_started);
        m_metrics_fast_us += fast_us;
        if (fast_us > m_metrics_max_fast_us) m_metrics_max_fast_us = fast_us;
        ++m_refreshs;
        if (allow_direction_update) ++m_publish_epoch;

        std::vector<int32_t> changed;
        if (m_published.size() != m_slots.size()) m_published.resize(m_slots.size());
        const uint64_t slots_started = monotonic_us();
        for (size_t i = 0; i < m_slots.size(); ++i)
        {
            const auto& slot = m_slots[i];
            const Vec3 muzzle = add(tadpole_location, add(mul(axes.forward, slot.forward), add(mul(axes.right, slot.right), mul(axes.up, slot.up))));
            TwfAimSlotRequestV1 request{};
            request.struct_size = sizeof(request);
            request.abi_version = TWF_AIM_RESOLVER_ABI_VERSION;
            request.slot_token = static_cast<uint64_t>(slot.index);
            request.camera_origin = {camera_origin.x, camera_origin.y, camera_origin.z};
            request.camera_forward = {camera_forward.x, camera_forward.y, camera_forward.z};
            request.muzzle = {muzzle.x, muzzle.y, muzzle.z};
            request.neutral_forward = {axes.forward.x, axes.forward.y, axes.forward.z};
            request.neutral_right = {axes.right.x, axes.right.y, axes.right.z};
            request.neutral_up = {axes.up.x, axes.up.y, axes.up.z};
            request.reticle_half_angle_radians = m_reticle_half_angle_radians;
            request.max_distance_cm = m_max_distance_cm;
            request.slot_max_yaw_degrees = slot.yaw_degrees;
            request.slot_max_pitch_degrees = slot.pitch_degrees;
            request.slot_cone_half_angle_radians = slot.cone_degrees * kPi / 180.0;
            TwfAimSolutionV1 solution{};
            solution.struct_size = sizeof(solution);
            TwfAimResolverResolveSlotV1(&request, &solution);
            // No selected creature: publish one identity-only NEUTRAL state.
            // Direction is resolved once at fire time from static vehicle
            // forward; no camera-follow updates or Lua batches are needed.
            if (solution.status == TWF_AIM_NO_TARGET) solution.status = TWF_AIM_NEUTRAL;
            publish_slot(i, solution, allow_direction_update, changed);
        }
        const double slot_us = static_cast<double>(monotonic_us() - slots_started);
        m_metrics_slot_us += slot_us;
        if (slot_us > m_metrics_max_slot_us) m_metrics_max_slot_us = slot_us;
        m_metrics_changed_slots += changed.size();
        if (m_refreshs <= 2)
        {
            Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native aim refresh={} alive={} visible={} slots={} changed={}\n"),
                m_refreshs, m_last_refresh_candidates, m_last_refresh_visible, m_slots.size(), changed.size());
        }
        const uint64_t publish_started = monotonic_us();
        dispatch_batch(changed);
        const double publish_us = static_cast<double>(monotonic_us() - publish_started);
        m_metrics_publish_us += publish_us;
        if (publish_us > m_metrics_max_publish_us) m_metrics_max_publish_us = publish_us;
        const uint64_t tick_finished = monotonic_us();
        const double tick_us = static_cast<double>(tick_finished - tick_started);
        ++m_metrics_ticks;
        m_metrics_total_us += tick_us;
        if (tick_us > m_metrics_max_tick_us) m_metrics_max_tick_us = tick_us;
        report_metrics(false);
    }

public:
    auto install() -> void
    {
        static const auto console_hook = RegisterProcessConsoleExecGlobalPreCallback(
            [](TCallbackIterationData<bool>&, UObject*, const TCHAR* command, FOutputDevice&, UObject*)
            {
                TwfAimResolverRuntime::get().on_console(command);
            },
            FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("AimResolverConsole") });
        static const auto tick_hook = RegisterEngineTickPostCallback(
            [](TCallbackIterationData<void>&, UEngine*, float delta_seconds, bool)
            {
                TwfAimResolverRuntime::get().on_tick(delta_seconds);
            },
            FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("AimResolverNativeTick") });
        static const auto construct_hook = RegisterStaticConstructObjectPostCallback(
            [](TCallbackIterationData<UObject*>& data, const FStaticConstructObjectParameters&)
            {
                TwfAimResolverRuntime::get().on_constructed(data.GetCurrentResolvedReturnValue());
            },
            FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("AimResolverPawnCapture") });
        static const auto map_hook = RegisterLoadMapPreCallback(
            [](TCallbackIterationData<bool>&, UEngine*, FWorldContext&, FURL, UPendingNetGame*, FString&)
            {
                TwfAimResolverRuntime::get().reset_for_map();
            },
            FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("AimResolverMapReset") });
        (void)console_hook; (void)tick_hook; (void)construct_hook; (void)map_hook;
        Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native AimResolver online (GameThread, per-tick selection, 100ms candidate refresh)\n"));
    }

    auto on_constructed(UObject* object) -> void
    {
        if (!m_enabled || !object || !resolve_creature_classes()) return;
        remember_actor(object);
    }

    auto on_tick(float delta_seconds) -> void
    {
        if (!m_enabled || !m_context_valid) return;
        const float dt = std::clamp(delta_seconds, 0.0f, 0.25f);
        m_publish_accumulator += dt;
        const bool publish_update = m_publish_accumulator >= kPublishSeconds;
        if (publish_update) m_publish_accumulator = 0.0f;
        if (m_metrics_started_us == 0) m_metrics_started_us = monotonic_us();
        refresh_all(m_initial_refresh_needed, publish_update, dt);
    }

    auto reset_for_map() -> void
    {
        m_enabled = false;
        m_context_valid = false;
        m_player_controller.Reset();
        m_tadpole.Reset();
        m_candidates.clear();
        m_slots.clear();
        m_published.clear();
        m_ignore.clear();
        m_publish_accumulator = 0.0f;
        m_initial_refresh_needed = true;
        m_refresh_cursor = 0;
        m_metrics_started_us = 0;
        m_metrics_ticks = m_metrics_candidates_refreshed = m_metrics_fast_visits = 0;
        m_metrics_broad_skips = m_metrics_traces = m_metrics_changed_slots = 0;
        m_metrics_total_us = m_metrics_max_tick_us = m_metrics_camera_us = 0.0;
        m_metrics_candidate_us = m_metrics_fast_us = m_metrics_slot_us = m_metrics_publish_us = 0.0;
        m_metrics_max_camera_us = m_metrics_max_candidate_us = m_metrics_max_fast_us = 0.0;
        m_metrics_max_slot_us = m_metrics_max_publish_us = 0.0;
        TwfAimResolverClearV1();
    }

    auto on_console(const TCHAR* command) -> void
    {
        if (!command) return;
        const std::wstring text{command};
        static const std::wstring reset = STR("__TWF_Internal_AimReset");
        if (text == reset)
        {
            reset_for_map();
            Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native AimResolver reset\n"));
            return;
        }
        static const std::wstring context_prefix = STR("__TWF_Internal_AimSetContext");
        static const std::wstring slot_prefix = STR("__TWF_Internal_AimAddSlot");
        static const std::wstring enabled_prefix = STR("__TWF_Internal_AimSetEnabled");
        if (text.rfind(context_prefix, 0) == 0)
        {
            std::wistringstream input(text.substr(context_prefix.size()));
            unsigned long long raw_pc{}, raw_tadpole{};
            double half_angle{}, max_distance{};
            if (!(input >> std::hex >> raw_pc >> raw_tadpole >> std::dec >> half_angle >> max_distance)) return;
            m_player_controller = reinterpret_cast<UObject*>(static_cast<uintptr_t>(raw_pc));
            m_tadpole = reinterpret_cast<AActor*>(static_cast<uintptr_t>(raw_tadpole));
            m_reticle_half_angle_radians = std::clamp(half_angle, 0.05, 15.0) * kPi / 180.0;
            m_max_distance_cm = std::clamp(max_distance, 100.0, 30000.0);
            m_context_valid = raw_pc != 0 && raw_tadpole != 0;
            m_publish_accumulator = kPublishSeconds;
            m_initial_refresh_needed = true;
            Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native AimResolver context pc=0x{:x} tadpole=0x{:x} halfAngle={} maxDistance={}\n"),
                raw_pc, raw_tadpole, half_angle, max_distance);
            return;
        }
        if (text.rfind(slot_prefix, 0) == 0)
        {
            std::wistringstream input(text.substr(slot_prefix.size()));
            AimSlot slot;
            if (!(input >> slot.index >> slot.key >> slot.forward >> slot.right >> slot.up >> slot.yaw_degrees >> slot.pitch_degrees >> slot.cone_degrees)) return;
            for (auto& existing : m_slots)
            {
                if (existing.index == slot.index) { existing = slot; return; }
            }
            m_slots.push_back(slot);
            m_published.clear();
            return;
        }
        if (text.rfind(enabled_prefix, 0) == 0)
        {
            std::wistringstream input(text.substr(enabled_prefix.size()));
            int enabled{};
            if (!(input >> enabled)) return;
            const bool next = enabled != 0;
            if (next && !m_enabled)
            {
                scan_existing();
                m_publish_accumulator = kPublishSeconds;
                m_initial_refresh_needed = true;
                if (m_metrics_started_us == 0) m_metrics_started_us = monotonic_us();
            }
            if (m_enabled && !next) report_metrics(true);
            m_enabled = next;
            if (!m_enabled)
            {
                std::vector<int32_t> cleared;
                for (size_t i = 0; i < m_published.size(); ++i)
                {
                    m_published[i] = Published{};
                    m_published[i].valid = true;
                    cleared.push_back(static_cast<int32_t>(i));
                }
                dispatch_batch(cleared);
                m_published.clear();
                TwfAimResolverClearV1();
            }
            Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native AimResolver enabled={} slots={} cached={}\n"),
                m_enabled, m_slots.size(), m_candidates.size());
        }
    }

};

namespace
{
    auto runtime_impl() -> TwfAimResolverRuntimeImpl&
    {
        static TwfAimResolverRuntimeImpl instance;
        return instance;
    }
}

TwfAimResolverRuntime& TwfAimResolverRuntime::get()
{
    static TwfAimResolverRuntime instance;
    return instance;
}

auto TwfAimResolverRuntime::install() -> void { runtime_impl().install(); }
auto TwfAimResolverRuntime::on_constructed(UObject* object) -> void { runtime_impl().on_constructed(object); }
auto TwfAimResolverRuntime::on_tick(float delta_seconds) -> void { runtime_impl().on_tick(delta_seconds); }
auto TwfAimResolverRuntime::reset_for_map() -> void { runtime_impl().reset_for_map(); }
auto TwfAimResolverRuntime::on_console(const wchar_t* command) -> void { runtime_impl().on_console(command); }
