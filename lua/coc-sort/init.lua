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
  vim.api.nvim_create_user_command("CocSortStats", function() print(vim.inspect(M.stats())) end,
    {desc="Inspect coc-sort runtime statistics",force=true})
  return M
end

local function label(item) return tostring(item.label or item.word or "") end
local function text(item) return tostring(item.filterText or label(item)) end
local function rank(item, query)
  if query == "" then return 0 end
  local target = text(item):lower()
  if target == query then return 2 end
  if target:sub(1, #query) == query then return 1 end
  return 0
end

-- Common candidates have no structured edits; use a short unambiguous
-- JSON tuple for them, preserving richer semantics when required.
local function key_for(item, name)
  local edit = item.textEdit
  local insert = item.insertText or item.insert_text or (edit and edit.newText) or name
  local simple = {name, insert, tostring(item.kind or ""), tostring(item.detail or ""),
    tostring(item.source_id or ""), tostring(item.filterText or ""), tostring(item.insertTextFormat or ""),
    tostring(item.insertTextMode or ""), tostring(item.textEditText or "")}
  if not edit and not item.additionalTextEdits and not item.command and not item.labelDetails
    and not item.data and not item.commitCharacters then
    local ok, key = pcall(vim.json.encode, simple)
    return ok and key or nil
  end
  -- Unknown provider-specific Lua values should never break completion.
  -- Keep the candidate if its metadata cannot safely be encoded.
  local ok, key = pcall(vim.json.encode, {simple, edit or vim.NIL,
    item.additionalTextEdits or vim.NIL, item.command or vim.NIL,
    item.labelDetails or vim.NIL, item.data or vim.NIL, item.commitCharacters or vim.NIL})
  return ok and key or nil
end

function M.tag(ctx, items, priority)
  if not items or #items == 0 then return items end
  frequency.reload()
  local query = ((ctx and ctx.get_keyword and ctx:get_keyword()) or ""):lower()
  local revision = frequency.revision()
  local kept, seen = {}, {}
  for _, item in ipairs(items) do
    local name = label(item)
    -- Preserve overloads or completions with distinct insertions even when
    -- their display labels happen to match.
    -- Most LSP candidates have unique display labels. Only serialize
    -- metadata after a name collision; the common path remains allocation-light.
    local group = seen[name]
    local keep = true
    if not group then
      seen[name] = { first = item }
    else
      if not group.keys then
        group.keys = {}
        local first = key_for(group.first, name)
        if first then group.keys[first] = true end
      end
      local key = key_for(item, name)
      if key then
        keep = not group.keys[key]
        group.keys[key] = true
      end
    end
    if keep then
      item.coc_priority = priority or 1
      item.coc_bonus = frequency.bonus(name)
      item.coc_match = rank(item, query)
      item.coc_query = query
      item.coc_freq_revision = revision
      kept[#kept + 1] = item
    end
  end
  return kept
end

function M.transform(ctx, items) return M.tag(ctx, items, nil) end

-- Use lexicographic keys for a strict order. A conditional same-source
-- comparison followed by cross-source frequency can produce A<B<C<A.
-- Score offsets remain meaningful in compat mode (the default).
-- Blink may reuse LSP items and skip transform on subsequent keystrokes.
-- Its current list context is assigned before sorting. Read the keyword once
-- per context (not per comparison), falling back to transform metadata outside Blink.
local last_context, last_line, last_cursor, current_query
local function live_query()
  local list = package.loaded["blink.cmp.completion.list"]
  local ctx = type(list) == "table" and list.context or nil
  local line, cursor = ctx and ctx.line, ctx and ctx.cursor and ctx.cursor[2]
  if ctx ~= last_context or line ~= last_line or cursor ~= last_cursor then
    last_context, last_line, last_cursor, current_query = ctx, line, cursor, nil
    if ctx and type(ctx.get_keyword) == "function" then
      local ok, query = pcall(ctx.get_keyword, ctx)
      if ok and type(query) == "string" then current_query = query:lower() end
    end
  end
  return current_query
end

local function match(item, query)
  if query == nil or item.coc_query == nil then return item.coc_match or 0 end
  if item.coc_query ~= query then
    item.coc_match, item.coc_query = rank(item, query), query
  end
  return item.coc_match or 0
end

local function bonus(item, revision)
  if item.coc_freq_revision ~= nil and item.coc_freq_revision ~= revision then
    item.coc_bonus, item.coc_freq_revision = frequency.bonus(label(item)), revision
  end
  return item.coc_bonus or 0
end

function M.comparator(a, b)
  if a.coc_priority == nil and b.coc_priority == nil then return nil end
  local sa, sb = a.score or 0, b.score or 0
  local pa, pb = a.coc_priority or 1, b.coc_priority or 1
  local revision = frequency.revision()
  local ba, bb = bonus(a, revision), bonus(b, revision)
  if settings.mode == "adaptive" then
    local query = live_query()
    local ma, mb = match(a, query), match(b, query)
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
  local word = package.loaded["coc-sort.word"]
  return {
    plugin_root = M.plugin_root(), sortd_path = sortd.config().path,
    sortd_running = ds.running, sortd_restarts = ds.restarts,
    freq_entries = fs.entries, freq_pending = fs.pending, frequency_revision = frequency.revision(),
    dictionary = type(word)=="table" and word.global_stats and word.global_stats() or nil,
    frequency_path = frequency.config().path, sorting_mode = settings.mode,
    learn_on_accept = settings.learn_on_accept,
  }
end
function M._set_frequency(map) frequency._set(map) end
function M._reset_daemon() sortd.reset() end
return M
