local t = require("test")
local subject = require("cococo.subject")

local function page(nodes, cursor)
  local edges = {}
  for i, node in ipairs(nodes) do edges[i] = { node = node } end
  return true, { data = { listWorkCenters = { edges = edges, pageInfo = { hasNextPage = cursor ~= nil, endCursor = cursor } } } }
end

t.it("maps work centres by either kind of external ID, over every page", function()
  local calls = 0
  t.mock.host("ctx.graphql.query"):using(function(_, variables)
    calls = calls + 1
    if calls == 1 then return page({ { id = "wcr_1", name = "One", externalId = "icelink:d1", externalIdentities = {} } }, "c1") end
    t.expect(variables.after):eq("c1")
    return page({ { id = "wcr_2", name = "Two", externalIdentities = { { externalId = "icelink:d2" } } } })
  end)
  local centers = subject.load().work_centers()
  t.expect(centers["icelink:d1"].id):eq("wcr_1")
  t.expect(centers["icelink:d2"].id):eq("wcr_2")
end)

t.it("reports an external ID on two work centres, but not twice on one", function()
  t.mock.host("ctx.graphql.query"):using(function()
    return page({
      { id = "wcr_1", externalId = "icelink:d1", externalIdentities = { { externalId = "icelink:d1" } } },
      { id = "wcr_2", externalId = "icelink:d2" },
      { id = "wcr_3", externalId = "icelink:d2" },
    })
  end)
  local _, duplicates = subject.load().work_centers()
  t.expect(duplicates["icelink:d1"]):is_nil()
  t.expect(duplicates["icelink:d2"]):eq(true)
end)

t.it("raises when work centres cannot be listed", function()
  t.mock.host("ctx.graphql.query"):using(function() return true, { errors = { { message = "denied" } } } end)
  t.expect(pcall(subject.load().work_centers)):eq(false)
end)

t.it("records a status and returns a refusal's message", function()
  local sent
  t.mock.host("ctx.graphql.query"):using(function(_, variables)
    sent = variables.input
    return true, { data = { recordWorkCenterStatusEvent = { event = { id = "e1" }, errors = {} } } }
  end)
  t.expect(subject.load().record_status({ status = "IDLE" })):eq(true)
  t.expect(sent.status):eq("IDLE")

  t.mock.host("ctx.graphql.query"):using(function()
    return true, { data = { recordWorkCenterStatusEvent = { errors = { { path = "status", message = "bad" } } } } }
  end)
  local ok, message = subject.load().record_status({ status = "IDLE" })
  t.expect(ok):eq(false)
  t.expect(message):eq("status: bad")
end)

local function answer(data)
  t.mock.host("ctx.graphql.query"):using(function() return true, { data = data } end)
  return subject.load()
end

local function nodes(list)
  local edges = {}
  for i, node in ipairs(list) do edges[i] = { node = node } end
  return { edges = edges }
end

t.it("finds a job only when one has the number", function()
  t.expect(answer({ listJobs = nodes({ { id = "job_1" } }) }).find_job("J")):eq("job_1")
  t.expect(answer({ listJobs = nodes({}) }).find_job("J")):is_nil()
  t.expect(answer({ listJobs = nodes({ { id = "a" }, { id = "b" } }) }).find_job("J")):is_nil()
  t.mock.host("ctx.graphql.query"):using(function() return false, "down" end)
  t.expect(pcall(subject.load().find_job, "J")):eq(false)
end)

t.it("finds an operation only when the job has one on the machine", function()
  t.expect(answer({ listOperations = nodes({ { id = "opr_1" } }) }).operation_on("j", "w")):eq("opr_1")
  t.expect(answer({ listOperations = nodes({ { id = "a" }, { id = "b" } }) }).operation_on("j", "w")):is_nil()
end)

t.it("uses a metric that exists and makes one that does not", function()
  local documents = {}
  local found = { { id = "mtc_1" } }
  t.mock.host("ctx.graphql.query"):using(function(document, variables)
    documents[#documents + 1] = { document, variables }
    if string.find(document, "listMetrics", 1, true) then return true, { data = { listMetrics = nodes(found) } } end
    return true, { data = { createMetric = { metric = { id = "mtc_2" }, errors = {} } } }
  end)
  local cococo = subject.load()
  local input = { name = "n", workCenterId = "wcr_1", kind = "COUNTER", unit = "COUNT" }
  t.expect(cococo.metric_id(input)):eq("mtc_1")
  t.expect(#documents):eq(1)
  found = {}
  t.expect(cococo.metric_id(input)):eq("mtc_2")
  t.expect(documents[3][2].input.name):eq("n")
end)

t.it("raises when a metric is refused", function()
  t.mock.host("ctx.graphql.query"):using(function(document)
    if string.find(document, "listMetrics", 1, true) then return true, { data = { listMetrics = nodes({}) } } end
    return true, { data = { createMetric = { errors = { { path = "name", message = "taken" } } } } }
  end)
  local ok, message = pcall(subject.load().metric_id, { name = "n", workCenterId = "w" })
  t.expect(ok):eq(false)
  t.expect(string.find(tostring(message), "taken", 1, true) ~= nil):eq(true)
end)

t.it("records every metric's point in one request and names the refused ones", function()
  local calls, sent = 0, nil
  t.mock.host("ctx.graphql.query"):using(function(_, variables)
    calls, sent = calls + 1, variables
    return true, { data = { m1 = { errors = {} }, m2 = { errors = { { path = "metricId", message = "metric not found" } } } } }
  end)
  local refused = subject.load().record_points({ { metricId = "a", value = 1, timestamp = "t" }, { metricId = "b", value = 2, timestamp = "t" } })
  t.expect(calls):eq(1)
  t.expect(sent.i1.metricId):eq("a")
  t.expect(sent.i2.points[1].value):eq(2)
  t.expect(refused.a):is_nil()
  t.expect(refused.b):eq("metricId: metric not found")
end)

t.it("raises when no point could be sent, and asks nothing without points", function()
  t.mock.host("ctx.graphql.query"):using(function() return false, "down" end)
  t.expect(pcall(subject.load().record_points, { { metricId = "a", value = 1 } })):eq(false)
  t.expect(table.isempty(subject.load().record_points({}))):eq(true)
end)

t.it("tells a written report from a conflict and a failure", function()
  t.expect((answer({ createProductionReport = { productionReport = { id = "prr_1" }, errors = {} } }).create_report({}))):eq("written")
  t.expect((answer({ createProductionReport = { errors = { { path = "source.revision", message = "differs" } } } }).create_report({}))):eq("conflict")
  local outcome, message = answer({ createProductionReport = { errors = { { path = "jobId", message = "gone" } } } }).create_report({})
  t.expect(outcome):eq("refused")
  t.expect(message):eq("jobId: gone")
  t.mock.host("ctx.graphql.query"):using(function() return false, "down" end)
  t.expect((subject.load().create_report({}))):eq("failed")
end)

t.it("says why progress was refused", function()
  local ok, message = answer({ recordProgressPoints = { errors = { { message = "no" } } } }).record_progress({ {} })
  t.expect(ok):eq(false)
  t.expect(message):eq("no")
  t.expect((answer({ recordProgressPoints = { errors = {} } }).record_progress({ {} }))):eq(true)
end)
