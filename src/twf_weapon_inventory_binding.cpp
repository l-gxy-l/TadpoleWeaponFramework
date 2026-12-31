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

    constexpr const char* kLuaModName = "TadpoleWeaponFramework";

    // Experimental bridge for the cooked native weapon-inventory host.
    // The Blueprint owns real UWEInventoryComponent/UWEInventoryInteractionComponent/
    // UWESaveComponent default subobjects; this probe only asks the game to spawn it
    // and reports the native assignment so persistence can be tested without
    // replacing the Stable 1 virtual inventory yet.
    class NativeWeaponInventoryBindingRuntime
    {
        UClass* m_preloadedInventoryComponentClass{};
        UClass* m_preloadedInventoryInteractionComponentClass{};
        // The host and its components live in a UWorld that can be destroyed
        // independently of this DLL. Keep weak references so a GameThread
        // tick can never follow a freed Actor after map teardown/GC.
        FWeakObjectPtr m_boundInventoryHostActor{};
        FWeakObjectPtr m_followedPilotActor{};
        FWeakObjectPtr m_boundInventoryComponent{};
        FWeakObjectPtr m_boundInventoryInteractionComponent{};
        FObjectPropertyBase* m_inventoryOwnerProperty{};
        FWeakObjectPtr m_saveCommunicationComponent{};
        FWeakObjectPtr m_saveCallbackTargetActor{};
        FMulticastDelegateProperty* m_anySaveStartedProperty{};
        UFunction* m_saveCallbackFunction{};
        int32_t m_lastReportedInventoryId{ -2 };
        bool m_restoredHostSearched{};
        bool m_classLookupLogged{};
        bool m_mapTransitionPending{};
        int m_classRetryFramesRemaining{};

        static auto read_int(UObject* object, const TCHAR* name, int32_t fallback) -> int32_t
        {
            if (!object) return fallback;
            auto* property = CastField<FIntProperty>(object->GetPropertyByNameInChain(name));
            if (!property) return fallback;
            const auto* value = property->ContainerPtrToValuePtr<int32_t>(object);
            return value ? *value : fallback;
        }

        static auto inventory_id(UObject* inventory) -> int32_t
        {
            return read_int(inventory, STR("InventoryId"), -999);
        }

        auto resolve_classes() -> bool
        {
            if (m_preloadedInventoryComponentClass && m_preloadedInventoryInteractionComponentClass) return true;
            m_preloadedInventoryComponentClass = UObjectGlobals::StaticFindObject<UClass*>(nullptr, nullptr,
                STR("/Script/UWEInventory.UWEInventoryComponent"));
            m_preloadedInventoryInteractionComponentClass = UObjectGlobals::StaticFindObject<UClass*>(nullptr, nullptr,
                STR("/Script/UWEInventory.UWEInventoryInteractionComponent"));
            if (!m_classLookupLogged)
            {
                m_classLookupLogged = true;
                Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] weapon inventory component classes inventory={} interaction={}\n"),
                    reinterpret_cast<uintptr_t>(m_preloadedInventoryComponentClass),
                    reinterpret_cast<uintptr_t>(m_preloadedInventoryInteractionComponentClass));
            }
            return m_preloadedInventoryComponentClass && m_preloadedInventoryInteractionComponentClass;
        }

        auto bind_existing(AActor* host, const TCHAR* source) -> void
        {
            if (!host) return;
            m_boundInventoryHostActor = host;
            auto inventories = host->GetComponentsByClass(m_preloadedInventoryComponentClass);
            auto interactions = host->GetComponentsByClass(m_preloadedInventoryInteractionComponentClass);
            UObject* inventory = inventories.Num() > 0 ? inventories[0] : nullptr;
            UObject* interaction = interactions.Num() > 0 ? interactions[0] : nullptr;
            m_boundInventoryComponent = inventory;
            m_boundInventoryInteractionComponent = interaction;
            m_inventoryOwnerProperty = interaction
                ? CastField<FObjectPropertyBase>(interaction->GetPropertyByNameInChain(STR("InventoryOwner")))
                : nullptr;
            m_lastReportedInventoryId = -2;
            Output::send<LogLevel::Normal>(
                STR("[TadpoleWeaponFramework] weapon inventory host {} host=0x{:x} inventories={} interactions={} inventory=0x{:x} interaction=0x{:x} inventoryId={} maxItems={} columns={}\n"),
                source, reinterpret_cast<uintptr_t>(host), inventories.Num(), interactions.Num(),
                reinterpret_cast<uintptr_t>(inventory), reinterpret_cast<uintptr_t>(interaction),
                inventory_id(inventory), read_int(inventory, STR("MaxItems"), -1),
                read_int(inventory, STR("Columns"), -1));
            report_assignment_if_ready();
        }

        auto report_assignment_if_ready() -> void
        {
            UObject* host = m_boundInventoryHostActor.Get();
            UObject* inventory = m_boundInventoryComponent.Get();
            if (!host || !inventory) return;
            const int32_t id = inventory_id(inventory);
            if (id == m_lastReportedInventoryId) return;
            m_lastReportedInventoryId = id;
            Output::send<LogLevel::Normal>(
                STR("[TadpoleWeaponFramework] weapon inventory native state host=0x{:x} inventory=0x{:x} inventoryId={} maxItems={} columns={} interaction=0x{:x}\n"),
                reinterpret_cast<uintptr_t>(host), reinterpret_cast<uintptr_t>(inventory), id,
                read_int(inventory, STR("MaxItems"), -1), read_int(inventory, STR("Columns"), -1),
                reinterpret_cast<uintptr_t>(m_boundInventoryInteractionComponent.Get()));
        }

        auto follow_bound_pilot_actor() -> void
        {
            AActor* host = static_cast<AActor*>(m_boundInventoryHostActor.Get());
            AActor* pilot = static_cast<AActor*>(m_followedPilotActor.Get());
            if (!host || !pilot)
            {
                if (m_boundInventoryHostActor.Get() || m_followedPilotActor.Get())
                {
                    if (clear_binding())
                    {
                        Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] weapon inventory binding expired with its world\n"));
                    }
                }
                return;
            }
            const FVector location = pilot->K2_GetActorLocation();
            FHitResult hit{};
            host->K2_SetActorLocation(location, false, hit, true);
            if (UObject* interaction = m_boundInventoryInteractionComponent.Get())
            {
                if (m_inventoryOwnerProperty)
                {
                    void* address = m_inventoryOwnerProperty->ContainerPtrToValuePtr<void>(interaction);
                    auto** value = reinterpret_cast<UObject**>(address);
                    if (value && *value != pilot)
                    {
                        // Do not call FObjectPropertyBase::Get/SetObjectPropertyValue:
                        // this UE4SS build does not expose that virtual dispatch in
                        // the game binary and throws "virtual ... is unavailable".
                        // Host and pilot are both strong world actors for the
                        // entire bound interval, and MapPre clears this slot
                        // before either can be collected.
                        *value = pilot;
                    }
                }
            }
        }

        auto bind_requested_host(AActor* owner, AActor* requested_host) -> bool
        {
            if (!owner || !requested_host) return false;
            if (owner->GetWorld() != requested_host->GetWorld()) return false;
            auto inventories = requested_host->GetComponentsByClass(m_preloadedInventoryComponentClass);
            if (inventories.Num() == 0 || !inventories[0] || inventory_id(inventories[0]) < 0) return false;
            auto interactions = requested_host->GetComponentsByClass(m_preloadedInventoryInteractionComponentClass);
            if (interactions.Num() == 0) return false;
            bind_existing(requested_host, STR("lua-retained"));
            return true;
        }

        auto unbind_save_started_delegate(bool emit_log = true) -> void
        {
            UObject* save_comm = m_saveCommunicationComponent.Get();
            UObject* target = m_saveCallbackTargetActor.Get();
            if (save_comm && target && m_anySaveStartedProperty)
            {
                void* property_value = m_anySaveStartedProperty->ContainerPtrToValuePtr<void>(save_comm);
                FScriptDelegate callback;
                callback.BindUFunction(target, FName(STR("TWFOnAnySaveStarted")));
                m_anySaveStartedProperty->RemoveDelegate(callback, save_comm, property_value);
                if (emit_log) Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] OnAnySaveStarted delegate unbound\n"));
            }
            m_saveCommunicationComponent.Reset();
            m_saveCallbackTargetActor.Reset();
            m_anySaveStartedProperty = nullptr;
            m_saveCallbackFunction = nullptr;
        }

        auto bind_save_started_delegate(AActor* host, UObject* save_comm) -> bool
        {
            unbind_save_started_delegate(false);
            if (!host || !save_comm) return false;
            auto* property = CastField<FMulticastDelegateProperty>(save_comm->GetPropertyByNameInChain(STR("OnAnySaveStarted")));
            const FName function_name(STR("TWFOnAnySaveStarted"));
            auto* function = host->GetFunctionByNameInChain(function_name);
            if (!property || !function)
            {
                Output::send<LogLevel::Warning>(STR("[TadpoleWeaponFramework] OnAnySaveStarted bind failed: property={} callback={}\n"),
                    reinterpret_cast<uintptr_t>(property), reinterpret_cast<uintptr_t>(function));
                return false;
            }
            void* property_value = property->ContainerPtrToValuePtr<void>(save_comm);
            FScriptDelegate callback;
            callback.BindUFunction(host, function_name);
            property->AddDelegate(callback, save_comm, property_value);
            auto* multicast = property->GetMulticastDelegate(property_value);
            if (!multicast || !multicast->Contains(host, function_name))
            {
                Output::send<LogLevel::Warning>(STR("[TadpoleWeaponFramework] OnAnySaveStarted delegate did not stick to host=0x{:x}\n"),
                    reinterpret_cast<uintptr_t>(host));
                return false;
            }
            m_saveCommunicationComponent = save_comm;
            m_saveCallbackTargetActor = host;
            m_anySaveStartedProperty = property;
            m_saveCallbackFunction = function;
            Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native OnAnySaveStarted delegate bound to host=0x{:x} via SaveCommunication=0x{:x}\n"),
                reinterpret_cast<uintptr_t>(host), reinterpret_cast<uintptr_t>(save_comm));
            return true;
        }

        auto refresh_save_started_delegate(AActor* host, UObject* save_comm) -> void
        {
            if (!host || !save_comm) return;
            if (m_saveCallbackTargetActor.Get() == host && m_saveCommunicationComponent.Get() == save_comm) return;
            bind_save_started_delegate(host, save_comm);
        }

        auto on_process_event_post(UObject* context, UFunction* function, void*) -> void
        {
            if (!context || !function || function != m_saveCallbackFunction) return;
            if (context != m_saveCallbackTargetActor.Get()) return;
            Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native OnAnySaveStarted event received\n"));
            constexpr const char* script =
                "local f=rawget(_G,'TWF_NativeAnySaveStarted');"
                "if type(f)~='function' then print('[TadpoleWeaponFramework] native save dispatch failed: TWF_NativeAnySaveStarted unavailable'); return false end;"
                "local ok,result=xpcall(f,debug.traceback);"
                "if not ok then print('[TadpoleWeaponFramework] native save callback failed: '..tostring(result)) end;return ok";
            char output[1024]{};
            const char* error = RC::LuaLibrary::execute_lua_in_mod(kLuaModName, script, output);
            if (error)
            {
                Output::send<LogLevel::Warning>(STR("[TadpoleWeaponFramework] native OnAnySaveStarted Lua dispatch failed\n"));
            }
        }

    public:
        static auto get() -> NativeWeaponInventoryBindingRuntime&
        {
            static NativeWeaponInventoryBindingRuntime instance;
            return instance;
        }

        auto on_console(const TCHAR* command) -> void
        {
            static const std::wstring prefix = STR("__TWF_Internal_WeaponHostEnsure");
            static const std::wstring release_prefix = STR("__TWF_Internal_WeaponHostRelease");
            if (!command) return;
            const std::wstring text{ command };
            if (text.rfind(release_prefix, 0) == 0)
            {
                // Keep the world-lifetime native save observer alive after
                // pilot exit so manual/autosave while on foot can commit the
                // in-memory weapon working bank. Map teardown still unbinds.
                if (clear_binding(false, false)) Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] weapon inventory runtime binding released; save observer retained\n"));
                return;
            }
            if (text.rfind(prefix, 0) != 0 || text.size() <= prefix.size() || text[prefix.size()] != L' ') return;
            const TCHAR* hex = command + prefix.size() + 1;
            TCHAR* end{};
            const unsigned long long raw_owner = std::wcstoull(hex, &end, 16);
            if (end == hex || raw_owner == 0)
            {
                Output::send<LogLevel::Warning>(STR("[TadpoleWeaponFramework] weapon inventory probe bad owner address\n"));
                return;
            }
            // Lua supplies the exact retained host for this vehicle as an
            // optional second hexadecimal address. Multiple Ray hosts can now
            // coexist for the whole world lifetime, so never pick an arbitrary
            // first actor from FindAllOf.
            unsigned long long raw_host = 0;
            const TCHAR* host_cursor = end;
            while (host_cursor && *host_cursor == L' ') ++host_cursor;
            TCHAR* host_end{};
            if (host_cursor && *host_cursor)
            {
                raw_host = std::wcstoull(host_cursor, &host_end, 16);
                if (host_end == host_cursor) raw_host = 0;
            }
            unsigned long long raw_save = 0;
            const TCHAR* save_cursor = (host_end && *host_end) ? host_end : host_cursor;
            while (save_cursor && *save_cursor == L' ') ++save_cursor;
            if (save_cursor && *save_cursor)
            {
                TCHAR* save_end{};
                raw_save = std::wcstoull(save_cursor, &save_end, 16);
                if (save_end == save_cursor) raw_save = 0;
            }
            auto* owner = reinterpret_cast<AActor*>(static_cast<uintptr_t>(raw_owner));
            if (m_boundInventoryHostActor.Get() && m_followedPilotActor.Get() != owner)
            {
                Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] weapon inventory pilot changed; discarding previous runtime binding\n"));
                clear_binding();
            }
            m_followedPilotActor = owner;
            // UE4SS dispatches a global console command to several executor
            // objects. The first callback binds the actor; repeats still refresh
            // the carrier reference above but do not bind a second time.
            if (m_boundInventoryHostActor.Get())
            {
                if (raw_host != 0 && raw_save != 0)
                {
                    refresh_save_started_delegate(
                        reinterpret_cast<AActor*>(static_cast<uintptr_t>(raw_host)),
                        reinterpret_cast<UObject*>(static_cast<uintptr_t>(raw_save)));
                }
                return;
            }
            if (raw_host == 0)
            {
                Output::send<LogLevel::Warning>(STR("[TadpoleWeaponFramework] retained weapon host address missing; binding refused\n"));
                return;
            }
            auto* requested_host = reinterpret_cast<AActor*>(static_cast<uintptr_t>(raw_host));
            if (!resolve_classes() || !bind_requested_host(owner, requested_host))
            {
                Output::send<LogLevel::Warning>(STR("[TadpoleWeaponFramework] requested retained host 0x{:x} is unavailable\n"), raw_host);
                return;
            }
            if (raw_save != 0)
            {
                bind_save_started_delegate(requested_host, reinterpret_cast<UObject*>(static_cast<uintptr_t>(raw_save)));
            }
        }

        auto install() -> void
        {
            static const auto command_hook = RegisterProcessConsoleExecGlobalPreCallback(
                [](TCallbackIterationData<bool>&, UObject*, const TCHAR* command, FOutputDevice&, UObject*) {
                    NativeWeaponInventoryBindingRuntime::get().on_console(command);
                },
                FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("WeaponInventoryHostCommand") });
            static const auto tick_hook = RegisterEngineTickPostCallback(
                [](TCallbackIterationData<void>&, UEngine*, float, bool) {
                    auto& driver = NativeWeaponInventoryBindingRuntime::get();
                    // Retained hosts are inactive while the player is out of
                    // the vehicle. Only an explicit Lua pilot binding may bind
                    // one; scanning here would attach to an arbitrary Ray.
                    driver.report_assignment_if_ready();
                    driver.follow_bound_pilot_actor();
                },
                FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("WeaponInventoryHostTick") });
            static const auto map_hook = RegisterLoadMapPostCallback(
                [](TCallbackIterationData<bool>&, UEngine*, FWorldContext&, FURL, UPendingNetGame*, FString&) {
                    NativeWeaponInventoryBindingRuntime::get().reset();
                },
                FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("WeaponInventoryHostMapReset") });
            // Clear before the old world starts tearing down. Waiting for the
            // post-load hook leaves raw pointers live while Actors are being
            // destroyed and the inventory subsystem is carrying SaveHandle
            // state into the next map.
            static const auto map_pre_hook = RegisterLoadMapPreCallback(
                [](TCallbackIterationData<bool>&, UEngine*, FWorldContext&, FURL, UPendingNetGame*, FString&) {
                    auto& driver = NativeWeaponInventoryBindingRuntime::get();
                    driver.m_mapTransitionPending = true;
                    const bool had_binding = driver.clear_binding(true);
                    Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] weapon inventory hosts cleared before map change (bound={})\n"), had_binding);
                    // Keep Tick from rediscovering the doomed Actor before the
                    // post-load reset runs.
                    driver.m_restoredHostSearched = true;
                },
                FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("WeaponInventoryHostMapPreClear") });
            static const auto save_event_hook = RegisterProcessEventPostCallback(
                [](TCallbackIterationData<void>&, UObject* context, UFunction* function, void* params) {
                    NativeWeaponInventoryBindingRuntime::get().on_process_event_post(context, function, params);
                },
                FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("WeaponInventoryNativeSaveEvent") });
            (void)command_hook; (void)tick_hook; (void)map_pre_hook; (void)map_hook; (void)save_event_hook;
        }

        auto empty_inventory(UObject* inventory) -> void
        {
            if (!inventory) return;
            if (auto* remove_all = inventory->GetFunctionByNameInChain(STR("RemoveAll")))
            {
                inventory->ProcessEvent(remove_all, nullptr);
            }
        }

        auto empty_all_live_host_inventories() -> void
        {
            // All Ray/Haul hosts now persist until the world is destroyed. Clear
            // every one before teardown, including dormant hosts from earlier
            // vehicle exits, using only the game's reflected no-argument
            // UFUNCTION (no unavailable UE4SS virtual helpers).
            for (const TCHAR* class_name : {
                STR("BP_TWFWeaponInventoryHost_Ray_C"),
                STR("BP_TWFWeaponInventoryHost_Haul_C")
            })
            {
                std::vector<UObject*> existing;
                UObjectGlobals::FindAllOf(class_name, existing);
                for (UObject* candidate : existing)
                {
                    auto* actor = static_cast<AActor*>(candidate);
                    if (!actor) continue;
                    auto inventories = actor->GetComponentsByClass(m_preloadedInventoryComponentClass);
                    if (inventories.Num() > 0) empty_inventory(inventories[0]);
                }
            }
            empty_inventory(m_boundInventoryComponent.Get());
        }

        auto clear_binding(bool empty_native_inventory = false, bool unbind_save = true) -> bool
        {
            const bool had_binding = m_boundInventoryHostActor.Get() != nullptr || m_followedPilotActor.Get() != nullptr;
            if (unbind_save) unbind_save_started_delegate(had_binding);
            // Normal pilot exit lets Lua flush/empty the host itself. Direct
            // map changes bypass that Lua pump, so the pre-load path explicitly
            // asks for the reflected game RemoveAll here. The native inventory
            // subsystem forbids destroying a non-empty owner during teardown.
            if (empty_native_inventory) empty_all_live_host_inventories();
            if (UObject* interaction = m_boundInventoryInteractionComponent.Get())
            {
                if (m_inventoryOwnerProperty)
                {
                    void* address = m_inventoryOwnerProperty->ContainerPtrToValuePtr<void>(interaction);
                    auto** value = reinterpret_cast<UObject**>(address);
                    if (value) *value = nullptr;
                }
            }
            m_boundInventoryHostActor.Reset();
            m_followedPilotActor.Reset();
            m_boundInventoryComponent.Reset();
            m_boundInventoryInteractionComponent.Reset();
            m_inventoryOwnerProperty = nullptr;
            m_lastReportedInventoryId = -2;
            m_restoredHostSearched = false;
            return had_binding;
        }

        auto reset() -> void
        {
            clear_binding();
            m_classRetryFramesRemaining = 0;
            m_mapTransitionPending = false;
        }
    };

}

namespace twf_native
{
    void install_weapon_inventory_binding()
    {
        NativeWeaponInventoryBindingRuntime::get().install();
    }
}
