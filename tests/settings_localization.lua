-- Contract test for the two complete SN2ModSettingsRemade registrations.
-- Run from the project root: python tools/run_lua.py tests/settings_localization.lua

local ROOT = "TadpoleWeaponFramework/"

local function read(path)
    local file = assert(io.open(ROOT .. path, "rb"))
    local text = file:read("a")
    file:close()
    return text
end

local function loadTable(path)
    local chunk = assert(loadfile(ROOT .. path, "t", {}))
    local value = chunk()
    assert(type(value) == "table", path .. " must return a registration table")
    return value
end

local function has(value, wanted)
    for index, item in ipairs(value) do
        if item == wanted then return index end
    end
    return nil
end

local function assertEnglishText(value, label)
    assert(type(value) == "string" and value ~= "", label .. " must be a non-empty string")
    -- UTF-8 CJK ideographs start with E4..E9. The English table itself must
    -- contain no untranslated Chinese title, option, or description.
    assert(not value:find("[\228-\233]"), label .. " still contains Chinese text")
end

local zh = loadTable("registration.lua")
local en = loadTable("registration.en.lua")
local version = assert(read("version.txt"):match("^%s*([^\r\n]+)"))

assert(zh.name == "TadpoleWeaponFramework" and en.name == zh.name, "registration id must stay stable across languages")
assert(type(zh.display) == "string" and zh.display ~= "" and zh.display ~= en.display, "localized display names are missing")
assert(en.display == "Tadpole Weapon Framework", "English settings page name is wrong")
assert(zh.version == version and en.version == version, "localized registrations must use version.txt")
assert(zh.version == "0.51.0-probe.46", "unexpected version under test")

-- Keep all release metadata on one version. The native DLL has no localization
-- code; this rebuild only aligns its reported ModVersion with the Lua release.
assert(read("Scripts/main.lua"):find(version .. " - thin bootstrap + event orchestration", 1, true),
    "main.lua header version is stale")
local projectRoot = assert(io.open("src/dllmain.cpp", "rb"))
local nativeSource = projectRoot:read("a"); projectRoot:close()
assert(nativeSource:find('ModVersion = STR("' .. version .. '");', 1, true), "native ModVersion is stale")

assert(#zh.settings == #en.settings, "translated registration must keep every row")
local seenKeys, groups, choices = {}, 0, 0
local expectedChoices = {
    SlotPanelModifier = { "Ctrl", "Alt", "Shift", "None" },
    AimAssistModifier = { "Ctrl", "Alt", "Shift", "None" },
    HudStyle = { "Arc", "Side Bars" },
    LogLevel = { "Silent", "Normal", "Detailed" },
}

for index, left in ipairs(zh.settings) do
    local right = assert(en.settings[index], "missing English row at position " .. index)
    assert(left.type == right.type, "row type differs at position " .. index)
    if left.type == "header" then
        groups = groups + 1
        assert(type(left.title) == "string" and left.title ~= "", "empty Chinese header")
        assertEnglishText(right.title, "header[" .. index .. "]")
        assert(left.title ~= right.title, "header was left untranslated at position " .. index)
    else
        assert(type(left.key) == "string" and left.key == right.key, "setting key/order differs at position " .. index)
        assert(not seenKeys[right.key], "duplicate setting key " .. right.key)
        seenKeys[right.key] = true
        assertEnglishText(right.title, right.key .. ".title")
        assertEnglishText(right.description, right.key .. ".description")
        assert(left.title ~= right.title and left.description ~= right.description,
            right.key .. " was left untranslated")
        for _, field in ipairs({ "min", "max", "step", "format", "reload" }) do
            assert(left[field] == right[field], right.key .. "." .. field .. " differs between languages")
        end
        if left.type == "choice" then
            choices = choices + 1
            local expected = assert(expectedChoices[left.key], "add expected options for choice " .. left.key)
            assert(#left.options == #right.options, right.key .. " option count differs")
            for optionIndex, option in ipairs(expected) do
                assert(right.options[optionIndex] == option, "unexpected English option")
                assertEnglishText(option, right.key .. ".options[" .. optionIndex .. "]")
            end
            -- Option order is the saved identity, so both defaults must select
            -- the same index even though their display text is localized.
            local leftDefault, rightDefault = has(left.options, left.default), has(right.options, right.default)
            assert(leftDefault and leftDefault == rightDefault,
                right.key .. " defaults select different options")
        else
            assert(left.default == right.default, right.key .. ".default differs between languages")
        end
    end
end

assert(seenKeys.PrimaryPreset1Key and seenKeys.PrimaryPreset4Key and seenKeys.HudStyle and seenKeys.LogLevel,
    "translated settings are incomplete")
assert(groups == 5 and choices == 4, "unexpected registration shape")

-- These are the exact localized strings SN2ModSettingsRemade publishes as
-- shared values. runtime_smoke loads main.lua with "Detailed" and later
-- switches to "Side Bars" to prove the runtime maps them to 2 and "bars".
assert(en.settings[#en.settings].options[3] == "Detailed", "English detailed log option changed")

print(string.format("settings localization ok: %d rows, %d groups, %d choices, version=%s", #en.settings, groups, choices, version))
