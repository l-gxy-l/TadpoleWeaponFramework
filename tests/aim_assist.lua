package.path = "TadpoleWeaponFramework/?.lua;TadpoleWeaponFramework/Scripts/?.lua;" .. package.path
local Geometry = require("framework.kernel.aim_geometry")
local Planner = require("framework.sdk.projectile_planner")
local Launch = require("framework.kernel.launch")

-- Target selection, screen cone and per-slot reach are tested in the native
-- AimResolver executable. This Lua regression covers only projectile-owned
-- firing math: fixed-speed moving-target intercept and launch compensation.
local intercept, leadSeconds, predicted = Geometry.interceptDirection(
    {X=0,Y=0,Z=0}, {X=1000,Y=0,Z=0}, {X=0,Y=100,Z=0}, 1000, {X=100,Y=0,Z=0})
assert(intercept and leadSeconds and leadSeconds > 0, "moving target requires positive lead time")
assert(predicted.Y > 0 and math.abs(predicted.Y - 100 * leadSeconds) < 0.001,
    "prediction advances target by velocity times flight time")

local plan = Planner.plan({
    origin={X=0,Y=0,Z=0}, rotation={Pitch=0,Yaw=0,Roll=0},
    speedCentimetersPerSecond=1000, aimDirection={X=0,Y=2,Z=0},
    launchForwardBoostCentimetersPerSecond=100,
})
assert(plan.ok and plan.aimDirection.X == 0 and plan.aimDirection.Y == 1,
    "planner normalizes shot direction override")
assert(plan.aimCompensated == true, "valid aimed direction is compensation-solved")
local expectedFinal = math.sqrt(1000*1000 - 100*100)
assert(math.abs(plan.finalVelocity.X) < 0.000001 and math.abs(plan.finalVelocity.Y - expectedFinal) < 0.00001,
    "final velocity points along aimed direction after subtracting forward boost")
assert(math.abs(Launch.magnitude(plan.baseVelocity) - 1000) < 0.00001,
    "intrinsic projectile launch speed magnitude is preserved")
assert(plan.launchForwardBoostVelocity.X == 100,
    "forward boost remains along carrier forward rather than skewing aimed launch")

local moving = Planner.plan({
    origin={X=0,Y=0,Z=0}, rotation={Pitch=0,Yaw=0,Roll=0},
    speedCentimetersPerSecond=1000, aimDirection={X=0,Y=1,Z=0},
    launchForwardBoostCentimetersPerSecond=100, carrierVelocity={X=100,Y=200,Z=0}, carrierVelocityScale=1,
})
assert(moving.ok and moving.aimCompensated)
local expectedMovingFinal = 200 + math.sqrt(40000 - 80000 + 1000000)
assert(math.abs(moving.finalVelocity.X) < 0.00001 and math.abs(moving.finalVelocity.Y - expectedMovingFinal) < 0.00001,
    "carrier velocity and forward boost are cancelled from intrinsic vector before final aim")
assert(math.abs(Launch.magnitude(moving.baseVelocity) - 1000) < 0.00001)

local impossible = Planner.plan({
    origin={X=0,Y=0,Z=0}, rotation={Pitch=0,Yaw=0,Roll=0}, speedCentimetersPerSecond=1000,
    aimDirection={X=0,Y=1,Z=0}, carrierVelocity={X=2000,Y=0,Z=0}, carrierVelocityScale=1,
})
assert(impossible.ok and impossible.aimCompensated == false and impossible.aimDirection.X == 1,
    "unsolvable compensation falls back to ordinary neutral forward launch")

local leadPlanner = Planner.plan({
    origin={X=0,Y=0,Z=0}, rotation={Pitch=0,Yaw=0,Roll=0}, speedCentimetersPerSecond=1000,
    aimDirection=intercept, carrierVelocity={X=100,Y=0,Z=0}, carrierVelocityScale=1,
})
assert(leadPlanner.ok and leadPlanner.aimCompensated)
local targetDx, targetDy = predicted.X, predicted.Y
local toTargetLength = math.sqrt(targetDx*targetDx + targetDy*targetDy)
assert(math.abs(leadPlanner.finalVelocity.X - leadPlanner.finalSpeedCentimetersPerSecond*targetDx/toTargetLength) < 0.001
    and math.abs(leadPlanner.finalVelocity.Y - leadPlanner.finalSpeedCentimetersPerSecond*targetDy/toTargetLength) < 0.001,
    "final velocity points at predicted intercept after carrier velocity compensation")

local bad = Planner.plan({ origin={X=0,Y=0,Z=0}, rotation={Pitch=0,Yaw=0,Roll=0}, speedCentimetersPerSecond=1000, aimDirection={X=0,Y=0,Z=0} })
assert(not bad.ok and bad.reason == "invalid_aim_direction")

print("PASS firing motion: fixed-speed intercept, aim normalization and exact carrier/boost velocity compensation")
