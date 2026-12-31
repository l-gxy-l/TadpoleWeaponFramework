-- Event-driven continuous weapon lifetime (beams, sustained tools). No timer
-- or frame polling: physical press starts one native/provider continuous handle,
-- release/cancel/overheat stops it. While overheated the logical hold remains
-- active so ThermalRuntime.onReady can resume the same channel once.
local ContinuousRuntime = {}
ContinuousRuntime.__index = ContinuousRuntime

function ContinuousRuntime.new(options)
    return setmetatable({
        weaponRuntime=options.weaponRuntime, now=options.now or os.clock,
        log=options.log or function() end, active={},
    }, ContinuousRuntime)
end

function ContinuousRuntime:isActive(inst)
    return self.active[inst] ~= nil and self.active[inst].started == true
end

function ContinuousRuntime:isHolding(inst)
    return self.active[inst] ~= nil
end

function ContinuousRuntime:_startRecord(inst, record, now)
    local result = self.weaponRuntime:startContinuous(inst, record.tadpole, record.playerController, now, record.trigger)
    if result == nil then return false, "fire_rejected" end
    if result.thermalBlocked then
        record.started, record.overheated, record.handle = false, true, nil
        return true
    end
    if not result.ok then self.active[inst]=nil; return false, result.reason or "continuous_start_failed" end
    record.started, record.overheated, record.handle = true, false, result.handle
    return true
end

function ContinuousRuntime:start(inst, channelId, tadpole, playerController, now, trigger)
    if not inst.trigger:isContinuousHolding() then return false, "continuous_trigger_not_active" end
    if self.active[inst] then self:stop(inst, "restarted", now) end
    local record = { channelId=channelId, tadpole=tadpole, playerController=playerController, trigger=trigger or inst.trigger:status(now) }
    self.active[inst] = record
    local ok, reason = self:_startRecord(inst, record, now)
    if ok then self.log(2, "continuous fire started: " .. tostring(inst.id)) end
    return ok, reason
end

function ContinuousRuntime:stop(inst, reason, now)
    local record = self.active[inst]
    if record == nil then return false end
    self.active[inst] = nil
    if record.started then
        local result = self.weaponRuntime:stopContinuous(inst, record.handle, reason, record.tadpole, record.playerController,
            now or self.now(), record.trigger)
        if result and result.ok == false then
            self.log(1, "continuous stop failed: " .. tostring(inst.id) .. " reason=" .. tostring(result.reason or result.detail))
        end
    elseif self.weaponRuntime.thermalRuntime then
        self.weaponRuntime.thermalRuntime:stopFiring(inst, now or self.now(), reason)
    end
    self.log(2, "continuous fire stopped: " .. tostring(inst.id) .. " (" .. tostring(reason or "stop") .. ")")
    return true
end

function ContinuousRuntime:overheat(inst, now)
    local record = self.active[inst]
    if record == nil or not record.started then return false end
    self.weaponRuntime:stopContinuous(inst, record.handle, "overheated", record.tadpole, record.playerController,
        now or self.now(), record.trigger)
    record.started, record.overheated, record.handle = false, true, nil
    return true
end

function ContinuousRuntime:resume(inst, now)
    local record = self.active[inst]
    if record == nil or record.started or not inst.trigger:isContinuousHolding() then return false end
    return self:_startRecord(inst, record, now or self.now())
end

return ContinuousRuntime
