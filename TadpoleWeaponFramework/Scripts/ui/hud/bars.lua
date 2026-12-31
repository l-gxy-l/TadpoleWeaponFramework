-- Registered provider: native horizontal ProgressBars on left/right side stacks.
return {
    id = "bars", label = "侧栏进度条", settingValue = "侧栏进度条", order = 20, enabled = true,
    nativeContinuous = true,
    create = function(env)
        local config, settings = env.config, env.settings
        local BarHud = require("ui.hud.bar_hud")
        return BarHud.new({
            enabled = false, opacity = settings.HudOpacity or 0.86,
            maxTracks = config.HudMaxTracks or 2,
            progressStepSegments = settings.HudProgressStepSegments or 2,
            segmentCount = config.HudSegmentCount,
            barWidth = config.HudBarWidth or 128,
            barHeight = config.HudBarHeight or 10,
            sideGap = config.HudBarSideGap or 180,
            topAboveCrosshair = config.HudBarTopAboveCrosshair or 64,
            rowSpacing = config.HudBarRowSpacing or 18,
            viewportZOrder = 120,
        })
    end,
}
