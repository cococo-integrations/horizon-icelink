-- Records what machines make: their counter and speed as metrics, progress
-- during a run, and one production report when a run ends.
--
-- A report belongs to the machine's work centre. No job is ever created: iCE
-- LiNK gives a job ID at most, never the quantity ordered. A job that already
-- has that number in CoCoCo is linked.

local M = {}

local EXTERNAL_PREFIX = "icelink:"
local COUNTER = "0"
local OFF = "Down"
-- Reports wait here while CoCoCo refuses them.
local MAX_PENDING = 50

local function load(name) return ctx.script.load(name) end

local function metric(device, center, kind)
  local name = device.name or device.deviceId
  if kind == "total" then
    return {
      name = "icelink_" .. device.deviceId .. "_total",
      displayName = name .. " total",
      description = load("counters").label(device.name, COUNTER) .. ", as the machine counts it.",
      kind = "COUNTER",
      unit = "COUNT",
      workCenterId = center.id,
    }
  end
  return {
    name = "icelink_" .. device.deviceId .. "_speed",
    displayName = name .. " speed",
    description = "Speed as iCE LiNK gives it. Its specification names no unit.",
    kind = "GAUGE",
    unit = "NONE",
    workCenterId = center.id,
  }
end

-- The CoCoCo job and operation for an iCE LiNK job ID, as { number, jobId?, operationId? }.
local function link(number, center)
  local found = { number = number }
  found.jobId = load("cococo").find_job(number)
  if found.jobId ~= nil then found.operationId = load("cococo").operation_on(found.jobId, center.id) end
  return found
end

-- Takes in one reading and saves it, with any ended runs, before anything is
-- sent: a failure later on loses no report.
local function follow(device, at, problems)
  local state = load("state")
  local record, ended, pace = load("runs").update(state.run(device.deviceId), {
    ms = at.ms,
    count = (device.counters or {})[COUNTER],
    running = device.status == "Running",
    jobId = device.jobId,
  })
  if #ended > 0 then
    local pending = {}
    for _, run in ipairs(record.pending or {}) do table.insert(pending, run) end
    for _, run in ipairs(ended) do table.insert(pending, run) end
    while #pending > MAX_PENDING do
      table.remove(pending, 1)
      table.insert(problems, "device " .. device.deviceId .. ": an unsent run was dropped, " .. MAX_PENDING .. " are waiting")
    end
    record.pending = pending
  end
  state.save_run(device.deviceId, record)
  return record, pace
end

local function measure(machine, at, points)
  local device, record = machine.device, machine.record
  local values = { total = device.counters[COUNTER] }
  if device.speed ~= nil and device.speed > 0 then values.speed = device.speed end
  local known = record.ids or {}
  local ids = { total = known.total, speed = known.speed }
  local found = false
  for _, kind in ipairs({ "total", "speed" }) do
    if values[kind] ~= nil then
      if ids[kind] == nil then
        ids[kind] = load("cococo").metric_id(metric(device, machine.center, kind))
        found = true
      end
      table.insert(points, { metricId = ids[kind], value = values[kind], timestamp = at.iso, machine = machine, kind = kind })
    end
  end
  if found then
    record.ids = ids
    load("state").save_run(device.deviceId, record)
  end
end

local function progress(machine, at)
  local device, record = machine.device, machine.record
  local run = record.run
  local point = {
    workCenterId = machine.center.id,
    phase = load("status_mapping").build(device, machine.center.id, at.iso).toPhase,
    goodCount = run.toCount - run.fromCount,
    countUnit = "COUNT",
    source = "API",
    timestamp = at.iso,
  }
  if machine.pace ~= nil then
    point.speed = machine.pace
    point.speedUnit = "UNITS_PER_MINUTE"
  end
  if run.jobId ~= nil then
    if record.link == nil or record.link.number ~= run.jobId then
      record.link = link(run.jobId, machine.center)
      load("state").save_run(device.deviceId, record)
    end
    point.jobId = record.link.jobId
    point.operationId = record.link.operationId
  end
  return point
end

local function report(machine, run)
  local device = machine.device
  local input = {
    name = device.name or device.deviceId,
    workCenterId = machine.center.id,
    startedAt = time.fromepoch(run.from):format(),
    endedAt = time.fromepoch(run.to):format(),
    -- What the machine counted. iCE LiNK's live status has no waste, so
    -- wasteCount is left out, which CoCoCo reads as unknown.
    goodCount = run.count,
    countUnit = "COUNT",
    isFinal = true,
    source = { series = "icelink:run:" .. device.deviceId .. ":" .. string.format("%.0f", run.from), revision = "1" },
    metadata = { machineTotal = true, counter = load("counters").label(device.name, COUNTER), partial = run.partial == true },
  }
  if run.jobId ~= nil then
    local found = link(run.jobId, machine.center)
    input.jobId = found.jobId
    input.operationId = found.operationId
    if found.jobId == nil then
      -- Not final, so that it can still be linked to its job.
      input.isFinal = false
      input.groupingKeys = { { key = "icelink_job_id", value = run.jobId } }
    end
  end
  return input
end

-- Sends waiting reports, oldest first, up to the first that fails.
local function send_reports(machine)
  local record, failed = machine.record, nil
  local waiting = {}
  for _, run in ipairs(record.pending) do
    if failed == nil then
      local ran, outcome, message = pcall(function() return load("cococo").create_report(report(machine, run)) end)
      if not ran then
        failed = tostring(outcome)
      elseif outcome == "failed" then
        failed = tostring(message)
      end
    end
    if failed ~= nil then table.insert(waiting, run) end
  end
  if #waiting == 0 then record.pending = nil else record.pending = waiting end
  load("state").save_run(machine.device.deviceId, record)
  if failed ~= nil then error("run not reported yet: " .. failed) end
end

-- devices: as icelink.status returns them. centers, duplicates: as
-- cococo.work_centers returns them. at: { ms, iso }. Returns what went wrong. A
-- machine without one work centre of its own is skipped; sync.lua reports it.
function M.record(devices, centers, duplicates, at)
  local problems, machines, points, progress_points = {}, {}, {}, {}

  local function try(device, step)
    local ok, message = pcall(step)
    if not ok then table.insert(problems, "device " .. device.deviceId .. ": " .. tostring(message)) end
    return ok
  end

  for _, device in ipairs(devices) do
    local external_id = EXTERNAL_PREFIX .. device.deviceId
    local center = centers[external_id]
    if center ~= nil and duplicates[external_id] ~= true then
      try(device, function()
        local record, pace = follow(device, at, problems)
        table.insert(machines, { device = device, center = center, record = record, pace = pace })
      end)
    end
  end

  for _, machine in ipairs(machines) do
    if machine.device.status ~= OFF then
      try(machine.device, function() measure(machine, at, points) end)
      if machine.record.run ~= nil then
        try(machine.device, function() table.insert(progress_points, progress(machine, at)) end)
      end
    end
  end

  local sent, refused = pcall(function() return load("cococo").record_points(points) end)
  if not sent then
    table.insert(problems, tostring(refused))
  else
    for _, point in ipairs(points) do
      local why = refused[point.metricId]
      if why ~= nil then
        local device, record = point.machine.device, point.machine.record
        try(device, function()
          -- It may have been deleted: look it up or make it again next time.
          record.ids[point.kind] = nil
          -- An empty table would be stored as a list, which the schema refuses.
          if table.isempty(record.ids) then record.ids = nil end
          load("state").save_run(device.deviceId, record)
          error(point.kind .. " not recorded: " .. why)
        end)
      end
    end
  end

  if #progress_points > 0 then
    local ok, message = load("cococo").record_progress(progress_points)
    if not ok then table.insert(problems, "progress not recorded: " .. tostring(message)) end
  end

  for _, machine in ipairs(machines) do
    if machine.record.pending ~= nil then
      try(machine.device, function() send_reports(machine) end)
    end
  end
  return problems
end

return M
