-- Visual design tokens for code-built UMG screens.
-- A custom view may copy this table and replace colours, sizes, labels or art
-- without changing slot state, routing or panel input code.
local Theme = {}

Theme.colors = {
    text = { R = .78, G = .94, B = 1.00, A = 1.00 },
    title = { R = .88, G = .97, B = 1.00, A = 1.00 },
    muted = { R = .55, G = .72, B = .80, A = .72 },
    accent = { R = 1.00, G = .42, B = .14, A = 1.00 },
}

Theme.fonts = {
    title = 26,
    header = 18,
    row = 17,
    footer = 15,
}

Theme.labels = {
    title = "WEAPON HARDPOINTS",
    slot = "武器槽",
    module = "插件",
    primaryPresets = "主武器预设",
    secondary = "副键",
}

Theme.slotPanel = {
    rootName = "SlotPanelCanvas",
    viewportZ = 300,
    -- Full-canvas chrome. Asset/file are optional; absent art falls back to a
    -- tinted white UImage. Rectangles are in viewport-local UI pixels, relative
    -- to the viewport centre.
    chrome = {
        { id = "dim", rect = { -1000, -600, 2000, 1200 }, z = 190,
          color = { R = .005, G = .015, B = .03, A = .72 } },
        { id = "border", rect = { -440, -250, 880, 500 }, z = 200,
          color = { R = .20, G = .72, B = .92, A = .75 } },
        { id = "back", rect = { -437, -247, 874, 494 }, z = 201,
          color = { R = .012, G = .035, B = .06, A = .96 } },
    },
    title = { rect = { -220, -235, 440, 32 }, z = 220 },
    columns = {
        rowX = -320, labelX = -290, labelWidth = 170,
        moduleX = -95,
        primaryPresetX = { -10, 45, 100, 155 },
        separatorX = 220,
        secondaryX = 250,
        groupY = -200,
        triangleY = -177,
        headerY = -152,
    },
    rows = {
        firstY = -112, stepY = 74, width = 640, height = 58,
        labelYOffset = 15, labelWidth = 170, labelHeight = 28, labelZ = 220,
        rowZ = 205, checkboxSize = 40, checkboxYOffset = 9, checkboxZ = 225,
        hitRadius = 27,
        -- Optional row art per presentation state. Colours are the fallback and
        -- the default tint when a texture is supplied.
        states = {
            checked = { color = { R = .030, G = .115, B = .17, A = .88 } },
            unchecked = { color = { R = .025, G = .10, B = .15, A = .82 } },
            unavailable = { color = { R = .020, G = .050, B = .075, A = .72 } },
        },
    },
    checkbox = {
        checked = {
            asset = "/Game/UI/Assets/Icons/Feedback/T_UI_Icon_Tick",
            file = "ue4ss/Mods/TadpoleWeaponFramework/Textures/UI/SlotPanel/Icons/T_UI_Icon_Tick.png",
            color = { R = 1, G = 1, B = 1, A = 1 },
            fallbackColor = { R = .34, G = .88, B = .82, A = 1 },
        },
        unchecked = {
            asset = "/Game/UI/Assets/Icons/Feedback/T_UI_Icon_Untick",
            file = "ue4ss/Mods/TadpoleWeaponFramework/Textures/UI/SlotPanel/Icons/T_UI_Icon_Untick.png",
            color = { R = 1, G = 1, B = 1, A = 1 },
            fallbackColor = { R = .55, G = .65, B = .70, A = 1 },
        },
        unavailable = {
            asset = "/Game/UI/Assets/Icons/Feedback/T_UI_Icon_Untick",
            file = "ue4ss/Mods/TadpoleWeaponFramework/Textures/UI/SlotPanel/Icons/T_UI_Icon_Untick.png",
            color = { R = .42, G = .46, B = .50, A = .36 },
            fallbackColor = { R = .25, G = .30, B = .34, A = .45 },
        },
    },
    footer = { rect = { -180, 184, 360, 26 }, z = 220 },
}

return Theme
