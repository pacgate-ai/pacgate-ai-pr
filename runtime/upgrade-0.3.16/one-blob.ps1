$ErrorActionPreference = 'Continue'
$env:HTTP_PROXY = ''; $env:HTTPS_PROXY = ''; $env:http_proxy = ''; $env:https_proxy = ''
$blobDir = 'C:\Users\pacga\github-pr\pacgate-law\runtime\upgrade-0.3.16\blobs'
$digest = $env:PBLOB
$repo = $env:PREPO
$size = [long]$env:PSIZE
$safeName = $digest.Replace(':', '_')
$dest = Join-Path $blobDir $safeName
if ((Test-Path $dest) -and ((Get-Item $dest).Length -eq $size)) { exit 0 }
$tok = (& curl.exe -s --max-time 30 "https://ghcr.io/token?scope=repository:jzkk720/${repo}:pull&service=ghcr.io" | ConvertFrom-Json).token
$url = "https://ghcr.io/v2/jzkk720/${repo}/blobs/${digest}"
$tmp = $dest + '.part'
& curl.exe -s -L --max-time 7200 --retry 8 --retry-delay 5 -r 0-$($size - 1) -H "Authorization: Bearer $tok" -o $tmp $url
if ((Test-Path $tmp) -and ((Get-Item $tmp).Length -eq $size)) { Move-Item $tmp $dest -Force }
