# Projectile provider contract v2

A manifest declares `contractVersion = 2` and `projectileKind`:

- `vanilla`: adapter around an actor/native projectile class that already exists in Subnautica 2.
- `custom`: newly authored projectile/runtime whose provider implements its own launch path.

Methods live under `manifest.provider`:

- `fire(context)` required. Must return a table with explicit boolean `ok`.
  - Success: `{ ok = true, handle = anyOpaqueValue }`.
  - Rejection: `{ ok = false, reason = "stable_reason", detail = optional }`.
  - Other shapes become `invalid_provider_result`; they do not count as a shot and do not play the fire cue.
- `canStartCharge(context)` optional. Return exactly `true`, or `false, reason`. Other values or errors fail closed.
- `onAttach(instance)` / `onDetach(instance, reason)` optional. Each instance owns `providerState` and `setProviderState/getProviderState`.
- `onTriggerEvent(event, context)` optional.

Context includes `hostId`, `slotKey`, `weaponInstance`, `definition`, `providerState`, `weaponSlot`, carrier velocity/speed and `notifyChargeReady()`. Calling `context.notifyChargeReady()` wakes only that instance after a blocked gate. The global form is `notifyChargeReady({ projectileId=..., instanceId=... })`; a string still requests type-wide notification.

## AutoAim motion ownership

AutoAim is a vehicle-weapon service: native `AimResolver` selects targets and publishes only target token, raw slot direction and target position/velocity. `framework/services/aim_assist.lua` performs no projectile speed, lead or velocity-compensation calculation.

Each manifest declares how its projectile consumes that state through optional `aimMotion`:

```lua
aimMotion = {
    policy = "direct", -- "direct" (default), "guided" or "beam"
    launchForwardBoostMetersPerSecond = 8.0, -- optional projectile-owned override
}
```

- `direct` (default, including existing manifests): framework `integration.aim_motion` uses the projectile's base speed to lead moving targets, then the Provider/planner applies exact carrier+forward velocity compensation. A vanilla projectile whose actual speed is known only after spawn solves the same lead in `integration/vanilla_projectile.lua` using its real speed and actual applied additions.
- `guided`: raw slot direction is available as `context.aimDirection`; a selected target exposes numeric `context.aimTargetToken` and `context.guidedTarget={token,position,velocity}`. Framework does not add direct-fire lead. The guided Provider owns steering.
- `beam`: only `context.aimDirection` and the crosshair point are intended for consumption. `aimTargetToken`/`guidedTarget` remain nil and no lead is calculated.
- With AutoAim enabled and no selected target, native publishes each muzzle's direction to the point `camera + cameraForward * AimAssistMaxDistance`; direct/guided/beam therefore default to the reticle far point. With AutoAim off all aim fields are neutralized and launch returns to vehicle forward.

Providers may optionally implement `describeAimMotion(context)` and return a pure profile:

```lua
{ baseSpeedCentimetersPerSecond = 1000, inheritsCarrierVelocity = true,
  launchForwardBoostMetersPerSecond = 12.5 }
```

The returned values describe projectile motion only. Target policy stays in the manifest. `inheritsCarrierVelocity` defaults to explicit `false` when omitted. `launchForwardBoostMetersPerSecond` precedence is Provider runtime profile > manifest `aimMotion` > framework global setting. The normalized profile is available as `context.aimMotionProfile`; the resolved boost in cm/s is `context.launchForwardBoostCentimetersPerSecond` when `fire` runs. There is no legacy side-effect profile hook.

`planProjectile` remains a pure geometry calculator. Providers running in framework Lua receive the already-consumed `context.aimDirection` (or guidance fields) and pass it into their planner/native carrier; they must not read camera aiming directly.

The built-in feedback projectile is a `vanilla` example. Its provider supplies only the existing class path and native property/method names. `framework/integration/vanilla_projectile.lua` performs spawn/StartProjectile, optional carrier-velocity addition and distance-to-lifespan conversion using the actor's own defaults. The core does not own projectile speed, range, damage or radius.

Custom projectiles should run flight, collision, damage and despawn in native Actors/components or C++ and return promptly from `fire`. Lua is the event/gate adapter, not a per-frame projectile simulator.

Provider code running in the framework Lua state may use the versioned public `planProjectile(request)` calculation described in `EXTENSION_SDK.md`. It returns copied geometry and timing data from caller-supplied values; it does not spawn or mutate anything. A native Provider that applies the supplied velocity should also pass `context.launchForwardBoostCentimetersPerSecond` into the planner so the one-shot global launch gain is included in `finalVelocity`, `finalSpeed` and `travelSeconds`. Trusted extensions must call that public entry instead of importing `framework.kernel.launch`. The Provider contract version remains 2.
