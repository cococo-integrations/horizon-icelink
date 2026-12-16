local t = require("test")
local subject = require("cococo.subject")

local HOUR = 3600000
local READ = { method = "GET", path = "/devices/speeds/period", query = { unit = "1" } }

local function reply(status, body)
  return true, { status = status, headers = {}, body = body }
end

-- options: token, age (ms), password. respond(request) answers everything but
-- the login, which hands out fresh-1, fresh-2, …
local function fixture(options, respond, login_reply)
  local f = { logins = {}, sent = {}, saved = nil }
  local config = { accountId = "ACME", username = "op", utcOffsetMinutes = 60, daylightSaving = "eu",
    password = options.password or "p&ss word" }
  if options.no_password then config.password = nil end
  t.mock.host("ctx.config.get"):using(function(key, default)
    local value = config[key]
    if value == nil then return true, default end
    return true, value
  end)
  local stored = options.token and { token = options.token, obtainedAt = time.now():epoch_millis() - (options.age or 0) } or nil
  t.mock.host("ctx.script.load"):using(function(name)
    if name == "clock" then return { local_time = function() return "2026-12-16 21:31:39.109" end } end
    return {
      token = function() return stored end,
      save_token = function(token, at) stored = { token = token, obtainedAt = at } f.saved = stored end,
    }
  end)
  t.mock.host("ctx.device.http"):using(function(device, request)
    f.device = device
    if request.path == "/auth/access_token" then
      f.logins[#f.logins + 1] = request
      if login_reply then return login_reply() end
      return reply(200, '{"access_token":"fresh-' .. #f.logins .. '","error_no":0,"error_message":""}')
    end
    f.sent[#f.sent + 1] = request
    return respond(request, #f.sent)
  end)
  f.http = subject.load()
  return f
end

local function fine() return reply(200, '{"error":0,"error_code":0,"device_num":1}') end

t.it("logs in with a form-encoded body", function()
  local f = fixture({}, fine)
  f.http.request(READ)
  local login = f.logins[1]
  t.expect(f.device):eq("icelink")
  t.expect(login.method):eq("POST")
  t.expect(login.headers["Content-Type"]):eq("application/x-www-form-urlencoded")
  local form = url.decode_query(login.body)
  t.expect(form.account_id):eq("ACME")
  t.expect(form.user):eq("op")
  t.expect(form.password):eq("p&ss word")
  t.expect(form.appli_version):eq("1.0.0")
  t.expect(form.schedule_mode):eq("no_overtake")
  t.expect(form.now):eq("2026-12-16 21:31:39.109")
end)

t.it("sends the token and decodes the answer", function()
  local f = fixture({}, fine)
  local result = f.http.request(READ)
  t.expect(f.sent[1].headers.Authorization):eq("Bearer fresh-1")
  t.expect(result.ok):eq(true)
  t.expect(result.sent):eq(true)
  t.expect(result.status):eq(200)
  t.expect(result.body.device_num):eq(1)
  t.expect(f.saved.token):eq("fresh-1")
end)

t.it("sends a JSON body", function()
  local f = fixture({ token = "kept" }, fine)
  f.http.request({ method = "POST", path = "/devices/status", json = { device_id = { "d1" } } })
  t.expect(f.sent[1].headers["Content-Type"]):eq("application/json")
  t.expect(json.decode(f.sent[1].body).device_id[1]):eq("d1")
end)

t.it("reuses a token younger than 12 hours", function()
  local f = fixture({ token = "kept", age = 11 * HOUR }, fine)
  f.http.request(READ)
  t.expect(#f.logins):eq(0)
  t.expect(f.sent[1].headers.Authorization):eq("Bearer kept")
end)

t.it("renews a token older than 12 hours", function()
  local f = fixture({ token = "kept", age = 13 * HOUR }, fine)
  f.http.request(READ)
  t.expect(#f.logins):eq(1)
  t.expect(f.sent[1].headers.Authorization):eq("Bearer fresh-1")
end)

t.it("logs in again once on HTTP 401", function()
  local f = fixture({ token = "kept" }, function(_, n)
    if n == 1 then return reply(401, "") end
    return fine()
  end)
  t.expect(f.http.request(READ).ok):eq(true)
  t.expect(#f.logins):eq(1)
  t.expect(#f.sent):eq(2)
end)

t.it("logs in again once on code 101 and then gives up", function()
  local f = fixture({ token = "kept" }, function() return reply(200, '{"error_no":1,"error_code":101}') end)
  local result = f.http.request(READ)
  t.expect(result.ok):eq(false)
  t.expect(result.code):eq(101)
  t.expect(#f.logins):eq(1)
  t.expect(#f.sent):eq(2)
end)

t.it("treats error and error_no alike as failure under HTTP 200", function()
  for _, field in ipairs({ "error", "error_no" }) do
    local f = fixture({ token = "kept" }, function()
      return reply(200, '{"' .. field .. '":1,"error_code":500,"error_message":""}')
    end)
    local result = f.http.request(READ)
    t.expect(result.ok):eq(false)
    t.expect(result.sent):eq(true)
    t.expect(result.code):eq(500)
    t.expect(string.find(result.message, "Device does not exist", 1, true) ~= nil):eq(true)
  end
end)

t.it("reports a refused login as not sent, without credentials", function()
  local f = fixture({ password = "s3cret" }, fine, function()
    return reply(400, '{"access_token":"","error_no":1,"error_message":"invalid_grant"}')
  end)
  local result = f.http.request(READ)
  t.expect(result.ok):eq(false)
  t.expect(result.sent):eq(false)
  t.expect(#f.sent):eq(0)
  t.expect(string.find(result.message, "invalid_grant", 1, true) ~= nil):eq(true)
  t.expect(string.find(json.encode(result), "s3cret", 1, true)):is_nil()
end)

t.it("raises before any request when the password was never set", function()
  local f = fixture({ no_password = true }, fine)
  local ok, message = pcall(f.http.request, READ)
  t.expect(ok):eq(false)
  t.expect(string.find(tostring(message), "password", 1, true) ~= nil):eq(true)
  t.expect(#f.logins + #f.sent):eq(0)
end)

t.it("reports a transport failure as sent with no status", function()
  local f = fixture({ token = "kept" }, function() return false, "timeout" end)
  local result = f.http.request(READ)
  t.expect(result.ok):eq(false)
  t.expect(result.sent):eq(true)
  t.expect(result.status):is_nil()
end)

t.it("keeps the status of a rate-limited answer", function()
  local f = fixture({ token = "kept" }, function() return reply(429, "Please wait a while and try again.") end)
  local result = f.http.request(READ)
  t.expect(result.ok):eq(false)
  t.expect(result.status):eq(429)
end)

t.it("does not call an unreadable answer a success", function()
  local f = fixture({ token = "kept" }, function() return reply(200, "<html>") end)
  local result = f.http.request(READ)
  t.expect(result.ok):eq(false)
  t.expect(result.sent):eq(true)
end)

t.it("treats a transport that raises like one that fails", function()
  local f = fixture({ token = "kept" }, function() error("hostCallTimeout") end)
  local result = f.http.request(READ)
  t.expect(result.ok):eq(false)
  t.expect(result.sent):eq(true)
  t.expect(result.status):is_nil()
end)

t.it("waits only as long as asked, and 10 seconds for a login", function()
  local f = fixture({}, fine)
  f.http.request({ method = "GET", path = "/x", timeoutMs = 8000 })
  t.expect(f.logins[1].timeoutMs):eq(10000)
  t.expect(f.sent[1].timeoutMs):eq(8000)
  f.http.request(READ)
  t.expect(f.sent[2].timeoutMs):eq(20000)
end)
