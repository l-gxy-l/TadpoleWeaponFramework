-- Small reflection/value helpers shared by runtime services.
local Support = {}

function Support.isValid(object)
    if not object then return false end
    local ok, value = pcall(function() return object:IsValid() end)
    return ok and value == true
end

function Support.getFullName(object)
    if not Support.isValid(object) then return "" end
    local ok, value = pcall(function() return tostring(object:GetFullName()) end)
    return ok and value or ""
end

function Support.safeProp(object, name)
    if not Support.isValid(object) then return nil end
    local ok, value = pcall(function() return object[name] end)
    return ok and value or nil
end

function Support.normalized(value)
    return tostring(value or ""):lower():gsub("[^%w]", "")
end

-- Concrete mounted content object path, e.g. /Game/Items/DA_X.DA_X or
-- /SomePlugin/Items/DA_X.DA_X. UE4SS GetFullName returns
-- "Class /Mount/Path.Asset"; GetPathName on a loaded asset returns the path.
local function concrete_content_object_path(value)
    if type(value) ~= "string" then return nil end
    local mount, tail = value:match("^/([%a_][%w_]*)/([%w_/%.%-]+)$")
    if not mount or mount == "Script" or tail == nil or tail == "" then return nil end
    return "/" .. mount .. "/" .. tail
end

function Support.isContentObjectPath(value)
    return concrete_content_object_path(value) ~= nil
end

function Support.extractContentObjectPath(value)
    local direct = concrete_content_object_path(value)
    if direct then return direct end
    if type(value) ~= "string" then return nil end
    local object_path = value:match("%s(/[%a_][%w_]*/[%w_/%.%-]+)$")
    return object_path and concrete_content_object_path(object_path) or nil
end

function Support.numericVector(value)
    if value == nil then return nil end
    local ok, x, y, z = pcall(function()
        return tonumber(value.X), tonumber(value.Y), tonumber(value.Z)
    end)
    if not ok or not x or not y or not z then return nil end
    if x ~= x or y ~= y or z ~= z then return nil end
    if math.abs(x) == math.huge or math.abs(y) == math.huge or math.abs(z) == math.huge then return nil end
    return { X = x, Y = y, Z = z }
end

return Support
