local t = require("test")
local subject = require("cococo.subject")
local mapping = subject.load()

t.it("maps every documented status", function()
  local expected = {
    Running = { "RUNNING", "RUNNING" },
    ChangingOver = { "SETUP", "SETUP" },
    Idling = { "IDLE", "IDLE" },
    Stopped = { "STOPPED", "STOPPED" },
    Error = { "ERROR", "STOPPED" },
  }
  for status, pair in pairs(expected) do
    local input = mapping.build({ status = status, jobId = "j1" }, "wcr_1", "2026-12-16T20:00:00Z")
    t.expect(input.status):eq(pair[1])
    t.expect(input.toPhase):eq(pair[2])
    t.expect(input.workCenterId):eq("wcr_1")
    t.expect(input.timestamp):eq("2026-12-16T20:00:00Z")
    t.expect(input.source):eq("ICELINK")
    t.expect(input.customStatus):is_nil()
    t.expect(input.metadata):is_nil()
  end
end)

t.it("keeps an unknown status as it was sent", function()
  local input = mapping.build({ status = "Warming" }, "wcr_1", "2026-12-16T20:00:00Z")
  t.expect(input.status):eq("CUSTOM")
  t.expect(input.toPhase):eq("UNKNOWN")
  t.expect(input.customStatus):eq("Warming")
end)

t.it("records a missing status as unknown", function()
  local input = mapping.build({}, "wcr_1", "2026-12-16T20:00:00Z")
  t.expect(input.status):eq("UNKNOWN")
  t.expect(input.toPhase):eq("UNKNOWN")
end)

t.it("does not call a machine that is switched off a breakdown", function()
  local input = subject.load().build({ status = "Down" }, "wcr_1", "2026-12-16T20:00:00Z")
  t.expect(input.status):eq("CUSTOM")
  t.expect(input.customStatus):eq("Power off")
  t.expect(input.toPhase):eq("UNKNOWN")
end)
