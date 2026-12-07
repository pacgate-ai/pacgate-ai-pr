# Build a docker-loadable OCI image layout from the blobs fetched by
# fetch-chunked.ps1, then load each image into the local daemon.
#
# WHY AN OCI LAYOUT. The blobs were pulled as raw HTTP ranges because the Docker
# client's own pull stalls on this link (see fetch-chunked.ps1). `docker load`
# reads an OCI layout or a docker-archive tar, so the blobs are laid out as
#   <name>/oci-layout
#   <name>/index.json
#   <name>/blobs/sha256/<hex>
# and the per-arch manifest is wrapped in an image index so the loaded image
# carries its platform. No re-download, no rebuild - the bytes are the bytes
# GHCR served, and each was sha256-verified at fetch time.

param([string]$Repo = '')

$ErrorActionPreference = 'Stop'
$root = 'C:\Users\pacga\github-pr\pacgate-law\runtime\upgrade-0.3.16'
$blobDir = Join-Path $root 'blobs'
$outDir = Join-Path $root 'oci'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

$allRepos = @('pacgate-api','pacgate-mcp','ocr-service','openviking-postgres',
              'deer-flow-pacgate','deer-flow-frontend-pacgate','laya-serve','qm-pacgate-sandbox-local')
$repos = if ($Repo) { @($Repo) } else { $allRepos }

function BlobPath([string]$digest) {
    Join-Path $blobDir ($digest.Replace(':', '_'))
}

foreach ($r in $repos) {
    $idxPath = Join-Path $root "manifests\$r.index.json"
    $mfPath = Join-Path $root "manifests\$r.manifest.json"
    if (-not (Test-Path $mfPath)) { Write-Host "SKIP $r (no manifest)"; continue }

    $mfRaw = [System.IO.File]::ReadAllText($mfPath)
    $mf = $mfRaw | ConvertFrom-Json

    $layout = Join-Path $outDir $r
    $blobs = Join-Path $layout 'blobs\sha256'
    New-Item -ItemType Directory -Force -Path $blobs | Out-Null

    # Copy every blob this manifest references, verifying as we go. Hard-linking
    # would be faster but the layout must survive the fetch dir being cleaned up.
    $digests = @($mf.config.digest) + @($mf.layers | ForEach-Object { $_.digest })
    foreach ($d in $digests) {
        $src = BlobPath $d
        if (-not (Test-Path $src)) { throw "missing blob $d for $r" }
        $dst = Join-Path $blobs ($d -replace 'sha256:','')
        if (-not (Test-Path $dst)) { Copy-Item $src $dst -Force }
    }

    # The per-arch manifest, stored by its own digest.
    $mfBytes = [System.Text.Encoding]::UTF8.GetBytes($mfRaw)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $hashBytes = $sha.ComputeHash($mfBytes) } finally { $sha.Dispose() }
    $hex = -join ($hashBytes | ForEach-Object { $_.ToString('x2') })
    $mfDigest = "sha256:$hex"
    [System.IO.File]::WriteAllBytes((Join-Path $blobs $hex), $mfBytes)

    # index.json wraps the manifest so the platform is carried through the load.
    $index = [ordered]@{
        schemaVersion = 2
        mediaType     = 'application/vnd.oci.image.index.v1+json'
        manifests     = @(
            [ordered]@{
                mediaType   = 'application/vnd.oci.image.manifest.v1+json'
                digest      = $mfDigest
                size        = $mfBytes.Length
                platform    = [ordered]@{ architecture = 'amd64'; os = 'linux' }
                annotations = [ordered]@{ 'org.opencontainers.image.ref.name' = '0.3.16' }
            }
        )
    }
    [System.IO.File]::WriteAllText((Join-Path $layout 'index.json'), ($index | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding $false))
    [System.IO.File]::WriteAllText((Join-Path $layout 'oci-layout'), '{"imageLayoutVersion":"1.0.0"}', (New-Object System.Text.UTF8Encoding $false))

    $tar = Join-Path $outDir "$r.tar"
    if (Test-Path $tar) { Remove-Item $tar -Force }
    & tar.exe -cf $tar -C $layout .
    if ($LASTEXITCODE -ne 0) { throw "tar failed for $r" }

    $out = & docker load -i $tar 2>&1
    Write-Host ("[{0}] {1}" -f $r, ($out -join ' '))
    if ($LASTEXITCODE -ne 0) { throw "docker load failed for $r" }
}
