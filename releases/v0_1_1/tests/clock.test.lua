local t = require("test")
local subject = require("cococo.subject")
local clock = subject.load()

local function ms(iso) return time.parse(iso):epoch_millis() end

t.it("formats local time with milliseconds", function()
  t.expect(clock.local_time(ms("2026-12-16T20:31:39Z") + 109, 60, "eu")):eq("2026-12-16 21:31:39.109")
end)

t.it("changes offset at 01:00 UTC on the EU switch days", function()
  t.expect(clock.local_time(ms("2026-03-29T00:59:59Z"), 60, "eu")):eq("2026-03-29 01:59:59.000")
  t.expect(clock.local_time(ms("2026-03-29T01:00:00Z"), 60, "eu")):eq("2026-03-29 03:00:00.000")
  t.expect(clock.local_time(ms("2026-10-25T00:59:59Z"), 60, "eu")):eq("2026-10-25 02:59:59.000")
  t.expect(clock.local_time(ms("2026-10-25T01:00:00Z"), 60, "eu")):eq("2026-10-25 02:00:00.000")
end)

t.it("finds the last Sunday when the month ends on one", function()
  -- 31 March 2024 and 31 October 2027 are Sundays.
  t.expect(clock.local_time(ms("2024-03-31T01:00:00Z"), 60, "eu")):eq("2024-03-31 03:00:00.000")
  t.expect(clock.local_time(ms("2027-10-31T01:00:00Z"), 60, "eu")):eq("2027-10-31 02:00:00.000")
end)

t.it("ignores daylight saving when none", function()
  t.expect(clock.local_time(ms("2026-07-01T10:00:00Z"), 540, "none")):eq("2026-07-01 19:00:00.000")
end)

t.it("finds the local day and minutes into it", function()
  t.expect(clock.local_day(ms("2026-12-16T23:05:00Z"), 60, "eu")):eq("2026-12-17")
  t.expect(clock.minutes_into_day(ms("2026-12-16T23:05:00Z"), 60, "eu")):eq(5)
end)
