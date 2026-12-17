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
