# Projectile Provider contract v3

TWF registry `Contract.VERSION = 3`. Manifests may declare `contractVersion = 3`; existing `contractVersion = 2` manifests remain accepted and retain v2 trigger rules. `manifest.contractVersion` preserves the declared version. `TWF.getExtensionState().contractVersion` reports 3 and `supportedProviderContracts = {2,3}`.

## v3 additions

### Continuous weapons

```lua
trigger = { kind = "continuous" }
provider = {
    startContinuous = function(context) return { ok=true, handle=opaque_handle } end,
    stopContinuous = function(context) return { ok=true } end,
}
```

- A physical press invokes `startContinuous(context)` exactly once. The result follows `acceptFireResult`: explicit `{ok=true, handle=...}` or `{ok=false, reason=...}`.
- While held there are no timers and no frame polling. Release, input cancellation, slot detach or overheat invokes `stopContinuous(context)` with `context.continuousHandle` and `context.stopReason` (`released`, `overheated`, `slot_panel_open`, `loadout_changed`, etc.).
- Provider events `continuous_started` / `continuous_stopped` are delivered through `onTriggerEvent`. A v3 Provider that drives a native resource should return a stable native handle from `startContinuous` and consume it in `stopContinuous`; Lua never polls its state.
- `continuous` requires contractVersion 3 and both methods. It cannot combine with `aimMotion.policy="guided"`; a beam/sustained weapon consumes `aimDirection`.
- If `thermal` is declared it must use `model="perSecond"`, `heatPerSecond` and `coolPerSecond`. Start begins heating; stop enters cooling. On overheat TWF stops the native/provider handle but keeps the logical physical hold. If the key remains down when heat reaches zero, TWF calls start once more with the same channel.

### Guided weapons

Guided warheads use v3 manifests (direct/guided aim policy itself is also available to v3; contract v2 keeps its legacy shape):

```lua
aimMotion = { policy = "guided" }
provider = {
    describeAimMotion = function(context)
        return { baseSpeedCentimetersPerSecond=500, inheritsCarrierVelocity=false }
    end,
    fire = function(context)
        -- context.aimDirection is the raw native slot direction.
        -- context.aimTargetToken is a numeric native target token when locked.
        -- context.guidedTarget = { token, position, velocity } or nil.
        return { ok=true, handle=native_guided_carrier }
    end,
}
```

The framework never computes direct-fire lead for a guided Provider. Its own native carrier owns steering, turn-rate/acceleration limits, target-loss behavior and despawn. `guidedTarget` is a fire-time snapshot from the vehicle AutoAim layer; an implementation needing continuous target tracking must resolve the token in its native backend or subscribe to its own native target-update mechanism. Lua must not poll the world each frame.

### Beam weapons

`aimMotion = { policy="beam" }` with `trigger.kind="continuous"` is the standard sustained-beam shape. Provider receives raw `aimDirection`/`aimPoint`; framework leaves `aimTargetToken` and `guidedTarget` nil and never adds moving-target lead. Native beam ownership covers hit scanning, damage cadence, visuals and stop/overheat cleanup.

## Common v3 Provider surface

- `fire(context)` is required for discrete/hold/auto Providers. A v3 continuous Provider may omit it and implement start/stop only.
- Optional callbacks: `startContinuous`, `stopContinuous`, `describeAimMotion`, `canStartCharge`, `onAttach`, `onDetach`, `onTriggerEvent`.
- `describeAimMotion(context)` returns pure motion facts `{baseSpeedCentimetersPerSecond, inheritsCarrierVelocity, launchForwardBoostMetersPerSecond?}`. `inheritsCarrierVelocity` defaults explicit false. Legacy `prepareAimContext` is removed; Proton Barrage and the built-in feedback Provider use only the pure profile.
- Context keeps existing identity/carrier/slot/providerState fields, `aimMotionProfile`, resolved `launchForwardBoostCentimetersPerSecond`, policy-consumed aim fields, plus continuous `continuousHandle/stopReason` on stop.
- Provider-owned native implementations should register through TWF Gateway v1. `TWF_GATEWAY_CAP_LAUNCH`, `CAP_START_CONTINUOUS`, `CAP_GUIDED`, `CAP_STOP` and `CAP_BACKEND_EVENTS` let the gateway/backend negotiate supported operations. Gateway typed payloads remain backend-owned until a standard payload ABI is frozen.

## Compatibility

- v2 manifests remain accepted and keep instant/hold/auto plus the built-in feedback adapter's existing behaviour. `ProtonBarrageModule v1.0.0` uses contract v3 (`trigger.auto`, `aimMotion.direct`, `describeAimMotion`, thermal `perShot`) and launches through the native Gateway; it is maintained as a separate companion mod.
- Contract validation is transactional; rejected v3 manifests do not create placeholder modules or installations.
