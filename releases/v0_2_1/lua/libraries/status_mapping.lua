-- Builds a recordWorkCenterStatusEvent input from one machine's status. The six
-- statuses are those of 7-5 and 7-6 in the iCE LiNK specification.
--
-- The job the machine reports is left out: a repeat of the same status may not
-- update metadata, so a job recorded here could be out of date.

local M = {}

-- status: { platform status, phase, text of a custom status }
local STATUSES = {
  Running = { "RUNNING", "RUNNING" },
  ChangingOver = { "SETUP", "SETUP" },
  Idling = { "IDLE", "IDLE" },
  Stopped = { "STOPPED", "STOPPED" },
  Error = { "ERROR", "STOPPED" },
  -- Seen live: what iCE LiNK's own dashboard calls "Power off". CoCoCo counts
  -- DOWN as a breakdown, and a machine switched off overnight is not one.
  Down = { "CUSTOM", "UNKNOWN", "Power off" },
}

function M.build(device, work_center_id, iso)
  local known = device.status and STATUSES[device.status] or nil
  local input = {
    workCenterId = work_center_id,
    status = "UNKNOWN",
    toPhase = "UNKNOWN",
    source = "ICELINK",
    timestamp = iso,
  }
  if known then
    input.status = known[1]
    input.toPhase = known[2]
    input.customStatus = known[3]
  elseif device.status then
    input.status = "CUSTOM"
    input.customStatus = device.status
  end
  return input
end

return M
