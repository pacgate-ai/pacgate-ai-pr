# Resolve the per-arch manifests for the eight 0.3.21 images and record every
# blob (layers AND configs) with the repo it must be fetched from.
#
# WHY THE REPO MAP MATTERS. A GHCR blob is only readable with a token scoped to
# the repository that OWNS it. Using pacgate-api's token to fetch a blob that
# lives in openviking-postgres returns 404, not 403 - which reads like "the blob
# does not exist" and sends you re-resolving manifests that were fine. So every
# digest is recorded together with its repo, and the fetcher groups by repo.
#
# Outputs (consumed by fetch-chunked.ps1 and build-archive.ps1):
#   manifests/<repo>.index.json     the multi-arch index
#   manifests/<repo>.manifest.json  the linux/amd64 manifest
#   blobs.json                      digest -> size
#   blob-repo-map.json              digest -> repo
#   config-blobs.json               config digest -> size
#   config-repo-map.json            config digest -> repo

param(
    [string]$Root = 'C:\Users\pacga\github-pr\pacgate-law\runtime\upgrade-0.3.23',
    [string]$Tag  = '0.3.23'
)

$ErrorActionPreference = 'Stop'
$env:HTTP_PROXY = ''; $env:HTTPS_PROXY = ''; $env:http_proxy = ''; $env:https_proxy = ''

$repos = @(
    'pacgate-api',
    'deer-flow-pacgate',
    'deer-flow-frontend-pacgate',
    'pacgate-mcp',
    'ocr-service',
    'openviking-postgres',
    'laya-serve',
    'qm-pacgate-sandbox-local'
)

$manifestDir = Join-Path $Root 'manifests'
New-Item -ItemType Directory -Force -Path $manifestDir | Out-Null

$accept = 'application/vnd.oci.image.index.v1+json,application/vnd.docker.distribution.manifest.list.v2+json,application/vnd.oci.image.manifest.v1+json,application/vnd.docker.distribution.manifest.v2+json'

$blobs = [ordered]@{}
$blobRepo = [ordered]@{}
$cfgBlobs = [ordered]@{}
$cfgRepo = [ordered]@{}

foreach ($repo in $repos) {
    $tok = (& curl.exe -s --max-time 40 "https://ghcr.io/token?scope=repository:jzkk720/${repo}:pull&service=ghcr.io" | ConvertFrom-Json).token
    if (-not $tok) { throw "no token for $repo" }
    $h = @{ Authorization = "Bearer $tok"; Accept = $accept }

    $idxPath = Join-Path $manifestDir "$repo.index.json"
    $idx = Invoke-RestMethod -Uri "https://ghcr.io/v2/jzkk720/$repo/manifests/$Tag" -Headers $h -TimeoutSec 60
    $idx | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $idxPath -Encoding UTF8

    # Pick linux/amd64. A single-arch manifest has no .manifests array.
    $digest = $null
    if ($idx.manifests) {
        $amd = $idx.manifests | Where-Object {
            $_.platform.os -eq 'linux' -and $_.platform.architecture -eq 'amd64'
        } | Select-Object -First 1
        if (-not $amd) { throw "$repo has no linux/amd64 manifest" }
        $digest = $amd.digest
    }
    else {
        $digest = (Invoke-WebRequest -Uri "https://ghcr.io/v2/jzkk720/$repo/manifests/$Tag" -Headers $h -Method Head -UseBasicParsing -TimeoutSec 60).Headers['Docker-Content-Digest']
    }

    $manPath = Join-Path $manifestDir "$repo.manifest.json"
    $man = Invoke-RestMethod -Uri "https://ghcr.io/v2/jzkk720/$repo/manifests/$digest" -Headers $h -TimeoutSec 60
    $man | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $manPath -Encoding UTF8

    foreach ($l in $man.layers) {
        $blobs[$l.digest] = [long]$l.size
        $blobRepo[$l.digest] = $repo
    }
    $cfgBlobs[$man.config.digest] = [long]$man.config.size
    $cfgRepo[$man.config.digest] = $repo

    Write-Host ("{0,-32} {1}  layers={2}  config={3}" -f $repo, $digest.Substring(0, 19), $man.layers.Count, $man.config.digest.Substring(0, 19))
}

$blobs | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $Root 'blobs.json') -Encoding UTF8
$blobRepo | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $Root 'blob-repo-map.json') -Encoding UTF8
$cfgBlobs | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $Root 'config-blobs.json') -Encoding UTF8
$cfgRepo | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $Root 'config-repo-map.json') -Encoding UTF8

$total = ($blobs.Values | Measure-Object -Sum).Sum + ($cfgBlobs.Values | Measure-Object -Sum).Sum
Write-Host ''
Write-Host ("layer blobs: {0}   config blobs: {1}   total bytes: {2:N0} ({3:N2} GB)" -f `
    $blobs.Count, $cfgBlobs.Count, $total, ($total / 1GB))
