# coc-sort.nvim

为 [blink.cmp](https://github.com/Saghen/blink.cmp) 1.10.x 提供补全候选排序、词频学习和内置万词词典。匹配和过滤仍由 blink.cmp 处理，默认不启动额外进程。

## 安装 / Installation

通过 lazy.nvim 安装，把下面选项合并到现有 blink.cmp 配置（不要覆盖现有补全源或按键配置）。

```lua
return {
  "saghen/blink.cmp",
  version = "1.*",
  dependencies = {
    { "FJVHRI/coc-sort.nvim", opts = { learn_on_accept = true } },
  },
  opts = function()
    local csort = require("coc-sort")
    return {
      sources = {
        default = { "lsp", "dictionary", "buffer", "snippets", "path" },
        transform_items = csort.transform,
        providers = {
          dictionary = {
            module = "coc-sort.word",
            name = "Text",
            opts = { case_insensitive = true, max_items = 200 },
          },
        },
      },
      fuzzy = {
        frecency = { enabled = false },
        sorts = { csort.comparator, "exact", "score", "sort_text", "kind", "label" },
      },
    }
  end,
}
```

已有每个补全源单独调用 `csort.tag(ctx, items, priority)` 的配置，应保留这些优先级，不再额外配置全局 transform。学习开关启用后应删除原按键中手动调用 `csort.count_accept(item)` 的代码，避免一次接受计算两次。关闭开关（默认值）时旧按键仍可使用。

## 排序模式

- **compat（默认）**：先比较 blink 模糊分数，再比较源优先级；同分同权时按来源分组、sortText、词频、长度和标签稳定排序。保留既有 score_offset 的用途。
- **adaptive（可选）**：精确匹配 → 前缀匹配 → 其他匹配；同档先保护源优先级，再比较模糊分数＋有上限的词频分。使用以下配置显式启用。如果依赖特殊分数偏移控制片段优先级，建议继续使用 compat。

```lua
opts = {
  learn_on_accept = true,
  frequency_weight = 2,
  frequency_cap = 12,
  sorting = { mode = "adaptive", frequency_score_weight = 1 },
}
```

词频保存为与 nvim-coc-lite 兼容的小写单词到计数 JSON，默认路径：

`vim.fn.stdpath("data") .. "/nvim-coc-lite/frequency.json"`

可用 `frequency_path` 覆盖。词频防抖写入、保留待保存计数，合并磁盘上其他会话的更新。使用插件锁避免多个 coc-sort 会话同时写入；不使用相同锁的其他插件仍可能并发冲突。无效 JSON 不会被覆盖；若进程异常退出后留下锁目录，先关闭其他写入会话，再检查并清理该词频文件旁的 `.coc-sort-lock` 目录。

词典默认提供 data/10k.txt，可在源 opts 中设置 dictionary_files（多个路径）、case_insensitive、max_items 和 min_length。词典分别建立有序索引、二分匹配前缀，宽前缀使用限量堆，仅返回配置上限内最好的候选。每个词典源默认缓存最近 64 种前缀（可用 `cache_size = 0` 关闭、最大 256）；词频与词典文件变化会自动失效，返回给 Blink 的候选始终重新创建。

自适应模式在 Blink 复用 LSP 候选时也会按当前关键词重新区分精确、前缀和模糊匹配，词频更新不再依赖再次 transform。使用 `:CocSortStats` 查看词频、排序模式和词典缓存命中等实时统计。

## 测试与原生引擎

```sh
bash scripts/build-native.sh             # 可选 C 引擎
nvim -u NONE -i NONE --headless -l tests/run.lua
python3 tests/blink-integration.py --blink ~/.local/share/nvim/lazy/blink.cmp
nvim -u NONE -i NONE --headless -l tests/benchmark.lua
```

C 子进程仍是独立可选实验接口，默认 blink 排序不调用它，因此没有 C 必装依赖。不能假定跨进程排序比 blink 本身的 Rust 模糊匹配快。实测性能与条件见 [benchmark notes](docs/benchmark.md)。

## English summary

A blink.cmp sorting and dictionary plugin: stable source priority, optional adaptive prefix/exact scoring, accepted-item learning, multi-file dictionaries, and portable frequency storage. Legacy manual acceptance hooks remain supported; enable `learn_on_accept` to use the BlinkCmpAccept event instead. The optional native daemon is tested independently and is not on the default completion path.
