-- Vehicle/chassis assignments for weapon systems.
-- Current project system ID is "TadpoleWeaponFramework". A chassis omitted here,
-- unknown to the game, or listed with an empty weaponSystems table receives no
-- framework functionality (fire, HUD, audio or slot panel).
return {
    systemId = "TadpoleWeaponFramework",
    order = { "tadpole", "scout_ray", "haul", "seafrog" },
    profiles = {
        {
            id = "tadpole",
            displayName = "Tadpole",
            base = true,
            inactiveReason = "base_tadpole_no_weapon_slots",
            -- Bare Tadpole has no physical weapon slot catalog. Weapons become
            -- available only after one of the chassis profiles below is fitted.
            weaponSystems = {},
        },
        {
            id = "scout_ray",
            displayName = "Scout Ray Chassis",
            requiresDeployment = true,
            classAliases = { "BP_ScoutRay_TadpoleChassis_C", "TadpoleScoutRay_Chassis_C" },
            weaponSystems = { ["TadpoleWeaponFramework"] = true },
        },
        {
            id = "haul",
            displayName = "Haul Chassis",
            requiresDeployment = true,
            classAliases = { "BP_Haul_TadpoleChassis_C", "TadpoleHaul_Chassis_C" },
            weaponSystems = { ["TadpoleWeaponFramework"] = true },
        },
        {
            id = "seafrog",
            displayName = "Seafrog Chassis",
            requiresDeployment = true,
            classAliases = { "BP_Seafrog_TadpoleChassis_C", "TadpoleSeafrog_Chassis_C" },
            -- Deliberately assigned to no weapon system at this time.
            weaponSystems = {},
        },
    },
}
