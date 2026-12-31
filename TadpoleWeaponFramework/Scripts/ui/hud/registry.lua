-- Ordered list of available weapon HUD providers. Add a new independent file
-- under hud_providers/ and list it here; main.lua does not know concrete UI types.
return {
    require("ui.hud.arc"),
    require("ui.hud.bars"),
}
