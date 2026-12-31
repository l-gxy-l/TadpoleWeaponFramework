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
#include "twf_native_drivers.hpp"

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


namespace
{
    constexpr const char* kLuaModName = "TadpoleWeaponFramework";

    // The DLL owns only physical input edges. Thresholds, charge effects,
    // cooldowns and projectile behavior stay in Lua/projectile providers.
    class InputEventBridge final : public RC::CppUserModBase
    {
    private:
        std::thread m_thread{};
        std::atomic<DWORD> m_thread_id{};
        HHOOK m_keyboard_hook{};
        HHOOK m_mouse_hook{};
        DWORD m_process_id{};
        std::array<std::atomic_bool, 256> m_active{};
        std::atomic_bool m_modal_escape_blocked{};
        // Low-level hook thread only, same ownership pattern as OmniManeuver.
        bool m_escape_suppressed[256]{};
        struct PendingInput { unsigned int vk; bool down; };
        std::mutex m_pending_mutex{};
        std::deque<PendingInput> m_pending{};
        inline static InputEventBridge* m_instance{};

        static auto instance() -> InputEventBridge*
        {
            return m_instance;
        }

        auto foreground_belongs_to_game() const -> bool
        {
            const HWND foreground = ::GetForegroundWindow();
            if (!foreground)
            {
                return false;
            }
            DWORD owner{};
            ::GetWindowThreadProcessId(foreground, &owner);
            return owner == m_process_id;
        }

        auto deliver_to_lua(unsigned int vk, bool down) -> void
        {
            // The low-level hook thread only records the physical edge. The
            // engine Tick posthook drains it on GameThread and executes Lua
            // there, serializing with all framework game-thread callbacks.
            std::lock_guard lock{m_pending_mutex};
            m_pending.push_back(PendingInput{vk, down});
        }

        auto drain_to_lua() -> void
        {
            std::deque<PendingInput> pending;
            {
                std::lock_guard lock{m_pending_mutex};
                pending.swap(m_pending);
            }
            static std::atomic_uint failures{ 0 };
            for (const auto& edge : pending)
            {
            // Never let a Lua callback error escape into UE4SS's broken
            // execute_lua_in_mod error formatter (strlen(NULL) in this build).
            // xpcall keeps the error inside Lua and prints the real traceback
            // into UE4SS.log so the next failure is diagnosable.
            auto script = std::string("local f=rawget(_G,'TWFNativeInputEvent');"
                "if type(f)~='function' then print('[TadpoleWeaponFramework] native input dispatch failed: TWFNativeInputEvent is '..type(f)); return false end;"
                "local ok,result=xpcall(f,debug.traceback,")
                + std::to_string(edge.vk) + (edge.down ? ",1);" : ",0);")
                + "if not ok then print('[TadpoleWeaponFramework] native input callback failed: '..tostring(result)) end;return ok";
            char output[512]{};
            const char* error = RC::LuaLibrary::execute_lua_in_mod(kLuaModName, script.c_str(), output);
            if (error)
            {
                if (failures.fetch_add(1, std::memory_order_relaxed) < 3)
                {
                    Output::send<LogLevel::Warning>(STR("[TadpoleWeaponFramework] native input dispatch failed (count={})\n"),
                        failures.load(std::memory_order_relaxed));
                }
            }
            }
        }

        auto transition(unsigned int vk, bool down) -> bool
        {
            if (vk == 0 || vk > 255)
            {
                return false;
            }

            auto& active = m_active[vk];
            if (down)
            {
                if (!foreground_belongs_to_game())
                {
                    return false;
                }
                // Repeat key-down messages must never extend a hold or restart a shot.
                if (active.exchange(true, std::memory_order_acq_rel))
                {
                    return true;
                }
                deliver_to_lua(vk, true);
                return true;
            }

            if (!active.exchange(false, std::memory_order_acq_rel))
            {
                return false;
            }
            // Always deliver the release of a key whose press belonged to the game.
            // Alt-tabbing while holding must not leave a permanently charged weapon.
            deliver_to_lua(vk, false);
            return true;
        }

        static auto CALLBACK keyboard_proc(int code, WPARAM w_param, LPARAM l_param) -> LRESULT
        {
            if (code == HC_ACTION && instance())
            {
                const auto* key = reinterpret_cast<const KBDLLHOOKSTRUCT*>(l_param);
                const bool down = w_param == WM_KEYDOWN || w_param == WM_SYSKEYDOWN;
                const bool up = w_param == WM_KEYUP || w_param == WM_SYSKEYUP;
                if (down || up)
                {
                    auto* self = instance();
                    const unsigned int vk = key->vkCode;
                    const bool owned = self->transition(vk, down);
                    bool suppress = false;
                    if (down)
                    {
                        if (owned && vk == VK_ESCAPE && self->m_modal_escape_blocked.load(std::memory_order_acquire))
                        {
                            self->m_escape_suppressed[vk] = true;
                            suppress = true;
                        }
                    }
                    else
                    {
                        suppress = self->m_escape_suppressed[vk];
                        self->m_escape_suppressed[vk] = false;
                    }
                    if (suppress)
                    {
                        // Return without CallNextHookEx: the game never receives
                        // either the press or its matched release. Lua already
                        // got the edge above, exactly like OmniManeuver keys.
                        return 1;
                    }
                }
            }
            return ::CallNextHookEx(nullptr, code, w_param, l_param);
        }

        static auto CALLBACK mouse_proc(int code, WPARAM w_param, LPARAM l_param) -> LRESULT
        {
            if (code == HC_ACTION && instance())
            {
                const auto* mouse = reinterpret_cast<const MSLLHOOKSTRUCT*>(l_param);
                switch (w_param)
                {
                case WM_LBUTTONDOWN: instance()->transition(VK_LBUTTON, true); break;
                case WM_LBUTTONUP: instance()->transition(VK_LBUTTON, false); break;
                case WM_RBUTTONDOWN: instance()->transition(VK_RBUTTON, true); break;
                case WM_RBUTTONUP: instance()->transition(VK_RBUTTON, false); break;
                case WM_MBUTTONDOWN: instance()->transition(VK_MBUTTON, true); break;
                case WM_MBUTTONUP: instance()->transition(VK_MBUTTON, false); break;
                case WM_XBUTTONDOWN:
                case WM_XBUTTONUP:
                {
                    const unsigned int button = GET_XBUTTON_WPARAM(mouse->mouseData);
                    const unsigned int vk = button == XBUTTON1 ? VK_XBUTTON1 : VK_XBUTTON2;
                    instance()->transition(vk, w_param == WM_XBUTTONDOWN);
                    break;
                }
                default: break;
                }
            }
            return ::CallNextHookEx(nullptr, code, w_param, l_param);
        }

        auto hook_loop() -> void
        {
            m_thread_id.store(::GetCurrentThreadId(), std::memory_order_release);
            m_keyboard_hook = ::SetWindowsHookExW(WH_KEYBOARD_LL, keyboard_proc, ::GetModuleHandleW(nullptr), 0);
            m_mouse_hook = ::SetWindowsHookExW(WH_MOUSE_LL, mouse_proc, ::GetModuleHandleW(nullptr), 0);
            if (!m_keyboard_hook || !m_mouse_hook)
            {
                const DWORD error = ::GetLastError();
                Output::send<LogLevel::Error>(STR("[TadpoleWeaponFramework] native input hook installation failed (win32={:#x}, keyboard={}, mouse={})\n"),
                    error, reinterpret_cast<uintptr_t>(m_keyboard_hook), reinterpret_cast<uintptr_t>(m_mouse_hook));
                if (m_keyboard_hook) ::UnhookWindowsHookEx(m_keyboard_hook);
                if (m_mouse_hook) ::UnhookWindowsHookEx(m_mouse_hook);
                m_keyboard_hook = m_mouse_hook = nullptr;
                return;
            }

            Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native event input online (keyboard+mouse, no polling)\n"));
            MSG message{};
            while (::GetMessageW(&message, nullptr, 0, 0) > 0)
            {
                ::TranslateMessage(&message);
                ::DispatchMessageW(&message);
            }
            ::UnhookWindowsHookEx(m_keyboard_hook);
            ::UnhookWindowsHookEx(m_mouse_hook);
            m_keyboard_hook = m_mouse_hook = nullptr;
            m_thread_id.store(0, std::memory_order_release);
        }

    public:
        InputEventBridge()
        {
            ModName = STR("TadpoleWeaponFramework");
            ModVersion = STR("0.51.0-probe.46");
            ModDescription = STR("Event-driven keyboard and mouse edge bridge for TadpoleWeaponFramework");
            ModAuthors = STR("l-gxy-l");
            m_process_id = ::GetCurrentProcessId();
            m_instance = this;
        }

        ~InputEventBridge() override
        {
            const DWORD thread_id = m_thread_id.load(std::memory_order_acquire);
            if (thread_id)
            {
                ::PostThreadMessageW(thread_id, WM_QUIT, 0, 0);
            }
            if (m_thread.joinable())
            {
                m_thread.join();
            }
            if (instance() == this)
            {
                m_instance = nullptr;
            }
        }

        auto on_unreal_init() -> void override
        {
            twf_native::install_progress_bar_driver();
            twf_native::install_arc_mask_driver();
            twf_native::install_weapon_inventory_binding();
            TwfAimResolverRuntime::get().install();
            TwfNativeGatewayRuntime::get().install();
            static const auto modal_escape_console = RegisterProcessConsoleExecGlobalPreCallback(
                [](TCallbackIterationData<bool>&, UObject*, const TCHAR* command, FOutputDevice&, UObject*) {
                    static const std::wstring prefix = STR("__TWF_Internal_SetModalEscapeBlock");
                    if (!command || !m_instance) return;
                    const std::wstring text{ command };
                    if (text.rfind(prefix, 0) != 0 || text.size() <= prefix.size() || text[prefix.size()] != L' ') return;
                    const unsigned long long value = std::wcstoull(command + prefix.size() + 1, nullptr, 10);
                    m_instance->m_modal_escape_blocked.store(value != 0, std::memory_order_release);
                },
                FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("ModalEscapeInputBlock") });
            (void)modal_escape_console;
            static const auto input_dispatch_hook = RegisterEngineTickPostCallback(
                [](TCallbackIterationData<void>&, UEngine*, float, bool) {
                    if (m_instance) m_instance->drain_to_lua();
                },
                FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("InputEventDispatch") });
            (void)input_dispatch_hook;
            m_thread = std::thread([this]() { hook_loop(); });
        }
    };
}

#define TWF_NATIVE_INPUT_API __declspec(dllexport)
extern "C"
{
    TWF_NATIVE_INPUT_API RC::CppUserModBase* start_mod()
    {
        return new InputEventBridge();
    }

    TWF_NATIVE_INPUT_API void uninstall_mod(RC::CppUserModBase* mod)
    {
        delete mod;
    }
}
