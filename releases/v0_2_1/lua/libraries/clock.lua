-- Local time at the site. iCE LiNK wants "Current Date (Local time of client)"
-- with every login and command, and today's count needs the local day. Scripts
-- have no named time zones, so the zone is a standard offset plus a rule.

local M = {}

local MINUTE = 60000
local DAY = 86400000

-- 01:00 UTC on the last Sunday of a 31-day month (March and October).
local function last_sunday(year, month)
  local last = time.new({ year = year, month = month, day = 31, hour = 1 }):epoch_millis()
  -- 1970-01-01 was a Thursday, so 0 is Sunday.
  local weekday = (math.floor(last / DAY) + 4) % 7
  return last - weekday * DAY
end

local function offset_at(ms, offset, dst)
  if dst ~= "eu" then return offset end
  local year = time.fromepoch(ms):year()
  if ms >= last_sunday(year, 3) and ms < last_sunday(year, 10) then return offset + 60 end
  return offset
end

-- The instant whose UTC fields read as the local time.
local function shifted(ms, offset, dst)
  return time.fromepoch(ms + offset_at(ms, offset, dst) * MINUTE)
end

-- YYYY-MM-DD HH:mm:ss.fff, the format iCE LiNK takes since 1.0.0-R18.
function M.local_time(ms, offset, dst)
  local whole = math.floor(ms)
  return shifted(whole, offset, dst):format("%Y-%m-%d %H:%M:%S") .. string.format(".%03d", math.floor(whole % 1000))
end

function M.local_day(ms, offset, dst)
  return shifted(math.floor(ms), offset, dst):format("%Y-%m-%d")
end

function M.minutes_into_day(ms, offset, dst)
  local at = shifted(math.floor(ms), offset, dst)
  return at:hour() * 60 + at:minute()
end

return M
