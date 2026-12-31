-- One installed weapon. Each instance owns its trigger state and fire call.

local Trigger = require("framework.kernel.trigger")
local Contract = require("framework.kernel.projectile_contract")

local WeaponInstance = {}
WeaponInstance.__index = WeaponInstance

function WeaponInstance.new(definition, mount, hardpoint, trackIndex, chargeEffect, hostId)
    local anchor = mount.anchor or {}
    local localOffset = hardpoint.offset or {}
    local spawnOffset = {
        forward = (tonumber(anchor.forward) or 0) + (tonumber(localOffset.forward) or 0),
        right = (tonumber(anchor.right) or 0) + (tonumber(localOffset.right) or 0),
        up = (tonumber(anchor.up) or 0) + (tonumber(localOffset.up) or 0),
    }
    local triggerDefinition = chargeEffect or {
        id = definition.id .. ".inline_trigger",
        trigger = definition.trigger or { kind = "instant" },
        hud = definition.hud,
        sounds = definition.sounds,
    }
    local prefix = hostId and (tostring(hostId) .. ".") or ""
    local slotPrefix = hostId and (tostring(hostId) .. ":") or ""
    local instance = setmetatable({
        id = string.format("%s%s.%s:%s", prefix, mount.id, hardpoint.id, definition.id),
        definition = definition,
        definitionId = definition.id,
        chargeEffect = chargeEffect,
        thermalProfile = chargeEffect == nil and definition.thermal or nil,
        triggerDefinition = triggerDefinition,
        mount = mount,
        mountId = mount.id,
        slotKey = slotPrefix .. tostring(mount.id) .. ":" .. tostring(hardpoint.id),
        hostId = hostId,
        hardpoint = hardpoint,
        hardpointId = hardpoint.id,
        trackIndex = trackIndex,
        spawnOffset = spawnOffset,
        trigger = Trigger.new(),
        channelId = nil,
        providerWait = nil,
        holdReadyLogged = false,
        fireCount = 0,
        lastResult = nil,
        providerState = {},
        attached = true,
    }, WeaponInstance)
    local provider = definition.provider
    if provider.onAttach then
        local ok, err = pcall(provider.onAttach, instance)
        if not ok then instance.attachError = tostring(err) end
    end
    return instance
end

function WeaponInstance:fire(context)
    local now = tonumber(context and context.now) or 0
    local ok, raw = pcall(self.definition.provider.fire, context)
    if not ok then
        self.lastResult = { ok = false, reason = "provider_error", detail = tostring(raw) }
        return self.lastResult
    end
    local result, contractError = Contract.acceptFireResult(raw)
    if contractError then
        self.lastResult = {
            ok = false, reason = "invalid_provider_result", detail = contractError,
            instanceId = self.id,
        }
        return self.lastResult
    end
    if result.ok == false then
        result.instanceId = self.id
        self.lastResult = result
        return result
    end
    self.fireCount = self.fireCount + 1
    if type(result) == "table" then
        result.ok, result.instanceId, result.fireCount = true, self.id, self.fireCount
        self.lastResult = result
    else
        self.lastResult = { ok = true, instanceId = self.id, fireCount = self.fireCount }
    end
    return self.lastResult
end

function WeaponInstance:startContinuous(context)
    local provider = self.definition.provider
    if type(provider.startContinuous) ~= "function" then
        return { ok=false, reason="continuous_provider_unavailable", instanceId=self.id }
    end
    local ok, raw = pcall(provider.startContinuous, context)
    if not ok then self.lastResult={ok=false,reason="provider_error",detail=tostring(raw)}; return self.lastResult end
    local result, contractError = Contract.acceptFireResult(raw)
    if contractError then
        self.lastResult={ok=false,reason="invalid_provider_result",detail=contractError,instanceId=self.id}
        return self.lastResult
    end
    if result.ok == false then result.instanceId=self.id; self.lastResult=result; return result end
    result.ok, result.instanceId = true, self.id
    self.lastResult=result
    return result
end

function WeaponInstance:stopContinuous(context)
    local provider = self.definition.provider
    if type(provider.stopContinuous) ~= "function" then return { ok=false, reason="continuous_provider_unavailable" } end
    local ok, raw = pcall(provider.stopContinuous, context)
    if not ok then return { ok=false, reason="provider_error", detail=tostring(raw) } end
    local result, contractError = Contract.acceptFireResult(raw)
    if contractError then return { ok=false, reason="invalid_provider_result", detail=contractError } end
    return result
end

function WeaponInstance:notify(event, context)
    local callback = self.definition.provider.onTriggerEvent
    if type(callback) == "function" then pcall(callback, event, context) end
end

function WeaponInstance:detach(reason)
    if not self.attached then return false end
    self.attached = false
    local callback = self.definition.provider.onDetach
    if type(callback) == "function" then pcall(callback, self, reason or "detached") end
    return true
end

function WeaponInstance:setProviderState(key, value)
    if type(self.providerState) ~= "table" then self.providerState = {} end
    self.providerState[key] = value
end

function WeaponInstance:getProviderState(key, default)
    if type(self.providerState) ~= "table" then return default end
    local value = self.providerState[key]
    if value == nil then return default end
    return value
end

return WeaponInstance
