-- What is kept between runs: the access token, and for each machine its count
-- for the day, the job started through CoCoCo and the production run it is in. A failed read raises: it is
-- not evidence that a record is missing.

local M = {}

local TOKEN_KEY = "token"
local TOKEN_SCHEMA = "token_state"
local DEVICE_SCHEMA = "device_state"
local RUN_SCHEMA = "run_state"

local function get(key, schema)
  local ok, record = ctx.store.get(key, schema)
  if not ok then error("icelink: cannot read state " .. schema .. "/" .. key .. ": " .. tostring(record)) end
  if type(record) ~= "table" or type(record.data) ~= "table" then return nil end
  return record.data
end

local function put(key, data, schema)
  local ok, err = ctx.store.put(key, data, schema)
  if not ok then error("icelink: cannot write state " .. schema .. "/" .. key .. ": " .. tostring(err)) end
end

-- { token, obtainedAt } or nil.
function M.token() return get(TOKEN_KEY, TOKEN_SCHEMA) end

function M.save_token(token, ms) put(TOKEN_KEY, { token = token, obtainedAt = ms }, TOKEN_SCHEMA) end

-- { day?, firstAt?, first?, last?, partial?, job? }, empty when never saved.
function M.device(id) return get(id, DEVICE_SCHEMA) or {} end

function M.save_device(id, record) put(id, record, DEVICE_SCHEMA) end

-- { at?, count?, run?, pending?, ids?, link? }, empty when never saved. Kept
-- apart from the device record, which starting and stopping a job also writes.
function M.run(id) return get(id, RUN_SCHEMA) or {} end

function M.save_run(id, record) put(id, record, RUN_SCHEMA) end

return M
