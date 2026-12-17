-- Reads every machine once and records its status on its work centre, and what
-- it makes when that is asked for. It only reads from iCE LiNK.

local M = {}

M.EXTERNAL_PREFIX = "icelink:"

-- Returns whether the status was recorded, and why not.
local function record(device, center, duplicate, at)
  local external_id = M.EXTERNAL_PREFIX .. device.deviceId
  if duplicate then return false, "several work centres have the external ID " .. external_id end
  if center == nil then return false, "no work centre has the external ID " .. external_id end
  return ctx.script.load("cococo").record_status(ctx.script.load("status_mapping").build(device, center.id, at.iso))
end

local function save_count(device, at, config)
  local state = ctx.script.load("state")
  local updated = ctx.script.load("today").update(state.device(device.deviceId), device.counters or {}, at.ms, config)
  if not table.isempty(updated) then state.save_device(device.deviceId, updated) end
end

-- Returns the machines read, what went wrong, and why the read ended early.
local function read(config)
  local icelink = ctx.script.load("icelink")
  local found, failed = icelink.devices(config)
  if found == nil then
    return {}, { "device list: " .. tostring(failed.message) }, failed.status == 429 and "rate_limited" or nil
  end
  local ids, problems = {}, {}
  for _, device in ipairs(found.devices) do table.insert(ids, device.deviceId) end
  local status = icelink.status(ids)
  for _, problem in ipairs(status.problems) do table.insert(problems, problem) end

  -- With every batch answered, a missing machine is iCE LiNK's omission.
  if #status.problems == 0 then
    local answered = {}
    for _, device in ipairs(status.devices) do answered[device.deviceId] = true end
    for _, id in ipairs(ids) do
      if not answered[id] then table.insert(problems, "iCE LiNK returned no status for device " .. id) end
    end
  end
  return status.devices, problems, status.stopped
end

-- Returns { devices, recorded, problems, stopped? }. with_production also
-- records counts and runs.
function M.run(config, with_production)
  local devices, problems, stopped = read(config)
  local recorded = 0
  if #devices > 0 then
    local now = time.now()
    local at = { ms = now:epoch_millis(), iso = now:format() }
    local centers, duplicates = ctx.script.load("cococo").work_centers()
    for _, device in ipairs(devices) do
      local external_id = M.EXTERNAL_PREFIX .. device.deviceId
      -- One machine's failure must not cost the others their status, nor a
      -- failed count its own.
      local ran, ok, message = pcall(record, device, centers[external_id], duplicates[external_id] == true, at)
      if ran and ok then
        recorded = recorded + 1
      else
        table.insert(problems, "device " .. device.deviceId .. ": " .. tostring(ran and message or ok))
      end
      local saved, problem = pcall(save_count, device, at, config)
      if not saved then table.insert(problems, "device " .. device.deviceId .. ": " .. tostring(problem)) end
    end
    if with_production then
      local ran, found = pcall(function() return ctx.script.load("production").record(devices, centers, duplicates, at) end)
      for _, problem in ipairs(ran and found or { tostring(found) }) do table.insert(problems, "production: " .. problem) end
    end
  end

  local line = "status recorded for " .. recorded .. " of " .. #devices .. " machines"
  if #problems > 0 then
    ctx.log.warn(line, { problems = problems, stopped = stopped })
  else
    ctx.log.info(line, {})
  end
  return { devices = #devices, recorded = recorded, problems = problems, stopped = stopped }
end

-- The timer fires every minute whatever the setting. Production is recorded
-- only here: runs are told apart by readings a minute apart.
function M.timer(config)
  if type(config) ~= "table" or config.scheduleSync ~= true then return nil end
  return M.run(config, config.recordProduction == true)
end

return M
