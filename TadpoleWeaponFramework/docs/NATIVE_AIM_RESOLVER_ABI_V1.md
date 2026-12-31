# TWF Native AimResolver ABI v1

Header: `include/twf_aim_resolver_v1.h`. `dlls/main.dll` exports:

```text
TwfAimResolverAbiVersionV1() -> uint32
TwfAimResolverClearV1() -> int32
TwfAimResolverSubmitCandidateV1(candidate) -> int32
TwfAimResolverResolveSlotV1(request, &solution) -> status
```

The C ABI is the pure target-resolution core. It owns no UObject pointers, no
Lua state, and no projectile launch code. All structures begin with
`struct_size`; slot requests also carry `abi_version=1`.

## Contract

- A candidate contains target token, center, velocity, physical radius,
  maximum health and visible/alive/size-known flags.
- A slot request contains camera ray, reticle half-angle, maximum distance,
  slot muzzle, neutral vehicle axes, and either calibrated yaw/pitch limits or
  one circular slot cone.
- `ResolveSlot` rejects hidden/dead candidates, tests the reticle cone against
  each creature's sphere, ranks by measured physical size (then maximum health
  when size is unknown), angle, distance, token, and selects the first ranked
  target reachable by that slot.
- The result is the raw unit direction from that slot's muzzle to the selected
  target center plus target center/velocity/radius/max-health for downstream
  fire calculations. There is deliberately no projectile speed, launch boost,
  carrier inheritance or moving-target lead input. Those values must never
  decide which target the vehicle AutoAim selects.

## Runtime host (GameThread)

`src/twf_aim_resolver_runtime.cpp` connects the pure core to the game:

1. Lua publishes the current PlayerController, Tadpole, reticle half-angle,
   distance limit and equipped slot geometry at session/loadout configuration
   edges through `__TWF_Internal_Aim*` console commands.
2. Enabling AutoAim populates a weak-actor candidate cache once with the four
   UWEAI creature families. The StaticConstruct post-hook caches later Pawns.
   Candidate identity is the actor address as a numeric token; no UObject is
   passed to Lua.
3. Every GameThread tick performs lightweight target tracking: each cached
   actor's cheap location delta moves its bounds center, candidates intersecting
   the reticle cone are traced with `KismetSystemLibrary.LineTraceSingle`, and
   every configured slot calls `TwfAimResolverResolveSlotV1`. Bounds, liveness
   and maximum health refresh at 10 Hz. A trace hit component (for example
   `SkeletalMeshComponent`) is normalized through its reflected `GetOwner()`
   before comparison. Own vehicle/character and all actors carrying
   `ProjectileMovement` are ignored for visibility, regardless of their
   cosmetic Blueprint class name (Proton Barrage's carrier is `BP_ProtonBarrageCarrier_C`).
4. Target gain/loss is published immediately. Direction/target kinematics for a
   retained lock refresh at ~15 Hz; velocity is read only for selected targets.
5. Changed per-slot results are written into one bounded Lua script execution
   that calls `_G.TWFNativeAimBatch`; no native callback thread enters Lua.

Retained-lock equality ignores sub-shot-resolution jitter: direction delta
<=0.0005 rad (~0.03 degrees), center <=5cm, velocity <=10cm/s and radius
<=0.5cm. Target acquisition/loss is still sent immediately. Native dispatch
uses `xpcall(f, debug.traceback, table)` without allocating a closure, and Lua
caches target state in flat numeric fields; direction/kinematic subtables are
created only when a shot actually resolves.

When AutoAim is enabled but no target is available, the runtime publishes one
identity-only `TWF_AIM_NEUTRAL` state and stops direction publishing until a
target appears. At fire time `AimMotion` resolves that state as static neutral
vehicle-forward at `spawn + forward * maxDistance` (default 120m), with no
per-frame camera/reticle following. Switching AutoAim off publishes zero
directions; Lua clears its state and the firing layer uses neutral vehicle
forward. No projectile lead or compensation exists in AimAssist or AimResolver.

The Lua service `framework/services/aim_assist.lua` has no world scan,
`FindAllOf`, `NotifyOnNewObject`, camera read, trace or ranking fallback. It
only publishes configuration, caches the native per-slot batch, and consumes
the selected target at fire time. During this migration, legacy moving-target
lead and carrier-velocity launch compensation remain at that fire boundary;
they do not affect native target selection and can later move into projectile
motion providers.

Diagnostic lines start with `native AimResolver` and `native aim`. A healthy
first enable logs context/cache/enabled state, then `native aim refresh=` and
`native aim selected/cleared slot=...` when a slot changes. If terrain blocks a
visible candidate, `native aim blocked by: <class>` is emitted once per changed
blocker class.

## Frame-time instrumentation and candidate slicing

While AutoAim is enabled, the native runtime accumulates GameThread monotonic
microseconds and emits one summary every five seconds (and a final partial
window on disable):

```text
native aim metrics windowMs=... ticks=... avgTickUs=... maxTickUs=...
  cameraAvgUs=... candidateAvgUs=... fastAvgUs=... slotAvgUs=... publishAvgUs=...
  candidates=... refreshedPerTick=... visitedPerTick=... skippedPerTick=...
  tracesPerTick=... changedSlots=...
```

- `candidateAvgUs` is coarse health/bounds work, `fastAvgUs` is per-tick
  location/cone/trace submission, `slotAvgUs` is pure resolution for all slots,
  `publishAvgUs` is bounded Lua batch dispatch. `maxTickUs` exposes total spikes;
  a second `native aim metrics max:` line reports per-component maxima.
- Coarse health/bounds refresh is sliced across frames. Each frame refreshes at
  most 24 candidates round-robin, aiming for `ceil(candidateCount * frameDelta / 100ms)`
  but capped so a hitched/low-FPS frame cannot turn into an all-candidate spike.
  High FPS keeps near-100ms cadence; around 30 FPS with 150+ candidates the
  coarse cadence stretches to roughly 180-250ms while fast center/cone tracking
  remains per tick.
- The per-frame fast path first tests the cached center/radius against the
  reticle cone padded by 500cm. Candidates far outside skip the UE Actor
  location read entirely; near-reticle candidates advance their cached center
  from the actor location delta and perform visibility as before.
- Initial enable/context no longer refreshes every candidate in one call; the
  first slices fill sampled data over a few frames. New candidates are still usable before their first coarse slice; their
  radius temporarily uses the earlier zero/unknown-size fallback and is filled
  by the slice within about 100ms.

## Reflected call hot-path cache

- `LineTraceSingle`: caches UFunction, every fixed parameter offset, bool
  property pointers, return bool, OutHit struct property and one reusable
  parms buffer. `FHitResult` actor-reference offset is discovered once
  (nested Handle/ReferenceObject or top-level Actor fallback) and read directly
  thereafter. Component `GetOwner()` UFunction is cached per UClass with one
  reusable return buffer.
- `GetActorBounds`: caches UFunction, Actor/Origin/BoxExtent offsets and one
  reusable parms buffer.
- `IsAlive`: each candidate keeps its UFunction/return-bool property; all
  per-slice checks reuse one zeroed parms buffer instead of allocating a
  `ReflectedCall` vector for every candidate.
- These caches hold UE reflection metadata for engine-lifetime UFunctions and
  are only used synchronously on GameThread. They remove per-trace property
  lookup and allocation from the dense-target fast path.
- Visible candidates are traced lazily in the same priority order as native
  resolution (size/health/angle/distance/token). As each visible target is
  found, the runtime marks which configured slots can reach it. Once every slot
  has its highest-priority visible reachable target, remaining lower-priority
  candidates are submitted without additional LineTrace calls. With no slots
  configured no trace is issued. Configurations over 64 slots fall back to
  tracing all reticle candidates.
- A candidate's visibility result is reused for 66ms. New/re-entering
  candidates have no valid cache and are traced immediately; during a retained
  lock at most about15 visibility traces/second/candidate are issued. Between
  validations every tick still updates actor-relative center, cone membership,
  slot reach and target direction from the cached visibility bit. Occlusion or
  clearance can therefore be noticed up to one66ms cache interval later, while
  acquisition and target gain/loss remain immediate on the first evaluation.

Native tests: `build/Release/TwfAimResolverTests.exe`. Lua bridge regression:
`python tools/run_lua.py tests/aim_assist_native.lua`.
