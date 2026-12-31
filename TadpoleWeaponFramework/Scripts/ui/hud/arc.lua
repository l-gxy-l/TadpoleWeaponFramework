-- Registered provider: baked-frame crosshair arc slots.
return {
    id = "arc", label = "弧形槽", settingValue = "弧形槽", order = 10, enabled = true,
    nativeContinuous = true,
    create = function(env)
        local config, settings, name = env.config, env.settings, env.modName
        local ArcHud = require("ui.hud.arc_hud")
        return ArcHud.new({
            enabled = false, opacity = settings.HudOpacity or 0.86,
            maxTracks = config.HudMaxTracks or 2,
            progressStepSegments = settings.HudProgressStepSegments or 2,
            segmentCount = config.HudSegmentCount,
            arcSpanDegrees = config.HudArcSpanDegrees,
            radius = config.HudRadius,
            trackSpacing = config.HudTrackSpacing or 18,
            segmentWidth = config.HudSegmentWidth,
            segmentHeight = config.HudSegmentHeight,
            textureDirectory = "ue4ss/Mods/" .. tostring(name) .. "/Textures/HUD/Arc",
            viewportZOrder = 120,
        })
    end,
}
