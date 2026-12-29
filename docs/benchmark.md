# Local comparative benchmark

Measured 2026-12-29 in Ubuntu-26.04 (WSL), same Neovim 0.13 and installed blink.cmp 1.10-series runtime on the same machine, sequential comparison with commit `e8e4b06`. The measured Lua hot paths are dictionary retrieval and transform/tagging; these do not measure complete editor UI latency or network/LSP response times. Numbers vary by hardware, data and cache state.

| Workload | Baseline p50 (ms) | Optimized p50 (ms) | Baseline p95 (ms) | Optimized p95 (ms) |
|---|---:|---:|---:|---:|
| Bundled 10k dictionary, mixed prefixes | 0.118 | 0.017 | 0.569 | 0.137 |
| Synthetic 100k dictionary, narrow prefixes | 3.886 | 0.056 | 4.623 | 0.088 |
| Synthetic 100k dictionary, repeated broad prefix | 62.159 | 0.010 | 69.800 | 0.051 |
| Synthetic 100k dictionary, broad prefix (cache off) | 62.477 | 8.517 | 69.806 | 13.618 |
| 3,000 unique simple LSP candidates | 1.643 | 0.308 | 3.547 | 0.358 |
| 1,500 unique candidates with text edits | 2.862 | 0.119 | 3.103 | 0.214 |

The sums of returned candidate counts matched for every benchmark workload. The regression suite compares bounded heap output against exhaustive top-k, verifies invalidation and dedup semantics, and exercises the real Blink UI path with reused candidates. Index construction is excluded from these warmed timings, and duplicate-heavy LSP lists incur additional metadata comparison. The ranked cache is per source, bounded by prefix count, and invalidated by dictionary file changes or frequency revision.

Run locally from the repo root:

```sh
nvim -u NONE -i NONE --headless --cmd "set runtimepath^=$HOME/.local/share/nvim/lazy/blink.cmp" -l tests/benchmark.lua
```
