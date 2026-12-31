package.path = package.path
    .. ";TadpoleWeaponFramework/Scripts/?.lua"
    .. ";TadpoleWeaponFramework/?.lua"

-- Four independent native 1x1 inventories: slot identity must never depend on
-- aggregate counts or item order. This pure-Lua harness supplies the native
-- component surface used by WeaponInventoryProbe and records every console
-- bind/release request without launching the game.
local Probe = require("framework.runtime.weapon_inventory_probe")

local BATTERY = "/Game/Data/ItemType/DA_PowerCellV2_ItemType.DA_PowerCellV2_ItemType"
local FEEDBACK = "/Game/Data/ItemType/Tools/DA_SonicResonatorV2_ItemType.DA_SonicResonatorV2_ItemType"
local tmpPrefix = "tests/_twf_slot_bank_"
for _, suffix in ipairs({ "A.lua", "A.lua.tmp", "B.lua", "B.lua.tmp", "MIG.lua" }) do os.remove(tmpPrefix .. suffix) end

local nextAddress = 0x5000
local function object(fields)
    nextAddress = nextAddress + 0x10
    local address = nextAddress
    local value = fields or {}
    value.IsValid = function() return true end
    value.GetAddress = function() return address end
    return value
end

local itemTypes = {}
local function itemType(path)
    if not itemTypes[path] then itemTypes[path] = object({ GetPathName = function() return path end }) end
    return itemTypes[path]
end
function LoadAsset(path) return itemType(path) end

local commands, spawned, allActors = {}, {}, {}
local function inventory()
    local inv = object({ MaxItems = 4, Columns = 4, entry = nil })
    function inv:SetMaxItems(value) self.MaxItems = math.max(1, math.floor(value)) end
    function inv:AddItemTypeToInventory(kind, count)
        if self.entry then return false end
        self.entry = { ItemType = kind, Count = count }
        return true
    end
    function inv:GetItems() return self.entry and { self.entry } or {} end
    function inv:NumItems() return self.entry and self.entry.Count or 0 end
    function inv:RemoveAll() self.entry = nil end
    return inv
end

local world = object()
function world:SpawnActor(class, location, rotation)
    local inv, interaction = inventory(), object({ InventoryOwner = nil })
    local actor = object({ Inventory = inv, InventoryInteraction = interaction, worldIndex = #allActors + 1 })
    spawned[#spawned + 1] = actor
    allActors[#allActors + 1] = actor
    return actor
end
function FindAllOf(_className) return allActors end
function StaticFindObject(_path) return nil end

local carrier = object({
    GetWorld = function() return world end,
    K2_GetActorLocation = function() return { X = 0, Y = 0, Z = 0 } end,
    K2_GetActorRotation = function() return { Pitch = 0, Yaw = 0, Roll = 0 } end,
})
local saveCommunication = object()
local pc = object({ SaveCommunication = saveCommunication })
local shared = { ["SN2ModSettingsRemade/__save"] = "SLOT_TEST_SAVE" }
ModRef = { GetSharedVariable = function(_, key) return shared[key] end,
    SetSharedVariable = function(_, key, value) shared[key] = value end }

local function newProbe(prefix, logs, options)
    local p = Probe.new(function(_, message) logs[#logs + 1] = message end, options)
    p.kismet = object({ ExecuteConsoleCommand = function(_, _pc, command)
        commands[#commands + 1] = command
        return true
    end })
    p.preloadedHostClasses.scout_ray = object()
    p._ledgerPath = function() return prefix end
    p._scheduleLedgerCheck = function(self) self.ledgerCheckScheduled = false end
    return p
end

local logs, notifications,snapshots = {},0,{}
local probe = newProbe(tmpPrefix .. "A.lua", logs)
probe.onInventoryChanged = function()
    notifications = notifications + 1
    snapshots[#snapshots + 1] = probe:slotItemSnapshot()
end
local session = { tadpole = carrier }
local host = { id = "scout_ray", active = true, chassis = carrier }

assert(probe:ensureNativeHost(session, host, pc), "first Ray slot should bind")
assert(#spawned == 1 and probe.activeSlotKey == "scout_ray:right:inner")
local rightInnerActor = spawned[1]
assert(rightInnerActor.Inventory.MaxItems == 1 and rightInnerActor.Inventory.Columns == 1,
    "Ray host instance must be narrowed from cooked 4x1 to native 1x1")
assert(rightInnerActor.InventoryInteraction.InventoryOwner == carrier)

-- Battery stored in right inner must remain right inner.
assert(rightInnerActor.Inventory:AddItemTypeToInventory(itemType(BATTERY),1))
probe:_syncLedgerAndNotify()
assert(probe:slotItemSnapshot()["scout_ray:right:inner"].type == BATTERY)
local presented = assert(probe:itemPresentation(BATTERY))
assert(presented.object == itemType(BATTERY) and presented.label == "PowerCellV2",
    "management slot icon presentation must resolve the native item type and fallback label")
local notificationAfterBattery = notifications

-- Selecting row 2 retires right inner to the ledger and binds a distinct actor.
assert(probe:selectNativeSlot("2"))
assert(probe:ensureNativeHost(session, host, pc), "second Ray slot should bind")
assert(probe.activeSlotKey == "scout_ray:right:outer" and #spawned == 2,
    "switching slots must use a separate native host actor")
assert(rightInnerActor.Inventory.entry == nil, "inactive slot native contents are cleared, not moved")
local rightOuterActor = spawned[2]
assert(rightOuterActor.Inventory.MaxItems == 1 and rightOuterActor.Inventory.Columns == 1)
assert(probe:slotItemSnapshot()["scout_ray:right:inner"].type == BATTERY,
    "battery stays assigned to right inner")
assert(probe:slotItemSnapshot()["scout_ray:right:outer"] == nil)

-- Feedback is stored in row 2 independently; both assignments now coexist.
assert(rightOuterActor.Inventory:AddItemTypeToInventory(itemType(FEEDBACK),1))
probe:_syncLedgerAndNotify()
assert(notifications > notificationAfterBattery, "slot add must notify Loadout immediately")
local both = probe:slotItemSnapshot()
assert(both["scout_ray:right:inner"].type == BATTERY and both["scout_ray:right:outer"].type == FEEDBACK)
-- Drag/drop is working state only. The native save-start event (manual or
-- autosave) is the commit point for the external durable ledger.
assert(probe:_onSaveStarted() == true)
assert(table.concat(logs,"\n"):find("slot-bank committed",1,true), "save-start must commit the current four-slot snapshot")

-- Returning to row 1 reuses its exact retained actor and restores only that slot.
assert(probe:selectNativeSlot("right.inner"))
assert(probe:ensureNativeHost(session, host, pc))
assert(#spawned == 2, "right-inner host must be reused, not spawned again: " .. table.concat(logs, "\n"))
assert(probe.activeInventoryHostActor == rightInnerActor)
assert(rightInnerActor.Inventory.entry and rightInnerActor.Inventory.entry.ItemType:GetPathName() == BATTERY)
assert(rightOuterActor.Inventory.entry == nil)
assert(probe:slotItemSnapshot()["scout_ray:right:outer"].type == FEEDBACK)

-- Clearing row 1 must not disturb row 2.
rightInnerActor.Inventory:RemoveAll()
probe:_syncLedgerAndNotify()
local afterRemove = probe:slotItemSnapshot()
assert(afterRemove["scout_ray:right:inner"] == nil)
assert(afterRemove["scout_ray:right:outer"].type == FEEDBACK,
    "removing the active slot item must not move another slot's module")

-- Removal after the save is working-only. Exiting and re-entering in the same
-- process uses the in-memory working bank and keeps the unsaved removal.
probe:onPilotEnded()
assert(rightInnerActor.Inventory.entry == nil)
assert(probe:selectNativeSlot("left.outer"))
assert(probe:ensureNativeHost(session, host, pc))
local sameSession = probe:slotItemSnapshot()
assert(sameSession["scout_ray:right:inner"] == nil and sameSession["scout_ray:right:outer"].type == FEEDBACK,
    "same-process re-entry must retain working state even when the removal was not saved")
probe:onPilotEnded()

-- A new process has no working cache and reads only the committed save-time
-- snapshot. The post-save removal is therefore discarded as requested by the
-- game's no-save exit path.
local logs2, notifications2 = {},0
local probe2 = newProbe(tmpPrefix .. "A.lua", logs2)
probe2.onInventoryChanged = function() notifications2 = notifications2 + 1 end
probe2:selectNativeSlot("right.inner")
assert(probe2:ensureNativeHost(session, host, pc))
local restored = probe2:slotItemSnapshot()
assert(restored["scout_ray:right:inner"].type == BATTERY and restored["scout_ray:right:outer"].type == FEEDBACK,
    "fresh process must restore the save-time snapshot, not later unsaved working edits")
assert(probe2.activeInventoryHostActor.Inventory.entry.ItemType:GetPathName() == BATTERY,
    "committed right-inner battery must materialize on the next process")
assert(notifications2 >= 1)

-- A later native save event while on foot must still commit the retained
-- in-memory working bank (the same callback covers manual and automatic saves).
assert(probe:_onSaveStarted() == true, "on-foot native save must observe a dirty retained working bank")
assert(table.concat(logs,"\n"):find("dirty slot-bank committed",1,true), "on-foot save must persist dirty modules")
local logs3 = {}
local probe3 = newProbe(tmpPrefix .. "A.lua", logs3)
probe3:selectNativeSlot("right.inner")
assert(probe3:ensureNativeHost(session, host, pc))
local afterFootSave = probe3:slotItemSnapshot()
assert(afterFootSave["scout_ray:right:inner"] == nil and afterFootSave["scout_ray:right:outer"].type == FEEDBACK,
    "fresh process after an on-foot save sees exactly that save-time working state")

-- Capture/release commands stay balanced for slot switches and exit.
local ensures, releases = 0, 0
for _, command in ipairs(commands) do
    if command:find("__TWF_Internal_WeaponHostEnsure",1,true) then ensures = ensures + 1 end
    if command:find("__TWF_Internal_WeaponHostRelease",1,true) then releases = releases + 1 end
end
assert(ensures >= 4 and releases >= 3, "slot switches must release the old C++ binding before rebinding")

-- Schema-2 ordered list migrates deterministically to the four slot keys.
local mig = assert(io.open(tmpPrefix .. "MIG.lua", "w"))
mig:write(string.format("return { schema = 2, items = { { type = %q, count = 1 }, { type = %q, count = 1 } } }", BATTERY, FEEDBACK))
mig:close()
probe2._ledgerPath = function(_, key) return tmpPrefix .. key .. ".lua" end
local migratedSlots, _, migrated = probe2:_loadRayLedger("MIG", "scout_ray")
assert(migrated and migratedSlots["scout_ray:right:inner"].type == BATTERY
    and migratedSlots["scout_ray:right:outer"].type == FEEDBACK)

-- Haul uses the same per-slot engine with two stable physical keys.
local hLogs = {}
local haulProbe = newProbe(tmpPrefix .. "H.lua", hLogs)
local haulHost = { id = "haul", active = true, chassis = carrier }
local beforeHaulSpawn = #spawned
assert(haulProbe:ensureNativeHost(session, haulHost, pc), "first Haul slot should bind")
assert(haulProbe.slotBankHostId == "haul" and haulProbe.activeSlotKey == "haul:left:outer")
assert(#spawned == beforeHaulSpawn + 1)
local haulLeft = spawned[#spawned]
assert(haulLeft.Inventory.MaxItems == 1 and haulLeft.Inventory.Columns == 1,
    "Haul slot host instance must be narrowed from cooked 2x2 or authoring shape to native 1x1")
assert(haulLeft.Inventory:AddItemTypeToInventory(itemType(FEEDBACK),1))
haulProbe:_syncLedgerAndNotify()
assert(haulProbe:slotItemSnapshot()["haul:left:outer"].type == FEEDBACK)
assert(haulProbe:selectNativeSlot("right"), "Haul alias right must resolve to the right outer slot")
assert(haulProbe:ensureNativeHost(session, haulHost, pc))
assert(haulProbe.activeSlotKey == "haul:right:outer" and #spawned == beforeHaulSpawn + 2)
local haulRight = spawned[#spawned]
assert(haulRight.Inventory.MaxItems == 1 and haulRight.Inventory.Columns == 1)
assert(haulRight.Inventory:AddItemTypeToInventory(itemType(BATTERY),1))
haulProbe:_syncLedgerAndNotify()
local haulBoth = haulProbe:slotItemSnapshot()
assert(haulBoth["haul:left:outer"].type == FEEDBACK and haulBoth["haul:right:outer"].type == BATTERY,
    "Haul left/right modules must stay bound to their actual slots")
assert(haulProbe:_onSaveStarted() == true)
haulProbe:onPilotEnded()
assert(haulRight.Inventory.entry == nil)
local haulReloaded = newProbe(tmpPrefix .. "H.lua", {})
assert(haulReloaded:ensureNativeHost(session, haulHost, pc))
local haulRestored = haulReloaded:slotItemSnapshot()
assert(haulRestored["haul:left:outer"].type == FEEDBACK and haulRestored["haul:right:outer"].type == BATTERY,
    "new process must restore both independent Haul slots")
assert(haulReloaded.activeInventoryHostActor.Inventory.entry.ItemType:GetPathName() == FEEDBACK)

-- Old Haul 2x1 ordered ledger migrates column1 -> left and column2 -> right.
local hmig = assert(io.open(tmpPrefix .. "HMIG.lua", "w"))
hmig:write(string.format("return { schema = 2, items = { { type = %q, count = 1 }, { type = %q, count = 1 } } }", FEEDBACK, BATTERY))
hmig:close()
haulReloaded._ledgerPath = function(_, key) return tmpPrefix .. key .. ".lua" end
local haulMigrated, _, haulWasMigrated = haulReloaded:_loadRayLedger("HMIG", "haul")
assert(haulWasMigrated and haulMigrated["haul:left:outer"].type == FEEDBACK
    and haulMigrated["haul:right:outer"].type == BATTERY)

-- Chassis switching keeps the Tadpole Actor and its UID, but changes the
-- active weapon topology. Ray and Haul must therefore own separate working
-- banks and separate committed ledgers even when both are fitted to the exact
-- same carrier during one session.
local function mappedProbe(logs)
    local p = Probe.new(function(_, message) logs[#logs + 1] = message end)
    p.kismet = object({ ExecuteConsoleCommand = function() return true end })
    p.preloadedHostClasses.scout_ray = object()
    p.preloadedHostClasses.haul = object()
    p._ledgerPath = function(_, key) return tmpPrefix .. key .. ".lua" end
    p._scheduleLedgerCheck = function(self) self.ledgerCheckScheduled = false end
    return p
end

local switchLogs = {}
local switchProbe = mappedProbe(switchLogs)
local switchSession = { tadpole = carrier }
local rayHost = { id = "scout_ray", active = true, chassis = carrier }
local sameCarrierHaulHost = { id = "haul", active = true, chassis = carrier }
local switchedSpawns = #spawned
assert(switchProbe:ensureNativeHost(switchSession, rayHost, pc))
local rayBankKey = switchProbe.slotBankSaveKey
assert(rayBankKey and rayBankKey:match("_scout_ray$"), "Ray bank key must identify its topology")
assert(switchProbe.activeInventoryHostActor.Inventory:AddItemTypeToInventory(itemType(BATTERY), 1))
switchProbe:_syncLedgerAndNotify()
assert(switchProbe:slotItemSnapshot()["scout_ray:right:inner"].type == BATTERY)

switchProbe:onPilotEnded()
assert(switchProbe:ensureNativeHost(switchSession, sameCarrierHaulHost, pc),
    "Haul must bind on the same carrier after switching away from Ray")
local haulBankKey = switchProbe.slotBankSaveKey
assert(switchProbe.slotBankHostId == "haul" and switchProbe.activeSlotKey == "haul:left:outer")
assert(haulBankKey ~= rayBankKey and haulBankKey:match("_haul$"), "Haul must use its own cache key")
assert(#spawned == switchedSpawns + 2, "each chassis topology needs its own retained host actor")
local switchedEmpty = switchProbe:slotItemSnapshot()
assert(next(switchedEmpty) == nil,
    "Ray's battery must not leak into Haul's loadout before any Haul module is installed")
assert(not table.concat(switchLogs, "\n"):find("slot-bank host mismatch", 1, true),
    "switching chassis on one UID must not report a host mismatch")

assert(switchProbe.activeInventoryHostActor.Inventory:AddItemTypeToInventory(itemType(FEEDBACK), 1))
switchProbe:_syncLedgerAndNotify()
local switchedFilled = switchProbe:slotItemSnapshot()
assert(switchedFilled["haul:left:outer"].type == FEEDBACK and switchedFilled["scout_ray:right:inner"] == nil,
    "Haul inventory must contain only its own module")
assert(switchProbe:_onSaveStarted() == true, "save must commit both chassis working banks")
assert(switchProbe.slotBankCache[rayBankKey].dirty == false and switchProbe.slotBankCache[haulBankKey].dirty == false)

-- Fresh instances read the separate committed files, including when Haul is
-- opened first after a restart.
local reopenedHaul = mappedProbe({})
assert(reopenedHaul:ensureNativeHost(switchSession, sameCarrierHaulHost, pc))
local reopenedHaulItems = reopenedHaul:slotItemSnapshot()
assert(reopenedHaulItems["haul:left:outer"].type == FEEDBACK and reopenedHaulItems["scout_ray:right:inner"] == nil,
    "fresh Haul must restore only the Haul-specific file")
local reopenedRay = mappedProbe({})
assert(reopenedRay:ensureNativeHost(switchSession, rayHost, pc))
local reopenedRayItems = reopenedRay:slotItemSnapshot()
assert(reopenedRayItems["scout_ray:right:inner"].type == BATTERY and reopenedRayItems["haul:left:outer"] == nil,
    "fresh Ray must restore only the Ray-specific file")

-- probe.22 and earlier used one schema-3 file for the whole carrier. Its slot
-- keys already name their topology, so each host migrates just its own entries.
local carrier2 = object({
    GetWorld = function() return world end,
    K2_GetActorLocation = function() return { X = 10, Y = 20, Z = 30 } end,
    K2_GetActorRotation = function() return { Pitch = 0, Yaw = 0, Roll = 0 } end,
})
local legacyCarrierKey = "SLOT_TEST_SAVE_" .. reopenedRay:vehicleStorageKey(carrier2)
local legacyFile = assert(io.open(tmpPrefix .. legacyCarrierKey .. ".lua", "w"))
legacyFile:write(string.format("return { schema = 3, slots = { [\"scout_ray:right:inner\"] = { type = %q, count = 1 }, [\"haul:left:outer\"] = { type = %q, count = 1 } } }", BATTERY, FEEDBACK))
legacyFile:close()
local legacySession = { tadpole = carrier2 }
local legacyRayHost = { id = "scout_ray", active = true, chassis = carrier2 }
local legacyHaulHost = { id = "haul", active = true, chassis = carrier2 }
local legacyRayLogs, legacyHaulLogs = {}, {}
local legacyRay = mappedProbe(legacyRayLogs)
assert(legacyRay:ensureNativeHost(legacySession, legacyRayHost, pc))
local legacyRayItems = legacyRay:slotItemSnapshot()
assert(legacyRayItems["scout_ray:right:inner"].type == BATTERY and legacyRayItems["haul:left:outer"] == nil,
    "legacy shared schema-3 file must give Ray only its own slots")
assert(table.concat(legacyRayLogs, "\n"):find("migratedFromLegacy", 1, true))
local legacyHaul = mappedProbe(legacyHaulLogs)
assert(legacyHaul:ensureNativeHost(legacySession, legacyHaulHost, pc))
local legacyHaulItems = legacyHaul:slotItemSnapshot()
assert(legacyHaulItems["haul:left:outer"].type == FEEDBACK and legacyHaulItems["scout_ray:right:inner"] == nil,
    "legacy shared schema-3 file must give Haul only its own slots")
assert(table.concat(legacyHaulLogs, "\n"):find("migratedFromLegacy", 1, true))
assert(legacyRay:_onSaveStarted() and legacyHaul:_onSaveStarted())

-- A saved module whose projectile mod was uninstalled is no longer mapped to a
-- Provider. Entering that slot must clear the stale record instead of leaving
-- slotExpected stuck forever, while unrelated registered slots stay intact.
local UNKNOWN_MODULE = "/ProtonBarrageModule/Items/DA_UninstalledProjectileModule_ItemType.DA_UninstalledProjectileModule_ItemType"
local unknownLedger = assert(io.open(tmpPrefix .. "UNKNOWN.lua", "w"))
unknownLedger:write(string.format(
    "return { schema = 3, slots = { [\"scout_ray:right:inner\"] = { type = %q, count = 1 }, [\"scout_ray:right:outer\"] = { type = %q, count = 1 } } }",
    FEEDBACK, UNKNOWN_MODULE))
unknownLedger:close()
local clearLogs = {}
local clearProbe = newProbe(tmpPrefix .. "UNKNOWN.lua", clearLogs, {
    moduleItemRecognizer = function(itemTypePath) return itemTypePath == FEEDBACK end,
})
assert(clearProbe:ensureNativeHost(session, host, pc), "known slot should bind beside a stale saved slot")
assert(clearProbe.activeSlotKey == "scout_ray:right:inner"
    and clearProbe.activeInventoryHostActor.Inventory.entry.ItemType:GetPathName() == FEEDBACK)
assert(clearProbe:selectNativeSlot("right.outer"))
assert(clearProbe:ensureNativeHost(session, host, pc), "slot containing an uninstalled module must still bind")
assert(clearProbe.activeInventoryHostActor.Inventory.entry == nil,
    "unrecognized saved module must not be restored into the native weapon inventory")
local clearedSlots = clearProbe:slotItemSnapshot()
assert(clearedSlots["scout_ray:right:outer"] == nil,
    "unrecognized saved module must be removed from the slot-bank view")
assert(clearedSlots["scout_ray:right:inner"].type == FEEDBACK,
    "clearing one stale slot must not disturb another registered module")
assert(table.concat(clearLogs, "\n"):find("cleared unrecognized slot item slot=scout_ray:right:outer", 1, true),
    "stale module cleanup must be diagnosable")
assert(clearProbe.slotBankCache[clearProbe.slotBankSaveKey].dirty == true,
    "removing a saved stale module must dirty its ledger")
assert(clearProbe:_onSaveStarted() == true)
local clearedFile = assert(io.open(tmpPrefix .. "UNKNOWN.lua", "r"))
local clearedText = clearedFile:read("a"); clearedFile:close()
assert(clearedText:find(FEEDBACK, 1, true) and not clearedText:find(UNKNOWN_MODULE, 1, true),
    "save commit must retain the valid module and drop the uninstalled-module entry")

-- Dropping or injecting an item while the slot is active takes the same path:
-- the native 1x1 inventory is emptied and the working bank stops publishing it.
assert(clearProbe:selectNativeSlot("right.inner") and clearProbe:ensureNativeHost(session, host, pc))
local activeClearInventory = clearProbe.activeInventoryHostActor.Inventory
assert(activeClearInventory.entry and activeClearInventory.entry.ItemType:GetPathName() == FEEDBACK)
activeClearInventory:RemoveAll()
assert(activeClearInventory:AddItemTypeToInventory(itemType(UNKNOWN_MODULE), 1))
clearProbe:_syncLedgerAndNotify()
assert(activeClearInventory.entry == nil, "unrecognized native slot item must be removed from the inventory")
assert(clearProbe:slotItemSnapshot()["scout_ray:right:inner"] == nil,
    "unrecognized native slot item must not remain visible in the working bank")
assert(table.concat(clearLogs, "\n"):find("cleared unrecognized slot item slot=scout_ray:right:inner", 1, true))
assert(clearProbe:_onSaveStarted() == true)

for _, suffix in ipairs({ "A.lua", "A.lua.tmp", "B.lua", "B.lua.tmp", "MIG.lua", "H.lua", "H.lua.tmp", "HMIG.lua", "UNKNOWN.lua", "UNKNOWN.lua.tmp" }) do os.remove(tmpPrefix .. suffix) end
for _, p in ipairs({ switchProbe, legacyRay, legacyHaul }) do
    for cacheKey in pairs(p.slotBankCache) do
        os.remove(tmpPrefix .. cacheKey .. ".lua")
        os.remove(tmpPrefix .. cacheKey .. ".lua.tmp")
    end
end
os.remove(tmpPrefix .. legacyCarrierKey .. ".lua")
print("PASS Ray four-slot and Haul two-slot micro-inventories use generic 1x1 hosts, slot ledger, chassis isolation and migration")
