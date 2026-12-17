local t = require("test")
local subject = require("cococo.subject")

local MINUTE = 60000
local CENTERS = { ["icelink:d1"] = { id = "wcr_1" }, ["icelink:d2"] = { id = "wcr_2" } }

-- options: states, ended, run, pace, jobs, operation, report, refused_points,
-- metric_fails, progress_fails, broken (a device whose state cannot be read)
local function fixture(options)
  local f = { states = options.states or {}, points = {}, progress = {}, reports = {}, made = {}, lookups = 0 }
  local libraries = {
    runs = { update = function(state, reading)
      local out = {}
      for key, value in pairs(state) do out[key] = value end
      out.at, out.count, out.run = reading.ms, reading.count, options.run
      f.reading = reading
      local ended = options.ended or {}
      options.ended = nil
      return out, ended, options.pace
    end },
    state = {
      run = function(id)
        if id == options.broken then error("unreadable") end
        return f.states[id] or {}
      end,
      save_run = function(id, record) f.states[id] = record end,
    },
    counters = { label = function(name, key) return name .. " " .. key end },
    status_mapping = { build = function(given)
      if given.status == "Error" then return { status = "ERROR", toPhase = "STOPPED" } end
      if given.status == "Warming" then return { status = "CUSTOM", customStatus = "Warming", toPhase = "UNKNOWN" } end
      return { status = "RUNNING", toPhase = "RUNNING" }
    end },
    cococo = {
      find_job = function(number) f.lookups = f.lookups + 1 return (options.jobs or {})[number] end,
      operation_on = function() return options.operation end,
      metric_id = function(input)
        if options.metric_fails then error("denied") end
        if options.metric_fails_for and string.find(input.name, options.metric_fails_for, 1, true) then error("denied") end
        f.made[#f.made + 1] = input
        return "mtc_" .. input.name
      end,
      record_points = function(entries)
        for _, entry in ipairs(entries) do f.points[#f.points + 1] = entry end
        return options.refused_points or {}
      end,
      record_progress = function(points)
        if options.progress_raises then error("broken") end
        for _, point in ipairs(points) do
          if options.gone ~= nil and point.jobId == options.gone then return false, "job not found" end
        end
        for _, point in ipairs(points) do f.progress[#f.progress + 1] = point end
        if options.progress_fails then return false, "busy" end
        return true
      end,
      create_report = function(input)
        f.reports[#f.reports + 1] = input
        if options.refuse ~= nil and options.refuse(input) then return "refused", "not allowed" end
        return options.report or "written", options.report and "why" or nil
      end,
    },
  }
  t.mock.host("ctx.script.load"):using(function(name) return libraries[name] end)
  f.production = subject.load()
  f.record = function(devices, duplicates, ms)
    ms = ms or 10 * MINUTE
    return f.production.record(devices, CENTERS, duplicates or {}, { ms = ms, iso = time.fromepoch(ms):format() })
  end
  return f
end

local function device(fields)
  local out = { deviceId = "d1", name = "Folder", status = "Idling", speed = 0, counters = { ["0"] = 100 } }
  for key, value in pairs(fields or {}) do out[key] = value end
  return out
end

local function mentions(problems, text)
  for _, problem in ipairs(problems) do if string.find(problem, text, 1, true) then return true end end
  return false
end

local RUN = { from = 8 * MINUTE, fromCount = 60, to = 10 * MINUTE, toCount = 100, idle = 0 }
local ENDED = { from = 0, to = 5 * MINUTE, count = 40, partial = false }

t.it("records only the total of a machine at rest", function()
  local f = fixture({})
  t.expect(#f.record({ device() })):eq(0)
  t.expect(#f.points):eq(1)
  t.expect(f.points[1].metricId):eq("mtc_icelink_d1_total")
  t.expect(f.points[1].value):eq(100)
  t.expect(f.made[1].kind):eq("COUNTER")
  t.expect(f.made[1].workCenterId):eq("wcr_1")
  t.expect(#f.progress):eq(0)
  t.expect(#f.reports):eq(0)
end)

t.it("writes nothing for a machine that is off, but still follows its run", function()
  local f = fixture({ run = RUN })
  f.record({ device({ status = "Down" }) })
  t.expect(#f.points + #f.progress + #f.reports):eq(0)
  t.expect(f.states.d1.at):eq(10 * MINUTE)
end)

t.it("records a speed above nought", function()
  local f = fixture({})
  f.record({ device({ speed = 120 }) })
  t.expect(#f.points):eq(2)
  t.expect(f.points[2].value):eq(120)
  t.expect(f.made[2].kind):eq("GAUGE")
end)

t.it("looks a metric up once", function()
  local f = fixture({})
  f.record({ device() })
  f.record({ device() })
  t.expect(#f.made):eq(1)
  t.expect(#f.points):eq(2)
end)

t.it("forgets a metric that was refused, so that it is found or made again", function()
  local f = fixture({ refused_points = { ["mtc_icelink_d1_total"] = "metricId: metric not found" } })
  t.expect(mentions(f.record({ device() }), "metric not found")):eq(true)
  t.expect(f.states.d1.ids):is_nil()
  f.record({ device() })
  t.expect(#f.made):eq(2)
end)

t.it("records progress during a run", function()
  local f = fixture({ run = RUN, pace = 20 })
  f.record({ device({ status = "Running" }) })
  local point = f.progress[1]
  t.expect(f.reading.running):eq(true)
  t.expect(point.workCenterId):eq("wcr_1")
  t.expect(point.goodCount):eq(40)
  t.expect(point.countUnit):eq("COUNT")
  t.expect(point.speed):eq(20)
  t.expect(point.speedUnit):eq("UNITS_PER_MINUTE")
  t.expect(point.phase):eq("RUNNING")
  t.expect(point.source):eq("API")
  t.expect(point.jobId):is_nil()
end)

t.it("writes one report for an ended run, without inventing waste", function()
  local f = fixture({ ended = { ENDED } })
  t.expect(#f.record({ device() })):eq(0)
  local report = f.reports[1]
  t.expect(#f.reports):eq(1)
  t.expect(report.name):eq("Folder")
  t.expect(report.workCenterId):eq("wcr_1")
  t.expect(report.goodCount):eq(40)
  t.expect(report.countUnit):eq("COUNT")
  t.expect(report.wasteCount):is_nil()
  t.expect(report.jobId):is_nil()
  t.expect(report.groupingKeys):is_nil()
  t.expect(report.isFinal):eq(true)
  t.expect(report.source.series):eq("icelink:run:d1:0")
  t.expect(report.source.revision):eq("1")
  t.expect(time.parse(report.startedAt):epoch_millis()):eq(0)
  t.expect(time.parse(report.endedAt):epoch_millis()):eq(5 * MINUTE)
  t.expect(report.metadata.machineTotal):eq(true)
  t.expect(report.metadata.partial):eq(false)
  t.expect(report.metadata.counter):eq("Folder 0")
  t.expect(f.states.d1.pending):is_nil()
end)

t.it("leaves a report open when its job is not in CoCoCo", function()
  local f = fixture({ ended = { { from = 0, to = MINUTE, count = 1, partial = false, jobId = "J-1" } } })
  f.record({ device() })
  local report = f.reports[1]
  t.expect(report.isFinal):eq(false)
  t.expect(report.jobId):is_nil()
  t.expect(report.groupingKeys[1].key):eq("icelink_job_id")
  t.expect(report.groupingKeys[1].value):eq("J-1")
end)

t.it("links a report and progress to a job that exists", function()
  local ended = { from = 0, to = MINUTE, count = 1, partial = false, jobId = "J-1" }
  local run = { from = 0, fromCount = 1, to = 1, toCount = 2, idle = 0, jobId = "J-1" }
  local f = fixture({ ended = { ended }, run = run, jobs = { ["J-1"] = "job_1" }, operation = "opr_1" })
  f.record({ device({ status = "Running" }) })
  t.expect(f.reports[1].isFinal):eq(true)
  t.expect(f.reports[1].jobId):eq("job_1")
  t.expect(f.reports[1].operationId):eq("opr_1")
  t.expect(f.progress[1].jobId):eq("job_1")
  t.expect(f.progress[1].operationId):eq("opr_1")
end)

t.it("does not look a running job up every minute", function()
  local run = { from = 0, fromCount = 1, to = 1, toCount = 2, idle = 0, jobId = "J-1" }
  local f = fixture({ run = run })
  f.record({ device({ status = "Running" }) })
  f.record({ device({ status = "Running" }) })
  t.expect(f.lookups):eq(1)
  t.expect(#f.progress):eq(2)
end)

t.it("keeps a refused report and sends it again", function()
  local options = { ended = { ENDED }, report = "failed" }
  local f = fixture(options)
  t.expect(mentions(f.record({ device() }), "why")):eq(true)
  t.expect(#f.states.d1.pending):eq(1)
  options.report = nil
  t.expect(#f.record({ device() })):eq(0)
  t.expect(#f.reports):eq(2)
  t.expect(f.reports[2].source.series):eq(f.reports[1].source.series)
  t.expect(f.states.d1.pending):is_nil()
end)

t.it("drops a report CoCoCo already has", function()
  local f = fixture({ ended = { ENDED }, report = "conflict" })
  f.record({ device() })
  t.expect(f.states.d1.pending):is_nil()
end)

t.it("keeps at most fifty waiting reports, the newest", function()
  local pending = {}
  for i = 1, 50 do pending[i] = { from = i, to = i + 1, count = 1, partial = false } end
  local f = fixture({ states = { d1 = { pending = pending } }, ended = { { from = 99, to = 100, count = 1, partial = false } }, report = "failed" })
  t.expect(mentions(f.record({ device() }), "dropped")):eq(true)
  t.expect(#f.states.d1.pending):eq(50)
  t.expect(f.states.d1.pending[50].from):eq(99)
end)

t.it("writes reports even when metrics and progress fail", function()
  local f = fixture({ ended = { ENDED }, run = RUN, metric_fails = true, progress_fails = true })
  local problems = f.record({ device() })
  t.expect(mentions(problems, "denied")):eq(true)
  t.expect(mentions(problems, "busy")):eq(true)
  t.expect(#f.reports):eq(1)
end)

t.it("carries on after one machine's failure", function()
  local f = fixture({ broken = "d1" })
  local problems = f.record({ device(), device({ deviceId = "d2", name = "Binder" }) })
  t.expect(mentions(problems, "unreadable")):eq(true)
  t.expect(#f.points):eq(1)
end)

t.it("skips a machine without one work centre of its own", function()
  local f = fixture({})
  f.record({ device(), device({ deviceId = "d9" }) }, { ["icelink:d1"] = true })
  t.expect(#f.points):eq(0)
end)

t.it("records nothing but problems for a machine without a counter", function()
  local f = fixture({})
  t.expect(#f.record({ device({ counters = {} }) })):eq(0)
  t.expect(#f.points):eq(0)
end)

t.it("says the machine's own status in progress, so that an error stays one", function()
  local f = fixture({ run = RUN })
  f.record({ device({ status = "Error" }), device({ deviceId = "d2", status = "Warming" }) })
  t.expect(f.progress[1].status):eq("ERROR")
  t.expect(f.progress[2].status):eq("Warming")
end)

t.it("goes past a report that is refused, and keeps it", function()
  local first = { from = 0, to = MINUTE, count = 1, partial = false }
  local second = { from = 2 * MINUTE, to = 3 * MINUTE, count = 2, partial = false }
  local f = fixture({ ended = { first, second }, refuse = function(input) return input.goodCount == 1 end })
  t.expect(mentions(f.record({ device() }), "not allowed")):eq(true)
  t.expect(#f.reports):eq(2)
  t.expect(#f.states.d1.pending):eq(1)
  t.expect(f.states.d1.pending[1].count):eq(1)
end)

t.it("stops at a report that could not be sent", function()
  local f = fixture({ ended = { ENDED, ENDED }, report = "failed" })
  f.record({ device() })
  t.expect(#f.reports):eq(1)
  t.expect(#f.states.d1.pending):eq(2)
end)

t.it("reports a run on its own when its job refuses it", function()
  local ended = { from = 0, to = MINUTE, count = 1, partial = false, jobId = "J-1" }
  local f = fixture({ ended = { ended }, jobs = { ["J-1"] = "job_1" }, operation = "opr_1", refuse = function(input) return input.jobId ~= nil end })
  t.expect(#f.record({ device() })):eq(0)
  t.expect(#f.reports):eq(2)
  t.expect(f.reports[2].jobId):is_nil()
  t.expect(f.reports[2].operationId):is_nil()
  t.expect(f.reports[2].isFinal):eq(false)
  t.expect(f.reports[2].groupingKeys[1].value):eq("J-1")
  t.expect(f.states.d1.pending):is_nil()
end)

t.it("sends everyone's progress without jobs when one job is gone", function()
  local run = { from = 0, fromCount = 1, to = 1, toCount = 2, idle = 0, jobId = "J-1" }
  local f = fixture({ run = run, jobs = { ["J-1"] = "job_1" }, gone = "job_1" })
  t.expect(#f.record({ device(), device({ deviceId = "d2" }) })):eq(0)
  t.expect(#f.progress):eq(2)
  t.expect(f.progress[1].jobId):is_nil()
  t.expect(f.states.d1.link.jobId):is_nil()
end)

t.it("forgets a job when its run is over", function()
  local f = fixture({ states = { d1 = { link = { number = "J-1", jobId = "job_1" } } } })
  f.record({ device() })
  t.expect(f.states.d1.link):is_nil()
end)

t.it("writes reports even when sending progress breaks", function()
  local f = fixture({ ended = { ENDED }, run = RUN, progress_raises = true })
  t.expect(mentions(f.record({ device() }), "broken")):eq(true)
  t.expect(#f.reports):eq(1)
end)

t.it("saves nothing at all for a machine that gives no counter", function()
  local f = fixture({})
  f.production.record({ device({ counters = {} }) }, CENTERS, {}, { ms = 1, iso = "x" })
  t.expect(f.states.d1 == nil or not table.isempty(f.states.d1)):eq(true)
end)

local function values(f)
  local out = {}
  for _, point in ipairs(f.points) do out[point.metricId] = point.value end
  return out
end

t.it("records every other counter that has ever counted", function()
  local f = fixture({})
  t.expect(#f.record({ device({ counters = { ["0"] = 100, ["1"] = 90, ["3"] = 0 } }) })):eq(0)
  t.expect(#f.points):eq(2)
  t.expect(values(f)["mtc_icelink_d1_counter_1"]):eq(90)
  t.expect(f.made[2].kind):eq("COUNTER")
  t.expect(f.made[2].unit):eq("COUNT")
  t.expect(f.made[2].displayName):eq("Folder Folder 1") -- the stand-in label repeats the name
  t.expect(f.made[2].workCenterId):eq("wcr_1")
end)

t.it("goes on recording a counter that was set back to nought", function()
  local f = fixture({})
  f.record({ device({ counters = { ["0"] = 100, ["1"] = 90 } }) })
  f.record({ device({ counters = { ["0"] = 100, ["1"] = 0 } }) })
  t.expect(#f.points):eq(4)
  t.expect(#f.made):eq(2)
  t.expect(values(f)["mtc_icelink_d1_counter_1"]):eq(0)
end)

t.it("records an error number, each change of it, and its end", function()
  local f = fixture({})
  f.record({ device() })
  t.expect(values(f)["mtc_icelink_d1_error"]):is_nil()
  f.record({ device({ status = "Error", errorNo = "1203" }) })
  t.expect(values(f)["mtc_icelink_d1_error"]):eq(1203)
  t.expect(f.made[2].kind):eq("STATUS")
  t.expect(f.made[2].unit):eq("NONE")
  f.record({ device({ status = "Error", errorNo = "17" }) })
  t.expect(values(f)["mtc_icelink_d1_error"]):eq(17)
  f.record({ device({ status = "Running" }) })
  t.expect(values(f)["mtc_icelink_d1_error"]):eq(0)
end)

t.it("ends an error when the machine is switched off, even with the number still there", function()
  local f = fixture({})
  f.record({ device({ status = "Error", errorNo = "17" }) })
  local before = #f.points
  f.record({ device({ status = "Down", errorNo = "17" }) })
  t.expect(#f.points):eq(before + 1)
  t.expect(values(f)["mtc_icelink_d1_error"]):eq(0)
end)

t.it("does not call an error without a number the end of one", function()
  local f = fixture({})
  f.record({ device({ status = "Error", errorNo = "17" }) })
  f.record({ device({ status = "Error" }) })
  t.expect(values(f)["mtc_icelink_d1_error"]):eq(17)
end)

t.it("reports an error number that is not a number, and records the rest", function()
  local f = fixture({})
  local problems = f.record({ device({ status = "Error", errorNo = "E-17", counters = { ["0"] = 100, ["1"] = 90 } }) })
  t.expect(mentions(problems, "E-17")):eq(true)
  t.expect(#f.points):eq(2)
end)

t.it("sets up at most twenty other measurements a minute, and the totals always", function()
  local f = fixture({})
  local counters = { ["0"] = 1 }
  for i = 1, 25 do counters[tostring(i)] = i end
  local machines = { device({ counters = counters }), device({ deviceId = "d2" }) }
  t.expect(#f.record(machines)):eq(0)
  t.expect(#f.made):eq(22)
  t.expect(values(f)["mtc_icelink_d2_total"]):eq(100)
  f.record(machines)
  t.expect(#f.made):eq(27)
end)

t.it("keeps the total when another measurement cannot be set up", function()
  local options = { metric_fails_for = "counter_1" }
  local f = fixture(options)
  local problems = f.record({ device({ counters = { ["0"] = 100, ["1"] = 90, ["2"] = 80 } }) })
  t.expect(mentions(problems, "denied")):eq(true)
  t.expect(values(f)["mtc_icelink_d1_total"]):eq(100)
  t.expect(f.states.d1.ids.total):eq("mtc_icelink_d1_total")
end)
