-- Simulated UE4SS runtime for the event-driven input bridge.
-- Native edges arrive through TWFNativeInputEvent(vk, down); timers are explicit
-- one-shot game-thread actions and can only run when their due time is reached.

package.path = "TadpoleWeaponFramework/?.lua;TadpoleWeaponFramework/Scripts/?.lua;" .. package.path

local function class(methods, fields) return setmetatable(fields or {}, { __index = methods or {} }) end
local function near(a, b, message) if math.abs(a - b) > 0.000001 then error(string.format("%s: %.6f ~= %.6f", message, a, b)) end end

local mockNow = 100.0
local scheduled = {}
local console, nativeLaunches = {}, {}
local nativeAimCommands = {}
local fmodStarts, fmodStops, fmodFires = 0, 0, 0
local fmodParameters = {}
local sdkAutoShots = 0
local uiVisibilityWrites, uiColorWrites = 0, 0
local uiBrushWrites, importedTextureCount = 0, 0
local uiPercentWrites, uiFillColorWrites, uiRenderOpacityWrites = 0, 0, 0
local arcImages = { left = {}, right = {} }
local arcFills, arcClips = { left = {}, right = {} }, { left = {}, right = {} }
local nativeBars = { left = {}, right = {} }
local slotPanelText = {}
local slotPanelImages = {}
local arcAimStatusText
local uiRoot
local vehicleVelocity = { X=1000, Y=2500, Z=-500 } -- world cm/s at firing time
local mockMouse={X=960,Y=540}; local mockPaused=false; local pauseCalls=0
local tadpoleActorRotation={Pitch=0,Yaw=0,Roll=0}
local mockCameraRotation={Pitch=0,Yaw=0,Roll=0}

local pc = class({
    IsValid=function() return true end, GetAddress=function() return 100 end,
    GetCameraRotation=function() return { Pitch=mockCameraRotation.Pitch, Yaw=mockCameraRotation.Yaw, Roll=mockCameraRotation.Roll } end,
}, {})
local movementComponent = class({ IsValid=function() return true end,
    GetVelocity=function(self) return { X=vehicleVelocity.X, Y=vehicleVelocity.Y, Z=vehicleVelocity.Z } end,
}, {})

local world = class({ IsValid=function() return true end,
    SpawnActor=function(_, cls, loc, rot)
        local actor = class({
            IsValid=function() return true end,
            StartProjectile=function(self, dir, speed, range)
                -- Native launch (and PowerfulFeedbackResonator's post-hook in
                -- the real game) finish before our opt-in addition runs.
                self.ProjectileMovement.Velocity = {
                    X=dir.X * speed, Y=dir.Y * speed, Z=dir.Z * speed,
                }
                self.ProjectileMovement.MaxSpeed = speed
                -- Native StartProjectile sets a range-based lifespan, then the
                -- untouched PFR post-hook replaces it with its configured 5 s.
                self.lifeSpan = 5.0
                nativeLaunches[#nativeLaunches + 1] = { actor=self, direction=dir, speed=speed, range=range,
                    speedAfter=self.BubbleSpeed, rangeAfter=self.BubbleRange }
            end,
            SetLifeSpan=function(self, seconds) self.lifeSpan=seconds; self.lifeSpanWrites=(self.lifeSpanWrites or 0)+1 end,
            GetLifeSpan=function(self) return self.lifeSpan or 0 end,
            K2_DestroyActor=function() end,
        }, {
            BubbleSpeed=2412, BubbleRange=1357,
            lifeSpan=0, lifeSpanWrites=0,
            ProjectileMovement=class({ IsValid=function() return true end }, { Velocity={X=0,Y=0,Z=0}, MaxSpeed=0 }),
        })
        actor.SpawnLocation, actor.SpawnRotation = loc, rot
        return actor
    end,
})

local inventoryReads = 0
local inventory = class({ IsValid=function() return true end,
    GetItems=function() inventoryReads=inventoryReads+1; error("placeholder modules must not scan vehicle inventory") end,
})
local tadpole = class({
    IsValid=function() return true end, GetAddress=function() return 200 end,
    GetFullName=function() return "BP_Tadpole_C /Game/Test.BP_Tadpole_C" end,
    IsA=function(_, name) return name == "SN2Tadpole" end, IsPiloted=function() return true end,
    GetController=function() return pc end, GetWorld=function() return world end,
    GetMovementComponent=function() return movementComponent end,
    GetVelocity=function() return { X=1, Y=2, Z=3 } end, -- fallback only; component is authoritative
    K2_GetRootComponent=function() return { IsValid=function() return true end } end,
    K2_GetActorLocation=function() return { X=10, Y=20, Z=30 } end,
    K2_GetActorRotation=function() return { Pitch=tadpoleActorRotation.Pitch, Yaw=tadpoleActorRotation.Yaw, Roll=tadpoleActorRotation.Roll } end,
}, { UpgradeInventoryComponent=inventory })
pc.Pawn = tadpole

-- Weapon runtime tests begin with Scout Ray fitted/deployed. Base Tadpole and
-- Seafrog no-slot behaviour are exercised explicitly later.
local function chassisActor(name,deployed)
    local class={}
    function class:GetFName() return {ToString=function() return name end} end
    function class:GetFullName() return "/Game/Blueprints/Vehicle/Tadpole."..name end
    return {IsValid=function() return true end,GetClass=function() return class end,IsDeployed=function() return deployed end}
end
local scoutRay=chassisActor("BP_ScoutRay_TadpoleChassis_C",true)
local haul=chassisActor("BP_Haul_TadpoleChassis_C",true)
local seafrog=chassisActor("BP_Seafrog_TadpoleChassis_C",true)
tadpole.GetCurrentChassis=function() return scoutRay end
tadpole.GetCurrentDeployedChassis=function() return scoutRay end

package.loaded.UEHelpers = { GetPlayerController=function() return pc end }
UEHelpers = package.loaded.UEHelpers

-- Exercise keyboard and non-primary bindings, not only the legacy left mouse.
local sharedValues = {
    ["SN2ModSettingsRemade/TadpoleWeaponFramework/FireKey"] = "Space",
    ["SN2ModSettingsRemade/TadpoleWeaponFramework/FireKey_Alt"] = "K",
    ["SN2ModSettingsRemade/TadpoleWeaponFramework/LaunchForwardBoostMetersPerSecond"] = 0,
    -- English registration choice text must resolve through the same parser.
    ["SN2ModSettingsRemade/TadpoleWeaponFramework/LogLevel"] = "Detailed",
}
ModRef = { GetSharedVariable=function(_, key) return sharedValues[key] end,
    SetSharedVariable=function(_, key, value) sharedValues[key]=value end }
FName = function(value) return { ToString=function() return value end } end
FText = function(value) return value end

RegisterConsoleCommandGlobalHandler = function(name, cb) console[name] = cb end
function ExecuteInGameThreadWithDelay(delay, cb)
    delay = tonumber(delay) or 0
    if delay >= 3000 then return end -- one-shot audio preload; outside the input runtime
    scheduled[#scheduled + 1] = { due=mockNow + delay / 1000.0, callback=cb }
end
os.clock = function() return mockNow end

local uiClasses = {
    widgetLibrary={ path="/Script/UMG.Default__WidgetBlueprintLibrary" }, userWidget={ path="/Script/UMG.UserWidget" },
    canvas={ path="/Script/UMG.CanvasPanel" }, image={ path="/Script/UMG.Image" },
    progressBar={ path="/Script/UMG.ProgressBar", IsValid=function() return true end }, textBlock={path="/Script/UMG.TextBlock"},
}
uiClasses.widgetLibrary.Create = function()
    uiRoot = class({ IsValid=function() return true end,
        AddToViewport=function(self,z) self.viewportZ=z; self.viewportAdds=(self.viewportAdds or 0)+1 end,
        RemoveFromViewport=function(self) self.viewportRemoves=(self.viewportRemoves or 0)+1 end,
        SetVisibility=function(self, value) self.visibility=value; uiVisibilityWrites=uiVisibilityWrites+1 end }, { WidgetTree={} })
    return uiRoot
end
uiClasses.widgetLibrary.SetInputMode_UIOnlyEx=function() end
uiClasses.widgetLibrary.SetInputMode_GameOnly=function() end
local slotMethods = { SetAnchors=function(self,v) self.anchors=v end, SetAlignment=function(self,v) self.alignment=v end,
    SetAutoSize=function(self,v) self.autoSize=v end, SetPosition=function(self,v) self.position=v end,
    SetSize=function(self,v) self.size=v end, SetZOrder=function(self,v) self.zOrder=v end }
StaticConstructObject = function(cls, outer, name)
    if cls.path == "/Script/UMG.CanvasPanel" then
        local objectName = name:ToString()
        local side, track = objectName:match("ArcClip_(%a+)_t(%d+)")
        local obj = class({ IsValid=function() return true end, SetClipping=function(self,v) self.clipping=v end,
            SetVisibility=function(self,v) self.visibility=v; uiVisibilityWrites=uiVisibilityWrites+1 end,
            AddChildToCanvas=function(_, child) child.slot=setmetatable({}, { __index=slotMethods }); return child.slot end }, { path=cls.path, name=objectName })
        if side then arcClips[side][tonumber(track)] = obj end
        return obj
    end
    if cls.path == "/Script/UMG.Image" then
        local objectName = name:ToString()
        local side, track = objectName:match("ArcBase_(%a+)_t(%d+)")
        local fillSide, fillTrack = objectName:match("ArcFill_(%a+)_t(%d+)")
        local obj = class({ IsValid=function() return true end,
            SetBrushFromTexture=function(self, texture, matchSize) self.texture=texture; uiBrushWrites=uiBrushWrites+1 end,
            SetRenderOpacity=function(self, opacity) self.RenderOpacity=opacity; uiRenderOpacityWrites=uiRenderOpacityWrites+1 end,
            SetColorAndOpacity=function(self, c) self.color=c; uiColorWrites=uiColorWrites+1 end,
            SetVisibility=function(self, v) self.visibility=v; uiVisibilityWrites=uiVisibilityWrites+1 end }, {
            name=objectName, texture=nil,
        })
        if side then arcImages[side][tonumber(track)] = obj end
        if fillSide then arcFills[fillSide][tonumber(fillTrack)] = obj end
        if objectName:find("SlotCheck",1,true) or objectName:find("SlotModulePlaceholder",1,true)
            or objectName=="SlotPanelSeparatorColumn" then slotPanelImages[objectName]=obj end
        return obj
    end
    if cls.path == "/Script/UMG.ProgressBar" then
        local objectName = name:ToString()
        local side, track = objectName:match("WeaponBar_(%a+)_t(%d+)")
        local obj = class({ IsValid=function() return true end,
            SetPercent=function(self, value) self.percent=value; self.percentWrites=(self.percentWrites or 0)+1; uiPercentWrites=uiPercentWrites+1 end,
            SetFillColorAndOpacity=function(self, color) self.fillColor=color; uiFillColorWrites=uiFillColorWrites+1 end,
            SetRenderOpacity=function(self, opacity) self.renderOpacity=opacity; uiRenderOpacityWrites=uiRenderOpacityWrites+1 end,
            SetVisibility=function(self, value) self.visibility=value; uiVisibilityWrites=uiVisibilityWrites+1 end,
        }, { name=objectName, percent=nil, fillColor=nil, renderOpacity=nil, visibility=nil, percentWrites=0 })
        side, track = side or "right", tonumber(track) or 1
        nativeBars[side][track] = obj
        return obj
    end
    if cls.path == "/Script/UMG.TextBlock" then
        local objectName=name:ToString()
        local obj=class({IsValid=function() return true end,SetText=function(self,v) self.text=v end,
            SetVisibility=function(self,v) self.visibility=v end,
            SetColorAndOpacity=function(self,c)
                if type(c)~="table" or type(c.SpecifiedColor)~="table" then error("TextBlock color requires FSlateColor.SpecifiedColor") end
                self.color=c
            end},{name=objectName})
        if objectName:find("Slot",1,true) or objectName:find("ChassisInventory",1,true) then slotPanelText[objectName]=obj end
        if objectName == "ArcAimAssistStatus" then arcAimStatusText = obj end
        return obj
    end
    error("unexpected widget class " .. tostring(cls.path))
end

StaticFindObject = function(path)
    if path == "/Script/UMG.Default__WidgetBlueprintLibrary" then return uiClasses.widgetLibrary end
    if path == "/Script/UMG.UserWidget" then return uiClasses.userWidget end
    if path == "/Script/UMG.CanvasPanel" then return uiClasses.canvas end
    if path == "/Script/UMG.Image" then return uiClasses.image end
    if path == "/Script/UMG.ProgressBar" then return uiClasses.progressBar end
    if path == "/Script/UMG.TextBlock" then return uiClasses.textBlock end
    if path == "/Script/UMG.Default__WidgetLayoutLibrary" then return class({IsValid=function() return true end,
        GetMousePositionOnViewport=function() return {X=mockMouse.X,Y=mockMouse.Y} end,
        -- 125% Windows/UI scale: GetMousePositionOnViewport is already local
        -- (960,540 at centre), while the backing viewport reports 2400x1350px.
        GetViewportSize=function() return {X=2400,Y=1350} end,GetViewportScale=function() return 1.25 end}) end
    if path == "/Script/Engine.Default__GameplayStatics" then return class({IsValid=function() return true end,
        SetGamePaused=function(_,world,paused) pauseCalls=pauseCalls+1; mockPaused=paused; return true end}) end
    if path == "/Script/Engine.Default__KismetSystemLibrary" then return class({IsValid=function() return true end,
        ExecuteConsoleCommand=function(_,pcArg,command) nativeAimCommands[#nativeAimCommands+1]=command end}) end
    if path == "/Script/Engine.Default__KismetRenderingLibrary" then return class({ IsValid=function() return true end,
        ImportFileAsTexture2D=function(_, pc, filePath)
            importedTextureCount = importedTextureCount + 1
            return class({ IsValid=function() return true end, filePath=filePath })
        end }) end
    if path == "/Script/FMODStudio.Default__FMODBlueprintStatics" then return class({ IsValid=function() return true end,
        PlayEventAttached=function() fmodStarts=fmodStarts+1; return class({ IsValid=function() return true end,
            GetAddress=function() return 4242 end,
            SetParameter=function(_,name,value) fmodParameters[#fmodParameters+1]={name=name,value=value} end,
            Stop=function() fmodStops=fmodStops+1 end }) end,
        PlayEvent2D=function() fmodFires=fmodFires+1; return class({ IsValid=function() return true end,
            SetParameter=function(_,name,value) fmodParameters[#fmodParameters+1]={name=name,value=value} end }) end }) end
    return { IsValid=function() return true end }
end
LoadAsset = function(path)
    if type(path) == "string" and path:find("/Game/FMOD/Events/", 1, true) then return { IsValid=function() return true end, path=path } end
    if type(path)=="string" and path:find("/Game/UI/Assets/Icons/Feedback/",1,true) then return {IsValid=function() return true end,path=path} end
    return nil
end

local function tick()
    local ran = false
    while true do
        local found = nil
        for i, action in ipairs(scheduled) do
            if action.due <= mockNow + 0.0000001 then found = i; break end
        end
        if not found then return ran end
        local action = table.remove(scheduled, found)
        action.callback(); ran = true
    end
end
local function nativeInput(vk, down) assert(_G.TWFNativeInputEvent(vk, down and 1 or 0) == true) end

dofile("TadpoleWeaponFramework/Scripts/main.lua")
local api = assert(_G.TadpoleWeaponFrameworkAPI and rawget(_G, "TadpoleWeaponFrameworkAPI"))
assert(api.version == "0.49.4" and #api.getWeaponSlots("scout_ray") == 4 and #api.getWeaponSlots("haul") == 2
    and #api.getWeaponSlots("tadpole") == 0 and #api.getWeaponSlots("seafrog") == 0,
    "host-keyed physical slot catalogs are wrong")
local raySlotInventory=api.getChassisSlotInventory("scout_ray")
local haulSlotInventory=api.getChassisSlotInventory("haul")
assert(raySlotInventory.shape.width==4 and raySlotInventory.shape.height==1 and #raySlotInventory.items==4
    and haulSlotInventory.shape.width==2 and haulSlotInventory.shape.height==1 and #haulSlotInventory.items==2,
    "chassis slot inventories must expose their 4x1 Ray and 2x1 Haul shapes")
local startupModules=api.getProjectileModules()
assert(#startupModules==1 and startupModules[1].id=="feedback_resonator"
    and startupModules[1].kind=="placeholder" and startupModules[1].count==1,
    "built-in Provider did not receive exactly one placeholder module")
local missingDamage=api.publishDirectDamage({sourceId="author.test:gun",projectileId=3,
    hitLocation={X=1,Y=2,Z=3},radiusCentimeters=8,damage=25,ignoreHitCooldown=true})
assert(not missingDamage.submitted and missingDamage.reason=="damage_backend_unavailable" and not api.getDamageServiceState().backendAvailable)
local damageRoot="DamageFramework/Public/"
sharedValues[damageRoot.."Available"]=true
sharedValues[damageRoot.."ProtocolVersion"]=1
sharedValues[damageRoot.."QueueSlots"]=128
local damageLane=damageRoot.."Publishers/tadpole-weapon-framework/"
sharedValues[damageLane.."Available"]=true
sharedValues[damageLane.."QueueSlots"]=128
sharedValues[damageLane.."RequestId"]=20
sharedValues["KillableCreatures/PublicHook/RequestId"]=999 -- KC dependency must be ignored entirely
local damageReceipt=api.publishDirectDamage({sourceId="author.test:gun",projectileId=3,
    hitLocation={X=1,Y=2,Z=3},radiusCentimeters=8,damage=25,ignoreHitCooldown=true})
assert(damageReceipt.submitted and damageReceipt.requestId==21 and damageReceipt.backend=="damage_framework" and damageReceipt.mode=="area" and damageReceipt.healthApplied==false and damageReceipt.consumed==false,
    "public damage API did not publish receipt")
assert(sharedValues[damageLane.."Queue/21"]=="AREA|1.000|2.000|3.000|8.000|25.000|3"
    and sharedValues[damageLane.."RequestId"]==21 and sharedValues["KillableCreatures/PublicHook/RequestId"]==999,
    "DamageFramework publisher slot must be written before commit; KC keys stay untouched")
local damageState=api.getExtensionState().damage
assert(damageState and damageState.backend=="damage_framework" and damageState.backendAvailable and damageState.protocolVersion==1 and damageState.publisherId=="tadpole-weapon-framework" and damageState.queueSlots==128 and damageState.published==1 and damageState.lastRequestId==21)

-- Loading may hand the one-shot native-host class preload to the GameThread.
-- Once drained, idle driving schedules no further runtime work or HUD work.
assert(#scheduled <= 1, "loading started recurring callbacks")
if #scheduled == 1 then assert(tick(), "one-shot host preload did not drain") end
assert(#scheduled == 0 and not tick() and #scheduled == 0)
assert(#api.getWeaponInstallations("scout_ray") == 1 and api.getWeaponInstallations("scout_ray")[1].hardpoint == "inner")
assert(api.getWeaponInstallations("haul")[1].hardpoint == "outer" and #api.getWeaponInstallations("tadpole") == 0)
assert(uiRoot == nil and next(arcImages.right) == nil and uiColorWrites == 0 and uiVisibilityWrites == 0,
    "idle driving constructed or painted HUD widgets")
-- Ordinary driving keys (W here) are seen by the OS bridge but filtered in the
-- pure callback: they cannot schedule game-thread work.
nativeInput(0x57, true); nativeInput(0x57, false)
assert(#scheduled == 0 and uiRoot == nil and uiColorWrites == 0, "unbound driving key woke the game-thread runtime")

-- Ctrl+F toggles aim assist; it starts disabled and leaves ordinary firing
-- unchanged in this engine-free smoke mock (no camera manager available).
assert(api.isAimAssistEnabled() == false)
nativeInput(0xA2, true); nativeInput(0x46, true); tick()
assert(api.isAimAssistEnabled() == true, "Ctrl+F did not enable aim assist")
local sawAimContext, sawAimSlot, sawAimEnabled = false, false, false
for _,command in ipairs(nativeAimCommands) do
    if command:find("__TWF_Internal_AimSetContext 64 c8 ",1,true) then sawAimContext=true end
    if command:find("__TWF_Internal_AimAddSlot 1 scout_ray:right:inner ",1,true) then sawAimSlot=true end
    if command=="__TWF_Internal_AimSetEnabled 1" then sawAimEnabled=true end
end
assert(sawAimContext and sawAimSlot and sawAimEnabled,
    "native AimResolver did not receive session, slot and enabled configuration: " .. table.concat(nativeAimCommands, " | "))
assert(nativeAimCommands[#nativeAimCommands] == "__TWF_Internal_AimSetEnabled 1",
    "enabling AutoAim did not notify the native resolver")
assert(arcAimStatusText == nil and uiRoot == nil, "AutoAim caption must not create a HUD while arcs are hidden")
nativeInput(0x46, false); nativeInput(0x46, true); tick()
assert(api.isAimAssistEnabled() == false, "second Ctrl+F did not disable aim assist")
assert(nativeAimCommands[#nativeAimCommands] == "__TWF_Internal_AimSetEnabled 0",
    "disabling AutoAim did not notify the native resolver")
assert(arcAimStatusText == nil, "AutoAim caption appeared without a visible arc")
nativeInput(0x46, false); nativeInput(0xA2, false); tick()

-- Early release: Space is a keyboard primary key. Only the physical down event
-- wakes Lua; native mask driver owns all in-between visuals.
local capturedPrint, detailedLogObserved = print, false
print = function(...)
    local line = tostring((...))
    if line:find("[TadpoleWeaponFramework] hold started:", 1, true) then detailedLogObserved = true end
    return capturedPrint(...)
end
mockNow = 100.0; nativeInput(0x20, true) -- VK_SPACE
assert(#scheduled == 1); tick()
print = capturedPrint
assert(detailedLogObserved, 'English LogLevel "Detailed" did not enable level-2 logs')
assert(api.getActiveWeaponHost().id == "scout_ray" and #api.getMounts() == 2)
assert(fmodStarts == 1 and fmodStops == 0 and uiRoot and uiRoot.visibility == 3)
assert(arcAimStatusText and arcAimStatusText.text == "AutoAim: Off" and arcAimStatusText.visibility == 3,
    "AutoAim Off caption did not appear with the right arc")
assert(arcAimStatusText.slot.position.X == 220 and arcAimStatusText.slot.position.Y == 164
    and arcAimStatusText.slot.size.X == 140 and arcAimStatusText.slot.size.Y == 22,
    "AutoAim caption was not moved below the right arc")
assert(#fmodParameters==2 and fmodParameters[1].name=="charge_amount" and fmodParameters[1].value==0.0
    and fmodParameters[2].value==0.0,
    "original feedback charge loop did not initialize charge_amount through cue + ramp plugin")
assert(importedTextureCount == 2 and arcImages.right[1] and arcFills.right[1] and arcClips.right[1]
    and arcImages.right[2] == nil and next(arcImages.left) == nil, "first arc track should need only base+mask textures")
local innerBase, innerFill, innerClip = arcImages.right[1], arcFills.right[1], arcClips.right[1]
assert(innerBase.visibility == 3 and innerClip.visibility == 3 and innerClip.clipping == 1)
assert(innerBase.texture.filePath:find("arc_right_inner_f00.png", 1, true))
assert(innerFill.texture.filePath:find("arc_right_inner_mask.png", 1, true))
assert(innerFill.RenderOpacity == 1.0 and innerFill.slot.position.Y == 0.0, "raw duration activates native mask driver")
near(innerBase.color.A, 0.86, "runtime opacity tint")
assert(#scheduled == 1, "only the opt-in audio parameter ramp scheduled one timer")
mockNow = 100.05; assert(tick()); assert(#scheduled == 1 and innerFill.RenderOpacity == 1.0,
    "ramp callback updated audio only; native HUD made no Lua image writes")
local rampMid=fmodParameters[#fmodParameters]
assert(rampMid.name=="charge_amount" and rampMid.value>0.0 and rampMid.value<1.0,"charge_amount did not advance")
mockNow = 100.06; nativeInput(0xA2, true); nativeInput(0x46, true); tick()
assert(api.isAimAssistEnabled() and arcAimStatusText.text == "AutoAim: On" and arcAimStatusText.visibility == 3,
    "toggling aim on while the right arc is visible did not update the caption")
assert(arcAimStatusText.color.SpecifiedColor.R == 1.0 and arcAimStatusText.color.SpecifiedColor.G == 0.35,
    "enabled AutoAim caption did not use the accent colour")
nativeInput(0x46, false); nativeInput(0x46, true); tick()
assert(not api.isAimAssistEnabled() and arcAimStatusText.text == "AutoAim: Off")
nativeInput(0x46, false); nativeInput(0xA2, false); tick()
mockNow = 100.10; nativeInput(0x20, false); tick()
assert(#nativeLaunches == 0 and fmodStops == 1 and fmodFires == 0 and uiRoot.visibility == 1)
assert(#scheduled == 1 and innerFill.RenderOpacity == -1.0, "cancel stopped ramp rescheduling; at most one stale timer remains")

-- Full charge: no Lua boundary polling; C++ native Tick owns elapsed and edge.
tadpoleActorRotation={Pitch=0,Yaw=0,Roll=90}
mockCameraRotation={Pitch=25,Yaw=90,Roll=-40}
sharedValues["SN2ModSettingsRemade/TadpoleWeaponFramework/LaunchForwardBoostMetersPerSecond"] = 5.0
mockNow = 100.20; nativeInput(0x20, true); tick()
assert(fmodStarts == 2 and #scheduled == 1 and innerFill.RenderOpacity == 1.0,"new feedback hold did not arm audio ramp")
mockNow = 100.37; assert(tick()); assert(#scheduled == 1 and innerFill.RenderOpacity == 1.0)
local brushWritesBefore, visibilityWritesBefore = uiBrushWrites, uiVisibilityWrites
mockNow = 100.54; assert(tick())
assert(uiBrushWrites == brushWritesBefore and uiVisibilityWrites == visibilityWritesBefore,
    "visual increments happen in C++ without Lua UImage writes")
mockNow = 101.22; tick()
assert(uiRoot.visibility == 3 and #scheduled == 0 and innerFill.RenderOpacity == 1.0)
nativeInput(0x20, false); tick()
assert(#nativeLaunches == 1 and fmodStarts == 2 and fmodStops == 2 and fmodFires == 1)
assert(fmodParameters[#fmodParameters].name=="charge_amount" and fmodParameters[#fmodParameters].value==1.0,
    "original SecondaryBlast one-shot did not receive charge_amount=1")
assert(uiRoot.visibility == 1 and #scheduled == 0, "firing left work scheduled")
assert(importedTextureCount == 2 and innerFill.RenderOpacity == -1.0, "collapse stops driver and reuses textures")
near(nativeLaunches[1].actor.SpawnLocation.X,310); near(nativeLaunches[1].actor.SpawnLocation.Y,20)
near(nativeLaunches[1].actor.SpawnLocation.Z,-90,
    "rolled Scout Ray hardpoint must rotate with actor attitude instead of staying on camera-plane offsets")
near(nativeLaunches[1].direction.X,1); near(nativeLaunches[1].direction.Y,0); near(nativeLaunches[1].direction.Z,0,
    "projectile direction must use carrier forward and ignore crosshair/camera yaw")
-- The provider's own velocity is preserved and the sampled world vector is
-- added component-wise. MaxSpeed is extended only because the sum exceeds it.
local firstPm = nativeLaunches[1].actor.ProjectileMovement
near(firstPm.Velocity.X, 2412 + 1000 + 500, "provider + inherited carrier + one-shot forward 5 m/s boost X")
near(firstPm.Velocity.Y, 0 + 2500, "boost Y")
near(firstPm.Velocity.Z, 0 - 500, "boost Z")
tadpoleActorRotation={Pitch=0,Yaw=0,Roll=0}
mockCameraRotation={Pitch=0,Yaw=0,Roll=0}
sharedValues["SN2ModSettingsRemade/TadpoleWeaponFramework/LaunchForwardBoostMetersPerSecond"] = 0
local firstBoostedSpeed = math.sqrt((2412 + 1000 + 500)^2 + 2500^2 + (-500)^2)
near(firstPm.MaxSpeed, firstBoostedSpeed + 0.001, "boosted MaxSpeed")
assert(nativeLaunches[1].actor.BubbleSpeed == 2412 and nativeLaunches[1].actor.BubbleRange == 1357,
    "kinematic boost must not rewrite intrinsic projectile tuning")
-- 150 m is converted using the post-boost speed and overrides PFR's longer
-- 5 s lifetime (which at this speed would travel about 213 m).
near(nativeLaunches[1].actor:GetLifeSpan(), 15000 / firstBoostedSpeed, "150 m native lifespan")
assert(nativeLaunches[1].actor.lifeSpanWrites == 1, "distance cap should write native lifespan once")

-- Rapid release/press through the alternate key is delivered as real edges.
-- No grace window or polled re-arm state is needed.
mockNow = 101.30; nativeInput(0x4B, true); nativeInput(0x4B, false); tick() -- VK_K
assert(#nativeLaunches == 1 and fmodStarts == 3 and fmodStops == 3,
    "same-frame alternate-key tap was lost or fired before full charge")
assert(#scheduled == 1,"cancelled rapid tap leaves only its stale audio ramp timer")

-- Even if both keyboard edges wait until release to reach the game thread, their
-- physical timestamps drive the same state machine and a full hold fires.
mockNow = 102.0; nativeInput(0x4B, true)
assert(#scheduled == 2) -- stale ramp timer + deliberately queued key-down action
mockNow = 103.01; nativeInput(0x4B, false)
assert(#scheduled == 3); tick()
assert(#nativeLaunches == 2 and fmodStarts == 4 and fmodStops == 4 and fmodFires == 2,
    "delayed down/up pair did not fire from physical hold duration")
assert(#scheduled == 1 and uiRoot.visibility == 1) -- new hold's stale ramp timer

-- X now cycles only the primary preset pointer. Preset2 is empty by default,
-- then three more presses wrap 2 -> 3 -> 4 -> 1.
mockNow = 104.0; nativeInput(0x58, true); nativeInput(0x58, false); tick() -- VK_X
assert(api.getPrimaryPreset()==2 and api.isSlotActive("scout_ray:right:inner")==false,
    "X did not switch primary key to empty preset2")
for _=1,3 do nativeInput(0x58,true); nativeInput(0x58,false); tick() end
assert(api.getPrimaryPreset()==1 and api.isSlotActive("scout_ray:right:inner")==true,
    "X did not wrap primary presets back to1")
-- Number shortcuts select the corresponding visual preset column directly.
-- They only move the primary pointer and never fire, schedule a shot or alter
-- which presets are enabled.
local launchesBeforePresetKeys, firesBeforePresetKeys, startsBeforePresetKeys=#nativeLaunches,fmodFires,fmodStarts
for _,entry in ipairs({{0x32,2},{0x33,3},{0x34,4},{0x31,1}}) do
    mockNow=mockNow+0.01; nativeInput(entry[1],true); nativeInput(entry[1],false); tick()
    assert(api.getPrimaryPreset()==entry[2],"number shortcut did not select its matching primary preset")
    assert(api.isSlotActive("scout_ray:right:inner")==(entry[2]==1),
        "number shortcut changed preset membership instead of only selecting a column")
end
assert(#nativeLaunches==launchesBeforePresetKeys and fmodFires==firesBeforePresetKeys and fmodStarts==startsBeforePresetKeys,
    "number preset shortcuts fired or started a charge")

-- Preset shortcuts are ordinary live-rebindable settings. Five is not watched
-- initially, so its first press also exercises on-demand settings refresh.
sharedValues["SN2ModSettingsRemade/TadpoleWeaponFramework/PrimaryPreset2Key"]="Five"
mockNow=mockNow+0.01; nativeInput(0x35,true); nativeInput(0x35,false); tick()
assert(api.getPrimaryPreset()==2,"rebound direct preset shortcut was not discovered on first press")
sharedValues["SN2ModSettingsRemade/TadpoleWeaponFramework/PrimaryPreset2Key"]="Two"
mockNow=mockNow+0.01; nativeInput(0x32,true); nativeInput(0x32,false); tick()
assert(api.getPrimaryPreset()==2,"restored Two shortcut should select preset2")
mockNow=mockNow+0.01; nativeInput(0x31,true); nativeInput(0x31,false); tick()
assert(api.getPrimaryPreset()==1)
-- Change carrier velocity before the next shot: each launch must sample anew.
vehicleVelocity = { X=0, Y=-1000, Z=500 }
mockNow = 105.0; nativeInput(0x20, true); tick()
assert(importedTextureCount == 2 and arcImages.right[2] == nil and arcFills.right[2] == nil and next(arcImages.left) == nil,
    "unbound slot 2 must not acquire a second feedback instance or HUD track")
assert(innerFill.RenderOpacity == 1.0)
mockNow = 106.01; nativeInput(0x20, false); tick()
assert(#nativeLaunches == 3 and nativeLaunches[3].actor.SpawnLocation.Y == 140,
    "unexpected cycle must leave feedback on slot 1 at right 120 cm / forward 300 cm")
assert(uiRoot.visibility == 1 and importedTextureCount == 2 and innerFill.RenderOpacity == -1.0)
local thirdPm = nativeLaunches[3].actor.ProjectileMovement
near(thirdPm.Velocity.X, 2412, "resampled carrier X")
near(thirdPm.Velocity.Y, -1000, "resampled carrier Y")
near(thirdPm.Velocity.Z, 500, "resampled carrier Z")
-- At the slower resulting speed 150 m would take ~5.64 s; PFR's existing
-- shorter 5 s lifespan wins and must not be extended to force 150 m.
assert(math.abs(nativeLaunches[3].actor:GetLifeSpan() - 5.0) < 0.000001,
    "distance cap extended a provider's shorter lifespan")
assert(nativeLaunches[3].actor.lifeSpanWrites == 0, "provider-limited flight was rewritten")
assert(#scheduled == 0 and fmodFires == 3)

-- Space and its alternate K are two ways to hold one channel. It starts once,
-- stays held when either key is still down, and resolves when the last is released.
mockNow = 107.0; nativeInput(0x20, true); tick()
mockNow = 107.50; nativeInput(0x4B, true); tick()
assert(fmodStarts == 6, "second fire key restarted an already-held channel")
assert(#scheduled == 1, "only opt-in audio ramp remains scheduled while held")
mockNow = 107.60; nativeInput(0x20, false); tick()
assert(#nativeLaunches == 3 and fmodStops == 5, "releasing one of two fire keys resolved early")
mockNow = 108.20; nativeInput(0x4B, false); tick()
assert(#nativeLaunches == 4 and fmodStarts == 6 and fmodStops == 6 and fmodFires == 4,
    "releasing the last held fire key did not fire")
assert(#scheduled == 0 and uiRoot.visibility == 1)

-- Diagnostic salvo fires all bound instances (currently only slot 1) and
-- creates no runtime timer. Scale zero leaves provider velocity untouched.
sharedValues["SN2ModSettingsRemade/TadpoleWeaponFramework/CarrierVelocityScale"] = 0.0
console.TWF_Fire("TWF_Fire", { "right_salvo" }); tick()
assert(#nativeLaunches == 5 and fmodFires == 5 and #scheduled == 0)
for index = 5, 5 do
    local pm = nativeLaunches[index].actor.ProjectileMovement
    near(pm.Velocity.X, 2412, "scale zero X"); near(pm.Velocity.Y, 0, "scale zero Y"); near(pm.Velocity.Z, 0, "scale zero Z")
    near(pm.MaxSpeed, 2412, "scale zero MaxSpeed")
    assert(nativeLaunches[index].actor.lifeSpanWrites == 0 and nativeLaunches[index].actor:GetLifeSpan() == 5.0,
        "scale-zero salvo should preserve the shorter PFR lifespan")
end

-- A live rebind is discovered by the first press of the new key, still without
-- any settings timer. One is the new primary; releasing early cancels normally.
sharedValues["SN2ModSettingsRemade/TadpoleWeaponFramework/FireKey"] = "One"
sharedValues["SN2ModSettingsRemade/TadpoleWeaponFramework/FireKey_Alt"] = ""
assert(api.setPrimaryPreset(2)==true)
mockNow=108.8; nativeInput(0x31,true); tick()
assert(api.getPrimaryPreset()==2 and #scheduled==0,
    "a number key bound to fire must keep fire priority and not switch presets")
nativeInput(0x31,false); tick()
assert(api.setPrimaryPreset(1)==true)
tick()
mockNow = 109.0; nativeInput(0x31, true); assert(#scheduled == 1); tick() -- VK_1
assert(fmodStarts == 7 and uiRoot.visibility == 3)
nativeInput(0x31, false); tick()
assert(fmodStops == 7 and #nativeLaunches == 5 and uiRoot.visibility == 1)
assert(#scheduled <= 1, "early release scheduled additional work")
mockNow = 109.17; tick()
assert(#scheduled == 0, "the already-due progress boundary did not expire once")

-- Switch HUD style at runtime: native horizontal ProgressBars above the
-- crosshair line. Only bound/active slot 1 is created; arc root collapses and
-- never shares drawing with the bar root.
local arcRoot = uiRoot
local brushesBeforeBars = uiBrushWrites
sharedValues["SN2ModSettingsRemade/TadpoleWeaponFramework/HudStyle"] = "侧栏进度条"
mockNow = 110.0; nativeInput(0x31, true); tick()
assert(arcRoot.visibility == 1 and uiRoot ~= arcRoot and uiRoot.visibility == 3, "style switch did not swap HUD roots")
assert(nativeBars.right[1] and nativeBars.right[2] == nil and next(nativeBars.left) == nil,
    "bar style should create exactly the active slot 1")
local innerBar = nativeBars.right[1]
assert(innerBar.visibility == 3 and innerBar.Percent == 1.0 and innerBar.percentWrites == 0,
    "hold start passes duration=1.0 as raw native signal; Lua must not call SetPercent")
assert(innerBar.slot.position.X == 180 and innerBar.slot.position.Y == -64 and innerBar.slot.size.X == 128 and innerBar.slot.size.Y == 10,
    "right-side first-row bar geometry")
assert(uiRoot.visibility == 3 and #scheduled == 1, "only audio ramp timer is active; bar still uses native continuous signal")

mockNow = 110.17; tick()
assert(innerBar.Percent == 1.0 and innerBar.visibility == 3 and innerBar.percentWrites == 0 and #scheduled == 1,
    "segment boundary must not wake Lua or rewrite target in native continuous mode")
assert(uiBrushWrites == brushesBeforeBars, "bar style must not import or bind any HUD texture")

mockNow = 111.02; tick()
near(innerBar.Percent, 1.0, "duration remains active until release")
assert(innerBar.percentWrites == 0 and uiRoot.visibility == 3 and #scheduled == 0)
nativeInput(0x31, false); mockNow = 111.10; tick()
assert(#nativeLaunches == 6 and fmodStarts == 8 and fmodStops == 8 and fmodFires == 6)
assert(uiRoot.visibility == 1 and innerBar.visibility == 3 and innerBar.Percent == -1.0,
    "collapsed bar root reused and tells native driver to stop")

-- Switch back to arc style: reuse its prebuilt frames and collapse bar root.
local barRoot = uiRoot
sharedValues["SN2ModSettingsRemade/TadpoleWeaponFramework/HudStyle"] = "弧形槽"
mockNow = 112.0; nativeInput(0x31, true); tick()
assert(arcRoot.visibility == 3 and barRoot.visibility == 1, "switching back to arc style failed")
assert(arcFills.right[1].RenderOpacity == 1.0 and nativeBars.right[2] == nil, "arc should reuse cached base/mask only")
nativeInput(0x31, false); tick()
assert(fmodStarts == 9 and fmodStops == 9 and #nativeLaunches == 6 and arcRoot.visibility == 1)

-- Disabling the selected physical slot through the public state API cancels
-- an in-flight hold and its HUD/loop even when the fire key is still held.
local launchesBeforeDisable = #nativeLaunches
nativeInput(0x31, true); tick()
assert(fmodStarts == 10 and arcRoot.visibility == 3 and #scheduled == 2)
assert(api.setSlotActive("scout_ray:right:inner", false) == true)
nativeInput(0x31, false); tick()
assert(#nativeLaunches == launchesBeforeDisable and fmodStops == 10 and arcRoot.visibility == 1 and #scheduled == 2,
    "disabling a held slot fired or left its native HUD running")
assert(api.setSlotActive("scout_ray:right:inner", true) == true)

-- Ctrl+U opens the modal slot panel; clicking independent checkboxes toggles
-- stable physical-slot activation. Like the native PDA, the world keeps running:
-- the panel only owns UI input and the cursor while open.
nativeInput(0xA2, true); nativeInput(0x55, true); tick()
assert(mockPaused==false and pauseCalls==0 and pc.bShowMouseCursor==true and uiRoot.visibility==3,"Ctrl+U did not open the non-pausing PDA-style panel")
assert(uiRoot.viewportZ==300 and (uiRoot.viewportAdds or 0)==1,"normal management panel viewport layer changed unexpectedly")
assert(slotPanelText.SlotPanelTitle and slotPanelText.SlotPanelTitle.text=="WEAPON HARDPOINTS" and slotPanelText.SlotPanelTitle.color.SpecifiedColor,
    "panel title text/color missing")
assert(slotPanelText.SlotLabel_scout_ray_right_inner and slotPanelText.SlotLabel_scout_ray_right_inner.text=="R1  inner" and slotPanelText.SlotLabel_scout_ray_right_inner.color.SpecifiedColor,
    "right inner row label text/color missing")
assert(slotPanelText.SlotPanelFooter and slotPanelText.SlotPanelFooter.text:find("Ctrl+U",1,true),
    "panel footer shortcut hint missing")
assert(slotPanelImages.SlotCheck_scout_ray_right_inner and slotPanelImages.SlotModulePlaceholder_scout_ray_right_inner
    and slotPanelImages.SlotCheckPrimaryP2_scout_ray_right_inner and slotPanelImages.SlotCheckPrimaryP3_scout_ray_right_inner
    and slotPanelImages.SlotCheckPrimaryP4_scout_ray_right_inner and slotPanelImages.SlotCheckSecondary_scout_ray_right_inner,
    "unified row did not create module placeholder, four primary preset boxes and secondary box")
assert(slotPanelImages.SlotModulePlaceholder_scout_ray_right_inner.slot.position.X == -95
    and slotPanelImages.SlotCheck_scout_ray_right_inner.slot.position.X == -10
    and slotPanelImages.SlotCheckPrimaryP2_scout_ray_right_inner.slot.position.X == 45
    and slotPanelImages.SlotCheckPrimaryP3_scout_ray_right_inner.slot.position.X == 100
    and slotPanelImages.SlotCheckPrimaryP4_scout_ray_right_inner.slot.position.X == 155
    and slotPanelImages.SlotCheckSecondary_scout_ray_right_inner.slot.position.X == 250,
    "column order must be module | primary1..4 | separator | secondary")
assert(slotPanelText.SlotPanelHeaderSlot and slotPanelText.SlotPanelHeaderSlot.text=="SLOT"
    and slotPanelText.SlotPanelHeaderModule and slotPanelText.SlotPanelHeaderModule.text=="MODULE"
    and slotPanelText.SlotPanelHeaderSecondary and slotPanelText.SlotPanelHeaderSecondary.text=="ALT FIRE",
    "unified column headers missing")
assert(slotPanelText.SlotPanelHeaderPrimary.text=="PRIMARY PRESETS" and slotPanelText.SlotPanelHeaderPrimary.slot.position.Y==-200,
    "primary preset group heading must occupy its own row")
assert(slotPanelText.SlotPanelHeaderModule.slot.position.X==-115 and slotPanelText.SlotPanelHeaderModule.slot.size.X==80
    and slotPanelText.SlotPanelHeaderSecondary.slot.position.X==228 and slotPanelText.SlotPanelHeaderSecondary.slot.size.X==92,
    "English headings must be widened and centred without crowding adjacent columns")
local separatorLine=slotPanelImages.SlotPanelSeparatorColumn
assert(separatorLine and separatorLine.slot.position.X==220 and separatorLine.slot.position.Y==-151
    and separatorLine.slot.size.X==2 and separatorLine.slot.size.Y==320
    and separatorLine.color.R==1 and separatorLine.color.G==1 and separatorLine.color.B==1 and separatorLine.color.A==.78,
    "separator must be a directly drawn white 2x320 line, not a font glyph")
assert(slotPanelText.SlotPanelPresetTriangle_1.visibility==3 and slotPanelText.SlotPanelPresetTriangle_2.visibility==1,
    "arrow must initially mark primary preset1")
assert(slotPanelText.SlotPanelPresetTriangle_1.text=="▼" and slotPanelText.SlotPanelPresetTriangle_1.slot.position.Y==-177,
    "primary preset marker must be a downward arrow above column numbers")
assert(api.isSlotActive("scout_ray:right:inner")==true and #api.getWeaponSlots()==4)
assert(api.isSlotSecondaryActive("scout_ray:right:inner")==false,"secondary must default off")
mockMouse={X=960+10,Y=540-76}; nativeInput(0x01,true); tick(); nativeInput(0x01,false); tick()
assert(api.isSlotActive("scout_ray:right:inner")==false,"checkbox click did not disable Scout right:inner")
assert(api.isSlotSecondaryActive("scout_ray:right:inner")==false,"primary click changed secondary")
nativeInput(0x01,true); tick(); nativeInput(0x01,false); tick()
assert(api.isSlotActive("scout_ray:right:inner")==true,"independent checkbox did not re-enable")
mockMouse={X=960+270,Y=540-76}; nativeInput(0x01,true); tick(); nativeInput(0x01,false); tick()
assert(api.isSlotSecondaryActive("scout_ray:right:inner")==true,"secondary checkbox click did not enable secondary role")
assert(api.isSlotActive("scout_ray:right:inner")==true,"secondary click changed primary")
nativeInput(0x01,true); tick(); nativeInput(0x01,false); tick()
assert(api.isSlotSecondaryActive("scout_ray:right:inner")==false,"secondary checkbox did not toggle back off")
nativeInput(0x01,true); tick(); nativeInput(0x01,false); tick()
assert(api.isSlotSecondaryActive("scout_ray:right:inner")==true,"secondary checkbox did not re-enable")
mockMouse={X=960+10,Y=540+72}; nativeInput(0x01,true); tick(); nativeInput(0x01,false); tick()
assert(api.isSlotActive("scout_ray:left:inner")==true,"unavailable empty hardpoint must be non-interactive")
mockMouse={X=960+65,Y=540-76}; nativeInput(0x01,true); tick(); nativeInput(0x01,false); tick()
assert(api.isSlotPresetActive("scout_ray:right:inner",2)==true and api.getPrimaryPreset()==1,"preset2 checkbox did not toggle its own preset independently")
nativeInput(0x01,true); tick(); nativeInput(0x01,false); tick()
assert(api.isSlotPresetActive("scout_ray:right:inner",2)==false,"preset2 toggle back failed")
mockMouse={X=960+120,Y=540-132}; nativeInput(0x01,true); tick(); nativeInput(0x01,false); tick()
assert(slotPanelText.SlotPanelPresetTriangle_3.visibility==3 and slotPanelText.SlotPanelPresetTriangle_1.visibility==1,
    "clicking preset column header did not move triangle to preset3")
mockMouse={X=960+10,Y=540-132}; nativeInput(0x01,true); tick(); nativeInput(0x01,false); tick()
assert(slotPanelText.SlotPanelPresetTriangle_1.visibility==3,"clicking preset1 header did not restore primary preset1")
nativeInput(0x55,false); nativeInput(0xA2,false); nativeInput(0x1B,true); tick()
assert(uiRoot.visibility==1 and pc.bShowMouseCursor==true and mockPaused==false,"closing Esc hides panel but must retain modal capture until release")
nativeInput(0x1B,false); tick()
assert(mockPaused==false and pauseCalls==0 and pc.bShowMouseCursor==false and uiRoot.visibility==1,"Esc did not close normal modal panel")

-- A hidden root can become engine-invalid before the next open. Rebuilding the
-- view must start row coordinates from zero rather than append to stale rows.
local staleRoot=uiRoot
staleRoot.IsValid=function() return false end
nativeInput(0xA2,true); nativeInput(0x55,true); tick(); nativeInput(0x55,false); nativeInput(0xA2,false); tick()
assert(uiRoot~=staleRoot and uiRoot.visibility==3,"invalid root did not rebuild the management panel")
local rebuiltFirstRow=slotPanelImages["SlotModulePlaceholder_scout_ray_right_inner"]
assert(rebuiltFirstRow and rebuiltFirstRow.slot.position.Y==-103,
    "rebuilt panel rows retained stale _orderedRows offset instead of starting inside the border")
nativeInput(0x1B,true); tick(); nativeInput(0x1B,false); tick()
assert(uiRoot.visibility==1 and pc.bShowMouseCursor==false,"rebuilt panel did not close normally")

-- X cycles only the primary preset pointer. Preset2 is empty by default.
nativeInput(0x58,true); nativeInput(0x58,false); tick()
assert(api.getPrimaryPreset()==2 and api.isSlotActive("scout_ray:right:inner")==false and api.isSlotActive("scout_ray:right:outer")==false,
    "X did not switch primary key to preset2")
for _=1,3 do nativeInput(0x58,true); nativeInput(0x58,false); tick() end
assert(api.getPrimaryPreset()==1 and api.isSlotActive("scout_ray:right:inner")==true,
    "X did not wrap primary presets back to preset1")

-- CapsLock is the default secondary fire key. The secondary column is its own
-- role: disabling the primary role leaves the secondary-only weapon usable.
assert(api.isSlotActive("scout_ray:right:inner")==true and api.isSlotSecondaryActive("scout_ray:right:inner")==true)
assert(api.setSlotActive("scout_ray:right:inner",false)==true)
mockNow=120.0; nativeInput(0x14,true); tick() -- VK_CAPITAL
assert(fmodStarts==11 and arcRoot.visibility==3 and #scheduled==1,
    "CapsLock did not start the secondary weapon's native charge loop")
mockNow=121.10; nativeInput(0x14,false); tick()
assert(#nativeLaunches==7 and fmodFires==7 and fmodStops==11 and arcRoot.visibility==1,
    "releasing a full secondary charge did not fire exactly once")
assert(api.setSlotActive("scout_ray:right:inner",true)==true)

-- One instance has one owning trigger. A second role pressed during the first
-- role's hold is ignored; its release neither cancels nor re-homes that hold.
mockNow=130.0; nativeInput(0x31,true); tick()
assert(fmodStarts==12 and arcRoot.visibility==3)
mockNow=130.30; nativeInput(0x14,true); tick()
mockNow=130.40; nativeInput(0x14,false); tick()
assert(#nativeLaunches==7 and fmodStops==11 and arcRoot.visibility==3,
    "secondary press/release interfered with the primary role's active hold")
mockNow=131.10; nativeInput(0x31,false); tick()
assert(#nativeLaunches==8 and fmodFires==8 and fmodStops==12 and arcRoot.visibility==1,
    "original primary owner did not complete and fire once after overlapping input")

-- Bare Tadpole has no physical weapon slot catalog now. Even though it is a
-- recognized host profile, it cannot fire or open the weapon panel.
tadpole.GetCurrentChassis=function() return nil end
tadpole.GetCurrentDeployedChassis=function() return nil end
local startsBeforeBase,launchesBeforeBase=fmodStarts,#nativeLaunches
nativeInput(0x31,true); tick()
local host=api.getActiveWeaponHost()
assert(host and host.id=="tadpole" and host.active==false and host.assigned==false
    and host.reason=="base_tadpole_no_weapon_slots", "bare Tadpole must have no weapon slots")
assert(#api.getWeaponSlots()==0 and #api.getMounts()==0 and fmodStarts==startsBeforeBase and #nativeLaunches==launchesBeforeBase,
    "bare Tadpole received weapon work")
nativeInput(0x31,false); tick()
nativeInput(0xA2,true); nativeInput(0x55,true); tick()
assert(pc.bShowMouseCursor==false and uiRoot.visibility==1,"bare Tadpole opened the weapon panel")
nativeInput(0x55,false); nativeInput(0xA2,false); tick()

-- Seafrog is assigned to no weapon system: its fire press must not charge/fire
-- and Ctrl+U must not open the weapon panel. Switching to Haul restores the
-- same physical layout but installs feedback into right slot 2 instead of 1.
tadpole.GetCurrentChassis=function() return seafrog end
tadpole.GetCurrentDeployedChassis=function() return seafrog end
local startsBeforeSeafrog,stopsBeforeSeafrog,launchesBeforeSeafrog=fmodStarts,fmodStops,#nativeLaunches
nativeInput(0x31,true); tick()
host=api.getActiveWeaponHost()
assert(host and host.id=="seafrog" and host.active==false and host.assigned==false and host.reason=="no_weapon_system",
    "Seafrog must resolve as assigned to no weapon system")
assert(fmodStarts==startsBeforeSeafrog and #nativeLaunches==launchesBeforeSeafrog and arcRoot.visibility==1,
    "Seafrog received charge/HUD/projectile work")
nativeInput(0x31,false); tick()
nativeInput(0xA2,true); nativeInput(0x55,true); tick()
assert(pc.bShowMouseCursor==false and uiRoot.visibility==1,"Seafrog opened the weapon slot panel")
nativeInput(0x55,false); nativeInput(0xA2,false); tick()

tadpole.GetCurrentChassis=function() return haul end
tadpole.GetCurrentDeployedChassis=function() return haul end
nativeInput(0x31,true); tick()
host=api.getActiveWeaponHost()
assert(host and host.id=="haul" and host.active==true and host.assigned==true,"Haul was not activated as a weapon host")
assert(fmodStarts==startsBeforeSeafrog+1 and fmodStops==stopsBeforeSeafrog and arcRoot.visibility==3,
    "Haul did not resume charge/HUD after switching from Seafrog")
assert(api.getWeaponInstallations()[1].hardpoint=="outer" and importedTextureCount==4
    and arcFills.right[2] and arcFills.right[2].RenderOpacity==1.0,
    "Haul test installation must use right slot 2 / outer HUD track")
local haulMounts=api.getMounts()
assert(#haulMounts==2 and haulMounts[1].id=="left" and haulMounts[1].anchor.forward==350 and haulMounts[1].anchor.right==-150
    and haulMounts[2].id=="right" and haulMounts[2].anchor.forward==350 and haulMounts[2].anchor.right==150,
    "Haul 2x1 inventory order must be left Syn cell then right feedback cell")
nativeInput(0x31,false); tick()
assert(fmodStops==stopsBeforeSeafrog+1 and #nativeLaunches==launchesBeforeSeafrog
    and arcFills.right[2].RenderOpacity==-1.0,"early Haul release should cancel without firing")

-- Teardown while the modal is open must restore the cursor even when the pilot
-- session disappears without a keypress (leave vehicle/menu transition).
nativeInput(0xA2,true); nativeInput(0x55,true); tick()
assert(pc.bShowMouseCursor==true and uiRoot.visibility==3)
tadpole.IsPiloted=function() return false end
nativeInput(0x55,false); nativeInput(0xA2,false); tick()
assert(pc.bShowMouseCursor==false and uiRoot.visibility==1 and pauseCalls==0,"session teardown left the panel modal stuck")

-- Public SDK consumer flow: an external mod can register all dependencies and
-- install its provider into Haul right-inner without editing framework files.
tadpole.IsPiloted=function() return true end
assert(api.apiVersion==2 and api.providerContractVersion==2 and api.projectilePlanVersion==1)
local publicPlan=api.planProjectile({origin={X=10,Y=20,Z=30},rotation={Pitch=0,Yaw=0,Roll=0},
    spawnOffset={forward=150,right=50},speedCentimetersPerSecond=1000,maxDistanceMeters=150,
    carrierVelocity={X=100,Y=0,Z=0},carrierVelocityScale=1})
assert(publicPlan.ok and publicPlan.planVersion==1 and publicPlan.spawnLocation.X==160 and publicPlan.spawnLocation.Y==70
    and publicPlan.finalSpeedCentimetersPerSecond==1100 and math.abs(publicPlan.travelSeconds-15000/1100)<0.000001,
    "public pure planner is exposed through the framework API")
local rejectedPlan=api.planProjectile({origin={X=0,Y=0,Z=0},rotation={Pitch=0,Yaw=0,Roll=0}})
assert(rejectedPlan.ok==false and rejectedPlan.planVersion==1 and rejectedPlan.reason=="invalid_speed")
local readyNow=false; assert(api.whenReady(function() readyNow=true end)); assert(readyNow)
assert(api.registerAudioCues({["author.sdk:SdkOrb.fire"]="/Game/Test/SdkOrbFire"}))
assert(api.registerChargeEffect({id="author.sdk:SdkOrb.charge",trigger={kind="hold_required",holdSeconds=.35}}))
assert(api.registerEffectCues({["author.sdk:SdkOrb.muzzle"]="Test/SdkOrbMuzzle"}))
assert(api.registerProjectile({contractVersion=2,projectileKind="custom",id="author.sdk:SdkOrb",displayName="SDK Orb",
    chargeEffects={"author.sdk:SdkOrb.charge"},sounds={fire="author.sdk:SdkOrb.fire"},provider={
        canStartCharge=function() return true end,
        fire=function(ctx) return {ok=true,handle={opaque="sdk"},providerState=ctx.providerState~=nil} end,
    }}))
assert(api.registerHudProvider({id="author.sdk:SdkHud",order=900,enabled=true,
    create=function() return {update=function() return true end} end}))
assert(api.registerInstallation("haul",{mount="left",hardpoint="outer",weapon="author.sdk:SdkOrb",
    chargeEffect="author.sdk:SdkOrb.charge",enabled=true}))
assert(select(1,api.registerInstallation("haul",{mount="left",hardpoint="outer",weapon="author.sdk:SdkOrb",
    chargeEffect="author.sdk:SdkOrb.charge"}))==false,"SDK accepted duplicate physical installation")
local extState=api.getExtensionState()
assert(extState.projectileCount==2 and extState.moduleCount==2 and #api.getWeaponInstallations("haul")==2)
local allModules=api.getProjectileModules()
assert(#allModules==2 and allModules[2].id=="author.sdk:SdkOrb" and allModules[2].kind=="placeholder" and allModules[2].count==1,
    "external Provider did not receive its placeholder module automatically")
tick()

-- The newly registered external Provider is present in Haul's Loadout without
-- TWF_Install. Both installed slots have primary enabled, so one primary press
-- drives feedback (right.outer, 1.00s optional hold) and SdkOrb (left.outer, .35s required)
-- together. Each uses its own Trigger duration; releasing both fire.
local firesBefore,launchesBefore,startsBefore,stopsBefore=fmodFires,#nativeLaunches,fmodStarts,fmodStops
mockNow=140.0; nativeInput(0x31,true); tick()
assert(fmodStarts==startsBefore+1,"primary hold did not start feedback charge in the all-fire set")
mockNow=141.01; nativeInput(0x31,false); tick()
assert(fmodFires==firesBefore+2 and #nativeLaunches==launchesBefore+1 and fmodStops==stopsBefore+1,
    "one primary shortcut did not fire both enabled slots through their own Triggers")

-- The secondary shortcut obeys exactly the same all-enabled-set rule. Enable
-- the secondary role on both Haul slots; CapsLock then fires both together.
assert(api.setSlotSecondaryActive("haul:right:outer",true))
assert(api.setSlotSecondaryActive("haul:left:outer",true))
mockNow=142.0; nativeInput(0x14,true); tick()
assert(fmodStarts==startsBefore+2,"secondary hold did not start all enabled slots")
mockNow=143.01; nativeInput(0x14,false); tick()
assert(fmodFires==firesBefore+4 and #nativeLaunches==launchesBefore+2 and fmodStops==stopsBefore+2,
    "one secondary shortcut did not fire both enabled slots through their own Triggers")

-- A third Provider declares the distinct auto trigger. Registering it creates
-- another placeholder automatically; no inventory or TWF_Install is involved.
-- Its first shot is synchronous with key-down, then one-shot timers fire at its
-- own .25s cadence. Releasing invalidates the remaining timer without a shot.
assert(api.registerAudioCues({["author.sdk:SdkAuto.fire"]="/Game/Test/SdkAutoFire"}))
assert(api.registerProjectile({contractVersion=2,projectileKind="custom",id="author.sdk:SdkAuto",displayName="SDK Auto",
    trigger={kind="auto",intervalSeconds=.25},sounds={fire="author.sdk:SdkAuto.fire"},
    thermal={model="perShot",heatPerShot=25,coolPerSecond=50},provider={
        fire=function(ctx) sdkAutoShots=sdkAutoShots+1; return {ok=true,handle={autoShot=sdkAutoShots},source=ctx.source} end,
    }}))
assert(api.registerInstallation("scout_ray",{mount="right",hardpoint="outer",weapon="author.sdk:SdkAuto",enabled=true}))
assert(api.getExtensionState().moduleCount==3)
assert(api.setSlotActive("scout_ray:right:inner",false)) -- isolate auto from Scout feedback
tadpole.GetCurrentChassis=function() return scoutRay end
tadpole.GetCurrentDeployedChassis=function() return scoutRay end
local firesBeforeAuto=fmodFires
mockNow=150.0; nativeInput(0x31,true); tick()
assert(sdkAutoShots==1 and fmodFires==firesBeforeAuto+1 and #scheduled==1,
    "auto hold did not fire immediately and schedule exactly one next shot")
local autoArcFill=arcFills.right[2]
local autoArcClip=arcClips.right[2]
assert(autoArcFill and autoArcClip and autoArcFill.RenderOpacity==0.25 and autoArcClip.RenderOpacity==2.0,
    "first successful shot did not anchor arc heat at 25% while firing")
mockNow=150.24; assert(not tick()); assert(sdkAutoShots==1,"auto fired before its declared interval")
mockNow=150.25; assert(tick()); assert(sdkAutoShots==2 and #scheduled==1,"auto due shot did not fire exactly once")
mockNow=150.50; assert(tick()); assert(sdkAutoShots==3 and #scheduled==1,"auto cadence did not continue while held")
assert(autoArcFill.RenderOpacity==0.75 and autoArcClip.RenderOpacity==2.0,
    "perShot heating did not update raw native arc anchor between shots")
mockNow=150.60; nativeInput(0x31,false); tick()
assert(sdkAutoShots==3 and #scheduled==2,"release fired or failed to arm cooling + invalidate cadence")
assert(autoArcFill.RenderOpacity==0.75 and autoArcClip.RenderOpacity==-1.5,
    "release did not switch raw native arc from perShot hold to cooling at -50%/s")
mockNow=150.75; tick()
assert(sdkAutoShots==3 and #scheduled==1,"stale auto timer was not a single no-op wakeup")
mockNow=152.10; tick()
assert(sdkAutoShots==3 and #scheduled==0 and autoArcFill.RenderOpacity==-1.0 and autoArcClip.RenderOpacity==1.0,
    "zero cooling wake did not release thermal HUD and leave no timer")

-- Switch to native ProgressBars and hold again. 4 shots x25% hit 100% on the
-- fourth shot; the held cadence stops allocating timers during lock. The one
-- zero wake resumes immediately because the physical key is still held.
sharedValues["SN2ModSettingsRemade/TadpoleWeaponFramework/HudStyle"]="Side Bars"
mockNow=153.0; nativeInput(0x31,true); tick()
local autoBar=nativeBars.right[2]
assert(sdkAutoShots==4 and autoBar and autoBar.Percent==0.25 and autoBar.RenderOpacity==2.0,
    "bar HUD did not receive raw heating anchor/zero slope")
mockNow=153.25; tick(); assert(sdkAutoShots==5 and autoBar.Percent==0.50)
mockNow=153.50; tick(); assert(sdkAutoShots==6 and autoBar.Percent==0.75)
mockNow=153.75; tick(); assert(sdkAutoShots==7 and autoBar.Percent==1.0 and autoBar.RenderOpacity==-1.5,
    "shot reaching capacity did not switch bar to locked cooling")
mockNow=154.0; tick()
assert(sdkAutoShots==7 and #scheduled==1,"overheat gate called provider or left cadence timers active")
mockNow=155.75; tick()
assert(sdkAutoShots==8 and #scheduled==1 and autoBar.Percent==0.25 and autoBar.RenderOpacity==2.0,
    "held key did not auto-resume exactly at zero with a fresh shot/cadence")
mockNow=155.80; nativeInput(0x31,false); tick()
assert(sdkAutoShots==8 and #scheduled==2,"release after resumed shot did not start cooling")
mockNow=156.0; tick(); assert(sdkAutoShots==8 and #scheduled==1,"resumed cadence fired again after key release")
mockNow=156.30; tick(); assert(#scheduled==0 and autoBar.Percent==-1.0 and autoBar.RenderOpacity==0.86,
    "bar thermal meter did not restore raw opacity/collapse at zero")
assert(#nativeLaunches==10 and fmodFires==firesBeforeAuto+8 and fmodStarts==15 and fmodStops==15,
    "thermal auto fire used charge/HUD or unexpected native-launch path")
assert(inventoryReads==0,"framework scanned vanilla Tadpole upgrade inventory for projectile modules")

-- Framework-owned chassis slot inventory is the live row source: removing one
-- Ray placeholder shrinks the active panel catalog to three cells; restoring
-- it returns four without touching the vanilla upgrade inventory.
assert(api.setChassisSlotOccupied("scout_ray","right_inner",false)==true); tick()
assert(#api.getWeaponSlots("scout_ray")==3 and #api.getChassisSlotInventory("scout_ray").items==3,
    "removing a Ray slot placeholder did not shrink the active catalog")
assert(api.setChassisSlotOccupied("scout_ray","right_inner",true)==true); tick()
assert(#api.getWeaponSlots("scout_ray")==4 and inventoryReads==0,
    "restoring the Ray slot placeholder did not restore four active rows")

console.TWF_Status("TWF_Status", {})
print(string.format("runtime smoke ok: launches=%d loops=%d/%d fires=%d autoShots=%d modules=%d inventoryReads=%d hosts=scout(inner,300/120)/haul(outer,350/150)/base(none)/seafrog(none) keys=Space+K/live-One/CapsLock HUD=ArcMask+NativeBars bothNativeContinuous noGridWake timers=one-shot",
    #nativeLaunches, fmodStarts, fmodStops, fmodFires, sdkAutoShots, api.getExtensionState().moduleCount, inventoryReads))

