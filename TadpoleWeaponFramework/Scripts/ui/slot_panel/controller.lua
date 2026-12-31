-- Slot-panel controller: hotkey edges, click-to-toggle, cursor/input ownership
-- and teardown. Rendering is delegated to a replaceable UI view.
local SlotPanelModel = require("ui.slot_panel.model")
local SlotPanelView = require("ui.slot_panel.view")

local Panel = {}
Panel.__index = Panel

local VK_ESCAPE, VK_LBUTTON, VK_U = 0x1B, 0x01, 0x55
local NATIVE_CLOSE_GUARD_SECONDS = 0.5
local CTRL = { [0x11]=true,[0xA2]=true,[0xA3]=true }
local ALT = { [0x12]=true,[0xA4]=true,[0xA5]=true }
local SHIFT = { [0x10]=true,[0xA0]=true,[0xA1]=true }

function Panel.new(options)
    options = options or {}
    local self = setmetatable(options, Panel)
    self.opened = false
    self.suspended = false
    self.pressed = {}
    self.ownsCursor, self.inputCaptured = false, false
    self.keyLabel = options.keyLabel or "U"
    self.closeBlockedUntil = 0
    self.pendingInputRestore = false
    self.pendingInputPC = nil
    self.escapeCaptured = false
    self.language = options.language or "zh"
    self.view = options.view or SlotPanelView.new({ theme = options.theme, language = self.language })
    return self
end

function Panel:_closeHint()
    local modifier = self.modifier or "Ctrl"
    local prefix = modifier == "None" and "" or (modifier .. "+")
    return prefix .. tostring(self.keyLabel or "U") .. " / Esc  CLOSE"
end

function Panel:noteNativeInventoryClosed(now)
    now = tonumber(now) or os.clock()
    self.closeBlockedUntil = math.max(self.closeBlockedUntil or 0, now + NATIVE_CLOSE_GUARD_SECONDS)
end

function Panel:_canClose(now)
    if self.suspended then return false end
    if type(self.isNativeInventoryOpen) == "function" then
        local ok, open = pcall(self.isNativeInventoryOpen)
        if ok and open == true then return false end
    end
    now = tonumber(now) or os.clock()
    return now >= (self.closeBlockedUntil or 0)
end

function Panel:_buildModel(session)
    local moduleSlots = nil
    if type(self.getModuleSlots) == "function" then
        local ok, value = pcall(self.getModuleSlots)
        if ok and type(value) == "table" then moduleSlots = value end
    end
    return SlotPanelModel.build(self.catalog, self.store, session, {
        closeHint = self:_closeHint(), moduleSlots = moduleSlots, language = self.language,
    })
end

function Panel:_setEscapeCapture(active, pc)
    active = active == true
    if self.escapeCaptured == active then return end
    self.escapeCaptured = active
    if type(self.onEscapeCaptureChanged) == "function" then
        pcall(self.onEscapeCaptureChanged, active, pc or self.playerController)
    end
end

function Panel:_render(session, pc)
    self.model = self:_buildModel(session)
    return self.view:render(self.model, pc, session and session.tadpole or nil)
end

function Panel:open(pc, session, tadpole)
    if self.opened then return false end
    local model = self:_buildModel(session)
    local ok, err = self.view:create(pc, model)
    if not ok then
        self.error = err or self.view.error or "slot panel view creation failed"
        print("[TadpoleWeaponFramework] " .. tostring(self.error) .. "\n")
        return false
    end
    self.session, self.tadpole, self.playerController = session, tadpole, pc
    self.model, self.opened, self.suspended, self.error = model, true, false, nil
    self.view:render(model, pc, tadpole)

    -- Native ShowPDA/SetIsActive does not pause or dilate the world. Its modal
    -- widget takes UI focus and releases the cursor while gameplay continues.
    -- Capture only what this panel actually owns so closing never overwrites a
    -- cursor state established by another modal widget.
    local cursor = false
    pcall(function() cursor = pc.bShowMouseCursor == true end)
    self.ownsCursor = not cursor
    if self.ownsCursor then pcall(function() pc.bShowMouseCursor = true end) end
    self.inputCaptured = false
    self.view:show()
    local library = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    local focus = self.view.getFocusWidget and self.view:getFocusWidget() or nil
    local inputOk = pcall(function() library:SetInputMode_UIOnlyEx(pc, focus, 0, true) end)
    self.inputCaptured = inputOk
    self:_setEscapeCapture(true, pc)
    return true
end

function Panel:beginNativeInventorySession()
    if not self.opened or self.suspended then return false end
    -- Native inventory needs the physical Esc to dismiss itself. Release the
    -- low-level block before ShowPDAWithInventories is requested.
    self:_setEscapeCapture(false, self.playerController)
    if self.view.isValid and self.view:isValid() then self.view:hide() end
    local pc = self.playerController
    if pc then
        if self.inputCaptured then
            local library = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
            pcall(function() library:SetInputMode_GameOnly(pc, false) end)
        end
        -- Give native inventory exclusive cursor/input ownership. Restoration
        -- is immediate on native close; no viewport layer re-add is involved.
        pcall(function() pc.bShowMouseCursor = false end)
    end
    self.inputCaptured, self.ownsCursor = false, false
    self.suspended = true
    return true
end

function Panel:endNativeInventorySession(pc, session, tadpole)
    if not self.opened or not self.suspended then return false end
    pc, session, tadpole = pc or self.playerController, session or self.session, tadpole or self.tadpole
    local model = self:_buildModel(session)
    local rendered, renderError = self.view:render(model, pc, tadpole)
    if rendered == false then
        self.error = renderError or self.view.error or "slot panel resume render failed"
        return false
    end
    self.model, self.suspended, self.error = model, false, nil
    self.view:show()
    local cursor = false
    if pc then pcall(function() cursor = pc.bShowMouseCursor == true end) end
    self.ownsCursor = not cursor
    if self.ownsCursor and pc then pcall(function() pc.bShowMouseCursor = true end) end
    local library = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    local focus = self.view.getFocusWidget and self.view:getFocusWidget() or nil
    local inputOk = false
    if pc then inputOk = pcall(function() library:SetInputMode_UIOnlyEx(pc, focus, 0, true) end) end
    self.inputCaptured = inputOk
    self:_setEscapeCapture(true, pc)
    return true
end

function Panel:_restoreClosedInput(pc)
    pc = pc or self.pendingInputPC or self.playerController
    if pc then
        if self.inputCaptured then
            local library = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
            pcall(function() library:SetInputMode_GameOnly(pc, false) end)
        end
        if self.ownsCursor then pcall(function() pc.bShowMouseCursor = false end) end
    end
    self.inputCaptured, self.ownsCursor = false, false
    self.pendingInputRestore, self.pendingInputPC = false, nil
end

function Panel:_finishDeferredInputRestore()
    if not self.pendingInputRestore then return end
    local pc = self.pendingInputPC
    self:_restoreClosedInput(pc)
    self:_setEscapeCapture(false, pc)
end

function Panel:close(pc, deferInputRestore)
    if not self.opened then return false end
    pc = pc or self.playerController
    self.opened = false
    self.suspended = false
    if self.view.isValid and self.view:isValid() then self.view:hide() end
    if deferInputRestore and pc then
        -- Esc closed our panel, but the same physical press is still travelling
        -- through the game input stack. Keep UIOnly/cursor capture until the
        -- matching Esc-up so the pause action never receives that press.
        self.pendingInputRestore, self.pendingInputPC = true, pc
    else
        self:_restoreClosedInput(pc)
        self:_setEscapeCapture(false, pc)
    end
    self.session, self.tadpole, self.playerController, self.model = nil, nil, nil, nil
    return true
end

function Panel:_modifierDown()
    if self.modifier == "None" then return true end
    local set = self.modifier == "Alt" and ALT or self.modifier == "Shift" and SHIFT or CTRL
    for vk in pairs(set) do if self.pressed[vk] then return true end end
    return false
end

function Panel:_click(pc, session)
    local key, role, preset = self.view:hitTest(pc, session and session.tadpole or self.tadpole)
    if role == "preset_select" then
        preset = key or preset
        if self.store:setPrimaryPreset(preset) then self:_render(session, pc); return true end
        return false
    end
    if not key then return false end
    if role == "module_slot" then
        -- Native inventory is a separate full-screen modal. Hide our UMG root
        -- without destroying it or re-adding its viewport entry while native
        -- owns input; native-close detection restores it immediately.
        if not self:beginNativeInventorySession() then return false end
        local callback = self.onModuleSlotRequested
        if type(callback) ~= "function" then
            if self:endNativeInventorySession(pc, session, self.tadpole) == false then self:close(pc) end
            return true
        end
        local ok, accepted = pcall(callback, key, pc, session)
        if not ok or accepted == false then
            if not ok then
                print("[TadpoleWeaponFramework] native module inventory request failed: " .. tostring(accepted) .. "\n")
            end
            -- A rejected or failed request must restore the management view
            -- and its input capture immediately. Otherwise the panel would be
            -- permanently hidden/suspended without a native window to close.
            if self:endNativeInventorySession(pc, session, self.tadpole) == false then
                self:close(pc)
            end
        end
        return true
    end
    local changed
    if role == "secondary" then changed = self.store:setRoleActive(key, "secondary", not self.store:isSecondaryActive(key))
    else
        -- New view supplies an explicit primary preset; older replacement views
        -- return only a key and therefore toggle the currently selected preset.
        preset = preset or self.store:getPrimaryPreset()
        changed = self.store:setPresetActive(key, preset, not self.store:isPresetActive(key, preset))
    end
    if changed then
        self:_render(session, pc)
        return true
    end
    return false
end

-- Consume modal events while open; while closed consume only the open chord.
function Panel:handleEvents(events, pc, session, tadpole)
    local remaining = {}
    local keyVk = self.keyVk or VK_U
    for _, event in ipairs(events or {}) do
        local vk, down = event.vk, event.down == true
        local at = tonumber(event.at) or os.clock()
        if self.pendingInputRestore then
            -- Modal input remains captured for the complete physical Esc press.
            -- Consume every edge until its release, then restore GameOnly.
            if vk == VK_ESCAPE and not down then self:_finishDeferredInputRestore() end
        else
        if CTRL[vk] or ALT[vk] or SHIFT[vk] then self.pressed[vk] = down or nil end
        local chord = down and vk == keyVk and self:_modifierDown()
        if self.opened then
            if (down and vk == VK_ESCAPE) or chord then
                -- Consume every close edge while blocked. In particular the
                -- same Esc that closed native inventory, and any repressed Esc
                -- during the one-second hand-back window, must not stack-close.
                if self:_canClose(at) then self:close(pc, down and vk == VK_ESCAPE) end
            elseif down and vk == VK_LBUTTON then self:_click(pc, session) end
        elseif chord then
            local cursor = false
            pcall(function() cursor = pc.bShowMouseCursor == true end)
            if pc and session and tadpole and not cursor then self:open(pc, session, tadpole) end
        else
            remaining[#remaining + 1] = event
        end
        end
    end
    return remaining
end

return Panel
