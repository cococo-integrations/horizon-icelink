local t = require("test")
local subject = require("cococo.subject")

local MINUTE = 60000

-- Each reading is { minute, count, running?, jobId? }. Returns the last state,
-- every ended run and the last pace.
local function play(list, state)
  local runs = subject.load()
  local all, pace = {}, nil
  state = state or {}
  for _, r in ipairs(list) do
    local ended
    state, ended, pace = runs.update(state, { ms = r[1] * MINUTE, count = r[2], running = r[3] == true, jobId = r[4] })
    for _, run in ipairs(ended) do all[#all + 1] = run end
  end
  return state, all, pace
end

t.it("opens a run on a rise and ends it after two quiet readings", function()
  local state, ended = play({ { 0, 100 }, { 1, 110 }, { 2, 140 }, { 3, 140 }, { 4, 140 } })
  t.expect(#ended):eq(1)
  t.expect(ended[1].from):eq(0)
  t.expect(ended[1].to):eq(2 * MINUTE)
  t.expect(ended[1].count):eq(40)
  t.expect(ended[1].partial):eq(false)
  t.expect(state.run):is_nil()
end)

t.it("keeps a run open over one quiet reading", function()
  local state, ended = play({ { 0, 100 }, { 1, 110 }, { 2, 110 }, { 3, 130 } })
  t.expect(#ended):eq(0)
  t.expect(state.run.toCount - state.run.fromCount):eq(30)
end)

t.it("gives no ended run when the counter never rose", function()
  local state, ended = play({ { 0, 100 }, { 1, 100, true }, { 2, 100, true }, { 3, 100 }, { 4, 100 } })
  t.expect(#ended):eq(0)
  t.expect(state.run):is_nil()
end)

t.it("starts a run when the machine says Running", function()
  local state = play({ { 0, 100 }, { 1, 100, true } })
  t.expect(state.run.from):eq(MINUTE)
end)

t.it("ends a run as partial when the counter drops", function()
  local state, ended = play({ { 0, 100 }, { 1, 150, true }, { 2, 5, true }, { 3, 25, true } })
  t.expect(#ended):eq(1)
  t.expect(ended[1].count):eq(50)
  t.expect(ended[1].partial):eq(true)
  t.expect(state.run.fromCount):eq(5)
  t.expect(state.run.toCount):eq(25)
  t.expect(state.run.partial):eq(true)
end)

t.it("ignores one reading below the last, such as a nought", function()
  local state, ended = play({ { 0, 900000 }, { 1, 900010, true }, { 2, 0, true }, { 3, 900030, true }, { 4, 900030 }, { 5, 900030 } })
  t.expect(#ended):eq(1)
  t.expect(ended[1].count):eq(30)
  t.expect(ended[1].partial):eq(false)
  t.expect(state.low):is_nil()
end)

t.it("marks a run whose start was missed", function()
  local _, first = play({ { 0, 100, true }, { 1, 120, true }, { 2, 120 }, { 3, 120 } })
  t.expect(first[1].partial):eq(true)
  local _, after = play({ { 0, 100 }, { 9, 150, true }, { 10, 170, true }, { 11, 170 }, { 12, 170 } })
  t.expect(after[1].count):eq(20)
  t.expect(after[1].partial):eq(true)
end)

t.it("ends a run as partial when readings were missing", function()
  local _, ended, pace = play({ { 0, 100 }, { 1, 150, true }, { 7, 900, true } })
  t.expect(#ended):eq(1)
  t.expect(ended[1].to):eq(MINUTE)
  t.expect(ended[1].count):eq(50)
  t.expect(ended[1].partial):eq(true)
  t.expect(pace):is_nil()
end)

t.it("splits a run when the job changes, losing no count", function()
  local _, ended = play({ { 0, 100, false, "a" }, { 1, 120, true, "a" }, { 2, 150, true, "b" }, { 3, 150 }, { 4, 150 } })
  t.expect(#ended):eq(2)
  t.expect(ended[1].jobId):eq("a")
  t.expect(ended[2].jobId):eq("b")
  t.expect(ended[1].count + ended[2].count):eq(50)
  t.expect(ended[1].partial):eq(false)
end)

t.it("takes a job ID that appears during the run", function()
  local state, ended = play({ { 0, 100 }, { 1, 120, true }, { 2, 130, true, "a" } })
  t.expect(#ended):eq(0)
  t.expect(state.run.jobId):eq("a")
end)

t.it("finds no run on a machine without a counter", function()
  local state, ended = play({ { 0, nil, true }, { 1, nil, true }, { 2, nil }, { 3, nil } })
  t.expect(#ended):eq(0)
  -- A state is never empty: an empty table is stored as a list.
  t.expect(state.at):eq(3 * MINUTE)
  t.expect(state.run):is_nil()
end)

t.it("keeps one run across midnight", function()
  local day = 1440
  local _, ended = play({ { day - 2, 0 }, { day - 1, 10 }, { day, 20 }, { day + 1, 30 }, { day + 2, 30 }, { day + 3, 30 } })
  t.expect(#ended):eq(1)
  t.expect(ended[1].count):eq(30)
end)

t.it("gives the pace since the last reading", function()
  local _, _, pace = play({ { 0, 100 }, { 2, 180 } })
  t.expect(pace):eq(40)
end)

t.it("keeps other fields and leaves the given state unchanged", function()
  local before = { at = 0, count = 1, ids = { total = "m" } }
  local after = play({ { 1, 5 } }, before)
  t.expect(after.ids.total):eq("m")
  t.expect(before.count):eq(1)
  t.expect(before.run):is_nil()
end)
