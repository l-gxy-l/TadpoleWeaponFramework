-- Feedback Resonator charge effect: hold 1 second and expose HUD progress.
return {
    id = "feedback_resonator.charge",
    trigger = {
        kind = "hold_required",
        holdSeconds = 1.0,
    },
    hud = {
        getState = function(context)
            local trigger = context.trigger
            return {
                visible = context.isHolding == true,
                value = trigger and trigger.normalized or 0,
                ready = trigger and trigger.ready == true or false,
            }
        end,
    },
}
