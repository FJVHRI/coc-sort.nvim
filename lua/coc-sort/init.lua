-- coc-sort: 把 nvim-coc-lite 的动态排序（C 子进程 sortd）与词频排序
-- 打包为独立插件，供 blink.cmp (v1.10.x) 注入使用。
--
-- 模块划分：
--   coc-sort.scoring    coc 匹配算法的纯 Lua 兜底（tier/cost）
--   coc-sort.frequency  词频（frequency.json 共享，接受计数 + 防抖落盘）
--   coc-sort.sortd      C 排序守护进程客户端（P/E/Q/R/I/X 协议）
--   coc-sort (本文件)    setup + blink 挂接点（transform/comparator/count_accept）
--
-- 典型接法（详见 README.md）：
--   local csort = require("coc-sort")
--   csort.setup({})
--   blink.opts.sources.transform_items = csort.transform
--   blink.opts.fuzzy.sorts = { csort.comparator, "exact", "score", ... }
--   <CR> 接受时调用 csort.count_accept(item)

local frequency = require("coc-sort.frequency")
local sortd = require("coc-sort.sortd")
local scoring = require("coc-sort.scoring")

local M = {}

--- 插件根目录（用于定位自带的 native/sortd 二进制；热重载后依然正确）
local function plugin_root()
  local source = debug.getinfo(1, "S").source or ""
  local path = source:sub(1, 1) == "@" and source:sub(2) or source
  return (path:match("^(.*)/lua/coc%-sort/init%.lua$") or path:match("^(.*)/") or ".")
end
M.plugin_root = plugin_root

local defaults = {
  -- 词频：默认与 ~/.config/nvim 的 nvim-coc-lite 共用一份，两编辑器互相累积
  frequency_path = vim.fn.stdpath("data") .. "/nvim-coc-lite/frequency.json",
  -- C 二进制：默认用插件自带 native/sortd；可用 sortd_path 覆盖
  sortd_path = nil,
  -- coc-lite: completion.recency_weight / recency_cap
  frequency_weight = 2,
  frequency_cap = 12,
  freq_reload_s = 3,
  query_timeout_ms = 10,
  max_restarts = 3,
}

--- setup：分发配置并初始化各子模块。可重复调用（重新 setup 会换配置生效）。
function M.setup(opts)
  opts = opts or {}
  frequency.setup({
    path = opts.frequency_path or defaults.frequency_path,
    weight = opts.frequency_weight or defaults.frequency_weight,
    cap = opts.frequency_cap or defaults.frequency_cap,
    reload_s = opts.freq_reload_s or defaults.freq_reload_s,
  })
  sortd.setup({
    path = opts.sortd_path or (plugin_root() .. "/native/sortd"),
    timeout_ms = opts.query_timeout_ms or defaults.query_timeout_ms,
    max_restarts = opts.max_restarts or defaults.max_restarts,
  })
  return M
end

-- ============================ blink 挂接点 ============================
-- 排序语义 1:1 对齐 coc.nvim src/completion/complete.ts 的 sortItems()：
--   1. fuzzy score 降序（VSCode 语义分，blink rust 实现同源）
--   2. source priority 降序（coc: LSP=languageSourcePriority=99，
--      扩展源默认 9，原生词源默认 1）
--   3. 同源内 sortText 升序（coc: 仅 a.source === b.source 才比）
--   4. localBonus 降序（coc: MAX_DISTANCE - wordDistance；blink 的 proximity
--      已折进 rust score，此处用词频 recency —— 即 coc-lite 的 frequency —— 兜底）
--   5. defaultSortMethod='length'：filterText 长度升序
-- 匹配过滤交给 blink 的 rust fuzzy（等价 coc filterResults 的 fuzzyScore 过滤），
-- 本层不再按 tier 丢弃候选；同源去重对应 coc 的 words.has(word) 逻辑。

local function item_label(item)
  return item.label or item.word or ""
end

--- 给一个 provider 的候选挂 coc 排序元数据（priority + 词频 + 同源去重）。
--- blink 里按源分别挂：providers.<id>.transform_items = function(ctx, items)
---   return csort.tag(ctx, items, <priority>) end
function M.tag(ctx, items, priority)
  if not items or #items == 0 then
    return items
  end
  frequency.reload()

  local kept, seen = {}, {}
  for i = 1, #items do
    local item = items[i]
    local label = item_label(item)
    -- coc filterResults: `if (dup !== true && words.has(word)) continue`
    -- 同源内同名候选只保留先到者（dict 源已按词频/长度预排，snippets 按定义顺序）
    if not seen[label] then
      seen[label] = true
      item.coc_priority = priority or 1
      item.coc_bonus = frequency.bonus(label)
      kept[#kept + 1] = item
    end
  end
  return kept
end

--- 兼容旧接法：全局 sources.transform_items（无源优先级，按 coc 原生词源默认值 1）
function M.transform(ctx, items)
  return M.tag(ctx, items, nil)
end

--- fuzzy.sorts 自定义比较器：逐 key 复刻 coc.nvim sortItems()。
--- 指标缺失（transform 未覆盖的项）时交回 blink 内置排序。
--- 全部字段走 tostring/or 兜底：个别 LSP 源可能给非字符串 sortText，
--- 一旦在 table.sort 里抛错，整轮补全排序会静默失败（菜单退回 rust 分数序）。
function M.comparator(a, b)
  local ta, tb = a.coc_priority, b.coc_priority
  if ta == nil and tb == nil then
    return nil
  end
  -- 1. fuzzy score 降序
  local sa, sb = a.score or 0, b.score or 0
  if sa ~= sb then
    return sa > sb
  end
  -- 2. source priority 降序
  local pa, pb = ta or 1, tb or 1
  if pa ~= pb then
    return pa > pb
  end
  -- 3. 同源内 sortText 升序
  if a.source_id == b.source_id then
    local xa, xb = tostring(a.sortText or ""), tostring(b.sortText or "")
    if xa ~= xb then
      return xa < xb
    end
  end
  -- 4. localBonus（词频 recency）降序
  local ba, bb = a.coc_bonus or 0, b.coc_bonus or 0
  if ba ~= bb then
    return ba > bb
  end
  -- 5. defaultSortMethod='length'：filterText 长度升序
  local fa = #(a.filterText or a.label or "")
  local fb = #(b.filterText or b.label or "")
  if fa ~= fb then
    return fa < fb
  end
  return nil
end

--- <CR> 接受补全时调用：词频计数 + 防抖落盘。
function M.count_accept(item)
  local word = item and (item.label or item.word)
  if not word or word == "" then
    return
  end
  frequency.count(word)
end

--- 调试/测试入口
function M.stats()
  return {
    plugin_root = plugin_root(),
    sortd_path = sortd.config().path,
    sortd_running = sortd.stats().running,
    sortd_restarts = sortd.stats().restarts,
    freq_entries = frequency.stats().entries,
    frequency_path = frequency.config().path,
  }
end

function M._set_frequency(map)
  frequency._set(map)
end

function M._reset_daemon()
  sortd.reset()
end

return M
