-- Opt-in Lua audio parameter ramp. Only cues that declare parameterRamp use
-- this service; it has no dependency on Trigger, weapon state or HUD drivers.
-- Calls the already-proven Lua FMOD component SetParameter binding at ~30Hz
-- for the short charge interval, then stops scheduling at full value.
local ParameterRamp = {}
ParameterRamp.__index = ParameterRamp

function ParameterRamp.new(options)
    options = options or {}
    return setmetatable({
        now = options.now or os.clock,
        schedule = options.schedule,
        defaultStepSeconds = math.max(0.02, math.min(0.1, tonumber(options.stepSeconds) or (1 / 30))),
        active = {}, generations = {},
        log = options.log or function() end,
    }, ParameterRamp)
end

function ParameterRamp:_write(entry, value)
    local setter = entry.component.SetParameter or entry.component.SetParameterByName
    if type(setter) ~= "function" then return false end
    local ok, result = pcall(setter, entry.component, entry.parameter, value)
    return ok and result ~= false
end

function ParameterRamp:_arm(key, generation, delaySeconds)
    if type(self.schedule) ~= "function" then return false end
    local scheduled = self.schedule(math.max(1, math.ceil(delaySeconds * 1000.0)), function()
        self:_onTimer(key, generation)
    end)
    return scheduled ~= false
end

function ParameterRamp:start(key, component, parameter, duration, stepSeconds)
    if type(key) ~= "string" or key == "" or type(component) ~= "table" and type(component) ~= "userdata"
        or type(parameter) ~= "string" or parameter == "" or not (tonumber(duration) and tonumber(duration) > 0) then
        return false
    end
    self:stop(key)
    local generation = (self.generations[key] or 0) + 1
    self.generations[key] = generation
    local interval = math.max(0.02, math.min(0.1, tonumber(stepSeconds) or self.defaultStepSeconds))
    local entry = {
        key = key, component = component, parameter = parameter,
        startedAt = self.now(), duration = tonumber(duration),
        intervalSeconds = interval, generation = generation, lastValue = 0.0,
    }
    if not self:_write(entry, 0.0) then return false end
    self.active[key] = entry
    if not self:_arm(key, generation, interval) then self.active[key] = nil; return false end
    return true
end

function ParameterRamp:_onTimer(key, generation)
    local entry = self.active[key]
    if entry == nil or entry.generation ~= generation then return false end
    local elapsed = math.max(0.0, self.now() - entry.startedAt)
    local value = math.max(0.0, math.min(1.0, elapsed / entry.duration))
    if value ~= entry.lastValue then
        if not self:_write(entry, value) then self.active[key] = nil; return false end
        entry.lastValue = value
    end
    if value >= 1.0 then self.active[key] = nil; return true end
    if not self:_arm(key, generation, entry.intervalSeconds) then self.active[key] = nil; return false end
    return true
end

function ParameterRamp:stop(key)
    self.generations[key] = (self.generations[key] or 0) + 1
    local existed = self.active[key] ~= nil
    self.active[key] = nil
    return existed
end

return ParameterRamp
