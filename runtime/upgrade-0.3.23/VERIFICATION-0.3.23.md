# v0.3.23 upgrade — verification record (2026-12-13)

## Repo
- base `ffdbb055` (v0.3.21 + 8 commits) -> `v0.3.23` `c0225ca6`
- subtree swapped by `read-tree`; verified byte-identical by tree SHA
  `6bfc0988d3cf8ac15cf7bda42f4514fbd87fb0e5`
- 93 local-only files: 91 restored byte-identical, 2 adopted from upstream
  (`test-delivery-backstop.ps1/.py` — ours could not self-dispatch, so it always
  exited 2)
- 17 verbatim deltas re-applied, all verified by `git hash-object`
- 14 three-way merged; 3 conflicts, all resolved by taking upstream
- **4 files are now BYTE-IDENTICAL to 0.3.23** (upstream absorbed our deltas):
  `deer-flow-worker.py`, `test-recursion-budget.ps1`, `run-all-checks.ps1`,
  `hooks.ts`

## Images
All 8 at 0.3.23, verified by `org.opencontainers.image.version` label.
revision = `c0225ca64eaea8c1b5de0453b57c45eaa4a68d4a`

Fetched as 25,170 x 256 KB ranges at 128 concurrency: 103 blobs, 6.13 GB,
all sha256-verified, 52.9 min. `docker pull` stalls on this link after ~2 MB.

## The measured defect this closed

`selftest-budget-vs-recursion.ps1` against the PRE-upgrade config:

    recursion_limit 2000   -> 138 LLM calls
    token_budget 2,000,000 ->  66 LLM calls
    [FAIL] the budget binds at 66 turns, BEFORE recursion's 138.   exit=1

After (6,000,000):

    recursion_limit 2000   -> 138 LLM calls
    token_budget 6,000,000 -> 198 LLM calls
    [PASS] the budget allows 198 calls >= recursion's 138          exit=0

The live stack was capping document builds at ~half its believed allowance.

## Gates (run 1 -> run 2)

Run 1: `registered=114 passed=108 skipped=5 missing=0 failed=1`
  - the one failure was `test-stack-version-coherence.ps1`: the suite's own
    `docker pull` re-pointed `ocr-service:0.3.23` to the registry manifest
    (OCI index) while the container still ran the hand-built archive image
    (docker manifest). `Config` and `RootFS.Layers` were IDENTICAL — only the
    manifest media type and RepoDigests differed. Recreated ocr-service from
    the pulled image; the gate then passed 18/18.

Run 2: `registered=114 passed=109 skipped=5 missing=0 failed=0` — exit 0.
`NO GATE FAILURES: 109 passed, 5 skipped, 0 missing (38 live-stack gates registered)`

## Runs 3-5: three real defects found after the clean baseline

Run 2 was clean, so runs 3-5 were spent on what it did not cover. Each of the
three findings below was a gate that could not fail for the right reason.

| Run | Result | What it exposed |
|---|---|---|
| 3 | 103 passed, 7 skipped, 5 failed | overlapped a repair restart; `test-deer-flow-checkpoints` found a runaway thread |
| 4 | 108 passed, 5 skipped, 2 failed | both timeouts: `test-upstream-features`, `test-agent-mcp-e2e` |
| 5 | **110 passed, 5 skipped, 0 failed** | clean, after all three fixes |

### 1. The round-trip gate had been dead since 0.2.33

`test-document-roundtrip-e2e.ps1` was written 2026-11-06 and **never registered**
in `run-all-checks.ps1`. The 0.2.33 egress chokepoint (2026-11-08) made
`/extract` answer `409 conflict: document is 'pending'` for any unsanitized
document, so all three of its `/extract` call sites had been failing since then.
`test-format-coverage-e2e.ps1` documents the same fix at its step 2.

Fixed: 3 `/extract` -> `POST /sanitize` with `{"data_level":"T3"}`, reading
`sanitized_text`; 2 assertions inverted (the redaction ledger stores digests only,
so absence of the identifier IS the proof extraction read it). Registered at
`run-all-checks.ps1:774`. Now **33 passed, 0 failed**.

### 2. The retention tool could not see the thread it exists to reclaim

`clean-thread-workspaces.ps1` posted bare `{}` to `/api/threads/search`, which is
`limit: int = Field(default=100, ge=1, le=1000)` (`threads.py:516`). It saw 100 of
250 threads, and the runaway was outside the page. Fixed to `{"limit":1000}` ->
239 threads visible, runaway appeared as a candidate.

The runaway itself: thread `92433a18` ("Loan Agreement Document Review") held
**7,356 checkpoints** and 10,251 writes. Deleted via the API (525.6 s), then
`repair-deer-flow-checkpoints.ps1` reclaimed the 944 MB WAL. Store went
50,836 -> 43,480 rows, 4,935 MB, WAL 0 MB. Detail:
`CHECKPOINT-REMEDIATION-2026-12-13.md`.

### 3. Two gates timed out because they inherited the picker default

Neither was a regression. Both omitted `context.model_name`, so their runtime
became a function of whichever model sat first in the picker; when the default was
promoted to qwen4 on 2026-12-10, both silently became qwen4 benchmarks.

Measured on this box, idle: qwen4 prefills a 22,023-token prompt in **661.2 s**
(34.87 tok/s) against a 900 s budget, because 199 MCP tool schemas are bound into
every agent prompt. The same run on `nemotron-3.5-bolt:e4b-q8_0` takes **81.9 s**.

Both gates now pin `-ModelName nemotron-bolt-7b-local`. `test-agent-mcp-e2e` also
gained **E1d**, asserting the pinned tag is in the roster AND installed, so a
missing tag fails in one second instead of surfacing as a 900 s timeout.

The guardrails check in `test-upstream-features.ps1` also had a **false pass**: its
`runs/wait` sat outside any `try/catch`, so a 300 s timeout fell through to the
"did the model attempt the denied tool?" branch, found no attempt, and returned
PASS — on the one check that proves a destructive tool is refused. A timeout now
returns SKIP with the reason. Full detail: `QWEN4-THROUGHPUT-2026-12-13.md`.

The 5 skips are all CANNOT CHECK by design:
- `test-release-provenance` — the published revision is not an ancestor of HEAD
  (unrelated histories); the images' revision labels are verified separately by
  `test-stack-version-coherence`, which passes 18/18.
- `test-rust-workspace` — the ref is not fetched.
- `test-cross-stack-credentials` — needs companion credentials.
- `test-deer-flow-checkpoints` — store too large to verify.
- `test-qm-currentness` — defaults to a staged dir this box does not use
  (KNOWN-UPSTREAM-DEFECTS.md).

## Spot checks
- matters: 200, 66 (unchanged)
- missing matter: 404 (the `adb61f99` fix, first observable on this box)
- recursion clamp live: 1000 honoured, 99999 -> 3000, junk -> 2000
- prompt contract: 9/9
- docgen: 19/19, real 4415-byte OOXML, CJK intact
- delivery backstop: 18/18 (pre-upgrade: exit 2 unconditionally)
- qm sandbox lane: image inspect exit 0; holder established

## Deviations
- `test-qm-currentness.ps1` SKIPs: it defaults to `deploy/client-bundle/qm-pacgate`
  but this box runs qm from `deploy/qm-pacgate`. Known upstream limitation,
  recorded in KNOWN-UPSTREAM-DEFECTS.md.
- `setup-qm.ps1` keeper `-StagedDir` patched locally (upstream passes the bundle
  dir, where no compose.qm.yaml exists).
