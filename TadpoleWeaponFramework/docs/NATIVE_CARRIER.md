# Custom projectile native carrier

`projectileKind="custom"` projectiles use a C++-owned runtime-composed native Actor:

1. Native engine `AActor`.
2. Native collision component and `UProjectileMovementComponent` for Tick, velocity limits and swept collision.
3. Optional native mesh, Niagara and audio components supplied by the projectile provider.
4. A C++ carrier registry for authority, hit-once, damage, expiry and destruction.

Lua providers submit one `fire(context)` request and return an opaque handle/result. They must not move projectiles in a Lua frame loop. Gameplay values stay in the projectile provider/extension; the framework does not define speed, damage, radius or visuals.

`framework/kernel/launch.lua` is carrier-neutral: providers can reuse spawn geometry, carrier-velocity addition and distance-to-lifespan helpers after their own native launch. Gameplay authority/replication belongs to the native carrier or provider backend. If engine runtime component composition proves unsuitable in a shipping prototype, a cooked actor can replace only the carrier backend while keeping the same v2 provider contract.

That kernel module is an internal implementation dependency. Extensions use the public `TWF.planProjectile(request)` entry (`projectilePlanVersion = 1`) for pure planning from plain data. Its `rotation` input is the carrier actor's full FRotator including Roll: projectile direction is carrier-forward and mount offsets rotate on the same axes, without consulting a crosshair or camera. Optional `launchForwardBoostCentimetersPerSecond` adds a one-shot carrier-forward delta-v to `finalVelocity` and is included in `finalSpeed` and straight-line `travelSeconds`. The planner does not add velocity to an actor, cap an existing lifespan or perform a native launch.
