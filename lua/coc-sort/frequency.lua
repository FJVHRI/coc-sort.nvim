-- Share the legacy { lowercase_word = count } format with nvim-coc-lite.
-- Keep unsaved local increments separate from the last disk snapshot.
local M = {}
local uv = vim.uv or vim.loop
local CFG = {}
local defaults = {
  path = vim.fn.stdpath("data") .. "/nvim-coc-lite/frequency.json",
  weight = 2, cap = 12, reload_s = 3,
}
local base, pending = {}, {}
local stamp, checked, timer = nil, nil, nil
local revision = 0

local function stat_stamp()
  local st = uv.fs_stat(CFG.path)
  return st and table.concat({ st.mtime.sec, st.mtime.nsec, st.size }, ":") or "missing"
end

local function read()
  local f = io.open(CFG.path, "rb")
  if not f then return uv.fs_stat(CFG.path) == nil and {} or nil end
  local data = f:read("*a")
  f:close()
  local ok, decoded = pcall(vim.json.decode, data)
  if not ok or type(decoded) ~= "table" then return nil end
  local result = {}
  for k, v in pairs(decoded) do
    if type(k) == "string" and type(v) == "number" and v >= 0 and v < math.huge then
      k = k:lower()
      result[k] = (result[k] or 0) + v
    end
  end
  return result
end

function M.reload(force)
  local now = uv.hrtime()
  if not force and checked and now - checked < CFG.reload_s * 1e9 then return end
  checked = now
  local current = stat_stamp()
  if force or current ~= stamp then
    local disk = read()
    if disk then base, stamp = disk, current; revision = revision + 1 end
  end
end

local function save()
  if not next(pending) then return true end
  vim.fn.mkdir(vim.fs.dirname(CFG.path), "p")
  -- Serialize coc-sort instances. External writers that do not use this lock
  -- can still race; never overwrite an unreadable or malformed file.
  local lock = CFG.path .. ".coc-sort-lock"
  if not uv.fs_mkdir(lock, 448) then return false end
  local tmp = CFG.path .. "." .. uv.os_getpid() .. "." .. tostring(uv.hrtime()) .. ".tmp"
  local ok, saved = pcall(function()
    local disk = read()
    if not disk then return false end
    for k, n in pairs(pending) do disk[k] = (disk[k] or 0) + n end
    local encoded = vim.json.encode(disk)
    if vim.fn.writefile({ encoded }, tmp) ~= 0 then return false end
    if not uv.fs_rename(tmp, CFG.path) then return false end
    base, pending, stamp = disk, {}, stat_stamp()
    revision = revision + 1
    return true
  end)
  if not saved or not ok then uv.fs_unlink(tmp) end
  uv.fs_rmdir(lock)
  return ok and saved == true
end

local function schedule_save()
  if timer then vim.fn.timer_stop(timer) end
  timer = vim.fn.timer_start(500, function()
    timer = nil
    if not save() then schedule_save() end
  end)
end

function M.bonus(word)
  if type(word) ~= "string" or word == "" then return 0 end
  local key = word:lower()
  return math.min(((base[key] or 0) + (pending[key] or 0)) * CFG.weight, CFG.cap)
end

function M.count(word)
  if type(word) ~= "string" or word == "" then return end
  M.reload()
  local key = word:lower()
  pending[key] = (pending[key] or 0) + 1
  revision = revision + 1
  schedule_save()
end

function M.setup(opts)
  local new = vim.tbl_extend("force", defaults, opts or {})
  if CFG.path and CFG.path ~= new.path then
    if not save() then error("coc-sort: cannot save pending frequency data before switching files") end
    base, pending, stamp, checked = {}, {}, nil, nil
  end
  CFG = new
  revision = revision + 1
  M.reload(true)
  local group = vim.api.nvim_create_augroup("coc-sort-frequency", { clear = true })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      if timer then vim.fn.timer_stop(timer); timer = nil end
      if not save() then
        vim.wait(250, save, 25)
        if next(pending) then vim.notify("coc-sort: frequency data could not be saved", vim.log.levels.WARN) end
      end
    end,
  })
  return M
end

function M.config() return vim.deepcopy(CFG) end
function M.stats()
  local all = vim.tbl_extend("force", base, pending)
  return { entries = vim.tbl_count(all), pending = vim.tbl_count(pending) }
end
function M.revision() return revision end
function M._set(map) base, pending = vim.deepcopy(map or {}), {}; revision = revision + 1 end
function M._flush() return save() end

CFG = vim.deepcopy(defaults)
return M
