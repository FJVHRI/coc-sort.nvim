-- Optional native daemon. Blink's default comparator does not call it.
local M = {}
local cfg = { timeout_ms = 10, max_restarts = 3 }
local job, restarts, next_id = nil, 0, 1
local reply, active, partial = nil, nil, ""

local function handle(line)
  if not active then return end
  local id, count = line:match("^R\t(%d+)\t(%d+)$")
  if id and tonumber(id) == active.id then
    count = tonumber(count)
    reply = { want = count, indices = {}, seen = {}, error = count > active.size }
    return
  end
  id = line:match("^X\t(%d+)")
  if id and tonumber(id) == active.id then reply = { error = true }; return end
  local index = tonumber(line:match("^I\t(%d+)$"))
  if index and reply and not reply.error then
    if index >= active.size or reply.seen[index] or #reply.indices >= reply.want then
      reply.error = true
    else
      reply.seen[index] = true
      reply.indices[#reply.indices + 1] = index + 1
    end
  end
end

function M._on_stdout(data)
  if not data or #data == 0 then return end
  partial = partial .. data[1]
  for i = 2, #data do
    handle(partial:gsub("\r$", ""))
    partial = data[i]
  end
end

local function stop()
  if job then
    local old = job
    job = nil
    pcall(vim.fn.jobstop, old)
  end
  partial = ""
end

local function start()
  if job then return true end
  if restarts >= cfg.max_restarts or not cfg.path or vim.fn.executable(cfg.path) ~= 1 then return false end
  local ok, id = pcall(vim.fn.jobstart, { cfg.path }, {
    stdin = "pipe",
    on_stdout = function(source, data) if source == job then M._on_stdout(data) end end,
    on_exit = function(source)
      if source == job then job = nil; partial = ""; restarts = restarts + 1 end
    end,
  })
  if not ok or not id or id <= 0 then return false end
  job = id
  return true
end

local function clean(value) return tostring(value or ""):gsub("[\t\r\n]", " ") end

function M.rank(rows, input)
  if active or not start() then return nil end
  local id = next_id
  next_id = next_id + 1
  active, reply = { id = id, size = #rows }, nil
  local lines = {}
  for i, row in ipairs(rows) do
    lines[i] = ("P\t%d\t%.3f\t%s\t%s"):format(row.priority or 100, row.bonus or 0, clean(row.sort), clean(row.ltext))
  end
  lines[#lines + 1] = "E"
  lines[#lines + 1] = ("Q\t%d\t%d\t%s"):format(id, #rows, clean(input))
  local ok, sent = pcall(vim.fn.chansend, job, table.concat(lines, "\n") .. "\n")
  local result
  if ok and sent and sent > 0 then
    local waited, done = pcall(vim.wait, cfg.timeout_ms, function()
      return job == nil or (reply ~= nil and (reply.error or #reply.indices == reply.want))
    end, 1)
    if waited and done and job and reply and not reply.error and #reply.indices == reply.want then
      result = reply.indices
    end
  end
  active, reply = nil, nil
  if not result then
    if job then restarts = restarts + 1 end
    stop()
  end
  return result
end

function M.setup(opts)
  opts = opts or {}
  if cfg.path ~= opts.path then stop(); restarts = 0 end
  cfg = vim.tbl_extend("force", cfg, opts)
  return M
end
function M.config() return vim.deepcopy(cfg) end
function M.stats() return { running = job ~= nil, restarts = restarts } end
function M.reset() stop(); restarts = 0 end
return M
