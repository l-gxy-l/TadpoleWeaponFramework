-- Pure input-trigger controller. Holding state is stored as flat numeric fields:
-- the only in-hold check is now - startedAt >= requiredSeconds. Result tables
-- are created only for meaningful press/release transitions (or explicit status).

local Trigger = {}
local Controller = {}
Controller.__index = Controller

local KIND_CODE = { instant = 0, hold_required = 1, hold_optional = 2, auto = 3, continuous = 4 }
local NONE = { action = "none" }
local HOLDING_PROGRESS = { action = "holding", event = "progress", ready = false }
local HOLDING_READY = { action = "holding", event = "ready", ready = true }
local AUTO_HOLDING = { action = "auto_holding", kind = "auto" }
local CONTINUOUS_HOLDING = { action = "continuous_holding", kind = "continuous" }

local function policyFor(module)
    local raw = module and module.trigger or nil
    local kind = raw and raw.kind or "instant"
    if kind == "instant" then return { kind = kind } end
    if kind == "hold_required" then
        local seconds = tonumber(raw.holdSeconds)
        if seconds == nil or seconds <= 0 then
            error(string.format("module %s hold_required needs holdSeconds > 0", tostring(module.id)))
        end
        return { kind = kind, requiredSeconds = seconds }
    end
    if kind == "hold_optional" then
        local seconds = tonumber(raw.fullChargeSeconds) or 2.0
        if seconds <= 0 then seconds = 2.0 end
        return { kind = kind, requiredSeconds = seconds }
    end
    if kind == "auto" then
        local seconds = tonumber(raw.intervalSeconds)
        if seconds == nil or seconds <= 0 or seconds ~= seconds or seconds == math.huge then
            error(string.format("module %s auto needs intervalSeconds > 0", tostring(module.id)))
        end
        return { kind = kind, intervalSeconds = seconds }
    end
    if kind == "continuous" then return { kind = kind } end
    error(string.format("module %s has unknown trigger kind: %s", tostring(module and module.id), tostring(kind)))
end

Trigger.policyFor = policyFor

function Trigger.new()
    return setmetatable({
        _startedAt = nil, _requiredSeconds = 0, _intervalSeconds = nil,
        _kindCode = 0, _kind = nil, _moduleId = nil,
    }, Controller)
end

function Controller:isHolding()
    return self._startedAt ~= nil
end

function Controller:isAutoHolding()
    return self._startedAt ~= nil and self._kindCode == 3
end

function Controller:isContinuousHolding()
    return self._startedAt ~= nil and self._kindCode == 4
end

-- Allocation-free fast checks for native-driven visuals/log throttles.
function Controller:isReady(now)
    return self._startedAt ~= nil and now - self._startedAt >= self._requiredSeconds
end

function Controller:elapsed(now)
    if self._startedAt == nil then return 0 end
    local elapsed = now - self._startedAt
    return elapsed > 0 and elapsed or 0
end

function Controller:_info(now)
    if self._startedAt == nil then return nil end
    local held = now - self._startedAt
    if held < 0 then held = 0 end
    local required = self._requiredSeconds
    if self._kindCode == 3 or self._kindCode == 4 then
        return {
            kind = self._kind, startedAt = self._startedAt, heldSeconds = held,
            intervalSeconds = self._intervalSeconds, normalized = 0, ready = false,
        }
    end
    return {
        kind = self._kind,
        startedAt = self._startedAt,
        heldSeconds = held,
        normalized = held >= required and 1 or (held / required),
        ready = held >= required,
        requiredSeconds = required,
    }
end

function Controller:onPress(module, now)
    if self._startedAt ~= nil or module == nil then return NONE end
    local policy = policyFor(module)
    local code = KIND_CODE[policy.kind]
    if code == 0 then
        return {
            action = "fire",
            source = "press",
            trigger = { kind = "instant", heldSeconds = 0, normalized = 0 },
        }
    end
    self._moduleId = module.id
    self._kind = policy.kind
    self._kindCode = code
    self._requiredSeconds = policy.requiredSeconds or 0
    self._intervalSeconds = policy.intervalSeconds
    self._startedAt = now
    if code == 3 then
        return {
            action = "auto", event = "started", source = "press",
            trigger = {
                kind = "auto", startedAt = now, heldSeconds = 0,
                intervalSeconds = policy.intervalSeconds,
            },
        }
    end
    if code == 4 then
        return {
            action = "continuous", event = "started", source = "press",
            trigger = { kind = "continuous", startedAt = now, heldSeconds = 0 },
        }
    end
    return {
        action = "holding",
        event = "started",
        trigger = {
            kind = policy.kind, startedAt = now, heldSeconds = 0,
            normalized = 0, ready = false, requiredSeconds = policy.requiredSeconds,
        },
    }
end

function Controller:update(isDown, activeModule, now)
    local startedAt = self._startedAt
    if startedAt == nil then return NONE end
    if activeModule == nil or activeModule.id ~= self._moduleId then
        self._startedAt, self._moduleId, self._kind, self._kindCode, self._intervalSeconds = nil, nil, nil, 0, nil
        return { action = "cancel", reason = "module_changed" }
    end

    if self._kindCode == 3 then
        if isDown then return AUTO_HOLDING end
        local info = self:_info(now)
        self._startedAt, self._moduleId, self._kind, self._kindCode, self._intervalSeconds = nil, nil, nil, 0, nil
        return { action = "stop", reason = "released", trigger = info }
    end
    if self._kindCode == 4 then
        if isDown then return CONTINUOUS_HOLDING end
        local info = self:_info(now)
        self._startedAt, self._moduleId, self._kind, self._kindCode, self._intervalSeconds = nil, nil, nil, 0, nil
        return { action = "stop_continuous", reason = "released", trigger = info }
    end

    -- The hot holding check is exactly one subtraction/comparison and returns
    -- one of two immutable result tables; no _info/status table is allocated.
    local ready = now - startedAt >= self._requiredSeconds
    if isDown then return ready and HOLDING_READY or HOLDING_PROGRESS end

    local info = self:_info(now)
    self._startedAt, self._moduleId, self._kind, self._kindCode, self._intervalSeconds = nil, nil, nil, 0, nil
    if not ready then
        return { action = "cancel", reason = "insufficient_hold", trigger = info }
    end
    return { action = "fire", source = "release", trigger = info }
end

function Controller:cancel(reason)
    if self._startedAt == nil then return false end
    self._startedAt, self._moduleId, self._kind, self._kindCode, self._intervalSeconds = nil, nil, nil, 0, nil
    self._lastCancelReason = reason
    return true
end

function Controller:status(now)
    if self._startedAt == nil then return nil end
    local info = self:_info(now)
    info.moduleId = self._moduleId
    return info
end

return Trigger
