-- Indexed multi-file dictionary: binary prefix lookup and bounded ranked cache.
local frequency = require("coc-sort.frequency")
local uv = vim.uv or vim.loop
local WordSource = {}
local files_cache = setmetatable({}, { __mode = "v" })
local kind_cache
local counters={hits=0,misses=0,index_builds=0}

local function kind()
  if kind_cache then return kind_cache end
  local ok, types = pcall(require, "blink.cmp.types")
  if ok and types.CompletionItemKind then kind_cache = types.CompletionItemKind.Text end
  return kind_cache or 1
end

local function file_stamp(st)
  return table.concat({st.dev or 0, st.ino or 0, st.size, st.mtime.sec, st.mtime.nsec,
    st.ctime.sec, st.ctime.nsec}, ":")
end

local function load(path)
  local st = uv.fs_stat(path)
  if not st or st.type ~= "file" then files_cache[path] = nil; return nil end
  local stamp = file_stamp(st)
  if files_cache[path] and files_cache[path].stamp == stamp then return files_cache[path] end
  local f = io.open(path, "r")
  if not f then return nil end
  local entry = { stamp = stamp, exact = {}, folded = {} }
  local seen = {}
  for line in f:lines() do
    local word = line:match("^%s*(%S+)%s*$")
    if word and not seen[word] then
      seen[word] = true
      local row = { word = word, folded = word:lower() }
      entry.exact[#entry.exact+1] = row
      entry.folded[#entry.folded+1] = row
    end
  end
  f:close()
  table.sort(entry.exact, function(a,b) return a.word < b.word end)
  table.sort(entry.folded, function(a,b)
    if a.folded ~= b.folded then return a.folded < b.folded end
    return a.word < b.word
  end)
  files_cache[path] = entry
  counters.index_builds=counters.index_builds+1
  return entry
end

local function lower_bound(rows, key, prefix)
  local lo, hi = 1, #rows + 1
  while lo < hi do
    local mid = math.floor((lo + hi) / 2)
    if rows[mid][key] < prefix then lo = mid+1 else hi = mid end
  end
  return lo
end

local function options(opts)
  local paths = opts.dictionary_files or { require("coc-sort").plugin_root() .. "/data/10k.txt" }
  local result, seen = {}, {}
  for _, path in ipairs(paths) do
    local abs = vim.fs.normalize(vim.fn.fnamemodify(vim.fn.expand(path), ":p"))
    if not seen[abs] then seen[abs] = true; result[#result+1] = abs end
  end
  return result
end

function WordSource.new(opts, config)
  local self = setmetatable({}, { __index = WordSource })
  self.opts, self.config = opts or {}, config
  self.files = options(self.opts)
  self.max_items = math.max(0, math.floor(self.opts.max_items or 200))
  self.min_length = math.max(1, math.floor(self.opts.min_length or 1))
  self.case_insensitive = self.opts.case_insensitive ~= false
  self.cache_size = math.min(256, math.max(0, math.floor(self.opts.cache_size or 64)))
  self.ranks, self.versions, self.clock, self.revision = {}, {}, 0, nil
  self.hits, self.misses = 0, 0
  return self
end

function WordSource:get_trigger_characters() return { "." } end

local function better(a,b)
  if a.exact ~= b.exact then return a.exact end
  if a.bonus ~= b.bonus then return a.bonus > b.bonus end
  if #a.word ~= #b.word then return #a.word < #b.word end
  return a.word < b.word
end

-- Keep only the best k records in a worst-first heap. A broad prefix
-- no longer requires sorting every matching word or allocating a full list.
local function push_best(heap, row, limit)
  local n=#heap
  if n < limit then
    n=n+1
    heap[n]=row
    while n>1 do
      local parent=math.floor(n/2)
      if not better(heap[parent],heap[n]) then break end
      heap[parent],heap[n]=heap[n],heap[parent]
      n=parent
    end
  elseif better(row,heap[1]) then
    heap[1]=row
    local i=1
    while true do
      local left,right=i*2,i*2+1
      if left>#heap then break end
      local worst=left
      if right<=#heap and better(heap[left],heap[right]) then worst=right end
      if not better(heap[i],heap[worst]) then break end
      heap[i],heap[worst]=heap[worst],heap[i]
      i=worst
    end
  end
end

local function remember(self, query, words)
  if self.cache_size == 0 then return end
  local size, oldest, age=0,nil,math.huge
  for key, value in pairs(self.ranks) do
    size=size+1
    if value.age < age then oldest,age=key,value.age end
  end
  if size>=self.cache_size then self.ranks[oldest]=nil end
  self.ranks[query]={ words=words, age=self.clock }
end

function WordSource.global_stats()
  return { hits=counters.hits, misses=counters.misses, index_builds=counters.index_builds, active_indexes=vim.tbl_count(files_cache) }
end

function WordSource:stats()
  return { hits=self.hits, misses=self.misses, entries=vim.tbl_count(self.ranks), limit=self.cache_size }
end

function WordSource:get_completions(context, callback)
  local function respond(words)
    local items, item_kind = {}, kind()
    for i, word in ipairs(words) do
      -- Never return cached CompletionItems: Blink mutates scores/metadata.
      items[i] = { label=word, kind=item_kind, insertText=word, sortText=("%08d"):format(i) }
    end
    callback({is_incomplete_forward=true,is_incomplete_backward=true,items=items})
  end
  local input=(context and context.get_keyword and context:get_keyword()) or ""
  if #input<self.min_length or self.max_items==0 then return respond({}) end
  if self.case_insensitive then input=input:lower() end
  frequency.reload()
  local revision=frequency.revision()
  local changed=revision~=self.revision
  for i,path in ipairs(self.files) do
    local entry=load(path) or false
    if entry~=self.versions[i] then changed=true; self.versions[i]=entry end
  end
  if changed then self.ranks={}; self.revision=revision end
  self.clock=self.clock+1
  local cached=self.ranks[input]
  if cached then
    self.hits=self.hits+1
    counters.hits=counters.hits+1
    cached.age=self.clock
    return respond(cached.words)
  end
  self.misses=self.misses+1
  counters.misses=counters.misses+1
  local heap,seen={},{}
  local key=self.case_insensitive and "folded" or "word"
  local length=#input
  for _,entry in ipairs(self.versions) do
    local rows=entry and (self.case_insensitive and entry.folded or entry.exact) or {}
    local i=lower_bound(rows,key,input)
    while i<=#rows do
      local row=rows[i]
      local target=row[key]
      if target:sub(1,length)~=input then break end
      local word=row.word
      if not seen[word] then
        seen[word]=true
        push_best(heap,{word=word,bonus=frequency.bonus(word),exact=target==input},self.max_items)
      end
      i=i+1
    end
  end
  table.sort(heap,better)
  local words={}
  for i,row in ipairs(heap) do words[i]=row.word end
  remember(self,input,words)
  return respond(words)
end

return WordSource
