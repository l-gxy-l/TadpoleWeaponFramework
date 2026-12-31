-- Native per-slot weapon inventory runtime. Officially enabled hosts (Ray four
-- slots, Haul two slots) retain one cooked host actor per physical slot for the
-- lifetime of each world. Pilot exit clears and unlinks the active slot without
-- destroying Actors. Legacy non-slot-bank hosts keep the earlier single-host
-- fallback below.
local Support = require("framework.support")
local WeaponInventoryProbe = {}
WeaponInventoryProbe.__index = WeaponInventoryProbe
local Topology = require("framework.runtime.weapon_inventory_topology")
local HOST_PROFILES = Topology.HOST_PROFILES
local slot_keys_for_host = Topology.slotKeysForHost
local normalize_slot_key = Topology.normalizeSlotKey
local host_candidates = Topology.hostCandidates
local Ledger = require("framework.runtime.weapon_inventory_ledger")
local currentSaveId = Ledger.currentSaveId
local vehicleStorageId = Ledger.vehicleStorageId
local copy_slot_item = Ledger.copySlotItem
local same_slot_item = Ledger.sameSlotItem
local slot_bank_cache_key = Ledger.slotBankCacheKey
for name, method in pairs(Ledger.methods) do WeaponInventoryProbe[name] = method end
local InventoryUi = require("framework.runtime.weapon_inventory_ui")
for name, method in pairs(InventoryUi.methods) do WeaponInventoryProbe[name] = method end
-- Schema 2 records the concrete ItemType returned by each FUWEInventoryItem.
-- Schema 1 was experimental and collapsed every item onto one test type.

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

function WeaponInventoryProbe:_isRecognizedSlotItem(itemTypePath)
    local recognizer = self.moduleItemRecognizer
    if type(recognizer) ~= "function" then return true end
    if type(itemTypePath) ~= "string" or itemTypePath == "" then return false end
    local ok, recognized = pcall(recognizer, itemTypePath)
    if not ok then
        -- Fail open: a broken recognizer must never delete a real player item.
        self.log(1, "[WeaponInventoryProbe] module item recognizer failed: " .. tostring(recognized))
        return true
    end
    return recognized == true
end

function WeaponInventoryProbe:_discardRaySlotItem(slotKey, item, reason)
    local removed = false
    if type(self.slotBankSlots) == "table" and self.slotBankSlots[slotKey] ~= nil then
        self.slotBankSlots[slotKey] = nil
        removed = true
    end
    local bank = self.slotBankSaveKey and self.slotBankCache[self.slotBankSaveKey] or nil
    if bank then bank.dirty = true end
    if self.activeSlotKey == slotKey then
        self.slotExpected, self.slotSnapshotRetries = nil, 0
    end
    local detail = item and (tostring(item.type) .. "x" .. tostring(item.count)) or "unknown"
    self.log(1, "[WeaponInventoryProbe] cleared unrecognized slot item slot=" .. tostring(slotKey)
        .. " item=" .. detail .. " reason=" .. tostring(reason or "no_registered_module_mapping"))
    return removed
end

function WeaponInventoryProbe.new(log, options)
    local self = setmetatable({ log = log or function() end, attempted = {}, kismet = nil,
        moduleItemRecognizer = options and options.moduleItemRecognizer or nil,
        preloadedHostClasses = {}, preloadedHostClassPaths = {},
        activePilotActor = nil, activePilotAddress = nil, activeVehicleStorageId = nil,
        activeInventoryHostActor = nil, ledger = nil, ledgerSaveId = nil,
        ledgerSignature = nil, restoredSaveId = nil, ledgerCheckScheduled = false,
        expectedItemTotal = nil, snapshotRetries = 0, lastPlayerController = nil,
        retainedHosts = {}, pendingNativeInventoryOpen = false,
        onNativeInventoryOpenRequest = nil, inventoryHookIds = nil,
        onNativeInventoryClosed = nil,
        nativeInventoryOpen = false, activeSaveCommunicationAddress = nil,
        nativeInventoryUiGraceUntil = 0, nativeInventorySawCursor = false,
        nativeInventoryOpenedAt = 0, suppressInventoryHooks = false,
        currentItems = {}, currentItemsSignature = "", onInventoryChanged = nil,
        slotBankHostId = nil, activeSlotKey = nil, selectedSlotKey = "scout_ray:right:inner",
        slotBankSlots = nil, slotBankSaveKey = nil, slotBankSignature = nil,
        slotBankInitialized = false, slotItems = {}, slotExpected = nil,
        slotSnapshotRetries = 0, itemPresentationCache = {}, slotBankCache = {} }, WeaponInventoryProbe)
    -- Do not schedule LoadAsset from main.lua. UE4SS is still finishing the
    -- mod bootstrap while cross-mod host entries begin running on its event
    -- loop; a delay-0 GameThread callback can then execute the same Lua state
    -- concurrently and corrupt the VM stack. ensureNativeHost already runs on
    -- the GameThread and lazily performs this cached one-shot preload.
    if type(RegisterConsoleCommandGlobalHandler) == "function" then
        pcall(function() RegisterConsoleCommandGlobalHandler("TWF_NativeInventoryOpen", function(_, params)
            -- After LoadMapPre the pilot/session binding is intentionally empty.
            -- Ask main.lua for one normal GameThread pump so it can rediscover
            -- the locally piloted Tadpole, create/reuse the host and bind it
            -- before this command opens the PDA.
            if type(params) == "table" and params[1] ~= nil then
                if not self:selectNativeSlot(params[1]) then
                    self.log(1, "[WeaponInventoryProbe] unknown native inventory slot: " .. tostring(params[1]))
                    return true
                end
            end
            self.pendingNativeInventoryOpen = true
            if type(self.onNativeInventoryOpenRequest) == "function" then
                local ok, problem = pcall(self.onNativeInventoryOpenRequest)
                if not ok then
                    self.pendingNativeInventoryOpen = false
                    self.log(1, "[WeaponInventoryProbe] native inventory wake failed: " .. tostring(problem))
                    self:scheduleNativeInventory(true)
                end
            else
                self.pendingNativeInventoryOpen = false
                self:scheduleNativeInventory(true)
            end
            return true
        end) end)
        pcall(function() RegisterConsoleCommandGlobalHandler("TWF_NativeInventoryClose", function()
            self:scheduleNativeInventory(false)
            return true
        end) end)
    end
    _G.TWF_NativeAnySaveStarted = function() return self:_onSaveStarted() end
    return self
end

function WeaponInventoryProbe:_onSaveStarted()
    if self.suppressInventoryHooks then return false end
    local hasActiveHost = valid(self.activeInventoryHostActor)
    local hasDirtyBank = false
    if not hasActiveHost then
        for _, bank in pairs(self.slotBankCache or {}) do
            if type(bank) == "table" and bank.dirty == true then hasDirtyBank = true; break end
        end
        if not hasDirtyBank then return false end
    end
    local ok, problem = xpcall(function()
        if hasActiveHost then
            self:_syncLedgerAndNotify()
        end
        -- The native save observer survives pilot exit for this world. Commit
        -- every dirty Ray working bank even when the player is currently on
        -- foot, so manual and automatic saves capture the latest modules.
        self:_commitDirtyRayBanks("native_save_started")
    end, debug.traceback)
    if not ok then
        self.log(1, "[WeaponInventoryProbe] OnAnySaveStarted ledger sync failed: " .. tostring(problem))
    else
        self.log(1, "[WeaponInventoryProbe] native OnAnySaveStarted -> ledger synchronized")
    end
    return ok
end

function WeaponInventoryProbe:hasBoundHost()
    return valid(self.activeInventoryHostActor)
end

function WeaponInventoryProbe:itemSnapshot()
    if not valid(self.activeInventoryHostActor) then return {} end
    return self.currentItems or {}
end

function WeaponInventoryProbe:selectNativeSlot(slotKey)
    local normalized = normalize_slot_key(self.slotBankHostId or "scout_ray", slotKey)
    if not normalized then return false end
    self.selectedSlotKey = normalized
    return true
end

function WeaponInventoryProbe:isSlotBankBound()
    return self.activeSlotKey ~= nil and valid(self.activeInventoryHostActor)
end

function WeaponInventoryProbe:isNativeInventoryOpen()
    return self.nativeInventoryOpen == true
end

function WeaponInventoryProbe:slotKeys()
    local out = {}
    local keys = slot_keys_for_host(self.slotBankHostId)
    for index, key in ipairs(keys or {}) do out[index] = key end
    return out
end

function WeaponInventoryProbe:slotItemSnapshot()
    if not self:isSlotBankBound() then return {} end
    local out = {}
    for _, key in ipairs(slot_keys_for_host(self.slotBankHostId) or {}) do
        local item = self.slotItems[key]
        if item then out[key] = { type = item.type, count = item.count } end
    end
    return out
end

function WeaponInventoryProbe:itemPresentation(itemTypePath)
    if type(itemTypePath) ~= "string" or itemTypePath == "" then return nil end
    local cached = self.itemPresentationCache[itemTypePath]
    if cached and valid(cached.object) then return cached end
    if type(LoadAsset) ~= "function" then return nil end
    local ok, itemType = pcall(LoadAsset, itemTypePath)
    if not ok or not valid(itemType) then return nil end
    local label = nil
    pcall(function() label = itemType.Name:ToString() end)
    if type(label) ~= "string" or label == "" then
        label = itemTypePath:match("([^/]+)$") or itemTypePath
        label = label:gsub("^DA_", ""):gsub("_ItemType%.?.*$", ""):gsub("_", " ")
    end
    local record = { object = itemType, label = label }
    self.itemPresentationCache[itemTypePath] = record
    return record
end

function WeaponInventoryProbe:onPilotEnded()
    if not self.activePilotAddress and not valid(self.activeInventoryHostActor) then return end
    if self.activeSlotKey then
        local previousAddress = self.activePilotAddress
        local previousHostId = self.slotBankHostId
        self:_releaseActiveRayHost("pilot_exit")
        self.log(1, "[WeaponInventoryProbe] pilot binding retired; slot-bank hosts retained host="
            .. tostring(previousHostId) .. " pilot=" .. string.format("%x", previousAddress or 0))
        self.activePilotActor, self.activePilotAddress = nil, nil
        self.activeVehicleStorageId, self.activeSaveCommunicationAddress = nil, nil
        self.slotBankHostId, self.activeSlotKey, self.selectedSlotKey = nil, nil, "scout_ray:right:inner"
        self.slotBankSlots, self.slotBankSaveKey, self.slotBankPath = nil, nil, nil
        self.slotBankSignature, self.slotBankInitialized = nil, false
        self.slotItems, self.slotExpected, self.slotSnapshotRetries = {}, nil, 0
        self.ledgerSaveId, self.restoredSaveId = nil, nil
        self.ledgerSignature, self.ledger, self.ledgerPath = nil, nil, nil
        self.expectedItemTotal, self.snapshotRetries, self.ledgerCheckScheduled = nil, 0, false
        self.attempted = {}
        self.currentItems, self.currentItemsSignature = {}, ""
        return
    end
    -- Mirror the reference mods: the host actor lives for the whole world.
    -- Flush the record, unlink it from the pilot and retire only its temporary
    -- native contents. Never K2_DestroyActor here.
    self.nativeInventoryOpen = false
    self:_disarmInventoryHooks()
    self:_syncLedger()
    local kismet = self:kismetObject()
    if kismet and self.lastPlayerController and self.activePilotAddress then
        pcall(function()
            kismet:ExecuteConsoleCommand(self.lastPlayerController, "__TWF_Internal_WeaponHostRelease", self.lastPlayerController)
        end)
    end
    local previousAddress = self.activePilotAddress
    local previousHost = self.activeInventoryHostActor
    local previousVehicle = tostring(self.activeVehicleStorageId or "unbound")
    local previousHostAddress = object_address_hex(previousHost)
    local cleared = false
    if valid(previousHost) then
        local inventoryOk, inventory = pcall(function() return previousHost.Inventory end)
        inventory = inventoryOk and inventory or nil
        if valid(inventory) then
            local removeOk, removeError = pcall(function() inventory:RemoveAll() end)
            local remaining = self:_snapshot(inventory)
            local countOk, remainingItems = pcall(function() return tonumber(inventory:NumItems()) or -1 end)
            remainingItems = countOk and remainingItems or -1
            if removeOk and remaining and #remaining == 0 and remainingItems == 0 then
                cleared = true
            else
                self.log(1, "[WeaponInventoryProbe] retained host cleanup incomplete removeOk=" .. tostring(removeOk)
                    .. " remainingItems=" .. tostring(remainingItems) .. " error=" .. tostring(removeError))
            end
        end
    end
    if cleared then
        self.log(1, "[WeaponInventoryProbe] retained weapon host inventory cleared host=" .. tostring(previousHostAddress)
            .. " vehicleKey=" .. previousVehicle)
    elseif valid(previousHost) then
        self.log(1, "[WeaponInventoryProbe] retained weapon host kept for native MapPre cleanup host=" .. tostring(previousHostAddress))
    end
    self.log(1, "[WeaponInventoryProbe] pilot binding retired; host retained address=" .. string.format("%x", previousAddress or 0))
    self.activeInventoryHostActor, self.activePilotActor = nil, nil
    self.activePilotAddress, self.activeVehicleStorageId = nil, nil
    self.activeSlotKey = nil
    self.activeSaveCommunicationAddress = nil
    self.ledgerSaveId, self.restoredSaveId = nil, nil
    self.ledgerSignature, self.ledger, self.ledgerPath = nil, nil, nil
    self.expectedItemTotal, self.snapshotRetries = nil, 0
    self.ledgerCheckScheduled = false
    self.attempted = {}
    self.currentItems, self.currentItemsSignature = {}, ""
end

-- LoadMapPre counterpart of EclipseKeys' flush_world: drop every Lua-side
-- reference to the outgoing world. Native C++ separately calls RemoveAll on
-- every retained host before teardown; this callback only prevents stale
-- UObject userdata from surviving into the next map.
function WeaponInventoryProbe:onWorldUnloading()
    local hadWorldObjects = self.activeInventoryHostActor ~= nil or next(self.retainedHosts) ~= nil
    if not hadWorldObjects then return end
    self.nativeInventoryOpen = false
    self:_disarmInventoryHooks()
    if valid(self.activeInventoryHostActor) then pcall(function() self:_syncLedger() end) end
    self.activeInventoryHostActor, self.activePilotActor = nil, nil
    self.activePilotAddress, self.activeVehicleStorageId = nil, nil
    self.slotBankHostId, self.activeSlotKey, self.selectedSlotKey = nil, nil, "scout_ray:right:inner"
    self.activeSaveCommunicationAddress = nil
    self.ledgerSaveId, self.restoredSaveId = nil, nil
    self.ledgerSignature, self.ledger, self.ledgerPath = nil, nil, nil
    self.expectedItemTotal, self.snapshotRetries = nil, 0
    self.slotBankSlots, self.slotBankSaveKey, self.slotBankPath = nil, nil, nil
    self.slotBankSignature, self.slotBankInitialized = false, false
    self.slotItems, self.slotExpected, self.slotSnapshotRetries = {}, nil, 0
    self.slotBankCache = {}
    self.ledgerCheckScheduled = false
    self.retainedHosts, self.attempted = {}, {}
    self.currentItems, self.currentItemsSignature = {}, ""
    self.log(1, "[WeaponInventoryProbe] world-local host references cleared before map change")
end

function WeaponInventoryProbe:vehicleStorageKey(carrier)
    if not valid(carrier) then return "runtime_unavailable" end
    local ok, address = pcall(function() return tonumber(carrier:GetAddress()) end)
    return vehicleStorageId(carrier, ok and address or 0)
end

function WeaponInventoryProbe:_find_retained_host(profile, vehicleKey, worldKey)
    local record = self.retainedHosts[vehicleKey]
    if type(record) ~= "table" or record.world ~= worldKey or type(record.actor) ~= "string" then return nil end
    if type(FindAllOf) ~= "function" then return nil end
    local ok, actors = pcall(FindAllOf, profile.actorClass)
    if not ok or type(actors) ~= "table" then return nil end
    for _, candidate in ipairs(actors) do
        if valid(candidate) and object_address_hex(candidate) == record.actor then return candidate end
    end
    return nil
end

function WeaponInventoryProbe:_scheduleLedgerCheck(delayMs)
    if self.ledgerCheckScheduled or type(ExecuteInGameThreadWithDelay) ~= "function" then return end
    self.ledgerCheckScheduled = true
    local scheduled = pcall(function()
        ExecuteInGameThreadWithDelay(delayMs or 250, function()
            self.ledgerCheckScheduled = false
            local ok, problem = xpcall(function() self:_syncLedgerAndNotify() end, debug.traceback)
            if not ok then self.log(1, "[WeaponInventoryProbe] delayed ledger sync failed: " .. tostring(problem)) end
        end)
    end)
    if not scheduled then self.ledgerCheckScheduled = false end
end

function WeaponInventoryProbe:preloadHostClass(hostId)
    local profile = HOST_PROFILES[hostId]
    if not profile then return nil end
    local cached = self.preloadedHostClasses[hostId]
    if valid(cached) then return cached end
    if type(LoadAsset) ~= "function" then
        self.log(1, "[WeaponInventoryProbe] LoadAsset unavailable; native host class cannot be preloaded")
        return nil
    end
    local lastOk, lastFound, lastLoaded, lastError = nil, nil, nil, nil
    for _, path in ipairs(host_candidates(profile)) do
        local ok, asset, found, loaded = pcall(LoadAsset, path)
        if ok and valid(asset) then
            self.preloadedHostClasses[hostId], self.preloadedHostClassPaths[hostId] = asset, path
            self.log(1, "[WeaponInventoryProbe] " .. hostId .. " host class preloaded via LoadAsset: " .. path)
            return asset
        end
        lastOk, lastFound, lastLoaded = ok, found, loaded
        lastError = ok and nil or tostring(asset)
        self.log(2, "[WeaponInventoryProbe] " .. hostId .. " host candidate unavailable: " .. path
            .. " (ok=" .. tostring(ok) .. ", found=" .. tostring(found) .. ", loaded=" .. tostring(loaded) .. ")")
    end
    self.log(1, "[WeaponInventoryProbe] " .. hostId .. " host class preload failed (last ok=" .. tostring(lastOk)
        .. ", found=" .. tostring(lastFound) .. ", loaded=" .. tostring(lastLoaded)
        .. ", error=" .. tostring(lastError) .. ")")
    return nil
end

function WeaponInventoryProbe:kismetObject()
    if valid(self.kismet) then return self.kismet end
    if type(StaticFindObject) ~= "function" then return nil end
    local ok, found = pcall(StaticFindObject, "/Script/Engine.Default__KismetSystemLibrary")
    if ok and valid(found) then self.kismet = found; return found end
    return nil
end

function WeaponInventoryProbe:_configureRaySlotInventory(inventory, hostId)
    if not valid(inventory) then return false end
    -- Cooked slot-bank hosts may have a wider authoring shape. Narrow each
    -- *instance* before it ever receives an item; SetMaxItems is native.
    local setOk, setError = pcall(function() inventory:SetMaxItems(1) end)
    if not setOk then
        setOk = pcall(function() inventory.MaxItems = 1 end)
        if not setOk then self.log(1, "[WeaponInventoryProbe] SetMaxItems(1) failed: " .. tostring(setError)); return false end
    end
    local columnsOk, columnsError = pcall(function() inventory.Columns = 1 end)
    if not columnsOk then self.log(1, "[WeaponInventoryProbe] Columns=1 failed: " .. tostring(columnsError)); return false end
    local maxItems = tonumber(inventory.MaxItems)
    local columns = tonumber(inventory.Columns)
    if maxItems ~= 1 or columns ~= 1 then
        self.log(1, "[WeaponInventoryProbe] slot host shape mismatch host=" .. tostring(hostId) .. " expected 1x1 got "
            .. tostring(maxItems) .. "x" .. tostring(columns))
        return false
    end
    return true
end

function WeaponInventoryProbe:_releaseActiveRayHost(reason)
    local previousActor, previousSlot = self.activeInventoryHostActor, self.activeSlotKey
    local previousHostId = self.slotBankHostId
    self.nativeInventoryOpen = false
    self:_disarmInventoryHooks()
    if self.activeSlotKey and valid(previousActor) then self:_syncLedger() end
    local kismet = self:kismetObject()
    if kismet and self.lastPlayerController and self.activePilotAddress then
        pcall(function()
            kismet:ExecuteConsoleCommand(self.lastPlayerController, "__TWF_Internal_WeaponHostRelease", self.lastPlayerController)
        end)
    end
    local cleared = false
    if valid(previousActor) then
        local inventoryOk, inventory = pcall(function() return previousActor.Inventory end)
        inventory = inventoryOk and inventory or nil
        if valid(inventory) then
            local removeOk, removeError = pcall(function() inventory:RemoveAll() end)
            local countOk, remaining = pcall(function() return tonumber(inventory:NumItems()) or -1 end)
            remaining = countOk and remaining or -1
            cleared = removeOk and remaining == 0
            if not cleared then
                self.log(1, "[WeaponInventoryProbe] slot-bank cleanup incomplete host=" .. tostring(previousHostId)
                    .. " slot=" .. tostring(previousSlot)
                    .. " remainingItems=" .. tostring(remaining) .. " error=" .. tostring(removeError))
            end
        end
    end
    if cleared then
        self.log(1, "[WeaponInventoryProbe] retained slot inventory cleared slot=" .. tostring(previousSlot)
            .. " host=" .. tostring(object_address_hex(previousActor)) .. " reason=" .. tostring(reason))
    end
    self.activeInventoryHostActor, self.activeSlotKey, self.slotBankHostId = nil, nil, nil
    self.activeSaveCommunicationAddress, self.slotExpected, self.slotSnapshotRetries = nil, nil, 0
    self.attempted = {}
    return cleared
end

function WeaponInventoryProbe:_ensureRaySlotHost(session, host, playerController, carrier, carrierAddress)
    local hostId = host.id
    local keys = slot_keys_for_host(hostId)
    if not keys then return false end
    local desired = normalize_slot_key(hostId, self.selectedSlotKey) or keys[1]
    self.selectedSlotKey = desired
    if self.activePilotAddress and self.activePilotAddress ~= carrierAddress then self:onPilotEnded() end
    local saveCommunication = self:_saveCommunicationFor(playerController)
    local saveCommunicationHex = object_address_hex(saveCommunication) or "0"
    if self.activeSlotKey then
        local key = tostring(host.id) .. ":" .. string.format("%x", carrierAddress) .. ":" .. desired
        if self.activeSlotKey == desired and self.attempted[key] and valid(self.activeInventoryHostActor) then
            if self.activeSaveCommunicationAddress == saveCommunicationHex then
                self:_syncLedgerAndNotify()
                return true
            end
            self:_releaseActiveRayHost("controller_changed")
        else
            self:_releaseActiveRayHost("slot_selected:" .. desired)
        end
    end
    local kismet = self:kismetObject()
    if not kismet then return false end
    self.lastPlayerController = playerController
    local worldOk, world = pcall(function() return carrier:GetWorld() end)
    if not worldOk then world = nil end
    local worldKey = valid(world) and object_address_hex(world) or nil
    local vehicleKey = vehicleStorageId(carrier, carrierAddress)
    local saveId = currentSaveId()
    local saveKey = saveId and slot_bank_cache_key(saveId, vehicleKey, hostId) or nil
    local legacyKey = saveId and (saveId .. "_" .. tostring(vehicleKey)) or nil
    if saveKey and self.slotBankSaveKey ~= saveKey then
        local bank = self.slotBankCache[saveKey]
        if not bank then
            local slots, path, migrated = self:_loadRayLedger(saveKey, hostId, legacyKey)
            bank = { hostId = hostId, slots = slots, path = path, signature = nil, initialized = false, dirty = false }
            self.slotBankCache[saveKey] = bank
            if migrated then self.log(1, "[WeaponInventoryProbe] slot-bank migration pending save commit key=" .. tostring(saveKey)) end
        else
            if bank.hostId and bank.hostId ~= hostId then
                self.log(1, "[WeaponInventoryProbe] slot-bank host mismatch key=" .. tostring(saveKey)
                    .. " expected=" .. tostring(bank.hostId) .. " got=" .. tostring(hostId))
                return false
            end
            bank.hostId = bank.hostId or hostId
            self.log(1, "[WeaponInventoryProbe] using in-session working slot bank key=" .. tostring(saveKey))
        end
        self.slotBankSlots, self.slotBankPath = bank.slots, bank.path
        self.slotBankSaveKey, self.slotBankSignature, self.slotBankInitialized = saveKey, bank.signature, bank.initialized
    elseif not saveKey then
        self.slotBankSlots, self.slotBankSignature, self.slotBankInitialized = {}, nil, false
    end
    local profile = HOST_PROFILES[host.id]
    local retainedKey = tostring(vehicleKey) .. ":" .. desired
    local actor = valid(world) and worldKey and self:_find_retained_host(profile, retainedKey, worldKey) or nil
    if valid(actor) then
        self.log(1, "[WeaponInventoryProbe] retained slot-bank host reused host=" .. hostId .. " slot=" .. desired
            .. " address=" .. tostring(object_address_hex(actor)) .. " vehicleKey=" .. tostring(vehicleKey))
    else
        local hostClass = self.preloadedHostClasses[host.id]
        if not valid(hostClass) then
            self.preloadedHostClasses[host.id] = nil
            hostClass = self:preloadHostClass(host.id)
        end
        if valid(world) and valid(hostClass) then
            local spawnOk, spawnedOrError = pcall(function()
                return world:SpawnActor(hostClass, carrier:K2_GetActorLocation(), carrier:K2_GetActorRotation())
            end)
            if spawnOk and valid(spawnedOrError) then actor = spawnedOrError
            else self.log(1, "[WeaponInventoryProbe] slot-bank SpawnActor failed host=" .. hostId .. ": " .. tostring(spawnedOrError)) end
        else
            self.log(1, "[WeaponInventoryProbe] cannot spawn slot-bank host=" .. hostId .. ": worldValid=" .. tostring(valid(world))
                .. ", classValid=" .. tostring(valid(hostClass)))
        end
    end
    if not valid(actor) then return false end
    local actorHex = object_address_hex(actor)
    if not actorHex then self.log(1, "[WeaponInventoryProbe] slot-bank host address unavailable host=" .. hostId); return false end
    local inventoryOk, hostInventory = pcall(function() return actor.Inventory end)
    if not inventoryOk or not self:_configureRaySlotInventory(hostInventory, hostId) then return false end
    self.activeInventoryHostActor, self.activeSlotKey, self.slotBankHostId = actor, desired, hostId
    self.activePilotActor, self.activePilotAddress = carrier, carrierAddress
    self.activeVehicleStorageId, self.activeSaveCommunicationAddress = vehicleKey, saveCommunicationHex
    self.retainedHosts[retainedKey] = { world = worldKey, actor = actorHex, slotKey = desired }
    pcall(function()
        local targetInteraction = actor and actor.InventoryInteraction
        if valid(targetInteraction) then targetInteraction.InventoryOwner = carrier end
    end)
    pcall(function() hostInventory:RemoveAll() end)
    local spec = self.slotBankSlots and self.slotBankSlots[desired] or nil
    if spec and not self:_isRecognizedSlotItem(spec.type) then
        -- The Provider mapping is declared by the projectile mod itself. If
        -- that mod was uninstalled, its saved item can no longer create a
        -- weapon instance and must not permanently block the dedicated slot.
        self:_discardRaySlotItem(desired, spec, "no_registered_module_mapping")
        spec = nil
    end
    if spec then
        self.slotExpected, self.slotSnapshotRetries = copy_slot_item(spec), 0
        self.log(1, "[WeaponInventoryProbe] restoring slot=" .. desired .. " item="
            .. tostring(spec.type) .. "x" .. tostring(spec.count))
        self:_restore(hostInventory, { spec })
    end
    local command = string.format("__TWF_Internal_WeaponHostEnsure %x %s %s", carrierAddress, actorHex, saveCommunicationHex)
    local ok, err = pcall(function() kismet:ExecuteConsoleCommand(playerController, command, playerController) end)
    if not ok then self.log(1, "[WeaponInventoryProbe] slot-bank native request failed host=" .. hostId .. ": " .. tostring(err)); return false end
    local key = tostring(host.id) .. ":" .. string.format("%x", carrierAddress) .. ":" .. desired
    self.attempted[key] = true
    self:_syncLedgerAndNotify()
    self.log(1, "[WeaponInventoryProbe] native host ensure requested for " .. tostring(host.id)
        .. " slot=" .. desired .. " pilot=" .. string.format("%x", carrierAddress)
        .. " vehicleKey=" .. tostring(vehicleKey) .. " shape=1x1")
    return true
end

function WeaponInventoryProbe:ensureNativeHost(session, host, playerController)
    if type(session) ~= "table" or type(host) ~= "table" or host.active ~= true then return false end
    local profile = HOST_PROFILES[host.id]
    if not profile then return false end
    local chassis = host.chassis
    if not valid(chassis) or not valid(playerController) then return false end
    local carrier = session.tadpole
    if not valid(carrier) then return false end
    local carrierAddressOk, carrierAddress = pcall(function() return carrier:GetAddress() end)
    carrierAddress = carrierAddressOk and tonumber(carrierAddress) or nil
    if not carrierAddress then return false end
    if slot_keys_for_host(host.id) then
        return self:_ensureRaySlotHost(session, host, playerController, carrier, carrierAddress)
    end
    if self.activePilotAddress and self.activePilotAddress ~= carrierAddress then self:onPilotEnded() end
    local key = tostring(host.id) .. ":" .. string.format("%x", carrierAddress)
    local saveCommunication = self:_saveCommunicationFor(playerController)
    local saveCommunicationHex = object_address_hex(saveCommunication) or "0"
    if self.attempted[key] then
        if self.activeSaveCommunicationAddress == saveCommunicationHex then
            self:_syncLedgerAndNotify()
            return true
        end
        -- PlayerController replacement changes SaveCommunication. Re-send the
        -- idempotent ensure command so C++ moves OnAnySaveStarted to the new
        -- component instead of retaining the old delegate target.
        self.attempted[key] = nil
    end
    local kismet = self:kismetObject()
    if not kismet then return false end
    self.lastPlayerController = playerController
    local worldOk, world = pcall(function() return carrier:GetWorld() end)
    if not worldOk then world = nil end
    local worldKey = valid(world) and object_address_hex(world) or nil
    local storageId = vehicleStorageId(carrier, carrierAddress)
    local actor = valid(world) and worldKey and self:_find_retained_host(profile, storageId, worldKey) or nil
    local reused = valid(actor)
    if reused then
        self.log(1, "[WeaponInventoryProbe] retained " .. profile.id .. " host reused address=" .. tostring(object_address_hex(actor))
            .. " vehicleKey=" .. tostring(storageId))
    else
        local hostClass = self.preloadedHostClasses[host.id]
        local hostAssetValid = valid(hostClass)
        if not hostAssetValid then
            -- This callback already runs on the GameThread, so a direct retry is safe.
            self.preloadedHostClasses[host.id] = nil
            hostClass = self:preloadHostClass(host.id)
            hostAssetValid = valid(hostClass)
        end
        if valid(world) and hostAssetValid then
            local spawnOk, spawnedOrError = pcall(function()
                return world:SpawnActor(hostClass, carrier:K2_GetActorLocation(), carrier:K2_GetActorRotation())
            end)
            if spawnOk and valid(spawnedOrError) then
                actor = spawnedOrError
                self.log(1, "[WeaponInventoryProbe] " .. profile.id .. " host actor spawned once for world address="
                    .. tostring(object_address_hex(actor)))
            else
                self.log(1, "[WeaponInventoryProbe] world:SpawnActor failed: " .. tostring(spawnedOrError))
            end
        else
            self.log(1, "[WeaponInventoryProbe] cannot spawn host: worldValid=" .. tostring(valid(world))
                .. ", classValid=" .. tostring(hostAssetValid))
        end
    end
    if not valid(actor) then return false end
    local actorHex = object_address_hex(actor)
    if not actorHex then self.log(1, "[WeaponInventoryProbe] retained host address unavailable"); return false end
    local inventoryOk, hostInventory = pcall(function() return actor.Inventory end)
    local maxOk, maxItems = pcall(function() return tonumber(hostInventory.MaxItems) end)
    local columnsOk, columns = pcall(function() return tonumber(hostInventory.Columns) end)
    if not inventoryOk or not valid(hostInventory) or not maxOk or not columnsOk
        or maxItems ~= profile.maxItems or columns ~= profile.columns then
        self.log(1, "[WeaponInventoryProbe] host profile mismatch for " .. profile.id .. ": expected "
            .. tostring(profile.maxItems) .. "x" .. tostring(profile.columns) .. ", got "
            .. tostring(maxItems) .. "x" .. tostring(columns))
        return false
    end
    self.activeInventoryHostActor = actor
    self.activePilotActor, self.activePilotAddress = carrier, carrierAddress
    self.activeVehicleStorageId = storageId
    self.activeSaveCommunicationAddress = saveCommunicationHex
    self.retainedHosts[storageId] = { world = worldKey, actor = actorHex }
    -- Restore from the durable ledger whenever a pilot binds to the retained
    -- component (its temporary native contents were cleared on the last exit).
    self.ledgerSaveId, self.restoredSaveId = nil, nil
    self.ledgerSignature, self.ledger, self.ledgerPath = nil, nil, nil
    self.expectedItemTotal, self.snapshotRetries = nil, 0
    self.ledgerCheckScheduled = false
    self.currentItems, self.currentItemsSignature = {}, ""
    pcall(function()
        local targetInteraction = actor and actor.InventoryInteraction
        if valid(targetInteraction) then targetInteraction.InventoryOwner = carrier end
    end)
    local command = string.format("__TWF_Internal_WeaponHostEnsure %x %s %s", carrierAddress, actorHex, saveCommunicationHex)
    local ok, err = pcall(function() kismet:ExecuteConsoleCommand(playerController, command, playerController) end)
    if not ok then self.log(1, "[WeaponInventoryProbe] native request failed: " .. tostring(err)); return false end
    self.attempted[key] = true
    self:_syncLedgerAndNotify()
    self.log(1, "[WeaponInventoryProbe] native host ensure requested for " .. tostring(host.id)
        .. " pilot=" .. string.format("%x", carrierAddress) .. " vehicleKey=" .. tostring(self.activeVehicleStorageId))
    return true
end

return WeaponInventoryProbe
