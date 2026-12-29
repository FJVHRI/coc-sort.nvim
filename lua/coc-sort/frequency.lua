-- coc-sort 词频：与 nvim-coc-lite 共享 frequency.json
-- 格式 {"小写词": 接受次数}；加成 = min(count * weight, cap)（coc 的 recency 模型）。
-- 写入与 coc-lite 相同的原子写法（.tmp + rename），500ms 防抖 + VimLeavePre 强制存。
local M = {}

local CFG = {
  path = vim.fn.stdpath("data") .. "/nvim-coc-lite/frequency.json",
  weight = 2, -- coc-lite: completion.recency_weight
  cap = 12, -- coc-lite: completion.recency_cap
  reload_s = 3,
}

local freq = {} -- word(小写) -> 接受次数
local mtime = 0 -- 上次加载到的文件 mtime
local checked = 0 -- 上次 mtime 检查的 os.time()
local dirty = false
local timer = nil

local function stat_mtime()
  local stat = vim.uv.fs_stat(CFG.path)
  return stat and stat.mtime and stat.mtime.sec or 0
end

local function load()
  local f = io.open(CFG.path, "r")
  if not f then
    return
  end
  local data = f:read("*a")
  f:close()
  local ok, decoded = pcall(vim.json.decode, data)
  if ok and type(decoded) == "table" then
    freq = {}
    for k, v in pairs(decoded) do
      if type(k) == "string" and type(v) == "number" then
        freq[k] = v
      end
    end
    mtime = stat_mtime()
  end
end

--- 惰性重载：另一个会话（coc-lite）可能也在写这份文件。
function M.reload()
  local now = os.time()
  if now - checked < CFG.reload_s then
    return
  end
  checked = now
  local mt = stat_mtime()
  if mt ~= 0 and mt ~= mtime then
    load()
  end
end

local function save()
  if not dirty then
    return
  end
  local dir = CFG.path:match("^(.*/)")
  if dir then
    vim.fn.mkdir(dir, "p")
  end
  local tmp = CFG.path .. ".tmp"
  -- 与 coc-lite 相同的原子写法：写临时文件 + rename，格式一致可互相读取
  local ok = pcall(vim.fn.writefile, { vim.json.encode(freq) }, tmp)
  if ok and vim.fn.rename(tmp, CFG.path) == 0 then
    dirty = false
    mtime = stat_mtime()
  end
end

local function schedule_save()
  if timer then
    pcall(vim.fn.timer_stop, timer)
  end
  timer = vim.fn.timer_start(500, function()
    save()
  end)
end

--- coc-lite 同款词频加成：min(count * weight, cap)
function M.bonus(word)
  if not word or word == "" then
    return 0
  end
  return math.min((freq[word:lower()] or 0) * CFG.weight, CFG.cap)
end

--- 接受补全时调用：计数 + 防抖落盘（键按 coc 惯例小写）
function M.count(word)
  if not word or word == "" then
    return
  end
  M.reload()
  local key = word:lower()
  freq[key] = (freq[key] or 0) + 1
  dirty = true
  schedule_save()
end

function M.setup(opts)
  opts = opts or {}
  if opts.path then
    CFG.path = opts.path
  end
  if opts.weight then
    CFG.weight = opts.weight
  end
  if opts.cap then
    CFG.cap = opts.cap
  end
  if opts.reload_s then
    CFG.reload_s = opts.reload_s
  end
  load()
  local group = vim.api.nvim_create_augroup("coc-sort", { clear = true })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      if timer then
        pcall(vim.fn.timer_stop, timer)
      end
      save()
    end,
  })
  return M
end

function M.config()
  return { path = CFG.path, weight = CFG.weight, cap = CFG.cap }
end

function M.stats()
  return { entries = vim.tbl_count(freq) }
end

function M._set(map)
  freq = map or {}
end

-- 测试辅助：立即落盘（绕过防抖）
function M._flush()
  save()
end

return M
