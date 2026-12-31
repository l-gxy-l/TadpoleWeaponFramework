-- Persistent weapon-inventory ledger repository and snapshots.
-- Owns schema-2 ordered recovery records, schema-3 per-slot banks, migration,
-- atomic-ish temp-file writes, and working-bank publication. Host lifecycle
-- and native UI stay in weapon_inventory_probe.lua.
local Support = require("framework.support")
local Topology = require("framework.runtime.weapon_inventory_topology")
local slot_keys_for_host = Topology.slotKeysForHost
local LEDGER_DIR = "./ue4ss/Mods/SN2ModSettingsRemade/saved/"
local LEDGER_SCHEMA = 2
local LEDGER_SCHEMA_SLOT_BANK = 3

local methods = {}
local function valid(object)
    if not object then return false end
    local ok, value = pcall(function() return object:IsValid() end)
    return ok and value == true
end
local function currentSaveId()
    local ok, value = pcall(function() return ModRef:GetSharedVariable("SN2ModSettingsRemade/__save") end)
    value = ok and tostring(value or "") or ""
    if value == "" or value:lower() == "unsaved" then return nil end
    return value:gsub("[^%w_-]", "_")
end

local function vehicleStorageId(carrier, runtimeAddress)
    local statics = StaticFindObject("/Script/UWEActorUID.Default__UWEActorUIDStatics")
    if valid(statics) then
        local ok, uid = pcall(function() return statics:GetActorUID(carrier) end)
        local guid = ok and uid and uid.InternalId
        if guid then
            local fieldsOk, value = pcall(function()
                return string.format("%08x%08x%08x%08x", guid.A, guid.B, guid.C, guid.D)
            end)
            if fieldsOk and type(value) == "string" and value ~= "00000000000000000000000000000000" then return "uid_" .. value end
        end
    end
    return "runtime_" .. string.format("%x", runtimeAddress)
end

function methods:_ledgerPath(saveId)
    return LEDGER_DIR .. "TadpoleWeaponFramework_native_inventory_" .. saveId .. ".lua"
end

function methods:_loadLedger(saveId)
    local path = self:_ledgerPath(saveId)
    local f = io.open(path, "r") or io.open(path:gsub("^%./", ""), "r")
    if not f then return { schema = LEDGER_SCHEMA, items = {} }, path end
    local text = f:read("*a"); f:close()
    local fn = load(text, "@" .. path, "t", {})
    local ok, value = pcall(fn or function() return nil end)
    if ok and type(value) == "table" and value.schema == LEDGER_SCHEMA and type(value.items) == "table" then return value, path end
    if ok and type(value) == "table" and value.schema == 1 then
        -- v1 persisted only the auto-seeded test type and counted every item as
        -- that type. It cannot be migrated faithfully; discard the polluted
        -- experimental inventory so it cannot restore phantom armor modules.
        self.log(1, "[WeaponInventoryProbe] discarded polluted schema-1 ledger key=" .. tostring(saveId))
    end
    return { schema = LEDGER_SCHEMA, items = {} }, path
end

function methods:_writeLedger(saveId, items)
    local path = self:_ledgerPath(saveId)
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then self.log(1, "[WeaponInventoryProbe] cannot write ledger: " .. path); return false end
    f:write(string.format("-- Native weapon-inventory recovery ledger (schema %d).\nreturn {\n    schema = %d,\n    items = {\n", LEDGER_SCHEMA, LEDGER_SCHEMA))
    for _, item in ipairs(items) do
        if type(item.type) == "string" and type(item.count) == "number" then
            f:write(string.format("        { type = %q, count = %d },\n", item.type, item.count))
        end
    end
    f:write("    },\n}\n"); f:close(); os.remove(path)
    return os.rename(tmp, path) == true
end

local function itemTypePath(item)
    local itemType = item and item.ItemType
    if not valid(itemType) then return nil end
    local ok, path = pcall(function() return itemType:GetPathName() end)
    if ok then
        local content_path = Support.extractContentObjectPath(path)
        if content_path then return content_path end
    end
    local okFull, full = pcall(function() return getFullName(itemType) end)
    if not okFull then okFull, full = pcall(function() return itemType:GetFullName() end) end
    if okFull then return Support.extractContentObjectPath(full) end
    return nil
end

function methods:_snapshot(inventory)
    local observedOk, observedItems = pcall(function() return inventory:GetItems() end)
    if not observedOk then return nil, "GetItems failed: " .. tostring(observedItems) end
    local counts, observedTotal, order = {}, 0, {}
    local function visit(raw)
        local item = raw
        -- This UE4SS gives UFunction arrays as LocalUnrealParam wrappers in
        -- some call paths. EclipseKeys uses the same unwrap before reading
        -- FUWEInventoryItem.ItemType and .Count.
        if type(item) == "userdata" and item.get and not item.ItemType then
            local wrapped = item
            pcall(function() item = wrapped:get() end)
        end
        local path = itemTypePath(item)
        if not path then return end
        local count = 1
        pcall(function() count = math.max(1, math.floor(tonumber(item.Count) or 1)) end)
        if counts[path] == nil then order[#order + 1] = path end
        counts[path] = (counts[path] or 0) + count
        observedTotal = observedTotal + count
    end
    if type(observedItems) == "table" then
        for _, item in ipairs(observedItems) do visit(item) end
    elseif observedItems ~= nil then
        local eachOk, eachError = pcall(function()
            observedItems:ForEach(function(_, item) visit(item) end)
        end)
        if not eachOk then return nil, "GetItems enumeration failed: " .. tostring(eachError) end
    else
        return nil, "GetItems returned nil"
    end
    local nativeOk, nativeTotal = pcall(function() return tonumber(inventory:NumItems()) end)
    nativeTotal = nativeOk and nativeTotal or nil
    if nativeTotal and nativeTotal ~= observedTotal then
        return nil, string.format("GetItems incomplete observed=%d native=%d", observedTotal, nativeTotal)
    end
    local out = {}
    -- Keep first-occurrence order from the native item array. The UWE
    -- inventory is a compact ordered list (no persistent x/y cell fields), so
    -- this relative order is the only position information available for
    -- save/restore. Sorting ItemType paths here made restored modules jump to
    -- the front of the row.
    for _, path in ipairs(order) do
        out[#out + 1] = { type = path, count = counts[path] }
    end
    return out
end

function methods:_restore(inventory, items)
    for _, item in ipairs(items or {}) do
        local loaded, itemType = pcall(LoadAsset, item.type)
        if not loaded or not valid(itemType) then
            self.log(1, "[WeaponInventoryProbe] restore item type unavailable: " .. tostring(item.type))
        else
            local ok, result = pcall(function() return inventory:AddItemTypeToInventory(itemType, tonumber(item.count) or 1) end)
            self.log(1, "[WeaponInventoryProbe] restored ledger item " .. tostring(item.type) .. " x" .. tostring(item.count) .. " result=" .. tostring(result))
        end
    end
end

local function copy_slot_item(item)
    if type(item) ~= "table" or type(item.type) ~= "string" then return nil end
    local count = math.floor(tonumber(item.count) or 0)
    if count < 1 then return nil end
    return { type = item.type, count = count }
end

local function same_slot_item(a, b)
    if a == nil or b == nil then return a == b end
    return a.type == b.type and a.count == b.count
end

-- A Tadpole keeps the same native Actor UID when its fitted chassis changes.
-- Its weapon inventories belong to that chassis, so the working cache and the
-- committed ledger must include the topology/host id as well as the vehicle.
local function slot_bank_cache_key(saveId, vehicleKey, hostId)
    return tostring(saveId) .. "_" .. tostring(vehicleKey) .. "_" .. tostring(hostId)
end

function methods:_loadRayLedger(saveKey, hostId, legacyKey)
    local keys = slot_keys_for_host(hostId) or {}
    local path = self:_ledgerPath(saveKey)
    local f = io.open(path, "r") or io.open(path:gsub("^%./", ""), "r")
    local legacyPath = nil
    -- probe.18..22 stored all chassis in one schema-3 file. Schema-3 slot
    -- keys are self-describing, so each host can migrate only its own slots to
    -- its new host-specific file without touching or duplicating the others.
    if not f and type(legacyKey) == "string" and legacyKey ~= saveKey then
        legacyPath = self:_ledgerPath(legacyKey)
        f = io.open(legacyPath, "r") or io.open(legacyPath:gsub("^%./", ""), "r")
    end
    if not f then return {}, path, false end
    local text = f:read("*a"); f:close()
    local fn = load(text, "@" .. path, "t", {})
    local ok, value = pcall(fn or function() return nil end)
    if ok and type(value) == "table" and value.schema == LEDGER_SCHEMA_SLOT_BANK and type(value.slots) == "table" then
        local slots = {}
        for _, key in ipairs(keys) do
            local item = copy_slot_item(value.slots[key])
            if item then slots[key] = item end
        end
        self.log(1, "[WeaponInventoryProbe] slot-bank ledger loaded host=" .. tostring(hostId)
            .. " key=" .. tostring(saveKey) .. (legacyPath and (" migratedFromLegacy=" .. tostring(legacyKey)) or ""))
        return slots, path, legacyPath ~= nil
    end
    if ok and type(value) == "table" and value.schema == LEDGER_SCHEMA and type(value.items) == "table" then
        -- Migrate an old ordered-list ledger by placing each saved stack into
        -- the next stable physical slot for this host topology.
        local slots = {}
        for index, raw in ipairs(value.items) do
            local key = keys[index]
            local item = copy_slot_item(raw)
            if key and item then slots[key] = item end
        end
        self.log(1, "[WeaponInventoryProbe] migrated schema-2 ordered inventory to slot inventories host="
            .. tostring(hostId) .. " key=" .. tostring(saveKey))
        return slots, path, true
    end
    if ok and type(value) == "table" and value.schema == 1 then
        self.log(1, "[WeaponInventoryProbe] discarded polluted schema-1 ledger key=" .. tostring(saveKey))
    end
    return {}, path, false
end

function methods:_writeRayLedger(saveKey, slots, hostId)
    local keys = slot_keys_for_host(hostId) or {}
    local path = self:_ledgerPath(saveKey)
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then self.log(1, "[WeaponInventoryProbe] cannot write slot-bank ledger: " .. path); return false end
    f:write(string.format("-- Native weapon-inventory slot bank (schema %d).\nreturn {\n    schema = %d,\n    slots = {\n",
        LEDGER_SCHEMA_SLOT_BANK, LEDGER_SCHEMA_SLOT_BANK))
    for _, key in ipairs(keys) do
        local item = slots[key]
        if item then
            f:write(string.format("        [%q] = { type = %q, count = %d },\n", key, item.type, item.count))
        end
    end
    f:write("    },\n}\n"); f:close(); os.remove(path)
    return os.rename(tmp, path) == true
end

function methods:_publishRaySlotItems(slots, hostId)
    local keys = slot_keys_for_host(hostId or self.slotBankHostId) or {}
    local flat, bySlot, parts = {}, {}, {}
    for _, key in ipairs(keys) do
        local item = slots[key]
        if item then
            local copy = { type = item.type, count = item.count }
            bySlot[key], flat[#flat + 1] = copy, copy
            parts[#parts + 1] = key .. "=" .. item.type .. "x" .. tostring(item.count)
        end
    end
    local signature = tostring(hostId or self.slotBankHostId or "slot_bank") .. "|" .. table.concat(parts, "|")
    local changed = signature ~= self.currentItemsSignature
    self.slotItems = bySlot
    if changed then self.currentItems, self.currentItemsSignature = flat, signature end
    return changed, signature, flat
end

function methods:_syncRaySlotLedger()
    local actor, slotKey = self.activeInventoryHostActor, self.activeSlotKey
    if not valid(actor) or type(slotKey) ~= "string" then return false end
    local saveId = currentSaveId()
    if not saveId then return false end
    local saveKey = saveId and slot_bank_cache_key(saveId, self.activeVehicleStorageId or "unbound", self.slotBankHostId)
    if self.slotBankSaveKey ~= saveKey or type(self.slotBankSlots) ~= "table" then
        self.log(1, "[WeaponInventoryProbe] slot-bank sync refused before ledger load key=" .. tostring(saveKey))
        return false
    end
    local inventory = actor.Inventory
    if not valid(inventory) then return false end
    local items, err = self:_snapshot(inventory)
    if not items then
        self.log(1, "[WeaponInventoryProbe] slot snapshot failed slot=" .. slotKey .. ": " .. tostring(err))
        if (self.slotSnapshotRetries or 0) < 8 then
            self.slotSnapshotRetries = (self.slotSnapshotRetries or 0) + 1
            self:_scheduleLedgerCheck(250)
        end
        return false
    end
    if #items > 1 then
        self.log(1, "[WeaponInventoryProbe] slot inventory exceeded 1x1 contract slot=" .. slotKey .. " stacks=" .. tostring(#items))
        return false
    end
    local observed = items[1] and copy_slot_item(items[1]) or nil
    if observed and not self:_isRecognizedSlotItem(observed.type) then
        -- Dedicated weapon inventories accept only registered projectile-module
        -- items. Clear stale modules left by an uninstalled mod, or an invalid
        -- item dropped into the 1x1 slot, and forget it in the working bank so
        -- it cannot block this slot or be restored again.
        local removeOk, removeError = pcall(function() inventory:RemoveAll() end)
        if not removeOk then
            self.log(1, "[WeaponInventoryProbe] unable to clear unrecognized slot item slot=" .. tostring(slotKey)
                .. " item=" .. tostring(observed.type) .. ": " .. tostring(removeError))
            if (self.slotSnapshotRetries or 0) < 8 then
                self.slotSnapshotRetries = (self.slotSnapshotRetries or 0) + 1
                self:_scheduleLedgerCheck(250)
            end
            return false
        end
        local remaining, verifyError = self:_snapshot(inventory)
        if not remaining or #remaining ~= 0 then
            self.log(1, "[WeaponInventoryProbe] unrecognized slot item remains slot=" .. tostring(slotKey)
                .. (verifyError and (": " .. tostring(verifyError)) or ""))
            if (self.slotSnapshotRetries or 0) < 8 then
                self.slotSnapshotRetries = (self.slotSnapshotRetries or 0) + 1
                self:_scheduleLedgerCheck(250)
            end
            return false
        end
        self:_discardRaySlotItem(slotKey, observed, "no_registered_module_mapping")
        observed = nil
    end
    if self.slotExpected then
        local matched = observed and observed.type == self.slotExpected.type and observed.count == self.slotExpected.count
        if not matched then
            if (self.slotSnapshotRetries or 0) < 8 then
                self.slotSnapshotRetries = (self.slotSnapshotRetries or 0) + 1
                self.log(1, "[WeaponInventoryProbe] waiting for slot item materialization slot=" .. slotKey
                    .. " retry=" .. tostring(self.slotSnapshotRetries))
                self:_scheduleLedgerCheck(250)
            end
            return false
        end
        self.slotExpected, self.slotSnapshotRetries = nil, 0
    end
    local slots = self.slotBankSlots
    local slotChanged = not same_slot_item(slots[slotKey], observed)
    if slotChanged then
        if observed then slots[slotKey] = { type = observed.type, count = observed.count } else slots[slotKey] = nil end
    end
    local publishedChanged, signature = self:_publishRaySlotItems(slots)
    if signature ~= self.slotBankSignature or not self.slotBankInitialized then
        local workingChanged = signature ~= self.slotBankSignature
        self.slotBankSignature, self.slotBankInitialized = signature, true
        local bank = self.slotBankCache[saveKey]
        if bank then
            bank.signature, bank.initialized = signature, true
            if workingChanged then bank.dirty = true end
        end
        local units = observed and observed.count or 0
        self.log(1, "[WeaponInventoryProbe] native inventory changed slot=" .. slotKey .. " types=" .. tostring(observed and 1 or 0)
            .. " units=" .. tostring(units) .. " workingOnly=true ledgerWritten=false"
            .. (observed and (" item=" .. observed.type .. "x" .. tostring(observed.count)) or ""))
    end
    return publishedChanged
end

function methods:_commitDirtyRayBanks(reason)
    for saveKey, bank in pairs(self.slotBankCache or {}) do
        if type(bank) == "table" and bank.dirty == true and type(bank.slots) == "table" then
            local written = self:_writeRayLedger(saveKey, bank.slots, bank.hostId)
            if written then bank.dirty = false end
            self.log(1, "[WeaponInventoryProbe] dirty slot-bank committed reason=" .. tostring(reason or "explicit")
                .. " key=" .. tostring(saveKey) .. " written=" .. tostring(written))
        end
    end
end

function methods:_syncLedger()
    if self.activeSlotKey then return self:_syncRaySlotLedger() end
    local actor = self.activeInventoryHostActor
    if not valid(actor) then return false end
    local saveId = currentSaveId()
    if not saveId then return false end
    local ledgerSaveId = saveId .. "_" .. tostring(self.activeVehicleStorageId or "unbound")
    local inventory = actor.Inventory
    if not valid(inventory) then return false end
    if self.ledgerSaveId ~= ledgerSaveId then
        self.ledgerSaveId = ledgerSaveId
        self.ledger, self.ledgerPath = self:_loadLedger(ledgerSaveId)
        self.restoredSaveId = nil
        self.ledgerSignature = nil
        self.log(1, "[WeaponInventoryProbe] ledger loaded key=" .. ledgerSaveId .. " items=" .. tostring(#self.ledger.items))
    end
    if self.restoredSaveId ~= saveId then
        self:_restore(inventory, self.ledger.items)
        local expected = 0
        for _, item in ipairs(self.ledger.items) do expected = expected + (tonumber(item.count) or 0) end
        self.restoredSaveId = saveId
        self.expectedItemTotal = expected > 0 and expected or nil
        self.snapshotRetries = 0
        if self.expectedItemTotal then self:_scheduleLedgerCheck(250) end
    end
    local items, err = self:_snapshot(inventory)
    if not items then
        self.log(1, "[WeaponInventoryProbe] native snapshot failed: " .. tostring(err))
        if (self.snapshotRetries or 0) < 8 then
            self.snapshotRetries = (self.snapshotRetries or 0) + 1
            self:_scheduleLedgerCheck(250)
        end
        return false
    end
    local parts = {}
    for _, item in ipairs(items) do parts[#parts + 1] = item.type .. "x" .. tostring(item.count) end
    local signature = table.concat(parts, "|")
    local observed = 0
    for _, item in ipairs(items) do observed = observed + (tonumber(item.count) or 0) end
    if self.expectedItemTotal and observed ~= self.expectedItemTotal then
        if (self.snapshotRetries or 0) < 8 then
            self.snapshotRetries = (self.snapshotRetries or 0) + 1
            self.log(1, "[WeaponInventoryProbe] waiting for native inventory materialization observed=" .. tostring(observed)
                .. " expected=" .. tostring(self.expectedItemTotal) .. " retry=" .. tostring(self.snapshotRetries))
            self:_scheduleLedgerCheck(250)
        end
        -- A newly restored host can briefly report zero before native items
        -- materialise. Never let that transient view erase the durable ledger.
        return false
    end
    local itemsChanged = signature ~= self.currentItemsSignature
    if itemsChanged then
        self.currentItems, self.currentItemsSignature = items, signature
    end
    if signature ~= self.ledgerSignature then
        self.ledgerSignature, self.ledger = signature, { schema = LEDGER_SCHEMA, items = items }
        local written = self:_writeLedger(ledgerSaveId, items)
        self.log(1, "[WeaponInventoryProbe] native inventory changed types=" .. tostring(#items)
            .. " units=" .. tostring(observed) .. " ledgerWritten=" .. tostring(written)
            .. (signature ~= "" and (" items=" .. signature) or ""))
    end
    if self.expectedItemTotal and observed == self.expectedItemTotal then
        self.expectedItemTotal, self.snapshotRetries = nil, 0
    end
    return itemsChanged
end

return {
    methods = methods,
    currentSaveId = currentSaveId,
    vehicleStorageId = vehicleStorageId,
    copySlotItem = copy_slot_item,
    sameSlotItem = same_slot_item,
    slotBankCacheKey = slot_bank_cache_key,
}
