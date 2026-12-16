-- A machine's count for the local day: the rise of life counter 0 since the
-- day's first reading. iCE LiNK's dashboard shows such a figure, but its API
-- gives only the running total.

local M = {}

local KEY = "0"
-- A first reading later than this has missed part of the day.
local LATE_MINUTES = 5

local function clock() return ctx.script.load("clock") end

local function zone(config) return config.utcOffsetMinutes or 0, config.daylightSaving or "none" end

-- The record after this reading, as a new table. Other fields are kept.
function M.update(record, counters, ms, config)
  local out = {}
  for key, value in pairs(record) do out[key] = value end
  local reading = counters[KEY]
  if reading == nil then return out end

  local offset, dst = zone(config)
  local day = clock().local_day(ms, offset, dst)
  local new_day = record.day ~= day or record.first == nil
  local dropped = not new_day and record.last ~= nil and reading < record.last
  if new_day or dropped then
    out.day = day
    out.first = reading
    out.firstAt = ms
    out.partial = dropped or clock().minutes_into_day(ms, offset, dst) > LATE_MINUTES
  end
  out.last = reading
  return out
end

-- { key, label, count, partial } for the local day of ms, or nil.
function M.read(record, device_name, ms, config)
  if record.first == nil or record.last == nil then return nil end
  local offset, dst = zone(config)
  if record.day ~= clock().local_day(ms, offset, dst) then return nil end
  return {
    key = KEY,
    label = ctx.script.load("counters").label(device_name, KEY),
    count = record.last - record.first,
    partial = record.partial == true,
  }
end

return M
