-- Sound-cue wiring file. Projectile definitions declare logical sound IDs;
-- this file maps those IDs to concrete game audio assets.
return {
    ["feedback_resonator.charge_loop"] = {
        path = "/Game/FMOD/Events/sfx/tools/sonic_resonator_axum_upgrade/axum_sonic_resonator_charging_loop.axum_sonic_resonator_charging_loop",
        -- Upgraded GC_UpgradedSonicResonatorCharge_Looping drives this parameter
        -- from 0 toward 1 for the active charge duration.
        parameters = { charge_amount = 0.0 },
        -- Opt-in audio-only ramp plugin; independent from Trigger/HUD drivers.
        parameterRamp = { parameter = "charge_amount", stepSeconds = 1 / 30 },
    },
    ["feedback_resonator.fire"] = {
        path = "/Game/FMOD/Events/sfx/tools/sonic_resonator_axum_upgrade/axum_sonic_resonator_secondary_blast.axum_sonic_resonator_secondary_blast",
        -- Original GC_SonicResonator_SecondaryBlast supplies StaticValue=1.
        parameters = { charge_amount = 1.0 },
    },
}
