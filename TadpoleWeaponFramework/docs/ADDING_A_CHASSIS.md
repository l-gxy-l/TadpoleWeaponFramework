# Adding or changing a chassis

1. Add a profile in `content/weapon_hosts.lua` with class aliases and assigned weapon systems.
2. Create `content/weapon_slots/<host>.lua`. Return an empty table when the host has no physical weapon slots. Existing chassis styles can be obtained from `chassis_standard(options)`; it returns a fresh table. Options are forward centimetres per mount (`rightForward`, `leftForward` or legacy `forwardOffset`), and absolute lateral spans (`rightInner`, `rightOuter`, `leftInner`, `leftOuter`). Right values are positive; left values are negative. The mount anchor is the inner point and the outer hardpoint stores its delta; equal inner/outer lateral values intentionally co-locate the two logical points. See `scout_ray.lua` and `haul.lua` for explicit calibrated positions.
3. Add the host to `content/weapon_slots.lua`.
4. Register runtime installations in `content/installations.lua` or through `TWF.registerInstallation`.

Persisted keys are `hostId:mountId:hardpointId`, so changing one chassis never shares activation state with another. `trackIndex` is the hardpoint's physical index, not the count of installed weapons; outer-only installations still use the outer HUD track.
