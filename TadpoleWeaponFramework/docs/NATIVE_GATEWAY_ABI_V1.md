# TWF Native Gateway ABI v1

Header: `include/twf_native_gateway_v1.h`. `dlls/main.dll` exports these C symbols:

```text
TwfGatewayAbiVersionV1() -> uint32
TwfGatewayFindBackendByIdV1(backend_id, &backend_token) -> status
TwfGatewayGetBackendIdV1(backend_token, out_id, capacity) -> status
TwfGatewayRegisterBackendV1(descriptor, &backend_token) -> status
TwfGatewayUnregisterBackendV1(backend_token) -> status
TwfGatewayInvokeV1(request, &receipt) -> status
TwfGatewayPublishEventV1(token, type, event_code, request_id, backend_handle, payload, size)
TwfGatewayPollEventV1(&event) -> status
TwfGatewayPendingEventCountV1() -> uint32
```

The gateway is wired into TWF's native runtime and Lua client, and is the stable boundary for native projectile backends. `ProtonBarrageModule v1.0.0` (Proton Barrage, formerly developed under the Syn main-battery prototype name) uses backend ID `protonbarrage` and launches through this Gateway; Provider v2 direct-fire behavior remains compatible.

- All structures begin with `struct_size`; descriptors/requests also carry `abi_version=1`. Callers zero-init, set `struct_size=sizeof`, and pass owned buffers. ABI mismatch is rejected.
- Backend IDs are unique, non-empty UTF-8/ASCII strings under 32 bytes. Registration returns an opaque token. Unregister invokes optional shutdown and removes stale queued events.
- `Invoke` is synchronous and must run on GameThread. Gateway validates envelope and routes to the backend callback. Receipt always echoes requestId/backend token; positive/zero backend result follows the status enum; `backend_handle` is backend-local.
- `PublishEvent` copies payload into a bounded FIFO (512). Backend cannot retain pointer after return. `PollEvent` returns pointer valid only until next poll/unregister; game thread copies/dispatches to Lua.
- Payload is binary opaque at gateway layer. Standard operations use enum values; backend-specific ops start at 0x10000. Higher layers own typed schemas for Launch/Beam/Guided.
- Queue overflow returns `TWF_GATEWAY_QUEUE_FULL`; backend must respect it. No blocking wait or cross-thread Lua call is introduced by gateway.
- Capability bits: `CAP_LAUNCH`, `CAP_START_CONTINUOUS`, `CAP_GUIDED`, `CAP_STOP`, `CAP_BACKEND_EVENTS`. Backend lookup by stable ID lets Lua requests omit an opaque native token; reverse lookup allows token-only events to route to the registered sink.

## Lua transport and receipts

UE4SS Lua has no FFI into another mod's DLL, so TWF uses one private GameThread console transport into its own gateway runtime:

```text
__TWF_Internal_GatewayInvoke <requestId> <op> <backendId> <payloadHex|->
__TWF_Internal_GatewayBindSink <requestId> <backendId> <luaModName>
```

- The transport is only the Lua-to-TWF-DLL edge. It resolves `backendId`, validates op/hex/payload, calls `TwfGatewayInvokeV1`, and returns the C ABI receipt. UE4SS can deliver a console command to multiple executors; the runtime deduplicates `(backendId, requestId)`.
- Request IDs must be unique per backend for the process lifetime. Payload is lowercase/uppercase hex or `-` for empty. Maximum payload is 65536 bytes.
- Receipt is written synchronously by UE4SS exported `LuaLibrary::set_script_variable_int32` / `set_script_variable_default_data` into the real TWF Lua state, before the console callback returns. `native_gateway.lua` prepares and then reads/deletes these per-request globals: `__TWF_GatewayReceipt_<id>_status`, `_tokenLo`, `_tokenHi`, `_handleLo`, `_handleHi`, and table `_detail = {data1=<UTF-8 detail>}`. Token/handle are unsigned low/high 32-bit words; high globals are prepared as 0 and written only when nonzero. Status 0 is OK. Do not write `LuaMod::m_shared_lua_variables` directly: that header-inline container is not guaranteed to be the same instance across TWF DLL and UE4SS.dll. The old shared-variable receipt is not a fallback.
- `BindSink` maps a backend token to one UE4SS Lua mod. It is a startup/configuration edge, not per-shot. On GameThread `EngineTickPost`, TWF drains at most 128 Gateway events and calls that sink mod's `_G.TWFGatewayEvent(backendToken,eventType,eventCode,requestId,backendHandle,payloadHex)`. No other thread or EventLoop thread calls sink Lua.
- `LoadMapPre` pauses Gateway event-to-Lua dispatch and discards pending/stale events. During map loading every tick drains into discard; `LoadMapPost` discards any transition-produced events before resuming. Backend registrations/sinks stay alive, so the first post-load events resume on the next GameThread tick. This prevents `execute_lua_in_mod` from entering a Lua state that is being replaced/torn down during a map transition.
- Backend `PublishEvent` may occur during Invoke or from GameThread-native code; it only copies into the bounded queue. Cross-thread producers must marshal to GameThread before publishing, matching existing native event rules.

## Native backend discovery

TWF and Proton Barrage both package `main.dll`, so code must not resolve the Gateway through an ambiguous same-name import. A native backend locates the loaded module whose full path is under `Mods\TadpoleWeaponFramework\` (for example `EnumProcessModules` + `GetModuleFileNameW` + `GetProcAddress`) and caches the function pointers while that module remains loaded. Register from GameThread after UE4SS mod initialization, and unregister during backend shutdown before TWF unloads.

Native test: `build/Release/TwfNativeGatewayTests.exe` covers ABI checks, ID lookup/reverse lookup, duplicate IDs, synchronous echo/rejection, copied event payload, FIFO poll and unregister cleanup. Lua tests: `tests/native_gateway_lua.lua` covers real Lua-global receipt preparation/cleanup over 1000 sequential IDs, hex payload, sink binding and event decoding.
