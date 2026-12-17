local t = require("test")
local subject = require("cococo.subject")

-- options: devices (live), records, found, config
local function fixture(options)
  options = options or {}
  local f = { calls = {}, saves = 0, graphql = 0 }
  local config = { password = "s3cret", allowControl = false, deviceIds = "" }
  t.mock.host("ctx.config.get"):using(function(key, default)
    local value = config[key]
    if value == nil then return true, default end
    return true, value
  end)
  t.mock.host("ctx.graphql.query"):using(function() f.graphql = f.graphql + 1 return true, { data = {} } end)
  local libraries = {
    icelink = {
      devices = function()
        if options.failed then return nil, options.failed end
        return { devices = { { deviceId = "d1", name = "Folder" } }, skipped = { { name = "Nameless", reason = "no ID" } } }
      end,
      status = function(ids)
        f.ids = ids
        return { devices = options.devices or {}, problems = {}, stopped = options.stopped }
      end,
    },
    cococo = { work_centers = function() return { ["icelink:d1"] = { id = "wcr_1", name = "Folder" } }, {} end },
    sync = { EXTERNAL_PREFIX = "icelink:", run = function(given) f.calls.sync = given return { devices = 1, recorded = 1, problems = {} } end },
    control = {
      status = function(given) f.calls.status = given return { allowed = false, operatorSet = false } end,
      start = function(input, given) f.calls.start = { input, given } return { outcome = "refused" } end,
      stop = function(input, given) f.calls.stop = { input, given } return { outcome = "refused" } end,
    },
    counters = { label = function(_, key) return "Counter " .. key end },
    state = {
      device = function(id) return (options.records or {})[id] or {} end,
      token = function() return { token = "t0ken" } end,
      save_device = function() f.saves = f.saves + 1 end,
    },
    clock = { local_day = function() return "2026-12-16" end },
    today = {
      update = function(record, counters) return { day = record.day, first = record.first, last = counters["0"] } end,
      read = function(record) return { key = "0", label = "Counter 0", count = record.last - record.first, partial = false } end,
    },
  }
  t.mock.host("ctx.script.load"):using(function(name) return libraries[name] end)
  f.handlers = subject.load()
  return f
end

local function live(job, total)
  return { { deviceId = "d1", name = "Folder", status = "Running", speed = 10, jobId = job, counters = { ["10"] = 1, ["2"] = 7, ["0"] = total } } }
end

t.it("routes every Action and refuses an unknown one", function()
  local f = fixture()
  t.expect(f.handlers.command("sync_now", {}).recorded):eq(1)
  t.expect(f.handlers.command("control_status", {}).allowed):eq(false)
  f.handlers.command("start_job", { device_id = "d1", job_id = "j1" })
  f.handlers.command("stop_job", { device_id = "d1", job_id = "j1" })
  t.expect(f.calls.start[1].job_id):eq("j1")
  t.expect(f.calls.start[2].allowControl):eq(false)
  t.expect(f.calls.stop[1].job_id):eq("j1")
  t.expect(pcall(f.handlers.command, "nope", {})):eq(false)
end)

t.it("lists devices with their work centres", function()
  local result = fixture().handlers.command("list_devices", {})
  t.expect(result.devices[1].deviceId):eq("d1")
  t.expect(result.devices[1].workCenterId):eq("wcr_1")
  t.expect(result.devices[1].workCenterExternalId):eq("icelink:d1")
  t.expect(result.skipped[1].name):eq("Nameless")
end)

t.it("raises when devices cannot be listed", function()
  t.expect(pcall(fixture({ failed = { message = "limited" } }).handlers.command, "list_devices", {})):eq(false)
end)

t.it("shows live status with counters in order, writing nothing", function()
  local f = fixture({ devices = live("j1", 954), records = { d1 = { day = "2026-12-16", first = 100, last = 900 } } })
  local result = f.handlers.command("device_status", { device_ids = { "d1" } })
  local device = result.devices[1]
  t.expect(f.ids[1]):eq("d1")
  t.expect(type(result.readAt)):eq("string")
  t.expect(device.counters[1].key):eq("0")
  t.expect(device.counters[1].value):eq(954)
  t.expect(device.counters[2].key):eq("2")
  t.expect(device.counters[3].key):eq("10")
  t.expect(device.today.count):eq(854)
  t.expect(f.saves):eq(0)
  t.expect(f.graphql):eq(0)
end)

t.it("reads every device when none is named, and has no count without a sync today", function()
  local f = fixture({ devices = live("j1", 954), records = { d1 = { day = "2026-12-15", first = 100, last = 900 } } })
  local result = f.handlers.command("device_status", {})
  t.expect(f.ids[1]):eq("d1")
  t.expect(result.devices[1].today):is_nil()
end)

local function started(job, total, counters)
  local f = fixture({ devices = live(job, total), records = { d1 = { job = { jobId = "j1", startedAt = 1, counters = counters } } } })
  return f.handlers.command("device_status", {}).devices[1].startedJob
end

t.it("counts a job started through CoCoCo", function()
  t.expect(started("j1", 954, { ["0"] = 900 }).done):eq(54)
  t.expect(started("j1", 954, { ["0"] = 900 }).jobId):eq("j1")
  t.expect(started("j1", 954, { ["0"] = 900 }).active):eq(true)
end)

t.it("gives no job count it cannot stand behind", function()
  t.expect(started("j1", 954, nil).done):is_nil()
  t.expect(started("j1", 10, { ["0"] = 900 }).done):is_nil()
  t.expect(started("other", 954, { ["0"] = 900 })):is_nil()
end)

t.it("does not present a job the machine no longer reports as running", function()
  local job = started(nil, 954, { ["0"] = 900 })
  t.expect(job.jobId):eq("j1")
  t.expect(job.active):eq(false)
  t.expect(job.done):is_nil()
end)

t.it("never returns the password or token", function()
  local f = fixture({ devices = live("j1", 954) })
  for _, name in ipairs({ "list_devices", "device_status", "sync_now", "control_status", "start_job", "stop_job" }) do
    local text = json.encode(f.handlers.command(name, { device_id = "d1", job_id = "j1" }))
    t.expect(string.find(text, "s3cret", 1, true)):is_nil()
    t.expect(string.find(text, "t0ken", 1, true)):is_nil()
  end
  t.expect(f.calls.start[2].password):is_nil()
end)

-- The platform turns an unmarked empty table in an Action result into an object.
-- Encoding here does not show that, but a marked list refuses a string key.
local function is_list(value)
  value.probe = 1
  return not pcall(json.encode, value)
end

t.it("marks every list it returns, so that empty ones stay lists", function()
  local bare = { { deviceId = "d1", name = "Folder", status = "Down", counters = {} } }
  local result = fixture({ devices = bare }).handlers.command("device_status", {})
  t.expect(is_list(result.devices[1].counters)):eq(true)
  t.expect(is_list(result.devices)):eq(true)
  t.expect(is_list(result.problems)):eq(true)
  t.expect(is_list(fixture().handlers.command("sync_now", {}).problems)):eq(true)
  local listed = fixture().handlers.command("list_devices", {})
  t.expect(is_list(listed.devices)):eq(true)
  t.expect(is_list(listed.skipped)):eq(true)
end)
