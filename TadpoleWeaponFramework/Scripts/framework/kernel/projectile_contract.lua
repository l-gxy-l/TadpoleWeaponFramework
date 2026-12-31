-- Versioned projectile manifest/provider contract and strict result validation.
local Contract = { VERSION = 3, MIN_SUPPORTED_VERSION = 2, SUPPORTED_VERSIONS = { [2] = true, [3] = true } }
local ThermalProfile = require("framework.kernel.thermal_profile")
local AimMotionPolicy = require("framework.kernel.aim_motion_policy")

local function nonempty(value) return type(value) == "string" and value ~= "" end

function Contract.normalize(definition)
    if type(definition) ~= "table" then error("projectile manifest must be a table") end
    local declaredVersion = definition.contractVersion
    if not Contract.SUPPORTED_VERSIONS[declaredVersion] then
        error(string.format("projectile %s must declare contractVersion=2 or contractVersion=3", tostring(definition.id)))
    end
    if not nonempty(definition.id) then error("projectile id must be a non-empty string") end
    if definition.projectileKind ~= "vanilla" and definition.projectileKind ~= "custom" then
        error(string.format("projectile %s must declare projectileKind='vanilla' or 'custom'", definition.id))
    end
    local provider = definition.provider
    if type(provider) ~= "table" then error(string.format("projectile %s provider must be a table", definition.id)) end
    local kind = type(definition.trigger) == "table" and (definition.trigger.kind or "instant") or nil
    local continuousV3 = declaredVersion >= 3 and kind == "continuous"
    if type(provider.fire) ~= "function" and not continuousV3 then
        error(string.format("projectile %s provider.fire(context) is required", definition.id))
    end
    for _, method in ipairs({ "canStartCharge", "onTriggerEvent", "onAttach", "onDetach", "describeAimMotion", "startContinuous", "stopContinuous" }) do
        if provider[method] ~= nil and type(provider[method]) ~= "function" then
            error(string.format("projectile %s provider.%s must be a function", definition.id, method))
        end
    end
    if kind == "continuous" then
        if declaredVersion < 3 then error(string.format("projectile %s continuous trigger requires contractVersion=3", definition.id)) end
        if type(provider.startContinuous) ~= "function" or type(provider.stopContinuous) ~= "function" then
            error(string.format("projectile %s continuous Provider requires startContinuous(context) and stopContinuous(context)", definition.id))
        end
        if definition.aimMotion ~= nil and definition.aimMotion.policy == "guided" then
            error(string.format("projectile %s continuous trigger cannot use guided aimMotion", definition.id))
        end
        if definition.thermal ~= nil and (type(definition.thermal) ~= "table" or definition.thermal.model ~= "perSecond") then
            error(string.format("projectile %s continuous thermal model must be perSecond", definition.id))
        end
    end
    if definition.itemTypeNames ~= nil then
        error(string.format("projectile %s itemTypeNames belongs to projectile modules, not the projectile manifest", definition.id))
    end
    if definition.chargeEffects ~= nil then
        if type(definition.chargeEffects) ~= "table" then error(string.format("projectile %s chargeEffects must be an array", definition.id)) end
        for _, effectId in ipairs(definition.chargeEffects) do
            if not nonempty(effectId) then error(string.format("projectile %s has invalid charge effect id", definition.id)) end
        end
    end
    if definition.sounds ~= nil and type(definition.sounds) ~= "table" then
        error(string.format("projectile %s sounds must be a table", definition.id))
    end
    local stored = {}
    for key, value in pairs(definition) do stored[key] = value end
    if definition.thermal ~= nil then
        stored.thermal = ThermalProfile.normalize(definition.thermal, definition.id)
    end
    stored.aimMotion = AimMotionPolicy.normalize(definition.aimMotion, definition.id)
    stored.contractVersion = declaredVersion
    stored.provider = provider
    return stored
end

-- Provider fire must explicitly declare success or a stable failure reason.
function Contract.acceptFireResult(result)
    if type(result) ~= "table" then return nil, "provider_result_not_table" end
    if result.ok == true then return result end
    if result.ok == false then
        if not nonempty(result.reason) then return nil, "provider_failure_without_reason" end
        return result
    end
    return nil, "provider_result_missing_ok_boolean"
end

function Contract.acceptReadyResult(ok, ...)
    if not ok then return nil, "provider_gate_error" end
    local ready, reason = ...
    if ready == true then return true end
    if ready == false then
        if reason ~= nil and not nonempty(reason) then return nil, "provider_gate_invalid_reason" end
        return false, reason or "not_ready"
    end
    return nil, "provider_gate_non_boolean"
end

return Contract
