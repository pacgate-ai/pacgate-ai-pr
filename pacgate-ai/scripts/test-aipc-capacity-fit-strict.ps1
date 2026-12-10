# Thin wrapper so the suite can run the capacity gate in SHIPPING mode.
#
# WHY THIS EXISTS. run-all-checks.ps1 invokes each gate as
# `& $psLauncher -NoProfile -File $s` with no arguments, but
# test-aipc-capacity-fit.ps1 only fails when given -Strict. Registering the
# capacity script itself in the gate list would therefore keep passing while an
# over-cap model shipped - which is exactly what happened: the script already
# knew about a 25 GB entry, and it sat in the measurements list, whose whole
# contract is to ignore the exit code.
#
# The interactive command (`test-aipc-capacity-fit.ps1` with no flag) stays
# advisory on purpose: the 96 GiB dev box can run all of it, and a developer
# should not be blocked from seeing the full size table.
#
# Pacgate 2026-12-10: this wrapper now passes the SAME budget install.ps1 uses.
# The shipped compact config carries a mixed-residency default (qwen4:35b-a3b,
# 36 GB on disk / 27 GB resident), and install.ps1 grants VRAM + (RAM - 8 GB)
# for it. Judging that same config against VRAM alone made this gate fail the
# very default the installer accepts - a gate contradicting the installer is
# worse than no gate, because it trains operators to ignore it. The stop is
# unchanged: a model that exceeds VRAM + RAM still reports OVER_CAP and still
# fails under -Strict.

[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'

$ramGB = 0
try {
    $ramGB = [int][math]::Floor((Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).TotalPhysicalMemory / 1GB)
} catch { $ramGB = 0 }

$gateArgs = @{ Strict = $true }
if ($ramGB -gt 0) {
    $gateArgs['SystemRamGB'] = $ramGB
    $gateArgs['AllowMixedResidency'] = $true
}
& (Join-Path $PSScriptRoot 'test-aipc-capacity-fit.ps1') @gateArgs
exit $LASTEXITCODE
