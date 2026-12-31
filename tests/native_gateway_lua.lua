package.path = "TadpoleWeaponFramework/Scripts/?.lua;TadpoleWeaponFramework/?.lua;" .. package.path
local NativeGateway = require("framework.integration.native_gateway")

local commands = {}
local pc = { IsValid=function() return true end }
local kismet = {
    IsValid=function() return true end,
    ExecuteConsoleCommand=function(_, controller, command)
        assert(controller == pc)
        commands[#commands+1]=command
        if command:find("^__TWF_Internal_GatewayInvoke ") then
            local id, op, backend, payload = command:match("^__TWF_Internal_GatewayInvoke (%d+) (%d+) (%S+) (%S+)$")
            assert(id and op and backend and payload)
            assert(op == "4" and backend == "protonbarrage" and payload == "0102ff")
            local base="__TWF_GatewayReceipt_"..id
            assert(rawget(_G,base.."_status") == -2147483648, "receipt sentinel must exist before native invoke")
            _G[base.."_status"]=0; _G[base.."_tokenLo"]=7; _G[base.."_tokenHi"]=0
            _G[base.."_handleLo"]=9001; _G[base.."_handleHi"]=0; _G[base.."_detail"]={data1="ok"}
        elseif command:find("^__TWF_Internal_GatewayBindSink ") then
            local id, backend, mod = command:match("^__TWF_Internal_GatewayBindSink (%d+) (%S+) (%S+)$")
            assert(id and backend == "protonbarrage" and mod == "ProtonBarrageModule")
            local base="__TWF_GatewayReceipt_"..id
            _G[base.."_status"]=0; _G[base.."_tokenLo"]=7; _G[base.."_tokenHi"]=0
            _G[base.."_handleLo"]=7; _G[base.."_handleHi"]=0; _G[base.."_detail"]={data1=""}
        else error("unexpected command "..command) end
    end,
}
StaticFindObject = function(path)
    if path == "/Script/Engine.Default__KismetSystemLibrary" then return kismet end
    return nil
end

local gateway = NativeGateway.new({ getPlayerController=function() return pc end })
local receipt = gateway:invoke("protonbarrage", NativeGateway.OP.LAUNCH_GUIDED, "0102FF")
assert(receipt.ok and receipt.status == 0 and receipt.requestId == 1 and receipt.backendToken == 7
    and receipt.backendHandle == 9001 and receipt.detail == "ok", "gateway receipt mismatch")
assert(commands[#commands] == "__TWF_Internal_GatewayInvoke 1 4 protonbarrage 0102ff", "payload was not normalized/transported")

local bound = gateway:bindSink("protonbarrage", "ProtonBarrageModule")
assert(bound.ok and bound.backendToken == 7 and gateway.tokenToBackend[7] == "protonbarrage")
local seen
assert(gateway:addEventListener(7, function(event) seen=event end))
assert(_G.TWFGatewayEvent(7, 1, 42, 1, 9001, "cafe") == true)
assert(seen and seen.backendId == "protonbarrage" and seen.eventCode == 42 and seen.requestId == 1
    and seen.backendHandle == 9001 and seen.payload == "\xca\xfe", "gateway event decode/routing mismatch")

local count = #commands
local invalid = gateway:invoke("bad id", NativeGateway.OP.LAUNCH, "00")
assert(not invalid.ok and invalid.reason == "invalid_backend_id" and #commands == count, "invalid gateway request reached transport")
-- Repeated requests keep per-id globals isolated and are deleted after read.
local firstId = gateway.requestId + 1
for i=1,1000 do
    local r = gateway:invoke("protonbarrage", NativeGateway.OP.LAUNCH_GUIDED, "0102ff")
    local expected = firstId + i - 1
    assert(r.ok and r.requestId == expected and r.backendHandle == 9001, "receipt sequence mismatch at "..i)
    assert(rawget(_G, "__TWF_GatewayReceipt_"..expected.."_status") == nil, "receipt globals leaked after read")
end
print("PASS Lua native Gateway: real Lua-state receipt globals, 1000 sequential requests, hex payload, sink binding and event decoding")
