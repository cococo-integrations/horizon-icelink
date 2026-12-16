local t = require("test")
local subject = require("cococo.subject")

local ON = { allowControl = true, operatorId = "op1", utcOffsetMinutes = 0, daylightSaving = "none" }
local JOB = { device_id = "d1", job_id = "j1" }

-- The real icelink and state libraries are replaced by recorders; calls holds
-- every call that would have reached iCE LiNK, in order.
-- options: result (of start/stop), counters, read_fails, record, save_fails
local function fixture(options)
  local f = { calls = {}, saved = nil, saves = 0 }
  t.mock.host("ctx.log.info"):using(function() end)
  t.mock.host("ctx.log.warn"):using(function() end)
  local result = options.result or { sent = true, ok = true, status = 200, body = {} }
  t.mock.host("ctx.script.load"):using(function(name)
    if name == "icelink" then
      return {
        status = function(_, timeout)
          f.read_timeout = timeout
          f.calls[#f.calls + 1] = "status"
          if options.read_fails then return { devices = {}, problems = { "no answer" } } end
          return { devices = { { deviceId = "d1", counters = options.counters or { ["0"] = 100 } } }, problems = {} }
        end,
        start = function(device, job, details) f.calls[#f.calls + 1] = "start" f.details = details return result end,
        stop = function(device, job, stop) f.calls[#f.calls + 1] = "stop" f.stop = stop return result end,
      }
    end
    return {
      device = function() return options.record or {} end,
      save_device = function(_, record)
        if options.save_fails then error("disk full") end
        f.saved = record
        f.saves = f.saves + 1
      end,
    }
  end)
  f.control = subject.load()
  return f
end

local function failed(code, status) return { sent = true, ok = false, status = status or 200, code = code, message = "said no" } end
local function starts(f) local n = 0 for _, call in ipairs(f.calls) do if call == "start" then n = n + 1 end end return n end

t.it("refuses start and stop unless control is exactly true, touching nothing", function()
  for _, value in ipairs({ "absent", "false", "text" }) do
    local config = { operatorId = "op1" }
    if value == "false" then config.allowControl = false end
    if value == "text" then config.allowControl = "true" end
    local f = fixture({})
    t.expect(f.control.start(JOB, config).outcome):eq("refused")
    t.expect(f.control.stop(JOB, config).outcome):eq("refused")
    t.expect(#f.calls):eq(0)
    t.expect(f.saves):eq(0)
  end
end)

t.it("refuses to stop without an operator", function()
  local f = fixture({})
  local result = f.control.stop(JOB, { allowControl = true, operatorId = "" })
  t.expect(result.outcome):eq("refused")
  t.expect(#f.calls):eq(0)
end)

t.it("says whether control is on and an operator is set", function()
  local f = fixture({})
  t.expect(f.control.status(ON).allowed):eq(true)
  t.expect(f.control.status(ON).operatorSet):eq(true)
  t.expect(f.control.status({ operatorId = "" }).allowed):eq(false)
  t.expect(f.control.status({ operatorId = "" }).operatorSet):eq(false)
end)

t.it("reads counters, starts, then keeps the job", function()
  local f = fixture({ record = { day = "2026-12-16", first = 5 } })
  local result = f.control.start({ device_id = "d1", job_id = "j1", details = { paper = "Coated" } }, ON)
  t.expect(result.outcome):eq("started")
  t.expect(result.deviceId):eq("d1")
  t.expect(result.jobId):eq("j1")
  t.expect(f.calls[1]):eq("status")
  t.expect(f.calls[2]):eq("start")
  t.expect(f.details.paper):eq("Coated")
  t.expect(f.saved.job.jobId):eq("j1")
  t.expect(f.saved.job.counters["0"]):eq(100)
  t.expect(f.saved.first):eq(5)
end)

t.it("still starts when the counters cannot be read", function()
  local f = fixture({ read_fails = true })
  t.expect(f.control.start(JOB, ON).outcome):eq("started")
  t.expect(f.saved.job.jobId):eq("j1")
  t.expect(f.saved.job.counters):is_nil()
end)

t.it("never repeats a start that got no answer, and keeps no job", function()
  local f = fixture({ result = { sent = true, ok = false, message = "timeout" } })
  local result = f.control.start(JOB, ON)
  t.expect(result.outcome):eq("unknown")
  t.expect(string.find(result.message, "Check the machine before trying again.", 1, true) ~= nil):eq(true)
  t.expect(starts(f)):eq(1)
  t.expect(f.saves):eq(0)
end)

t.it("tells a refused start from an unclear one", function()
  t.expect(fixture({ result = failed(220) }).control.start(JOB, ON).outcome):eq("failed")
  for _, code in ipairs({ 420, 499, 530, 599 }) do
    t.expect(fixture({ result = failed(code) }).control.start(JOB, ON).outcome):eq("unknown")
  end
  t.expect(fixture({ result = failed(nil, 429) }).control.start(JOB, ON).outcome):eq("failed")
  t.expect(fixture({ result = failed(nil, 502) }).control.start(JOB, ON).outcome):eq("unknown")
end)

t.it("reports a start that worked even when it cannot be remembered", function()
  local f = fixture({ save_fails = true })
  t.expect(f.control.start(JOB, ON).outcome):eq("started")
end)

t.it("treats a stop error as unknown unless it was certainly not carried out", function()
  t.expect(fixture({ result = failed(230) }).control.stop(JOB, ON).outcome):eq("failed")
  t.expect(fixture({ result = failed(1) }).control.stop(JOB, ON).outcome):eq("unknown")
  t.expect(fixture({ result = failed(nil) }).control.stop(JOB, ON).outcome):eq("unknown")
end)

t.it("stops as the operator and forgets only that job", function()
  local f = fixture({ record = { first = 5, job = { jobId = "j1", startedAt = 1 } } })
  local result = f.control.stop({ device_id = "d1", job_id = "j1", ok = 10, ng = 1 }, ON)
  t.expect(result.outcome):eq("stopped")
  t.expect(f.stop.operatorId):eq("op1")
  t.expect(f.stop.ok):eq(10)
  t.expect(f.stop.ng):eq(1)
  t.expect(f.saved.job):is_nil()
  t.expect(f.saved.first):eq(5)

  local other = fixture({ record = { job = { jobId = "j2", startedAt = 1 } } })
  other.control.stop(JOB, ON)
  t.expect(other.saves):eq(0)
end)

t.it("keeps the job after an unclear stop", function()
  local f = fixture({ result = failed(1), record = { job = { jobId = "j1", startedAt = 1 } } })
  f.control.stop(JOB, ON)
  t.expect(f.saves):eq(0)
end)

t.it("reports a request that was never sent as failed", function()
  local f = fixture({ result = { sent = false, ok = false, message = "login failed" } })
  t.expect(f.control.start(JOB, ON).outcome):eq("failed")
  t.expect(f.control.stop(JOB, ON).outcome):eq("failed")
end)

t.it("does not let the counter reading use up a start's time", function()
  local f = fixture({})
  f.control.start(JOB, ON)
  t.expect(f.read_timeout):eq(8000)
end)

t.it("keeps no counters when the machine has none", function()
  local f = fixture({ counters = {} })
  f.control.start(JOB, ON)
  t.expect(f.saved.job.jobId):eq("j1")
  t.expect(f.saved.job.counters):is_nil()
end)

-- 7-3: jobID and the rest are "null" only when the stop itself failed.
local function stop_error(code, body)
  local result = failed(code)
  result.body = body
  return result
end

t.it("reports a stop as done when iCE LiNK only lacked its record", function()
  local f = fixture({ result = stop_error(200, { error_no = 1, error_code = 200, jobID = "j1" }),
    record = { job = { jobId = "j1", startedAt = 1 } } })
  local result = f.control.stop(JOB, ON)
  t.expect(result.outcome):eq("stopped")
  t.expect(result.code):eq(200)
  t.expect(f.saves):eq(1)
end)

t.it("does not take a null job ID for a stop that worked", function()
  for _, id in ipairs({ "null", "" }) do
    t.expect(fixture({ result = stop_error(230, { jobID = id }) }).control.stop(JOB, ON).outcome):eq("failed")
  end
  t.expect(fixture({ result = stop_error(230, { jobID = json.null() }) }).control.stop(JOB, ON).outcome):eq("failed")
end)

t.it("calls a stop unknown for codes that belong only to starting", function()
  for _, code in ipairs({ 210, 220, 520, 610 }) do
    t.expect(fixture({ result = failed(code) }).control.stop(JOB, ON).outcome):eq("unknown")
    t.expect(fixture({ result = failed(code) }).control.start(JOB, ON).outcome):eq("failed")
  end
end)

t.it("forgets a job that iCE LiNK says is not running", function()
  for _, code in ipairs({ 200, 230 }) do
    local f = fixture({ result = failed(code), record = { first = 5, job = { jobId = "j1", startedAt = 1 } } })
    t.expect(f.control.stop(JOB, ON).outcome):eq("failed")
    t.expect(f.saves):eq(1)
    t.expect(f.saved.job):is_nil()
  end
end)
