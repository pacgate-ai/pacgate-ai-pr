# Gates the recursion-time delivery backstop, which nothing in the suite ran.
#
# WHY THIS GATE EXISTS: upstream added scripts/test-delivery-backstop.py in
# a81b0eba (29 assertions) but never registered it in run-all-checks.ps1, so the
# only thing that proved the backstop worked was a human typing the command. The
# suite launches gates with `pwsh -File`, which cannot run a .py directly, so
# this wrapper exists to put the assertions under the suite's job.
#
# WHAT IT GUARDS: the single most expensive failure on this stack is a FINISHED
# document that never reaches the user. Measured 2026-12-10 (thread 46be0b39):
# the PDF was complete in workspace/ at 22:55 and the DOCX at 22:56, and the run
# then spent every remaining super-step on inspect_*/qa_* scripts and died at the
# recursion ceiling without copying to outputs/. The worker now ships a provably
# stable file itself when a run is about to report a step-limit failure.
#
# The first version of that rule preferred "named" files and DROPPED report.pdf
# - the actual 561,434-byte deliverable - while shipping docx_proof.html, which
# is scratch. The test replays that exact file mix, so this gate is what stops
# the rule from silently inverting again.
#
# Exit codes: 0 pass, 1 real failure, 2 cannot check. "Cannot check" is never a pass.

$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')

$test = 'scripts/test-delivery-backstop.py'
if (-not (Test-Path $test)) {
    Write-Host "  exit 2 - $test not found; the backstop test moved and this gate is checking nothing" -ForegroundColor Yellow
    exit 2
}

# The test imports `deerflow.runtime.runs.worker`, which only exists inside the
# deer-flow image - the host has no deerflow package, so running it here exits 2
# with "cannot import". It must run in the container.
#
# `scripts/` is not bind-mounted, so the file is copied in. The replay case reads
# the real failed thread from /app/backend/.deer-flow/users/..., which IS mounted
# (data/deer-flow -> /app/backend/.deer-flow), so the replay is not skipped.
$container = 'deer-flow'
$probe = docker inspect $container --format '{{.State.Running}}' 2>&1
if ($LASTEXITCODE -ne 0 -or "$probe".Trim() -ne 'true') {
    Write-Host "  exit 2 - container '$container' is not running; cannot check the backstop" -ForegroundColor Yellow
    exit 2
}

Write-Host '=== delivery backstop ===' -ForegroundColor Cyan
docker cp $test "${container}:/tmp/test-delivery-backstop.py" 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Host '  exit 2 - could not copy the test into the container' -ForegroundColor Yellow
    exit 2
}

$out = docker exec $container /app/backend/.venv/bin/python /tmp/test-delivery-backstop.py 2>&1
$code = $LASTEXITCODE
$out | ForEach-Object { Write-Host "  $_" }

if ($code -eq 0) {
    Write-Host '  PASS  delivery backstop ships the deliverable and excludes scratch renders' -ForegroundColor Green
    exit 0
}
if ($code -eq 2) {
    Write-Host '  exit 2 - the backstop test could not run (stack unreachable)' -ForegroundColor Yellow
    exit 2
}
Write-Host '  FAIL  delivery backstop assertions failed' -ForegroundColor Red
exit 1
