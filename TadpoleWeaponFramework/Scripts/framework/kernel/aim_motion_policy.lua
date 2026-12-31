-- Pure declaration helpers for projectile-owned AutoAim motion policy.
-- AutoAim itself never reads this module; the firing/motion layer does.
local Policy = {
    DEFAULT = "direct",
    POLICIES = { direct = true, guided = true, beam = true },
}

local function finite(value)
    return type(value) == "number" and value == value and math.abs(value) ~= math.huge
end

local function boost(value, label)
    if value == nil then return nil end
    if not finite(value) or value < 0 then error(label .. " must be a non-negative finite number") end
    return value
end

function Policy.normalize(declaration, projectileId)
    if declaration == nil then return { policy = Policy.DEFAULT } end
    if type(declaration) ~= "table" then
        error(string.format("projectile %s aimMotion must be a table", tostring(projectileId)))
    end
    local selected = declaration.policy or Policy.DEFAULT
    if type(selected) ~= "string" or Policy.POLICIES[selected] ~= true then
        error(string.format("projectile %s aimMotion.policy must be direct, guided or beam", tostring(projectileId)))
    end
    return {
        policy = selected,
        launchForwardBoostMetersPerSecond = boost(declaration.launchForwardBoostMetersPerSecond,
            string.format("projectile %s aimMotion.launchForwardBoostMetersPerSecond", tostring(projectileId))),
    }
end

-- Optional runtime profile returned by provider.describeAimMotion(context).
-- It supplies projectile motion facts; target selection/direction policy stays
-- in the manifest so a fire call cannot silently change how AutoAim is used.
function Policy.normalizeProviderProfile(profile)
    if profile == nil then return {} end
    if type(profile) ~= "table" then return nil, "motion_profile_not_table" end
    -- Explicit false is the safe default when a Provider omits inheritance.
    -- Built-in Syn and Feedback both declare their actual value.
    local normalized = { inheritsCarrierVelocity = false }
    if profile.baseSpeedCentimetersPerSecond ~= nil then
        local speed = profile.baseSpeedCentimetersPerSecond
        if not finite(speed) or speed <= 0 then return nil, "invalid_base_speed" end
        normalized.baseSpeedCentimetersPerSecond = speed
    end
    if profile.inheritsCarrierVelocity ~= nil then
        if type(profile.inheritsCarrierVelocity) ~= "boolean" then return nil, "invalid_inherits_carrier_velocity" end
        normalized.inheritsCarrierVelocity = profile.inheritsCarrierVelocity
    end
    if profile.launchForwardBoostMetersPerSecond ~= nil then
        local ok, value = pcall(boost, profile.launchForwardBoostMetersPerSecond, "provider launch boost")
        if not ok then return nil, "invalid_launch_forward_boost" end
        normalized.launchForwardBoostMetersPerSecond = value
    end
    return normalized
end

-- Precedence: provider runtime value, manifest-declared value, global setting.
function Policy.effectiveForwardBoostMetersPerSecond(definition, profile, globalValue)
    local selected = finite(globalValue) and math.max(0, globalValue) or 0
    local declared = definition and definition.aimMotion or nil
    if declared and declared.launchForwardBoostMetersPerSecond ~= nil then
        selected = declared.launchForwardBoostMetersPerSecond
    end
    if profile and profile.launchForwardBoostMetersPerSecond ~= nil then
        selected = profile.launchForwardBoostMetersPerSecond
    end
    return selected
end

return Policy
