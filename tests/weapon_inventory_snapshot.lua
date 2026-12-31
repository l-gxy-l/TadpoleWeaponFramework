package.path = package.path
    .. ";TadpoleWeaponFramework/Scripts/?.lua"
    .. ";TadpoleWeaponFramework/?.lua"

local Probe = require("framework.runtime.weapon_inventory_probe")

local function itemType(path)
    return {
        IsValid = function() return true end,
        GetPathName = function() return path end,
    }
end

local armorPath = "/Game/Data/ItemType/Modifications/DA_Tadpole_HullReinforcement_ItemType.DA_Tadpole_HullReinforcement_ItemType"
local lycheePath = "/Game/Data/ItemType/Food/DA_Sea_Lychee_ItemType.DA_Sea_Lychee_ItemType"
local synPath = "/ProtonBarrageModule/Items/DA_ProtonBarrageModule_ItemType.DA_ProtonBarrageModule_ItemType"
local armor, lychee, syn = itemType(armorPath), itemType(lycheePath), itemType(synPath)

-- A stack plus a separate slot of the same type must aggregate, while a
-- different ItemType must remain distinct. GetItemCountByType deliberately
-- returns the total inventory size to reproduce the polluted schema-1 bug.
local inventory = {
    GetItems = function()
        return {
            { ItemType = armor, Count = 2 },
            { ItemType = lychee, Count = 1 },
            { ItemType = armor, Count = 1 },
            { ItemType = syn, Count = 1 },
        }
    end,
    NumItems = function() return 5 end,
    GetItemCountByType = function() return 4 end,
}

local probe = Probe.new(function() end)
local items = assert(probe:_snapshot(inventory))
assert(#items == 3, "expected three distinct item types")
local byType = {}
for _, item in ipairs(items) do byType[item.type] = item.count end
assert(byType[armorPath] == 3, "armor stack aggregate mismatch")
assert(byType[lycheePath] == 1, "lychee type/count mismatch")
assert(byType[synPath] == 1, "plugin-namespace item type/count mismatch")

-- Native UWE inventory is an ordered compact list, not an x/y grid. Preserve
-- first-occurrence order so ledger restore does not alphabetically move a
-- module ahead of items that originally occupied earlier cells.
local orderedInventory = {
    GetItems = function()
        return {
            { ItemType = lychee, Count = 1 },
            { ItemType = armor, Count = 2 },
        }
    end,
    NumItems = function() return 3 end,
}
local orderedItems = assert(probe:_snapshot(orderedInventory))
assert(orderedItems[1].type == lycheePath and orderedItems[2].type == armorPath,
    "snapshot must retain native first-occurrence order")

-- Some UE4SS interceptors return an empty GetPathName for a newly loaded
-- plugin member; GetFullName's "Class /Mount/Path.Asset" form must still work.
local fullOnlySyn = {
    IsValid = function() return true end,
    GetPathName = function() return "" end,
    GetFullName = function() return "UWEItemType " .. synPath end,
}
local fullOnlySnapshot = assert(probe:_snapshot({ GetItems = function() return { { ItemType = fullOnlySyn, Count = 1 } } end }))
assert(#fullOnlySnapshot == 1 and fullOnlySnapshot[1].type == synPath,
    "GetFullName fallback must retain plugin-namespace item paths")

print("PASS inventory snapshot preserves /Game and plugin-namespace ItemTypes and aggregates stacks")

