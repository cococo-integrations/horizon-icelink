-- CoCoCo lookups and the status write, over GraphQL. A failed lookup raises: it
-- is not evidence that a record is missing.

local M = {}

-- Every work centre with its external identities. Looking one up by external
-- ID, an integration sees only identities it created itself, so work centres
-- declared in configuration are found by listing.
local LIST_WORK_CENTERS = [[
  query($after: String) {
    listWorkCenters(first: 100, after: $after) {
      edges { node { id name externalId externalIdentities { externalId } } }
      pageInfo { hasNextPage endCursor }
    }
  }
]]
-- Bounds a listing that never ends.
local MAX_PAGES = 50

local RECORD_STATUS = [[
  mutation($input: RecordWorkCenterStatusEventInput!) {
    recordWorkCenterStatusEvent(input: $input) {
      event { id }
      errors { path message }
    }
  }
]]

local function first_error(errors)
  if type(errors) ~= "table" or #errors == 0 then return nil end
  local first = errors[1]
  if type(first.path) == "string" and first.path ~= "" then return first.path .. ": " .. tostring(first.message) end
  return tostring(first.message)
end

-- Returns (data, nil) or (nil, message).
local function run(document, variables)
  local ok, result = ctx.graphql.query(document, variables)
  if not ok then return nil, tostring(result) end
  local message = first_error(result.errors)
  if message then return nil, message end
  if type(result.data) ~= "table" or json.isnull(result.data) then return nil, "no data returned" end
  return result.data, nil
end

local function external_ids(node)
  local ids = {}
  if type(node.externalId) == "string" then ids[node.externalId] = true end
  if type(node.externalIdentities) == "table" and not json.isnull(node.externalIdentities) then
    for _, identity in ipairs(node.externalIdentities) do
      if type(identity.externalId) == "string" then ids[identity.externalId] = true end
    end
  end
  return ids
end

-- Returns { [external ID] = { id, name } } and the external IDs found on more
-- than one work centre, as a set.
function M.work_centers()
  local centers, duplicates, after = {}, {}, nil
  for _ = 1, MAX_PAGES do
    local variables = {}
    if after ~= nil then variables.after = after end
    local data, err = run(LIST_WORK_CENTERS, variables)
    if data == nil then error("icelink: work centre listing failed: " .. tostring(err)) end
    local page = data.listWorkCenters
    if type(page) ~= "table" or type(page.edges) ~= "table" then error("icelink: work centre listing returned no page") end
    for _, edge in ipairs(page.edges) do
      for id in pairs(external_ids(edge.node)) do
        if centers[id] ~= nil then duplicates[id] = true end
        centers[id] = { id = edge.node.id, name = edge.node.name }
      end
    end
    local info = page.pageInfo
    if type(info) ~= "table" or info.hasNextPage ~= true then return centers, duplicates end
    after = info.endCursor
  end
  error("icelink: more than " .. MAX_PAGES .. " pages of work centres")
end

-- Returns true, or false and why it was refused.
function M.record_status(input)
  local data, err = run(RECORD_STATUS, { input = input })
  if data == nil then return false, err end
  local payload = data.recordWorkCenterStatusEvent
  if type(payload) ~= "table" or json.isnull(payload) then return false, "no payload returned" end
  local message = first_error(payload.errors)
  if message then return false, message end
  return true, nil
end

return M
