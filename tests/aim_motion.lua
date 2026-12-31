package.path = "TadpoleWeaponFramework/Scripts/?.lua;TadpoleWeaponFramework/?.lua;" .. package.path

local AimMotion = require("framework.integration.aim_motion")
local Policy = require("framework.kernel.aim_motion_policy")
local Contract = require("framework.kernel.projectile_contract")

local function near(a, b, message)
    if math.abs(a - b) > 0.00001 then error(string.format("%s: %.8f ~= %.8f", message or "near", a, b)) end
end

local world = { IsValid=function() return true end }
local tadpole = {
    IsValid=function() return true end, GetWorld=function() return world end,
    K2_GetActorLocation=function() return { X=0, Y=0, Z=0 } end,
    K2_GetActorRotation=function() return { Pitch=0, Yaw=0, Roll=0 } end,
}
local function context(overrides)
    local c = {
        tadpole=tadpole, weaponInstance={ spawnOffset={ forward=0, right=0, up=0 } },
        carrierVelocity={ X=200, Y=0, Z=0 }, carrierVelocityScale=1,
        launchForwardBoostCentimetersPerSecond=100,
        aimMotionProfile={ baseSpeedCentimetersPerSecond=1000, inheritsCarrierVelocity=true },
    }
    for key, value in pairs(overrides or {}) do c[key] = value end
    return c
end

local moving = {
    hasTarget=true, targetToken=0x1234, direction={ X=1, Y=0, Z=0 },
    targetPosition={ X=1000, Y=500, Z=0 }, targetVelocity={ X=0, Y=100, Z=0 },
    aimPoint={ X=1000, Y=500, Z=0 },
}

-- Direct is the default policy: moving-target lead uses this projectile's own
-- base speed and the actual inherited+forward external velocity terms.
local directContext = context()
local raw = { moving.direction.X, moving.direction.Y, moving.direction.Z }
assert(AimMotion.apply(directContext, moving, Policy.DEFAULT) == directContext.aimDirection)
assert(directContext.aimPolicy == "direct" and directContext.aimLeadSeconds > 0
    and directContext.aimDirection.Y > 0 and directContext.aimDirection.X ~= raw.X,
    "direct-fire motion did not lead the moving target")

-- No target: one identity-only native state becomes static vehicle-forward at
-- the maximum-distance point when a shot is actually planned.
local fallback = {
    hasTarget=false, neutral=true, status=4, maxDistanceCm=12000,
    direction={ X=0, Y=0, Z=0 }, targetVelocity={ X=0, Y=0, Z=0 },
}
local fallbackContext = context()
AimMotion.apply(fallbackContext, fallback, "direct")
near(fallbackContext.aimDirection.X, 1); near(fallbackContext.aimDirection.Y, 0)
near(fallbackContext.aimPoint.X, 12000); near(fallbackContext.aimPoint.Y, 0)
assert(fallbackContext.aimLeadSeconds == 0 and fallbackContext.aimTargetToken == nil)

-- Guided projectiles receive the native target handle and knowledge plus the
-- raw slot direction; the framework performs no target lead for them.
local guidedContext = context({ aimMotionProfile={ baseSpeedCentimetersPerSecond=1, inheritsCarrierVelocity=false } })
AimMotion.apply(guidedContext, moving, "guided")
assert(guidedContext.aimTargetToken == 0x1234 and guidedContext.guidedTarget.token == 0x1234
    and guidedContext.guidedTarget.position.Y == 500 and guidedContext.guidedTarget.velocity.Y == 100)
near(guidedContext.aimDirection.X, 1); near(guidedContext.aimDirection.Y, 0)
assert(guidedContext.aimLeadSeconds == 0 and guidedContext.aimPolicy == "guided")

-- Beams consume only the slot direction. Target token and guided payload are
-- not exposed to the beam Provider even when a target was selected.
local beamContext = context()
AimMotion.apply(beamContext, moving, "beam")
near(beamContext.aimDirection.X, 1); near(beamContext.aimDirection.Y, 0)
assert(beamContext.aimTargetToken == nil and beamContext.guidedTarget == nil and beamContext.aimLeadSeconds == 0)

-- Ctrl+F off neutralization restores ordinary vehicle-forward launch fields.
AimMotion.neutralize(beamContext)
assert(beamContext.aimDirection == nil and beamContext.aimAssist == nil and beamContext.aimPolicy == nil
    and beamContext.aimTargetToken == nil and beamContext.guidedTarget == nil)

-- Manifest contract is backward compatible: omitted aimMotion is direct.
local normalized = Contract.normalize({ contractVersion=2, projectileKind="custom", id="author.mod:test", provider={ fire=function() return {ok=true} end } })
assert(normalized.aimMotion.policy == "direct" and normalized.aimMotion.launchForwardBoostMetersPerSecond == nil)
local guidedManifest = Contract.normalize({ contractVersion=2, projectileKind="custom", id="author.mod:missile",
    aimMotion={ policy="guided", launchForwardBoostMetersPerSecond=37 }, provider={ fire=function() return {ok=true} end } })
assert(guidedManifest.aimMotion.policy == "guided" and guidedManifest.aimMotion.launchForwardBoostMetersPerSecond == 37)
local badOk = pcall(Contract.normalize, { contractVersion=2, projectileKind="custom", id="author.mod:bad",
    aimMotion={ policy="homing-ish" }, provider={ fire=function() return {ok=true} end } })
assert(not badOk, "unknown aim policy was accepted")

-- Provider runtime value > manifest value > global setting for launch gain.
assert(Policy.effectiveForwardBoostMetersPerSecond(normalized, {}, 12.5) == 12.5)
assert(Policy.effectiveForwardBoostMetersPerSecond(guidedManifest, {}, 12.5) == 37)
assert(Policy.effectiveForwardBoostMetersPerSecond(guidedManifest, { launchForwardBoostMetersPerSecond=61 }, 12.5) == 61)
local profile, reason = Policy.normalizeProviderProfile({ baseSpeedCentimetersPerSecond=1800, inheritsCarrierVelocity=false, launchForwardBoostMetersPerSecond=8 })
assert(profile and profile.baseSpeedCentimetersPerSecond == 1800 and profile.inheritsCarrierVelocity == false and profile.launchForwardBoostMetersPerSecond == 8)
assert(Policy.normalizeProviderProfile({ baseSpeedCentimetersPerSecond=500 }).inheritsCarrierVelocity == false,
    "motion profile must default carrier inheritance to explicit false")
local invalidProfile, invalidReason = Policy.normalizeProviderProfile({ baseSpeedCentimetersPerSecond=0 })
assert(invalidProfile == nil and invalidReason == "invalid_base_speed")

-- Vanilla adapter path (feedback bubble): its real base speed is known only
-- after StartProjectile. Direct lead must therefore be solved there using the
-- actual applied carrier/forward additions before compensation.
local projectileMovement = { IsValid=function() return true end, Velocity={ X=0, Y=0, Z=0 }, MaxSpeed=0 }
local spawned
local launchWorld = { IsValid=function() return true end, SpawnActor=function(_, class, location, rotation)
    local actor = {
        IsValid=function() return true end, BubbleSpeed=1000, BubbleRange=2000,
        ProjectileMovement=projectileMovement,
        StartProjectile=function(self, direction, speed)
            projectileMovement.Velocity = { X=direction.X*speed, Y=direction.Y*speed, Z=direction.Z*speed }
            projectileMovement.MaxSpeed = speed
        end,
        GetLifeSpan=function() return 5 end, SetLifeSpan=function(self, value) self.lifeSpan=value end,
        K2_DestroyActor=function() end,
    }
    spawned = actor
    return actor
end }
StaticFindObject = nil
LoadAsset = function() return { IsValid=function() return true end } end
local vanillaTadpole = {
    IsValid=function() return true end, GetWorld=function() return launchWorld end,
    K2_GetActorLocation=function() return { X=0, Y=0, Z=0 } end,
    K2_GetActorRotation=function() return { Pitch=0, Yaw=0, Roll=0 } end,
}
local vanillaContext = context({
    tadpole=vanillaTadpole, carrierVelocity={ X=200, Y=0, Z=0 }, carrierVelocityScale=1,
    launchForwardBoostCentimetersPerSecond=100,
    aimMotionProfile={ inheritsCarrierVelocity=true },
    aimAssist=moving, aimPolicy="direct", projectileMaxTravelMeters=0,
})
local VanillaProjectile = require("framework.integration.vanilla_projectile")
local vanillaResult = VanillaProjectile.launch({ classPath="TestProjectile", inheritsCarrierVelocity=true, applyMaxTravelMeters=false }, vanillaContext)
assert(vanillaResult.ok and spawned and vanillaResult.aimCompensation.applied,
    "vanilla direct projectile did not complete actual-speed lead/compensation")
assert(projectileMovement.Velocity.Y > 0, "vanilla projectile did not receive moving-target lead at its real base speed")
assert(math.abs(math.sqrt(projectileMovement.Velocity.X^2 + projectileMovement.Velocity.Y^2)
    - vanillaResult.aimCompensation.finalSpeed) < 0.001, "vanilla final velocity did not follow compensated aimed direction")

print("PASS aim motion policy: direct lead/compensation, guided target token, beam direction only, off neutral and projectile-owned launch boost")
