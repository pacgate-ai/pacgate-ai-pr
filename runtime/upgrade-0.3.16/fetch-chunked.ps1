# Fetch every GHCR blob for the eight 0.3.16 images as many SMALL ranged chunks.
#
# WHY CHUNKS. Measured on this link: a single connection to ghcr.io stalls after
# roughly 2 MB (curl sits at 0% CPU with the socket open and no further bytes),
# so one-request-per-blob tops out around 16 KB/s no matter how many blobs run in
# parallel. Throughput scales with the NUMBER of concurrent range requests, not
# with their size: 8 parallel 4 MB ranges gave 186 KB/s, 32 gave 609 KB/s. So the
# unit of work here is a 2 MB range, and the whole 6.2 GB set becomes ~3200
# independent jobs. That keeps every connection short-lived, below the stall
# point, and lets the link saturate.
#
# RESUMABLE. A chunk is only written to its final name once its byte count
# matches the range, and blobs whose assembled size and sha256 both check out are
# skipped on a re-run. Killing this script loses at most the in-flight chunks.

param(
    [int]$ChunkBytes = 256KB,
    [int]$Concurrency = 128,
    [int]$MaxPasses = 40
)

$ErrorActionPreference = 'Continue'
$env:HTTP_PROXY = ''; $env:HTTPS_PROXY = ''; $env:http_proxy = ''; $env:https_proxy = ''
$root    = 'C:\Users\pacga\github-pr\pacgate-law\runtime\upgrade-0.3.16'
$blobDir = Join-Path $root 'blobs'
$chunkDir = Join-Path $root 'chunks'
New-Item -ItemType Directory -Force -Path $blobDir, $chunkDir | Out-Null

$need = Get-Content (Join-Path $root 'blobs.json') -Raw | ConvertFrom-Json
$repoMap = Get-Content (Join-Path $root 'blob-repo-map.json') -Raw | ConvertFrom-Json

# One token per repo, reused by every chunk of every blob in that repo.
$tokens = @{}
foreach ($repo in ($repoMap.PSObject.Properties.Value | Sort-Object -Unique)) {
    $tokens[$repo] = (& curl.exe -s --max-time 30 "https://ghcr.io/token?scope=repository:jzkk720/${repo}:pull&service=ghcr.io" | ConvertFrom-Json).token
}
Write-Host ("tokens acquired for {0} repos" -f $tokens.Count)

# ── build the job list ──────────────────────────────────────────────────────
$blobs = @()
foreach ($prop in $need.PSObject.Properties) {
    $digest = $prop.Name
    $size = [long]$prop.Value
    $safe = $digest.Replace(':', '_')
    $dest = Join-Path $blobDir $safe
    if ((Test-Path $dest) -and ((Get-Item $dest).Length -eq $size)) {
        $actual = 'sha256:' + (Get-FileHash $dest -Algorithm SHA256).Hash.ToLower()
        if ($actual -eq $digest) { continue }
        Remove-Item $dest -Force
    }
    $blobs += [pscustomobject]@{ Digest = $digest; Size = $size; Safe = $safe; Repo = $repoMap.$digest }
}
$totalBytes = ($blobs | Measure-Object -Property Size -Sum).Sum
Write-Host ("blobs to fetch = {0}, bytes = {1:N1} MB" -f $blobs.Count, ($totalBytes / 1MB))

$jobs = @()
foreach ($b in $blobs) {
    $dir = Join-Path $chunkDir $b.Safe
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $n = [int][math]::Ceiling($b.Size / $ChunkBytes)
    for ($i = 0; $i -lt $n; $i++) {
        $start = [long]$i * $ChunkBytes
        $end = [Math]::Min($start + $ChunkBytes - 1, $b.Size - 1)
        $want = $end - $start + 1
        $part = Join-Path $dir ('{0:D5}.part' -f $i)
        if ((Test-Path $part) -and ((Get-Item $part).Length -eq $want)) { continue }
        $jobs += [pscustomobject]@{
            Digest = $b.Digest; Repo = $b.Repo; Part = $part
            Start = $start; End = $end; Want = $want
        }
    }
}
Write-Host ("chunks to fetch = {0}" -f $jobs.Count)
if ($jobs.Count -eq 0) { Write-Host 'nothing to do'; exit 0 }

$sw = [System.Diagnostics.Stopwatch]::StartNew()
for ($pass = 1; $pass -le $MaxPasses -and $jobs.Count -gt 0; $pass++) {
    Write-Host ""
    Write-Host ("=== pass {0}: {1} chunks, {2:N1} MB ===" -f $pass, $jobs.Count, (($jobs | Measure-Object -Property Want -Sum).Sum / 1MB))
    $tokSnap = $tokens
    # -Parallel blocks do not capture parent variables, and `$using:` rejects an
    # index expression, so the token map is handed over as environment variables
    # (one per repo) and read back inside the worker.
    foreach ($k in $tokSnap.Keys) { Set-Item -Path "env:GHTOK_$k" -Value $tokSnap[$k] }
    $jobs | ForEach-Object -Parallel {
        $j = $_
        $tok = (Get-Item -Path "env:GHTOK_$($j.Repo)").Value
        $url = "https://ghcr.io/v2/jzkk720/$($j.Repo)/blobs/$($j.Digest)"
        $tmp = $j.Part + '.tmp'
        & curl.exe -s -L --max-time 300 --retry 2 --retry-delay 2 `
            -r "$($j.Start)-$($j.End)" -H "Authorization: Bearer $tok" -o $tmp $url 2>$null
        if ((Test-Path $tmp) -and ((Get-Item $tmp).Length -eq $j.Want)) {
            Move-Item $tmp $j.Part -Force
        } else {
            Remove-Item $tmp -Force -ErrorAction SilentlyContinue
        }
    } -ThrottleLimit $Concurrency
    $sw2 = [System.Diagnostics.Stopwatch]::StartNew()
    # recompute what is still missing
    $still = @()
    foreach ($j in $jobs) {
        if (-not ((Test-Path $j.Part) -and ((Get-Item $j.Part).Length -eq $j.Want))) { $still += $j }
    }
    Write-Host ("pass {0} done: {1} chunks still missing ({2:N1} MB), elapsed {3:N1} min" -f $pass, $still.Count, (($still | Measure-Object -Property Want -Sum).Sum / 1MB), $sw.Elapsed.TotalMinutes)
    $jobs = $still
}
$sw.Stop()

# ── assemble and verify ────────────────────────────────────────────────────
Write-Host ""
Write-Host 'assembling...'
$ok = 0; $bad = 0
foreach ($b in $blobs) {
    $dir = Join-Path $chunkDir $b.Safe
    $parts = Get-ChildItem $dir -Filter '*.part' -ErrorAction SilentlyContinue | Sort-Object Name
    if (-not $parts) { Write-Host "MISSING $($b.Digest)"; $bad++; continue }
    $dest = Join-Path $blobDir $b.Safe
    $fs = [System.IO.File]::Create($dest)
    try {
        foreach ($p in $parts) {
            $in = [System.IO.File]::OpenRead($p.FullName)
            try { $in.CopyTo($fs) } finally { $in.Dispose() }
        }
    } finally { $fs.Dispose() }
    if ((Get-Item $dest).Length -ne $b.Size) {
        Write-Host "SIZE MISMATCH $($b.Digest) got $((Get-Item $dest).Length) want $($b.Size)"; $bad++; continue
    }
    $actual = 'sha256:' + (Get-FileHash $dest -Algorithm SHA256).Hash.ToLower()
    if ($actual -eq $b.Digest) { $ok++; Remove-Item $dir -Recurse -Force } else { Write-Host "CORRUPT $($b.Digest) got $actual"; $bad++ }
}
Write-Host ""
Write-Host "VERIFY: ok = $ok ; bad = $bad ; elapsed = $([math]::Round($sw.Elapsed.TotalMinutes,1)) min"
