-- Pure presentation model: unified rows, four primary presets and one secondary column.
local Model = {}
local Locale = require("ui.slot_panel.locale")
local PRESETS = 4
local function instanceKeys(session)
    local present = {}
    for _, instance in ipairs(session and session.instances or {}) do
        if type(instance.slotKey) == "string" then present[instance.slotKey] = true end
    end
    return present
end
function Model.build(catalog, store, session, options)
    options = options or {}
    local language = options.language ~= nil and Locale.normalize(options.language) or "zh"
    local moduleSlots = type(options.moduleSlots) == "table" and options.moduleSlots or {}
    local present = instanceKeys(session); local rows, byKey, keys = {}, {}, {}
    local selectedPreset = store:getPrimaryPreset()
    for _, row in ipairs(catalog and catalog.rows or {}) do
        local available = row.mountEnabled == true and session ~= nil and present[row.key] == true
        local primaryActive, primaryState = {}, {}
        for preset = 1, PRESETS do
            primaryActive[preset] = store:isPresetActive(row.key, preset) == true
            primaryState[preset] = not available and "unavailable" or (primaryActive[preset] and "checked" or "unchecked")
        end
        local secondaryActive = store:isRoleActive(row.key, "secondary") == true
        local module = moduleSlots[row.key]
        local sideMark = Locale.sideMark(row.side, language)
        local item = { key = row.key, side = row.side, index = row.index, hardpointId = row.hardpointId,
            label = string.format("%s%d  %s", sideMark, row.panelIndex or row.index, tostring(row.displayName or row.hardpointId)),
            available = available, primaryActive = primaryActive, primaryState = primaryState,
            secondaryActive = secondaryActive,
            secondaryState = not available and "unavailable" or (secondaryActive and "checked" or "unchecked"),
            moduleOccupied = type(module) == "table" and module.occupied == true,
            moduleItemType = type(module) == "table" and module.itemType or nil,
            moduleLabel = type(module) == "table" and module.label or nil,
            active = primaryActive[selectedPreset], state = primaryState[selectedPreset] }
        rows[#rows + 1], byKey[row.key], keys[#keys + 1] = item, item, row.key
    end
    return { rows = rows, byKey = byKey, selectedPrimaryPreset = selectedPreset,
        primaryPresetCount = PRESETS, closeHint = options.closeHint or "Ctrl+U / Esc  CLOSE",
        signature = table.concat(keys, "|") }
end
return Model
