-- Pure registry for projectile Providers. Inventory/module availability lives
-- in framework.kernel.projectile_modules and is deliberately not stored here.
-- This mod never owns projectile classes, speed, range, damage, or spawn logic.
local Contract = require("framework.kernel.projectile_contract")

local Registry = {}
Registry.__index = Registry

local function validateTrigger(definition)
    local trigger = definition.trigger
    if type(trigger) ~= "table" then
        error(string.format("projectile type %s must declare a trigger table", definition.id))
    end
    local kind = trigger.kind or "instant"
    if kind == "instant" then return end
    if kind == "hold_required" then
        local seconds = tonumber(trigger.holdSeconds)
        if seconds == nil or seconds <= 0 then
            error(string.format("projectile type %s hold_required needs holdSeconds > 0", definition.id))
        end
        return
    end
    if kind == "hold_optional" then
        local seconds = tonumber(trigger.fullChargeSeconds) or 2.0
        if seconds <= 0 then
            error(string.format("projectile type %s hold_optional needs fullChargeSeconds > 0", definition.id))
        end
        return
    end
    if kind == "auto" then
        local seconds = tonumber(trigger.intervalSeconds)
        if seconds == nil or seconds <= 0 or seconds ~= seconds or seconds == math.huge then
            error(string.format("projectile type %s auto needs intervalSeconds > 0", definition.id))
        end
        return
    end
    if kind == "continuous" then return end
    error(string.format("projectile type %s has unknown trigger kind: %s", definition.id, tostring(kind)))
end

local function validate(definition)
    local stored = Contract.normalize(definition)
    if stored.chargeEffects == nil and stored.trigger ~= nil then validateTrigger(stored) end
    if stored.thermal ~= nil and (stored.trigger == nil or (stored.trigger.kind or "instant") ~= "auto") then
        error(string.format("projectile type %s thermal requires trigger.kind='auto'", stored.id))
    end
    return stored
end

function Registry.new()
    return setmetatable({ _types = {}, _order = {} }, Registry)
end

function Registry:register(definition)
    definition = validate(definition)
    local id = definition.id
    if self._types[id] ~= nil then
        error(string.format("duplicate projectile type id: %s", id))
    end

    local stored = {}
    for key, value in pairs(definition) do stored[key] = value end
    stored.displayName = stored.displayName or id
    stored.description = stored.description or ""
    self._types[id] = stored
    self._order[#self._order + 1] = id
    return stored
end

function Registry:get(id)
    return self._types[id]
end

function Registry:require(id)
    local definition = self:get(id)
    if definition == nil then error(string.format("unknown projectile type id: %s", tostring(id))) end
    return definition
end

function Registry:list()
    local out = {}
    for _, id in ipairs(self._order) do out[#out + 1] = self._types[id] end
    return out
end

return Registry
