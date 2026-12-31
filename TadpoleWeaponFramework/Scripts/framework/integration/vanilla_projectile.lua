-- Reusable adapter for projectiles whose Actor class already exists in the game.
-- Geometry/carrier-velocity/travel-limit math comes from framework.kernel.launch;
-- this module only handles native class lookup, spawn and Start call binding.
local Support = require("framework.support")
local Launch = require("framework.kernel.launch")
local AimMotion = require("framework.integration.aim_motion")

local VanillaProjectile = {}
local classCache = {}
local valid = Support.isValid

local function resolveClass(classPath)
    if type(classPath) ~= "string" or classPath == "" then return nil end
    if valid(classCache[classPath]) then return classCache[classPath] end
    classCache[classPath] = nil
    if type(StaticFindObject) == "function" then
        local ok, value = pcall(StaticFindObject, classPath)
        if ok and valid(value) then classCache[classPath] = value; return value end
    end
    if type(LoadAsset) == "function" then
        local ok, value = pcall(LoadAsset, classPath)
        if ok and valid(value) then classCache[classPath] = value; return value end
    end
    return nil
end

function VanillaProjectile.launch(spec, context)
    if type(spec) ~= "table" then return { ok = false, reason = "vanilla_spec_unavailable" } end
    local geometry = Launch.resolveSpawn(context)
    if not geometry.ok then return { ok = false, reason = geometry.reason } end
    local class = resolveClass(spec.classPath)
    if not valid(class) then return { ok = false, reason = "native_projectile_class_unavailable" } end
    local spawnOk, actor = pcall(function()
        return geometry.world:SpawnActor(class, geometry.spawnLocation, geometry.rotation)
    end)
    if not spawnOk or not valid(actor) then return { ok = false, reason = "native_projectile_spawn_failed", error = tostring(actor) } end

    pcall(function() actor[spec.instigatorProperty or "Instigator"] = geometry.tadpole end)
    local speedProperty, rangeProperty = spec.speedProperty or "BubbleSpeed", spec.rangeProperty or "BubbleRange"
    local startMethod = spec.startMethod or "StartProjectile"
    local speedOk, speed = pcall(function() return actor[speedProperty] end)
    local rangeOk, range = pcall(function() return actor[rangeProperty] end)
    if not speedOk or not rangeOk or type(speed) ~= "number" or type(range) ~= "number" then
        pcall(function() actor:K2_DestroyActor() end)
        return { ok = false, reason = "native_projectile_defaults_unavailable" }
    end
    local launchOk, launchError = pcall(function() actor[startMethod](actor, geometry.forward, speed, range) end)
    if not launchOk then
        pcall(function() actor:K2_DestroyActor() end)
        return { ok = false, reason = "native_projectile_start_failed", error = tostring(launchError) }
    end

    local physics = {
        movementProperty = spec.movementProperty or "ProjectileMovement",
        velocityProperty = spec.velocityProperty or "Velocity", maxSpeedProperty = spec.maxSpeedProperty or "MaxSpeed",
    }
    local baseSpeed = nil
    pcall(function()
        local movement = actor[physics.movementProperty]
        local velocity = Launch.readVectorProperty(movement, physics.velocityProperty)
        baseSpeed = velocity and Launch.magnitude(velocity) or nil
    end)
    local carrierBoost = spec.inheritsCarrierVelocity == true
        and Launch.addCarrierVelocity(actor, context, physics) or { applied = false, reason = "provider_opt_out" }
    local forwardBoost = Launch.addForwardVelocity(actor, context, geometry, physics)
    if context.aimAssist ~= nil and context.aimPolicy == "direct" and baseSpeed ~= nil then
        local external = { X=0, Y=0, Z=0 }
        for _, extra in ipairs({
            carrierBoost.applied and carrierBoost.boost or nil,
            forwardBoost.applied and forwardBoost.boost or nil,
        }) do
            if extra then external.X = external.X + extra.X; external.Y = external.Y + extra.Y; external.Z = external.Z + extra.Z end
        end
        local solvedAim = AimMotion.solveDirect(context.aimAssist, geometry, baseSpeed, external, 10.0)
        if solvedAim then
            context.aimDirection = solvedAim.direction
            context.aimPoint = solvedAim.aimPoint
            context.aimLeadSeconds = solvedAim.leadSeconds
        end
    end
    local aimCompensation = context.aimDirection ~= nil and baseSpeed ~= nil
        and Launch.applyAimCompensation(actor, context, geometry, baseSpeed,
            { carrierBoost.applied and carrierBoost.boost or nil, forwardBoost.applied and forwardBoost.boost or nil }, physics)
        or { applied = false, reason = "no_aim_compensation" }
    local finalVelocityBoost = aimCompensation.applied and aimCompensation
        or (forwardBoost.applied and forwardBoost
        or (carrierBoost.applied and carrierBoost or nil)
        )
    local travelLimit = spec.applyMaxTravelMeters == false
        and { evaluated = false, reason = "provider_opt_out" }
        or Launch.capTravelDistance(actor, context, finalVelocityBoost, physics)
    return { ok = true, actor = actor, carrierBoost = carrierBoost, forwardBoost = forwardBoost,
        aimCompensation = aimCompensation, travelLimit = travelLimit, geometry = geometry }
end

return VanillaProjectile
