-- Haul Chassis calibrated muzzle points, relative to the Tadpole actor and
-- aim axes in centimetres. All four logical slots share forward=350 and up=0;
-- both right-side slots sit at right +150, both left-side at right -150.
return require("content.weapon_slots.chassis_standard")({
    rightForward = 350, leftForward = 350,
    rightInner = 150, rightOuter = 150,
    leftInner = -150, leftOuter = -150,
})
