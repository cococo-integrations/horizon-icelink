-- Starting and stopping jobs on real machines. Off unless the instance's
-- allowControl is exactly true; that is checked here, before anything else, so
-- no app, script or Action can go around it.
--
-- A command is never sent twice (http.lua repeats one only when its token was
-- rejected, so it was never acted on). When it is not certain that a command
-- was not carried out, the outcome is "unknown".

local M = {}

local CHECK = "Check the machine before trying again."

-- error_code values of 7-2 and 7-3 that mean the command was turned down. Left
-- out: 420, 499, 530 and 599, where the machine may have acted but did not
-- answer, and anything undocumented. 7-3 also says a stop can return an error
-- although it succeeded.
local TURNED_DOWN = {
  ["101"] = true, ["102"] = true, ["103"] = true, ["105"] = true, ["200"] = true, ["210"] = true,
  ["220"] = true, ["230"] = true, ["400"] = true, ["410"] = true, ["500"] = true, ["510"] = true,
  ["520"] = true, ["600"] = true, ["610"] = true,
}

local function certainly_not_done(result)
  return result.sent == false or result.status == 429 or (result.code ~= nil and TURNED_DOWN[tostring(result.code)] == true)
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

local function unsuccessful(verb, input, result)
  local said = tostring(result.message)
  if certainly_not_done(result) then return outcome(verb, input, "failed", result.code, said) end
  return outcome(verb, input, "unknown", result.code, said .. ". " .. CHECK)
end

local function copy(record)
  local out = {}
  for key, value in pairs(record) do out[key] = value end
  return out
end

-- The counters just before a start, or nil when they cannot be read.
local function counters_of(device_id)
  local ok, status = pcall(ctx.script.load("icelink").status, { device_id })
  if not ok then return nil end
  for _, device in ipairs(status.devices) do
    if device.deviceId == device_id then return device.counters end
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

function M.status(config)
  return { allowed = config.allowControl == true, operatorSet = operator(config) ~= nil }
end

-- input: { device_id, job_id, details? }
function M.start(input, config)
  local refused = refusal(config)
  if refused then return outcome("start", input, "refused", nil, refused) end

  local counters = counters_of(input.device_id)
  local result = ctx.script.load("icelink").start(input.device_id, input.job_id, input.details, config)
  if not result.ok then return unsuccessful("start", input, result) end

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
  if not result.ok then return unsuccessful("stop", input, result) end

  remember(input.device_id, function(record)
    if type(record.job) ~= "table" or record.job.jobId ~= input.job_id then return nil end
    record.job = nil
    return record
  end)
  return outcome("stop", input, "stopped", nil, nil)
end

return M
