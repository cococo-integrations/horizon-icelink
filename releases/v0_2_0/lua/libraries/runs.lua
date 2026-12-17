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

local function open(from, count, job_id)
  return { from = from, fromCount = count, to = from, toCount = count, idle = 0, jobId = job_id }
end

-- A run that made nothing is left to the status history.
local function close(run, partial, ended)
  local count = run.toCount - run.fromCount
  if count <= 0 then return end
  table.insert(ended, { from = run.from, to = run.to, count = count, partial = partial, jobId = run.jobId })
end

-- state: { at?, count?, run?, ... }, empty before the first reading.
-- reading: { ms, count?, running, jobId? }.
-- Returns the new state, the runs that ended, and the counter's rise per minute
-- since the last reading, or nil where that is not known.
function M.update(state, reading)
  local out, ended = copy(state), {}
  local at, ms, count = state.at, reading.ms, reading.count
  if at ~= nil and ms <= at then return out, ended, nil end
  if count == nil then
    if out.run ~= nil then close(out.run, true, ended) end
    out.run, out.at, out.count = nil, nil, nil
    return out, ended, nil
  end

  local run = state.run and copy(state.run) or nil
  local follows = at ~= nil and state.count ~= nil and ms - at <= GAP and count >= state.count
  if run ~= nil and not follows then
    close(run, true, ended)
    run = nil
  end

  local rose = follows and count > state.count
  if run ~= nil and run.jobId ~= nil and reading.jobId ~= nil and run.jobId ~= reading.jobId then
    close(run, false, ended)
    run = nil
  end

  if rose or reading.running then
    if run == nil then
      run = rose and open(at, state.count, reading.jobId) or open(ms, count, reading.jobId)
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
  if follows then pace = (count - state.count) / ((ms - at) / 60000) end
  return out, ended, pace
end

return M
