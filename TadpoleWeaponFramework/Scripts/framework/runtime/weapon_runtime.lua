-- Per-instance event, audio, firing and provider-gate orchestration.
local Support = require("framework.support")
local Contract = require("framework.kernel.projectile_contract")
local AimMotion = require("framework.integration.aim_motion")
local AimMotionPolicy = require("framework.kernel.aim_motion_policy")

local WeaponRuntime = {}
WeaponRuntime.__index = WeaponRuntime

function WeaponRuntime.new(options)
    return setmetatable({
        settings = options.settings, hudService = options.hudService,
        audioPlayer = options.audioPlayer, providerSignals = options.providerSignals,
        log = options.log, getHost = options.getHost, notifyReady = options.notifyReady,
        autoFireRuntime = options.autoFireRuntime,
        thermalRuntime = options.thermalRuntime, aimAssist = options.aimAssist,
    }, WeaponRuntime)
end

function WeaponRuntime:sampleCarrierVelocity(tadpole)
    if not Support.isValid(tadpole) then return nil, "tadpole_unavailable" end
    local fromComponent = nil
    local componentOk, movement = pcall(function() return tadpole:GetMovementComponent() end)
    if componentOk and Support.isValid(movement) then
        local ok, value = pcall(function() return movement:GetVelocity() end)
        fromComponent = ok and Support.numericVector(value) or nil
        if fromComponent and (fromComponent.X ~= 0 or fromComponent.Y ~= 0 or fromComponent.Z ~= 0) then
            return fromComponent, "movement_component"
        end
    end
    local ok, value = pcall(function() return tadpole:GetVelocity() end)
    local fromActor = ok and Support.numericVector(value) or nil
    if fromActor and (fromActor.X ~= 0 or fromActor.Y ~= 0 or fromActor.Z ~= 0) then return fromActor, "actor" end
    if fromComponent then return fromComponent, "movement_component" end
    if fromActor then return fromActor, "actor" end
    return nil, "velocity_unavailable"
end

function WeaponRuntime:instanceContext(inst, tad, pc, now, source, triggerInfo)
    local host = self.getHost and self.getHost() or nil
    local context = {
        instanceId = inst.id, weaponInstance = inst, definition = inst.definition,
        hostId = inst.hostId, slotKey = inst.slotKey, channelId = inst.channelId,
        mount = inst.mount, hardpoint = inst.hardpoint, spawnOffset = inst.spawnOffset,
        tadpole = tad, playerController = pc, now = now, source = source or "key",
        trigger = triggerInfo or { kind = "direct", heldSeconds = 0, normalized = 0 },
        weaponSlot = {
            id = inst.mountId, key = inst.slotKey, hostId = inst.hostId,
            index = inst.trackIndex, spawnOffset = inst.spawnOffset,
        },
        weaponHost = host,
        providerState = inst.providerState,
    }
    context.notifyChargeReady = function(reason)
        if self.notifyReady then
            return self.notifyReady({
                projectileId = inst.definitionId, instanceId = inst.id, reason = reason,
            })
        end
        return false
    end
    return context
end

function WeaponRuntime:emitInstanceEvent(inst, event, tad, pc, now, triggerInfo)
    if inst == nil then return end
    local context = self:instanceContext(inst, tad, pc, now, event, triggerInfo)
    local sounds = inst.definition.sounds
    if type(sounds) == "table" then
        if event == "hold_started" and type(sounds.chargeLoop) == "string" then
            self.audioPlayer:playLoop(inst.id, sounds.chargeLoop, context)
        elseif (event == "hold_cancelled" or event == "hold_released") and type(sounds.chargeLoop) == "string" then
            self.audioPlayer:stopLoop(inst.id, sounds.chargeLoop)
        end
    end
    inst:notify(event, context)
end

function WeaponRuntime:prepareProviderContext(inst, tad, pc, now, source, triggerInfo)
    local context = self:instanceContext(inst, tad, pc, now, source, triggerInfo)
    local carrierVelocity, velocitySource = self:sampleCarrierVelocity(tad)
    context.carrierVelocity = carrierVelocity
    context.carrierVelocitySource = velocitySource
    context.carrierVelocityScale = self.settings.CarrierVelocityScale
    context.projectileMaxTravelMeters = self.settings.ProjectileMaxTravelMeters
    if carrierVelocity then
        context.carrierSpeed = math.sqrt(carrierVelocity.X * carrierVelocity.X
            + carrierVelocity.Y * carrierVelocity.Y + carrierVelocity.Z * carrierVelocity.Z)
    end
    -- Projectile motion facts are supplied by the Provider as a pure profile.
    local motionProfile = {}
    local describe = inst.definition.provider.describeAimMotion
    if type(describe) == "function" then
        local described, result = pcall(describe, context)
        if not described then
            self.log(1, "projectile motion profile failed: " .. tostring(result))
        else
            local normalized, reason = AimMotionPolicy.normalizeProviderProfile(result)
            if normalized then
                motionProfile = normalized
            else
                self.log(1, "projectile motion profile rejected: " .. tostring(reason))
            end
        end
    end
    context.aimMotionProfile = motionProfile
    local globalBoostMps = math.max(0.0, math.min(100.0,
        tonumber(self.settings.LaunchForwardBoostMetersPerSecond) or 0.0))
    local boostMps = AimMotionPolicy.effectiveForwardBoostMetersPerSecond(
        inst.definition, motionProfile, globalBoostMps)
    context.launchForwardBoostCentimetersPerSecond = boostMps * 100.0

    AimMotion.neutralize(context)
    if self.aimAssist and self.aimAssist:isEnabled() then
        local resolved, solution = pcall(self.aimAssist.resolve, self.aimAssist, context)
        if resolved and type(solution) == "table" and type(solution.direction) == "table" then
            local declared = inst.definition.aimMotion or { policy = AimMotionPolicy.DEFAULT }
            AimMotion.apply(context, solution, declared.policy)
        elseif not resolved then
            self.log(1, "aim assist resolve failed: " .. tostring(solution))
        end
    end
    return context
end

function WeaponRuntime:fireInstance(inst, tad, pc, now, source, triggerInfo)
    if not self.settings.Enabled then return nil end
    if self.thermalRuntime and not self.thermalRuntime:allowsFire(inst, now) then
        return { ok = false, reason = "overheated", thermalBlocked = true, instanceId = inst.id }
    end
    local context = self:prepareProviderContext(inst, tad, pc, now, source, triggerInfo)
    local result = inst:fire(context)
    if result.ok then
        if self.thermalRuntime then
            local _, locked = self.thermalRuntime:recordShot(inst, now)
            if locked then result.thermalLocked = true end
        end
        local cue = inst.definition.sounds and inst.definition.sounds.fire or nil
        if cue then self.audioPlayer:playOneShot(cue, context) end
    else
        if source == "auto" and self.thermalRuntime then self.thermalRuntime:stopFiring(inst, now, result.reason) end
        self.log(1, string.format("fire failed instance=%s reason=%s error=%s", inst.id,
            tostring(result.reason), tostring(result.error or "")))
    end
    return result
end

function WeaponRuntime:fireAutoShot(inst, tad, pc, now, triggerInfo)
    return self:fireInstance(inst, tad, pc, now, "auto", triggerInfo)
end

function WeaponRuntime:stopAutoFire(inst, reason, tad, pc, now, triggerInfo)
    local stopped = self.autoFireRuntime and self.autoFireRuntime:stop(inst, reason) or false
    if self.thermalRuntime then self.thermalRuntime:stopFiring(inst, now, reason) end
    if stopped then self:emitInstanceEvent(inst, "auto_stopped", tad, pc, now, triggerInfo) end
    inst.channelId, inst.holdReadyLogged = nil, false
    return stopped
end

function WeaponRuntime:startContinuous(inst, tad, pc, now, triggerInfo)
    if not self.settings.Enabled then return nil end
    if self.thermalRuntime and not self.thermalRuntime:allowsFire(inst, now) then
        return { ok=false, reason="overheated", thermalBlocked=true, instanceId=inst.id }
    end
    local context = self:prepareProviderContext(inst, tad, pc, now, "continuous", triggerInfo)
    local result = inst:startContinuous(context)
    if result.ok then
        context.continuousHandle = result.handle
        if self.thermalRuntime then
            local _, locked = self.thermalRuntime:recordShot(inst, now)
            if locked then result.thermalLocked = true end
        end
        inst:notify("continuous_started", context)
    else
        self.log(1, string.format("continuous start failed instance=%s reason=%s error=%s", inst.id,
            tostring(result.reason), tostring(result.error or result.detail or "")))
    end
    return result
end

function WeaponRuntime:stopContinuous(inst, handle, reason, tad, pc, now, triggerInfo)
    local context = self:prepareProviderContext(inst, tad, pc, now, "continuous_stop", triggerInfo)
    context.continuousHandle = handle
    context.stopReason = reason or "stopped"
    local result = inst:stopContinuous(context)
    if self.thermalRuntime and reason ~= "overheated" then self.thermalRuntime:stopFiring(inst, now, reason) end
    inst:notify("continuous_stopped", context)
    return result
end

function WeaponRuntime:cancelInstanceHold(inst, reason, tad, pc, now)
    local info = inst.trigger:status(now)
    local wasAuto = self.autoFireRuntime and self.autoFireRuntime:isActive(inst) or false
    local wasContinuous = self.continuousRuntime and self.continuousRuntime:isHolding(inst) or false
    if wasAuto then self.autoFireRuntime:stop(inst, reason) end
    if wasContinuous then self.continuousRuntime:stop(inst, reason, now) end
    if self.thermalRuntime then self.thermalRuntime:stopFiring(inst, now, reason) end
    if inst.trigger:cancel(reason) then
        self.hudService:release(inst.id)
        if not wasContinuous then
            self:emitInstanceEvent(inst, wasAuto and "auto_stopped" or "hold_cancelled", tad, pc, now, info)
        end
        inst.channelId, inst.holdReadyLogged, inst.providerWait = nil, false, nil
        return true
    end
    inst.providerWait = nil
    return false
end

function WeaponRuntime:cancelInstances(session, instances, reason, tad, pc, now)
    for _, inst in ipairs(instances or {}) do
        local wasWaiting = inst.providerWait ~= nil
        self.hudService:release(inst.id)
        inst.providerWait = nil
        if self:cancelInstanceHold(inst, reason, tad, pc, now) or wasWaiting then
            self.log(2, "hold cancelled: " .. inst.id .. " (" .. tostring(reason) .. ")")
        end
    end
end

function WeaponRuntime:cancelAllHolds(session, reason, tad, pc, now)
    if session then self:cancelInstances(session, session.instances, reason, tad, pc, now) end
end

function WeaponRuntime:detachAll(session, reason)
    if not session then return end
    for _, inst in ipairs(session.instances or {}) do
        self.hudService:release(inst.id)
        if self.autoFireRuntime then self.autoFireRuntime:stop(inst, reason or "detached") end
        if self.continuousRuntime then self.continuousRuntime:stop(inst, reason or "detached", nil) end
        if self.thermalRuntime then self.thermalRuntime:reset(inst, reason or "detached") end
        inst:detach(reason or "detached")
    end
    session.instances, session.countsSignature = {}, ""
end

function WeaponRuntime:syncThermalHud(inst, now)
    if self.thermalRuntime == nil or self.hudService == nil then return end
    local state = self.thermalRuntime:getState(inst, now)
    if state and (state.firing or state.heat > 0.0) then
        self.hudService:request(inst.id, { source = "weapon_thermal", startedAt = now })
    else
        self.hudService:release(inst.id)
    end
end

function WeaponRuntime:handlePressDecision(inst, channelId, tad, pc, now, seenProviderSerial)
    -- One native trigger can only have one owning hold. A second fire role
    -- pressing the same slot while it is charging or waiting is ignored so its
    -- later release cannot cancel or re-home the first role's input.
    if inst.trigger:isHolding() or inst.providerWait ~= nil then return end
    local kind = inst.triggerDefinition.trigger and inst.triggerDefinition.trigger.kind or "instant"
    inst.channelId = channelId
    local chargeType = kind == "hold_required" or kind == "hold_optional"
    local gate = chargeType and inst.definition.provider.canStartCharge or nil
    if type(gate) == "function" then
        local results = table.pack(pcall(gate, self:instanceContext(inst, tad, pc, now, "charge_gate", { kind = kind })))
        local ready, reason = Contract.acceptReadyResult(table.unpack(results, 1, results.n))
        if ready == nil then
            self.log(1, string.format("canStartCharge contract violation: %s reason=%s", inst.id, tostring(reason)))
            return
        end
        if ready == false then
            if not chargeType then return end
            local typeKey, instanceKey = "type:" .. inst.definitionId, "instance:" .. inst.id
            inst.providerWait = {
                channelId = channelId, projectileId = inst.definitionId,
                instanceId = inst.id, typeKey = typeKey, instanceKey = instanceKey,
                seenType = seenProviderSerial or self.providerSignals[typeKey] or 0,
                seenInstance = self.providerSignals[instanceKey] or 0,
                reason = reason,
            }
            self.log(2, string.format("hold queued by provider: %s reason=%s", inst.id, tostring(reason or "not_ready")))
            return
        end
    end
    local decision = inst.trigger:onPress(inst.triggerDefinition, now)
    if decision.action == "fire" then
        self:fireInstance(inst, tad, pc, now, decision.source, decision.trigger)
    elseif decision.action == "auto" then
        inst.holdReadyLogged, inst.providerWait = false, nil
        self:emitInstanceEvent(inst, "auto_started", tad, pc, now, decision.trigger)
        if self.autoFireRuntime == nil then
            self.log(1, "auto fire runtime unavailable: " .. inst.id)
            inst.trigger:cancel("auto_runtime_unavailable")
            inst.channelId = nil
            return
        end
        local started, startError = self.autoFireRuntime:start(inst, channelId, tad, pc, now)
        if started then
            self.log(2, string.format("auto fire started: %s every %.3fs", inst.id, decision.trigger.intervalSeconds))
        else
            self.log(1, "auto fire failed to start: " .. inst.id .. " reason=" .. tostring(startError))
            inst.trigger:cancel(startError or "auto_start_failed")
            inst.channelId = nil
        end
    elseif decision.action == "continuous" then
        inst.holdReadyLogged, inst.providerWait = false, nil
        if self.continuousRuntime == nil then
            self.log(1, "continuous fire runtime unavailable: " .. inst.id)
            inst.trigger:cancel("continuous_runtime_unavailable")
            inst.channelId = nil
            return
        end
        local started, startError = self.continuousRuntime:start(inst, channelId, tad, pc, now, decision.trigger)
        if not started then
            self.log(1, "continuous fire failed to start: " .. inst.id .. " reason=" .. tostring(startError))
            inst.trigger:cancel(startError or "continuous_start_failed")
            inst.channelId = nil
        end
    elseif decision.action == "holding" then
        inst.holdReadyLogged, inst.providerWait = false, nil
        self.hudService:request(inst.id, { source = "weapon_charge", channelId = channelId, startedAt = now })
        self:emitInstanceEvent(inst, "hold_started", tad, pc, now, decision.trigger)
        self.log(2, string.format("hold started: %s required %.2fs", inst.id, decision.trigger.requiredSeconds))
    end
end

function WeaponRuntime:retryProviderWaits(session, tad, pc, now)
    for _, inst in ipairs(session.instances) do
        local wait = inst.providerWait
        if wait then
            local typeSignal = self.providerSignals[wait.typeKey or ("type:" .. wait.projectileId)] or 0
            local instanceSignal = self.providerSignals[wait.instanceKey or ("instance:" .. tostring(wait.instanceId))] or 0
            local rt = self.inputRuntime and self.inputRuntime:runtime(wait.channelId) or nil
            if not rt or not rt.down then
                inst.providerWait = nil
            elseif typeSignal > (wait.seenType or 0) or instanceSignal > (wait.seenInstance or 0) then
                inst.providerWait = nil
                self:handlePressDecision(inst, wait.channelId, tad, pc, now, typeSignal)
                self.log(2, "provider ready while held: " .. inst.id)
            end
        end
    end
end

return WeaponRuntime
