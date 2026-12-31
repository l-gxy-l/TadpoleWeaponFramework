#pragma once

// GameThread glue between TWF's C ABI Gateway, its internal Lua console
// transport, and per-backend UE4SS Lua event sinks.
class TwfNativeGatewayRuntime
{
public:
    static auto get() -> TwfNativeGatewayRuntime&;
    auto install() -> void;
    auto on_console(const wchar_t* command) -> void;
    auto drain_events() -> void;
    auto begin_map_transition() -> void;
    auto end_map_transition() -> void;
};
