# Checkpoint store remediation — 2026-12-13

## What the new gate found

`test-deer-flow-checkpoints.ps1` (rewritten upstream in 7ae9001f) failed on this
box with a REAL finding, not a gate bug:

    [FAIL] thread 92433a18 holds 7,356 checkpoints (limit 5,000); total rows 50,820

Thread `92433a18-1068-4804-a993-a939a92a7498` ("Loan Agreement Document Review",
user 0f5f5a9c) was created 2026-11-17 and last active 2026-11-18. It held 7,356
checkpoints and 10,251 `writes` rows — a runaway loop writing a whole-snapshot
checkpoint per super-step (`checkpoint_channel_mode=full`).

## The remedy the gate names could not reach it

The gate's own failure text says to run
`clean-thread-workspaces.ps1 -OlderThanDays 1`. That tool could not see the
thread, because it posted a bare `{}` to `/api/threads/search`, and that endpoint
is `limit: int = Field(default=100, ge=1, le=1000)` (deer-flow threads.py:516).
It returned the newest 100 of 250 threads. The worst offender was outside the page.

Fixed: the tool now sends `limit=1000`. 100 -> 239 threads visible, and 92433a18
appeared as a candidate.

## What was actually done

1. Deleted ONLY the runaway thread, through the API (the tool's own safe path:
   `DELETE /api/threads/{id}` removes the directory, the checkpoints and the
   metadata together). HTTP 200 in 525.6 s — 7,356 checkpoints is a lot of rows.
   Verified: 7,356 -> 0; total 50,836 -> 43,480.
2. The delete left a 944 MB WAL (deleting rows does not shrink the file). Ran
   `repair-deer-flow-checkpoints.ps1`, which stops deer-flow, backs up db+wal,
   runs `wal_checkpoint(TRUNCATE)`, and restarts. Result: `busy=0`, WAL absent,
   `quick_check` sound, db 4,935 MB.
3. Backup kept at `C:\Users\pacga\pacgate-backup\deerflow-checkpoints-20261213-192626`.

## After

    [PASS] the WAL is within bounds (0 MB)
    [PASS] the store opens (journal_mode=wal, ...)
    [PASS] quick_check reports a sound file
    [PASS] no thread exceeds 5,000 checkpoints (deepest: 4,003; 43,530 rows total)
    [PASS] a checkpoint row can be written and removed
    RESULT: 5 passed

## Still open

The deepest remaining thread holds 4,003 checkpoints — under the 5,000 limit but
the same shape. 226 threads are older than 1 day and eligible for the retention
tool. Reclaiming them is an operator decision (it deletes run history), so it was
NOT done here. The recurrence is also unaddressed: `checkpoint_channel_mode` is
still `full`. Setting it to `delta` is the documented fix and requires a restart.
