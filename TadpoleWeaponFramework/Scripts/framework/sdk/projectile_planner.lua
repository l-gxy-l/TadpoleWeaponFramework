-- Versioned, read-only projectile launch planning. Inputs and outputs are
-- plain Lua data: this module never reads or mutates Unreal objects.
local Launch = require("framework.kernel.launch")

local Planner = { VERSION = 1 }

local function finite(value)
    return type(value) == "number" and value == value and math.abs(value) ~= math.huge
end

local function failure(reason)
    return { ok = false, planVersion = Planner.VERSION, reason = reason }
end

local function vector(value)
    if type(value) ~= "table" then return nil end
    local x, y, z = value.X, value.Y, value.Z
    if x == nil then x = value.x end
    if y == nil then y = value.y end
    if z == nil then z = value.z end
    if not (finite(x) and finite(y) and finite(z)) then return nil end
    return { X = x, Y = y, Z = z }
end

local function copy(value)
    return { X = value.X, Y = value.Y, Z = value.Z }
end

local function component(value)
    if value == nil then return 0 end
    if not finite(value) then return nil end
    return value
end

function Planner.plan(request)
    if type(request) ~= "table" then return failure("request_not_table") end

    local origin = vector(request.origin)
    if origin == nil then return failure("invalid_origin") end

    local rotation = request.rotation
    if type(rotation) ~= "table" then return failure("invalid_rotation") end
    local pitch, yaw, roll = rotation.Pitch, rotation.Yaw, rotation.Roll
    if pitch == nil then pitch = rotation.pitch end
    if yaw == nil then yaw = rotation.yaw end
    if roll == nil then roll = rotation.roll end
    if not (finite(pitch) and finite(yaw) and finite(roll)) then return failure("invalid_rotation") end
    rotation = { Pitch = pitch, Yaw = yaw, Roll = roll }

    local offsets = request.spawnOffset
    if offsets == nil then offsets = {} end
    if type(offsets) ~= "table" then return failure("invalid_spawn_offset") end
    local forwardOffset = component(offsets.forward)
    local rightOffset = component(offsets.right)
    local upOffset = component(offsets.up)
    if forwardOffset == nil or rightOffset == nil or upOffset == nil then return failure("invalid_spawn_offset") end
    offsets = { forward = forwardOffset, right = rightOffset, up = upOffset }

    local speed = request.speedCentimetersPerSecond
    if not finite(speed) or speed <= 0 then return failure("invalid_speed") end

    local distance = request.maxDistanceMeters
    if distance ~= nil and (not finite(distance) or distance <= 0) then return failure("invalid_distance") end

    local forwardBoost = request.launchForwardBoostCentimetersPerSecond
    if forwardBoost == nil then forwardBoost = 0 end
    if not finite(forwardBoost) or forwardBoost < 0 then return failure("invalid_launch_forward_boost") end

    local carrierScale = request.carrierVelocityScale
    if carrierScale == nil then carrierScale = 0 end
    if not finite(carrierScale) or carrierScale < 0 then return failure("invalid_carrier_velocity_scale") end
    local carrier = nil
    if request.carrierVelocity ~= nil then
        carrier = vector(request.carrierVelocity)
        if carrier == nil then return failure("invalid_carrier_velocity") end
    end
    if carrierScale > 0 and carrier == nil then return failure("carrier_velocity_required") end

    local axes = Launch.basis(rotation)
    local aimDirection = axes.forward
    if request.aimDirection ~= nil then
        local requestedAim = vector(request.aimDirection)
        if requestedAim == nil then return failure("invalid_aim_direction") end
        local aimLength = Launch.magnitude(requestedAim)
        if not finite(aimLength) or aimLength <= 0.000001 then return failure("invalid_aim_direction") end
        aimDirection = { X=requestedAim.X/aimLength, Y=requestedAim.Y/aimLength, Z=requestedAim.Z/aimLength }
    end
    local spawnLocation = {
        X = origin.X + axes.forward.X * forwardOffset + axes.right.X * rightOffset + axes.up.X * upOffset,
        Y = origin.Y + axes.forward.Y * forwardOffset + axes.right.Y * rightOffset + axes.up.Y * upOffset,
        Z = origin.Z + axes.forward.Z * forwardOffset + axes.right.Z * rightOffset + axes.up.Z * upOffset,
    }
    if not (finite(spawnLocation.X) and finite(spawnLocation.Y) and finite(spawnLocation.Z)) then
        return failure("numeric_overflow")
    end
    local forwardBoostVelocity = {
        X = axes.forward.X * forwardBoost, Y = axes.forward.Y * forwardBoost, Z = axes.forward.Z * forwardBoost,
    }
    local inheritedVelocity = { X = 0, Y = 0, Z = 0 }
    if carrier ~= nil then
        inheritedVelocity = { X = carrier.X * carrierScale, Y = carrier.Y * carrierScale, Z = carrier.Z * carrierScale }
    end
    local externalVelocity = {
        X = inheritedVelocity.X + forwardBoostVelocity.X,
        Y = inheritedVelocity.Y + forwardBoostVelocity.Y,
        Z = inheritedVelocity.Z + forwardBoostVelocity.Z,
    }
    local baseVelocity, finalVelocity, finalSpeed, aimCompensated = nil, nil, nil, false
    if request.aimDirection ~= nil then
        local solved = Launch.solveAimVelocity(speed, aimDirection, externalVelocity)
        if solved then
            baseVelocity = solved.baseVelocity
            finalVelocity = solved.finalVelocity
            finalSpeed = solved.finalSpeed
            aimDirection = solved.direction
            aimCompensated = true
        end
    end
    if not baseVelocity then
        -- Without a reachable aimed solution, keep the ordinary neutral launch.
        if request.aimDirection ~= nil then aimDirection = axes.forward end
        baseVelocity = { X = aimDirection.X * speed, Y = aimDirection.Y * speed, Z = aimDirection.Z * speed }
        finalVelocity = {
            X = baseVelocity.X + externalVelocity.X,
            Y = baseVelocity.Y + externalVelocity.Y,
            Z = baseVelocity.Z + externalVelocity.Z,
        }
        finalSpeed = Launch.magnitude(finalVelocity)
    end
    if not finite(finalSpeed) then return failure("numeric_overflow") end
    if finalSpeed <= 0.000001 then return failure("zero_final_speed") end

    local result = {
        ok = true, planVersion = Planner.VERSION,
        origin = origin, rotation = rotation, spawnOffset = offsets,
        forward = copy(axes.forward), right = copy(axes.right), up = copy(axes.up),
        spawnLocation = spawnLocation, aimDirection = copy(aimDirection),
        baseVelocity = baseVelocity, inheritedVelocity = inheritedVelocity,
        aimCompensated = aimCompensated,
        launchForwardBoostCentimetersPerSecond = forwardBoost,
        launchForwardBoostVelocity = forwardBoostVelocity,
        finalVelocity = finalVelocity, finalSpeedCentimetersPerSecond = finalSpeed,
    }
    if distance ~= nil then
        local seconds = Launch.distanceToSeconds(finalSpeed, distance)
        if not finite(seconds) or seconds <= 0 then return failure("invalid_distance") end
        result.maxDistanceMeters = distance
        result.travelSeconds = seconds
    end
    return result
end

return Planner
