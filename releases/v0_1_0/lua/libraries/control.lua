-- Starting and stopping jobs on real machines. Off unless the instance's
-- allowControl is exactly true; that is checked here, before anything else, so
-- no app, script or Action can go around it.
--
-- A command is never sent twice (http.lua repeats one only when its token was
-- rejected, so it was never acted on). When it is not certain that a command
-- was not carried out, the outcome is "unknown".

local M = {}

local CHECK = "Check the machine before trying again."

-- How long to wait for the counters before a start, so that the command itself
-- still has its time.
local READ_TIMEOUT_MS = 8000

local function codes(list)
  local set = {}
  for _, code in ipairs(list) do set[tostring(code)] = true end
  return set
end

-- error_code values that mean the command was turned down, from the tables of
-- 7-2 and 7-3. Left out: 420, 499, 530 and 599, where the machine may have
-- acted but did not answer. A code the section does not list is unclear too.
local START_TURNED_DOWN = codes({ 101, 102, 103, 105, 210, 220, 400, 410, 500, 510, 520, 600, 610 })
local STOP_TURNED_DOWN = codes({ 101, 102, 103, 105, 200, 230, 400, 410, 500, 510, 600 })
-- Of those, the ones that say the job is not running: 200 does not exist, 230
-- has not been started.
local NOT_RUNNING = codes({ 200, 230 })

local function certainly_not_done(result, turned_down)
  return result.sent == false or result.status == 429 or (result.code ~= nil and turned_down[tostring(result.code)] == true)
end

-- 7-3: an error is also returned when the stop worked but its record could not
-- be read. jobID is "null" only when the stop itself failed.
local function stopped_anyway(result)
  local id = type(result.body) == "table" and result.body.jobID or nil
  return type(id) == "string" and id ~= "" and id ~= "null"
end

local function operator(config)
  if type(config.operatorId) ~= "string" then return nil end
  local id = string.trim(config.operatorId)
  if id == "" then return nil end
  return id
end

local function outcome(verb, input, name, code, message)
  local line = verb .. " job " .. tostring(input.job_id) .. " on device " .. tostring(input.device_id) .. ": " .. name
  if name == "failed" or name == "unknown" then
    ctx.log.warn(line, { code = code, message = message })
  else
    ctx.log.info(line, { message = message })
  end
  return { outcome = name, deviceId = input.device_id, jobId = input.job_id, code = code, message = message }
end

local function refusal(config)
  if config.allowControl ~= true then return "Control is off for this installation." end
  return nil
end

local function unsuccessful(verb, input, result, turned_down)
  local said = tostring(result.message)
  if certainly_not_done(result, turned_down) then return outcome(verb, input, "failed", result.code, said) end
  return outcome(verb, input, "unknown", result.code, said .. ". " .. CHECK)
end

local function copy(record)
  local out = {}
  for key, value in pairs(record) do out[key] = value end
  return out
end

-- The counters just before a start, or nil when they cannot be read.
local function counters_of(device_id)
  local ok, status = pcall(ctx.script.load("icelink").status, { device_id }, READ_TIMEOUT_MS)
  if not ok then return nil end
  for _, device in ipairs(status.devices) do
    if device.deviceId == device_id and not table.isempty(device.counters) then return device.counters end
  end
  return nil
end

-- The command has already worked, so a failed write must not hide that.
local function remember(device_id, change)
  local ok, err = pcall(function()
    local state = ctx.script.load("state")
    local record = change(copy(state.device(device_id)))
    if record ~= nil then state.save_device(device_id, record) end
  end)
  if not ok then ctx.log.warn("the job on device " .. device_id .. " could not be recorded", { message = tostring(err) }) end
end

local function forget(input)
  remember(input.device_id, function(record)
    if type(record.job) ~= "table" or record.job.jobId ~= input.job_id then return nil end
    record.job = nil
    return record
  end)
end

function M.status(config)
  return { allowed = config.allowControl == true, operatorSet = operator(config) ~= nil }
end

-- input: { device_id, job_id, details? }
function M.start(input, config)
  local refused = refusal(config)
  if refused then return outcome("start", input, "refused", nil, refused) end

  local counters = counters_of(input.device_id)
  local result = ctx.script.load("icelink").start(input.device_id, input.job_id, input.details, config)
  if not result.ok then return unsuccessful("start", input, result, START_TURNED_DOWN) end

  local started_at = time.now():epoch_millis()
  remember(input.device_id, function(record)
    record.job = { jobId = input.job_id, startedAt = started_at, counters = counters }
    return record
  end)
  return outcome("start", input, "started", nil, nil)
end

-- input: { device_id, job_id, ok?, ng? }
function M.stop(input, config)
  local refused = refusal(config)
  if refused then return outcome("stop", input, "refused", nil, refused) end
  local operator_id = operator(config)
  if operator_id == nil then
    return outcome("stop", input, "refused", nil, "No operator ID is configured; iCE LiNK needs one to stop a job.")
  end

  local result = ctx.script.load("icelink").stop(input.device_id, input.job_id,
    { operatorId = operator_id, ok = input.ok, ng = input.ng }, config)
  local stopped = result.ok or stopped_anyway(result)
  if stopped or (result.code ~= nil and NOT_RUNNING[tostring(result.code)]) then forget(input) end
  if not stopped then return unsuccessful("stop", input, result, STOP_TURNED_DOWN) end
  if not result.ok then
    return outcome("stop", input, "stopped", result.code, "Stopped, but iCE LiNK could not return its record.")
  end
  return outcome("stop", input, "stopped", nil, nil)
end

return M
