-- Loads the mod version and SN2ModSettingsRemade values once at bootstrap.
-- The returned SET table stays live: main.lua keeps refreshing the same table
-- so services that captured it observe setting changes without rewiring.
local SettingsLoader = {}

local LOG_LEVEL_MAP = {
    ["静默"] = 0, ["普通"] = 1, ["详细"] = 2,
    Silent = 0, Normal = 1, Detailed = 2,
}
local HUD_STYLE_MAP = {
    ["弧形槽"] = "arc", ["侧栏进度条"] = "bars",
    ["Side Bars"] = "bars",
    Arc = "arc", Bars = "bars", arc = "arc", bars = "bars",
}

function SettingsLoader.load(options)
    local config = assert(options and options.config, "settings loader needs config")
    local modName = assert(options.modName, "settings loader needs mod name")
    local prefix = assert(options.prefix, "settings loader needs shared-variable prefix")

    local function readVersion()
        local f = io.open("ue4ss/Mods/" .. modName .. "/version.txt", "r")
        if f then
            local value = f:read("*l"); f:close()
            if value and value:match("%S") then return value:match("^%s*(.-)%s*$") end
        end
        return "0.49.4"
    end

    local version = readVersion()
    local gameLanguage = "en"

    -- SN2ModSettingsRemade runs registrations in a restricted environment and
    -- saves a choice by its displayed option text. Select a complete localized
    -- registration here, in the full Lua runtime, before the settings mod
    -- scans its folder.
    local function copyRegistration()
        local culture = ""
        local ok, value = pcall(function()
            local library = StaticFindObject("/Script/Engine.Default__KismetInternationalizationLibrary")
            if not library then return "" end
            local languageOk, language = pcall(function() return library:GetCurrentLanguage():ToString() end)
            if languageOk and type(language) == "string" and language ~= "" then return language end
            local cultureOk, currentCulture = pcall(function() return library:GetCurrentCulture():ToString() end)
            if cultureOk and type(currentCulture) == "string" then return currentCulture end
            return ""
        end)
        if ok and type(value) == "string" then culture = value:lower() end
        gameLanguage = culture:match("^zh") and "zh" or "en"

        local localizedName = gameLanguage == "zh" and "registration.lua" or "registration.en.lua"
        local sourcePath = "./ue4ss/Mods/" .. modName .. "/" .. localizedName
        local src = io.open(sourcePath, "rb")
        if not src and localizedName ~= "registration.lua" then
            -- A missing English registration must never hide the settings page.
            src = io.open("./ue4ss/Mods/" .. modName .. "/registration.lua", "rb")
        end
        if not src then return end
        local text = src:read("a"); src:close()

        local destination = "./ue4ss/Mods/SN2ModSettingsRemade/registrations/" .. modName .. ".lua"
        local current = io.open(destination, "rb")
        if current then
            local existing = current:read("a"); current:close()
            if existing == text then return end
        end
        local dst = io.open(destination, "wb")
        if dst then dst:write(text); dst:close() end
    end
    pcall(copyRegistration)

    local savedPath = "./ue4ss/Mods/SN2ModSettingsRemade/saved/" .. modName .. ".lua"
    local function loadSaved()
        local f = io.open(savedPath, "r")
        if not f then return {} end
        local text = f:read("a"); f:close()
        local fn = load(text, "@" .. savedPath, "t", {})
        if not fn then return {} end
        local ok, value = pcall(fn)
        return ok and type(value) == "table" and value or {}
    end
    local saved = loadSaved()

    local function shared(key)
        local ok, value = pcall(function() return ModRef:GetSharedVariable(prefix .. key) end)
        return ok and value or nil
    end
    local function getBool(key, default)
        local value = shared(key)
        if type(value) == "boolean" then return value end
        if type(saved[key]) == "boolean" then return saved[key] end
        return default
    end
    local function getString(key, default)
        local value = shared(key)
        if type(value) == "string" then return value end
        if type(saved[key]) == "string" then return saved[key] end
        return default
    end
    local function getNumber(key, default)
        local value = shared(key)
        if type(value) == "number" then return value end
        if type(saved[key]) == "number" then return saved[key] end
        return default
    end

    local function getLogLevel()
        local value = shared("LogLevel")
        if type(value) == "number" then return value end
        if type(value) == "string" and LOG_LEVEL_MAP[value] then return LOG_LEVEL_MAP[value] end
        value = saved.LogLevel
        if type(value) == "number" then return value end
        if type(value) == "string" and LOG_LEVEL_MAP[value] then return LOG_LEVEL_MAP[value] end
        return config.LogLevel or 1
    end

    local settings = {}
    local function refresh()
        settings.Enabled = getBool("Enabled", config.Enabled)
        settings.FireKey = getString("FireKey", config.FireKey)
        settings.FireKeyAlt = getString("FireKey_Alt", "")
        settings.CycleKey = getString("CycleKey", config.CycleKey or "X")
        settings.CycleKeyAlt = getString("CycleKey_Alt", "")
        local presetDefaults = config.PrimaryPresetKeys or { "One", "Two", "Three", "Four" }
        for preset = 1, 4 do
            settings["PrimaryPreset" .. preset .. "Key"] = getString("PrimaryPreset" .. preset .. "Key", presetDefaults[preset] or "")
            settings["PrimaryPreset" .. preset .. "KeyAlt"] = getString("PrimaryPreset" .. preset .. "KeyAlt", "")
        end
        settings.SecondaryFireKey = getString("SecondaryFireKey", config.SecondaryFireKey or "CapsLock")
        settings.SecondaryFireKeyAlt = getString("SecondaryFireKey_Alt", "")
        settings.LogLevel = getLogLevel()
        settings.HudEnabled = getBool("HudEnabled", config.HudEnabled)
        settings.HudStyle = HUD_STYLE_MAP[getString("HudStyle", config.HudStyle or "arc")] or "arc"
        settings.HudOpacity = math.max(0.05, math.min(1.0, getNumber("HudOpacity", config.HudOpacity)))
        settings.CarrierVelocityScale = math.max(0.0, math.min(2.0, getNumber("CarrierVelocityScale", config.CarrierVelocityScale or 1.0)))
        settings.LaunchForwardBoostMetersPerSecond = math.max(0.0, math.min(100.0,
            getNumber("LaunchForwardBoostMetersPerSecond", config.LaunchForwardBoostMetersPerSecond or 0.0)))
        settings.ProjectileMaxTravelMeters = math.max(0.0, math.min(1000.0, getNumber("ProjectileMaxTravelMeters", config.ProjectileMaxTravelMeters or 150.0)))
        settings.HudProgressStepSegments = math.max(1, math.min(4, math.floor(getNumber("HudProgressStepSegments", config.HudProgressStepSegments or 2))))
        settings.SlotPanelModifier = getString("SlotPanelModifier", config.SlotPanelModifier or "Ctrl")
        settings.SlotPanelKey = getString("SlotPanelKey", config.SlotPanelKey or "U")
        settings.AimAssistModifier = getString("AimAssistModifier", config.AimAssistModifier or "Ctrl")
        settings.AimAssistKey = getString("AimAssistKey", config.AimAssistKey or "F")
        settings.AimAssistHalfAngleDegrees = getNumber("AimAssistHalfAngleDegrees", config.AimAssistHalfAngleDegrees or 1.0)
    end
    refresh()

    return {
        version = version,
        gameLanguage = gameLanguage,
        settings = settings,
        refresh = refresh,
    }
end

return SettingsLoader
