"""Exercise real Blink in disposable Neovim processes, including cached providers.
Usage: python3 tests/blink-integration.py --blink ~/.local/share/nvim/lazy/blink.cmp
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time

parser = argparse.ArgumentParser()
parser.add_argument("--blink", required=True, type=Path)
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]
blink = args.blink.expanduser().resolve()
assert (blink / "lua/blink/cmp/init.lua").exists(), blink

def exercise(mode):
    with tempfile.TemporaryDirectory(prefix="coc-sort-blink-") as tmp:
        tmp = Path(tmp)
        socket, frequency, init = tmp / "nvim.sock", tmp / "frequency.json", tmp / "init.lua"
        env = dict(os.environ, COC_SORT_TEST_ROOT=str(root), COC_SORT_TEST_BLINK=str(blink),
                   COC_SORT_TEST_FREQ=str(frequency), COC_SORT_TEST_MODE=mode)
        init.write_text("""
vim.opt.runtimepath:prepend(vim.env.COC_SORT_TEST_BLINK)
vim.opt.runtimepath:prepend(vim.env.COC_SORT_TEST_ROOT)
local adaptive = vim.env.COC_SORT_TEST_MODE == "adaptive"
local sort = require("coc-sort").setup({
  frequency_path = vim.env.COC_SORT_TEST_FREQ, learn_on_accept = true,
  sorting = { mode = adaptive and "adaptive" or "compat" },
})
vim.g.coc_sort_provider_calls = 0
package.preload["coc-sort.test-source"] = function()
  local Source = {}
  function Source.new() return setmetatable({}, {__index=Source}) end
  function Source:get_completions(_, cb)
    vim.g.coc_sort_provider_calls = vim.g.coc_sort_provider_calls+1
    cb({is_incomplete_forward=false,is_incomplete_backward=false,items={
      {label="alphaBeta",kind=1,insertText="alphaBeta",score_offset=100},
      {label="abacus",kind=1,insertText="abacus"},
    }})
  end
  return Source
end
require("blink.cmp").setup({
  keymap = { preset = "none", ["<CR>"] = { "accept", "fallback" } },
  completion = { trigger={prefetch_on_insert=false}, list = { selection = { preselect = true, auto_insert = false } } },
  sources = {
    default = adaptive and { "cached_test" } or { "dictionary" },
    providers = {
      dictionary = {
        name = "Text", module = "coc-sort.word",
        transform_items = function(ctx, items) return sort.tag(ctx, items, 1) end,
      },
      cached_test = {
        name="Cached",module="coc-sort.test-source",
        transform_items=function(ctx,items) return sort.tag(ctx,items,99) end,
      },
    },
  },
  fuzzy = {
    implementation = "prefer_rust_with_warning", frecency = { enabled = false },
    sorts = { sort.comparator, "exact", "score", "sort_text", "kind", "label" },
  },
  cmdline = { enabled = false },
})
""", encoding="utf-8")
        proc = subprocess.Popen(
            ["nvim", "--headless", "-u", str(init), "-i", "NONE", "--listen", str(socket)],
            env=env, cwd=tmp, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        )
        def rpc(*args):
            return subprocess.check_output(["nvim", "--server", str(socket), *args],
                                           env=env, text=True, stderr=subprocess.STDOUT, timeout=8).strip()
        def lua(expr):
            return rpc("--remote-expr", "luaeval("+json.dumps(expr)+")")
        def eventually(fn, expected, timeout=12):
            end = time.monotonic() + timeout
            last = None
            while time.monotonic() < end:
                try:
                    last = fn()
                    if expected(last):
                        return last
                except (subprocess.SubprocessError, OSError, ValueError) as exc:
                    last = repr(exc)
                time.sleep(.08)
            raise AssertionError(last)
        def selected():
            return lua('require("blink.cmp").get_selected_item() and require("blink.cmp").get_selected_item().label or ""')
        try:
            eventually(lambda: rpc("--remote-expr", "1"), lambda x: x == "1")
            if mode == "adaptive":
                rpc("--remote-send", "ia")
                eventually(selected, lambda x: x == "alphaBeta")
                calls = int(lua('vim.g.coc_sort_provider_calls'))
                assert calls > 0, calls
                rpc("--remote-send", "b")
                eventually(selected, lambda x: x == "abacus")
                current_calls = int(lua('vim.g.coc_sort_provider_calls'))
                assert current_calls == calls, (calls, current_calls)
                # Both fuzzy candidates must remain visible, rather than
                # accidentally relying on Blink filtering the old winner.
                count = int(lua('#require("blink.cmp.completion.list").items'))
                assert count == 2, count
                print("PASS adaptive reranks real cached Blink candidates on next keystroke; no new provider call")
                rpc("--remote-send", "<BS>")
                eventually(selected, lambda x: x == "alphaBeta")
                assert int(lua('vim.g.coc_sort_provider_calls')) == calls
                print("PASS cached candidate reranks again after Backspace")
            else:
                rpc("--remote-send", "iarg")
                item = eventually(selected, lambda x: x == "arg")
                count = int(lua('#require("blink.cmp.completion.list").items'))
                assert count >= 2, count
                print(f"PASS real Blink dictionary menu: {count} candidates, selected {item}")
                rpc("--remote-send", "<CR>")
                eventually(lambda: rpc("--remote-expr", "getline(1)"), lambda v: v == "arg")
                learned = eventually(lambda: json.loads(frequency.read_text()), lambda v: v.get("arg") == 1)
                assert learned == {"arg": 1}, learned
                print("PASS real Blink acceptance inserts text and learns exactly once")
            rpc("--remote-send", "<Esc>:qa!<CR>")
            proc.wait(timeout=8)
        finally:
            if proc.poll() is None:
                proc.terminate()
                proc.wait(timeout=8)
            log = proc.stdout.read()
            if log.strip():
                print(log[-2000:])

exercise("compat")
exercise("adaptive")
