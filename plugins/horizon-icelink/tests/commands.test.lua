local t = require("test")
local subject = require("cococo.subject")

local function fixture(mode, result)
  local f = { mutations = 0, lines = {} }
  local function api(document, variables)
    if string.find(document, "query IcelinkInstances", 1, true) then
      local edges = { { node = { id = "igi_other", integrationId = "other" } } }
      if mode ~= "missing" then
        edges[#edges + 1] = { node = { id = "igi_found", name = "iCE LiNK", integrationId = "com.wearecococo.horizon-icelink",
          status = mode == "paused" and "PAUSED" or "ACTIVE" } }
      end
      return { listIntegrationInstances = { edges = edges, pageInfo = { hasNextPage = false } } }
    end
    if string.find(document, "query IcelinkInstance", 1, true) then
      return { getIntegrationInstance = { id = variables.id, status = "ACTIVE",
        integrationId = mode == "wrong" and "other" or "com.wearecococo.horizon-icelink" } }
    end
    f.mutations = f.mutations + 1
    f.last = variables.input
    if mode == "rejected" then return { runIntegrationAction = { errors = { { path = "_", message = "failed" } } } } end
    return { runIntegrationAction = { result = result or { ok = true }, errors = {} } }
  end
  f.commands = subject.load()(api, function(text) f.lines[#f.lines + 1] = text end)
  return f
end

t.it("runs an Action on the discovered instance", function()
  local f = fixture()
  f.commands.run("sync_now", '{"a":5}')
  t.expect(f.last.instanceId):eq("igi_found")
  t.expect(f.last.name):eq("sync_now")
  t.expect(f.last.input.a):eq(5)
  t.expect(json.decode(f.lines[1]).ok):eq(true)
end)

t.it("accepts an explicit instance ID before the Action", function()
  local f = fixture()
  f.commands.run("igi_explicit", "control_status")
  t.expect(f.last.instanceId):eq("igi_explicit")
  t.expect(f.last.name):eq("control_status")
end)

t.it("refuses a missing Action name and non-object input before any call", function()
  local f = fixture()
  t.expect(pcall(f.commands.run)):eq(false)
  t.expect(pcall(f.commands.run, "sync_now", "[1]")):eq(false)
  t.expect(f.mutations):eq(0)
end)

t.it("refuses a paused, foreign or missing instance", function()
  for _, mode in ipairs({ "paused", "missing" }) do
    local f = fixture(mode)
    t.expect(pcall(f.commands.sync)):eq(false)
    t.expect(f.mutations):eq(0)
  end
  local f = fixture("wrong")
  t.expect(pcall(f.commands.sync, "igi_x")):eq(false)
  t.expect(f.mutations):eq(0)
end)

t.it("has a command for each reading Action", function()
  for command, action in pairs({ devices = "list_devices", live = "device_status", sync = "sync_now", control = "control_status" }) do
    local f = fixture()
    f.commands[command]()
    t.expect(f.last.name):eq(action)
  end
end)

t.it("limits live to the devices named", function()
  local f = fixture()
  f.commands.live("igi_explicit", "d1", "d2")
  t.expect(f.last.instanceId):eq("igi_explicit")
  t.expect(#f.last.input.device_ids):eq(2)
  t.expect(f.last.input.device_ids[2]):eq("d2")
end)

t.it("has no shortcut that starts or stops a machine", function()
  local f = fixture()
  for name in pairs(f.commands) do
    t.expect(string.find(name, "start", 1, true)):is_nil()
    t.expect(string.find(name, "stop", 1, true)):is_nil()
  end
end)

t.it("reports a rejected Action", function()
  t.expect(pcall(fixture("rejected").commands.sync)):eq(false)
end)
