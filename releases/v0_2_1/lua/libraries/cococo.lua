-- CoCoCo lookups, and the status and production writes, over GraphQL. A failed lookup raises: it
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

local FIND_JOB = [[
  query($number: String!) {
    listJobs(first: 2, filter: { jobNumber: { eq: $number } }) { edges { node { id } } }
  }
]]

local FIND_OPERATION = [[
  query($job: ID!, $workCenter: ID!) {
    listOperations(first: 2, filter: { jobId: { eq: $job }, requestedWorkCenterId: { eq: $workCenter } }) {
      edges { node { id } }
    }
  }
]]

local FIND_METRIC = [[
  query($name: String!, $workCenter: ID!) {
    listMetrics(first: 1, filter: { name: { eq: $name }, workCenterId: { eq: $workCenter } }) { edges { node { id } } }
  }
]]

local CREATE_METRIC = [[
  mutation($input: CreateMetricInput!) {
    createMetric(input: $input) {
      metric { id }
      errors { path message }
    }
  }
]]

local RECORD_PROGRESS = [[
  mutation($input: RecordProgressPointsInput!) {
    recordProgressPoints(input: $input) { errors { path message } }
  }
]]

local CREATE_REPORT = [[
  mutation($input: CreateProductionReportInput!) {
    createProductionReport(input: $input) {
      productionReport { id }
      errors { path message }
    }
  }
]]
-- Where CoCoCo reports that a final report was sent again with other content.
local CONFLICT_PATH = "source.revision"

local function ids(connection)
  local list = {}
  if type(connection) ~= "table" or type(connection.edges) ~= "table" then return list end
  for _, edge in ipairs(connection.edges) do table.insert(list, edge.node.id) end
  return list
end

local function only(list) return #list == 1 and list[1] or nil end

-- The one job with this number. Nil when none or several have it.
function M.find_job(number)
  local data, err = run(FIND_JOB, { number = number })
  if data == nil then error("icelink: job lookup failed: " .. tostring(err)) end
  return only(ids(data.listJobs))
end

-- The job's one operation on this work centre. Nil when it has none or several.
function M.operation_on(job_id, work_center_id)
  local data, err = run(FIND_OPERATION, { job = job_id, workCenter = work_center_id })
  if data == nil then error("icelink: operation lookup failed: " .. tostring(err)) end
  return only(ids(data.listOperations))
end

-- The ID of the work centre's metric with this name, made when there is none.
-- input is a CreateMetricInput.
function M.metric_id(input)
  local data, err = run(FIND_METRIC, { name = input.name, workCenter = input.workCenterId })
  if data == nil then error("icelink: metric lookup failed: " .. tostring(err)) end
  local found = ids(data.listMetrics)[1]
  if found ~= nil then return found end

  data, err = run(CREATE_METRIC, { input = input })
  local payload = data and data.createMetric or nil
  if type(payload) ~= "table" then error("icelink: metric " .. input.name .. " not created: " .. tostring(err)) end
  if type(payload.metric) ~= "table" or json.isnull(payload.metric) then
    error("icelink: metric " .. input.name .. " not created: " .. tostring(first_error(payload.errors)))
  end
  return payload.metric.id
end

-- Records one point for each of { metricId, value, timestamp }, in one request.
-- Returns why each refused metric was refused, by its ID.
function M.record_points(entries)
  local refused = {}
  if #entries == 0 then return refused end
  local parameters, fields, variables = {}, {}, {}
  for i, entry in ipairs(entries) do
    table.insert(parameters, "$i" .. i .. ": RecordMetricPointsInput!")
    table.insert(fields, "m" .. i .. ": recordMetricPoints(input: $i" .. i .. ") { errors { path message } }")
    variables["i" .. i] = { metricId = entry.metricId, points = { { value = entry.value, timestamp = entry.timestamp } } }
  end
  local document = "mutation(" .. table.concat(parameters, ", ") .. ") { " .. table.concat(fields, " ") .. " }"
  local data, err = run(document, variables)
  if data == nil then error("icelink: counts not recorded: " .. tostring(err)) end
  for i, entry in ipairs(entries) do
    local payload = data["m" .. i]
    if type(payload) ~= "table" or json.isnull(payload) then
      refused[entry.metricId] = "no payload returned"
    else
      refused[entry.metricId] = first_error(payload.errors)
    end
  end
  return refused
end

-- Returns true, or false and why the points were refused.
function M.record_progress(points)
  local data, err = run(RECORD_PROGRESS, { input = { points = points } })
  if data == nil then return false, err end
  local payload = data.recordProgressPoints
  if type(payload) ~= "table" or json.isnull(payload) then return false, "no payload returned" end
  local message = first_error(payload.errors)
  if message then return false, message end
  return true, nil
end

-- Returns "written", "conflict" (CoCoCo has another final version), "refused"
-- (it was read and turned down) or "failed" (it may not have arrived), and why. Sending a report again is safe: its source identifies it.
function M.create_report(input)
  local data, err = run(CREATE_REPORT, { input = input })
  if data == nil then return "failed", err end
  local payload = data.createProductionReport
  if type(payload) ~= "table" or json.isnull(payload) then return "failed", "no payload returned" end
  local message = first_error(payload.errors)
  if message == nil then return "written", nil end
  return payload.errors[1].path == CONFLICT_PATH and "conflict" or "refused", message
end

return M
