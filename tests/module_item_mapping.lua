package.path = package.path
    .. ";TadpoleWeaponFramework/Scripts/?.lua"
    .. ";TadpoleWeaponFramework/?.lua"

local Modules = require("framework.kernel.projectile_modules")

local providers = {
    feedback_resonator = true,
    ["protonbarrage:proton_barrage"] = true,
}
local registry = { get = function(_, id) return providers[id] and { id = id } or nil end }
local modules = Modules.new(registry)
modules:registerPlaceholder("feedback_resonator", 1)
modules:registerPlaceholder("protonbarrage:proton_barrage", 1)

local feedbackItem = "/Game/Data/ItemType/Tools/DA_SonicResonatorV2_ItemType.DA_SonicResonatorV2_ItemType"
local synModuleItem = "/ProtonBarrageModule/Items/DA_ProtonBarrageModule_ItemType.DA_ProtonBarrageModule_ItemType"
assert(modules:registerItemMapping("feedback_resonator", feedbackItem))
assert(modules:registerItemMapping("protonbarrage:proton_barrage", synModuleItem))
assert(modules:isMappedItemType(feedbackItem), "registered /Game module item must be recognized")
assert(modules:isMappedItemType(synModuleItem), "registered plugin-namespace module item must be recognized")
assert(not modules:isMappedItemType("/ProtonBarrageModule/Items/DA_Uninstalled_ItemType.DA_Uninstalled_ItemType"),
    "item from an uninstalled projectile mod must not be recognized")
assert(not modules:isMappedItemType(nil), "nil item type is not a registered module item")

-- Real inventory is authoritative for mapped native-backed hosts: arbitrary
-- items are ignored while mapped types aggregate their real stack counts.
local counts = modules:countsFromItems({
    { type = feedbackItem, count = 1 },
    { type = synModuleItem, count = 2 },
    { type = "/Game/Data/ItemType/Resource/DA_Pent01a_ItemType.DA_Pent01a_ItemType", count = 4 },
})
assert(counts.feedback_resonator == 1)
assert(counts["protonbarrage:proton_barrage"] == 2)
local mappedProviders = 0
for _ in pairs(counts) do mappedProviders = mappedProviders + 1 end
assert(mappedProviders == 2, "unmapped resource leaked into module counts")

-- Placeholder counts remain untouched for non-native fallback hosts.
local fallback = modules:counts()
assert(fallback.feedback_resonator == 1 and fallback["protonbarrage:proton_barrage"] == 1)
assert(#modules:listMappings() == 2)
local first = modules:list()[1]
assert(#first.itemTypes == 1 and first.itemTypes[1] == feedbackItem)

local okUnknown = pcall(function() modules:registerItemMapping("missing.mod:x", feedbackItem) end)
assert(not okUnknown, "unknown provider mapping must be rejected")
local okDuplicate = pcall(function() modules:registerItemMapping("feedback_resonator", feedbackItem) end)
assert(not okDuplicate, "duplicate item type mapping must be rejected")
local okNonContent = pcall(function() modules:registerItemMapping("protonbarrage:proton_barrage", "/Script/UWEInventory.UWEItemType") end)
assert(not okNonContent, "/Script paths are not concrete mounted content objects")

print("PASS module item mappings resolve /Game and plugin-namespace items to their Providers")
