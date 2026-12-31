package.path = "TadpoleWeaponFramework/Scripts/?.lua;TadpoleWeaponFramework/?.lua;" .. package.path

local WeaponRuntime = require("framework.runtime.weapon_runtime")
local WeaponInstance = require("framework.kernel.weapon_instance")
local Policy = require("framework.kernel.aim_motion_policy")

local world = { IsValid=function() return true end }
local movement = { IsValid=function() return true end, GetVelocity=function() return { X=100, Y=0, Z=0 } end }
local tadpole = {
    IsValid=function() return true end, GetWorld=function() return world end,
    GetMovementComponent=function() return movement end,
    K2_GetActorLocation=function() return { X=0, Y=0, Z=0 } end,
    K2_GetActorRotation=function() return { Pitch=0, Yaw=0, Roll=0 } end,
}
local moving = {
    hasTarget=true, targetToken=0x4321, direction={ X=1, Y=0, Z=0 },
    targetPosition={ X=1000, Y=300, Z=0 }, targetVelocity={ X=0, Y=80, Z=0 }, aimPoint={ X=1000, Y=300, Z=0 },
}
local fallback = {
    hasTarget=false, neutral=true, status=4, maxDistanceCm=12000,
    direction={ X=0, Y=0, Z=0 }, targetVelocity={ X=0, Y=0, Z=0 },
}

local function fire(policy, boostMps, aimEnabled, state)
    local captured
    local definition = {
        id="author.test:aim", contractVersion=2, projectileKind="custom",
        inheritsCarrierVelocity=true, trigger={ kind="instant" },
        aimMotion=Policy.normalize({ policy=policy, launchForwardBoostMetersPerSecond=boostMps },"author.test:aim"),
        provider={
            describeAimMotion=function(context)
                return { baseSpeedCentimetersPerSecond=1000, inheritsCarrierVelocity=true }
            end,
            fire=function(context) captured=context; return { ok=true, handle={} } end,
        },
    }
    local inst = WeaponInstance.new(definition, { id="right", anchor={ forward=200, right=50, up=0 } },
        { id="inner", offset={} }, 1, nil, "scout_ray")
    local runtime = WeaponRuntime.new({
        settings={ Enabled=true, CarrierVelocityScale=1, LaunchForwardBoostMetersPerSecond=99, ProjectileMaxTravelMeters=0 },
        hudService={}, audioPlayer={}, providerSignals={}, log=function() end,
        aimAssist={ isEnabled=function() return aimEnabled end, resolve=function() return state end },
    })
    local result = runtime:fireInstance(inst, tadpole, { IsValid=function() return true end }, 1.0, "test", { kind="direct" })
    assert(result.ok and captured, "planned shot did not reach provider")
    return captured
end

-- Aim off: no aim state/direction reaches the provider, while projectile-owned
-- launch boost still applies independently through the manifest.
local off = fire("direct", 7, false, moving)
assert(off.aimDirection == nil and off.aimAssist == nil and off.aimTargetToken == nil and off.guidedTarget == nil,
    "AutoAim off did not restore neutral vehicle-forward launch")
assert(off.launchForwardBoostCentimetersPerSecond == 700,
    "projectile-owned launch boost incorrectly depended on AutoAim being enabled")

-- Direct default: runtime applies the projectile's own 1000cm/s base speed and
-- actual carrier+boost terms to lead the moving target before provider.fire.
local direct = fire("direct", 7, true, moving)
assert(direct.aimPolicy == "direct" and direct.aimTargetToken == 0x4321 and direct.aimLeadSeconds > 0
    and direct.aimDirection.Y > 0 and direct.aimDirection.X ~= moving.direction.X,
    "direct projectile did not receive projectile-specific moving-target lead")
assert(direct.launchForwardBoostCentimetersPerSecond == 700,
    "manifest value did not replace the global launch boost for this projectile")

-- Enabled with no native target: fire-time motion uses static vehicle-forward
-- at the 120m point without inventing target lead or a token.
local noTarget = fire("direct", 0, true, fallback)
assert(noTarget.aimLeadSeconds == 0 and noTarget.aimTargetToken == nil
    and math.abs(noTarget.aimDirection.X - 1) < 0.000001 and math.abs(noTarget.aimDirection.Y) < 0.000001
    and noTarget.aimPoint.X == 12200,
    "AutoAim without target did not use static vehicle-forward 120m point")

-- Guided projectile receives the native target handle/kinematics, but the
-- framework does not compute direct-fire lead for it.
local guided = fire("guided", 0, true, moving)
assert(guided.aimTargetToken == 0x4321 and guided.guidedTarget.position.Y == 300
    and guided.aimDirection.Y == 0 and guided.aimLeadSeconds == 0, "guided projectile did not receive native target handle")

-- Beam receives only the raw slot direction even when a target exists.
local beam = fire("beam", 0, true, moving)
assert(beam.aimDirection.X == 1 and beam.aimDirection.Y == 0
    and beam.aimTargetToken == nil and beam.guidedTarget == nil and beam.aimLeadSeconds == 0,
    "beam consumed target guidance instead of slot direction only")

print("PASS weapon runtime AutoAim boundary: off neutral, on fallback, direct lead, guided token, beam direction and per-projectile launch boost")
