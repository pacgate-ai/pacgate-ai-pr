# Build a classic docker-archive tar (manifest.json + repositories) from the
# fetched blobs, then `docker load` it.
#
# WHY NOT THE OCI LAYOUT. `docker load` on this daemon (Docker 29.10.1, overlayfs)
# reports "Loaded image: 0.3.16:latest" for an OCI layout and then the image is
# absent from `docker images` immediately afterwards - it loads nothing. The
# docker-archive format is the one this client round-trips reliably, so the same
# verified blobs are re-laid-out as:
#   <id>/VERSION, <id>/json, <id>/layer.tar ...   (or blobs/ + manifest.json)
#   manifest.json  - [{ Config, RepoTags, Layers }]
#   repositories   - { "<repo>": { "0.3.16": "<layer id>" } }

param([string]$Repo = '')

$ErrorActionPreference = 'Stop'
$root = 'C:\Users\pacga\github-pr\pacgate-law\runtime\upgrade-0.3.16'
$blobDir = Join-Path $root 'blobs'
$outDir = Join-Path $root 'docker-archive'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

$allRepos = @('pacgate-api','pacgate-mcp','ocr-service','openviking-postgres',
              'deer-flow-pacgate','deer-flow-frontend-pacgate','laya-serve','qm-pacgate-sandbox-local')
$repos = if ($Repo) { @($Repo) } else { $allRepos }

foreach ($r in $repos) {
    $mfPath = Join-Path $root "manifests\$r.manifest.json"
    if (-not (Test-Path $mfPath)) { Write-Host "SKIP $r (no manifest)"; continue }
    $mfRaw = [System.IO.File]::ReadAllText($mfPath)
    $mf = $mfRaw | ConvertFrom-Json

    $work = Join-Path $outDir $r
    if (Test-Path $work) { Remove-Item $work -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $work | Out-Null

    # Docker names layers by an id derived from the layer's own sha256. Using the
    # real digest keeps the archive honest and makes the loaded layer digest match
    # what the registry served.
    $layerIds = @()
    foreach ($l in $mf.layers) {
        $hex = $l.digest -replace 'sha256:',''
        $src = Join-Path $blobDir $l.digest.Replace(':', '_')
        if (-not (Test-Path $src)) { throw "missing layer $($l.digest) for $r" }
        $dst = Join-Path $work "$hex.tar.gz"
        if (-not (Test-Path $dst)) { Copy-Item $src $dst -Force }
        $layerIds += "$hex.tar.gz"
    }

    $cfgHex = $mf.config.digest -replace 'sha256:',''
    $cfgSrc = Join-Path $blobDir $mf.config.digest.Replace(':', '_')
    if (-not (Test-Path $cfgSrc)) { throw "missing config $($mf.config.digest) for $r" }
    Copy-Item $cfgSrc (Join-Path $work "$cfgHex.json") -Force

    $manifestBody = @(
        [ordered]@{
            Config   = "$cfgHex.json"
            RepoTags = @("ghcr.io/jzkk720/${r}:0.3.16")
            Layers   = $layerIds
        }
    )
    # NOTE: ConvertTo-Json collapses a one-element array to a bare object, and
    # docker load requires a JSON ARRAY here - it fails with
    # "cannot unmarshal object into Go value of type []struct". The leading comma
    # is the documented PowerShell idiom that preserves the array.
    $manifestJson = ConvertTo-Json -InputObject @($manifestBody) -Depth 6
    [System.IO.File]::WriteAllText((Join-Path $work 'manifest.json'), $manifestJson, (New-Object System.Text.UTF8Encoding $false))
    $repositories = [ordered]@{ "ghcr.io/jzkk720/${r}" = [ordered]@{ '0.3.16' = $layerIds[-1] -replace '\.tar\.gz$','' } }
    [System.IO.File]::WriteAllText((Join-Path $work 'repositories'), ($repositories | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding $false))

    $tar = Join-Path $outDir "$r.tar"
    if (Test-Path $tar) { Remove-Item $tar -Force }
    & tar.exe -cf $tar -C $work .
    if ($LASTEXITCODE -ne 0) { throw "tar failed for $r" }

    $out = & docker load -i $tar 2>&1
    Write-Host ("[{0}] {1}" -f $r, ($out -join ' | '))
    $check = & docker image inspect "ghcr.io/jzkk720/${r}:0.3.16" --format '{{.Id}}' 2>&1
    if ($LASTEXITCODE -ne 0) { Write-Host "  !! NOT PRESENT after load: $check" }
    else { Write-Host "  present: $check" }
}
