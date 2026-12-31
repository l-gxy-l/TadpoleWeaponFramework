package.path = "TadpoleWeaponFramework/Scripts/?.lua;TadpoleWeaponFramework/?.lua;" .. package.path

local Contract = require("framework.kernel.projectile_contract")
local Policy = require("framework.kernel.aim_motion_policy")
local Trigger = require("framework.kernel.trigger")
local WeaponRuntime = require("framework.runtime.weapon_runtime")
local ContinuousRuntime = require("framework.runtime.continuous_runtime")
local ThermalRuntime = require("framework.runtime.thermal_runtime")
local WeaponInstance = require("framework.kernel.weapon_instance")

local function expectError(fn, pattern)
    local ok, err = pcall(fn); assert(not ok and tostring(err):find(pattern,1,true), tostring(err))
end

-- Contract v3 accepts old v2 Providers and adds continuous lifecycle.
local v2 = Contract.normalize({ contractVersion=2, projectileKind="custom", id="author.mod:v2", trigger={kind="auto",intervalSeconds=.2}, provider={fire=function() return {ok=true} end} })
assert(v2.contractVersion == 2 and v2.aimMotion.policy == "direct")
local continuousManifest = { contractVersion=3, projectileKind="custom", id="author.mod:beam",
    trigger={kind="continuous"}, thermal={model="perSecond",heatPerSecond=50,coolPerSecond=25},
    aimMotion={policy="beam"}, provider={
        startContinuous=function() return {ok=true,handle={beam=1}} end, stopContinuous=function() return {ok=true} end } }
local beam = Contract.normalize(continuousManifest)
assert(beam.contractVersion == 3 and beam.thermal.model == "perSecond" and beam.aimMotion.policy == "beam")
expectError(function()
    local bad={contractVersion=3,projectileKind="custom",id="author.mod:badbeam",trigger={kind="continuous"},provider={fire=function() return {ok=true} end}}
    Contract.normalize(bad)
end,"startContinuous")
expectError(function()
    local bad={contractVersion=2,projectileKind="custom",id="author.mod:oldbeam",trigger={kind="continuous"},provider={fire=function() return {ok=true} end,startContinuous=function() end,stopContinuous=function() end}}
    Contract.normalize(bad)
end,"contractVersion=3")
expectError(function()
    local bad={contractVersion=3,projectileKind="custom",id="author.mod:hotbeam",trigger={kind="continuous"},thermal={model="perShot",heatPerShot=5,coolPerSecond=25},provider={fire=function() return {ok=true} end,startContinuous=function() end,stopContinuous=function() end}}
    Contract.normalize(bad)
end,"perSecond")

-- Continuous trigger stays held without timers and releases into a distinct
-- stop_continuous action.
local trigger=Trigger.new()
local pressed=trigger:onPress(beam,10.0)
assert(pressed.action == "continuous" and trigger:isContinuousHolding() and not trigger:isAutoHolding())
assert(trigger:update(true,beam,10.1).action == "continuous_holding")
local released=trigger:update(false,beam,10.2)
assert(released.action == "stop_continuous" and released.trigger.kind == "continuous" and not trigger:isHolding())

local function tadpole()
    local world={IsValid=function() return true end}
    local movement={IsValid=function() return true end,GetVelocity=function() return {X=0,Y=0,Z=0} end}
    return {IsValid=function() return true end,GetWorld=function() return world end,GetMovementComponent=function() return movement end,
        K2_GetActorLocation=function() return {X=0,Y=0,Z=0} end,K2_GetActorRotation=function() return {Pitch=0,Yaw=0,Roll=0} end}
end
local pc={IsValid=function() return true end}
local aim={ isEnabled=function() return true end, resolve=function() return {
    hasTarget=true,status=0,targetToken=0x5151,direction={X=1,Y=0,Z=0},
    targetPosition={X=1000,Y=100,Z=0},targetVelocity={X=0,Y=80,Z=0},aimPoint={X=1000,Y=100,Z=0} } end }

-- Continuous beam path: start once, perSecond heat while firing, stop on
-- release, provider stop gets the opaque handle, and beam consumes direction
-- only.
local starts,stops={},{}
local beamDef={contractVersion=3,projectileKind="custom",id="author.mod:beam",displayName="Beam",
    trigger={kind="continuous"},thermal={model="perSecond",heatPerSecond=50,coolPerSecond=25},
    aimMotion={policy="beam"},
    provider={describeAimMotion=function() return {baseSpeedCentimetersPerSecond=1000,inheritsCarrierVelocity=false} end,
        fire=function() error("continuous beam must not call discrete fire") end,
        startContinuous=function(ctx) starts[#starts+1]=ctx; return {ok=true,handle=77} end,
        stopContinuous=function(ctx) stops[#stops+1]=ctx; return {ok=true} end}}
local inst=WeaponInstance.new(beamDef,{id="right",anchor={forward=100,right=0,up=0}},{id="inner",offset={}},1,nil,"scout_ray")
local now=100.0
local timers={}
local thermal=ThermalRuntime.new({now=function() return now end,schedule=function(ms,cb) timers[#timers+1]={ms=ms,cb=cb}; return true end})
local runtime=WeaponRuntime.new({settings={Enabled=true,CarrierVelocityScale=1,LaunchForwardBoostMetersPerSecond=10,ProjectileMaxTravelMeters=0},
    hudService={request=function() end,release=function() end},audioPlayer={},providerSignals={},log=function() end,aimAssist=aim})
runtime.thermalRuntime=thermal
local continuous=ContinuousRuntime.new({weaponRuntime=runtime,now=function() return now end,log=function() end})
runtime.continuousRuntime=continuous
thermal.onEvent=function(target,event,at) if event=="thermal_overheated" and continuous:isActive(target) then continuous:overheat(target,at) end end
thermal.onReady=function(target,at) continuous:resume(target,at) end

runtime:handlePressDecision(inst,"right_primary",tadpole(),pc,now)
assert(#starts==1 and continuous:isActive(inst), "continuous press did not start one Provider handle")
local first=starts[1]
assert(first.aimPolicy=="beam" and first.aimDirection.X==1 and first.aimDirection.Y==0
    and first.aimTargetToken==nil and first.guidedTarget==nil and first.trigger.kind=="continuous")
assert(first.launchForwardBoostCentimetersPerSecond==1000 and first.aimMotionProfile.baseSpeedCentimetersPerSecond==1000)
local hot=thermal:getState(inst,now+1.0)
assert(hot.firing and hot.ratePerSecond==50 and hot.heat==50, "perSecond heat did not accumulate continuously")

-- Overheat stops the native/provider handle while keeping the physical hold.
now=now+3.0 -- 150 heat-rate*time past 100% capacity; thermal saw 1s already.
local overheated=thermal:getState(inst,now)
assert(overheated.locked and not continuous:isActive(inst) and continuous:isHolding(inst) and #stops==1
    and stops[1].continuousHandle==77 and stops[1].stopReason=="overheated", "overheat did not stop continuous carrier")

-- Cooling to zero resumes the same still-held channel once.
now=now+10.0
local cooled=thermal:getState(inst,now)
assert(not cooled.locked and #starts==2 and continuous:isActive(inst), "thermal ready did not resume held continuous weapon")

-- Physical release stops the resumed handle and transitions heat to cooling.
local update=inst.trigger:update(false,inst.triggerDefinition,now)
assert(update.action=="stop_continuous")
continuous:stop(inst,"released",now)
assert(#stops==2 and stops[2].continuousHandle==77 and stops[2].stopReason=="released" and not continuous:isHolding(inst))
local cooling=thermal:getState(inst,now)
assert(not cooling.firing and cooling.ratePerSecond<=0, "continuous release did not enter cooling")

-- Guided v3: framework supplies the native target token/kinematics but does
-- not calculate direct-fire lead. Native guidance Provider owns steering.
local guidedCtx
local guidedDef={contractVersion=3,projectileKind="custom",id="author.mod:missile",displayName="Missile",trigger={kind="instant"},
    aimMotion={policy="guided"},provider={describeAimMotion=function() return {baseSpeedCentimetersPerSecond=500,inheritsCarrierVelocity=false} end,
        fire=function(ctx) guidedCtx=ctx; return {ok=true,handle={missile=1}} end}}
local missile=WeaponInstance.new(guidedDef,{id="right",anchor={forward=0,right=0,up=0}},{id="outer",offset={}},2,nil,"scout_ray")
local guidedRuntime=WeaponRuntime.new({settings={Enabled=true,CarrierVelocityScale=0,LaunchForwardBoostMetersPerSecond=0,ProjectileMaxTravelMeters=0},
    hudService={},audioPlayer={},providerSignals={},log=function() end,aimAssist=aim})
local fired=guidedRuntime:fireInstance(missile,tadpole(),pc,200.0,"test",{kind="instant"})
assert(fired.ok and guidedCtx.aimPolicy=="guided" and guidedCtx.aimLeadSeconds==0,
    "guided Provider received framework direct lead")
assert(guidedCtx.aimTargetToken==0x5151 and guidedCtx.guidedTarget.token==0x5151
    and guidedCtx.guidedTarget.position.X==1000 and guidedCtx.guidedTarget.velocity.Y==80,
    "guided Provider did not receive native target handle/kinematics")
assert(guidedCtx.aimDirection.X==1 and guidedCtx.aimDirection.Y==0, "guided initial direction was not raw slot direction")

print("PASS Provider v3: continuous start/stop lifecycle, perSecond overheat/resume, beam direction-only and guided target handle")
