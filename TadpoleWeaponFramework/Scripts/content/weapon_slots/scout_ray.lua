-- Scout Ray Chassis calibrated muzzle points, relative to the Tadpole actor
-- and aim axes in centimetres. All four points share forward=300; inner/outer
-- pairs sit on the right at +120/+250 and mirrored on the left at -120/-250.
return require("content.weapon_slots.chassis_standard")({
    rightForward = 300, leftForward = 300,
    rightInner = 120, rightOuter = 250,
    leftInner = -120, leftOuter = -250,
})
