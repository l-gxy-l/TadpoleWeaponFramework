-- Physical key edges -> channel actions. No periodic key polling.
local InputRuntime = {}
InputRuntime.__index = InputRuntime

local VK = {
    LeftMouseButton=0x01, RightMouseButton=0x02, MiddleMouseButton=0x04,
    ThumbMouseButton=0x05, ThumbMouseButton2=0x06,
    Backspace=0x08, Tab=0x09, Enter=0x0D, CapsLock=0x14, Escape=0x1B, Space=0x20, SpaceBar=0x20,
    PageUp=0x21, PageDown=0x22, End=0x23, Home=0x24, Left=0x25, Up=0x26, Right=0x27, Down=0x28,
    Insert=0x2D, Delete=0x2E,
    NumPadZero=0x60, NumPadOne=0x61, NumPadTwo=0x62, NumPadThree=0x63, NumPadFour=0x64,
    NumPadFive=0x65, NumPadSix=0x66, NumPadSeven=0x67, NumPadEight=0x68, NumPadNine=0x69,
    LeftShift=0xA0, RightShift=0xA1, LeftControl=0xA2, RightControl=0xA3, LeftAlt=0xA4, RightAlt=0xA5,
    Semicolon=0xBA, Equals=0xBB, Comma=0xBC, Hyphen=0xBD, Period=0xBE, Slash=0xBF,
    Tilde=0xC0, LeftBracket=0xDB, Backslash=0xDC, RightBracket=0xDD, Apostrophe=0xDE,
}
for i, name in ipairs({"Zero","One","Two","Three","Four","Five","Six","Seven","Eight","Nine"}) do
    VK[name] = 0x30 + i - 1
end
for code = 65, 90 do VK[string.char(code)] = code end
for i = 1, 24 do VK["F" .. i] = 0x6F + i end

function InputRuntime.new(options)
    local self = setmetatable({
        channels = options.channels, settings = options.settings, router = options.router,
        weaponRuntime = options.weaponRuntime, log = options.log, slotPanel = options.slotPanel,
        onPrimaryPresetCycle = options.onPrimaryPresetCycle,
        onPrimaryPresetSelect = options.onPrimaryPresetSelect,
        onAimAssistToggle = options.onAimAssistToggle,
        refreshSettings = options.refreshSettings, requestPump = function() end,
        runtimeByChannel = {}, bindings = {}, nativeWatched = {}, nativeHeld = {}, nativePending = {},
        processedHeld = {}, loggedUnsupportedKeys = {},
    }, InputRuntime)
    for _, channel in ipairs(self.channels) do self.runtimeByChannel[channel.id] = { down = false, fireSignature = "" } end
    return self
end

function InputRuntime:windowsVkFor(name)
    if type(name) ~= "string" or name == "" or name == "None" then return nil end
    return VK[name]
end

function InputRuntime:runtime(channelId) return self.runtimeByChannel[channelId] end

function InputRuntime:_channelFireKeyNames(channel)
    if channel.usePrimaryKeys then
        return { self.settings.FireKey, self.settings.FireKeyAlt }
    end
    if channel.useSecondaryKeys then
        return { self.settings.SecondaryFireKey, self.settings.SecondaryFireKeyAlt }
    end
    return { channel.fireKey, channel.fireKeyAlt }
end

function InputRuntime:refreshBindings()
    local rebuilt, watched = {}, {}
    self.presetCycleSet, self.presetSelectSet = {}, {}
    for _, name in ipairs({ self.settings.CycleKey, self.settings.CycleKeyAlt }) do
        local vk = self:windowsVkFor(name)
        if vk then self.presetCycleSet[vk] = true; watched[vk] = true end
    end
    for preset = 1, 4 do
        local names = {
            self.settings["PrimaryPreset" .. preset .. "Key"],
            self.settings["PrimaryPreset" .. preset .. "KeyAlt"],
        }
        for _, name in ipairs(names) do
            local vk = self:windowsVkFor(name)
            if vk then
                if self.presetSelectSet[vk] == nil then
                    self.presetSelectSet[vk] = preset
                elseif self.presetSelectSet[vk] ~= preset then
                    local key = tostring(vk) .. ":" .. tostring(self.presetSelectSet[vk]) .. ":" .. tostring(preset)
                    if not self.loggedUnsupportedKeys[key] then
                        self.loggedUnsupportedKeys[key] = true
                        self.log(1, string.format("primary preset shortcut conflict: vk=%s keeps preset %d", tostring(vk), self.presetSelectSet[vk]))
                    end
                end
                watched[vk] = true
            end
        end
    end
    for _, channel in ipairs(self.channels) do
        local binding = { fireVks = {}, fireSet = {} }
        for _, name in ipairs(self:_channelFireKeyNames(channel)) do
            if type(name) == "string" and name ~= "" and name ~= "None" then
                local vk = self:windowsVkFor(name)
                if vk then
                    if not binding.fireSet[vk] then
                        binding.fireSet[vk] = true
                        binding.fireVks[#binding.fireVks + 1] = vk
                    end
                    watched[vk] = true
                else
                    local key = tostring(name)
                    if not self.loggedUnsupportedKeys[key] then
                        self.loggedUnsupportedKeys[key] = true
                        self.log(1, "unsupported fire key " .. key)
                    end
                end
            end
        end
        table.sort(binding.fireVks)
        binding.fireSignature = table.concat(binding.fireVks, ",")
        rebuilt[channel.id] = binding
    end
    self.slotPanel.modifier = self.settings.SlotPanelModifier or "Ctrl"
    self.slotPanel.keyVk = self:windowsVkFor(self.settings.SlotPanelKey or "U") or 0x55
    self.slotPanel.keyLabel = self.settings.SlotPanelKey or "U"
    watched[self.slotPanel.keyVk] = true
    self.aimAssistModifier = self.settings.AimAssistModifier or "Ctrl"
    self.aimAssistKeyVk = self:windowsVkFor(self.settings.AimAssistKey or "F") or 0x46
    watched[self.aimAssistKeyVk] = true
    for _, vk in ipairs({ 0x10, 0xA0, 0xA1, 0x11, 0xA2, 0xA3, 0x12, 0xA4, 0xA5, 0x1B, 0x01 }) do watched[vk] = true end
    self.bindings, self.nativeWatched = rebuilt, watched
end

function InputRuntime:onNativeEvent(vk, down)
    vk, down = tonumber(vk), tonumber(down) ~= 0
    if not vk or vk < 1 or vk > 255 then return false end
    if down then
        if not self.nativeWatched[vk] then
            if self.refreshSettings then pcall(self.refreshSettings) end
            pcall(self.refreshBindings, self)
            if not self.nativeWatched[vk] then return true end
        end
        if self.nativeHeld[vk] then return true end
        self.nativeHeld[vk] = true
    else
        if not self.nativeHeld[vk] then return true end
        self.nativeHeld[vk] = nil
    end
    self.nativePending[#self.nativePending + 1] = { vk = vk, down = down, at = os.clock() }
    self.requestPump(0, false)
    return true
end

function InputRuntime:installNativeCallback()
    _G.TWFNativeInputEvent = function(vk, down) return self:onNativeEvent(vk, down) end
end

function InputRuntime:discardNativeEvents()
    self.nativePending = {}
    self.processedHeld = {}
    for _, rt in pairs(self.runtimeByChannel) do rt.down = false end
end

function InputRuntime:reconcileBindings(session, tadpole, pc, now)
    self:refreshBindings()
    for _, channel in ipairs(self.router.channels) do
        local rt = self.runtimeByChannel[channel.id]
        local current = self.bindings[channel.id]
        if rt.fireSignature ~= "" and rt.fireSignature ~= current.fireSignature then
            self.weaponRuntime:cancelInstances(session, self.router:scope(channel.id, session.instances), "fire_key_changed", tadpole, pc, now)
            rt.down = false
        elseif rt.fireSignature == "" then
            rt.down = false
        end
        rt.fireSignature = current.fireSignature
    end
end

function InputRuntime:_anyProcessedDown(vks)
    for _, vk in ipairs(vks) do if self.processedHeld[vk] then return true end end
    return false
end

function InputRuntime:_aimAssistModifierDown()
    local modifier = self.aimAssistModifier or "Ctrl"
    if modifier == "None" then return true end
    local vks = modifier == "Alt" and { 0x12, 0xA4, 0xA5 }
        or (modifier == "Shift" and { 0x10, 0xA0, 0xA1 } or { 0x11, 0xA2, 0xA3 })
    return self:_anyProcessedDown(vks)
end

function InputRuntime:releaseChannel(session, channelId, tadpole, pc, at)
    for _, inst in ipairs(session.instances) do
        if inst.providerWait and inst.providerWait.channelId == channelId then
            inst.providerWait = nil
            self.log(2, "provider wait released before charge: " .. inst.id)
        end
        if inst.trigger:isHolding() and inst.channelId == channelId then
            local update = inst.trigger:update(false, inst.triggerDefinition, at)
            if update.action == "cancel" then
                self.weaponRuntime.hudService:release(inst.id)
                self.weaponRuntime:emitInstanceEvent(inst, "hold_cancelled", tadpole, pc, at, update.trigger)
                inst.channelId, inst.holdReadyLogged = nil, false
                self.log(2, "hold cancelled: " .. inst.id .. " (" .. tostring(update.reason) .. ")")
            elseif update.action == "fire" then
                self.weaponRuntime.hudService:release(inst.id)
                self.weaponRuntime:emitInstanceEvent(inst, "hold_released", tadpole, pc, at, update.trigger)
                inst.channelId, inst.holdReadyLogged = nil, false
                self.weaponRuntime:fireInstance(inst, tadpole, pc, at, update.source, update.trigger)
            elseif update.action == "stop" then
                self.weaponRuntime:stopAutoFire(inst, "released", tadpole, pc, at, update.trigger)
            elseif update.action == "stop_continuous" then
                if self.weaponRuntime.continuousRuntime then
                    self.weaponRuntime.continuousRuntime:stop(inst, "released", at)
                end
                inst.channelId, inst.holdReadyLogged = nil, false
            end
        end
    end
end

function InputRuntime:processNativeEvents(session, tadpole, pc, now, providedEvents)
    local events = providedEvents or self.nativePending
    if not providedEvents then self.nativePending = {} end
    for _, event in ipairs(events) do
        local vk, down = event.vk, event.down == true
        local at = tonumber(event.at) or now
        self.processedHeld[vk] = down and true or nil
        if down then
            local firing = false
            for _, channel in ipairs(self.router.channels) do
                local binding = self.bindings[channel.id]
                if binding and binding.fireSet[vk] then firing = true; break end
            end
            local selected = self.presetSelectSet and self.presetSelectSet[vk]
            if self.aimAssistKeyVk and vk == self.aimAssistKeyVk and self:_aimAssistModifierDown() then
                if type(self.onAimAssistToggle) == "function" then self.onAimAssistToggle() end
            elseif selected and not firing then
                if type(self.onPrimaryPresetSelect) == "function" then self.onPrimaryPresetSelect(selected) end
            elseif self.presetCycleSet and self.presetCycleSet[vk] then
                if type(self.onPrimaryPresetCycle) == "function" then self.onPrimaryPresetCycle() end
            end
        end
        for _, channel in ipairs(self.router.channels) do
            local binding, rt = self.bindings[channel.id], self.runtimeByChannel[channel.id]
            if binding.fireSet[vk] then
                if down and not rt.down then
                    rt.down = true
                    for _, inst in ipairs(self.router:resolve(channel.id, session.instances)) do
                        self.weaponRuntime:handlePressDecision(inst, channel.id, tadpole, pc, at)
                    end
                elseif not down and rt.down and not self:_anyProcessedDown(binding.fireVks) then
                    rt.down = false
                    self:releaseChannel(session, channel.id, tadpole, pc, at)
                end
            end
        end
    end
end

return InputRuntime
