-- The iCE LiNK operations this integration uses, one function each. Section
-- numbers refer to Horizon's "iCE LiNK Web API Specification", 1.0.0-R27
-- (2024-12-06). "Seen live" marks what the API did differently in December 2026.

local M = {}

-- 7-6, code 501: "The number of designated devices exceeded the maximum value 20".
local MAX_DEVICES = 20
local RATE_LIMITED = 429

-- The optional job details of 7-2, without the three that need customised
-- machine software (job_memory_number, user_id, device_additional_info).
local JOB_DETAILS = { "paper", "paper_size_x", "paper_size_y", "page_numbers", "grain", "weight", "fold", "signature", "printer" }

local function request(op) return ctx.script.load("http").request(op) end

local function now(config)
  return ctx.script.load("clock").local_time(time.now():epoch_millis(), config.utcOffsetMinutes or 0, config.daylightSaving or "none")
end

local function text(value)
  if value == nil or json.isnull(value) then return nil end
  local trimmed = string.trim(tostring(value))
  if trimmed == "" then return nil end
  return trimmed
end

-- 7-2, 7-3: "You cannot use the slash (/) as character for device_id and job_id."
local function segment(value, name)
  if type(value) ~= "string" or string.trim(value) == "" or value == "." or value == ".." or string.find(value, "/", 1, true) then
    error("icelink: " .. name .. " must be text without a slash")
  end
  return url.encode(value)
end

local function list(body)
  if type(body) == "table" and type(body.device_status) == "table" and not json.isnull(body.device_status) then
    return body.device_status
  end
  return {}
end

-- The devices to read: those configured, or every device of the account.
--
-- 7-7 Get the Operation Speed of Device: GET /devices/speeds/period.
-- There is no endpoint that lists devices. This one covers them all when
-- device_id is left out. Its speeds are not used: seen live, they stay at 0 for
-- a machine that ran that day.
--
-- Returns { devices = {{ deviceId, name }}, skipped = {{ name, reason }} }, or
-- nil and the failed result.
function M.devices(config)
  local devices, skipped, seen = {}, {}, {}
  for _, id in ipairs(string.split(config.deviceIds or "", ",")) do
    local trimmed = text(id)
    if trimmed and not seen[trimmed] then
      seen[trimmed] = true
      table.insert(devices, { deviceId = trimmed })
    end
  end
  if #devices > 0 then return { devices = devices, skipped = skipped }, nil end

  local today = now(config)
  local result = request({
    method = "GET",
    path = "/devices/speeds/period",
    query = { unit = "1", start = today, ["end"] = today, localeId = "en-US" },
  })
  if not result.ok then return nil, result end
  for _, entry in ipairs(list(result.body)) do
    local id, name = text(entry.device_id), text(entry.name)
    if id == nil then
      -- Seen live: a device can have an empty ID.
      table.insert(skipped, { name = name, reason = "iCE LiNK gives this device no ID" })
    elseif not seen[id] then
      seen[id] = true
      table.insert(devices, { deviceId = id, name = name })
    end
  end
  return { devices = devices, skipped = skipped }, nil
end

local function counters_of(entry)
  local counters = {}
  if type(entry.life_counts) == "table" and not json.isnull(entry.life_counts) then
    for key, value in pairs(entry.life_counts) do
      local number = tonumber(value)
      if number then counters[tostring(key)] = number end
    end
  end
  return counters
end

local function device_of(entry)
  local speed = nil
  if entry.speed ~= nil and not json.isnull(entry.speed) then speed = tonumber(entry.speed) end
  return {
    deviceId = text(entry.device_id),
    name = text(entry.name),
    category = text(entry.category),
    status = text(entry.status),
    -- Seen live, not in the specification.
    errorNo = text(entry.error_no),
    speed = speed,
    jobId = text(entry.job_id),
    counters = counters_of(entry),
  }
end

-- 7-6 Get the Status of Multiple Devices: POST /devices/status. Reads only,
-- despite the method.
-- Returns { devices, problems, stopped? }. A failed batch is a problem and the
-- next is tried, except that a rate limit ends the read. timeout_ms limits the
-- wait for each call.
function M.status(ids, timeout_ms)
  local out = { devices = {}, problems = {} }
  for first = 1, #ids, MAX_DEVICES do
    local batch = {}
    for i = first, math.min(first + MAX_DEVICES - 1, #ids) do table.insert(batch, ids[i]) end
    local result = request({ method = "POST", path = "/devices/status", json = { device_id = batch }, timeoutMs = timeout_ms })
    if result.ok then
      for _, entry in ipairs(list(result.body)) do
        local device = device_of(entry)
        if device.deviceId then table.insert(out.devices, device) end
      end
    else
      table.insert(out.problems, "status of " .. table.concat(batch, ", ") .. ": " .. tostring(result.message))
      if result.status == RATE_LIMITED then
        out.stopped = "rate_limited"
        return out
      end
    end
  end
  return out
end

-- 7-2 Start the Barcode Job: PUT /devices/{device_id}/barcode/{job_id}/start_operation.
-- ACTS ON A REAL MACHINE. A job ID iCE LiNK has not seen is registered as a new
-- job. Callers must check permission first; see control.lua.
function M.start(device_id, job_id, details, config)
  local path = "/devices/" .. segment(device_id, "device_id") .. "/barcode/" .. segment(job_id, "job_id") .. "/start_operation"
  local body = { request_date = now(config) }
  for _, key in ipairs(JOB_DETAILS) do
    if type(details) == "table" and details[key] ~= nil then body[key] = details[key] end
  end
  return request({ method = "PUT", path = path, json = body })
end

-- 7-3 Stop/Pause the Barcode Job: PUT /devices/{device_id}/barcode/{job_id}/end_operation.
-- ACTS ON A REAL MACHINE. One call for stop and pause alike. users is required,
-- and only its first entry counts. ok (which includes flawed products) and ng
-- correct the machine's own counts and must be sent together.
-- options: { operatorId, ok?, ng? }
function M.stop(device_id, job_id, options, config)
  local path = "/devices/" .. segment(device_id, "device_id") .. "/barcode/" .. segment(job_id, "job_id") .. "/end_operation"
  if (options.ok == nil) ~= (options.ng == nil) then error("icelink: ok and ng must be given together") end
  local body = { users = { options.operatorId }, request_date = now(config) }
  if options.ok ~= nil then
    body.ok = options.ok
    body.ng = options.ng
  end
  return request({ method = "PUT", path = path, json = body })
end

return M
