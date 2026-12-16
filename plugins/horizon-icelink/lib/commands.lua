-- Dependencies are injected so argument handling and failure reporting can be
-- tested without running live integration Actions.
return function(api, emit)
  local INTEGRATION_ID = "com.wearecococo.horizon-icelink"
  local commands = {}

  local instance_query = [[query IcelinkInstance($id: IntegrationInstanceID!) {
    getIntegrationInstance(id: $id) { id name integrationId version status }
  }]]
  local discovery = [[query IcelinkInstances($after: String) {
    listIntegrationInstances(first: 100, after: $after) {
      edges { node { id name integrationId version status } }
      pageInfo { hasNextPage endCursor }
    }
  }]]
  local mutation = [[mutation IcelinkAction($input: RunIntegrationActionInput!) {
    runIntegrationAction(input: $input) { result errors { path message } }
  }]]

  local function instances()
    local matches, seenPages = {}, {}
    local after = json.null()
    while true do
      local page = api(discovery, { after = after }).listIntegrationInstances
      if type(page) ~= "table" or type(page.edges) ~= "table" or type(page.pageInfo) ~= "table" then
        error("Instance discovery returned no valid page; supply an explicit igi_... ID")
      end
      for _, edge in ipairs(page.edges) do
        local node = edge.node
        if type(node) == "table" and node.integrationId == INTEGRATION_ID then matches[#matches + 1] = node end
      end
      if page.pageInfo.hasNextPage ~= true then return matches end
      local next_page = page.pageInfo.endCursor
      if type(next_page) ~= "string" or next_page == "" or seenPages[next_page] then
        error("Instance discovery pagination did not advance; supply an explicit igi_... ID")
      end
      seenPages[next_page] = true
      after = next_page
    end
  end

  local function instance(id)
    if id == nil then
      local matches = instances()
      if #matches == 0 then error("No Horizon iCE LiNK instance found in the selected environment") end
      if #matches > 1 then
        local choices = {}
        for _, value in ipairs(matches) do
          choices[#choices + 1] = tostring(value.name) .. " (" .. value.id .. ", " .. tostring(value.status) .. ")"
        end
        error("Several Horizon iCE LiNK instances found; give an instance ID first: " .. table.concat(choices, "; "))
      end
      return matches[1]
    end
    local value = api(instance_query, { id = id }).getIntegrationInstance
    if value == nil or json.isnull(value) then error("Integration instance not found: " .. id) end
    if value.integrationId ~= INTEGRATION_ID then error("Selected instance is not a Horizon iCE LiNK integration") end
    return value
  end

  -- Splits an optional leading igi_... instance ID from the other arguments.
  local function split(...)
    local args = { ... }
    if type(args[1]) == "string" and string.match(args[1], "^igi_") then
      return args[1], args[2], args[3]
    end
    return nil, args[1], args[2]
  end

  local function object(raw, usage)
    if raw == nil then return json.object() end
    if type(raw) ~= "string" or not string.match(raw, "^%s*{") then error("Input must be a JSON object. " .. usage) end
    local ok, value = pcall(json.decode, raw)
    if not ok then error("Input is not valid JSON. " .. usage) end
    return value
  end

  local function run(id, name, input)
    local selected = instance(id)
    if selected.status ~= "ACTIVE" then
      error("Integration instance must be ACTIVE; current status: " .. tostring(selected.status))
    end
    local payload = api(mutation, { input = { instanceId = selected.id, name = name, input = input } }).runIntegrationAction
    if payload == nil or json.isnull(payload) then error("Action returned no payload") end
    if type(payload.errors) == "table" and #payload.errors > 0 then
      error("Action " .. name .. " failed: " .. json.encode(payload.errors))
    end
    local result = payload.result
    if result == nil then result = json.null() end
    emit(json.encode(result))
    return result
  end

  commands.instances = function() emit(json.encode(json.array(instances()))) end

  commands.status = function(...)
    local id = split(...)
    emit(json.encode(instance(id)))
  end

  -- The commands below only read from iCE LiNK. Starting and stopping a machine
  -- has no shortcut on purpose: use run with start_job or stop_job.
  local function simple(name)
    return function(...)
      local id = split(...)
      run(id, name, json.object())
    end
  end
  commands.devices = simple("list_devices")
  commands.sync = simple("sync_now")
  commands.control = simple("control_status")

  commands.live = function(...)
    local id, ids = nil, {}
    for i, value in ipairs({ ... }) do
      if i == 1 and type(value) == "string" and string.match(value, "^igi_") then id = value else ids[#ids + 1] = tostring(value) end
    end
    local input = json.object()
    if #ids > 0 then input.device_ids = ids end
    run(id, "device_status", input)
  end

  commands.run = function(...)
    local usage = "Usage: cococo horizon-icelink run [INSTANCE_ID] ACTION [JSON]"
    local id, name, raw = split(...)
    if type(name) ~= "string" or name == "" then error(usage) end
    run(id, name, object(raw, usage))
  end

  return commands
end
