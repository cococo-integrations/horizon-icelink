-- The one door to iCE LiNK: logs in with the instance's credentials, keeps the
-- token in the store and sends every request through the bound "icelink"
-- device. Section numbers refer to Horizon's "iCE LiNK Web API Specification",
-- 1.0.0-R27 (2024-12-06).

local M = {}

-- A run is ended after 60 seconds. A start takes a login, a counter reading (8
-- seconds, see control.lua) and the command; these leave room for all three.
local TIMEOUT_MS = 20000
local LOGIN_TIMEOUT_MS = 10000
-- 7-1: "Update the obtained token at least once a day."
local TOKEN_LIFE_MS = 12 * 60 * 60 * 1000
local TOKEN_REJECTED = 101

-- error_code values from the tables in 7-2 to 7-7.
local MEANINGS = {
  ["101"] = "Token is different from the designated one",
  ["102"] = "Required items are invalid",
  ["103"] = "Input value for the parameter is invalid",
  ["104"] = "Failed to export the file",
  ["105"] = "License is invalid",
  ["200"] = "Job does not exist",
  ["210"] = "Job is already in process",
  ["220"] = "Device is currently processing another job",
  ["230"] = "Job has not been started",
  ["400"] = "Connectable Edge not found",
  ["410"] = "Edge is not connected",
  ["420"] = "No response from Edge",
  ["499"] = "Communication error with Edge",
  ["500"] = "Device does not exist",
  ["501"] = "More than 20 devices were asked for",
  ["510"] = "Device is not connected",
  ["520"] = "The device's panel is not ready, or the device did not stop correctly",
  ["530"] = "No response from device",
  ["599"] = "Communication error with device",
  ["600"] = "Operator does not exist",
  ["610"] = "Job memory number does not exist in the device",
}

local function config(key, default)
  local _, value = ctx.config.get(key, default)
  return value
end

local function required(key, help)
  local value = config(key, "")
  if type(value) ~= "string" or value == "" then error("icelink: " .. help) end
  return value
end

local function text(value)
  if type(value) ~= "string" then return nil end
  local trimmed = string.trim(value)
  if trimmed == "" then return nil end
  return trimmed
end

local function decode(body)
  if type(body) ~= "string" or body == "" then return nil end
  local ok, value = pcall(json.decode, body)
  if ok and type(value) == "table" and not json.isnull(value) then return value end
  return nil
end

-- Section 6 names the failure flag error_no. The PDF's samples, and the live
-- device endpoints (7-6, 7-7), name it error. Either one marks a failure.
local function flagged(body)
  return (tonumber(body.error_no) or 0) ~= 0 or (tonumber(body.error) or 0) ~= 0
end

local function failure_message(status, code, body)
  local parts = {}
  if code ~= nil then
    table.insert(parts, (MEANINGS[tostring(code)] or "Unknown error") .. " (code " .. tostring(code) .. ")")
  end
  local said = body and text(body.error_message) or nil
  if said then table.insert(parts, said) end
  if #parts == 0 then
    if status == 429 then return "iCE LiNK is limiting requests (HTTP 429)" end
    table.insert(parts, "iCE LiNK gave no usable answer (HTTP " .. tostring(status) .. ")")
  end
  return table.concat(parts, ": ")
end

-- Sends one request. Returns { sent, ok, status?, code?, message?, body? }.
local function send(method, path, query, headers, payload, timeout)
  -- A call that overruns can raise instead of returning false. Either way the
  -- request may have arrived. The platform refuses pcall on its own functions, so
  -- the call is wrapped; the offline tests do not enforce that.
  local ran, ok, response = pcall(function()
    return ctx.device.http("icelink", {
      method = method,
      path = path,
      query = query or {},
      headers = headers,
      body = payload,
      timeoutMs = timeout,
    })
  end)
  if not ran or not ok then
    return { sent = true, ok = false, message = "no answer from iCE LiNK: " .. tostring(ran and response or ok) }
  end
  local status = response.status
  local body = decode(response.body)
  if status >= 200 and status < 300 and body ~= nil and not flagged(body) then
    return { sent = true, ok = true, status = status, body = body }
  end
  local code = body and tonumber(body.error_code) or nil
  if code == 0 then code = nil end
  return { sent = true, ok = false, status = status, code = code, body = body,
    message = failure_message(status, code, body) }
end

-- 7-1 Get the Access Token: POST /auth/access_token, form-encoded.
-- Seen live: a refused login is HTTP 400 with error_message "invalid_grant".
-- Returns (token, nil) or (nil, result), the result never carrying the body.
local function login()
  local password = required("password", "set the instance's password secret")
  local account = required("accountId", "accountId is not configured")
  local user = required("username", "username is not configured")
  local now = time.now():epoch_millis()
  local result = send("POST", "/auth/access_token", nil, {
    Accept = "application/json",
    ["Content-Type"] = "application/x-www-form-urlencoded",
  }, url.encode_query({
    account_id = account,
    user = user,
    password = password,
    appli_version = "1.0.0",
    schedule_mode = "no_overtake",
    now = ctx.script.load("clock").local_time(now, config("utcOffsetMinutes", 0), config("daylightSaving", "none")),
  }), LOGIN_TIMEOUT_MS)
  local token = result.ok and result.body and text(result.body.access_token) or nil
  if token == nil then
    return nil, { sent = false, ok = false, status = result.status, code = result.code,
      message = "login failed: " .. (result.message or "no access_token returned") }
  end
  ctx.script.load("state").save_token(token, now)
  return token, nil
end

local function stored_token()
  local record = ctx.script.load("state").token()
  if record == nil or type(record.token) ~= "string" or type(record.obtainedAt) ~= "number" then return nil end
  if time.now():epoch_millis() - record.obtainedAt >= TOKEN_LIFE_MS then return nil end
  return record.token
end

local function rejected(result) return result.status == 401 or result.code == TOKEN_REJECTED end

-- op: { method, path, query?, json?, timeoutMs? }. Returns a result as described at send.
-- sent = false means iCE LiNK certainly did not act on the request. A request
-- is sent a second time only when its token was rejected, which also means it
-- was not acted on. Raises only for missing configuration.
function M.request(op)
  local token = stored_token()
  local fresh = false
  if token == nil then
    local refused
    token, refused = login()
    if token == nil then return refused end
    fresh = true
  end

  local payload = nil
  if op.json ~= nil then payload = json.encode(op.json) end
  local function attempt(bearer)
    local headers = { Accept = "application/json", Authorization = "Bearer " .. bearer }
    if payload ~= nil then headers["Content-Type"] = "application/json" end
    return send(op.method, op.path, op.query, headers, payload, op.timeoutMs or TIMEOUT_MS)
  end

  local result = attempt(token)
  if rejected(result) and not fresh then
    local renewed, refused = login()
    if renewed == nil then return refused end
    result = attempt(renewed)
  end
  return result
end

return M
