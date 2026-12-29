-- nvim -u NONE -i NONE --headless -l tests/run.lua
local root = vim.fn.getcwd()
vim.opt.runtimepath:prepend(root)
local csort = require("coc-sort")
local frequency = require("coc-sort.frequency")
local Word = require("coc-sort.word")
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
local path = dir .. "/frequency.json"
local passed = 0
local function check(name, ok)
  assert(ok, "FAIL " .. name)
  passed = passed + 1
  print("ok " .. name)
end
local function write(filename, lines) assert(vim.fn.writefile(lines, filename) == 0) end
local function data(filename) return vim.json.decode(table.concat(vim.fn.readfile(filename), "\n")) end
local function context(query) return { get_keyword = function() return query end } end
local function items(source, q)
  local result
  source:get_completions(context(q), function(r) result = r end)
  assert(result.is_incomplete_forward and result.is_incomplete_backward)
  return result.items
end
local function labels(xs) return table.concat(vim.tbl_map(function(x) return x.label end, xs), ",") end
local function setup(extra)
  csort.setup(vim.tbl_extend("force", { frequency_path = path, freq_reload_s = 0 }, extra or {}))
end

write(path, { '{"delta":50}' })
setup()
check("cap and lowercase", frequency.bonus("DELTA") == 12)
csort.count_accept({ label = "NewWord" })
write(path, { '{"delta":51,"external":7}' })
frequency.reload(true)
check("pending survives reload", frequency.bonus("newword") == 2)
check("latest external data visible", frequency.bonus("external") == 12)
check("save merges local and external counts", frequency._flush() and data(path).delta == 51 and data(path).newword == 1)
check("external key preserved", data(path).external == 7)
csort.count_accept({ label = "newword" })
vim.wait(1200, function() return data(path).newword == 2 end, 20)
check("debounced save", data(path).newword == 2)
local other = dir .. "/new.json"
csort.count_accept({ label = "switch" })
csort.setup({ frequency_path = other, freq_reload_s = 0 })
check("path switch persists old increments", data(path).switch == 1)
check("path switch does not leak frequency", frequency.bonus("delta") == 0)
setup()
check("reload old data", frequency.bonus("delta") == 12)

local out = csort.tag(context("d"), {
  {label="delta", insertText="a", kind=1},
  {label="delta", insertText="a", kind=1},
  {label="delta", insertText="b", kind=1},
  {label="zzz"},
}, 99)
check("duplicates removed but distinct insertions preserved", #out == 3)
check("blink owns matching, no premature filtering", out[3].label == "zzz")
local distinct=csort.transform(context("d"), {
  {label="delta",source_id="lsp",additionalTextEdits={{newText="a"}}},
  {label="delta",source_id="lsp",additionalTextEdits={{newText="b"}}},
  {label="delta",source_id="dictionary",additionalTextEdits={{newText="a"}}},
})
check("different edit actions and sources survive dedup", #distinct == 3)

check("metadata priority and frequency", out[1].coc_priority == 99 and out[1].coc_bonus == 12)
check("prefix and fuzzy tags", out[1].coc_match == 1 and out[3].coc_match == 0)
check("compat score override", csort.comparator({coc_priority=1, score=80}, {coc_priority=99, score=70}))
check("compat priority tie", csort.comparator({coc_priority=99, score=70}, {coc_priority=1, score=70}))
check("numeric sortText safe", csort.comparator({coc_priority=1, sortText=1}, {coc_priority=1, sortText=2}))
check("untagged delegated", csort.comparator({}, {}) == nil)
local a={coc_priority=1, source_id="a", sortText="a", coc_bonus=0}
local b={coc_priority=1, source_id="a", sortText="b", coc_bonus=12}
local c={coc_priority=1, source_id="b", sortText="a", coc_bonus=6}
check("strict transitive source tie", csort.comparator(a,b) and csort.comparator(b,c) and csort.comparator(a,c) and not csort.comparator(c,a))
setup({ sorting={mode="adaptive", frequency_score_weight=1} })
check("adaptive exact before prefix", csort.comparator({coc_priority=1,coc_match=2,score=10}, {coc_priority=99,coc_match=1,score=90}))
check("adaptive learned priority within equal source tier", csort.comparator({coc_priority=1,coc_match=1,score=48,coc_bonus=12}, {coc_priority=1,coc_match=1,score=50}))
check("adaptive source priority preserved", csort.comparator({coc_priority=99,coc_match=1,score=10}, {coc_priority=1,coc_match=1,score=99,coc_bonus=12}))

local d1,d2=dir.."/one.txt",dir.."/two.txt"
write(d1,{"Delta","delta","dark","drive"})
write(d2,{"dawn","dark","Dusk","delta"})
local src=Word.new({dictionary_files={d1,dir.."/missing.txt",d2}, max_items=10})
check("multi-file, uppercase and missing file handling", #items(src,"D") == 6)
check("case-sensitive source independent", labels(items(Word.new({dictionary_files={d1,d2},case_insensitive=false}),"D")) == "Delta,Dusk")
check("exact match outranks learned nonexact", items(src,"dark")[1].label == "dark")
write(d1,{"newword","newer"})
check("file reload does not leak obsolete words", #items(src,"dr") == 0 and #items(src,"new") == 2)
check("other source retains its own dictionary", #items(Word.new({dictionary_files={d2}}),"da") == 2)
local real=items(Word.new({}),"arg")
check("bundled 10k dictionary", #real > 0 and real[1].label == "arg")
check("LSP insertion field", real[1].insertText == real[1].label)
check("stable sortText preserves dictionary ranking", real[1].sortText < real[2].sortText)
check("result limit", #items(Word.new({max_items=2}),"a") == 2)
check("minimum prefix length", #items(Word.new({min_length=2}),"a") == 0)

setup({learn_on_accept=true})
vim.api.nvim_exec_autocmds("User",{pattern="BlinkCmpAccept",data={item={label="eventword"}}})
check("accept event learns exactly once", frequency._flush() and data(path).eventword == 1)
setup({learn_on_accept=true})
vim.api.nvim_exec_autocmds("User",{pattern="BlinkCmpAccept",data={item={label="eventword"}}})
check("setup does not duplicate event listeners", frequency._flush() and data(path).eventword == 2)
setup()
vim.api.nvim_exec_autocmds("User",{pattern="BlinkCmpAccept",data={item={label="eventword"}}})
check("legacy manual mode does not double count", frequency._flush() and data(path).eventword == 2)

-- Keep malformed external data intact rather than overwriting it.
csort.count_accept({label="pending"})
write(path,{"bad json"})
check("malformed storage stays intact", not frequency._flush() and vim.fn.readfile(path)[1]=="bad json")
write(path,{'{"restored":1}'})
check("pending retries on recovered file", frequency._flush() and data(path).pending==1 and data(path).restored==1)

local daemon=require("coc-sort.sortd")
local rows={{ltext="delta",priority=1},{ltext="dropbar",priority=1},{ltext="zzz",priority=1}}
daemon.setup({path=root.."/native/sortd", timeout_ms=200})
if vim.fn.executable(root.."/native/sortd")==1 then
  local ranked=daemon.rank(rows,"d")
  check("native daemon independent roundtrip", ranked and #ranked==2 and ranked[1]==1 and ranked[2]==2)
  check("native daemon empty result", #daemon.rank(rows,"nonexistent")==0)
  daemon.reset()
end
daemon.setup({path=dir.."/missing",timeout_ms=20})
check("optional native unavailable is safe", daemon.rank(rows,"d")==nil)
check("default never requires daemon", not csort.stats().sortd_running)
print(("ALL PASS (%d)"):format(passed))
vim.fn.delete(dir,"rf")
