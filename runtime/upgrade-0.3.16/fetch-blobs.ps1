param([int]$Concurrency = 48)

$ErrorActionPreference = 'Continue'
$env:HTTP_PROXY = ''; $env:HTTPS_PROXY = ''; $env:http_proxy = ''; $env:https_proxy = ''
$root = 'C:\Users\pacga\github-pr\pacgate-law\runtime\upgrade-0.3.16'
$blobDir = Join-Path $root 'blobs'
New-Item -ItemType Directory -Force -Path $blobDir | Out-Null

$repos = @('pacgate-mcp','pacgate-api','ocr-service','openviking-postgres',
           'deer-flow-pacgate','deer-flow-frontend-pacgate','laya-serve','qm-pacgate-sandbox-local')

$need = [ordered]@{}
foreach ($r in $repos) {
    $tok = (& curl.exe -s --max-time 30 "https://ghcr.io/token?scope=repository:jzkk720/${r}:pull&service=ghcr.io" | ConvertFrom-Json).token
    $idxRaw = & curl.exe -s --max-time 60 -H "Authorization: Bearer $tok" `
        -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json' `
        "https://ghcr.io/v2/jzkk720/${r}/manifests/0.3.16"
    [System.IO.File]::WriteAllText((Join-Path $root "manifests\$r.index.json"), $idxRaw)
    $idx = $idxRaw | ConvertFrom-Json
    $amd = $idx.manifests | Where-Object { $_.platform.architecture -eq 'amd64' -and $_.platform.os -eq 'linux' } | Select-Object -First 1
    if (-not $amd) { $amd = $idx }
    $mfRaw = & curl.exe -s --max-time 60 -H "Authorization: Bearer $tok" `
        -H 'Accept: application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' `
        "https://ghcr.io/v2/jzkk720/${r}/manifests/$($amd.digest)"
    [System.IO.File]::WriteAllText((Join-Path $root "manifests\$r.manifest.json"), $mfRaw)
    $mf = $mfRaw | ConvertFrom-Json
    $new = 0
    foreach ($l in $mf.layers) { if (-not $need.Contains($l.digest)) { $need[$l.digest] = [long]$l.size; $new++ } }
    Write-Host ("resolved {0,-30} layers={1,3} new={2,3}" -f $r, $mf.layers.Count, $new)
}

$missing = @($need.Keys | Where-Object { -not (Test-Path (Join-Path $blobDir ($_ -replace ':','_'))) })
$totalBytes = 0
foreach ($k in $missing) { $totalBytes += $need[$k] }
Write-Host ""
Write-Host ("blobs total = {0}, missing = {1}, bytes to fetch = {2:N1} MB" -f $need.Count, $missing.Count, ($totalBytes / 1MB))

# A plain hashtable of digest -> size, snapshotted for the workers. $using: cannot
# take an index expression, so the whole map is passed and indexed inside.
$sizeMap = @{}
foreach ($k in $need.Keys) { $sizeMap[$k] = [long]$need[$k] }
[System.IO.File]::WriteAllText((Join-Path $root 'blobs.json'), ($sizeMap | ConvertTo-Json))

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$missing | ForEach-Object -Parallel {
    $digest = $_
    $sizes = $using:sizeMap
    $size = $sizes[$digest]
    $dir = $using:blobDir
    $dest = Join-Path $dir ($digest -replace ':','_')
    if (Test-Path $dest) {
        if ((Get-Item $dest).Length -eq $size) { Write-Output "skip $digest"; return }
        Remove-Item $dest -Force
    }
    $repo = 'jzkk720/pacgate-mcp'
    $tok = (& curl.exe -s --max-time 30 "https://ghcr.io/token?scope=repository:${repo}:pull&service=ghcr.io" | ConvertFrom-Json).token
    $url = "https://ghcr.io/v2/${repo}/blobs/$digest"
    $tmp = "$dest.part"
    & curl.exe -s -L --max-time 7200 --retry 5 --retry-delay 3 -r 0-$($size - 1) -H "Authorization: Bearer $tok" -o $tmp $url
    if ((Test-Path $tmp) -and (Get-Item $tmp).Length -eq $size) { Move-Item $tmp $dest -Force }
    Write-Output "done $digest"
} -ThrottleLimit $Concurrency

$sw.Stop()
Write-Host ("fetch elapsed = {0:N1} min" -f $sw.Elapsed.TotalMinutes)

$bad = 0; $ok = 0
foreach ($d in $need.Keys) {
    $f = Join-Path $blobDir ($d -replace ':','_')
    if (-not (Test-Path $f)) { Write-Host "MISSING $d"; $bad++; continue }
    $actual = 'sha256:' + (Get-FileHash $f -Algorithm SHA256).Hash.ToLower()
    if ($actual -eq $d) { $ok++ } else { Write-Host "CORRUPT $d (got $actual)"; $bad++ }
}
Write-Host ""
Write-Host "VERIFY: ok = $ok ; bad = $bad"