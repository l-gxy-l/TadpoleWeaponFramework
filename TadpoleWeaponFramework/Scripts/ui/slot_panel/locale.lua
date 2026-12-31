-- User-facing weapon management panel text. Language is selected once at
-- startup from the same game UI culture used for settings registration.
local Locale = {}

local STRINGS = {
    zh = {
        title = "WEAPON HARDPOINTS",
        slot = "武器槽", module = "插件", primaryPresets = "主武器预设", secondary = "副键",
        close = "CLOSE",
    },
    en = {
        title = "WEAPON HARDPOINTS",
        slot = "SLOT", module = "MODULE", primaryPresets = "PRIMARY PRESETS", secondary = "ALT FIRE",
        close = "CLOSE",
    },
}

function Locale.normalize(language)
    return language == "zh" and "zh" or "en"
end

function Locale.strings(language)
    return STRINGS[Locale.normalize(language)]
end

function Locale.sideMark(side, language)
    if Locale.normalize(language) == "zh" then
        return side == "right" and "右" or (side == "left" and "左" or tostring(side))
    end
    return side == "right" and "R" or (side == "left" and "L" or tostring(side))
end

-- English headings are wider than the compact Chinese captions. Keep every
-- caption centred over its real column without crossing the separator.
function Locale.headerLayout(language, columns, checkboxSize)
    if Locale.normalize(language) == "zh" then
        return {
            module = { x = columns.moduleX, width = checkboxSize },
            primary = { x = columns.primaryPresetX[1],
                width = columns.primaryPresetX[4] - columns.primaryPresetX[1] + checkboxSize },
            secondary = { x = columns.secondaryX, width = checkboxSize },
        }
    end
    return {
        module = { x = columns.moduleX - 20, width = 80 },
        primary = { x = columns.primaryPresetX[1],
            width = columns.primaryPresetX[4] - columns.primaryPresetX[1] + checkboxSize },
        secondary = { x = columns.secondaryX - 22, width = 92 },
    }
end

return Locale
