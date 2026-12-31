# Extension SDK (API v2)

Use `_G.TadpoleWeaponFrameworkAPI` from code executing inside the framework's own Lua state: built-in content loaded by the framework, or a trusted adapter explicitly loaded into that state. A normal external UE4SS Lua Mod has a separate state and cannot read this global; native backends use the wired `twf_native_gateway_v1` C ABI and Lua clients use the internal receipt/event transport documented in `NATIVE_GATEWAY_ABI_V1.md`.

Registered IDs must be namespaced, for example `author.mod:plasma_orb`. Successful `registerProjectile` calls receive one framework-owned placeholder module (`kind="placeholder", count=1`) for hosts without native inventory; do not declare inventory item fields in a projectile manifest. `getProjectileModules()` exposes the current ledger as copied records.

Real inventory-backed hosts use module item mappings instead of placeholder counts. A projectile mod owns its mapping and declares it through `registerModuleItem(providerId, itemTypePath)` after registering the Provider. The item path is a concrete mounted-content `UUWEItemType` object path: `/Game/...` for project content or `/<Plugin>/...` for a cooked content plugin. A Provider may map multiple item types, but one item type cannot map to two Providers. `getModuleItemMappings()` lists copied `{ provider, itemType }` records; `getExtensionState().moduleItemMappingCount` reports the count.

For a host whose native inventory is exposed as independent per-slot inventories, **the mapped module actually present in a physical slot is the installation fact**. That slot binds its Provider to itself; four installed modules can therefore create four instances, and the placeholder count of one is not a Provider cap. Projects do not declare a fixed list of acceptable slots for these native module items. Scout Ray and Haul both use the same host-agnostic slot-bank path.

Registration order:

1. `registerAudioCues` / `registerEffectCues`.
2. `registerChargeEffect` for every logical charge effect.
3. `registerProjectile` with a contract v3 manifest/provider, or an unchanged contract v2 manifest/provider.
4. Optional `registerModuleItem` if the Provider is installed from a real inventory item. This is sufficient for thermal/instant Providers that need no chargeEffect on native slot-bank hosts.
5. Optional `registerInstallation`: legacy virtual/non-native host placement, or selection of a logical `chargeEffect` for a Provider. On native slot-bank hosts its `mount`/`hardpoint` never reserves a slot or caps mapped module quantity.
6. Optional `registerHudProvider`.

Call `whenReady(fn)` to run after framework validation. If already ready, `fn` runs immediately.

```lua
local TWF = _G.TadpoleWeaponFrameworkAPI
TWF.registerAudioCues({ ["author.mod:orb.fire"] = "/Game/Author/OrbFire" })
TWF.registerChargeEffect({
    id = "author.mod:orb.charge",
    trigger = { kind = "hold_required", holdSeconds = 0.75 },
})
TWF.registerProjectile({
    contractVersion = 2, projectileKind = "custom", id = "author.mod:orb",
    chargeEffects = { "author.mod:orb.charge" },
    sounds = { fire = "author.mod:orb.fire" },
    provider = {
        canStartCharge = function(context) return true end,
        fire = function(context) return { ok = true, handle = opaque } end,
    },
})
TWF.registerModuleItem("author.mod:orb", "/Game/Author/Items/DA_Orb_Module_ItemType.DA_Orb_Module_ItemType")
-- Cooked content-plugin assets use their plugin mount name, e.g. /AuthorMod/Items/....
TWF.registerInstallation("haul", {
    mount = "right", hardpoint = "inner", weapon = "author.mod:orb",
    chargeEffect = "author.mod:orb.charge",
})
```

Provider projectile `trigger` kinds are `instant` (default), `hold_required` (`holdSeconds`), `hold_optional` (`fullChargeSeconds`), and `auto` (`intervalSeconds`, required positive finite). `auto` fires once synchronously on key-down, then one-shot game-thread callbacks continue at that Provider's own interval until release/cancel. It is not a charge effect, owns no default rate/cooldown, and emits provider events `auto_started` / `auto_stopped`. Example: `trigger = { kind = "auto", intervalSeconds = 0.2 }`. `canStartCharge` is consulted only for the two hold kinds.

Contract v3 adds `trigger = { kind = "continuous" }` and Provider methods `startContinuous(context)` / `stopContinuous(context)`. Press calls start exactly once; release, cancel or overheat stops the returned handle. Continuous thermal, when present, must use `perSecond`; an overheat stops the native/provider handle while keeping the logical hold, and cooling to zero resumes it once if the key is still held. See `PROVIDER_CONTRACT_V3.md`. Contract v2 stays accepted without changes.

Optional `aimMotion` selects how the projectile consumes vehicle AutoAim: `{ policy = "direct" }` (default), `{ policy = "guided" }`, or `{ policy = "beam" }`. It may also set `launchForwardBoostMetersPerSecond` to replace the framework-wide forward launch gain for that projectile. See `PROVIDER_CONTRACT_V3.md` for context fields and the optional `describeAimMotion(context)` motion profile hook. Manifest registry copies always expose normalized `aimMotion` through `getProjectileType()`.

An `auto` Provider may also declare one mutually exclusive thermal model. Capacity is framework-owned (default 100%; projectiles must not set `thermal.capacity`):

```lua
thermal = { model = "perShot", heatPerShot = 1.83, coolPerSecond = 20.0 } -- %/shot, %/s
-- or
thermal = { model = "perSecond", heatPerSecond = 12.0, coolPerSecond = 20.0 } -- %/s, %/s
```

perShot adds only on successful `fire`; perSecond integrates while firing. Both cool at coolPerSecond after firing stops/fails and lock at framework capacity until heat reaches zero. Held auto fire resumes on the zero wake. `thermal` is rejected for instant/hold and a thermal provider cannot bind a chargeEffect. Events: `thermal_overheated`, `thermal_ready` (locked -> zero), `thermal_empty` (any cooling -> zero). No charge HUD/chargeLoop rental is used; the framework thermal meter uses the selected Arc/Bar provider.

Registration is transactional: duplicate IDs, missing effects/cues/providers/slots, incompatible charge effects and duplicate physical installations are rejected. Successful changes request one discrete loadout refresh; authors must not poll.

Effect cues are logical resources available through `getEffectCues`; a native FX provider decides how those IDs are played. Gameplay providers must not animate or move projectiles in a Lua frame loop.

## Public projectile planning (projectilePlanVersion 1)

`TWF.getActiveWeaponVehicle()` returns the currently piloted weapon-capable vehicle actor while a weapon session is active, or `nil` otherwise. Providers can use it for idle work such as prewarming their own native resources before the first fire. The object is framework-owned and valid only for the current world; do not retain it across map changes.

`TWF.planProjectile(request)` is a read-only calculation available to code already executing in the framework Lua state. It accepts and returns ordinary numbers and tables only. It does not read a player controller or actor, load assets, spawn a projectile, change velocity or set a lifespan. `apiVersion` remains 2; `projectilePlanVersion = 1` versions this capability independently. It is distinct from the Provider contract version.

```lua
local plan = TWF.planProjectile({
    origin = { X = 10, Y = 20, Z = 30 },            -- world centimetres
    rotation = { Pitch = 0, Yaw = 0, Roll = 0 },      -- carrier actor FRotator, degrees
    spawnOffset = { forward = 150, right = 50 },     -- optional chassis/mount offset, cm
    speedCentimetersPerSecond = 1000,                -- required, positive
    carrierVelocity = { X = 100, Y = 0, Z = 0 },     -- optional, world cm/s
    carrierVelocityScale = 1.0,                       -- optional, default 0
    launchForwardBoostCentimetersPerSecond = 1250,   -- optional one-shot delta-v along carrier forward
    maxDistanceMeters = 150,                         -- optional, positive
})
-- plan.ok == true
-- plan.planVersion == 1
-- plan.spawnLocation, plan.forward/right/up
-- plan.baseVelocity + plan.inheritedVelocity + plan.launchForwardBoostVelocity = plan.finalVelocity
-- plan.finalSpeedCentimetersPerSecond, plan.travelSeconds
```

`origin` and `rotation` are required. `rotation` is the carrier actor's complete FRotator (Pitch/Yaw/Roll), not a camera or crosshair rotation. The facade applies the Unreal rotation matrix including Roll to all three local axes. The projectile's `forward`, `aimDirection` and base velocity use the carrier's forward axis; `right`, `up` and `spawnLocation` rotate with the same attitude. Missing `spawnOffset` means zero forward/right/up offset. A positive `carrierVelocityScale` requires `carrierVelocity`; its product is exposed as `inheritedVelocity`. `launchForwardBoostCentimetersPerSecond` is an optional non-negative one-shot delta-v (default 0, framework setting uses m/s and multiplies by 100). Its carrier-forward vector is exposed as `launchForwardBoostVelocity` and added once to `finalVelocity`; it is independent of carrier inheritance. `travelSeconds` is present only when `maxDistanceMeters` is supplied and is computed from the final speed after both additions. Internally the facade reuses formulas from `framework.kernel.launch`; that module remains private and is not a public import.

Input and result tables are not shared: the planner copies its inputs and returns fresh objects. Callers requiring the native carrier velocity from the actual vehicle collect it first. The planner does not decide whether to inherit, override a projectile's own value, clamp a Provider lifespan or apply the result. Those choices remain in the Provider/native carrier.

Failure is data: `{ ok = false, planVersion = 1, reason = "..." }`. Reasons are `request_not_table`, `invalid_origin`, `invalid_rotation`, `invalid_spawn_offset`, `invalid_speed`, `invalid_distance`, `invalid_launch_forward_boost`, `invalid_carrier_velocity_scale`, `invalid_carrier_velocity`, `carrier_velocity_required`, `zero_final_speed`, or `numeric_overflow`. Non-finite numbers are rejected. Authors should call the public function rather than importing `framework.kernel.launch`.

## Damage submission is not damage confirmation

`TWF.publishDirectDamage(request)` is the optional DamageFramework adapter. Supplying a non-empty `targetFullName` selects `DIRECT`; otherwise a positive `radiusCentimeters` selects `AREA`. Actor/component/bone names must come from the actual hit, never a guess based on health components.

`submitted = true` means only that the framework validated the request, wrote its publisher queue slot and committed the channel RequestId. It does not mean DamageFramework recognized the target, applied damage, or killed it. Successful receipts retain `consumed = false` and `healthApplied = false`. A Provider publishes its own damage value and treats a submitted hit to an unregistered or non-creature target as normal: DamageFramework simply has no damageable target to settle. Only `submitted = false` plus `reason` is a submission failure.
