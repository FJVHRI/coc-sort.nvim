-- coc-sort 的 sortd 客户端：C 排序守护进程（coc 两进程模型）
--
-- Neovim 与排序引擎是两个进程，走 stdin/stdout 管道；守护进程崩溃/挂起
-- 不会影响编辑器，调用方自动退化为 Lua 兜底。
--
-- 协议（行式，TAB 分隔，LF 结束；与 nvim-coc-lite native/sortd.c 一致）：
--   P\t<priority>\t<bonus>\t<sort>\t<ltext>   候选行（可多行）
--   E                                        候选池结束
--   Q\t<id>\t<max>\t<input>                   查询
--   R\t<id>\t<count>                          响应头（count=0 表示无匹配）
--   I\t<index>                                0 起候选下标，按排名输出
--   X\t<id>                                   出错
local M = {}

local CFG = {
  path = nil, -- 由 coc-sort.init 注入（默认插件自带 native/sortd）
  timeout_ms = 10,
  max_restarts = 3,
}

local daemon = { job = nil, restarts = 0, next_id = 1 }
local reply = nil   -- 当前查询的响应：{ indices = {1-based 行号, 最优在前} }
local in_flight = false

local function dsend(lines)
  if not daemon.job then return false end
  local payload = table.concat(lines, "\n") .. "\n"
  local ok, written = pcall(vim.fn.chansend, daemon.job, payload)
  return ok and written and written > 0
end

local function handle_line(line)
  if line == "" then return end
  local kind = line:sub(1, 1)
  if kind == "R" then
    local id, count = line:match("^R\t(%d+)\t(%d+)")
    if not id or not count then return end
    reply = { id = tonumber(id), want = tonumber(count) or 0, indices = {} }
  elseif kind == "I" then
    local index = tonumber(line:match("^I\t(%d+)"))
    if index and reply then
      reply.indices[#reply.indices + 1] = index + 1 -- C 端 0 起
    end
  elseif kind == "X" then
    reply = { error = true, indices = {} }
  end
end

local function feed(text)
  local start = 1
  while true do
    local newline = text:find("\n", start, true)
    if not newline then break end
    handle_line(text:sub(start, newline - 1))
    start = newline + 1
  end
  local rest = text:sub(start)
  if rest ~= "" then handle_line(rest) end
end

function M._on_stdout(data)
  if not data then return end
  for _, chunk in ipairs(data) do
    if chunk and chunk ~= "" then feed(chunk) end
  end
end

local function daemon_start()
  if daemon.job then return true end
  if daemon.restarts >= CFG.max_restarts then return false end
  if vim.fn.executable(CFG.path) ~= 1 or vim.fn.filereadable(CFG.path) == 0 then
    return false
  end
  local ok, job = pcall(vim.fn.jobstart, { CFG.path }, {
    stdin = "pipe",
    on_stdout = function(_, data) M._on_stdout(data) end,
    on_exit = function()
      daemon.job = nil
      daemon.restarts = daemon.restarts + 1
    end,
  })
  if not ok or not job or job <= 0 then
    daemon.job = nil
    return false
  end
  daemon.job = job
  return true
end

local function daemon_kill()
  if daemon.job then
    pcall(vim.fn.jobstop, daemon.job)
    daemon.job = nil
  end
end

--- 同步等待一轮排序结果（带死线）。
--- rows: { {priority, bonus, sort, ltext}, ... }；返回 1 起的行号数组（最优在前）或 nil。
function M.rank(rows, input)
  if in_flight then return nil end -- 重入保护：嵌套调用直接走 Lua 兜底
  if not CFG.path or not daemon_start() then return nil end
  in_flight = true
  local id = daemon.next_id
  daemon.next_id = id + 1

  local lines = {}
  for i, row in ipairs(rows) do
    lines[i] = ("P\t%d\t%.3f\t%s\t%s"):format(
      row.priority or 100, row.bonus or 0,
      (row.sort or ""):gsub("[\t\n]", " "), (row.ltext or ""):gsub("[\t\n]", " "))
  end
  lines[#lines + 1] = "E"

  local result = nil
  if dsend(lines) and dsend({ ("Q\t%d\t%d\t%s"):format(id, #rows, (input or ""):gsub("[\t\n]", " ")) }) then
    reply = nil
    -- vim.wait 会推动事件循环（on_stdout 因此得以触发）；1ms 轮询
    local ok = pcall(vim.wait, CFG.timeout_ms, function()
      return reply ~= nil and (reply.error or #reply.indices >= (reply.want or 0))
    end, 1)
    if ok and reply and not reply.error then
      result = reply.indices
    end
  end
  reply = nil
  in_flight = false
  if not result then
    daemon.restarts = daemon.restarts + 1
    daemon_kill() -- 超时/失败：杀掉守护进程，等下次重建
    return nil
  end
  return result
end

function M.setup(opts)
  opts = opts or {}
  if opts.path then CFG.path = opts.path end
  if opts.timeout_ms then CFG.timeout_ms = opts.timeout_ms end
  if opts.max_restarts then CFG.max_restarts = opts.max_restarts end
  return M
end

function M.config() return { path = CFG.path, timeout_ms = CFG.timeout_ms } end

function M.stats()
  return { running = daemon.job ~= nil, restarts = daemon.restarts }
end

--- 测试辅助：杀掉守护进程并清零重启计数
function M.reset()
  daemon_kill()
  daemon.restarts = 0
end

return M
