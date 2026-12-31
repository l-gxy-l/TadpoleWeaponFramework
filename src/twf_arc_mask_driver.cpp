#include <Mod/CppUserModBase.hpp>
#include <UE4SSProgram.hpp>
#include <LuaLibrary.hpp>
#include <DynamicOutput/Output.hpp>
#include <Unreal/UObjectGlobals.hpp>
#include <Unreal/UObject.hpp>
#include <Unreal/FWeakObjectPtr.hpp>
#include <Unreal/AActor.hpp>
#include <Unreal/World.hpp>
#include <Unreal/CoreUObject/UObject/Class.hpp>
#include <Unreal/CoreUObject/UObject/UnrealType.hpp>
#include <Unreal/Core/Containers/Array.hpp>
#include <Unreal/Hooks/Hooks.hpp>
#include "twf_aim_resolver_runtime.hpp"
#include "twf_native_gateway_runtime.hpp"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <Windows.h>

#include <array>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cwchar>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

using namespace RC;
using namespace RC::Unreal;
using namespace RC::Unreal::Hook;


#include "twf_native_drivers.hpp"

namespace
{

    // Continuous native mask driver for the arc weapon slots. Lua creates a
    // static dark arc, a full white arc image and a clipping CanvasPanel. Raw
    // fillImage.RenderOpacity carries duration seconds (-1 inactive) without
    // notifying Slate. Native Tick advances elapsed time and moves the clipping
    // rectangle every frame, producing a continuous bottom-up edge.
    class NativeArcMaskDriver
    {
        struct Entry
        {
            std::wstring key;
            UObject* clip_host{};
            UObject* fill_image{};
            FFloatProperty* signal_property{};
            float* signal_storage{};
            FFloatProperty* clip_signal_property{};
            float* clip_signal_storage{};
            UFunction* set_color_function{};
            UObject* clip_slot{};
            UObject* fill_slot{};
            UFunction* clip_set_position{};
            UFunction* clip_set_size{};
            UFunction* fill_set_position{};
            float elapsed{};
            float duration{ 1.0f };
            float displayed{};
            bool active{};
            bool color_initialized{};
            bool last_ready{};
            bool thermal{};
            float last_anchor{ -1.0f };
            float last_signal{};
        };
        struct Vector2Params { double x{}; double y{}; };
        struct LinearColorParams { float r{}, g{}, b{}, a{}; };

        std::mutex m_mutex;
        std::unordered_map<std::wstring, std::unique_ptr<Entry>> m_entries;

        auto get_entry(std::wstring key) -> Entry&
        {
            auto& entry = m_entries[key];
            if (!entry)
            {
                entry = std::make_unique<Entry>();
                entry->key = std::move(key);
            }
            return *entry;
        }

        static auto slot_of(UObject* widget) -> UObject*
        {
            if (!widget) return nullptr;
            auto* slot_prop = CastField<FObjectPropertyBase>(widget->GetPropertyByNameInChain(STR("Slot")));
            return slot_prop ? slot_prop->GetObjectPropertyValue(slot_prop->ContainerPtrToValuePtr<void>(widget)) : nullptr;
        }

        auto register_object(UObject* object, const StringType& name) -> void
        {
            constexpr std::wstring_view clip_prefix{ L"ArcClip_" };
            constexpr std::wstring_view fill_prefix{ L"ArcFill_" };
            std::lock_guard<std::mutex> lock(m_mutex);
            if (name.rfind(clip_prefix, 0) == 0)
            {
                Entry& e = get_entry(name.substr(clip_prefix.size()));
                e.clip_host = object;
                e.clip_slot = slot_of(object);
                e.clip_signal_property = CastField<FFloatProperty>(object->GetPropertyByNameInChain(STR("RenderOpacity")));
                e.clip_signal_storage = e.clip_signal_property
                    ? e.clip_signal_property->ContainerPtrToValuePtr<float>(object) : nullptr;
                if (e.clip_slot)
                {
                    e.clip_set_position = e.clip_slot->GetFunctionByNameInChain(STR("SetPosition"));
                    e.clip_set_size = e.clip_slot->GetFunctionByNameInChain(STR("SetSize"));
                }
            }
            else if (name.rfind(fill_prefix, 0) == 0)
            {
                Entry& e = get_entry(name.substr(fill_prefix.size()));
                e.fill_image = object;
                e.fill_slot = slot_of(object);
                if (e.fill_slot) e.fill_set_position = e.fill_slot->GetFunctionByNameInChain(STR("SetPosition"));
                e.signal_property = CastField<FFloatProperty>(object->GetPropertyByNameInChain(STR("RenderOpacity")));
                e.signal_storage = e.signal_property ? e.signal_property->ContainerPtrToValuePtr<float>(object) : nullptr;
                e.set_color_function = object->GetFunctionByNameInChain(STR("SetColorAndOpacity"));
            }
        }

        static auto reveal_bounds(const std::wstring& key) -> std::pair<double, double>
        {
            // Alpha-row bounds measured from the baked 704x704 right/left masks.
            // The upper value is one past the last covered row.
            if (key.find(L"inner") != std::wstring::npos) return { 189.0, 515.0 };
            return { 169.0, 535.0 };
        }

        auto tick(float raw_dt) -> void
        {
            const float dt = std::clamp(raw_dt, 0.0f, 0.1f);
            if (dt <= 0.0f) return;
            std::lock_guard<std::mutex> lock(m_mutex);
            for (auto& item : m_entries)
            {
                Entry& e = *item.second;
                if (!e.clip_host || !e.fill_image || !e.signal_storage || !e.set_color_function) continue;
                if (!e.clip_slot)
                {
                    e.clip_slot = slot_of(e.clip_host);
                    if (e.clip_slot)
                    {
                        e.clip_set_position = e.clip_slot->GetFunctionByNameInChain(STR("SetPosition"));
                        e.clip_set_size = e.clip_slot->GetFunctionByNameInChain(STR("SetSize"));
                    }
                }
                if (!e.fill_slot)
                {
                    e.fill_slot = slot_of(e.fill_image);
                    if (e.fill_slot) e.fill_set_position = e.fill_slot->GetFunctionByNameInChain(STR("SetPosition"));
                }
                if (!e.clip_set_position || !e.clip_set_size || !e.fill_set_position) continue;
                const float raw = *e.signal_storage;
                if (raw < 0.0f)
                {
                    e.active = false;
                    e.elapsed = 0.0f;
                    e.displayed = 0.0f;
                    e.color_initialized = false;
                    e.last_ready = false;
                    e.thermal = false;
                    e.last_anchor = -1.0f;
                    continue;
                }
                const float clip_raw = e.clip_signal_storage ? *e.clip_signal_storage : 1.0f;
                const bool thermal = clip_raw > 1.5f || clip_raw < -0.5f;
                const bool was_thermal = e.thermal;
                float restore_signal = raw;
                if (thermal)
                {
                    // Thermal protocol on the arc: fill.RenderOpacity is the
                    // anchor heat fraction; clipHost.RenderOpacity encodes the
                    // signed normalized rate (2+rate heating, rate-1 cooling).
                    const float anchor = std::clamp(raw, 0.0f, 1.0f);
                    const float slope = clip_raw > 1.5f ? clip_raw - 2.0f : clip_raw + 1.0f;
                    if (!e.active || !was_thermal || anchor != e.last_anchor || clip_raw != e.last_signal)
                    {
                        e.displayed = anchor;
                    }
                    else
                    {
                        e.displayed = std::clamp(e.displayed + slope * dt, 0.0f, 1.0f);
                    }
                    e.active = true;
                    e.thermal = true;
                    e.last_anchor = anchor;
                    e.last_signal = clip_raw;
                    restore_signal = anchor;
                }
                else
                {
                    if (!e.active || was_thermal)
                    {
                        e.active = true;
                        e.thermal = false;
                        e.elapsed = 0.0f;
                        e.duration = std::clamp(raw, 0.001f, 60.0f);
                        e.displayed = 0.0f;
                        e.color_initialized = false;
                        e.last_ready = false;
                    }
                    e.elapsed = std::min(e.elapsed + dt, e.duration);
                    e.displayed = std::clamp(e.elapsed / e.duration, 0.0f, 1.0f);
                    restore_signal = e.duration;
                }
                const auto [top_bound, bottom_bound] = reveal_bounds(e.key);
                const double top = bottom_bound + (top_bound - bottom_bound) * e.displayed;
                constexpr double tile_size = 704.0;
                constexpr double tile_half = tile_size * 0.5;
                Vector2Params clip_pos{ -tile_half, -tile_half + top };
                Vector2Params clip_size{ tile_size, tile_size - top };
                Vector2Params fill_pos{ 0.0, -top };
                e.clip_slot->ProcessEvent(e.clip_set_position, &clip_pos);
                e.clip_slot->ProcessEvent(e.clip_set_size, &clip_size);
                e.fill_slot->ProcessEvent(e.fill_set_position, &fill_pos);
                const bool ready = e.displayed >= 0.999999f;
                if (!e.color_initialized || e.last_ready != ready)
                {
                    LinearColorParams color = ready
                        ? LinearColorParams{ 1.00f, 0.30f, 0.12f, 0.96f }
                        : LinearColorParams{ 0.34f, 0.88f, 0.82f, 0.86f };
                    e.fill_image->ProcessEvent(e.set_color_function, &color);
                    e.last_ready = ready;
                    e.color_initialized = true;
                }
                *e.signal_storage = restore_signal;
            }
        }

        auto reset() -> void
        {
            std::lock_guard<std::mutex> lock(m_mutex);
            m_entries.clear();
        }

    public:
        static auto get() -> NativeArcMaskDriver&
        {
            static NativeArcMaskDriver instance;
            return instance;
        }

        auto install() -> void
        {
            static const auto construct_hook = RegisterStaticConstructObjectPostCallback(
                [](TCallbackIterationData<UObject*>& data, const FStaticConstructObjectParameters&) -> void {
                    UObject* object = data.GetCurrentResolvedReturnValue();
                    if (!object) return;
                    UStruct* cls = object->GetClassPrivate();
                    if (!cls) return;
                    const StringType name = object->GetName();
                    const auto cls_name = cls->GetName();
                    if ((cls_name == STR("CanvasPanel") && name.rfind(STR("ArcClip_"), 0) == 0)
                        || (cls_name == STR("Image") && name.rfind(STR("ArcFill_"), 0) == 0))
                    {
                        NativeArcMaskDriver::get().register_object(object, name);
                    }
                },
                FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("ArcMaskCapture") });
            static const auto tick_hook = RegisterEngineTickPostCallback(
                [](TCallbackIterationData<void>&, UEngine*, float delta_seconds, bool) {
                    NativeArcMaskDriver::get().tick(delta_seconds);
                },
                FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("ArcMaskNativeTick") });
            static const auto map_hook = RegisterLoadMapPostCallback(
                [](TCallbackIterationData<bool>&, UEngine*, FWorldContext&, FURL, UPendingNetGame*, FString&) {
                    NativeArcMaskDriver::get().reset();
                },
                FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("ArcMaskMapReset") });
            (void)construct_hook; (void)tick_hook; (void)map_hook;
        }
    };

}

namespace twf_native
{
    void install_arc_mask_driver()
    {
        NativeArcMaskDriver::get().install();
    }
}
