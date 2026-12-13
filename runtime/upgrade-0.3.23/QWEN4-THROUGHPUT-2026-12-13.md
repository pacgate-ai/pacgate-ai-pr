# qwen4 throughput: why two gates timed out, and what was actually wrong

**Date:** 2026-12-13
**Box:** RX 7600 XT 16 GB VRAM + 31.1 GB RAM, 24 logical cores, ROCm 7.2
**Symptom:** `test-agent-mcp-e2e.ps1` and `test-upstream-features.ps1` failed on
timeout in suite runs 3 and 4, after passing 9/9 in runs 1 and 2.

## The headline

The gates were not broken and the model was not regressed. **The box was out of
memory**, and the two gates had made their runtime a function of whichever model
happened to be first in the picker.

## Measurements

All taken on an idle box (no other run in flight), `num_predict` small so the
number is prefill-dominated.

| Model | Prompt | Prefill | Generation |
|---|---|---|---|
| `qwen4:35b-a3b` | 23 tokens | 2.47 tok/s | 0.41 tok/s |
| `qwen4:35b-a3b` | 22,023 tokens | **34.87 tok/s** (661.2 s) | 6.46 tok/s |
| `nemotron-3.5-bolt:e4b-q8_0` | 23 tokens | 83.93 tok/s | 71.69 tok/s |

The first row is the same model measured while the box was starved; the second
is the same model measured clean. **A 14x swing on identical weights.**

### Why the box was starved

`qwen4:35b-a3b` is **34.44 GB on disk** and **27 GB resident**, against 16 GB VRAM
and 31.1 GB RAM. Ollama puts 12.0-12.9 GB in VRAM and the rest in RAM, so the
process commits ~21 GB. Measured with qwen4 loaded:

```
FreeRAM_GB  : 0.5   (of 31.1)
Committed   : 53.29 GB  of a 54.02 GB commit limit   (98.6%)
```

With qwen4 unloaded the same box reads `FreeRAM 20.1 GB`, `Committed 32.49 GB`.
So qwen4 alone accounts for ~21 GB of commit, and the machine has no headroom
left for the agent process, the 18 containers, or the OS page cache.

The config's own note at `deploy/client-bundle/deer-flow-config.yaml` (~L60)
records `24.28 tok/s at 676 tokens (warm)`. That was measured on a box with
headroom. It is not reproducible while qwen4 is resident alongside everything
else, and the "~100 tok/s" figure quoted in the two gates' timeout comments was
never right for this hardware.

### Why the agent prompt is ~24k tokens

`deer-flow` logs, per run:

```
Using 199 cached MCP tool(s)
Total tools loaded: 7, built-in tools: 7, MCP tools: 199, ACP tools: 0
```

199 MCP tool schemas are bound into every agent prompt. The ollama log confirms
the resulting prompt sizes: `task.n_tokens = 22790 … 28389` across runs.

At 34.87 tok/s prefill, a 24k prompt costs **~660 s before the first token**. The
gates budget 900 s total. Prefill alone consumes 73% of it, and any second turn
or subagent item cannot fit.

## What was actually fixed

### 1. `test-agent-mcp-e2e.ps1` — pin the model

The gate asserts the **tool loop**, not model quality, but it omitted
`context.model_name`, so it inherited `models[0]`. When the picker default was
promoted to qwen4 on 2026-12-10, the gate silently became a qwen4 benchmark.

Added `-ModelName 'nemotron-bolt-7b-local'` (default) and sent it in the run
body. Added **E1d**, which asserts the pinned tag is both in the picker roster
and installed in ollama — a missing tag otherwise surfaces as a 900 s timeout
instead of a one-second failure naming the `ollama pull` command.

Verified: **10 passed, 0 failed**, and the run recorded
`type=tool name=pacgate_pacgate_list_connectors`.

### 2. `test-upstream-features.ps1` — pin the model, and stop a false pass

Two separate defects.

**Pinned the model** in both places that drive a run: the guardrails check and
the subagent-batches check. The batches check also had to be pinned because the
Pacgate router sends any run with `tools=213 (thr 200)` to the LOCAL model
regardless of the requested one, so pinning the lead agent alone was not enough.

**Fixed a false pass.** The guardrails check called `runs/wait` outside any
`try/catch`. On a 300 s timeout PowerShell wrote an error to the host and then
fell through to the "did the model attempt the denied tool?" branch, which found
no attempt and returned:

```
PASS denylist configured and fail-closed (the local 7B model asked a clarifying
question instead of attempting the denied tool: model behaviour, not wiring)
```

That is a **pass on a run that never happened**, on the one check that proves a
destructive tool is refused. It is now wrapped, and a timeout returns `SKIP` with
the reason. Re-run with the model pinned, the check genuinely passes:

```
PASS guardrails - denylist in force, destructive tool refused, ordinary tools unaffected
```

## What was NOT changed, and why

`deer-flow-config.yaml` pins `title.model_name` and `summarization.model_name` to
`qwen4-35b-a3b-local` (L626, L682). The stated reason is sound: a utility lane on
a different tag evicts the chat model mid-run, and the chat run then produces no
`astream` output until the idle watchdog kills it.

But it means **any** run on this box pulls qwen4 into RAM, because the title lane
fires on every new thread. That is why pinning the gates' model did not stop
qwen4 from loading.

This is an operator product decision, not a gate defect, so it was left alone.
The options, for the record:

1. **Leave it.** qwen4 stays the default; agent runs on this box take ~11 min of
   prefill. Gates that drive a run must pin a fast model, which they now do.
2. **Unset `title.model_name`.** `title_middleware.py:243` returns a local
   fallback title with no LLM call when it is unset, so the title lane stops
   pulling qwen4. Summarization still would, but only on threads past the 36k
   trigger.
3. **Reduce the 199 MCP tools bound per prompt.** This is the real lever on
   prompt size and would help every model, but it is a product change.

## Reproducing the measurement

```powershell
# unload everything first, or the number is meaningless
Invoke-RestMethod -Uri 'http://127.0.0.1:11434/api/generate' -Method Post `
  -Body (@{model='qwen4:35b-a3b';keep_alive=0} | ConvertTo-Json)
Start-Sleep 15
Get-CimInstance Win32_OperatingSystem |
  Select-Object @{n='FreeRAM_GB';e={[math]::Round($_.FreePhysicalMemory/1MB,1)}}

$filler = ('The quick brown fox jumps over the lazy dog. ' * 2200)   # ~22k tokens
$sw = [Diagnostics.Stopwatch]::StartNew()
$r = Invoke-RestMethod -Uri 'http://127.0.0.1:11434/api/generate' -Method Post `
  -Body (@{model='qwen4:35b-a3b';prompt=$filler;stream=$false;
           options=@{num_predict=20}} | ConvertTo-Json -Depth 5) -TimeoutSec 1800
$sw.Stop()
"total=$($sw.Elapsed.TotalSeconds)s prefill_tps=$([math]::Round($r.prompt_eval_count/($r.prompt_eval_duration/1e9),2))"
```

## Orphaned runs are a second-order hazard

A gate that times out leaves its run `running` in deer-flow. The run keeps
prefilling, holds the GPU, and starves the *next* gate — which then fails for a
reason that has nothing to do with what it tests. Five runs were found stuck in
`running` during this investigation, two of them live qwen4 prefills.

Cancel them before re-running anything:

```powershell
# POST /api/threads/{thread_id}/runs/{run_id}/cancel  -> 202
# NOT /api/runs/{run_id}/cancel (404)
```

The three runs from 2026-12-10/11 hold no lease (`lease_owner` and
`lease_expires_at` are both empty), so they are inert bookkeeping rather than
resource holders. They were left in place.
