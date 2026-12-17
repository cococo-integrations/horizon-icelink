local t = require("test")
local subject = require("cococo.subject")

local CONFIG = { utcOffsetMinutes = 0, daylightSaving = "none" }

local function ms(iso) return time.parse(iso):epoch_millis() end

local function load()
  t.mock.host("ctx.script.load"):using(function(name)
    if name == "counters" then return { label = function(device, key) return device .. " " .. key end } end
    return {
      local_day = function(at) return time.fromepoch(at):format("%Y-%m-%d") end,
      minutes_into_day = function(at) local i = time.fromepoch(at) return i:hour() * 60 + i:minute() end,
    }
  end)
  return subject.load()
end

local function readings(today, list)
  local record = {}
  for _, reading in ipairs(list) do
    record = today.update(record, { ["0"] = reading[2] }, ms(reading[1]), CONFIG)
  end
  return record
end

t.it("counts the rise since the day's first reading", function()
  local today = load()
  local record = readings(today, { { "2026-12-16T00:01:00Z", 100 }, { "2026-12-16T15:00:00Z", 954 } })
  local count = today.read(record, "Folder", ms("2026-12-16T15:00:30Z"), CONFIG)
  t.expect(count.count):eq(854)
  t.expect(count.partial):eq(false)
  t.expect(count.key):eq("0")
  t.expect(count.label):eq("Folder 0")
end)

t.it("is partial when the first reading came late", function()
  local today = load()
  local record = readings(today, { { "2026-12-16T09:00:00Z", 100 } })
  local count = today.read(record, "Folder", ms("2026-12-16T09:00:30Z"), CONFIG)
  t.expect(count.count):eq(0)
  t.expect(count.partial):eq(true)
end)

t.it("starts again on the next local day", function()
  local today = load()
  local record = readings(today, { { "2026-12-16T09:00:00Z", 100 }, { "2026-12-16T23:59:00Z", 400 },
    { "2026-12-17T00:00:00Z", 400 }, { "2026-12-17T08:00:00Z", 450 } })
  local count = today.read(record, "Folder", ms("2026-12-17T08:00:30Z"), CONFIG)
  t.expect(count.count):eq(50)
  t.expect(count.partial):eq(false)
end)

t.it("restarts as partial when the counter drops", function()
  local today = load()
  local record = readings(today, { { "2026-12-16T00:01:00Z", 500 }, { "2026-12-16T10:00:00Z", 900 },
    { "2026-12-16T11:00:00Z", 10 }, { "2026-12-16T12:00:00Z", 25 } })
  local count = today.read(record, "Folder", ms("2026-12-16T12:00:30Z"), CONFIG)
  t.expect(count.count):eq(15)
  t.expect(count.partial):eq(true)
end)

t.it("has no count without counter 0 or from an earlier day", function()
  local today = load()
  t.expect(today.read(today.update({}, {}, ms("2026-12-16T09:00:00Z"), CONFIG), "Folder", ms("2026-12-16T09:00:00Z"), CONFIG)):is_nil()
  local record = readings(today, { { "2026-12-15T09:00:00Z", 100 } })
  t.expect(today.read(record, "Folder", ms("2026-12-16T09:00:00Z"), CONFIG)):is_nil()
end)

t.it("keeps the started job and leaves the given record unchanged", function()
  local today = load()
  local before = { job = { jobId = "j1", startedAt = 1 } }
  local after = today.update(before, { ["0"] = 5 }, ms("2026-12-16T09:00:00Z"), CONFIG)
  t.expect(after.job.jobId):eq("j1")
  t.expect(before.first):is_nil()
end)
