-- coc-sort 自带词典补全源（替代 blink-cmp-dictionary）
--
-- 读纯文本词典（每行一词，默认随插件打包在 data/10k.txt），前缀匹配、大小写不敏感。
-- 词表按首字符分桶，匹配只扫对应桶（10k 词 ≈ 每桶几百个，亚毫秒级）。
-- 候选按「词频加成 → 前缀代价」排序后裁剪，常用词优先保留；
-- 全局 coc-sort.transform 会对返回项再统一做 C 端动态排序 + 词频打分。
--
-- blink.cmp 源接口（v1.10.x）：new(opts, config) + get_completions(context, callback)。
local frequency = require("coc-sort.frequency")

local WordSource = {}

-- 字典项直接用内置 "Text" kind（不再注册自定义 "Dict" kind），
-- 这样补全菜单里字典项的标签/图标显示为 Text。图标走 mini.icons 的 Text 字形。
local DICT_KIND = nil
local function register_dict_kind()
  if DICT_KIND then
    return DICT_KIND
  end
  local ok_types, kinds = pcall(require, "blink.cmp.types")
  if ok_types and kinds and kinds.CompletionItemKind and kinds.CompletionItemKind.Text then
    DICT_KIND = kinds.CompletionItemKind.Text
  else
    DICT_KIND = 1 -- LSP Text 通常就是 1
  end
  return DICT_KIND
end

-- 词典状态：按首字节分桶 { [首字符] = { 词1, 词2, ... } }
local dict = { buckets = {}, mtime = 0, count = 0 }

local function dict_load(path)
  local f = io.open(path, "r")
  if not f then
    return false
  end
  local stat = vim.uv.fs_stat(path)
  local mtime = stat and stat.mtime and stat.mtime.sec or 0
  if dict.count > 0 and mtime == dict.mtime then
    return true
  end -- 未变化
  local buckets, count, seen = {}, 0, {}
  for line in f:lines() do
    local word = line:match("^%s*(%S+)%s*$")
    if word and not seen[word] then
      seen[word] = true
      local key = word:sub(1, 1)
      local bucket = buckets[key]
      if not bucket then
        bucket = {}
        buckets[key] = bucket
      end
      bucket[#bucket + 1] = word
      count = count + 1
    end
  end
  f:close()
  dict.buckets, dict.count, dict.mtime = buckets, count, mtime
  return count > 0
end

function WordSource.new(opts, config)
  local self = setmetatable({}, { __index = WordSource })
  self.opts = opts or {}
  self.config = config
  self.files = {}
  for _, f in ipairs(self.opts.dictionary_files or {}) do
    self.files[#self.files + 1] = vim.fn.expand(f)
  end
  self.max_items = self.opts.max_items or 200
  self.min_length = self.opts.min_length or 1
  self.case_insensitive = self.opts.case_insensitive ~= false
  register_dict_kind()
  return self
end

function WordSource:get_trigger_characters()
  return { "." }
end

function WordSource:get_completions(context, callback)
  local respond = function(items)
    -- 必须声明 incomplete：让 blink 每次键入都重新查询本源。
    -- 若设为 false，blink 会在关键词增长时复用旧结果本地过滤（带容错），
    -- 既不重跑本源的前缀匹配、也不重跑 transform 的打分，排序会停留在
    -- 旧输入时刻（与 coc.nvim 的逐键动态排序相悖）。
    callback({ is_incomplete_forward = true, is_incomplete_backward = true, items = items })
  end

  -- 载入词典（懒加载 + mtime 变化时重载）
  if #self.files == 0 then
    return respond({})
  end
  for _, path in ipairs(self.files) do
    if not dict_load(path) then
      return respond({})
    end
  end

  local input = (context and context.get_keyword and context:get_keyword()) or ""
  if #input < self.min_length then
    return respond({})
  end
  if self.case_insensitive then
    input = input:lower()
  end

  -- 前缀匹配：只扫输入首字符对应的桶
  local matches = {}
  local bucket = dict.buckets[input:sub(1, 1)] or {}
  for i = 1, #bucket do
    local word = bucket[i]
    local target = self.case_insensitive and word:lower() or word
    if target:sub(1, #input) == input then
      matches[#matches + 1] = word
    end
  end
  if #matches == 0 then
    return respond({})
  end

  -- 词频优先，其次前缀代价（越短越好），再按字典序稳定化
  table.sort(matches, function(a, b)
    local ba, bb = frequency.bonus(a), frequency.bonus(b)
    if ba ~= bb then
      return ba > bb
    end
    if #a ~= #b then
      return #a < #b
    end
    return a < b
  end)

  local n = math.min(#matches, self.max_items)
  local items = {}
  for i = 1, n do
    local word = matches[i]
    items[i] = {
      label = word,
      kind = register_dict_kind(),
      insert_text = word,
      sortText = ("%03d:%s"):format(#word, word:lower()), -- 长度优先的稳定 sortText
    }
  end
  return respond(items)
end

return WordSource
