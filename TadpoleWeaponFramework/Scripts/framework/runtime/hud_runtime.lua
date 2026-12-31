-- Converts instance trigger state to the leased HUD provider model.
local HudRuntime = {}
HudRuntime.__index = HudRuntime

function HudRuntime.new(options)
    return setmetatable({
        hudService = options.hudService, settings = options.settings,
        hudEnvironment = options.hudEnvironment, config = options.config, log = options.log,
        thermalRuntime = options.thermalRuntime, errorLogged = false,
        aimAssist = options.aimAssist,
    }, HudRuntime)
end

function HudRuntime:states(session, now)
    if session == nil then return nil end
    local states = { aimAssist = { enabled = self.aimAssist ~= nil and self.aimAssist:isEnabled() } }
    for _, inst in ipairs(session.instances) do
        local thermal = self.thermalRuntime and self.thermalRuntime:getState(inst, now) or nil
        if thermal and (thermal.firing or thermal.heat > 0.0) then
            local mountState = states[inst.mountId] or { tracks = {} }
            mountState.tracks[inst.trackIndex] = {
                kind = "thermal", visible = true, value = thermal.fraction,
                normalizedRate = thermal.normalizedRate, ready = thermal.locked,
                model = thermal.model, heat = thermal.heat, capacity = thermal.capacity,
            }
            states[inst.mountId] = mountState
        else
        local effect = inst.chargeEffect or inst.triggerDefinition
        if type(effect.hud) == "table" then
            local held = inst.trigger:status(now) or { kind = effect.trigger.kind or "instant", heldSeconds = 0, normalized = 0, ready = false }
            local ok, state = pcall(effect.hud.getState, {
                instanceId = inst.id, weaponInstance = inst, trigger = held,
                triggerPolicy = effect.trigger, isHolding = inst.trigger:isHolding(), now = now,
            })
            if ok and type(state) == "table" and state.visible ~= false then
                local mountState = states[inst.mountId] or { tracks = {} }
                mountState.tracks[inst.trackIndex] = {
                    visible = true, value = math.max(0, math.min(1, tonumber(state.value) or 0)),
                    ready = state.ready == true, duration = tonumber(held.requiredSeconds),
                    startedAt = tonumber(held.startedAt), kind = held.kind,
                }
                states[inst.mountId] = mountState
            end
        end
        end
    end
    return states
end

function HudRuntime:update(playerController, session, now)
    local states = self:states(session, now)
    self.hudEnvironment.settings = self.settings
    local ok, updated, err = pcall(function()
        return self.hudService:update(playerController, states, self.hudEnvironment)
    end)
    if (not ok or updated == false) and not self.errorLogged then
        self.errorLogged = true
        self.log(1, "weapon HUD update failed: " .. tostring(ok and err or updated))
    end
end

function HudRuntime:nextWakeDelay(session, now)
    if not self.settings.HudEnabled then return nil end
    if self.hudService:activeIsNativeContinuous() then return nil end
    local count = math.max(3, math.min(32, math.floor(tonumber(self.config.HudSegmentCount) or 12)))
    local step = math.max(1, math.floor(self.settings.HudProgressStepSegments or 2))
    local soonest
    for _, inst in ipairs(session.instances) do
        if inst.trigger:isHolding() then
            local effect = inst.chargeEffect or inst.triggerDefinition
            local info = inst.trigger:status(now)
            if info and type(effect.hud) == "table" then
                local duration = info.requiredSeconds
                local function consider(at)
                    if at > now + 0.00005 and (soonest == nil or at < soonest) then soonest = at end
                end
                for segment = step, count - 1, step do consider(info.startedAt + duration * segment / count) end
                consider(info.startedAt + duration)
            end
        end
    end
    if soonest == nil then return nil end
    return math.max(1, math.ceil((soonest - now) * 1000))
end

return HudRuntime
