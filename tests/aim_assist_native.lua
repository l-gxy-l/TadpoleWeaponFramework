-- Lua side of native AutoAim must only publish configuration and consume the
-- native batch. Any attempt to scan Pawns or construct Lua visibility targets
-- is a regression and fails this test immediately.
package.path = "TadpoleWeaponFramework/?.lua;TadpoleWeaponFramework/Scripts/?.lua;" .. package.path

local commands = {}
StaticFindObject = function(path)
    if path == "/Script/Engine.Default__KismetSystemLibrary" then
        return {
            IsValid=function() return true end,
            ExecuteConsoleCommand=function(_, pc, command, context)
                assert(pc ~= nil and pc == context)
                commands[#commands + 1] = command
            end,
        }
    end
    return nil
end
FindAllOf = function() error("Lua AutoAim fallback scan was invoked") end
NotifyOnNewObject = function() error("Lua AutoAim pawn hook was invoked") end

local Aim = require("framework.services.aim_assist")
local logs = {}
local aim = Aim.new({ settings={ AimAssistHalfAngleDegrees=1.0 }, log=function(level, text) logs[#logs + 1] = text end })

local pc = { IsValid=function() return true end, GetAddress=function() return 0x100 end }
local world = { IsValid=function() return true end }
local tadpole = {
    IsValid=function() return true end, GetAddress=function() return 0x200 end,
    GetWorld=function() return world end,
    K2_GetActorLocation=function() return { X=10, Y=20, Z=30 } end,
    K2_GetActorRotation=function() return { Pitch=0, Yaw=0, Roll=0 } end,
}
local instance = { slotKey="scout_ray:right:outer", spawnOffset={ forward=300, right=250, up=0 } }
local session = { tadpole=tadpole, instances={ instance } }

assert(aim:syncSession(session, pc, 1.0))
assert(commands[1] == "__TWF_Internal_AimReset", "sync must reset stale native slots")
assert(commands[2] == "__TWF_Internal_AimSetContext 100 200 1 12000", "native context was not published: " .. tostring(commands[2]))
assert(commands[3]:find("__TWF_Internal_AimAddSlot 1 scout_ray:right:outer 300 250 0 75 45 0", 1, true),
    "Ray outer slot must publish its calibrated offsets and 150-degree horizontal sweep: " .. tostring(commands[3]))
assert(commands[#commands] == "__TWF_Internal_AimSetEnabled 0")
assert(aim:setEnabled(true, 1.1) and commands[#commands] == "__TWF_Internal_AimSetEnabled 1")

assert(type(_G.TWFNativeAimBatch) == "function", "native dispatch callback was not installed")
assert(_G.TWFNativeAimBatch({{
    idx=1, status=0, target=0x1234, rank=2,
    dx=0, dy=1, dz=0, cx=1000, cy=2000, cz=0, vx=0, vy=100, vz=0, radius=50, maxHealth=321,
}}) == true)
assert(logs[#logs] and logs[#logs]:find("aim selected slot=scout_ray:right:outer target=0x1234 rank=2", 1, true),
    "native target change was not reflected in diagnostics")

local context = {
    tadpole=tadpole, weaponInstance=instance, weaponSlot={ key="scout_ray:right:outer" },
}
local solution = assert(aim:resolve(context), "native selected state was not consumed at fire time")
assert(solution.resolvedNatively and solution.targetToken == 0x1234 and solution.rank == 2 and solution.radius == 50)
assert(solution.direction.X == 0 and solution.direction.Y == 1 and solution.direction.Z == 0,
    "fire path did not use the native raw muzzle-to-target direction")
assert(solution.maxHealth == 321 and solution.targetPosition.Y == 2000 and solution.targetVelocity.Y == 100)

-- AimAssist is a pure publisher/consumer now: projectile speed and carrier
-- fields on the firing context must not alter its output.
context.aimMotionProfile = { baseSpeedCentimetersPerSecond=1000, inheritsCarrierVelocity=true }
context.carrierVelocity = { X=500, Y=0, Z=0 }
local stillRaw = assert(aim:resolve(context))
assert(stillRaw.targetToken == solution.targetToken and stillRaw.leadSeconds == nil
    and stillRaw.direction.X == 0 and stillRaw.direction.Y == 1 and stillRaw.direction.Z == 0,
    "AimAssist performed projectile-specific lead or compensation")

-- Enabled AutoAim with no target publishes one identity-only NEUTRAL state.
assert(_G.TWFNativeAimBatch({{ idx=1, status=4, target=0, rank=0 }}) == true)
local fallback = assert(aim:resolve(context))
assert(fallback.hasTarget == false and fallback.neutral == true and fallback.targetToken == nil
    and fallback.direction.X == 0 and fallback.direction.Y == 0 and fallback.direction.Z == 0
    and fallback.maxDistanceCm == 12000 and fallback.leadSeconds == nil,
    "enabled AutoAim without target did not consume the static neutral state")

assert(_G.TWFNativeAimBatch({{ idx=1, status=1, target=0, rank=0, dx=0, dy=0, dz=0 }}) == true)
assert(aim:resolve(context) == nil, "cleared native slot kept a stale aim target")
assert(aim:clearSession(pc) and commands[#commands] == "__TWF_Internal_AimReset", "pilot exit did not reset native resolver")
print("PASS native AimAssist bridge: config publication, raw target/static-neutral state, no projectile math, no Lua fallback")
