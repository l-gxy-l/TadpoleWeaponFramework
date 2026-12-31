package.path = package.path
    .. ";TadpoleWeaponFramework/Scripts/?.lua"
    .. ";TadpoleWeaponFramework/?.lua"

local hookCallbacks, hookNextId, unregistered = {}, 1, 0
function RegisterHook(path, callback)
    local id = hookNextId
    hookNextId = hookNextId + 1
    hookCallbacks[path] = { id = id, callback = callback }
    return id, id
end
function UnregisterHook(path, pre, post)
    assert(hookCallbacks[path] and hookCallbacks[path].id == pre and pre == post)
    unregistered = unregistered + 1
end

local Probe = require("framework.runtime.weapon_inventory_probe")

local function validObject(address, fields)
    local object = fields or {}
    object.IsValid = function() return true end
    object.GetAddress = function() return address end
    return object
end

-- The native OnAnySaveStarted delegate invokes this entry only while a host is
-- bound; the Lua side still refuses an inactive host defensively.
local probe = Probe.new(function() end)
assert(type(_G.TWF_NativeAnySaveStarted) == "function", "native save dispatch entry missing")
local syncCalls, syncResult, notifications = 0, false, 0
probe._syncLedger = function() syncCalls = syncCalls + 1; return syncResult end
probe.onInventoryChanged = function() notifications = notifications + 1 end
assert(_G.TWF_NativeAnySaveStarted() == false)
assert(syncCalls == 0, "save hook should ignore an inactive host")

local inventory = validObject(0x200)
local actor = validObject(0x100, { Inventory = inventory })
probe.activeInventoryHostActor = actor
assert(_G.TWF_NativeAnySaveStarted() == true)
assert(syncCalls == 1, "save-start hook should flush the active vehicle ledger")
assert(notifications == 0, "an unchanged snapshot must not request a Loadout rebuild")

-- Global add/remove hooks are armed only while our native inventory UI is open.
probe:_armInventoryHooks()
assert(probe.inventoryHookIds and #probe.inventoryHookIds == 2, "add/remove hooks should be armed")
local addPath = "/Script/UWEInventory.UWEInventoryComponent:OnItemAddedToInventory"
local removePath = "/Script/UWEInventory.UWEInventoryComponent:OnItemRemovedFromInventory"
hookCallbacks[addPath].callback(validObject(0x900), nil, nil)
assert(syncCalls == 1, "events from other inventories must be ignored")
hookCallbacks[addPath].callback(inventory, nil, nil)
assert(syncCalls == 2, "host add event should synchronize the ledger")
assert(notifications == 0, "unchanged add callback must not notify")
syncResult = true
hookCallbacks[addPath].callback(inventory, nil, nil)
assert(syncCalls == 3 and notifications == 1, "changed add event must notify immediately")
hookCallbacks[removePath].callback(inventory, nil, nil)
assert(syncCalls == 4 and notifications == 2, "changed remove event must notify immediately")
probe:_disarmInventoryHooks()
assert(probe.inventoryHookIds == nil and unregistered == 2, "hot inventory hooks must unregister on close")

-- Haul uses the generalized 2x1 profile and binds the exact retained actor
-- supplied by Lua instead of discovering the first Ray host.
local findCalls, spawnCalls, commands = {}, 0, {}
function FindAllOf(className)
    findCalls[#findCalls + 1] = className
    return _G.__findResult or {}
end
function StaticFindObject() return nil end

local world = validObject(0x1000)
local carrier = validObject(0x2000, {
    GetWorld = function() return world end,
    K2_GetActorLocation = function() return { X = 0, Y = 0, Z = 0 } end,
    K2_GetActorRotation = function() return { Pitch = 0, Yaw = 0, Roll = 0 } end,
})
local haulInventory = validObject(0x3000, { MaxItems = 2, Columns = 2 })
function haulInventory:SetMaxItems(value) self.MaxItems = math.max(1, math.floor(value)) end
local haulInteraction = validObject(0x3100)
local haulActor = validObject(0x4000, { Inventory = haulInventory, InventoryInteraction = haulInteraction })
local haulClass = validObject(0x5000)
local haulWorld = validObject(0x1100)
carrier.GetWorld = function() return haulWorld end
haulActor.GetWorld = function() return haulWorld end
haulWorld.SpawnActor = function(self, class, location, rotation)
    spawnCalls = spawnCalls + 1
    assert(class == haulClass, "Haul profile must spawn the Haul host class")
    return haulActor
end
local playerController = validObject(0x6000, { SaveCommunication = validObject(0x6100) })

local haulProbe = Probe.new(function() end)
haulProbe._syncLedger = function() end
haulProbe.kismetObject = function()
    return { ExecuteConsoleCommand = function(_, _, command) commands[#commands + 1] = command end }
end
haulProbe.preloadedHostClasses.haul = haulClass
local session = { tadpole = carrier }
local host = { id = "haul", active = true, chassis = carrier }
assert(haulProbe:ensureNativeHost(session, host, playerController), "Haul host ensure should succeed")
assert(spawnCalls == 1, "first Haul entry should spawn its host once")
assert(commands[1]:find(string.format("%x %x %x", 0x2000, 0x4000, 0x6100), 1, true), "ensure command must carry carrier, host and SaveCommunication addresses")

-- A later entry into the same Haul reuses the retained address without spawning.
local reuseProbe = Probe.new(function() end)
local reuseNotifications = 0
-- Reproduce the PDA input-pump path: ensureNativeHost is the caller that
-- advances the snapshot outside the add/remove Hook. It must notify too.
reuseProbe._syncLedger = function() return true end
reuseProbe.onInventoryChanged = function() reuseNotifications = reuseNotifications + 1 end
reuseProbe.kismetObject = haulProbe.kismetObject
reuseProbe.preloadedHostClasses.haul = haulClass
local storageId = "runtime_2000:haul:left:outer"
reuseProbe.retainedHosts[storageId] = { world = "1100", actor = "4000" }
_G.__findResult = { haulActor }
local reused = reuseProbe:ensureNativeHost(session, host, playerController)
assert(reused and spawnCalls == 1, "retained Haul host should be reused without spawning")
assert(reuseNotifications == 1, "fresh native binding must notify a changed snapshot")
assert(#findCalls >= 1 and findCalls[1] == "BP_TWFWeaponInventoryHost_Haul_C", "Haul lookup used the wrong class")
assert(commands[2]:find("2000 4000 6100", 1, true), "reused host binding must carry the exact host and SaveCommunication addresses")
assert(reuseProbe:ensureNativeHost(session, host, playerController) == true)
assert(reuseNotifications == 2, "steady-state ensureNativeHost snapshot change must notify immediately")

-- Native UI close must break the grace wait once, so a suspended Ctrl+U panel
-- can resume without the closing Esc also closing the menu.
local closeNotifications = 0
reuseProbe.nativeInventoryOpen = true
reuseProbe.nativeInventoryUiGraceUntil = 1e12
reuseProbe.nativeInventorySawCursor = false
reuseProbe.nativeInventoryOpenedAt = os.clock()
reuseProbe.onNativeInventoryClosed = function() closeNotifications = closeNotifications + 1 end
reuseProbe:refreshNativeInventoryUiState(false, true)
assert(reuseProbe.nativeInventoryOpen == true and closeNotifications == 0,
    "opening frame with cursor not yet visible must not be mistaken for closed")
reuseProbe:refreshNativeInventoryUiState(true, true)
assert(reuseProbe.nativeInventorySawCursor == true and reuseProbe.nativeInventoryOpen == true)
reuseProbe:refreshNativeInventoryUiState(false, true)
assert(reuseProbe.nativeInventoryOpen == false and closeNotifications == 1,
    "after native cursor was observed, its disappearance closes immediately")
reuseProbe:refreshNativeInventoryUiState(false)
assert(closeNotifications == 1, "already closed native inventory must not notify again")

print("PASS native inventory hooks flush on add/remove/save and Haul profile binds/reuses the exact host")
