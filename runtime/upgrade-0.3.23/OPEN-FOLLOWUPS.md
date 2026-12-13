# Open follow-ups after the 0.3.23 pin (2026-12-13)

## 1. The three Rust deltas are in NO published image (pre-existing)

`extract.rs::cached_extraction_completeness`, `sanitize.rs::extraction_incomplete`
and `ingest.rs::reingest_sanitized_chunks_at` exist only in this fork. Verified:

    git grep -c extraction_incomplete v0.3.23^{commit} -- pacgate-ai/crates/   -> no match
    GET /api/matters/<id>/documents                                            -> no extraction_incomplete key

`build-ghcr.yml` builds from JZKK720/pacgate-ai-pr, which does not carry them.
Closing this needs a release cut from a branch that does - out of scope for a
pin-to-published-images upgrade. NOT a regression introduced by 0.3.23.

## 2. `test-qm-currentness.ps1` defaults to a staged dir this box does not use

See KNOWN-UPSTREAM-DEFECTS.md. Run with `-StagedDir deploy/qm-pacgate`.

## 3. The tool-schema floor is the real lever (~27k of ~29k per call)

`tool_search.enabled` is true but is NOT deferring schemas. Making it defer would
cut the floor and multiply the effective call budget, but it changes tool
selection for every agent. Upstream tracks this in
`docs/superpowers/plans/2026-12-12-release-request-docgen.md` under
"Not attempted, deliberately".

## 4. `fork/main` carries three fixes upstream does not

`cec690ae`, `ebf25109`, `ee8d17f2` - a divergent lineage from `f9cd3e1e`
(v0.3.16). `cec690ae`'s declared-tool check IS in 0.3.23 (as `c39a9d0a`), so it
is superseded. `ee8d17f2` is a model swap to `deepseek-v4.1-flash:cloud` that
this box already runs. Re-evaluate `ebf25109` before the next sync.

## 5. Animations and AG-UI remain unexercised

No animation capability exists in this stack. `PACGATE_AGUI_ENABLED=0`, so
`smoke-full-stack` SKIPs AG-UI by design. Both are genuinely untested, not passing.

## 6. `test-kb-retrieval-quality` still CANNOT CHECK

No case produced a hit; the corpus or credentials are wrong. This is the one
measurement that has never run. Unchanged by 0.3.23.

## 7. Four files are now byte-identical to upstream

`deer-flow-worker.py`, `test-recursion-budget.ps1`, `run-all-checks.ps1`,
`hooks.ts`. Upstream absorbed our deltas. **Do not re-apply them on the next
sync** - they are no longer local deltas. The local-deltas list shrinks from 31
to 27.
