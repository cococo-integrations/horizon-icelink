local t = require("test")
local subject = require("cococo.subject")

-- options: devices, problems, stopped, centers, duplicates, refuse, failed
local function fixture(options)
  local f = { recorded = {}, saved = {}, loads = 0, warnings = 0, produced = 0 }
  t.mock.host("ctx.log.info"):using(function() end)
  t.mock.host("ctx.log.warn"):using(function() f.warnings = f.warnings + 1 end)
  local libraries = {
    icelink = {
      devices = function()
        if options.failed then return nil, options.failed end
        local list = {}
        for i, device in ipairs(options.asked or options.devices) do list[i] = { deviceId = device.deviceId } end
        return { devices = list, skipped = {} }
      end,
      status = function() return { devices = options.devices, problems = options.problems or {}, stopped = options.stopped } end,
    },
    cococo = {
      work_centers = function() return options.centers or {}, options.duplicates or {} end,
      record_status = function(input)
        if options.refuse == input.workCenterId then return false, "refused" end
        f.recorded[#f.recorded + 1] = input.workCenterId
        return true
      end,
    },
    status_mapping = { build = function(_, id) return { workCenterId = id } end },
    today = { update = function(record) if not options.no_counter then record.day = "today" end return record end },
    production = { record = function(devices)
      if options.production_fails then error("no production") end
      f.produced = f.produced + #devices
      return { "late" }
    end },
    state = { device = function() return {} end, save_device = function(id)
      if options.store_fails then error("disk full") end
      f.saved[#f.saved + 1] = id
    end },
  }
  t.mock.host("ctx.script.load"):using(function(name) f.loads = f.loads + 1 return libraries[name] end)
  f.sync = subject.load()
  return f
end

local D1, D2 = { deviceId = "d1", status = "Idling" }, { deviceId = "d2", status = "Running" }
local C1, C2 = { id = "wcr_1" }, { id = "wcr_2" }
local function mentions(problems, text)
  for _, problem in ipairs(problems) do if string.find(problem, text, 1, true) then return true end end
  return false
end

t.it("records matched machines and reports unmatched ones", function()
  local f = fixture({ devices = { D1, D2 }, centers = { ["icelink:d1"] = C1 } })
  local result = f.sync.run({})
  t.expect(result.devices):eq(2)
  t.expect(result.recorded):eq(1)
  t.expect(#f.recorded):eq(1)
  t.expect(mentions(result.problems, "icelink:d2")):eq(true)
  t.expect(#f.saved):eq(2)
  t.expect(f.warnings):eq(1)
end)

t.it("records nothing for an external ID on two work centres", function()
  local f = fixture({ devices = { D1 }, centers = { ["icelink:d1"] = C1 }, duplicates = { ["icelink:d1"] = true } })
  local result = f.sync.run({})
  t.expect(result.recorded):eq(0)
  t.expect(#f.recorded):eq(0)
  t.expect(mentions(result.problems, "icelink:d1")):eq(true)
end)

t.it("carries on after one refused status", function()
  local f = fixture({ devices = { D1, D2 }, centers = { ["icelink:d1"] = C1, ["icelink:d2"] = C2 }, refuse = "wcr_1" })
  local result = f.sync.run({})
  t.expect(result.recorded):eq(1)
  t.expect(f.recorded[1]):eq("wcr_2")
  t.expect(mentions(result.problems, "refused")):eq(true)
end)

t.it("records what was read before a rate limit", function()
  local f = fixture({ devices = { D1 }, asked = { D1, D2 }, centers = { ["icelink:d1"] = C1 }, stopped = "rate_limited", problems = { "limited" } })
  local result = f.sync.run({})
  t.expect(result.recorded):eq(1)
  t.expect(result.stopped):eq("rate_limited")
  t.expect(#result.problems):eq(1)
end)

t.it("reports a machine iCE LiNK said nothing about", function()
  local f = fixture({ devices = { D1 }, asked = { D1, D2 }, centers = { ["icelink:d1"] = C1 } })
  t.expect(mentions(f.sync.run({}).problems, "d2")):eq(true)
end)

t.it("reports failed discovery without touching work centres", function()
  local f = fixture({ devices = {}, failed = { status = 429, message = "limited" } })
  local result = f.sync.run({})
  t.expect(result.recorded):eq(0)
  t.expect(result.stopped):eq("rate_limited")
  t.expect(mentions(result.problems, "limited")):eq(true)
end)

t.it("does nothing on the timer unless the schedule is on", function()
  local f = fixture({ devices = { D1 }, centers = { ["icelink:d1"] = C1 } })
  f.sync.timer({})
  f.sync.timer({ scheduleSync = false })
  f.sync.timer(nil)
  t.expect(f.loads):eq(0)
  f.sync.timer({ scheduleSync = true })
  t.expect(#f.recorded):eq(1)
end)

t.it("sends an empty problem list as a list", function()
  local f = fixture({ devices = { D1 }, centers = { ["icelink:d1"] = C1 } })
  t.expect(json.encode(f.sync.run({}).problems)):eq("[]")
end)

t.it("records the status even when the day's count cannot be saved", function()
  local f = fixture({ devices = { D1 }, centers = { ["icelink:d1"] = C1 }, store_fails = true })
  local result = f.sync.run({})
  t.expect(result.recorded):eq(1)
  t.expect(mentions(result.problems, "disk full")):eq(true)
end)

t.it("saves nothing for a machine without a counter", function()
  local f = fixture({ devices = { D1 }, centers = { ["icelink:d1"] = C1 }, no_counter = true })
  t.expect(f.sync.run({}).recorded):eq(1)
  t.expect(#f.saved):eq(0)
end)

t.it("records production only on the timer and only when asked to", function()
  local options = { devices = { D1 }, centers = { ["icelink:d1"] = C1 } }
  local f = fixture(options)
  f.sync.timer({ scheduleSync = true })
  f.sync.timer({ recordProduction = true })
  f.sync.run({ scheduleSync = true, recordProduction = true })
  t.expect(f.produced):eq(0)
  local result = f.sync.timer({ scheduleSync = true, recordProduction = true })
  t.expect(f.produced):eq(1)
  t.expect(result.recorded):eq(1)
  t.expect(mentions(result.problems, "late")):eq(true)
end)

t.it("keeps the statuses when production fails", function()
  local f = fixture({ devices = { D1 }, centers = { ["icelink:d1"] = C1 }, production_fails = true })
  local result = f.sync.timer({ scheduleSync = true, recordProduction = true })
  t.expect(result.recorded):eq(1)
  t.expect(mentions(result.problems, "no production")):eq(true)
end)
