-- Standard launch geometry and Newtonian launch helpers. Providers decide
-- whether to use them; the framework never owns intrinsic projectile tuning.
local Support = require("framework.support")

local Launch = {}
local valid, toVector = Support.isValid, Support.numericVector

local function readRotation(object, methodName)
    if not valid(object) then return nil end
    local ok, rotation = pcall(function() return object[methodName](object) end)
    if not ok or not rotation then return nil end
    local okp, pitch = pcall(function() return rotation.Pitch end)
    local oky, yaw = pcall(function() return rotation.Yaw end)
    local okr, roll = pcall(function() return rotation.Roll end)
    if okp and oky and okr and type(pitch) == "number" and type(yaw) == "number" and type(roll) == "number" then
        return { Pitch = pitch, Yaw = yaw, Roll = roll }
    end
    return nil
end

function Launch.basis(rotation)
    rotation = rotation or { Pitch = 0, Yaw = 0, Roll = 0 }
    local pitch, yaw, roll = math.rad(rotation.Pitch or 0), math.rad(rotation.Yaw or 0), math.rad(rotation.Roll or 0)
    local cp, sp, cy, sy, cr, sr = math.cos(pitch), math.sin(pitch), math.cos(yaw), math.sin(yaw), math.cos(roll), math.sin(roll)
    -- Unreal FRotationMatrix axes. Roll rotates the right/up pair around the
    -- local forward axis, so horizontal mount offsets gain a world-Z component
    -- when the carrier banks or rolls. Forward is unchanged by roll.
    return {
        forward = { X = cp * cy, Y = cp * sy, Z = sp },
        right = { X = sr * sp * cy - cr * sy, Y = sr * sp * sy + cr * cy, Z = -sr * cp },
        up = { X = -(cr * sp * cy + sr * sy), Y = cy * sr - cr * sp * sy, Z = cr * cp },
    }
end

function Launch.forwardVector(rotation) return Launch.basis(rotation).forward end
function Launch.rightVector(rotation) return Launch.basis(rotation).right end
function Launch.upVector(rotation) return Launch.basis(rotation).up end
function Launch.magnitude(vector)
    vector = toVector(vector)
    if not vector then return nil end
    return math.sqrt(vector.X * vector.X + vector.Y * vector.Y + vector.Z * vector.Z)
end

-- Solve for the intrinsic launch velocity Vb so that, after all external
-- velocity terms C are added, the final velocity points exactly along D:
--   Vfinal = S*D = Vb + C, with |Vb| fixed to the projectile's own speed.
-- Returns nil when the external velocity cannot be cancelled at that speed.
function Launch.solveAimVelocity(baseSpeed, desiredDirection, externalVelocity)
    baseSpeed = tonumber(baseSpeed)
    local d, c = toVector(desiredDirection), toVector(externalVelocity) or {X=0,Y=0,Z=0}
    if not d or baseSpeed ~= baseSpeed or baseSpeed <= 0.000001 or math.abs(baseSpeed) == math.huge then return nil end
    local dl = Launch.magnitude(d)
    if not dl or dl <= 0.000001 then return nil end
    d = { X=d.X/dl, Y=d.Y/dl, Z=d.Z/dl }
    local dDotC = d.X*c.X + d.Y*c.Y + d.Z*c.Z
    local c2 = c.X*c.X + c.Y*c.Y + c.Z*c.Z
    local discriminant = dDotC*dDotC - c2 + baseSpeed*baseSpeed
    if discriminant < -0.000001 then return nil end
    local finalSpeed = dDotC + math.sqrt(math.max(0.0, discriminant))
    if finalSpeed <= 0.000001 then return nil end
    local baseVelocity = { X=finalSpeed*d.X-c.X, Y=finalSpeed*d.Y-c.Y, Z=finalSpeed*d.Z-c.Z }
    local finalVelocity = { X=finalSpeed*d.X, Y=finalSpeed*d.Y, Z=finalSpeed*d.Z }
    local solvedSpeed = Launch.magnitude(baseVelocity)
    if not solvedSpeed or math.abs(solvedSpeed-baseSpeed) > math.max(0.001, baseSpeed*0.0001) then return nil end
    return { baseVelocity=baseVelocity, finalVelocity=finalVelocity, finalSpeed=finalSpeed, direction=d }
end

function Launch.readVectorProperty(object, property)
    if not valid(object) then return nil end
    local ok, value = pcall(function() return object[property] end)
    return ok and value ~= nil and toVector(value) or nil
end

function Launch.writeProperty(object, property, value)
    if not valid(object) then return false end
    return (pcall(function() object[property] = value end))
end

-- Resolve carrier attitude and spawn offset into world-space launch geometry.
-- Aim direction is the carrier's own forward axis; camera/crosshair rotation
-- is deliberately ignored. Mount offsets and forward share the actor rotation
-- (including Roll), so rolled hardpoints rotate around the vehicle.
function Launch.resolveSpawn(context)
    local tadpole = context and context.tadpole
    if not valid(tadpole) then return { ok = false, reason = "tadpole_unavailable" } end
    local worldOk, world = pcall(function() return tadpole:GetWorld() end)
    if not worldOk or not valid(world) then return { ok = false, reason = "world_unavailable" } end
    local locationOk, location = pcall(function() return tadpole:K2_GetActorLocation() end)
    if not locationOk or not location then return { ok = false, reason = "tadpole_location_unavailable" } end
    local rotation = readRotation(tadpole, "K2_GetActorRotation")
        or readRotation(tadpole, "GetActorRotation")
    if not rotation then return { ok = false, reason = "tadpole_rotation_unavailable" } end
    local axes = Launch.basis(rotation)
    local instance = context and context.weaponInstance
    if type(instance) ~= "table" then return { ok = false, reason = "weapon_instance_unavailable" } end
    local offset = instance.spawnOffset or {}
    local forwardOffset, rightOffset, upOffset = tonumber(offset.forward) or 0, tonumber(offset.right) or 0, tonumber(offset.up) or 0
    local spawnLocation = {
        X = (location.X or location.x or 0) + axes.forward.X * forwardOffset + axes.right.X * rightOffset + axes.up.X * upOffset,
        Y = (location.Y or location.y or 0) + axes.forward.Y * forwardOffset + axes.right.Y * rightOffset + axes.up.Y * upOffset,
        Z = (location.Z or location.z or 0) + axes.forward.Z * forwardOffset + axes.right.Z * rightOffset + axes.up.Z * upOffset,
    }
    -- Native aim assist may override only the launch direction. Mount offsets
    -- and the one-shot forward velocity term remain in the carrier basis.
    local requestedAim = toVector(context and context.aimDirection)
    local launchForward = axes.forward
    if requestedAim then
        local requestedLength = Launch.magnitude(requestedAim)
        if requestedLength and requestedLength > 0.000001 then
            launchForward = { X=requestedAim.X/requestedLength, Y=requestedAim.Y/requestedLength, Z=requestedAim.Z/requestedLength }
        end
    end
    return {
        ok = true, world = world, tadpole = tadpole, rotation = rotation, axes = axes,
        forward = launchForward, carrierForward = axes.forward, right = axes.right, up = axes.up,
        location = location, spawnLocation = spawnLocation,
    }
end

-- Add carrier world velocity to an actor's current projectile velocity. This
-- runs after native/provider launch has finalized Velocity, so both contribute.
function Launch.addCarrierVelocity(actor, context, options)
    options = options or {}
    local scale, carrier = tonumber(context and context.carrierVelocityScale), toVector(context and context.carrierVelocity)
    if not scale or scale <= 0 or not carrier then return { applied = false, reason = "disabled_or_no_carrier_velocity" } end
    local property = options.movementProperty or "ProjectileMovement"
    local okMovement, movement = pcall(function() return actor[property] end)
    if not okMovement or not valid(movement) then return { applied = false, reason = "projectile_movement_unavailable" } end
    local before = Launch.readVectorProperty(movement, options.velocityProperty or "Velocity")
    if not before then return { applied = false, reason = "provider_velocity_unavailable" } end
    local boost = { X = carrier.X * scale, Y = carrier.Y * scale, Z = carrier.Z * scale }
    local result = { X = before.X + boost.X, Y = before.Y + boost.Y, Z = before.Z + boost.Z }
    if not Launch.writeProperty(movement, options.velocityProperty or "Velocity", result) then
        return { applied = false, reason = "provider_velocity_write_failed" }
    end
    local magnitude, raisedMaxSpeed = Launch.magnitude(result), false
    local maxProperty = options.maxSpeedProperty or "MaxSpeed"
    local okMax, maxSpeed = pcall(function() return movement[maxProperty] end)
    if okMax and type(maxSpeed) == "number" and maxSpeed > 0 and maxSpeed < magnitude then
        raisedMaxSpeed = Launch.writeProperty(movement, maxProperty, magnitude + 0.001)
    end
    return { applied = true, scale = scale, carrierVelocity = carrier, boost = boost,
        velocityBefore = before, velocityAfter = result, speedAfter = magnitude, raisedMaxSpeed = raisedMaxSpeed }
end

-- One-shot launch kinematics: add a positive velocity increment along the
-- carrier's forward axis. This is applied after provider/PFR and carrier
-- inheritance, then no timer or per-frame callback is needed.
function Launch.addForwardVelocity(actor, context, geometry, options)
    options = options or {}
    local boost = tonumber(context and context.launchForwardBoostCentimetersPerSecond)
    if not boost or boost <= 0 or boost ~= boost or math.abs(boost) == math.huge then
        return { applied = false, reason = "disabled_or_no_forward_boost" }
    end
    local forward = toVector(geometry and (geometry.carrierForward or geometry.forward))
    local forwardLength = forward and Launch.magnitude(forward) or nil
    if not forwardLength or forwardLength <= 0.000001 then
        return { applied = false, reason = "forward_direction_unavailable" }
    end
    local property = options.movementProperty or "ProjectileMovement"
    local okMovement, movement = pcall(function() return actor[property] end)
    if not okMovement or not valid(movement) then return { applied = false, reason = "projectile_movement_unavailable" } end
    local velocityProperty = options.velocityProperty or "Velocity"
    local before = Launch.readVectorProperty(movement, velocityProperty)
    if not before then return { applied = false, reason = "provider_velocity_unavailable" } end
    local scale = boost / forwardLength
    local boostVector = { X = forward.X * scale, Y = forward.Y * scale, Z = forward.Z * scale }
    local result = { X = before.X + boostVector.X, Y = before.Y + boostVector.Y, Z = before.Z + boostVector.Z }
    if not Launch.writeProperty(movement, velocityProperty, result) then
        return { applied = false, reason = "provider_velocity_write_failed" }
    end
    local magnitude, raisedMaxSpeed = Launch.magnitude(result), false
    local maxProperty = options.maxSpeedProperty or "MaxSpeed"
    local okMax, maxSpeed = pcall(function() return movement[maxProperty] end)
    if okMax and type(maxSpeed) == "number" and maxSpeed > 0 and maxSpeed < magnitude then
        raisedMaxSpeed = Launch.writeProperty(movement, maxProperty, magnitude + 0.001)
    end
    return { applied = true, forwardBoostCentimetersPerSecond = boost, boost = boostVector,
        velocityBefore = before, velocityAfter = result, speedAfter = magnitude, raisedMaxSpeed = raisedMaxSpeed }
end

-- Apply exact aim compensation to an already launched vanilla projectile.
-- `additions` are the actual applied carrier/inherited/boost velocity vectors.
function Launch.applyAimCompensation(actor, context, geometry, baseSpeed, additions, options)
    local desired = toVector(context and context.aimDirection)
    if not desired then return { applied=false, reason="no_aim_direction" } end
    local external = {X=0,Y=0,Z=0}
    for _, extra in ipairs(additions or {}) do
        local v = toVector(extra)
        if v then external.X=external.X+v.X; external.Y=external.Y+v.Y; external.Z=external.Z+v.Z end
    end
    local solved = Launch.solveAimVelocity(baseSpeed, desired, external)
    if not solved then return { applied=false, reason="aim_velocity_unsolvable" } end
    options = options or {}
    local property = options.movementProperty or "ProjectileMovement"
    local okMovement, movement = pcall(function() return actor[property] end)
    if not okMovement or not valid(movement) then return { applied=false, reason="projectile_movement_unavailable" } end
    local velocityProperty = options.velocityProperty or "Velocity"
    if not Launch.writeProperty(movement, velocityProperty, solved.finalVelocity) then return { applied=false, reason="velocity_write_failed" } end
    local maxProperty=options.maxSpeedProperty or "MaxSpeed"
    local okMax,maxSpeed=pcall(function() return movement[maxProperty] end)
    if okMax and type(maxSpeed)=="number" and maxSpeed < solved.finalSpeed then
        Launch.writeProperty(movement,maxProperty,solved.finalSpeed+0.001)
    end
    return { applied=true, baseSpeed=baseSpeed, externalVelocity=external,
        baseVelocity=solved.baseVelocity, finalVelocity=solved.finalVelocity,
        velocityAfter=solved.finalVelocity, finalSpeed=solved.finalSpeed, direction=solved.direction }
end

function Launch.distanceToSeconds(speedCentimetersPerSecond, meters)
    speedCentimetersPerSecond, meters = tonumber(speedCentimetersPerSecond), tonumber(meters)
    if not speedCentimetersPerSecond or speedCentimetersPerSecond <= 0.000001 or not meters or meters <= 0 then return nil end
    return meters * 100.0 / speedCentimetersPerSecond
end

-- Convert a maximum straight-line distance to native actor lifespan. Never
-- extends a shorter provider-assigned lifespan; no Lua Tick is involved.
function Launch.capTravelDistance(actor, context, carrierBoost, options)
    options = options or {}
    local requestedMeters = tonumber(context and context.projectileMaxTravelMeters)
    if not requestedMeters or requestedMeters <= 0 then return { evaluated = false, reason = "disabled" } end
    local velocity = carrierBoost and carrierBoost.applied and carrierBoost.velocityAfter or nil
    local movement = nil
    local movementProperty = options.movementProperty or "ProjectileMovement"
    if not velocity then
        local ok
        ok, movement = pcall(function() return actor[movementProperty] end)
        if not ok or not valid(movement) then return { evaluated = false, reason = "projectile_movement_unavailable" } end
        velocity = Launch.readVectorProperty(movement, options.velocityProperty or "Velocity")
    end
    if not velocity then return { evaluated = false, reason = "final_velocity_unavailable" } end
    local speed = Launch.magnitude(velocity)
    if speed <= 0.000001 then return { evaluated = true, requestedMeters = requestedMeters, reason = "zero_speed" } end
    local maxSeconds = Launch.distanceToSeconds(speed, requestedMeters)
    local getOk, previous = pcall(function() return actor:GetLifeSpan() end)
    previous = getOk and tonumber(previous) or nil
    local previousLifeSpan = previous and previous > 0 and previous or 0
    local finalSeconds, limitedBy = maxSeconds, "distance"
    if previousLifeSpan > 0 and previousLifeSpan <= maxSeconds + 0.000001 then finalSeconds, limitedBy = previousLifeSpan, "existing_lifespan" end
    local changed = false
    if limitedBy == "distance" then
        local ok, error = pcall(function() actor:SetLifeSpan(finalSeconds) end)
        if not ok then return { evaluated = true, requestedMeters = requestedMeters, speedUsed = speed,
            previousLifeSpan = previousLifeSpan, reason = "set_lifespan_failed", error = tostring(error) } end
        changed = true
    end
    return { evaluated = true, requestedMeters = requestedMeters, speedUsed = speed,
        previousLifeSpan = previousLifeSpan, appliedSeconds = finalSeconds, limitedBy = limitedBy, changed = changed }
end

return Launch
