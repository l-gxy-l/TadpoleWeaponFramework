-- Channels target every WeaponInstance mounted on their scope.
-- all: fire every eligible instance; index: fixed physical ordinal.
-- activationRole selects the independent panel column that authorizes a shot.
return {
    {
        -- Historical ids are retained for public compatibility, but primary/
        -- secondary shortcuts now drive every enabled slot on both sides.
        id = "right_primary",
        mode = "all",
        activationRole = "primary",
        enabled = true,
        usePrimaryKeys = true,
    },
    {
        id = "right_salvo",
        mode = "all",
        activationRole = "primary",
        enabled = true,
    },
    {
        id = "right_secondary",
        mode = "all",
        activationRole = "secondary",
        enabled = true,
        useSecondaryKeys = true,
    },
    {
        id = "left_primary",
        mount = "left",
        mode = "all",
        activationRole = "primary",
        enabled = false,
    },
}
