-- Lua client for the TWF native Gateway. The GameThread Kismet command is only
-- the UE4SS transport into TWF's own DLL; backend routing, ABI validation,
-- receipts and bounded backend events all pass through twf_native_gateway.cpp.
local NativeGateway = {}
NativeGateway.__index = NativeGateway
NativeGateway.ABI_VERSION = 1

NativeGateway.STATUS = {
    [0]="ok", [1]="not_available", [2]="not_found", [3]="duplicate_backend",
    [4]="invalid_argument", [5]="abi_mismatch", [6]="unsupported_op",
    [7]="rejected", [8]="queue_full", [9]="internal_error",
}
NativeGateway.OP = {
    QUERY=1, LAUNCH=2, START_CONTINUOUS=3, LAUNCH_GUIDED=4, STOP=5, CANCEL=6,
}

local function valid_object(object)
    if not object then return false end
    local ok, value = pcall(function() return object:IsValid() end)
    return ok and value == true
end

local function valid_ascii(value)
    return type(value) == "string" and value ~= "" and #value < 32 and value:match("^[%w%._%-%:]+$") ~= nil
end

local function valid_payload_hex(value)
    if value == nil or value == "" or value == "-" then return "-" end
    if type(value) ~= "string" or #value > 131072 or (#value % 2) ~= 0 or not value:match("^[0-9a-fA-F]+$") then return nil end
    return value:lower()
end

local function decode_hex(value)
    if type(value) ~= "string" or value == "" then return "" end
    if (#value % 2) ~= 0 or not value:match("^[0-9a-fA-F]+$") then return nil end
    return (value:gsub("..", function(pair)
        local byte = tonumber(pair, 16)
        return string.char(byte)
    end))
end

function NativeGateway.new(options)
    options = options or {}
    local self = setmetatable({
        log=options.log or function() end,
        getPlayerController=options.getPlayerController or function() return nil end,
        requestId=options.requestId or 0,
        listeners={}, tokenToBackend={}, kismet=nil,
    }, NativeGateway)
    _G.TWFGatewayEvent = function(...) return self:_onEvent(...) end
    return self
end

function NativeGateway:_kismet()
    if valid_object(self.kismet) then return self.kismet end
    if type(StaticFindObject) ~= "function" then return nil end
    local ok, found = pcall(StaticFindObject, "/Script/Engine.Default__KismetSystemLibrary")
    if ok and valid_object(found) then self.kismet = found; return found end
    return nil
end

function NativeGateway:_execute(command)
    local kismet, pc = self:_kismet(), self.getPlayerController()
    if not kismet then return false, "native_gateway_kismet_unavailable" end
    if not valid_object(pc) then return false, "native_gateway_player_controller_unavailable" end
    local ok, problem = pcall(function() kismet:ExecuteConsoleCommand(pc, command, pc) end)
    if not ok then return false, "native_gateway_transport_failed", tostring(problem) end
    return true
end

function NativeGateway:_nextRequestId()
    self.requestId = (tonumber(self.requestId) or 0) + 1
    return self.requestId
end

function NativeGateway:_prepareReceipt(requestId)
    -- UE4SS set_script_variable_int32 requires the target global to already
    -- exist in TWF's real Lua state. Prepare every field before native Invoke.
    local base = "__TWF_GatewayReceipt_" .. tostring(requestId)
    _G[base .. "_status"] = -2147483648
    _G[base .. "_tokenLo"], _G[base .. "_tokenHi"] = 0, 0
    _G[base .. "_handleLo"], _G[base .. "_handleHi"] = 0, 0
    _G[base .. "_detail"] = { data1 = "" }
    return base
end

function NativeGateway:_readReceipt(requestId)
    local base = "__TWF_GatewayReceipt_" .. tostring(requestId)
    local status = tonumber(rawget(_G, base .. "_status"))
    if status == nil or status == -2147483648 then return nil, "native_gateway_no_receipt" end
    local function u32(name)
        local value = tonumber(rawget(_G, base .. name)) or 0
        return value % 4294967296
    end
    local detail_table = rawget(_G, base .. "_detail")
    local receipt = {
        ok=status == 0, status=status, reason=NativeGateway.STATUS[status] or ("gateway_status_" .. tostring(status)),
        requestId=requestId,
        backendToken=u32("_tokenHi") * 4294967296 + u32("_tokenLo"),
        backendHandle=u32("_handleHi") * 4294967296 + u32("_handleLo"),
        detail=type(detail_table) == "table" and tostring(detail_table.data1 or "") or "",
    }
    _G[base .. "_status"], _G[base .. "_tokenLo"], _G[base .. "_tokenHi"] = nil, nil, nil
    _G[base .. "_handleLo"], _G[base .. "_handleHi"], _G[base .. "_detail"] = nil, nil, nil
    return receipt
end

function NativeGateway:invoke(backendId, op, payloadHex)
    if not valid_ascii(backendId) then return { ok=false, status=4, reason="invalid_backend_id" } end
    op = tonumber(op)
    if not op or op <= 0 or op ~= math.floor(op) then return { ok=false, status=4, reason="invalid_gateway_op" } end
    payloadHex = valid_payload_hex(payloadHex)
    if not payloadHex then return { ok=false, status=4, reason="invalid_payload_hex" } end
    local requestId = self:_nextRequestId()
    self:_prepareReceipt(requestId)
    local command = string.format("__TWF_Internal_GatewayInvoke %d %d %s %s", requestId, op, backendId, payloadHex)
    local sent, transportError, transportDetail = self:_execute(command)
    if not sent then return { ok=false, status=9, reason=transportError, detail=transportDetail, requestId=requestId } end
    local receipt, receiptError = self:_readReceipt(requestId)
    if not receipt then return { ok=false, status=9, reason=receiptError, requestId=requestId } end
    return receipt
end

function NativeGateway:bindSink(backendId, modName)
    if not valid_ascii(backendId) or not valid_ascii(modName) then return { ok=false, status=4, reason="invalid_bind_argument" } end
    local requestId = self:_nextRequestId()
    self:_prepareReceipt(requestId)
    local command = string.format("__TWF_Internal_GatewayBindSink %d %s %s", requestId, backendId, modName)
    local sent, transportError, transportDetail = self:_execute(command)
    if not sent then return { ok=false, status=9, reason=transportError, detail=transportDetail, requestId=requestId } end
    local receipt, receiptError = self:_readReceipt(requestId)
    if not receipt then return { ok=false, status=9, reason=receiptError, requestId=requestId } end
    if receipt.ok then self.tokenToBackend[receipt.backendToken] = backendId end
    return receipt
end

function NativeGateway:addEventListener(backendToken, callback)
    backendToken, callback = tonumber(backendToken), callback
    if not backendToken or type(callback) ~= "function" then return false end
    local list = self.listeners[backendToken]
    if not list then list = {}; self.listeners[backendToken] = list end
    list[#list + 1] = callback
    return true
end

function NativeGateway:_onEvent(backendToken, eventType, eventCode, requestId, backendHandle, payloadHex)
    backendToken, eventType, eventCode = tonumber(backendToken), tonumber(eventType), tonumber(eventCode)
    requestId, backendHandle = tonumber(requestId), tonumber(backendHandle)
    local payload = decode_hex(payloadHex)
    if not (backendToken and eventType and eventCode and requestId and backendHandle and payload ~= nil) then return false end
    local event = { backendToken=backendToken, backendId=self.tokenToBackend[backendToken] or "",
        eventType=eventType, eventCode=eventCode, requestId=requestId, backendHandle=backendHandle, payload=payload }
    for _, callback in ipairs(self.listeners[backendToken] or {}) do
        local ok, problem = pcall(callback, event)
        if not ok then self.log(1, "native gateway listener failed: " .. tostring(problem)) end
    end
    return true
end

return NativeGateway
