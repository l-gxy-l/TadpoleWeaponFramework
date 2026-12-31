-- Pure arc-slot geometry and progress quantization.

local Layout = {}

function Layout.segmentCount(config)
    local count = tonumber(config and config.segmentCount) or 12
    count = math.floor(count)
    if count < 3 then count = 3 end
    if count > 32 then count = 32 end
    return count
end

function Layout.buildSegments(side, config)
    config = config or {}
    local count = Layout.segmentCount(config)
    local radius = tonumber(config.radius) or 116
    local span = math.rad(tonumber(config.arcSpanDegrees) or 64)
    local width = tonumber(config.segmentWidth) or 5
    local height = tonumber(config.segmentHeight) or 14
    local sign = side == "left" and -1 or 1
    local segments = {}
    for i = 1, count do
        local t = count == 1 and 0.5 or (i - 1) / (count - 1)
        local localAngle = -span * 0.5 + span * t
        local angleDegrees = math.deg(localAngle)
        segments[i] = {
            index = i,
            x = sign * radius * math.cos(localAngle) - width * 0.5,
            y = radius * math.sin(localAngle) - height * 0.5,
            width = width,
            height = height,
            angle = side == "left" and -angleDegrees or angleDegrees,
        }
    end
    return segments
end

function Layout.filledCount(value, count, ready)
    if ready then return count end
    value = tonumber(value) or 0
    if value <= 0 then return 0 end
    if value >= 1 then return count end
    return math.floor(value * count + 0.000001)
end

function Layout.displayedFilled(value, count, ready, stepSegments)
    local raw = Layout.filledCount(value, count, ready)
    local step = math.max(1, math.floor(tonumber(stepSegments) or 1))
    if raw <= 0 or raw >= count or step <= 1 then return raw end
    return math.floor(raw / step) * step
end

-- Segment 1 is the top end and segment count is the bottom end. Progress grows
-- from the bottom end upward, so the bottom N segments become active first.
function Layout.isSegmentFilled(index, count, value, ready, stepSegments)
    local filled = Layout.displayedFilled(value, count, ready, stepSegments)
    return filled > 0 and index > count - filled
end

return Layout
