-- 蝌蚪号武器框架 (TadpoleWeaponFramework) 0.50.0 defaults.
-- No projectile or weapon parameters live here.
return {
    Enabled = true,
    FireKey = "LeftMouseButton",
    CycleKey = "X",
    PrimaryPresetKeys = { "One", "Two", "Three", "Four" },
    SecondaryFireKey = "CapsLock",
    LogLevel = 1,

    -- Launch physics only: projectiles opt in before the carrier world velocity
    -- is added to their own velocity. This is not a projectile tuning value.
    CarrierVelocityScale = 1.0,
    -- One-shot launch velocity added along carrier forward, in m/s. 12.5 is
    -- the velocity gained by OmniManeuver's default 25 m/s^2 over 0.5 s.
    -- 0 disables. This is launch kinematics, not a projectile property.
    LaunchForwardBoostMetersPerSecond = 12.5,

    -- Upper bound for straight-line travel; 0 disables. The projectile keeps a
    -- shorter lifespan already assigned by the native launch/provider.
    ProjectileMaxTravelMeters = 150.0,

    -- Physical slot management modal (independent checkbox per hardpoint).
    SlotPanelModifier = "Ctrl",
    SlotPanelKey = "U",

    -- Aim assist toggle and screen-reticle cone. The toggle starts disabled.
    AimAssistModifier = "Ctrl",
    AimAssistKey = "F",
    AimAssistHalfAngleDegrees = 1.0,

    -- Generic crosshair arc HUD; no projectile values live here.
    HudEnabled = true,
    HudStyle = "Arc",
    HudOpacity = 0.86,
    HudSegmentCount = 12,
    HudArcSpanDegrees = 64,
    HudRadius = 290,       -- 116 * 2.5: archived arc radius before the continuous-mask migration
    HudTrackSpacing = 45,  -- (134 - 116) * 2.5
    HudMaxTracks = 2,
    HudProgressStepSegments = 2,
    HudSegmentWidth = 5,
    HudSegmentHeight = 14,
    -- Native UProgressBar style (HudStyle="Bars"): screen-side stacks above
    -- the crosshair horizontal line, ordered top-to-bottom by trackIndex.
    HudBarWidth = 128,
    HudBarHeight = 10,
    -- Distance from the crosshair vertical centreline to each bar's nearest edge.
    HudBarSideGap = 180,
    HudBarTopAboveCrosshair = 64,
    HudBarRowSpacing = 18,
}
