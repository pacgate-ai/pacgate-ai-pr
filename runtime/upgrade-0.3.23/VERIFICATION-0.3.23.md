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
