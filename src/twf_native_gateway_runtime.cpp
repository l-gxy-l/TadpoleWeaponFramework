#include "twf_native_gateway_runtime.hpp"
#include "twf_native_gateway_v1.h"

#include <LuaLibrary.hpp>
#include <DynamicOutput/Output.hpp>
#include <Unreal/Hooks/Hooks.hpp>
#include <Unreal/UObject.hpp>

#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <mutex>
#include <sstream>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

using namespace RC;
using namespace RC::Unreal;
using namespace RC::Unreal::Hook;

namespace
{
    constexpr size_t kSeenRequestCapacity = 4096;
    constexpr uint32_t kEventsPerTick = 128;
    constexpr const char* kLuaModName = "TadpoleWeaponFramework";

    auto set_lua_int32(const std::string& name, int32_t value) -> bool
    {
        LuaLibrary::ReturnValue result{};
        LuaLibrary::set_script_variable_int32(kLuaModName, name.c_str(), value, result);
        return result.status == LuaLibrary::ExportedFunctionStatus::SUCCESS;
    }

    auto set_lua_detail(const std::string& name, const char* detail) -> bool
    {
        LuaLibrary::DefaultDataStruct data{};
        data.data1_type = LuaLibrary::DefaultDataType::ConstCharPtr;
        data.data1.as_string = detail ? detail : "";
        LuaLibrary::ReturnValue result{};
        LuaLibrary::set_script_variable_default_data(kLuaModName, name.c_str(), data, result);
        return result.status == LuaLibrary::ExportedFunctionStatus::SUCCESS;
    }

    auto decode_hex(const std::wstring& text, std::vector<uint8_t>& out) -> bool
    {
        out.clear();
        if (text == STR("-") || text.empty()) return true;
        if ((text.size() & 1u) != 0 || text.size() / 2 > TWF_GATEWAY_EVENT_PAYLOAD_MAX) return false;
        out.reserve(text.size() / 2);
        auto nibble = [](wchar_t ch) -> int
        {
            if (ch >= L'0' && ch <= L'9') return ch - L'0';
            if (ch >= L'a' && ch <= L'f') return ch - L'a' + 10;
            if (ch >= L'A' && ch <= L'F') return ch - L'A' + 10;
            return -1;
        };
        for (size_t i = 0; i < text.size(); i += 2)
        {
            const int hi = nibble(text[i]), lo = nibble(text[i + 1]);
            if (hi < 0 || lo < 0) return false;
            out.push_back(static_cast<uint8_t>((hi << 4) | lo));
        }
        return true;
    }

    auto encode_hex(const uint8_t* data, uint32_t size) -> std::string
    {
        static constexpr char digits[] = "0123456789abcdef";
        std::string out;
        out.resize(static_cast<size_t>(size) * 2);
        for (uint32_t i = 0; i < size; ++i)
        {
            out[i * 2] = digits[data[i] >> 4];
            out[i * 2 + 1] = digits[data[i] & 0x0f];
        }
        return out;
    }

    auto wide_to_ascii(const std::wstring& value) -> std::string
    {
        std::string out;
        out.reserve(value.size());
        for (wchar_t ch : value) out.push_back(ch >= 0 && ch <= 0x7f ? static_cast<char>(ch) : '?');
        return out;
    }

    auto receipt_global(uint64_t request_id, const char* suffix) -> std::string
    {
        return "__TWF_GatewayReceipt_" + std::to_string(request_id) + suffix;
    }

    auto publish_receipt(uint64_t request_id, int32_t status, uint64_t token, uint64_t handle, const char* detail) -> void
    {
        // UE4SS owns the real Lua state. Write through its exported LuaLibrary
        // functions rather than touching a header-inline shared container
        // whose DLL-local copy is not the container UE4SS actually reads.
        bool ok = set_lua_int32(receipt_global(request_id, "_status"), status);
        const uint32_t token_lo = static_cast<uint32_t>(token);
        const uint32_t token_hi = static_cast<uint32_t>(token >> 32);
        const uint32_t handle_lo = static_cast<uint32_t>(handle);
        const uint32_t handle_hi = static_cast<uint32_t>(handle >> 32);
        ok = set_lua_int32(receipt_global(request_id, "_tokenLo"), static_cast<int32_t>(token_lo)) && ok;
        if (token_hi != 0) ok = set_lua_int32(receipt_global(request_id, "_tokenHi"), static_cast<int32_t>(token_hi)) && ok;
        ok = set_lua_int32(receipt_global(request_id, "_handleLo"), static_cast<int32_t>(handle_lo)) && ok;
        if (handle_hi != 0) ok = set_lua_int32(receipt_global(request_id, "_handleHi"), static_cast<int32_t>(handle_hi)) && ok;
        if (detail && detail[0] != '\0')
        {
            ok = set_lua_detail(receipt_global(request_id, "_detail"), detail) && ok;
        }
        if (!ok)
        {
            Output::send<LogLevel::Warning>(STR("[TadpoleWeaponFramework] native Gateway receipt publish failed request={} (TWF Lua globals not prepared or TWF Lua not started)\n"), request_id);
        }
    }
}

class TwfNativeGatewayRuntimeImpl
{
    std::unordered_map<uint64_t, std::wstring> m_sinks;
    std::unordered_set<std::string> m_seen;
    std::deque<std::string> m_seen_order;
    std::unordered_set<uint64_t> m_unsunk_logged;
    bool m_map_transition{};

    auto discard_pending_events() -> uint32_t
    {
        uint32_t discarded = 0;
        for (uint32_t i = 0; i < 1024; ++i)
        {
            TwfGatewayEventV1 event{};
            event.struct_size = sizeof(event);
            if (TwfGatewayPollEventV1(&event) != TWF_GATEWAY_OK) break;
            ++discarded;
        }
        return discarded;
    }

    auto first_time(const std::string& key) -> bool
    {
        if (!m_seen.insert(key).second) return false;
        m_seen_order.push_back(key);
        if (m_seen_order.size() > kSeenRequestCapacity)
        {
            m_seen.erase(m_seen_order.front());
            m_seen_order.pop_front();
        }
        return true;
    }

    auto handle_invoke(const std::wstring& rest) -> void
    {
        std::wistringstream input(rest);
        unsigned long long request_id{}, op{};
        std::wstring backend_id, payload_hex;
        if (!(input >> request_id >> op >> backend_id >> payload_hex)) return;
        const std::string id = wide_to_ascii(backend_id);
        // UE4SS dispatches console commands to multiple executors. Deduplicate
        // per backend; request ids are only required to be unique per Provider.
        if (!first_time(id + "#" + std::to_string(request_id))) return;

        uint64_t token = 0;
        const int32_t found = TwfGatewayFindBackendByIdV1(id.c_str(), &token);
        if (found != TWF_GATEWAY_OK)
        {
            publish_receipt(request_id, found, 0, 0, "backend_not_found");
            return;
        }
        std::vector<uint8_t> payload;
        if (!decode_hex(payload_hex, payload))
        {
            publish_receipt(request_id, TWF_GATEWAY_INVALID_ARGUMENT, token, 0, "invalid_payload_hex");
            return;
        }
        TwfGatewayRequestV1 request{};
        request.struct_size = sizeof(request);
        request.abi_version = TWF_GATEWAY_ABI_VERSION;
        request.request_id = request_id;
        request.backend_token = token;
        request.op = static_cast<uint32_t>(op);
        request.provider_id = id.c_str();
        request.payload = payload.empty() ? nullptr : payload.data();
        request.payload_size = static_cast<uint32_t>(payload.size());
        TwfGatewayReceiptV1 receipt{};
        receipt.struct_size = sizeof(receipt);
        const int32_t result = TwfGatewayInvokeV1(&request, &receipt);
        publish_receipt(request_id, result, receipt.backend_token ? receipt.backend_token : token,
            receipt.backend_handle, receipt.detail);
    }

    auto handle_bind(const std::wstring& rest) -> void
    {
        std::wistringstream input(rest);
        unsigned long long request_id{};
        std::wstring backend_id, mod_name;
        if (!(input >> request_id >> backend_id >> mod_name)) return;
        if (!first_time("bind#" + wide_to_ascii(backend_id) + "#" + std::to_string(request_id))) return;
        uint64_t token = 0;
        const int32_t found = TwfGatewayFindBackendByIdV1(wide_to_ascii(backend_id).c_str(), &token);
        if (found != TWF_GATEWAY_OK)
        {
            publish_receipt(request_id, found, 0, 0, "backend_not_found");
            return;
        }
        m_sinks[token] = mod_name;
        publish_receipt(request_id, TWF_GATEWAY_OK, token, token, "");
        Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native Gateway sink bound backend={} token={} mod={}\n"),
            backend_id, token, mod_name);
    }

public:
    auto install() -> void
    {
        static const auto console_hook = RegisterProcessConsoleExecGlobalPreCallback(
            [](TCallbackIterationData<bool>&, UObject*, const TCHAR* command, FOutputDevice&, UObject*)
            {
                TwfNativeGatewayRuntime::get().on_console(command);
            }, FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("NativeGatewayConsole") });
        static const auto tick_hook = RegisterEngineTickPostCallback(
            [](TCallbackIterationData<void>&, UEngine*, float, bool)
            {
                TwfNativeGatewayRuntime::get().drain_events();
            }, FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("NativeGatewayEventDrain") });
        static const auto map_pre_hook = RegisterLoadMapPreCallback(
            [](TCallbackIterationData<bool>&, UEngine*, FWorldContext&, FURL, UPendingNetGame*, FString&)
            {
                TwfNativeGatewayRuntime::get().begin_map_transition();
            }, FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("NativeGatewayMapPre") });
        static const auto map_post_hook = RegisterLoadMapPostCallback(
            [](TCallbackIterationData<bool>&, UEngine*, FWorldContext&, FURL, UPendingNetGame*, FString&)
            {
                TwfNativeGatewayRuntime::get().end_map_transition();
            }, FCallbackOptions{ false, true, STR("TadpoleWeaponFramework"), STR("NativeGatewayMapPost") });
        (void)console_hook;
        (void)tick_hook;
        (void)map_pre_hook;
        (void)map_post_hook;
        Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native Gateway runtime online (GameThread invoke + bounded event drain)\n"));
    }

    auto on_console(const wchar_t* command) -> void
    {
        if (!command) return;
        const std::wstring text{command};
        static const std::wstring invoke_prefix = STR("__TWF_Internal_GatewayInvoke ");
        static const std::wstring bind_prefix = STR("__TWF_Internal_GatewayBindSink ");
        if (text.rfind(invoke_prefix, 0) == 0) handle_invoke(text.substr(invoke_prefix.size()));
        else if (text.rfind(bind_prefix, 0) == 0) handle_bind(text.substr(bind_prefix.size()));
    }

    auto drain_events() -> void
    {
        if (m_map_transition)
        {
            discard_pending_events();
            return;
        }
        for (uint32_t drained = 0; drained < kEventsPerTick; ++drained)
        {
            TwfGatewayEventV1 event{};
            event.struct_size = sizeof(event);
            if (TwfGatewayPollEventV1(&event) != TWF_GATEWAY_OK) return;
            const auto sink = m_sinks.find(event.backend_token);
            if (sink == m_sinks.end())
            {
                if (m_unsunk_logged.insert(event.backend_token).second)
                {
                    Output::send<LogLevel::Warning>(STR("[TadpoleWeaponFramework] native Gateway dropped event for unsunk backend token={}\n"),
                        event.backend_token);
                }
                continue;
            }
            const std::string payload = encode_hex(event.payload, event.payload_size);
            std::string script =
                "local f=rawget(_G,'TWFGatewayEvent');if type(f)~='function' then print('[TadpoleWeaponFramework] native Gateway event sink missing TWFGatewayEvent');return false end;"
                "local ok,res=xpcall(f,debug.traceback,";
            script += std::to_string(event.backend_token) + "," + std::to_string(event.type) + ","
                + std::to_string(event.event_code) + "," + std::to_string(event.request_id) + ","
                + std::to_string(event.backend_handle) + ",\"" + payload + "\");"
                "if not ok then print('[TadpoleWeaponFramework] native Gateway event callback failed: '..tostring(res)) end;return ok";
            char output[1024]{};
            const std::string mod_name = wide_to_ascii(sink->second);
            const char* error = RC::LuaLibrary::execute_lua_in_mod(mod_name.c_str(), script.c_str(), output);
            if (error)
            {
                Output::send<LogLevel::Warning>(STR("[TadpoleWeaponFramework] native Gateway event dispatch failed sink={}\n"), sink->second);
                m_unsunk_logged.insert(event.backend_token);
            }
        }
    }

    auto begin_map_transition() -> void
    {
        m_map_transition = true;
        const uint32_t discarded = discard_pending_events();
        Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native Gateway event dispatch paused for map transition (discarded={})\n"), discarded);
    }

    auto end_map_transition() -> void
    {
        const uint32_t discarded = discard_pending_events();
        m_map_transition = false;
        Output::send<LogLevel::Normal>(STR("[TadpoleWeaponFramework] native Gateway event dispatch resumed after map load (discarded={})\n"), discarded);
    }
};

namespace
{
    auto runtime_impl() -> TwfNativeGatewayRuntimeImpl&
    {
        static TwfNativeGatewayRuntimeImpl instance;
        return instance;
    }
}

TwfNativeGatewayRuntime& TwfNativeGatewayRuntime::get()
{
    static TwfNativeGatewayRuntime instance;
    return instance;
}

auto TwfNativeGatewayRuntime::install() -> void { runtime_impl().install(); }
auto TwfNativeGatewayRuntime::on_console(const wchar_t* command) -> void { runtime_impl().on_console(command); }
auto TwfNativeGatewayRuntime::drain_events() -> void { runtime_impl().drain_events(); }
auto TwfNativeGatewayRuntime::begin_map_transition() -> void { runtime_impl().begin_map_transition(); }
auto TwfNativeGatewayRuntime::end_map_transition() -> void { runtime_impl().end_map_transition(); }
