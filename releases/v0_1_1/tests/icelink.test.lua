local t = require("test")
local subject = require("cococo.subject")

local CONFIG = { utcOffsetMinutes = 60, daylightSaving = "eu", deviceIds = "" }

-- respond(op, n) answers the nth request.
local function fixture(respond)
  local f = { ops = {} }
  t.mock.host("ctx.script.load"):using(function(name)
    if name == "clock" then return { local_time = function() return "2026-12-16 21:31:39.109" end } end
    return { request = function(op)
      f.ops[#f.ops + 1] = op
      if respond then return respond(op, #f.ops) end
      return { sent = true, ok = true, status = 200, body = { device_num = 0, device_status = {} } }
    end }
  end)
  f.icelink = subject.load()
  return f
end

local function answer(devices)
  return { sent = true, ok = true, status = 200, body = { device_num = #devices, device_status = devices } }
end

local function ids(count)
  local list = {}
  for i = 1, count do list[i] = "d" .. i end
  return list
end

t.it("discovers devices through the speeds endpoint and skips one with no ID", function()
  local f = fixture(function()
    return answer({ { device_id = "d1", name = "Folder" }, { device_id = "", name = "Nameless" } })
  end)
  local found = f.icelink.devices(CONFIG)
  local op = f.ops[1]
  t.expect(op.method .. " " .. op.path):eq("GET /devices/speeds/period")
  t.expect(tostring(op.query.unit)):eq("1")
  t.expect(op.query.localeId):eq("en-US")
  t.expect(op.query.device_id):is_nil()
  t.expect(#found.devices):eq(1)
  t.expect(found.devices[1].deviceId):eq("d1")
  t.expect(found.devices[1].name):eq("Folder")
  t.expect(#found.skipped):eq(1)
  t.expect(found.skipped[1].name):eq("Nameless")
end)

t.it("uses configured device IDs without a request", function()
  local f = fixture()
  local found = f.icelink.devices({ deviceIds = " d1, d2 ,,d1" })
  t.expect(#f.ops):eq(0)
  t.expect(#found.devices):eq(2)
  t.expect(found.devices[2].deviceId):eq("d2")
end)

t.it("returns the failed result when discovery fails", function()
  local f = fixture(function() return { sent = true, ok = false, status = 429, message = "limited" } end)
  local found, failed = f.icelink.devices(CONFIG)
  t.expect(found):is_nil()
  t.expect(failed.status):eq(429)
end)

t.it("asks for at most 20 devices a call", function()
  local f = fixture()
  f.icelink.status(ids(21))
  t.expect(#f.ops):eq(2)
  t.expect(f.ops[1].method .. " " .. f.ops[1].path):eq("POST /devices/status")
  t.expect(#f.ops[1].json.device_id):eq(20)
  t.expect(#f.ops[2].json.device_id):eq(1)
end)

t.it("reads a device and drops empty values", function()
  local f = fixture(function()
    return answer({ { device_id = "d1", name = "Folder", category = "F", status = "Down", error_no = json.null(),
      life_counts = { ["0"] = 97925, ["1"] = 0 }, job_id = "", speed = 0 } })
  end)
  local device = f.icelink.status({ "d1" }).devices[1]
  t.expect(device.deviceId):eq("d1")
  t.expect(device.status):eq("Down")
  t.expect(device.errorNo):is_nil()
  t.expect(device.jobId):is_nil()
  t.expect(device.speed):eq(0)
  t.expect(device.counters["0"]):eq(97925)
  t.expect(device.counters["1"]):eq(0)
end)

t.it("carries on after one batch fails", function()
  local f = fixture(function(_, n)
    if n == 1 then return { sent = true, ok = false, status = 200, code = 500, message = "Device does not exist" } end
    return answer({ { device_id = "d21", name = "Last", status = "Running", life_counts = {} } })
  end)
  local result = f.icelink.status(ids(21))
  t.expect(#result.devices):eq(1)
  t.expect(#result.problems):eq(1)
  t.expect(result.stopped):is_nil()
end)

t.it("stops at the first rate-limited batch", function()
  local f = fixture(function() return { sent = true, ok = false, status = 429, message = "limited" } end)
  local result = f.icelink.status(ids(21))
  t.expect(#f.ops):eq(1)
  t.expect(result.stopped):eq("rate_limited")
end)

t.it("starts a job with an encoded path and only the documented details", function()
  local f = fixture()
  f.icelink.start("d1", "Prüf job 1", { paper = "Coated", page_numbers = 4, job_memory_number = 7 }, CONFIG)
  local op = f.ops[1]
  t.expect(op.method):eq("PUT")
  t.expect(op.path):eq("/devices/d1/barcode/Pr%C3%BCf%20job%201/start_operation")
  t.expect(op.json.paper):eq("Coated")
  t.expect(op.json.page_numbers):eq(4)
  t.expect(op.json.job_memory_number):is_nil()
  t.expect(op.json.request_date):eq("2026-12-16 21:31:39.109")
end)

t.it("stops a job as the operator", function()
  local f = fixture()
  f.icelink.stop("d1", "j1", { operatorId = "op1" }, CONFIG)
  local op = f.ops[1]
  t.expect(op.method .. " " .. op.path):eq("PUT /devices/d1/barcode/j1/end_operation")
  t.expect(#op.json.users):eq(1)
  t.expect(op.json.users[1]):eq("op1")
  t.expect(op.json.ok):is_nil()
  t.expect(op.json.request_date):eq("2026-12-16 21:31:39.109")
end)

t.it("sends corrected counts only as a pair", function()
  local f = fixture()
  f.icelink.stop("d1", "j1", { operatorId = "op1", ok = 10, ng = 0 }, CONFIG)
  t.expect(f.ops[1].json.ok):eq(10)
  t.expect(f.ops[1].json.ng):eq(0)
  t.expect(pcall(f.icelink.stop, "d1", "j1", { operatorId = "op1", ok = 10 }, CONFIG)):eq(false)
  t.expect(#f.ops):eq(1)
end)

t.it("refuses IDs that cannot be a path segment, before any request", function()
  local f = fixture()
  for _, id in ipairs({ "", "a/b", ".", ".." }) do
    t.expect(pcall(f.icelink.start, id, "j1", nil, CONFIG)):eq(false)
    t.expect(pcall(f.icelink.stop, "d1", id, { operatorId = "op1" }, CONFIG)):eq(false)
  end
  t.expect(#f.ops):eq(0)
end)

t.it("passes on how long to wait for a status", function()
  local f = fixture()
  f.icelink.status({ "d1" }, 8000)
  t.expect(f.ops[1].timeoutMs):eq(8000)
end)
