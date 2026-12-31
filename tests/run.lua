package.path = "TadpoleWeaponFramework/Scripts/?.lua;" .. package.path

local Registry = require("framework.kernel.registry")
local Loadout = require("framework.kernel.loadout")
local InputRouter = require("framework.kernel.input_router")
local Trigger = require("framework.kernel.trigger")
local Layout = require("ui.hud.layout")
local SlotDeclarations = require("content.weapon_slots")
local InstallationDeclarations = require("content.installations")
local Mounts = SlotDeclarations.hosts.scout_ray
local Installations = InstallationDeclarations.byHost
local ChargeEffects = require("content.charge_effects")
local ProjectileBindings = require("content.projectiles.index")
local AudioCues = require("content.audio_cues")

local passed, failed = 0, 0
local function test(name, body)
    local ok, err = xpcall(body, debug.traceback)
    if ok then passed = passed + 1; print("PASS " .. name)
    else failed = failed + 1; print("FAIL " .. name .. "\n" .. tostring(err)) end
end
local function equal(actual, expected, message)
    if actual ~= expected then error(string.format("%s: expected %s, got %s", message or "equal", tostring(expected), tostring(actual)), 2) end
end
local function near(actual, expected, message)
    if math.abs(actual - expected) > 0.000001 then error(string.format("%s: expected %.8f, got %.8f", message or "near", expected, actual), 2) end
end
local function expectError(body, pattern)
    local ok, err = pcall(body)
    if ok then error("expected an error", 2) end
    if pattern and not tostring(err):find(pattern, 1, true) then error("unexpected error: " .. tostring(err), 2) end
end
local function definition(id, trigger, fire)
    local d={ contractVersion=2, projectileKind="custom", id=id, displayName=id,
        trigger=trigger or {kind="instant"}, provider={fire=fire or function() return {ok=true} end} }
    if id=="feedback_resonator" then d.chargeEffects={"feedback_resonator.charge"} end
    return d
end
local function twinFeedbackSetup()
    local right=Mounts[1]
    local mounts = { {
        id="right", enabled=true, capacity=2, anchor={forward=right.anchor.forward,right=right.anchor.right,up=right.anchor.up},
        hardpoints=right.hardpoints,
    } }
    local bindings = {
        {mount="right",hardpoint="inner",weapon="feedback_resonator",chargeEffect="feedback_resonator.charge",enabled=true},
        {mount="right",hardpoint="outer",weapon="feedback_resonator",chargeEffect="feedback_resonator.charge",enabled=true},
    }
    return mounts,bindings
end

test("registry validates Providers and rejects inventory fields in projectile manifests", function()
    local r = Registry.new(); r:register(definition("alpha"))
    expectError(function() r:register({contractVersion=2,projectileKind="custom",id="bad",trigger={kind="instant"},provider={}}) end, "fire(context)")
    expectError(function() r:register({id="legacy",provider={fire=function() end}}) end, "contractVersion=2")
    expectError(function() r:register(definition("bad2",{kind="hold_required",holdSeconds=0})) end, "holdSeconds > 0")
    expectError(function() r:register(definition("bad_auto",{kind="auto",intervalSeconds=0})) end, "intervalSeconds > 0")
    local withItem=definition("bad_item"); withItem.itemTypeNames={"DA_Test_A"}
    expectError(function() r:register(withItem) end, "belongs to projectile modules")
end)

test("placeholder module ledger registers one module per Provider without inventory", function()
    local Modules=require("framework.kernel.projectile_modules")
    local r=Registry.new(); r:register(definition("feedback_resonator")); r:register(definition("author.mod:orb"))
    local modules=Modules.new(r)
    equal(#modules:list(),0,"no modules before registration")
    local first=modules:registerPlaceholder("feedback_resonator",1)
    equal(first.kind,"placeholder"); equal(first.count,1)
    modules:registerPlaceholder("author.mod:orb",1)
    local counts=modules:counts(); equal(counts.feedback_resonator,1); equal(counts["author.mod:orb"],1)
    equal(#modules:list(),2); equal(modules:list()[2].kind,"placeholder","presentation is a copy")
    expectError(function() modules:registerPlaceholder("missing.mod:orb",1) end,"unknown projectile provider")
    expectError(function() modules:registerPlaceholder("feedback_resonator",1) end,"already registered")
end)

test("chassis slot inventories define 4x1 Ray and 2x1 Haul cells and drive the active catalog/loadout", function()
    local ChassisInventory=require("framework.kernel.chassis_slot_inventory")
    local SlotCatalog=require("framework.host.slot_catalog")
    local declarations=require("content.chassis_slot_inventories")
    local inventory=ChassisInventory.new(declarations)
    local physical=SlotCatalog.new(SlotDeclarations)
    local ray=inventory:snapshot("scout_ray")
    equal(ray.shape.width,4); equal(ray.shape.height,1); equal(#ray.items,4)
    for index,item in ipairs(ray.items) do equal(item.width,1); equal(item.height,1); equal(item.kind,"weapon_slot_placeholder") end
    local rayCatalog=inventory:catalogFor(physical,"scout_ray")
    equal(#rayCatalog.rows,4); equal(#rayCatalog.mounts,2)
    equal(rayCatalog.rows[1].key,"scout_ray:right:inner"); equal(rayCatalog.rows[2].key,"scout_ray:right:outer")
    equal(rayCatalog.rows[3].key,"scout_ray:left:inner"); equal(rayCatalog.rows[4].key,"scout_ray:left:outer")
    equal(rayCatalog.rows[1].panelIndex,1); equal(rayCatalog.rows[2].panelIndex,2)
    equal(rayCatalog.rows[3].panelIndex,1); equal(rayCatalog.rows[4].panelIndex,2)

    local haul=inventory:snapshot("haul")
    equal(haul.shape.width,2); equal(haul.shape.height,1); equal(#haul.items,2)
    equal(haul.items[1].id,"left"); equal(haul.items[1].slotKey,"haul:left:outer")
    equal(haul.items[2].id,"right"); equal(haul.items[2].slotKey,"haul:right:outer")
    local haulCatalog=inventory:catalogFor(physical,"haul")
    equal(#haulCatalog.rows,2); equal(haulCatalog.rows[1].key,"haul:left:outer"); equal(haulCatalog.rows[2].key,"haul:right:outer")
    equal(haulCatalog.rows[1].panelIndex,1); equal(haulCatalog.rows[2].panelIndex,1)
    equal(haulCatalog.rows[1].hardpoint.trackIndex,2,"right outer retains HUD track 2")
    equal(haulCatalog.rows[2].hardpoint.trackIndex,2,"left outer retains HUD track 2")

    local r=Registry.new(); r:register(definition("feedback_resonator")); r:register(definition("protonbarrage:proton_barrage"))
    local bindings={
        {mount="right",hardpoint="outer",weapon="feedback_resonator",chargeEffect="feedback_resonator.charge",enabled=true},
        {mount="left",hardpoint="outer",weapon="protonbarrage:proton_barrage",enabled=true},
    }
    local instances=Loadout.build(haulCatalog.mounts,r,{feedback_resonator=1,["protonbarrage:proton_barrage"]=1},ChargeEffects,bindings,"haul")
    equal(#instances,2)
    equal(instances[1].slotKey,"haul:left:outer"); equal(instances[1].definition.id,"protonbarrage:proton_barrage")
    equal(instances[2].slotKey,"haul:right:outer"); equal(instances[2].definition.id,"feedback_resonator")
    equal(instances[1].spawnOffset.forward,350); equal(instances[1].spawnOffset.right,-150)
    equal(instances[2].spawnOffset.forward,350); equal(instances[2].spawnOffset.right,150)

    local changes={}; inventory.onChanged=function(host,cell,on) changes[#changes+1]={host,cell,on} end
    assert(inventory:setOccupied("haul","right",false))
    equal(inventory:count("haul"),1); equal(inventory:catalogFor(physical,"haul").rows[1].key,"haul:left:outer")
    equal(changes[1][1],"haul"); equal(changes[1][2],"right"); equal(changes[1][3],false)
    assert(inventory:setOccupied("haul","left",false))
    equal(inventory:count("haul"),0); equal(#inventory:catalogFor(physical,"haul").rows,0)
    assert(inventory:setOccupied("haul","left",true)); assert(inventory:setOccupied("haul","right",true))
    local restored=inventory:catalogFor(physical,"haul")
    equal(#restored.rows,2); equal(restored.rows[1].key,"haul:left:outer"); equal(restored.rows[2].key,"haul:right:outer")
end)

test("host installations separate Scout slot 1 from Haul slot 2 while physical layout stays shared", function()
    local r = Registry.new(); r:register(definition("feedback_resonator"))
    equal(SlotDeclarations.hosts.scout_ray, Mounts)
    equal(#SlotDeclarations.hosts.scout_ray, #SlotDeclarations.hosts.haul, "same physical style")
    if SlotDeclarations.hosts.scout_ray == SlotDeclarations.hosts.haul then error("Scout and Haul must own separate slot tables") end
    equal(#SlotDeclarations.hosts.tadpole, 0, "bare Tadpole has no physical slots")
    equal(#SlotDeclarations.hosts.seafrog, 0, "Seafrog has no physical slots")
    local scout = Loadout.build(Mounts, r, {feedback_resonator=2}, ChargeEffects, Installations.scout_ray, "scout_ray")
    equal(#scout, 1, "two installed copies must not duplicate feedback into another slot")
    equal(scout[1].id, "scout_ray.right.inner:feedback_resonator")
    equal(scout[1].slotKey, "scout_ray:right:inner")
    equal(scout[1].trackIndex, 1)
    equal(scout[1].spawnOffset.forward, 300); equal(scout[1].spawnOffset.right, 120)
    equal(scout[1].chargeEffect.id, "feedback_resonator.charge")
    local haul = Loadout.build(SlotDeclarations.hosts.haul, r, {feedback_resonator=2}, ChargeEffects, Installations.haul, "haul")
    equal(#haul, 1)
    equal(haul[1].id, "haul.right.outer:feedback_resonator")
    equal(haul[1].slotKey, "haul:right:outer")
    equal(haul[1].trackIndex, 2, "outer physical slot uses outer HUD track even when slot 1 is empty")
    equal(haul[1].spawnOffset.forward, 350, "Haul outer forward calibration"); equal(haul[1].spawnOffset.right, 150)
    equal(SlotDeclarations.hosts.scout_ray[1].anchor.forward, 300, "Scout right mount forward offset")
    equal(SlotDeclarations.hosts.scout_ray[1].anchor.right, 120, "Scout right inner muzzle")
    equal(SlotDeclarations.hosts.scout_ray[1].hardpoints[2].offset.right, 130, "outer minus inner = +250 - +120")
    equal(SlotDeclarations.hosts.scout_ray[2].anchor.forward, 300, "Scout left mount shares forward=300")
    equal(SlotDeclarations.hosts.scout_ray[2].anchor.right, -120, "Scout left inner muzzle")
    equal(SlotDeclarations.hosts.scout_ray[2].hardpoints[2].offset.right, -130, "left outer 250 cm is mirrored")
    equal(SlotDeclarations.hosts.haul[2].anchor.forward, 350, "Haul disabled left slots share forward=350")
    equal(SlotDeclarations.hosts.haul[1].anchor.right, 150, "Haul right inner is +150")
    equal(SlotDeclarations.hosts.haul[1].hardpoints[2].offset.right, 0, "Haul right outer shares +150")
    equal(SlotDeclarations.hosts.haul[2].anchor.right, -150, "Haul left inner is -150")
    equal(SlotDeclarations.hosts.haul[2].hardpoints[2].offset.right, 0, "Haul left outer shares -150")
    assert(#Installations.tadpole == 0 and #Installations.seafrog == 0)
    local twin, twinBindings = twinFeedbackSetup()
    local instances = Loadout.build(twin, r, {feedback_resonator=2}, ChargeEffects, twinBindings, "scout_ray")
    equal(#instances, 2)
    equal(instances[1].id, "scout_ray.right.inner:feedback_resonator")
    equal(instances[2].id, "scout_ray.right.outer:feedback_resonator")
    equal(instances[1].trackIndex, 1)
    equal(instances[2].trackIndex, 2)
    if instances[1].trigger == instances[2].trigger then error("instances share trigger state") end
    equal(instances[2].spawnOffset.right, 250)
    equal(instances[2].spawnOffset.forward, 300)
end)

test("loadout consumes installed counts and leaves unused hardpoints empty", function()
    local r = Registry.new(); r:register(definition("feedback_resonator"))
    local instances = Loadout.build(Mounts, r, {feedback_resonator=1}, ChargeEffects, Installations.scout_ray, "scout_ray")
    equal(#instances, 1)
    equal(instances[1].hardpointId, "inner")
    equal(#Loadout.build(Mounts, r, {}, ChargeEffects, Installations.scout_ray, "scout_ray"), 0)
end)

test("weapon instance forwards only its own context and tracks fire count", function()
    local received
    local r = Registry.new(); r:register(definition("feedback_resonator", nil, function(ctx) received=ctx; return {ok=true} end))
    local inst = Loadout.build(Mounts, r, {feedback_resonator=1}, ChargeEffects, Installations.scout_ray, "scout_ray")[1]
    local ctx = {weaponInstance=inst, marker="owner"}
    equal(inst:fire(ctx).ok, true)
    equal(received, ctx)
    equal(inst.fireCount, 1)
end)

test("framework itself imposes no cooldown timer", function()
    local d = definition("feedback_resonator")
    local r = Registry.new(); r:register(d)
    local inst = Loadout.build(Mounts, r, {feedback_resonator=1}, ChargeEffects, Installations.scout_ray, "scout_ray")[1]
    equal(inst:fire({now=10.0}).ok,true)
    equal(inst:fire({now=10.0}).ok,true)
    equal(inst.fireCount,2)
end)

test("primary and secondary channels fire every enabled slot and expose no cycle operation", function()
    local r = Registry.new(); r:register(definition("feedback_resonator"))
    local twin,twinBindings=twinFeedbackSetup()
    local instances = Loadout.build(twin, r, {feedback_resonator=2}, ChargeEffects, twinBindings, "scout_ray")
    local router = InputRouter.new({
        {id="primary",mount="right",mode="all",activationRole="primary",enabled=true},
        {id="secondary",mount="right",mode="all",activationRole="secondary",enabled=true},
        {id="legacy",mount="right",mode="selected",enabled=true},
    })
    router:setInstanceFilter(function() return true end,"primary")
    router:setInstanceFilter(function() return true end,"secondary")
    local primary=router:resolve("primary",instances)
    equal(#primary,2,"primary hotkey fires all primary-enabled slots")
    equal(primary[1].hardpointId,"inner"); equal(primary[2].hardpointId,"outer")
    equal(#router:resolve("secondary",instances),2,"secondary hotkey uses the same all-fire rule")
    equal(#router:resolve("legacy",instances),0,"removed selected mode fails closed")
    equal(router.cycle,nil,"cycling API is removed"); equal(router.selectedId,nil,"selection API is removed")
end)

test("per-instance triggers stay independent during simultaneous holds", function()
    local a, b = Trigger.new(), Trigger.new()
    local def = definition("hold", {kind="hold_required",holdSeconds=1})
    equal(a:onPress(def,10).action,"holding"); equal(b:onPress(def,10).action,"holding")
    equal(a:update(false,def,10.5).reason,"insufficient_hold")
    equal(b:update(true,def,11).event,"ready")
    equal(b:update(false,def,11.2).action,"fire")
end)

test("instant fires on press; charging policies use full-or-cancel release", function()
    local c = Trigger.new(); local instant=definition("instant")
    equal(c:onPress(instant,0).action,"fire"); equal(c:isHolding(),false)
    local optional=definition("optional",{kind="hold_optional",fullChargeSeconds=2})
    c:onPress(optional,0); local early=c:update(false,optional,0.5)
    equal(early.action,"cancel"); equal(early.reason,"insufficient_hold")
    c:onPress(optional,10); equal(c:update(true,optional,11).action,"holding")
    local full=c:update(false,optional,12)
    equal(full.action,"fire"); equal(full.trigger.ready,true)
end)

test("auto fires immediately then on event-driven cadence; release and restart invalidate stale timers", function()
    local AutoFireRuntime=require("framework.runtime.auto_fire_runtime")
    local autoDef=definition("automatic",{kind="auto",intervalSeconds=.25})
    local registry=Registry.new(); registry:register(autoDef)
    local inst={id="auto",attached=true,trigger=Trigger.new(),triggerDefinition=autoDef}
    local calls,timers={},{}
    local now=10.0
    local weaponRuntime={fireAutoShot=function(_,target,tad,pc,at,info)
        calls[#calls+1]={target=target,tad=tad,pc=pc,at=at,info=info}; return {ok=true}
    end}
    local auto=AutoFireRuntime.new({weaponRuntime=weaponRuntime,now=function() return now end,
        schedule=function(ms,callback) timers[#timers+1]={ms=ms,due=now+ms/1000,callback=callback}; return true end})
    local decision=inst.trigger:onPress(autoDef,now)
    equal(decision.action,"auto"); equal(decision.source,"press"); equal(decision.trigger.intervalSeconds,.25)
    assert(auto:start(inst,"right_primary","tad","pc",now))
    equal(#calls,1,"first shot is synchronous with press"); equal(calls[1].at,10.0); equal(calls[1].info.kind,"auto")
    equal(#timers,1); equal(timers[1].ms,250); near(timers[1].due,10.25)
    now=10.25; local first=table.remove(timers,1); first.callback()
    equal(#calls,2,"due callback fires one shot"); equal(calls[2].at,10.25); equal(#timers,1); near(timers[1].due,10.50)
    now=10.26; local stop=inst.trigger:update(false,autoDef,now)
    equal(stop.action,"stop"); equal(stop.reason,"released"); equal(stop.trigger.kind,"auto")
    assert(auto:stop(inst,"released")); equal(#timers,1,"already queued timer can only be invalidated")
    now=10.50; timers[1].callback(); timers={}; equal(#calls,2,"stale timer must not fire after release")
    -- A stale callback from an earlier hold must not steal the cadence of a
    -- newer hold on the same instance.
    now=20.0; inst.trigger:onPress(autoDef,now); assert(auto:start(inst,"right_primary","tad","pc",now)); equal(#calls,3)
    now=20.05; inst.trigger:update(false,autoDef,now); auto:stop(inst,"released")
    now=20.10; inst.trigger:onPress(autoDef,now); assert(auto:start(inst,"right_primary","tad","pc",now)); equal(#calls,4)
    now=20.25; local stale=table.remove(timers,1); stale.callback(); equal(#calls,4,"old generation no-op during new hold")
    equal(#timers,1); near(timers[1].due,20.35,"new hold keeps its own next due time")
    now=20.35; timers[1].callback(); timers={}; equal(#calls,5,"new hold cadence continues")
    now=20.40; inst.trigger:update(false,autoDef,now); auto:stop(inst,"released")
end)

test("thermal profiles belong to auto projectiles and cannot set framework capacity", function()
    local ThermalProfile=require("framework.kernel.thermal_profile")
    local shot=ThermalProfile.normalize({model="perShot",heatPerShot=1.83,coolPerSecond=20},"auto.mod:shot")
    equal(shot.model,"perShot"); near(shot.heatPerShot,1.83); near(shot.coolPerSecond,20); equal(shot.capacity,nil)
    local beam=ThermalProfile.normalize({model="perSecond",heatPerSecond=12.5,coolPerSecond=20},"auto.mod:beam")
    equal(beam.model,"perSecond"); near(beam.heatPerSecond,12.5); equal(beam.heatPerShot,nil)
    expectError(function() ThermalProfile.normalize({model="perShot",heatPerShot=1,coolPerSecond=2,capacity=100},"x:capacity") end,"framework-owned")
    expectError(function() ThermalProfile.normalize({model="perShot",heatPerShot=1,heatPerSecond=2,coolPerSecond=2},"x:both") end,"cannot also declare")
    expectError(function() ThermalProfile.normalize({model="perSecond",heatPerShot=2,coolPerSecond=2},"x:wrong") end,"cannot also declare")
    expectError(function() ThermalProfile.normalize({model="perShot",coolPerSecond=2},"x:missing") end,"needs heatPerShot")
    local r=Registry.new()
    local instant=definition("bad_heat_instant",{kind="instant"}); instant.thermal={model="perShot",heatPerShot=1,coolPerSecond=2}
    expectError(function() r:register(instant) end,"requires trigger.kind='auto'")
    local auto=definition("valid_auto_heat",{kind="auto",intervalSeconds=.2})
    auto.thermal={model="perShot",heatPerShot=1.83,coolPerSecond=20}
    local stored=r:register(auto); equal(stored.thermal.model,"perShot"); equal(stored.thermal.capacity,nil)
end)

test("perShot thermal uses framework capacity override and holds heat between shots while firing", function()
    local ThermalRuntime=require("framework.runtime.thermal_runtime")
    local Profile=require("framework.kernel.thermal_profile")
    local now,timers,readyCount=0.0,{},0
    local profile=Profile.normalize({model="perShot",heatPerShot=40,coolPerSecond=20},"auto.mod:shot")
    local inst={id="shot",thermalProfile=profile}
    local runtime=ThermalRuntime.new({now=function() return now end,capacityFor=function() return 80 end,
        schedule=function(ms,callback) timers[#timers+1]={due=now+ms/1000,callback=callback}; return true end})
    runtime.onReady=function() readyCount=readyCount+1 end
    assert(runtime:allowsFire(inst,0)); near(runtime:getState(inst,0).heat,0)
    assert(runtime:recordShot(inst,0)); near(runtime:getState(inst,0).heat,40)
    now=.2; assert(runtime:recordShot(inst,.2)); near(runtime:getState(inst,.2).heat,80,"between-shot time must not cool or heat")
    local full=runtime:getState(inst,.2); near(full.capacity,80); assert(full.locked and not full.firing and full.ratePerSecond==-20)
    now=.4; local cooling=runtime:getState(inst,.4); near(cooling.heat,76,"module heat rates stay relative to framework capacity")
    assert(not runtime:allowsFire(inst,.4)); assert(runtime:recordShot(inst,.4)==false,"locked shot is rejected before adding heat")
end)

test("thermal perShot default capacity clamps at full then one cooling timer restores held fire only", function()
    local ThermalRuntime=require("framework.runtime.thermal_runtime")
    local Profile=require("framework.kernel.thermal_profile")
    local now,timers,events,readyCount=0.0,{},{},0
    local profile=Profile.normalize({model="perShot",heatPerShot=40,coolPerSecond=20},"auto.mod:shot")
    local inst={id="shot",thermalProfile=profile}
    local runtime=ThermalRuntime.new({now=function() return now end,
        schedule=function(ms,callback) timers[#timers+1]={ms=ms,due=now+ms/1000,callback=callback}; return true end})
    runtime.onEvent=function(_,event) events[#events+1]=event end
    runtime.onReady=function() readyCount=readyCount+1 end
    assert(runtime:recordShot(inst,0)); now=.2; assert(runtime:recordShot(inst,.2)); now=.4; assert(runtime:recordShot(inst,.4))
    local s=runtime:getState(inst,.4); near(s.capacity,100,"framework default capacity is 100%"); near(s.heat,100,"third shot clamps to full")
    assert(s.locked and not s.firing and s.ratePerSecond==-20,"full shot locks and begins cooling immediately")
    assert(not runtime:allowsFire(inst,.4)); equal(#timers,1); equal(timers[1].ms,5000)
    now=2.0; s=runtime:getState(inst,2.0); near(s.heat,68,"cooling integrates at 20%/s"); assert(s.locked); assert(not runtime:allowsFire(inst,2.0))
    now=5.39; s=runtime:getState(inst,5.39); near(s.heat,.2); assert(s.locked)
    now=5.40; timers[1].callback(); s=runtime:getState(inst,5.40)
    near(s.heat,0); assert(not s.locked and not s.firing and s.ratePerSecond==0)
    equal(readyCount,1,"zero unlock wake fires exactly once")
    local sawOverheat,sawReady=false,false
    for _,event in ipairs(events) do if event=="thermal_overheated" then sawOverheat=true elseif event=="thermal_ready" then sawReady=true end end
    assert(sawOverheat and sawReady)
    now=6.0; timers={}; assert(runtime:allowsFire(inst,6.0))
    assert(runtime:recordShot(inst,6.0)); s=runtime:getState(inst,6.0); near(s.heat,40); assert(s.firing)
    now=7.0; assert(runtime:stopFiring(inst,7.0,"released")); s=runtime:getState(inst,7.0)
    near(s.heat,40); assert(not s.firing and s.ratePerSecond==-20); equal(#timers,1); equal(timers[1].ms,2000)
    now=8.0; s=runtime:getState(inst,8.0); near(s.heat,20); now=9.0; timers[1].callback(); near(runtime:getState(inst,9.0).heat,0)
end)

test("thermal perSecond integrates heat %/s while firing and cools when stopped, with framework capacity override", function()
    local ThermalRuntime=require("framework.runtime.thermal_runtime")
    local Profile=require("framework.kernel.thermal_profile")
    local now,timers,readyCount=0.0,{},0
    local profile=Profile.normalize({model="perSecond",heatPerSecond=25,coolPerSecond=20},"auto.mod:beam")
    local inst={id="beam",thermalProfile=profile}
    local runtime=ThermalRuntime.new({now=function() return now end,capacityFor=function() return 80 end,
        schedule=function(ms,callback) timers[#timers+1]={ms=ms,due=now+ms/1000,callback=callback}; return true end})
    runtime.onReady=function() readyCount=readyCount+1 end
    assert(runtime:recordShot(inst,0)); local s=runtime:getState(inst,0)
    near(s.heat,0); assert(s.firing and s.ratePerSecond==25,"first successful auto fire starts continuous heating")
    now=1.0; s=runtime:getState(inst,1); near(s.heat,25); assert(s.firing and not s.locked)
    assert(runtime:recordShot(inst,1.0),"subsequent auto tick keeps firing"); now=2.0; near(runtime:getState(inst,2).heat,50)
    now=3.2; s=runtime:getState(inst,3.2); near(s.capacity,80); near(s.heat,80)
    assert(s.locked and not s.firing and s.ratePerSecond==-20,"heatPerSecond crossing overrides capacity locks and cools")
    assert(not runtime:allowsFire(inst,3.2)); equal(#timers,1); equal(timers[1].ms,4000,"80% / 20%/s = 4s to zero")
    now=5.2; s=runtime:getState(inst,5.2); near(s.heat,40); now=7.2; timers[1].callback(); s=runtime:getState(inst,7.2)
    near(s.heat,0); assert(not s.locked); equal(readyCount,1)
    now=8.0; assert(runtime:recordShot(inst,8.0)); now=8.5; assert(runtime:stopFiring(inst,8.5,"released")); s=runtime:getState(inst,8.5)
    near(s.heat,12.5); assert(not s.firing and s.ratePerSecond==-20); now=8.9; s=runtime:getState(inst,8.9); near(s.heat,4.5)
    now=9.125; timers={}; s=runtime:getState(inst,9.125); near(s.heat,0); assert(s.ratePerSecond==0)
end)

test("arc geometry supports crosshair-centred mirror and bottom-up fill", function()
    local cfg={segmentCount=12,radius=116,arcSpanDegrees=64,segmentWidth=5,segmentHeight=14}
    local right,left=Layout.buildSegments("right",cfg),Layout.buildSegments("left",cfg)
    equal(#right,12); equal(#left,12)
    local rc,lc=right[1].x+2.5,left[1].x+2.5
    near(-lc,rc,"mirror")
    equal(Layout.isSegmentFilled(1,12,0.5,false),false)
    equal(Layout.isSegmentFilled(7,12,0.5,false),true)
    equal(Layout.isSegmentFilled(12,12,0.5,false),true)
    equal(Layout.isSegmentFilled(1,12,0.5,true),true)
    equal(Layout.displayedFilled(0.6,12,false,2),6,"two-segment quantization")
    equal(Layout.displayedFilled(0.9,12,false,2),10,"do not fill final two segments before ready")
    equal(Layout.displayedFilled(0.9,12,true,2),12,"ready always fills all segments")
end)

test("mount descriptors reserve two right and two left hardpoints", function()
    local right,left=Mounts[1],Mounts[2]
    equal(right.id,"right"); equal(right.enabled,true); equal(right.capacity,2); equal(#right.hardpoints,2)
    equal(right.anchor.forward,300); equal(right.anchor.right,120)
    equal(left.id,"left"); equal(left.enabled,true); equal(left.capacity,2)
    equal(left.anchor.forward,300); equal(left.anchor.right,-120)
end)

test("projectile declares logical sounds and audio file attaches original events", function()
    local fb=ProjectileBindings[1]
    local effect=ChargeEffects[fb.chargeEffects[1]]
    equal(effect.trigger.kind,"hold_required")
    equal(effect.trigger.holdSeconds,1.0)
    equal(fb.sounds.chargeLoop,"feedback_resonator.charge_loop")
    equal(fb.sounds.fire,"feedback_resonator.fire")
    equal(fb.contractVersion,2,"built-in provider uses explicit contract v2")
    equal(fb.projectileKind,"vanilla","built-in feedback uses vanilla-projectile adapter kind")
    equal(type(fb.provider.fire),"function")
    equal(fb.inheritsCarrierVelocity,nil,"carrier inheritance belongs to the motion profile, not the manifest")
    local profile=fb.provider.describeAimMotion({})
    equal(profile.inheritsCarrierVelocity,true,"feedback motion profile declares carrier velocity inheritance")
    equal(effect.sounds,nil,"charge mode must not own projectile sound")
    local loopCue,fireCue=AudioCues[fb.sounds.chargeLoop],AudioCues[fb.sounds.fire]
    if not loopCue.path:find("axum_sonic_resonator_charging_loop",1,true) then error("charge cue missing") end
    if not fireCue.path:find("axum_sonic_resonator_secondary_blast",1,true) then error("fire cue missing") end
    near(loopCue.parameters.charge_amount,0.0); near(fireCue.parameters.charge_amount,1.0,"original SecondaryBlast StaticValue")
    equal(loopCue.parameterRamp.parameter,"charge_amount"); assert(loopCue.parameterRamp.stepSeconds>0,"feedback loop ramp spec")
end)

test("opt-in audio parameter ramp advances 0 to 1, stops on release and isolates stale timers", function()
    local ParameterRamp=require("framework.services.parameter_ramp")
    local now,timers,calls=0.0,{}, {}
    local component={SetParameter=function(_,name,value) calls[#calls+1]={name=name,value=value}; return true end}
    local ramp=ParameterRamp.new({now=function() return now end,stepSeconds=.1,
        schedule=function(ms,callback) timers[#timers+1]={ms=ms,due=now+ms/1000,callback=callback}; return true end})
    assert(ramp:start("loop|feedback",component,"charge_amount",1.0,.1)); equal(#calls,1); near(calls[1].value,0.0)
    equal(#timers,1); equal(timers[1].ms,100)
    now=.1; local t1=table.remove(timers,1); t1.callback(); equal(#calls,2); equal(calls[2].name,"charge_amount"); near(calls[2].value,.1)
    equal(#timers,1); near(timers[1].due,.2)
    now=.5; local t2=table.remove(timers,1); t2.callback(); near(calls[#calls].value,.5); equal(#timers,1)
    now=1.01; local t3=table.remove(timers,1); t3.callback(); near(calls[#calls].value,1.0); equal(#timers,0,"full parameter stops scheduling")
    now=2.0; assert(ramp:start("loop|feedback",component,"charge_amount",1.0,.1)); equal(#timers,1)
    now=2.05; assert(ramp:stop("loop|feedback")); local stale=table.remove(timers,1); local count=#calls; stale.callback()
    equal(#calls,count,"stopped ramp callback is a no-op"); equal(#timers,0)
end)

test("slot panel checkbox themes use readable mod-rooted fallback PNG paths", function()
    local Theme=assert(loadfile("TadpoleWeaponFramework/Scripts/ui/slot_panel/theme.lua"))()
    for _,state in ipairs({"checked","unchecked","unavailable"}) do
        local style=Theme.slotPanel.checkbox[state]
        assert(style.file:find("^ue4ss/Mods/TadpoleWeaponFramework/Textures/UI/SlotPanel/Icons/"),state)
        local relative=style.file:gsub("^ue4ss/Mods/TadpoleWeaponFramework/","",1)
        local f=assert(io.open("TadpoleWeaponFramework/"..relative,"rb"),"missing checkbox asset "..relative)
        f:close()
    end
end)

test("arc bases and masks are 8 RGBA 704x704 textures", function()
    local count=0
    for _,side in ipairs({"right","left"}) do
        for _,track in ipairs({"inner","outer"}) do
            for _,suffix in ipairs({"f00","mask"}) do
                local path=string.format("TadpoleWeaponFramework/Textures/HUD/Arc/arc_%s_%s_%s.png",side,track,suffix)
                local f=assert(io.open(path,"rb"),"missing baked frame "..path)
                local signature=f:read(8); local length=string.unpack(">I4",f:read(4)); local kind=f:read(4)
                local width,height=string.unpack(">I4I4",f:read(8)); local depth,colorType=f:read(2):byte(1,2); f:close()
                equal(signature,"\137PNG\r\n\26\n","png signature")
                equal(length,13,"IHDR length"); equal(kind,"IHDR","IHDR kind")
                equal(width,704,"texture width"); equal(height,704,"texture height")
                equal(depth,8,"8 bit channels"); equal(colorType,6,"RGBA color type")
                count=count+1
            end
        end
    end
    equal(count,8,"continuous arc texture count")
end)

test("HUD service lazily leases the configured enabled provider and releases cleanly", function()
    local Service=require("framework.services.hud_service")
    local created,updates={}, {a={},b={}}
    local function provider(id,order,enabled)
        return {id=id,settingValue=id:upper(),order=order,enabled=enabled,create=function()
            created[id]=(created[id] or 0)+1
            return {options={},update=function(_,pc,states)
                updates[id][#updates[id]+1]=states or false
                return true,id
            end}
        end}
    end
    local s=Service.new({provider("disabled",1,false),provider("b",20,true),provider("a",10,true)})
    local env={settings={HudEnabled=true,HudStyle="b",HudOpacity=.7,HudProgressStepSegments=2}}
    equal(#s.providers,2,"disabled providers excluded")
    equal(s:update(100,{},env),true,"no lease update")
    equal(created.a,nil,"no provider before request"); equal(created.b,nil,"no provider before request")
    s:request("slot1",{source="weapon_charge"}); equal(s:update(100,{value=.2},env),true)
    equal(created.b,1,"configured provider lazy create"); equal(created.a,nil,"unselected provider untouched")
    equal(#updates.b,1,"selected provider update once"); equal(s.activeId,"b","active provider")
    s:request("slot2"); s:release("slot1"); s:update(100,{value=.3},env)
    equal(s.activeId,"b","one remaining lease keeps provider active")
    s:release("slot2"); s:update(100,{value=.4},env)
    equal(s.activeId,nil,"last release collapses provider"); equal(updates.b[#updates.b],false,"collapse update is nil state")
    env.settings.HudStyle="unknown"; s:request("slot1"); s:update(100,{value=.5},env)
    equal(s.activeId,"a","unknown setting falls back to first registered enabled provider")
    equal(updates.a[#updates.a].value,.5,"fallback provider gets states")
    env.settings.HudEnabled=false; s:update(100,{value=.6},env)
    equal(s.activeId,nil,"global disable collapses provider")
end)

test("bar HUD is mirrored 180px from crosshair with rows above horizontal line", function()
    local BarHud=require("ui.hud.bar_hud")
    local h=BarHud.new({barWidth=128,barHeight=10,sideGap=180,topAboveCrosshair=64,rowSpacing=18})
    local r1,r2,l1,l2=h:_rect("right",1),h:_rect("right",2),h:_rect("left",1),h:_rect("left",2)
    equal(r1.x,180,"right nearest edge gap"); equal(r2.x,180,"right same x")
    equal(l1.x+l1.width,-180,"left nearest edge mirror"); equal(l2.x+l2.width,-180,"left same x")
    equal(r1.y,-64,"first row above line"); equal(r2.y,-46,"second row below first")
    equal(l1.y,r1.y,"left/right first row aligned"); equal(l2.y,r2.y,"left/right second row aligned")
    equal(r1.width,128,"bar width"); equal(r1.height,10,"bar height")
end)

test("primary and secondary firing roles are independent per physical slot and route separately", function()
    local Catalog=require("framework.host.slot_catalog")
    local Store=require("framework.host.slot_activation")
    local Router=require("framework.kernel.input_router")
    local c=Catalog.new(require("content.weapon_slots"))
    local scout=c:forHost("scout_ray"); local haul=c:forHost("haul")
    equal(#c.rows,8,"Scout + Haul each contribute four physical rows")
    equal(#scout.rows,4,"Scout four rows"); equal(#haul.rows,4,"Haul four rows")
    equal(#c:forHost("tadpole").rows,0); equal(#c:forHost("seafrog").rows,0)
    equal(scout.rows[1].key,"scout_ray:right:inner","host-qualified stable key")
    equal(haul.rows[1].key,"haul:right:inner","same layout remains separate host state")
    local s=Store.new(c,false)
    equal(s:isActive("scout_ray:right:inner"),true,"primary defaults active")
    equal(s:isActive("scout_ray:right:outer"),true,"independent primary active")
    equal(s:isRoleActive("scout_ray:right:inner","secondary"),false,"secondary defaults off")
    equal(s:setActive("scout_ray:right:outer",false),true); equal(s:isActive("scout_ray:right:outer"),false)
    equal(s:isActive("scout_ray:right:inner"),true,"other slot unaffected")
    equal(s:isActive("haul:right:outer"),true,"other host unaffected")
    equal(s:setSecondaryActive("scout_ray:right:outer",true),true)
    equal(s:isSecondaryActive("scout_ray:right:outer"),true)
    equal(s:isActive("scout_ray:right:outer"),false,"secondary toggle does not alter primary")
    equal(s:isSecondaryActive("scout_ray:right:inner"),false,"secondary is independent per slot")
    local r=Router.new({
        {id="all",mount="right",mode="all",activationRole="primary",enabled=true},
        {id="secondary",mount="right",mode="all",activationRole="secondary",enabled=true},
    })
    local inst={ {id="a",slotKey="scout_ray:right:inner",mountId="right"},{id="b",slotKey="scout_ray:right:outer",mountId="right"} }
    r:setInstanceFilter(function(i) return s:isRoleActive(i.slotKey,"primary") end,"primary")
    r:setInstanceFilter(function(i) return s:isRoleActive(i.slotKey,"secondary") end,"secondary")
    equal(#r:resolve("all",inst),1,"primary all excludes primary-disabled outer")
    equal(r:resolve("all",inst)[1].id,"a","remaining primary-enabled slot fires")
    equal(#r:resolve("secondary",inst),1,"secondary all excludes secondary-disabled inner")
    equal(r:resolve("secondary",inst)[1].id,"b","secondary all fires slot checked in secondary column")
    s:setSecondaryActive("scout_ray:right:inner",true)
    equal(#r:resolve("secondary",inst),2,"secondary all can fire several slots together")
    s:setActive("scout_ray:right:inner",false)
    equal(#r:resolve("all",inst),0,"all primary roles disabled is allowed")
    equal(#r:resolve("secondary",inst),2,"primary off does not remove secondary eligibility")
    s:setActive("scout_ray:right:outer",true)
    equal(r:resolve("all",inst)[1].id,"b","primary uses only its own column")
end)

test("all-fire filters dynamically while index remains a fixed physical hardpoint", function()
    local Router=require("framework.kernel.input_router")
    local active={a=true,b=true,c=true}
    local router=Router.new({
        {id="all",mount="right",mode="all",enabled=true},
        {id="one",mount="right",mode="index",index=1,enabled=true},
        {id="two",mount="right",mode="index",index=2,enabled=true},
    })
    local instances={
        {id="a",mountId="right",slotKey="right:a"},
        {id="b",mountId="right",slotKey="right:b"},
        {id="c",mountId="right",slotKey="right:c"},
    }
    router:setInstanceFilter(function(i) return active[i.id] end)
    equal(#router:resolve("all",instances),3,"all starts with three eligible slots")
    active.a=false
    local remaining=router:resolve("all",instances)
    equal(#remaining,2); equal(remaining[1].id,"b"); equal(remaining[2].id,"c","disabled slot is omitted immediately")
    equal(#router:resolve("one",instances),0,"disabled physical index 1 is empty")
    equal(router:resolve("two",instances)[1].id,"b","physical index 2 stays b, not retargeted")
    active.b=false
    equal(#router:resolve("all",instances),1,"only c remains in all-fire scope")
    equal(router:resolve("all",instances)[1].id,"c")
    equal(#router:resolve("two",instances),0,"fixed index 2 becomes empty instead of retargeting c")
    active.c=false
    equal(#router:resolve("all",instances),0,"all slots disabled is valid and resolves none")
    active.a=true
    equal(router:resolve("all",instances)[1].id,"a","re-enabled slot participates again")
    active.b,active.c=true,true
    equal(#router:resolve("all",instances),3,"no remembered selection suppresses any enabled slot")
end)

test("slot firing roles persist separately, notify with role and migrate legacy primary saves", function()
    local Catalog=require("framework.host.slot_catalog")
    local Store=require("framework.host.slot_activation")
    local catalog=Catalog.new(require("content.weapon_slots"))
    local path="tests/slot_activation_roundtrip.test.lua"
    os.remove(path); os.remove(path..".tmp")
    local changes={}
    local first=Store.new(catalog,path)
    first.onChanged=function(key,role,value) changes[#changes+1]={key=key,role=role,value=value} end
    equal(first:setActive("haul:right:outer",false),true)
    equal(first:setActive("haul:right:outer",false),false,"unchanged value must not save/notify")
    equal(#changes,1); equal(changes[1].key,"haul:right:outer"); equal(changes[1].role,"primary"); equal(changes[1].value,false)
    equal(first:setSecondaryActive("haul:right:outer",true),true)
    equal(first:setSecondaryActive("haul:right:outer",true),false,"unchanged secondary must not save/notify")
    equal(#changes,2); equal(changes[2].role,"secondary"); equal(changes[2].value,true)
    equal(first:setActive("unknown:slot",false),false,"unknown physical key rejected")
    local second=Store.new(catalog,path)
    equal(second:isActive("haul:right:outer"),false,"saved primary false restored")
    equal(second:isSecondaryActive("haul:right:outer"),true,"saved secondary true restored")
    equal(second:isSecondaryActive("scout_ray:right:outer"),false,"missing secondary uses opt-in default false")
    equal(second:isActive("scout_ray:right:outer"),true,"missing primary uses legacy default true")
    -- v0.30 wrote only a flat key -> boolean table for the sole checkbox.
    local legacy=io.open(path,"w"); assert(legacy)
    legacy:write('return {["haul:right:outer"] = false, ["scout_ray:right:inner"] = false}\n'); legacy:close()
    local migrated=Store.new(catalog,path)
    equal(migrated:isActive("haul:right:outer"),false,"legacy false becomes primary preference")
    equal(migrated:isActive("scout_ray:right:inner"),false,"legacy key mapped to primary role")
    equal(migrated:isSecondaryActive("haul:right:outer"),false,"legacy table never opts into secondary")
    os.remove(path); os.remove(path..".tmp")
end)

test("slot presentation model is pure and maps availability independently of preference", function()
    local Catalog=require("framework.host.slot_catalog")
    local Store=require("framework.host.slot_activation")
    local Presentation=require("ui.slot_panel.model")
    local fullCatalog=Catalog.new(require("content.weapon_slots"))
    local catalog=fullCatalog:forHost("scout_ray")
    local store=Store.new(fullCatalog,false)
    store:setActive("scout_ray:right:outer",false)
    local session={instances={
        {slotKey="scout_ray:right:inner"},{slotKey="scout_ray:right:outer"},
    }}
    local fakeItemType={}
    local model=Presentation.build(catalog,store,session,{closeHint="Alt+O / Esc  CLOSE",moduleSlots={
        ["scout_ray:right:inner"]={occupied=true,itemType=fakeItemType,label="Feedback Resonator"},
    }})
    equal(#model.rows,4,"all physical rows presented")
    equal(model.rows[1].key,"scout_ray:right:inner","unified rows follow physical catalog")
    equal(model.rows[1].state,"checked"); equal(model.rows[1].available,true)
    equal(model.rows[1].primaryState[1],"checked"); equal(model.rows[1].primaryState[2],"unchecked")
    equal(model.rows[1].primaryState[3],"unchecked"); equal(model.rows[1].primaryState[4],"unchecked")
    equal(model.rows[1].secondaryState,"unchecked")
    equal(model.rows[1].moduleOccupied,true); equal(model.rows[1].moduleItemType,fakeItemType)
    equal(model.rows[1].moduleLabel,"Feedback Resonator")
    equal(model.rows[2].moduleOccupied,false,"empty native slot keeps an empty module cell")
    equal(model.rows[2].state,"unchecked"); equal(model.rows[2].active,false,"explicit preset1 off")
    equal(model.rows[3].key,"scout_ray:left:inner")
    equal(model.rows[3].state,"unavailable","disabled left mount despite default preference")
    equal(model.rows[3].primaryActive[1],true,"unavailable row exposes stored preset preference")
    equal(model.rows[3].secondaryState,"unavailable"); equal(model.rows[3].secondaryActive,false)
    store:setSecondaryActive("scout_ray:right:outer",true)
    store:setPresetActive("scout_ray:right:outer",2,true)
    store:setPresetActive("scout_ray:right:inner",2,false)
    store:setPrimaryPreset(2)
    local secondaryModel=Presentation.build(catalog,store,session)
    equal(secondaryModel.selectedPrimaryPreset,2)
    equal(secondaryModel.rows[1].primaryState[2],"unchecked","preset2 inner explicitly off")
    equal(secondaryModel.rows[2].primaryState[1],"unchecked","preset1 outer stays off independently")
    equal(secondaryModel.rows[2].primaryState[2],"checked","preset2 outer on")
    equal(secondaryModel.rows[2].secondaryState,"checked","secondary column independent")
    equal(model.rows[1].label,"右1  inner")
    equal(model.closeHint,"Alt+O / Esc  CLOSE")
    local empty=Presentation.build(catalog,store,{instances={}})
    equal(empty.rows[2].state,"unavailable","stored true is not shown as installed when no weapon exists")
    equal(empty.rows[2].primaryActive[2],true)

    -- English management panel must not retain Chinese captions or row labels.
    local Locale=require("ui.slot_panel.locale")
    local Theme=require("ui.slot_panel.theme")
    local english=Presentation.build(catalog,store,session,{language="en",moduleSlots={}})
    equal(english.rows[1].label,"R1  inner","English rows use compact R/L side marks")
    equal(english.rows[3].label,"L1  inner")
    local strings=Locale.strings("en")
    equal(strings.title,"WEAPON HARDPOINTS"); equal(strings.slot,"SLOT"); equal(strings.module,"MODULE")
    equal(strings.primaryPresets,"PRIMARY PRESETS"); equal(strings.secondary,"ALT FIRE")
    for key,value in pairs(strings) do assert(not tostring(value):find("[\228-\233]"),"English panel text contains Chinese: "..key) end
    local rects=Locale.headerLayout("en",Theme.slotPanel.columns,Theme.slotPanel.rows.checkboxSize)
    equal(rects.module.x,-115); equal(rects.module.width,80)
    equal(rects.primary.width,205)
    equal(rects.secondary.x,228); equal(rects.secondary.width,92)
    equal(rects.secondary.x+rects.secondary.width,320,"English ALT FIRE heading fits inside right border")
end)

test("slot panel controller accepts a replaceable view without UMG knowledge", function()
    local Catalog=require("framework.host.slot_catalog")
    local Store=require("framework.host.slot_activation")
    local Panel=require("ui.slot_panel.controller")
    local fullCatalog=Catalog.new(require("content.weapon_slots"))
    local catalog=fullCatalog:forHost("scout_ray")
    local store=Store.new(fullCatalog,false)
    local calls={}
    local view={}
    function view:create(pc,model) calls.created=calls.created or model; calls.createCount=(calls.createCount or 0)+1; return true end
    function view:render(model,pc,fallback) calls.rendered=model; calls.fallback=fallback; calls.renderCount=(calls.renderCount or 0)+1; return true end
    function view:show() calls.show=(calls.show or 0)+1; return true end
    function view:hide() calls.hide=(calls.hide or 0)+1; return true end
    function view:isValid() return true end
    function view:getFocusWidget() return "custom-focus" end
    function view:hitTest(pc,fallback)
        calls.hitFallback=fallback
        if calls.hitRole=="preset_select" then return nil,"preset_select",calls.hitPreset end
        return calls.hitKey or "scout_ray:right:inner", calls.hitRole, calls.hitPreset
    end
    local panel=Panel.new({catalog=catalog,store=store,view=view,modifier="Alt",keyLabel="O"})
    panel.onEscapeCaptureChanged=function(active) calls.escapeCaptureBlocked=active end
    local pc={bShowMouseCursor=false}
    local tadpole={}
    local session={tadpole=tadpole,playerController=pc,instances={}}
    local modes={}
    local oldFind=StaticFindObject
    StaticFindObject=function(path) return {
        SetInputMode_UIOnlyEx=function(_,controller,focus,lock,mode) modes.enter={controller=controller,focus=focus,lock=lock,mode=mode} end,
        SetInputMode_GameOnly=function(_,controller,capture) modes.leave={controller=controller,capture=capture} end,
    } end
    local ok,err=pcall(function()
        equal(panel:open(pc,session,tadpole),true)
        equal(calls.escapeCaptureBlocked,true,"open panel enables low-level Esc input block")
        equal(calls.createCount,1); equal(calls.rendered.closeHint,"Alt+O / Esc  CLOSE")
        equal(calls.fallback,tadpole); equal(modes.enter.focus,"custom-focus"); equal(modes.enter.mode,true)
        equal(pc.bShowMouseCursor,true)
        panel:handleEvents({{vk=0x01,down=true}},pc,session,tadpole)
        equal(store:isActive("scout_ray:right:inner"),false,"controller toggled store through abstract hitTest")
        equal(calls.renderCount,2,"controller re-rendered after change")
        equal(calls.hitFallback,tadpole)
        calls.hitRole="secondary"
        panel:handleEvents({{vk=0x01,down=true}},pc,session,tadpole)
        equal(store:isSecondaryActive("scout_ray:right:inner"),true,"secondary hit toggles only secondary role")
        equal(store:isActive("scout_ray:right:inner"),false,"secondary click did not alter primary role")
        equal(calls.renderCount,3)
        calls.hitRole="preset_select"; calls.hitPreset=3
        panel:handleEvents({{vk=0x01,down=true}},pc,session,tadpole)
        equal(store:getPrimaryPreset(),3,"triangle/header click selected preset3")
        equal(calls.rendered.selectedPrimaryPreset,3); equal(calls.renderCount,4)
        calls.hitRole=nil; calls.hitPreset=nil
        panel:handleEvents({{vk=0x01,down=true}},pc,session,tadpole)
        equal(store:isPresetActive("scout_ray:right:inner",3),true,"key-only legacy view toggles current preset")
        equal(store:isPresetActive("scout_ray:right:inner",1),false,"preset1 remains independent")
        calls.hitKey="scout_ray:right:outer"; calls.hitPreset=4
        panel:handleEvents({{vk=0x01,down=true}},pc,session,tadpole)
        equal(store:isPresetActive("scout_ray:right:outer",4),true,"direct preset column box toggles that preset")
        equal(store:getPrimaryPreset(),3,"editing preset4 does not change selected preset")
        local requested
        panel.onModuleSlotRequested=function(key) requested=key; return true end
        calls.hitRole="module_slot"; calls.hitKey="scout_ray:right:outer"
        panel:handleEvents({{vk=0x01,down=true}},pc,session,tadpole)
        equal(requested,"scout_ray:right:outer","module cell selects its stable physical slot")
        equal(panel.opened,true,"management panel stays alive underneath native inventory")
        equal(panel.suspended,true,"native inventory owns a logical session without hiding the panel")
        equal(calls.escapeCaptureBlocked,false,"native inventory must receive physical Esc")
        equal(calls.hide,1,"native inventory takes over by hiding the panel without re-adding its viewport entry")
        equal(calls.show,1,"opening 1x1 must not re-show the management panel")
        equal(calls.renderCount,6,"module selection does not toggle checkbox state")
        panel:handleEvents({{vk=0x1B,down=true,at=90.0}},pc,session,tadpole)
        equal(panel.opened,true,"native inventory open must reject management close requests")
        calls.hitRole=nil
        assert(panel:endNativeInventorySession(pc,session,tadpole))
        equal(panel.opened,true); equal(panel.suspended,false)
        equal(calls.renderCount,7,"native close refreshes the four module cards immediately")
        equal(calls.hide,1); equal(calls.show,2,"native close immediately restores the existing panel root")
        equal(calls.escapeCaptureBlocked,true,"native close re-enables Esc block for management panel")
        local rejectedRequests=0
        panel.onModuleSlotRequested=function() rejectedRequests=rejectedRequests+1; return false end
        calls.hitRole="module_slot"; calls.hitKey="scout_ray:right:outer"
        panel:handleEvents({{vk=0x01,down=true,at=99.0}},pc,session,tadpole)
        equal(rejectedRequests,1,"module click must reach the native inventory request callback")
        equal(panel.opened,true,"rejected native request must keep the management panel logically open")
        equal(panel.suspended,false,"rejected native request must not leave the panel suspended")
        equal(calls.hide,2,"rejected request briefly hides only the management root")
        equal(calls.show,3,"rejected request must immediately restore the existing management root")
        equal(calls.renderCount,8,"restored panel must refresh its rows after a rejected request")
        equal(calls.escapeCaptureBlocked,true,"restored panel must regain Esc protection")
        equal(pc.bShowMouseCursor,true,"restored panel must regain the cursor")
        calls.hitRole=nil
        panel:noteNativeInventoryClosed(100.0)
        panel:handleEvents({{vk=0x1B,down=true,at=100.0}},pc,session,tadpole)
        panel:handleEvents({{vk=0x1B,down=true,at=100.499}},pc,session,tadpole)
        equal(panel.opened,true,"native close must block management close for half a second")
        panel:handleEvents({{vk=0x1B,down=true,at=100.5}},pc,session,tadpole)
        equal(panel.opened,false); equal(calls.hide,3)
        equal(panel.pendingInputRestore,true,"Esc press must keep modal input captured until release")
        equal(pc.bShowMouseCursor,true,"cursor stays captured across the closing Esc press")
        equal(calls.escapeCaptureBlocked,true,"low-level Esc block stays armed until matched release")
        panel:handleEvents({{vk=0x1B,down=false,at=100.55}},pc,session,tadpole)
        equal(panel.pendingInputRestore,false); equal(modes.leave.capture,false); equal(pc.bShowMouseCursor,false)
        equal(calls.escapeCaptureBlocked,false,"low-level Esc block clears only after release")
    end)
    StaticFindObject=oldFind
    if not ok then error(err,0) end
end)

test("weapon host assignments enable only Scout Ray and Haul; base Tadpole and Seafrog stay inactive", function()
    local Declarations=require("content.weapon_hosts")
    local Host=require("framework.host.weapon_host")
    local hosts=Host.new(Declarations)
    local function actor(className,deployed)
        local class={}
        function class:GetFName() return {ToString=function() return className end} end
        function class:GetFullName() return "/Game/Test."..className end
        return {
            IsValid=function() return true end,
            GetClass=function() return class end,
            IsDeployed=function() return deployed ~= false end,
        }
    end
    local function tadpole(current,deployedOnly)
        return {
            IsValid=function() return true end,
            GetCurrentChassis=function() return deployedOnly and nil or current end,
            GetCurrentDeployedChassis=function() return current end,
            IsDeployed=function() return true end,
        }
    end
    local list=hosts:list()
    equal(#list,4,"four recognized chassis profiles")
    equal(#list[1].weaponSystems,0,"base Tadpole has no weapon slots/system")
    equal(#list[2].weaponSystems,1); equal(#list[3].weaponSystems,1)
    equal(#list[4].weaponSystems,0,"Seafrog assigned to no weapon system")
    local base=hosts:resolve(tadpole(nil)); equal(base.id,"tadpole"); equal(base.active,false); equal(base.assigned,false); equal(base.reason,"base_tadpole_no_weapon_slots")
    local scout=hosts:resolve(tadpole(actor("BP_ScoutRay_TadpoleChassis_C",true)))
    equal(scout.id,"scout_ray"); equal(scout.displayName,"Scout Ray Chassis"); equal(scout.active,true); equal(scout.assigned,true)
    local haul=hosts:resolve(tadpole(actor("BP_Haul_TadpoleChassis_C",true),true))
    equal(haul.id,"haul"); equal(haul.displayName,"Haul Chassis"); equal(haul.active,true)
    local staleHaul,deployedScout=actor("BP_Haul_TadpoleChassis_C",true),actor("BP_ScoutRay_TadpoleChassis_C",true)
    local swapped=hosts:resolve({IsValid=function() return true end,
        GetCurrentChassis=function() return staleHaul end,
        GetCurrentDeployedChassis=function() return deployedScout end})
    equal(swapped.id,"scout_ray","deployed chassis must win over a stale GetCurrentChassis value after swap")
    equal(swapped.active,true)
    local frog=hosts:resolve(tadpole(actor("BP_Seafrog_TadpoleChassis_C",true)))
    equal(frog.id,"seafrog"); equal(frog.displayName,"Seafrog Chassis"); equal(frog.active,false); equal(frog.assigned,false); equal(frog.reason,"no_weapon_system")
    local folded=hosts:resolve(tadpole(actor("BP_Haul_TadpoleChassis_C",false)))
    equal(folded.id,"haul"); equal(folded.assigned,true); equal(folded.active,false); equal(folded.reason,"chassis_not_deployed")
    local unknown=hosts:resolve(tadpole(actor("BP_Future_TadpoleChassis_C",true)))
    equal(unknown.id,"unassigned"); equal(unknown.active,false); equal(unknown.assigned,false); equal(unknown.reason,"unassigned_chassis")
end)

test("provider contract v2 strictly validates fire results and provider lifecycle", function()
    local Contract=require("framework.kernel.projectile_contract")
    local r=Registry.new()
    local attached,detached
    r:register({contractVersion=2,projectileKind="custom",id="test_provider",provider={
        fire=function() return nil end,
        onAttach=function(inst) attached=inst end,
        onDetach=function(inst,reason) detached=reason end,
    }})
    local testInstall={ {mount="right",hardpoint="inner",weapon="test_provider",enabled=true} }
    local inst=Loadout.build(Mounts,r,{test_provider=1},ChargeEffects,testInstall,"scout_ray")[1]
    equal(attached,inst,"onAttach receives instance with providerState")
    assert(type(inst.providerState)=="table")
    local bad=inst:fire({})
    equal(bad.ok,false); equal(bad.reason,"invalid_provider_result"); equal(bad.detail,"provider_result_not_table")
    equal(inst.fireCount,0,"invalid provider result is not a shot")
    equal(Contract.acceptFireResult({ok=false}),nil); equal(select(2,Contract.acceptFireResult({ok=false})),"provider_failure_without_reason")
    local rejected={ok=false,reason="cooldown",detail="native gate"}; equal(Contract.acceptFireResult(rejected),rejected)
    local handle={opaque=true}; local accepted={ok=true,handle=handle}; equal(Contract.acceptFireResult(accepted),accepted)
    equal(Contract.acceptReadyResult(true,true),true); equal(Contract.acceptReadyResult(true,"yes"),nil)
    equal(Contract.acceptReadyResult(true,false,"cooldown"),false); equal(select(2,Contract.acceptReadyResult(true,false,"cooldown")),"cooldown")
    equal(inst:detach("slot_removed"),true); equal(detached,"slot_removed"); equal(inst:detach("again"),false)
end)

test("standard launch library computes spawn geometry, carrier velocity and distance lifespan for any provider", function()
    local Launch=require("framework.kernel.launch")
    local movement={IsValid=function() return true end,Velocity={X=200,Y=0,Z=0},MaxSpeed=200}
    local lifespan=5
    local actor={ProjectileMovement=movement,GetLifeSpan=function() return lifespan end,
        SetLifeSpan=function(_,v) lifespan=v end}
    local pc={IsValid=function() return true end,GetCameraRotation=function() return {Pitch=-20,Yaw=100,Roll=-35} end}
    local tadpole={IsValid=function() return true end,GetWorld=function() return {IsValid=function() return true end} end,
        K2_GetActorLocation=function() return {X=10,Y=20,Z=30} end,
        K2_GetActorRotation=function() return {Pitch=30,Yaw=40,Roll=60} end}
    local context={tadpole=tadpole,playerController=pc,weaponInstance={spawnOffset={forward=100,right=20,up=5}},
        carrierVelocityScale=1,carrierVelocity={X=100,Y=0,Z=0},projectileMaxTravelMeters=3}
    local g=Launch.resolveSpawn(context); assert(g.ok)
    near(g.forward.X,0.6634139481689384); near(g.forward.Y,0.5566703992264194); near(g.forward.Z,0.5)
    near(g.right.X,0.01031316924119946); near(g.right.Y,0.6613574211726987); near(g.right.Z,-0.75)
    near(g.up.X,-0.7481815100061637); near(g.up.Y,0.5027170457473036); near(g.up.Z,0.43301270189221946)
    near(g.spawnLocation.X,72.80675065168701); near(g.spawnLocation.Y,91.40777357483242); near(g.spawnLocation.Z,67.16506350946109)
    equal(g.rotation.Pitch,30); equal(g.rotation.Yaw,40); equal(g.rotation.Roll,60)
    local boost=Launch.addCarrierVelocity(actor,context,{})
    assert(boost.applied); near(boost.velocityAfter.X,300); near(movement.MaxSpeed,300.001)
    local limit=Launch.capTravelDistance(actor,context,boost,{})
    assert(limit.evaluated and limit.changed and limit.limitedBy=="distance"); near(lifespan,1,"3 m at 300 cm/s = 1 s")
    lifespan=0.5; movement.Velocity.X=200; movement.MaxSpeed=200
    local shorter=Launch.capTravelDistance(actor,{projectileMaxTravelMeters=3},nil,{})
    assert(not shorter.changed and shorter.limitedBy=="existing_lifespan" and lifespan==0.5)
end)

test("one-shot forward launch boost adds along carrier forward and updates final speed and lifespan inputs", function()
    local Config=assert(loadfile("TadpoleWeaponFramework/config.lua"))()
    equal(Config.LaunchForwardBoostMetersPerSecond,12.5)
    local Launch=require("framework.kernel.launch")
    local lifespan=0
    local movement={IsValid=function() return true end,Velocity={X=100,Y=200,Z=0},MaxSpeed=300}
    local actor={IsValid=function() return true end,ProjectileMovement=movement,
        GetLifeSpan=function() return lifespan end,SetLifeSpan=function(_,value) lifespan=value end}
    local context={launchForwardBoostCentimetersPerSecond=500}
    local result=Launch.addForwardVelocity(actor,context,{forward={X=0,Y=2,Z=0}},{})
    assert(result.applied and result.raisedMaxSpeed)
    near(result.boost.X,0); near(result.boost.Y,500); near(result.boost.Z,0,"normalized carrier-forward vector")
    near(movement.Velocity.X,100); near(movement.Velocity.Y,700); near(movement.Velocity.Z,0)
    near(result.speedAfter,math.sqrt(100*100+700*700)); near(movement.MaxSpeed,result.speedAfter+0.001)
    local limit=Launch.capTravelDistance(actor,{projectileMaxTravelMeters=150},result,{})
    assert(limit.evaluated and limit.changed and limit.limitedBy=="distance")
    near(lifespan,15000/result.speedAfter,"150 m uses fully boosted initial speed")
    context.launchForwardBoostCentimetersPerSecond=0
    local disabled=Launch.addForwardVelocity(actor,context,{forward={X=1,Y=0,Z=0}},{})
    equal(disabled.applied,false); equal(disabled.reason,"disabled_or_no_forward_boost")
    near(movement.Velocity.Y,700,"disabled boost performs no write")
end)

test("public projectile planner returns versioned pure geometry, inherited velocity and lifespan inputs", function()
    local Planner=require("framework.sdk.projectile_planner")
    equal(Planner.VERSION,1)
    local request={origin={X=10,Y=20,Z=30},rotation={Pitch=0,Yaw=0,Roll=0},
        spawnOffset={forward=100,right=20,up=5},speedCentimetersPerSecond=1000,maxDistanceMeters=150,
        carrierVelocity={X=200,Y=0,Z=0},carrierVelocityScale=0.5}
    local p=Planner.plan(request)
    assert(p.ok and p.planVersion==1)
    near(p.spawnLocation.X,110); near(p.spawnLocation.Y,40); near(p.spawnLocation.Z,35)
    near(p.forward.X,1); near(p.forward.Y,0); near(p.forward.Z,0)
    near(p.baseVelocity.X,1000); near(p.inheritedVelocity.X,100); near(p.finalVelocity.X,1100)
    near(p.finalSpeedCentimetersPerSecond,1100); near(p.travelSeconds,15000/1100,"150 m at final 1100 cm/s")
    equal(request.origin.X,10,"planner does not mutate the request")
    p.origin.X,p.forward.X,p.baseVelocity.X,p.finalVelocity.X=999,999,999,999
    local again=Planner.plan(request)
    near(again.origin.X,10); near(again.forward.X,1); near(again.baseVelocity.X,1000); near(again.finalVelocity.X,1100)
    assert(again.origin~=p.origin and again.forward~=p.forward,"each result owns fresh tables")

    local yawRight=Planner.plan({origin={X=0,Y=0,Z=0},rotation={Pitch=0,Yaw=90,Roll=0},
        spawnOffset={right=25},speedCentimetersPerSecond=1000})
    near(yawRight.forward.X,0); near(yawRight.forward.Y,1)
    near(yawRight.spawnLocation.X,-25); near(yawRight.spawnLocation.Y,0)
    equal(yawRight.travelSeconds,nil,"distance is optional")
    local rolled=Planner.plan({origin={X=0,Y=0,Z=0},rotation={Pitch=0,Yaw=0,Roll=90},
        spawnOffset={forward=200,right=120},speedCentimetersPerSecond=1000,
        launchForwardBoostCentimetersPerSecond=1250,maxDistanceMeters=225})
    assert(rolled.ok)
    near(rolled.forward.X,1); near(rolled.forward.Y,0); near(rolled.forward.Z,0)
    near(rolled.right.X,0); near(rolled.right.Y,0); near(rolled.right.Z,-1)
    near(rolled.up.X,0); near(rolled.up.Y,1); near(rolled.up.Z,0)
    near(rolled.spawnLocation.X,200); near(rolled.spawnLocation.Y,0); near(rolled.spawnLocation.Z,-120)
    near(rolled.aimDirection.X,1); near(rolled.aimDirection.Y,0); near(rolled.aimDirection.Z,0)
    near(rolled.launchForwardBoostVelocity.X,1250); near(rolled.launchForwardBoostVelocity.Y,0); near(rolled.launchForwardBoostVelocity.Z,0)
    near(rolled.baseVelocity.X,1000); near(rolled.finalVelocity.X,2250); near(rolled.finalSpeedCentimetersPerSecond,2250)
    near(rolled.travelSeconds,22500/2250,"straight-line lifespan uses the velocity after the one-shot boost")

    local function reason(input) local failed=Planner.plan(input); equal(failed.ok,false); equal(failed.planVersion,1); return failed.reason end
    equal(reason(nil),"request_not_table")
    equal(reason({rotation={Pitch=0,Yaw=0,Roll=0},speedCentimetersPerSecond=1000}),"invalid_origin")
    equal(reason({origin={X=0,Y=0,Z=0},rotation={Pitch=0/0,Yaw=0,Roll=0},speedCentimetersPerSecond=1000}),"invalid_rotation")
    equal(reason({origin={X=0,Y=0,Z=0},rotation={Pitch=0,Yaw=0,Roll=0},spawnOffset={forward=math.huge},speedCentimetersPerSecond=1000}),"invalid_spawn_offset")
    equal(reason({origin={X=0,Y=0,Z=0},rotation={Pitch=0,Yaw=0,Roll=0},speedCentimetersPerSecond=0}),"invalid_speed")
    equal(reason({origin={X=0,Y=0,Z=0},rotation={Pitch=0,Yaw=0,Roll=0},speedCentimetersPerSecond=1000,maxDistanceMeters=-1}),"invalid_distance")
    equal(reason({origin={X=0,Y=0,Z=0},rotation={Pitch=0,Yaw=0,Roll=0},speedCentimetersPerSecond=1000,
        launchForwardBoostCentimetersPerSecond=-1}),"invalid_launch_forward_boost")
    equal(reason({origin={X=0,Y=0,Z=0},rotation={Pitch=0,Yaw=0,Roll=0},speedCentimetersPerSecond=1000,carrierVelocityScale=-1}),"invalid_carrier_velocity_scale")
    equal(reason({origin={X=0,Y=0,Z=0},rotation={Pitch=0,Yaw=0,Roll=0},speedCentimetersPerSecond=1000,carrierVelocityScale=1}),"carrier_velocity_required")
    equal(reason({origin={X=0,Y=0,Z=0},rotation={Pitch=0,Yaw=0,Roll=0},speedCentimetersPerSecond=1000,
        carrierVelocity={X=-1000,Y=0,Z=0},carrierVelocityScale=1}),"zero_final_speed")
end)

test("provider v2 gates per instance and exposes providerState/context readiness", function()
    local WeaponRuntime=require("framework.runtime.weapon_runtime")
    local r=Registry.new(); local ready=false; local firedCtx
    r:register({contractVersion=2,projectileKind="custom",id="gate_provider",trigger={kind="hold_required",holdSeconds=.25},provider={
        canStartCharge=function(ctx) return ready or false,"cooldown" end,
        fire=function(ctx) firedCtx=ctx; return {ok=true,handle={id="opaque"}} end,
    }})
    local binding={{mount="right",hardpoint="inner",weapon="gate_provider",enabled=true}}
    local inst=Loadout.build(Mounts,r,{gate_provider=1},ChargeEffects,binding,"scout_ray")[1]
    local hudRequests,hudReleases=0,0
    local rt=WeaponRuntime.new({settings={Enabled=true,CarrierVelocityScale=0,ProjectileMaxTravelMeters=0},
        hudService={request=function() hudRequests=hudRequests+1 end,release=function() hudReleases=hudReleases+1 end},
        audioPlayer={playLoop=function() end,stopLoop=function() end,playOneShot=function() end},
        providerSignals={},log=function() end,notifyReady=function() return true end})
    rt.inputRuntime={runtime=function() return {down=true} end}
    local session={instances={inst}}
    rt:handlePressDecision(inst,"right_primary",{},{},10)
    assert(inst.providerWait and inst.providerWait.reason=="cooldown"); equal(hudRequests,0)
    ready=true; rt.providerSignals["instance:"..inst.id]=1
    rt:retryProviderWaits(session,{},{},10.1)
    equal(inst.providerWait,nil); equal(hudRequests,1,"instance notification started charge")
    assert(inst.trigger:isHolding())
    local result=rt:fireInstance(inst,{}, {},10.5,"test",{kind="hold_required",heldSeconds=.25,normalized=0,ready=true})
    assert(result.ok and result.handle.id=="opaque","provider handle preserved")
    assert(firedCtx.providerState==inst.providerState and type(firedCtx.notifyChargeReady)=="function")
    inst.providerState.custom="kept"; equal(inst:getProviderState("custom"),"kept")
    rt:detachAll(session,"test_end"); equal(#session.instances,0); equal(inst.attached,false)
end)

test("extension SDK registers charge, cues, projectile, HUD provider and installation transactionally", function()
    local SDK=require("framework.sdk.extension_sdk")
    local Modules=require("framework.kernel.projectile_modules")
    local Hud=require("framework.services.hud_service")
    local Catalog=require("framework.host.slot_catalog")
    local reg=Registry.new(); local charge={}; local audio={}; local installs={}
    local modules=Modules.new(reg)
    local sdk=SDK.new({registry=reg,chargeEffects=charge,audioCues=audio,installations=installs,projectileModules=modules,
        slotCatalog=Catalog.new(require("content.weapon_slots")),hudService=Hud.new({})})
    assert(sdk:registerAudioCues({["author.mod:orb.fire"]="/Game/Test/Fire"}))
    local effect={id="author.mod:orb.charge",trigger={kind="hold_required",holdSeconds=.75}}
    assert(sdk:registerChargeEffect(effect))
    assert(sdk:registerEffectCues({["author.mod:orb.muzzle"]="Test/Muzzle"}))
    local manifest={contractVersion=2,projectileKind="custom",id="author.mod:orb",chargeEffects={effect.id},sounds={fire="author.mod:orb.fire"},
        provider={fire=function() return {ok=true,handle={}} end}}
    assert(sdk:registerProjectile(manifest))
    equal(#modules:list(),1,"successful external registration created a placeholder")
    equal(modules:counts()[manifest.id],1,"placeholder count is one without inventory")
    local binding={mount="right",hardpoint="inner",weapon="author.mod:orb",chargeEffect=effect.id,enabled=true}
    assert(sdk:registerInstallation("haul",binding))
    equal(select(1,sdk:registerInstallation("haul",binding)),false,"duplicate physical slot rejected")
    equal(select(1,sdk:registerProjectile(manifest)),false,"duplicate projectile rejected")
    assert(sdk:registerHudProvider({id="author.mod:hud",order=900,enabled=true,create=function() return {update=function() return true end} end}))
    local called=false; assert(sdk:whenReady(function() called=true end)); equal(called,false)
    assert(sdk:markReady()); equal(called,true)
    local state=sdk:describe(); equal(state.apiVersion,2); equal(state.contractVersion,3); equal(state.ready,true)
    equal(#state.supportedProviderContracts,2); equal(state.supportedProviderContracts[1],2); equal(state.supportedProviderContracts[2],3)
    equal(state.projectileCount,1); equal(state.moduleCount,1)
    equal(#state.effectCues,1); equal(#installs.haul,1)
end)

test("damage service adapts hits to DamageFramework publisher lane, validates input and reports receipts", function()
    local DamageService=require("framework.services.damage_service")
    local prefix="DamageFramework/Public/"
    local lane=prefix.."Publishers/tadpole-weapon-framework/"
    local shared={[prefix.."Available"]=false,[prefix.."ProtocolVersion"]=1,[prefix.."QueueSlots"]=128,
        [lane.."Available"]=true,[lane.."QueueSlots"]=128,[lane.."RequestId"]=10,
        ["DamageFramework/Public/RequestId"]=999,["DamageFramework/Public/Queue/11"]="legacy-must-not-be-used"}
    local writes={}
    local svc=DamageService.new({getShared=function(key) return shared[key] end,
        setShared=function(key,value) writes[#writes+1]={key=key,value=value}; shared[key]=value; return true end,
        now=function() return 50.0 end})
    local missing=svc:publishDirectDamage({sourceId="protonbarrage:proton_barrage",projectileId=7,
        hitLocation={X=1,Y=2,Z=3},radiusCentimeters=8,damage=25,ignoreHitCooldown=true})
    equal(missing.submitted,false); equal(missing.reason,"damage_backend_unavailable")
    shared[prefix.."Available"]=true
    shared[prefix.."ProtocolVersion"]=2
    local oldProtocol=svc:publishDirectDamage({sourceId="x:y",hitLocation={X=1,Y=2,Z=3},radiusCentimeters=8,damage=25})
    equal(oldProtocol.submitted,false); equal(oldProtocol.reason,"damage_backend_unavailable")
    shared[prefix.."ProtocolVersion"]=1
    local bad=svc:publishDirectDamage({sourceId="x:y",hitLocation={X=0/0,Y=0,Z=0},radiusCentimeters=8,damage=25})
    equal(bad.submitted,false); equal(bad.reason,"invalid_request")
    local r=svc:publishDirectDamage({sourceId="protonbarrage:proton_barrage",projectileId=7,
        hitLocation={X=123.004,Y=-45.006,Z=789.002},radiusCentimeters=8,damage=25,ignoreHitCooldown=true})
    assert(r.submitted and not r.consumed and not r.healthApplied); equal(r.backend,"damage_framework"); equal(r.protocolVersion,1); equal(r.mode,"area"); equal(r.requestId,11)
    equal(writes[1].key,lane.."Queue/11"); equal(writes[1].value,"AREA|123.004|-45.006|789.002|8.000|25.000|7")
    equal(writes[2].key,lane.."RequestId"); equal(writes[2].value,11,"lane commit marker is written last")
    local r2=svc:publishDirectDamage({sourceId="author:test",targetFullName="BP_Creature_C /Game/Creature.BP_Creature_C",
        hitComponentFullName="Mesh",hitBoneName="spine_01",hitLocation={x=1,y=2,z=3},damage=5})
    equal(r2.requestId,12); equal(r2.mode,"direct"); equal(shared[lane.."Queue/12"],"DIRECT|BP_Creature_C /Game/Creature.BP_Creature_C|Mesh|1.000|2.000|3.000|spine_01|5.000|author:test")
    equal(shared["DamageFramework/Public/RequestId"],999,"unused root RequestId untouched"); equal(shared[lane.."RequestId"],12)
    local d=svc:describe(); equal(d.backend,"damage_framework"); equal(d.backendAvailable,true); equal(d.protocolVersion,1); equal(d.queueSlots,128); equal(d.publisherId,"tadpole-weapon-framework"); equal(d.publishes,5); equal(d.published,2); equal(d.failed,3); equal(d.invalid,1)
    equal(d.lastRequestId,12); near(d.publishedDamage,30.0); equal(d.lastReceipt.requestId,12)
end)

test("DIRECT damage submission is optimistic and submitted does not claim target settlement", function()
    local DamageService=require("framework.services.damage_service")
    local prefix="DamageFramework/Public/"
    local lane=prefix.."Publishers/tadpole-weapon-framework/"
    local shared={[prefix.."Available"]=true,[prefix.."ProtocolVersion"]=1,[prefix.."QueueSlots"]=4,
        [lane.."Available"]=true,[lane.."QueueSlots"]=4,[lane.."RequestId"]=0}
    local svc=DamageService.new({getShared=function(key) return shared[key] end,
        setShared=function(key,value) shared[key]=value; return true end})
    local receipt=svc:publishDirectDamage({sourceId="author.test:optimistic",projectileId=17,
        targetFullName="BP_NotRegistered_C /Game/Test.BP_NotRegistered_C",hitLocation={X=1,Y=2,Z=3},damage=25})
    assert(receipt.submitted,"unknown target is still an accepted DIRECT submission")
    equal(receipt.consumed,false); equal(receipt.healthApplied,false)
    equal(receipt.mode,"direct"); equal(receipt.requestId,1)
    equal(shared[lane.."Queue/1"],"DIRECT|BP_NotRegistered_C /Game/Test.BP_NotRegistered_C|-|1.000|2.000|3.000|-|25.000|17",
        "missing optional component and bone fields use the protocol placeholder")
    local state=svc:describe()
    equal(state.published,1); equal(state.failed,0); equal(state.lastReceipt.consumed,false); equal(state.lastReceipt.healthApplied,false)
end)

test("independent slot inventories bind module Providers to the exact physical slot", function()
    local Modules=require("framework.kernel.projectile_modules")
    local synId="protonbarrage:proton_barrage"
    local r=Registry.new(); r:register(definition("feedback_resonator")); r:register(definition(synId))
    local modules=Modules.new(r)
    modules:registerPlaceholder("feedback_resonator",1); modules:registerPlaceholder(synId,1)
    local feedbackItem="/Game/Data/ItemType/Tools/DA_SonicResonatorV2_ItemType.DA_SonicResonatorV2_ItemType"
    local batteryItem="/ProtonBarrageModule/Items/DA_ProtonBarrageModule_ItemType.DA_ProtonBarrageModule_ItemType"
    modules:registerItemMapping("feedback_resonator",feedbackItem); modules:registerItemMapping(synId,batteryItem)
    local slotItems={
        ["scout_ray:left:inner"]={type=batteryItem,count=1},
        ["scout_ray:right:outer"]={type=feedbackItem,count=1},
        ["scout_ray:left:outer"]={type="/Game/Data/ItemType/Resource/DA_Pent01a_ItemType.DA_Pent01a_ItemType",count=3},
    }
    local bound=modules:slotBindingsFromItems(slotItems)
    equal(bound["scout_ray:left:inner"].providerId,synId)
    equal(bound["scout_ray:right:outer"].providerId,"feedback_resonator")
    equal(bound["scout_ray:left:outer"],nil,"unmapped resources never create weapons")
    local instances=Loadout.buildSlotBindings(Mounts,r,bound,ChargeEffects,Installations.scout_ray,"scout_ray")
    equal(#instances,2)
    local bySlot={}; for _,inst in ipairs(instances) do bySlot[inst.slotKey]=inst end
    equal(bySlot["scout_ray:left:inner"].definitionId,synId,"battery in left inner must stay in left inner")
    equal(bySlot["scout_ray:left:inner"].chargeEffect,nil,"Syn uses its own thermal trigger")
    equal(bySlot["scout_ray:right:outer"].definitionId,"feedback_resonator","feedback in right outer must stay in right outer")
    equal(bySlot["scout_ray:right:outer"].chargeEffect.id,"feedback_resonator.charge")
    equal(bySlot["scout_ray:right:inner"],nil,"empty slots stay empty")

    local twoFeedback=Loadout.buildSlotBindings(Mounts,r,{
        ["scout_ray:right:inner"]={providerId="feedback_resonator",count=1},
        ["scout_ray:right:outer"]={providerId="feedback_resonator",count=1},
    },ChargeEffects,Installations.scout_ray,"scout_ray")
    equal(#twoFeedback,2,"two independent slot inventories can each hold feedback")
    equal(twoFeedback[1].slotKey,"scout_ray:right:inner"); equal(twoFeedback[2].slotKey,"scout_ray:right:outer")
    local fourSyn=Loadout.buildSlotBindings(Mounts,r,{
        ["scout_ray:right:inner"]={providerId=synId,count=1},
        ["scout_ray:right:outer"]={providerId=synId,count=1},
        ["scout_ray:left:inner"]={providerId=synId,count=1},
        ["scout_ray:left:outer"]={providerId=synId,count=1},
    },ChargeEffects,Installations.scout_ray,"scout_ray")
    equal(#fourSyn,4,"every native slot containing a mapped Syn module binds independently; placeholder count 1 is not a cap")
    for _,inst in ipairs(fourSyn) do equal(inst.definitionId,synId); equal(inst.chargeEffect,nil) end

    local haulInstances=Loadout.buildSlotBindings(SlotDeclarations.hosts.haul,r,{
        ["haul:left:outer"]={providerId="feedback_resonator",count=1},
        ["haul:right:outer"]={providerId=synId,count=1},
    },ChargeEffects,Installations.haul,"haul")
    equal(#haulInstances,2,"Haul exposes exactly its two active slot inventories")
    local haulBySlot={}; for _,inst in ipairs(haulInstances) do haulBySlot[inst.slotKey]=inst end
    equal(haulBySlot["haul:left:outer"].definitionId,"feedback_resonator","feedback follows its actual Haul left slot")
    equal(haulBySlot["haul:left:outer"].chargeEffect.id,"feedback_resonator.charge","charge effect is Provider-based even when placed on the left")
    equal(haulBySlot["haul:right:outer"].definitionId,synId,"Syn module follows its actual Haul right slot")
    equal(haulBySlot["haul:right:outer"].chargeEffect,nil,"Syn keeps its own auto/thermal definition")
    equal(haulBySlot["haul:left:inner"],nil); equal(haulBySlot["haul:right:inner"],nil,"Haul inner geometry is not an active inventory slot")
end)

print(string.format("\n%d passed, %d failed",passed,failed))
if failed>0 then error(string.format("%d test(s) failed",failed),0) end
