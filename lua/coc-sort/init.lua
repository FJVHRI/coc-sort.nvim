-- blink.cmp owns matching; coc-sort annotates and ranks candidates.
local frequency = require("coc-sort.frequency")
local sortd = require("coc-sort.sortd")
local M = {}
local settings = { mode = "compat", learn_on_accept = false, score_weight = 1 }

function M.plugin_root()
  local path = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/")
  return path:match("^(.*)/lua/coc%-sort/init%.lua$") or "."
end

function M.setup(opts)
  opts = opts or {}
  local sorting = opts.sorting or {}
  settings = {
    mode = sorting.mode or "compat",
    score_weight = sorting.frequency_score_weight or 1,
    learn_on_accept = opts.learn_on_accept == true,
  }
  assert(settings.mode == "compat" or settings.mode == "adaptive", "invalid coc-sort sorting.mode")
  assert(type(settings.score_weight) == "number" and settings.score_weight >= 0, "invalid frequency_score_weight")
  frequency.setup({
    path = opts.frequency_path or (vim.fn.stdpath("data") .. "/nvim-coc-lite/frequency.json"),
    weight = opts.frequency_weight or 2, cap = opts.frequency_cap or 12, reload_s = opts.freq_reload_s or 3,
  })
  sortd.setup({
    path = opts.sortd_path or (M.plugin_root() .. "/native/sortd"),
    timeout_ms = opts.query_timeout_ms or 10, max_restarts = opts.max_restarts or 3,
  })
  -- Opt-in: don't count both this event and a legacy manual <CR> wrapper.
  local group = vim.api.nvim_create_augroup("coc-sort-accept", { clear = true })
  if settings.learn_on_accept then
    vim.api.nvim_create_autocmd("User", {
      group = group, pattern = "BlinkCmpAccept",
      callback = function(ev) M.count_accept(ev.data and ev.data.item) end,
    })
  end
  return M
end

local function label(item) return tostring(item.label or item.word or "") end
local function text(item) return tostring(item.filterText or label(item)) end
local function rank(item, keyword)
  if keyword == "" then return 0 end
  local target, query = text(item):lower(), keyword:lower()
  if target == query then return 2 end
  if target:sub(1, #query) == query then return 1 end
  return 0
end

function M.tag(ctx, items, priority)
  if not items or #items == 0 then return items end
  frequency.reload()
  local query = (ctx and ctx.get_keyword and ctx:get_keyword()) or ""
  local kept, seen = {}, {}
  for _, item in ipairs(items) do
    local name = label(item)
    -- Preserve overloads or completions with distinct insertions even when
    -- their display labels happen to match.
    local edit = item.textEdit or {}
    local key = vim.json.encode({
      name, item.insertText or item.insert_text or edit.newText or name,
      tostring(item.kind or ""), tostring(item.detail or ""), tostring(item.source_id or ""),
      edit.range or vim.NIL, edit.insert or vim.NIL, edit.replace or vim.NIL,
      item.additionalTextEdits or vim.NIL, item.command or vim.NIL,
      item.labelDetails or vim.NIL,
    })
    if not seen[key] then
      seen[key] = true
      item.coc_priority = priority or 1
      item.coc_bonus = frequency.bonus(name)
      item.coc_match = rank(item, query)
      kept[#kept + 1] = item
    end
  end
  return kept
end

function M.transform(ctx, items) return M.tag(ctx, items, nil) end

-- Use lexicographic keys for a strict order. A conditional same-source
-- comparison followed by cross-source frequency can produce A<B<C<A.
-- Score offsets remain meaningful in compat mode (the default).
function M.comparator(a, b)
  if a.coc_priority == nil and b.coc_priority == nil then return nil end
  local sa, sb = a.score or 0, b.score or 0
  local pa, pb = a.coc_priority or 1, b.coc_priority or 1
  local ba, bb = a.coc_bonus or 0, b.coc_bonus or 0
  if settings.mode == "adaptive" then
    local ma, mb = a.coc_match or 0, b.coc_match or 0
    if ma ~= mb then return ma > mb end
    if pa ~= pb then return pa > pb end
    sa, sb = sa + ba * settings.score_weight, sb + bb * settings.score_weight
  end
  if sa ~= sb then return sa > sb end
  if pa ~= pb then return pa > pb end
  local xa, xb = tostring(a.source_id or ""), tostring(b.source_id or "")
  if xa ~= xb then return xa < xb end
  local ta, tb = tostring(a.sortText or ""), tostring(b.sortText or "")
  if ta ~= tb then return ta < tb end
  if ba ~= bb then return ba > bb end
  local fa, fb = #text(a), #text(b)
  if fa ~= fb then return fa < fb end
  -- Blink's built-in fallbacks may compare malformed sortText values.
  -- Finish meaningful ties ourselves; nil delegates only if truly identical.
  local la, lb = label(a), label(b)
  if la ~= lb then return la < lb end
  local ka, kb = a.kind or 0, b.kind or 0
  if ka ~= kb then return tostring(ka) < tostring(kb) end
  return false
end

function M.count_accept(item)
  if item then frequency.count(item.label or item.word) end
end

function M.stats()
  local fs, ds = frequency.stats(), sortd.stats()
  return {
    plugin_root = M.plugin_root(), sortd_path = sortd.config().path,
    sortd_running = ds.running, sortd_restarts = ds.restarts,
    freq_entries = fs.entries, freq_pending = fs.pending,
    frequency_path = frequency.config().path, sorting_mode = settings.mode,
    learn_on_accept = settings.learn_on_accept,
  }
end
function M._set_frequency(map) frequency._set(map) end
function M._reset_daemon() sortd.reset() end
return M
