-- Event-driven automatic fire. Each shot schedules exactly one future
-- game-thread callback; there is no frame/interval polling loop. Release or
-- cancellation invalidates the generation so at most one stale callback is a
-- no-op. Provider fire failures do not create a second framework cooldown:
-- cadence continues and the provider/native system owns its own gates.
local AutoFireRuntime = {}
AutoFireRuntime.__index = AutoFireRuntime

function AutoFireRuntime.new(options)
    return setmetatable({
        weaponRuntime = options.weaponRuntime,
        schedule = options.schedule,
        now = options.now or os.clock,
        log = options.log or function() end,
        active = {}, generations = {},
    }, AutoFireRuntime)
end

function AutoFireRuntime:isActive(inst)
    return self.active[inst] ~= nil
end

function AutoFireRuntime:_schedule(inst, generation, intervalSeconds)
    local delayMs = math.max(1, math.floor(intervalSeconds * 1000 + 0.5))
    self.schedule(delayMs, function() self:_onDue(inst, generation) end)
end

function AutoFireRuntime:start(inst, channelId, tadpole, pc, now)
    local info = inst.trigger:status(now)
    if not info or info.kind ~= "auto" or not (tonumber(info.intervalSeconds) > 0) then
        self.log(1, "auto fire rejected without active auto trigger: " .. tostring(inst and inst.id))
        return false, "auto_trigger_not_active"
    end
    if self.active[inst] then self:stop(inst, "restarted") end
    local generation = (self.generations[inst] or 0) + 1
    self.generations[inst] = generation
    local record = {
        generation = generation, channelId = channelId,
        tadpole = tadpole, playerController = pc,
        intervalSeconds = info.intervalSeconds,
    }
    self.active[inst] = record
    -- First shot happens synchronously on the physical down edge.
    local result = self.weaponRuntime:fireAutoShot(inst, tadpole, pc, now, info)
    if result == nil then self:stop(inst, "fire_rejected"); return false, "fire_rejected" end
    if result.thermalBlocked or result.thermalLocked then return true end -- onReady resumes this held instance
    self:_schedule(inst, generation, record.intervalSeconds)
    return true
end

function AutoFireRuntime:_onDue(inst, generation)
    local record = self.active[inst]
    if record == nil or record.generation ~= generation then return false end
    if not inst.attached or not inst.trigger:isAutoHolding() then
        self:stop(inst, "trigger_inactive")
        return false
    end
    local now = self.now()
    local info = inst.trigger:status(now)
    local result = self.weaponRuntime:fireAutoShot(inst, record.tadpole, record.playerController, now, info)
    if result == nil then self:stop(inst, "fire_rejected"); return false end
    -- Overheated: keep the held record and generation, but do not create more
    -- cadence timers while cooling. ThermalRuntime's one-shot zero event calls
    -- resume(), which allocates a fresh generation and immediately fires.
    if result.thermalBlocked or result.thermalLocked then return true end
    -- A provider callback must not synchronously release/cancel the trigger,
    -- but re-check the record so even that case cannot reschedule stale work.
    record = self.active[inst]
    if record == nil or record.generation ~= generation then return true end
    if not inst.attached or not inst.trigger:isAutoHolding() then
        self:stop(inst, "trigger_inactive")
        return true
    end
    self:_schedule(inst, generation, record.intervalSeconds)
    return true
end

function AutoFireRuntime:resume(inst, now)
    local record = self.active[inst]
    if record == nil then return false end
    if not inst.attached or not inst.trigger:isAutoHolding() then
        self:stop(inst, "trigger_inactive")
        return false
    end
    now = now or self.now()
    local generation = (self.generations[inst] or 0) + 1
    self.generations[inst], record.generation = generation, generation
    local info = inst.trigger:status(now)
    local result = self.weaponRuntime:fireAutoShot(inst, record.tadpole, record.playerController, now, info)
    if result == nil then self:stop(inst, "fire_rejected"); return false end
    if not result.thermalBlocked and not result.thermalLocked then self:_schedule(inst, generation, record.intervalSeconds) end
    return true
end

function AutoFireRuntime:stop(inst, reason)
    local existed = self.active[inst] ~= nil
    self.active[inst] = nil
    self.generations[inst] = (self.generations[inst] or 0) + 1
    if existed then self.log(2, "auto fire stopped: " .. tostring(inst.id) .. " (" .. tostring(reason or "stop") .. ")") end
    return existed
end

return AutoFireRuntime
