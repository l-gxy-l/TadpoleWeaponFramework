-- Projectile-owned consumption of the vehicle AutoAim state. AimAssist emits
-- only target/direction/kinematics; this layer decides whether a projectile
-- performs direct-fire lead/velocity compensation, uses a guided target token,
-- or consumes only the slot direction for a beam.
local Geometry = require("framework.kernel.aim_geometry")
local Launch = require("framework.kernel.launch")
local Support = require("framework.support")

local AimMotion = {}

local function vector(value)
    if type(value) ~= "table" then return nil end
    local x, y, z = tonumber(value.X), tonumber(value.Y), tonumber(value.Z)
    if not (x and y and z and x == x and y == y and z == z
        and math.abs(x) ~= math.huge and math.abs(y) ~= math.huge and math.abs(z) ~= math.huge) then return nil end
    return { X=x, Y=y, Z=z }
end

local function normalized(value)
    local v = vector(value)
    if not v then return nil end
    local length = math.sqrt(v.X*v.X + v.Y*v.Y + v.Z*v.Z)
    if length <= 0.000001 then return nil end
    return { X=v.X/length, Y=v.Y/length, Z=v.Z/length }
end

function AimMotion.neutralize(context)
    if type(context) ~= "table" then return end
    context.aimAssist = nil
    context.aimPolicy = nil
    context.aimDirection = nil
    context.aimPoint = nil
    context.aimLeadSeconds = nil
    context.aimTargetToken = nil
    context.guidedTarget = nil
end

-- External launch velocity terms used both for direct-fire lead prediction and
-- the subsequent exact velocity compensation solve.
function AimMotion.externalVelocity(context, geometry)
    local external = { X=0, Y=0, Z=0 }
    local carrier = vector(context.carrierVelocity)
    local scale = tonumber(context.carrierVelocityScale) or 0
    local profile = context.aimMotionProfile
    if carrier and scale > 0 and profile and profile.inheritsCarrierVelocity == true then
        external.X = carrier.X * scale
        external.Y = carrier.Y * scale
        external.Z = carrier.Z * scale
    end
    local boost = tonumber(context.launchForwardBoostCentimetersPerSecond) or 0
    local carrierForward = geometry and (geometry.carrierForward or geometry.forward) or nil
    local forward = normalized(carrierForward)
    if forward and boost > 0 then
        external.X = external.X + forward.X * boost
        external.Y = external.Y + forward.Y * boost
        external.Z = external.Z + forward.Z * boost
    end
    return external
end

-- Direct-fire motion policy. A moving target is led only for that projectile's
-- own base speed and actual external velocity terms. With no target this keeps
-- the native slot direction toward the reticle's maximum-distance point.
function AimMotion.solveDirect(state, geometry, baseSpeed, externalVelocity, maxTime)
    local raw = normalized(state and state.direction)
    if not raw then return nil end
    local result = {
        direction = raw,
        leadSeconds = 0.0,
        aimPoint = vector(state.aimPoint) or vector(state.targetPosition) or raw,
        leadApplied = false,
    }
    if state.hasTarget == true and geometry and geometry.ok then
        local targetPosition = vector(state.targetPosition)
        local targetVelocity = vector(state.targetVelocity) or { X=0, Y=0, Z=0 }
        local predicted, seconds, point = Geometry.interceptDirection(
            geometry.spawnLocation, targetPosition, targetVelocity, tonumber(baseSpeed),
            vector(externalVelocity) or { X=0, Y=0, Z=0 }, maxTime or 10.0)
        if predicted then
            result.direction, result.leadSeconds, result.aimPoint = predicted, seconds, point
            result.leadApplied = true
        end
    end
    return result
end

-- Apply the manifest-selected policy to a provider context. The raw native
-- state is always attached as context.aimAssist for diagnostics; fields used
-- by the provider are deliberately narrowed by policy.
function AimMotion.apply(context, state, policy)
    AimMotion.neutralize(context)
    if type(context) ~= "table" or type(state) ~= "table" then return nil end
    policy = policy or "direct"
    context.aimAssist = state
    context.aimPolicy = policy
    if state.neutral == true then
        local geometry = Launch.resolveSpawn(context)
        if not geometry.ok then return nil end
        local forward = normalized(geometry.carrierForward or geometry.forward)
        if not forward then return nil end
        local distance = tonumber(state.maxDistanceCm) or 12000.0
        context.aimDirection = forward
        context.aimPoint = {
            X=geometry.spawnLocation.X + forward.X * distance,
            Y=geometry.spawnLocation.Y + forward.Y * distance,
            Z=geometry.spawnLocation.Z + forward.Z * distance,
        }
        context.aimLeadSeconds = 0.0
        return context.aimDirection
    end
    local raw = normalized(state.direction)
    if not raw then return nil end
    if policy == "direct" then
        local geometry = Launch.resolveSpawn(context)
        if not geometry.ok then return nil end
        local external = AimMotion.externalVelocity(context, geometry)
        local profile = type(context.aimMotionProfile) == "table" and context.aimMotionProfile or {}
        local baseSpeed = tonumber(profile.baseSpeedCentimetersPerSecond)
        local solved = AimMotion.solveDirect(state, geometry, baseSpeed, external, 10.0)
        if not solved then return nil end
        context.aimDirection = solved.direction
        context.aimPoint = solved.aimPoint
        context.aimLeadSeconds = solved.leadSeconds
        if state.hasTarget == true then context.aimTargetToken = state.targetToken end
    elseif policy == "guided" then
        context.aimDirection = raw
        context.aimPoint = vector(state.aimPoint) or vector(state.targetPosition)
        context.aimLeadSeconds = 0.0
        if state.hasTarget == true and state.targetToken then
            context.aimTargetToken = state.targetToken
            context.guidedTarget = {
                token = state.targetToken, position = vector(state.targetPosition),
                velocity = vector(state.targetVelocity),
            }
        end
    elseif policy == "beam" then
        context.aimDirection = raw
        context.aimPoint = vector(state.aimPoint) or vector(state.targetPosition)
        context.aimLeadSeconds = 0.0
    end
    return context.aimDirection
end

return AimMotion
