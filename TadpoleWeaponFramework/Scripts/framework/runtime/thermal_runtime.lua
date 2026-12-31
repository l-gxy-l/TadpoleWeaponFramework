-- Event-driven, lazily integrated per-instance weapon heat. Capacities and
-- rates are stored in framework percent points (100% default). Lua wakes only
-- on fire/stop/sample edges and one one-shot timer at the cooling-to-zero edge;
-- native HUD drivers interpolate the visible bar between those events.
local ThermalProfile = require("framework.kernel.thermal_profile")

local ThermalRuntime = { DEFAULT_CAPACITY = 100.0 }
ThermalRuntime.__index = ThermalRuntime

local function finitePositive(value)
    return type(value) == "number" and value == value and value > 0 and value ~= math.huge
end

function ThermalRuntime.new(options)
    options = options or {}
    return setmetatable({
        now = options.now or os.clock, schedule = options.schedule,
        capacityFor = options.capacityFor,
        onEvent = options.onEvent, notifyChanged = options.notifyChanged,
        onReady = options.onReady,
        states = {}, generations = {},
    }, ThermalRuntime)
end

function ThermalRuntime:profileFor(inst)
    return inst and inst.thermalProfile or nil
end

function ThermalRuntime:capacityForInstance(inst)
    local value = self.capacityFor and self.capacityFor(inst) or self.DEFAULT_CAPACITY
    if not finitePositive(value) or value > 100.0 then
        error("framework thermal capacity must be in (0,100]")
    end
    return value
end

function ThermalRuntime:_ensure(inst, now)
    local state = self.states[inst]
    if state and state.profile == self:profileFor(inst) then return state end
    local profile = self:profileFor(inst)
    if not profile then return nil end
    state = {
        profile = profile, capacity = self:capacityForInstance(inst),
        heat = 0.0, at = now or self.now(), rate = 0.0,
        firing = false, locked = false, emptyGeneration = 0, readyEpoch = 0,
    }
    self.states[inst] = state
    return state
end

function ThermalRuntime:_emit(inst, event, state, now)
    if type(self.onEvent) == "function" then
        pcall(self.onEvent, inst, event, now, state.heat, state.capacity, state.rate, state.locked)
    end
end

function ThermalRuntime:_changed(inst, state, now)
    if type(self.notifyChanged) == "function" then
        pcall(self.notifyChanged, inst, state, now)
    end
end

function ThermalRuntime:_cancelTimer(state)
    state.emptyGeneration = (state.emptyGeneration or 0) + 1
end

function ThermalRuntime:_armEmptyTimer(inst, state, now)
    self:_cancelTimer(state)
    if state.heat <= 0.0 or state.rate >= 0.0 or type(self.schedule) ~= "function" then return end
    local seconds = state.heat / (-state.rate)
    local delayMs = math.max(1, math.ceil(seconds * 1000.0))
    local generation = state.emptyGeneration
    self.schedule(delayMs, function() self:_onEmptyTimer(inst, generation) end)
end

function ThermalRuntime:_becameEmpty(inst, state, now)
    local wasLocked = state.locked
    state.heat, state.rate, state.firing, state.locked = 0.0, 0.0, false, false
    if wasLocked then state.readyEpoch = state.readyEpoch + 1 end
    self:_cancelTimer(state)
    if wasLocked then self:_emit(inst, "thermal_ready", state, now) end
    self:_emit(inst, "thermal_empty", state, now)
    self:_changed(inst, state, now)
    if wasLocked and type(self.onReady) == "function" then pcall(self.onReady, inst, now) end
end

function ThermalRuntime:_sample(inst, now)
    local state = self:_ensure(inst, now)
    if not state then return nil end
    if now < state.at then state.at = now end
    local dt = now - state.at
    if dt <= 0.0 then return state end
    state.at = now
    local rate = state.rate
    if rate > 0.0 then
        local projected = state.heat + rate * dt
        if projected >= state.capacity then
            local timeToFull = (state.capacity - state.heat) / rate
            local remaining = dt - timeToFull
            local coolRate = state.profile.coolPerSecond
            state.heat = math.max(0.0, state.capacity - coolRate * remaining)
            state.rate = state.heat > 0.0 and -coolRate or 0.0
            state.firing, state.locked = false, true
            self:_emit(inst, "thermal_overheated", state, now)
            if state.heat <= 0.0 then self:_becameEmpty(inst, state, now)
            else self:_armEmptyTimer(inst, state, now); self:_changed(inst, state, now) end
        else
            state.heat = projected
        end
    elseif rate < 0.0 then
        state.heat = math.max(0.0, state.heat + rate * dt)
        if state.heat <= 0.0 then self:_becameEmpty(inst, state, now) end
    end
    return state
end

function ThermalRuntime:_onEmptyTimer(inst, generation)
    local state = self.states[inst]
    if state == nil or state.emptyGeneration ~= generation then return end
    local now = self.now()
    self:_sample(inst, now)
    -- Millisecond rounding is normally early/late by only a fraction of a tick.
    if state.heat > 0.0 and state.rate < 0.0 and state.emptyGeneration == generation then
        self:_armEmptyTimer(inst, state, now)
    end
end

function ThermalRuntime:allowsFire(inst, now)
    local existing = self:_ensure(inst, now or self.now())
    if existing == nil then return true end
    local epoch = existing.readyEpoch
    local state = self:_sample(inst, now or self.now())
    -- A long-delayed perSecond sample can overheat and reach zero in one
    -- integration. onReady may already have resumed and started a fresh hold;
    -- the original cadence attempt must still be rejected to avoid a double shot.
    if state.readyEpoch ~= epoch then return false end
    return not state.locked
end

function ThermalRuntime:recordShot(inst, now)
    local state = self:_sample(inst, now)
    if not state or state.locked then return false end
    state.at = now
    if state.profile.model == "perShot" then
        self:_cancelTimer(state)
        state.heat = math.min(state.capacity, state.heat + state.profile.heatPerShot)
        state.firing = true
        state.rate = 0.0
        if state.heat >= state.capacity then
            state.heat, state.firing, state.locked = state.capacity, false, true
            state.rate = -state.profile.coolPerSecond
            self:_emit(inst, "thermal_overheated", state, now)
            self:_armEmptyTimer(inst, state, now)
        end
    else
        self:_cancelTimer(state)
        state.firing, state.locked, state.rate = true, false, state.profile.heatPerSecond
    end
    self:_changed(inst, state, now)
    return true, state.locked
end

function ThermalRuntime:stopFiring(inst, now, reason)
    local state = self:_sample(inst, now)
    if not state or not state.firing or state.locked then return false end
    state.at = now
    state.firing = false
    state.rate = state.heat > 0.0 and -state.profile.coolPerSecond or 0.0
    if state.heat > 0.0 then self:_armEmptyTimer(inst, state, now) end
    self:_changed(inst, state, now)
    return true
end

function ThermalRuntime:getState(inst, now)
    local state = self:_sample(inst, now or self.now())
    if not state then return nil end
    return {
        heat = state.heat, capacity = state.capacity, fraction = state.heat / state.capacity,
        ratePerSecond = state.rate, normalizedRate = state.rate / state.capacity,
        firing = state.firing, locked = state.locked, model = state.profile.model,
    }
end

function ThermalRuntime:reset(inst, reason)
    local state = self.states[inst]
    if state then self:_cancelTimer(state) end
    self.states[inst] = nil
end

return ThermalRuntime
