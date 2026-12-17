-- Finds runs in a machine's once-a-minute readings. iCE LiNK's live status has
-- no start or end of work, so a run is the time the machine says Running or
-- its life counter 0 rises. Times are accurate to about a minute. Nothing is
-- read or written here.

local M = {}

-- Missing readings for longer than this leave it unknown what happened.
local GAP = 5 * 60000
-- One quiet reading can fall between two sheets or books.
local QUIET_READINGS = 2

local function copy(from: { [string]: any }): { [string]: any }
  local out: { [string]: any } = {}
  for key, value in pairs(from) do out[key] = value end
  return out
end

-- partial: the start was missed, so the run was already going.
local function open(from, count, job_id, partial)
  return { from = from, fromCount = count, to = from, toCount = count, idle = 0, jobId = job_id, partial = partial or nil }
end

-- A run that made nothing is left to the status history.
local function close(run, partial, ended)
  local count = run.toCount - run.fromCount
  if count <= 0 then return end
  table.insert(ended, { from = run.from, to = run.to, count = count, partial = partial or run.partial == true, jobId = run.jobId })
end

-- state: { at?, count?, low?, run?, ... }, empty before the first reading. low
-- is a reading below the last one, not yet confirmed.
-- reading: { ms, count?, running, jobId? }.
-- Returns the new state, the runs that ended, and the counter's rise per minute
-- since the last reading, or nil where that is not known.
function M.update(state, reading)
  local out, ended = copy(state), {}
  local at, ms, count = state.at, reading.ms, reading.count
  if at ~= nil and ms <= at then return out, ended, nil end
  if count == nil then
    if out.run ~= nil then close(out.run, true, ended) end
    out.run, out.count, out.low, out.at = nil, nil, nil, ms
    return out, ended, nil
  end

  local run = state.run and copy(state.run) or nil
  local base_at, base = at, state.count
  local known = base_at ~= nil and base ~= nil
  local reset = false
  out.low = nil
  if known and count < base then
    -- One low reading may be a fault, and taking it for a reset would make the
    -- next good one look like a lifetime of output. A second one confirms it.
    if state.low == nil then
      out.low = { at = ms, count = count }
      return out, ended, nil
    end
    reset = true
    base_at, base = state.low.at, math.min(state.low.count, count)
  end

  local follows = known and ms - base_at <= GAP
  if run ~= nil and (reset or not follows) then
    close(run, true, ended)
    run = nil
  end

  local rose = follows and count > base
  if run ~= nil and run.jobId ~= nil and reading.jobId ~= nil and run.jobId ~= reading.jobId then
    close(run, false, ended)
    run = nil
  end

  if rose or reading.running then
    if run == nil then
      local missed = reset or not follows
      run = rose and open(base_at, base, reading.jobId, missed) or open(ms, count, reading.jobId, missed)
    end
    run.to, run.toCount, run.idle = ms, count, 0
    run.jobId = run.jobId or reading.jobId
  elseif run ~= nil then
    run.idle = run.idle + 1
    if run.idle >= QUIET_READINGS then
      close(run, false, ended)
      run = nil
    end
  end

  out.run, out.at, out.count = run, ms, count
  local pace = nil
  if follows then pace = (count - base) / ((ms - base_at) / 60000) end
  return out, ended, pace
end

return M
