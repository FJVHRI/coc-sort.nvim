# coc-sort.nvim

为 [blink.cmp](https://github.com/Saghen/blink.cmp) 1.10.x 提供候选去重、词频排序和内置万词词典。
匹配由 blink.cmp 处理。比较器依次比较匹配分数、源优先级、同源 sortText、词频加成和文本长度。
使用 `csort.tag(ctx, items, priority)` 可为不同来源设置优先级。

## 安装

将以下配置加入 lazy.nvim。已有 blink.cmp 配置时请合并依赖和相应选项。

```lua
return {
  "saghen/blink.cmp",
  version = "1.*",
  dependencies = {
    { "FJVHRI/coc-sort.nvim", opts = {} },
  },
  opts = function()
    local csort = require("coc-sort")
    local root = csort.plugin_root()
    return {
      keymap = {
        ["<CR>"] = {
          function(cmp)
            local ok, item = pcall(cmp.get_selected_item)
            if ok and item then csort.count_accept(item) end
            return cmp.accept()
          end,
          "fallback",
        },

        },
        sources = {
          default = { "lsp", "dictionary", "buffer", "snippets", "path" },
          transform_items = csort.transform,
          providers = {
            dictionary = {                 -- 用自带词典源替代 blink-cmp-dictionary
              module = "coc-sort.word",
              name = "Text",                -- 词典项在菜单里显示为 Text 标签（kind 也用内置 Text）
              score_offset = 5,
              opts = {
                dictionary_files = { root .. "/data/10k.txt" },
                case_insensitive = true,
                -- max_items = 200,       -- 单次返回上限
                -- min_length = 1,       -- 最短触发输入
              },
            },
          },
        },

      fuzzy = { sorts = { csort.comparator, "exact", "score", "sort_text", "kind", "label" } },
    }
  end,
}
```

当前排序路径无需编译。仓库保留了可选的 sortd 源码，可用 bash scripts/build-native.sh 构建，默认比较器不会调用它。
词频文件默认为 `vim.fn.stdpath("data") .. "/nvim-coc-lite/frequency.json"`，可通过依赖的 opts.frequency_path 修改。
