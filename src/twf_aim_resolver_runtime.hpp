#pragma once

namespace RC::Unreal
{
    class UObject;
}

// Game-thread owner of the native AutoAim poll. It reads UE objects through
// reflection, feeds visibility-filtered creatures into the pure C ABI resolver,
// and publishes per-slot results back to the framework Lua state only when the
// selected target or direction changes.
class TwfAimResolverRuntime
{
public:
    static auto get() -> TwfAimResolverRuntime&;
    auto install() -> void;
    auto on_constructed(RC::Unreal::UObject* object) -> void;
    auto on_tick(float delta_seconds) -> void;
    auto reset_for_map() -> void;
    auto on_console(const wchar_t* command) -> void;
};
