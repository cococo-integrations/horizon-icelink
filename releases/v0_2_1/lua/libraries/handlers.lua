-- Entry points for the Actions, whose sources hold no logic.

local M = {}

-- The settings the libraries use. The password is left out: only http.lua
-- reads it.
local DEFAULTS = {
  deviceIds = "",
  operatorId = "",
  daylightSaving = "none",
  utcOffsetMinutes = 0,
  scheduleSync = false,
  allowControl = false,
}

local function settings()
  local config = {}
  for key, default in pairs(DEFAULTS) do
    local _, value = ctx.config.get(key, default)
    config[key] = value
  end
  return config
end

-- A list for an Action result. The platform turns an unmarked empty table into
-- an object.
local function array(list)
  return json.array(list)
end

local function found_devices(config)
  local found, failed = ctx.script.load("icelink").devices(config)
  if found == nil then error("icelink: devices could not be listed: " .. tostring(failed and failed.message)) end
  return found
end

local function list_devices(config)
  local found = found_devices(config)
  local prefix = ctx.script.load("sync").EXTERNAL_PREFIX
  local centers = ctx.script.load("cococo").work_centers()
  local devices = {}
  for _, device in ipairs(found.devices) do
    local external_id = prefix .. device.deviceId
    local center = centers[external_id]
    table.insert(devices, {
      deviceId = device.deviceId,
      name = device.name,
      workCenterId = center and center.id or nil,
      workCenterExternalId = external_id,
    })
  end
  return { devices = array(devices), skipped = array(found.skipped) }
end

-- Counters as a list, in numeric order of their keys.
local function counter_list(device)
  local labels = ctx.script.load("counters")
  local list = {}
  for key, value in pairs(device.counters) do
    table.insert(list, { key = key, label = labels.label(device.name, key), value = value })
  end
  table.sort(list, function(a, b) return (tonumber(a.key) or 0) < (tonumber(b.key) or 0) end)
  return array(list)
end

-- The job last started through CoCoCo, unless the machine says it is on
-- another. active is whether the machine reports it now: one that ended at the
-- machine stays on record until the next start or stop. done is given only while
-- it is active, since later work also raises the counter.
local function started_job(record, device)
  local job = record.job
  if type(job) ~= "table" then return nil end
  if device.jobId ~= nil and device.jobId ~= job.jobId then return nil end
  local from = type(job.counters) == "table" and job.counters["0"] or nil
  local total = device.counters["0"]
  local active = device.jobId ~= nil
  local done = nil
  if active and from ~= nil and total ~= nil and total >= from then done = total - from end
  return { jobId = job.jobId, startedAt = job.startedAt, active = active, done = done }
end

local function device_status(input, config)
  local ids = type(input) == "table" and input.device_ids or nil
  if type(ids) ~= "table" or #ids == 0 then
    ids = {}
    for _, device in ipairs(found_devices(config).devices) do table.insert(ids, device.deviceId) end
  end
  local status = ctx.script.load("icelink").status(ids)
  local now = time.now()
  local ms = now:epoch_millis()
  local state, today = ctx.script.load("state"), ctx.script.load("today")
  local day = ctx.script.load("clock").local_day(ms, config.utcOffsetMinutes, config.daylightSaving)
  local devices = {}
  for _, device in ipairs(status.devices) do
    local record = state.device(device.deviceId)
    local count = nil
    -- Only a sync starts a day's count; this brings it up to the moment
    -- without saving it.
    if record.day == day then count = today.read(today.update(record, device.counters, ms, config), device.name, ms, config) end
    table.insert(devices, {
      deviceId = device.deviceId,
      name = device.name,
      category = device.category,
      status = device.status,
      errorNo = device.errorNo,
      speed = device.speed,
      jobId = device.jobId,
      counters = counter_list(device),
      today = count,
      startedJob = started_job(record, device),
    })
  end
  return { readAt = now:format(), devices = array(devices), problems = array(status.problems), stopped = status.stopped }
end

function M.command(name, input)
  local config = settings()
  if name == "list_devices" then return list_devices(config) end
  if name == "device_status" then return device_status(input, config) end
  if name == "sync_now" then
    local result = ctx.script.load("sync").run(config)
    return { devices = result.devices, recorded = result.recorded, problems = array(result.problems), stopped = result.stopped }
  end
  if name == "control_status" then return ctx.script.load("control").status(config) end
  if name == "start_job" then return ctx.script.load("control").start(input, config) end
  if name == "stop_job" then return ctx.script.load("control").stop(input, config) end
  error("icelink: no Action named " .. tostring(name))
end

return M
