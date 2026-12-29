-- Built-in, multi-file blink.cmp dictionary source. Cache each file separately.
local frequency = require("coc-sort.frequency")
local uv = vim.uv or vim.loop
local WordSource = {}
local cache = {}

local function kind()
  local ok, types = pcall(require, "blink.cmp.types")
  return ok and types.CompletionItemKind.Text or 1
end

local function load(path)
  local st = uv.fs_stat(path)
  if not st then cache[path] = nil; return nil end
  local stamp = table.concat({ st.mtime.sec, st.mtime.nsec, st.size }, ":")
  if cache[path] and cache[path].stamp == stamp then return cache[path] end
  local f = io.open(path, "r")
  if not f then return nil end
  local entry = { stamp = stamp, exact = {}, folded = {} }
  for line in f:lines() do
    local word = line:match("^%s*(%S+)%s*$")
    if word then
      local first, lower = word:sub(1, 1), word:lower():sub(1, 1)
      entry.exact[first] = entry.exact[first] or {}
      entry.folded[lower] = entry.folded[lower] or {}
      table.insert(entry.exact[first], word)
      table.insert(entry.folded[lower], word)
    end
  end
  f:close()
  cache[path] = entry
  return entry
end

function WordSource.new(opts, config)
  local self = setmetatable({}, { __index = WordSource })
  self.opts, self.config = opts or {}, config
  self.files = {}
  local paths = self.opts.dictionary_files or { require("coc-sort").plugin_root() .. "/data/10k.txt" }
  for _, f in ipairs(paths) do self.files[#self.files + 1] = vim.fn.expand(f) end
  self.max_items = math.max(0, math.floor(self.opts.max_items or 200))
  self.min_length = math.max(1, math.floor(self.opts.min_length or 1))
  self.case_insensitive = self.opts.case_insensitive ~= false
  return self
end

function WordSource:get_trigger_characters() return { "." } end

function WordSource:get_completions(context, callback)
  local function respond(items)
    callback({ is_incomplete_forward = true, is_incomplete_backward = true, items = items })
  end
  local input = (context and context.get_keyword and context:get_keyword()) or ""
  if #input < self.min_length or self.max_items == 0 then return respond({}) end
  if self.case_insensitive then input = input:lower() end
  frequency.reload()
  local matches, seen = {}, {}
  for _, path in ipairs(self.files) do
    local entry = load(path)
    local buckets = entry and (self.case_insensitive and entry.folded or entry.exact) or {}
    for _, word in ipairs(buckets[input:sub(1, 1)] or {}) do
      local target = self.case_insensitive and word:lower() or word
      if target:sub(1, #input) == input and not seen[word] then
        seen[word] = true
        matches[#matches + 1] = { word = word, bonus = frequency.bonus(word), exact = target == input }
      end
    end
  end
  table.sort(matches, function(a, b)
    if a.exact ~= b.exact then return a.exact end
    if a.bonus ~= b.bonus then return a.bonus > b.bonus end
    if #a.word ~= #b.word then return #a.word < #b.word end
    return a.word < b.word
  end)
  local items = {}
  for i = 1, math.min(#matches, self.max_items) do
    local word = matches[i].word
    items[i] = { label = word, kind = kind(), insertText = word, sortText = ("%08d"):format(i) }
  end
  return respond(items)
end

return WordSource
