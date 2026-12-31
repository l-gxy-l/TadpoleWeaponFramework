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

    // Native hot path for BarHud's UProgressBars. Lua only wakes at hold start
    // and release: raw Percent carries the active duration in seconds (or -1
    // inactive). No raw-field write invalidates Slate. Native Tick measures
    // elapsed time and drives the real UFUNCTION setters every frame, like the
    // game's native MVVM heat-bar callbacks.
    class NativeProgressBarDriver
    {
        struct Entry
        {
            UObject* object{};
            FFloatProperty* percent_property{};
            UFunction* set_percent_function{};
            UFunction* set_fill_function{};
            float* target_storage{};
            FFloatProperty* signal_property{};
            float* signal_storage{};
            float displayed{ 0.0f };
            float elapsed{ 0.0f };
            float duration{ 1.0f };
            float last_sent{ -1.0f };
            bool last_ready{};
            bool active{};
            bool color_initialized{};
            bool thermal{};
            float last_anchor{ -1.0f };
            float last_signal{};
        };
        struct SetPercentParams { float value{}; };
        struct LinearColorParams { float r{}, g{}, b{}, a{}; };

        std::mutex m_mutex;
        std::vector<std::unique_ptr<Entry>> m_entries;

        auto register_bar(UObject* object) -> void
        {
            if (!object) return;
            auto* percent = CastField<FFloatProperty>(object->GetPropertyByNameInChain(STR("Percent")));
            auto* set_percent = object->GetFunctionByNameInChain(STR("SetPercent"));
            auto* set_fill = object->GetFunctionByNameInChain(STR("SetFillColorAndOpacity"));
            if (!percent || !set_percent || !set_fill) return;
            auto* target = percent->ContainerPtrToValuePtr<float>(object);
            if (!target) return;
            auto* signal = CastField<FFloatProperty>(object->GetPropertyByNameInChain(STR("RenderOpacity")));
            auto entry = std::make_unique<Entry>();
            entry->object = object;
            entry->percent_property = percent;
            entry->set_percent_function = set_percent;
            entry->set_fill_function = set_fill;
            entry->target_storage = target;
            entry->signal_property = signal;
            entry->signal_storage = signal ? signal->ContainerPtrToValuePtr<float>(object) : nullptr;
            std::lock_guard<std::mutex> lock(m_mutex);
            m_entries.emplace_back(std::move(entry));
        }

        auto tick(float raw_dt) -> void
        {
            const float dt = std::clamp(raw_dt, 0.0f, 0.1f);
            if (dt <= 0.0f) return;
            std::lock_guard<std::mutex> lock(m_mutex);
            for (auto& entry_ptr : m_entries)
            {
                Entry& e = *entry_ptr;
                const float raw = *e.target_storage;
                if (raw < 0.0f)
                {
                    e.active = false;
                    e.displayed = 0.0f;
                    e.elapsed = 0.0f;
                    e.last_sent = -1.0f;
                    e.last_ready = false;
                    e.color_initialized = false;
                    e.thermal = false;
                    e.last_anchor = -1.0f;
                    continue;
                }
                const float signal = e.signal_storage ? *e.signal_storage : 0.86f;
                const bool thermal = signal > 1.5f || signal < -0.5f;
                const bool was_thermal = e.thermal;
                if (thermal)
                {
                    // Raw Percent is an anchor fraction (0..1); raw RenderOpacity
                    // encodes the signed rate. Slate's cached opacity is unchanged.
                    const float anchor = std::clamp(raw, 0.0f, 1.0f);
                    const float slope = signal > 1.5f ? signal - 2.0f : signal + 1.0f;
                    if (!e.active || !was_thermal || anchor != e.last_anchor || signal != e.last_signal)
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
                    e.last_signal = signal;
                    SetPercentParams params{ e.displayed };
                    e.object->ProcessEvent(e.set_percent_function, &params);
                    *e.target_storage = anchor;
                    e.last_sent = e.displayed;
                }
                else
                {
                    const float duration = std::clamp(raw, 0.001f, 60.0f);
                    if (!e.active || was_thermal)
                    {
                        e.active = true;
                        e.thermal = false;
                        e.elapsed = 0.0f;
                        e.duration = duration;
                        e.displayed = 0.0f;
                        e.last_sent = -1.0f;
                        e.last_ready = false;
                        e.color_initialized = false;
                    }
                    e.elapsed = std::min(e.elapsed + dt, e.duration);
                    e.displayed = std::clamp(e.elapsed / e.duration, 0.0f, 1.0f);
                    if (e.last_sent < 0.0f || std::fabs(e.displayed - e.last_sent) > 0.00001f)
                    {
                        SetPercentParams params{ e.displayed };
                        e.object->ProcessEvent(e.set_percent_function, &params);
                        // SetPercent stores displayed into UObject.Percent. Restore
                        // the duration so Lua never needs per-frame writes.
                        *e.target_storage = duration;
                        e.last_sent = e.displayed;
                    }
                }
                const bool ready = e.displayed >= 0.999999f;
                if (!e.color_initialized || e.last_ready != ready)
                {
                    LinearColorParams color = ready
                        ? LinearColorParams{ 1.00f, 0.30f, 0.12f, 1.0f }
                        : LinearColorParams{ 0.34f, 0.88f, 0.82f, 1.0f };
                    e.object->ProcessEvent(e.set_fill_function, &color);
                    e.last_ready = ready;
                    e.color_initialized = true;
                }
            }
        }

        auto reset() -> void
        {
            std::lock_guard<std::mutex> lock(m_mutex);
            m_entries.clear();
        }

    public:
        static auto get() -> NativeProgressBarDriver&
        {
            static NativeProgressBarDriver instance;
            return instance;
        }

        auto install() -> void
        {
            static const auto construct_hook = RegisterStaticConstructObjectPostCallback(
                [](TCallbackIterationData<UObject*>& data, const FStaticConstructObjectParameters&) -> void {
                    UObject* object = data.GetCurrentResolvedReturnValue();
                    if (!object) return;
                    UStruct* cls = object->GetClassPrivate();
                    if (!cls || cls->GetName() != STR("ProgressBar")) return;
                    const StringType name = object->GetName();
                    if (name.rfind(STR("WeaponBar_"), 0) == 0) NativeProgressBarDriver::get().register_bar(object);
                },
                FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("WeaponBarCapture") });
            static const auto tick_hook = RegisterEngineTickPostCallback(
                [](TCallbackIterationData<void>&, UEngine*, float delta_seconds, bool) {
                    NativeProgressBarDriver::get().tick(delta_seconds);
                },
                FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("WeaponBarNativeTick") });
            static const auto map_hook = RegisterLoadMapPostCallback(
                [](TCallbackIterationData<bool>&, UEngine*, FWorldContext&, FURL, UPendingNetGame*, FString&) {
                    NativeProgressBarDriver::get().reset();
                },
                FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("WeaponBarMapReset") });
            (void)construct_hook; (void)tick_hook; (void)map_hook;
        }
    };

}

namespace twf_native
{
    void install_progress_bar_driver()
    {
        NativeProgressBarDriver::get().install();
    }
}
