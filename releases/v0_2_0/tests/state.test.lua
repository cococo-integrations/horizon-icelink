local t = require("test")
local subject = require("cococo.subject")

local function store(fails)
  local records = {}
  t.mock.host("ctx.store.get"):using(function(key, schema)
    local data = records[schema .. "/" .. key]
    if data == nil then return true, nil end
    return true, { data = data }
  end)
  t.mock.host("ctx.store.put"):using(function(key, value, schema)
    if fails then return false, "disk full" end
    records[schema .. "/" .. key] = value
    return true, ""
  end)
  return records
end

local function empty(record)
  for _ in pairs(record) do return false end
  return true
end

t.it("returns nothing for records never saved", function()
  store()
  local state = subject.load()
  t.expect(state.token()):is_nil()
  t.expect(empty(state.device("d1"))):eq(true)
end)

t.it("returns what was saved", function()
  store()
  local state = subject.load()
  state.save_token("tok", 1000)
  state.save_device("d1", { day = "2026-12-16", first = 5 })
  t.expect(state.token().token):eq("tok")
  t.expect(state.token().obtainedAt):eq(1000)
  t.expect(state.device("d1").first):eq(5)
  t.expect(empty(state.device("d2"))):eq(true)
end)

t.it("raises when a write fails", function()
  store(true)
  local state = subject.load()
  t.expect(pcall(state.save_device, "d1", { first = 5 })):eq(false)
end)

t.it("raises when a read fails rather than treating it as empty", function()
  t.mock.host("ctx.store.get"):using(function() return false, "offline" end)
  local state = subject.load()
  t.expect(pcall(state.device, "d1")):eq(false)
end)

t.it("keeps a machine's run apart from its count for the day", function()
  local records = store()
  local state = subject.load()
  t.expect(empty(state.run("d1"))):eq(true)
  state.save_run("d1", { at = 1 })
  t.expect(state.run("d1").at):eq(1)
  t.expect(records["run_state/d1"].at):eq(1)
  t.expect(empty(state.device("d1"))):eq(true)
end)
