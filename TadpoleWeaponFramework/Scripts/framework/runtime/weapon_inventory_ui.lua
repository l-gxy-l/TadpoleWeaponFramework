-- Native PDA inventory bridge: add/remove hooks, cursor-close detection,
-- SaveCommunication capability lookup and open/close scheduling. World host
-- lifetime and ledger persistence stay outside this adapter.
local InventoryUi = {}
local methods = {}

local function valid(object)
    if not object then return false end
    local ok, value = pcall(function() return object:IsValid() end)
    return ok and value == true
end

local function object_address_hex(object)
    if not object then return nil end
    local ok, address = pcall(function() return tonumber(object:GetAddress()) end)
    if not ok or not address or address == 0 then return nil end
    return string.format("%x", address)
end
function methods:_notifyNativeInventoryClosed()
    local callback = self.onNativeInventoryClosed
    if type(callback) ~= "function" then return false end
    local ok, problem = xpcall(callback, debug.traceback)
    if not ok then self.log(1, "[WeaponInventoryProbe] native inventory close listener failed: " .. tostring(problem)); return false end
    return true
end

function methods:_notifyInventoryChanged()
    local callback = self.onInventoryChanged
    if type(callback) ~= "function" then return false end
    local ok, problem = xpcall(callback, debug.traceback)
    if not ok then
        self.log(1, "[WeaponInventoryProbe] inventory change listener failed: " .. tostring(problem))
        return false
    end
    return true
end

function methods:_syncLedgerAndNotify()
    -- Snapshot ownership and notification must stay together. A normal input
    -- pump can call ensureNativeHost -> _syncLedger while the PDA inventory is
    -- open; that silent update used to consume the signature change before the
    -- later add/remove Hook could notify the Loadout.
    local changed = self:_syncLedger() == true
    if changed then self:_notifyInventoryChanged() end
    return changed
end

function methods:_saveCommunicationFor(playerController)
    if not valid(playerController) then return nil end
    local ok, component = pcall(function() return playerController.SaveCommunication end)
    return ok and valid(component) and component or nil
end

function methods:_isActiveHostInventory(context)
    local actor = self.activeInventoryHostActor
    if not valid(actor) then return false end
    local okInventory, inventory = pcall(function() return actor.Inventory end)
    if not okInventory or not valid(inventory) then return false end
    local contextAddress = object_address_hex(context)
    local inventoryAddress = object_address_hex(inventory)
    return contextAddress ~= nil and contextAddress == inventoryAddress
end

function methods:_onHostInventoryChanged(eventName)
    -- This callback is installed only while our native dual-inventory screen
    -- is active, so the global UWEInventory dispatch remains dormant during
    -- world loads. The address filter ignores every other inventory.
    if self.suppressInventoryHooks then return end
    local ok, problem = xpcall(function() self:_syncLedgerAndNotify() end, debug.traceback)
    if not ok then
        self.log(1, "[WeaponInventoryProbe] native inventory event sync failed (" .. tostring(eventName) .. "): " .. tostring(problem))
    end
end

function methods:_armInventoryHooks()
    if self.inventoryHookIds or type(RegisterHook) ~= "function" then return end
    local ids = {}
    local function install(path, eventName)
        local ok, pre, post = pcall(RegisterHook, path, function(context, inventoryId, inventoryItem)
            if not self:_isActiveHostInventory(context) then return end
            self:_onHostInventoryChanged(eventName)
        end)
        if ok then
            ids[#ids + 1] = { path = path, pre = pre, post = post, event = eventName }
        else
            self.log(1, "[WeaponInventoryProbe] unable to arm inventory hook " .. path .. ": " .. tostring(pre))
        end
    end
    install("/Script/UWEInventory.UWEInventoryComponent:OnItemAddedToInventory", "add")
    install("/Script/UWEInventory.UWEInventoryComponent:OnItemRemovedFromInventory", "remove")
    if #ids > 0 then
        self.inventoryHookIds = ids
        self.log(2, "[WeaponInventoryProbe] native add/remove hooks armed while inventory UI is open")
    end
end

function methods:_disarmInventoryHooks()
    local ids = self.inventoryHookIds
    self.inventoryHookIds = nil
    if not ids or type(UnregisterHook) ~= "function" then return end
    for _, entry in ipairs(ids) do
        pcall(function() UnregisterHook(entry.path, entry.pre, entry.post) end)
    end
end

function methods:refreshNativeInventoryUiState(cursorVisible, immediateClose)
    if not self.nativeInventoryOpen then return end
    if cursorVisible then
        self.nativeInventorySawCursor = true
        self.nativeInventoryUiGraceUntil = os.clock() + 0.5
        return
    end
    -- ShowPDAWithInventories can leave bShowMouseCursor false for the rest of
    -- the pump in which it was opened. Do not interpret that initial state as
    -- "closed", especially on the visible-management immediate path. Wait
    -- until the native window has actually shown its cursor once (or a short
    -- startup fallback expires) before watching for cursor disappearance.
    if not self.nativeInventorySawCursor
        and os.clock() < (self.nativeInventoryOpenedAt or 0) + 0.75 then
        return
    end
    if immediateClose == true or os.clock() >= (self.nativeInventoryUiGraceUntil or 0) then
        self.nativeInventoryOpen = false
        self:_disarmInventoryHooks()
        self.log(2, "[WeaponInventoryProbe] native inventory UI closed; add/remove hooks disarmed")
        self:_notifyNativeInventoryClosed()
    end
end

function methods:consumePendingNativeInventoryOpen()
    if not self.pendingNativeInventoryOpen then return nil end
    self.pendingNativeInventoryOpen = false
    return self:toggleNativeInventory(true)
end

function methods:cancelPendingNativeInventoryOpen(reason)
    if not self.pendingNativeInventoryOpen then return end
    self.pendingNativeInventoryOpen = false
    self.log(1, "[WeaponInventoryProbe] native inventory request cancelled: " .. tostring(reason or "no active pilot"))
end

function methods:scheduleNativeInventory(open)
    if type(ExecuteInGameThreadWithDelay) ~= "function" then return false end
    local scheduled = pcall(function()
        ExecuteInGameThreadWithDelay(0, function()
            local ok, problem = xpcall(function() self:toggleNativeInventory(open) end, debug.traceback)
            if not ok then self.log(1, "[WeaponInventoryProbe] native inventory UI callback failed: " .. tostring(problem)) end
        end)
    end)
    if not scheduled then self.log(1, "[WeaponInventoryProbe] unable to schedule native inventory UI callback") end
    return scheduled
end

function methods:toggleNativeInventory(open)
    local cls = StaticFindObject("/Script/Subnautica2.Default__SN2PdaViewModel")
    local pc = self.lastPlayerController
    if not valid(pc) then pcall(function() pc = UEHelpers.GetPlayerController() end) end
    if not valid(cls) or not valid(pc) then self.log(1, "[WeaponInventoryProbe] native PDA unavailable"); return false end
    local vm = cls:TryGetPDAViewModel(pc)
    if not valid(vm) then self.log(1, "[WeaponInventoryProbe] native PDA view model unavailable"); return false end
    if not open then
        local wasOpen = self.nativeInventoryOpen == true
        self.nativeInventoryOpen = false
        self:_disarmInventoryHooks()
        vm:HidePDA()
        self.log(1, "[WeaponInventoryProbe] native dual inventory closed")
        if wasOpen then self:_notifyNativeInventoryClosed() end
        return true
    end
    local activePilot, activePilotAddress = self.activePilotActor, self.activePilotAddress
    local currentPawnAddress
    pcall(function() currentPawnAddress = tonumber(pc.Pawn:GetAddress()) end)
    if not valid(activePilot) or not activePilotAddress or currentPawnAddress ~= activePilotAddress then
        self.log(1, "[WeaponInventoryProbe] native inventory refused: no matching locally piloted Tadpole")
        return false
    end
    local actor, inventory, interaction = self.activeInventoryHostActor, nil, nil
    if valid(actor) then
        pcall(function() inventory = actor.Inventory end)
        pcall(function() interaction = actor.InventoryInteraction end)
    end
    -- While piloting, pc.Pawn is the Tadpole. Its GetInventory() is the
    -- vehicle power inventory, not the diver's backpack. Resolve the real
    -- local player character explicitly.
    local character
    pcall(function() character = pc:GetSN2PlayerCharacter() end)
    local statics = StaticFindObject("/Script/Subnautica2.Default__SN2Statics")
    local playerInventory
    if valid(statics) then pcall(function() playerInventory = statics:GetLocalPlayerInventory(pc) end) end
    if not valid(playerInventory) and valid(character) then pcall(function() playerInventory = character:GetInventory() end) end
    if not valid(playerInventory) or not valid(inventory) or not valid(interaction) then
        self.log(1, "[WeaponInventoryProbe] native dual inventory unavailable player=" .. tostring(valid(playerInventory))
            .. " target=" .. tostring(valid(inventory)) .. " interaction=" .. tostring(valid(interaction)))
        return false
    end
    local openedNative = false
    if valid(character) then
        openedNative = pcall(function() character:OnInteractWithOtherInventory(inventory, interaction) end)
    end
    if not openedNative then
        local ok, err = pcall(function() vm:ShowPDAWithInventories(playerInventory, inventory, interaction) end)
        if not ok then self.log(1, "[WeaponInventoryProbe] native inventory open failed: " .. tostring(err)); return false end
    end
    self.log(1, "[WeaponInventoryProbe] native dual inventory opened via " .. (openedNative and "OnInteractWithOtherInventory" or "ShowPDAWithInventories")
        .. ": player=" .. tostring(playerInventory) .. " target=" .. tostring(inventory) .. " interaction=" .. tostring(interaction))
    self.nativeInventoryOpen = true
    self.nativeInventorySawCursor = false
    self.nativeInventoryOpenedAt = os.clock()
    pcall(function() self.nativeInventorySawCursor = pc.bShowMouseCursor == true end)
    self.nativeInventoryUiGraceUntil = os.clock() + 0.5
    self:_armInventoryHooks()
    self:_syncLedgerAndNotify()
    return true
end

InventoryUi.methods = methods
return InventoryUi
