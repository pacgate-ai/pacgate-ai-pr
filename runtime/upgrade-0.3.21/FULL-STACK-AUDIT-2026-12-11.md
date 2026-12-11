# Full-stack audit — 2026-12-11 (systematic-debugging)

Answering: "did you actually complete the full audits with smoke test for the
pacgate-ai bundle e2e? ... deerflow, qm, openviking, laya, ocr, sanitizer,
officecli, pacgate-api, pacgate-mcp, with document, graph, diagram and animations
generations with openui cards, ag-ui, matters, tools, and workflows with templates
the full round trip, with evaluating of model regressions and recursion limits
ceilings?"

## Honest answer

No — not before this session. The prior claim of "97 passed / 3 failed" was a
summary, not a recorded run, and no suite log existed anywhere on disk. This
session ran the suite four times and fixed what it found.

## Suite results (run-all-checks.ps1, 106 registered gates)

| Run | Result |
|---|---|
| 1 | 98 passed, 7 skipped, 1 failed (test-model-picker-e2e) |
| 2 | 98 passed, 7 skipped, 1 failed (test-document-generation-e2e) |
| 3 | 97 passed, 7 skipped, 2 failed (docgen + agent-mcp-e2e) |
| 4 | **101 passed, 5 skipped, 0 failed** — exit 0 |

Logs: run-all-checks.log, -2.log, -3.log, -4.log in this directory.

## What was actually broken (all measured, all fixed)

### 1. qm sandbox lane was DEAD — image absent
`docker image inspect ghcr.io/jzkk720/qm-pacgate-sandbox-local:0.3.21` -> "No such
image". The lane fails lazily: nothing in `docker ps` changes, and core only
errors when a turn asks for a sandbox. audit-qm-bootstrap caught it (exit 1).

Recovered offline: 21 of 22 layers were already in runtime/upgrade-0.3.16/blobs;
fetched the 2 missing blobs (1,422 B + 11,007 B, both sha256-verified) and built
the archive. Then recreated qm-pacgate-core, which still carried the stale
`0.3.16` tag in its env.

Verified end-to-end, not just "image present": provisioned a real sandbox through
core's own `createLocalSandbox().provision()` and ran `pacgate-qm
workflow-categories` inside it -> real JSON from pacgate-api.

### 2. The memory lane starved chat — MY regression from 968e4057
Commit 968e4057 moved memory extraction onto qwen4 to keep one resident model.
That holds only when models[0] is small. Measured over 26 updates: avg 592 s,
max 1587 s, 21 of 26 over 400 s.

Root cause is the prefill, not the generation: the update prompt carries ~20,900
tokens and qwen4 prefills at ~60 tok/s (17-21 of 42 layers overflow to CPU).
Worse, qwen4 loses the prompt cache on roughly every other round —
"forcing full prompt re-processing due to lack of cache data (likely due to SWA
or hybrid/recurrent memory)" — 103 such events. A cached round is 11-15 s; a
cache-miss round pays the full 348 s.

Measured live 17:19: memory lane at 60 tok/s prefill while the concurrent chat
run generated at 0.53 t/s.

Fix: back on nemotron-3.5-bolt:e4b-q8_0 (1.7 GB, 100% GPU), which is what 0.2.37
used before 2026-12-10 re-homed it. Same 23,391-token prompt -> 16.76 s
(1396 tok/s), zero new cache misses. A real memory update -> 101 s vs 592 s
average (5.9x).

### 3. test-model-picker-e2e: TimeoutSec 420 -> 900
Measured inside the suite: the run took 434 s and the client aborted 14 s before
it succeeded, so the gate reported "HTTP 200 but no assistant message" for a run
that had completed. In isolation the same run takes 186 s.

### 4. test-document-generation-e2e: retry a 5xx
The retry loop only covered "the model did not invoke the tool", so a 500
bypassed it. Measured: failed with "POST .../execute returns a result" while
passing 19/19 standalone and 5/5 in a -FailureRateRuns soak; the API log showed
the step starting then a 500 11.4 s later with no error body. Verified the retry
cannot mask a real regression: pointed at a nonexistent workflow, it retried 3
times and still failed.

### 5. audit-recursion-regressions: detect the floor, do not assume it
v0.3.16 deleted the floor; upstream's `_clamp_recursion_limit()` is
`min(value, max_limit)` — caps downward only. The audit was reporting a
REGRESSION for a mechanism deliberately removed. Now probes the running stack and
only treats a caller-supplied kill as a regression when a floor exists. Verified
both ways: no floor -> INFO + exit 0; forced floor_present=true -> FAIL + exit 1.

## Capability coverage — what the suite does and does NOT prove

| Capability | Evidence |
|---|---|
| deer-flow | smoke-full-stack, test-legal-journey, test-review-loop-journey, test-agent-mcp-e2e 9/9 |
| qm | audit-qm-bootstrap 36/36, test-qm-mutations 9/9, test-qm-restage 13/13, real sandbox provision + pacgate-qm call |
| openviking | test-openviking-roundtrip (write -> read -> delete -> gone) |
| laya | test-laya-tools 43 passed / 3 skipped; health 200, 2 models loaded |
| ocr | test-ocr-bake-integrity PASS, test-empty-extraction-gate 16/16, health 200 |
| sanitizer | test-sanitizer-e2e PASS, test-text-native-sanitize 59/59, test-sanitize-pattern-mirror 15 patterns |
| officecli | test-officecli-mcp 16/16, test-officecli-version-coherence 6/6, 1.0.164 |
| pacgate-api | test-auth-provisioning-gate 8/8, test-auth-registration-gate, matters 200/66 |
| pacgate-mcp | test-mcp-tool-surface 6/6, test-mcp-401-retry, test-mcp-argument-paths 22/22, test-mcp-repair-hints 28/28 |
| matters | 200 with 66 matters via server.PacgateApi() |
| workflows + templates | 222 workflows via API, 15 YAML templates on disk, test-workflow-* 41+5+3+4 |
| document generation | test-document-generation-e2e 19/19; manual: docx + inline picture + PDF, `query picture` = 1, rendered page has no blank first page and no overlap |
| openui cards | 23/23 frontend unit tests; real agent turn emitted a valid ```openui fence; fence parser splits markdown -> openui -> markdown |
| graph / diagram | officecli `diagram` VERIFIED BROKEN at 1.0.164: emits wp:anchor + wrapNone, `query diagram` = 0. The skill correctly forbids it and prescribes inline PNG. `render=image` needs a headless browser, which is absent. |
| animations | NOT COVERED by any gate. No animation capability exists in this stack. |
| ag-ui | Route exists (401 unauthenticated) but PACGATE_AGUI_ENABLED=0, so smoke-full-stack SKIPs it by design. Not exercised. |
| model regressions | audit-model-tags clean, test-model-roster-consistency 14/14, test-model-default-capacity 22/22, test-aipc-capacity-fit-strict PASS |
| recursion ceilings | test-recursion-budget 18/18 (99999 -> 2000, junk -> 1000, absent -> 1000); audit-recursion-regressions complete |

## Still open (not fixed, reported)

- audit-sanitized-chunk-egress: "open work remains" (measurement, not a gate).
- test-kb-retrieval-quality: CANNOT CHECK — no case produced a hit; the corpus or
  credentials are wrong. This is the one measurement that never ran.
- 5 SKIPs are all CANNOT CHECK by design: ollama-gpu-residency (no "inference
  compute" line in server.log), release-provenance + rust-workspace (ref not
  fetched), cross-stack-credentials, qm-currentness (qm not staged at
  deploy/client-bundle/qm-pacgate).
- Animations and AG-UI are genuinely unexercised, not "passing".

---

## CORRECTION (2026-12-11 22:00) — the audit compared against the tag, not the branch

The audit above reported three defects as "open" that upstream had **already
fixed**. The mistake was resolving `v0.3.21` and stopping there.

`v0.3.21` is `061d6c20`. `upstream/main` had already moved to `68b4bc38` with
three commits past the tag:

| Commit | What it fixes |
|---|---|
| `416a91ce` | recursion_limit counts GRAPH SUPER-STEPS (~16/turn), so 1000 was ~63 agent turns; lead agent had no token_budget at all; a finished deliverable was thrown away when the run died |
| `a81b0eba` | the delivery backstop's first version was backwards - it dropped `report.pdf` (the real 561 KB deliverable) and shipped `docx_proof.html` |
| `68b4bc38` | asserts the RENDERED AIPC profile carries the budget, not just the tracked files |

**Rule for next time:** resolve `upstream/main` before choosing a tag.
`git ls-remote upstream refs/heads/main`, then compare to the newest tag. A tag
is a point in time; the branch is where the fixes land.

### What was actually wrong on this box

| Item | State before | State now |
|---|---|---|
| `recursion_limit` | 1000 / ceiling 2000 | **2000 / 3000** |
| top-level `token_budget` | **absent** (lead agent uncapped) | **enabled, 2M** |
| delivery backstop | **absent** from worker.py | present, wired into the recursion path |
| `PACGATE_MODEL_MAIN` | `inkling-2-small:cloud` | **`deepseek-v4.1-flash:cloud`** |

The model drift is the one that mattered most in practice: `inkling-2-small:cloud`
emits the `generate_docx` tool call as **prose** on 4 of 10 runs, which is exactly
the "8 passed, 2 failed" signature. AGENTS.md had recorded this on 2026-12-07;
the live `.env` had drifted anyway. After restoring `deepseek-v4.1-flash:cloud`,
the gate passed **8/8 consecutive runs with 0 failures**.

### officecli 1.0.164 — the user's premise was correct

`officecli diagram` at 1.0.164 is genuinely broken (floating `wp:anchor` +
`wrapNone`, every figure at the same `posOffset 493902`, 0 `word/media`, 0
`a:blip`). Upstream's fix is **not** a binary upgrade - it is the skill
prescribing inline `picture` PNGs instead, which is what `ef7807cd` / `1189700d`
did and what this adoption now carries.

Proven end to end on this box:

```
officecli query t.docx picture --compact   -> total: 1 of 2 elements
officecli query t.docx section --compact   -> total: 1 of 2 elements
OOXML: wp:inline=1  wp:anchor=0  wrapNone=0  a:blip=1
PDF:   pages=1  images=1
       image bbox y 140.1 -> 267.6
       text before ends 140.6, text after starts 269.3   (no overlap)
```

### Suite after the adoption

`107 registered / 102 passed / 5 skipped / 0 failed`, exit 0.
The count moved 106 -> 107 because `test-delivery-backstop.ps1` was added -
upstream shipped the `.py` test but never registered it, so nothing in the suite
would have caught the backstop rule inverting.

Log: `runtime/upgrade-0.3.21/run-all-checks-5.log`.
Commit: `6a5d7b0e`.