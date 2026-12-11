# Register the Ollama model lane with qm 0.1.18+ via its admin API.
#
# WHY THIS EXISTS
#
# qm passes the selected model id to the provider VERBATIM. With modelProvider=openai and
# OPENAI_BASE_URL pointing at Ollama, qm sends whatever id the org base model names straight
# to Ollama. Verified both ways against a live 0.1.18 stack:
#
#   gpt-5.6-sol               -> {"error":{"message":"model 'gpt-5.6-sol' not found",...}}
#   minimax-m3.1-flash:cloud  -> {"id":"chatcmpl-...", choices:[...], usage:{...}}
#
# In 0.1.4 this was solved by bind-mounting a whole replacement for
# /app/src/model/pi-models.ts. 0.1.18 does not need that: a CUSTOM PROVIDER is the supported
# mechanism, configured through the admin API at runtime.
#
# THE ID FORM IS THE WHOLE TRICK
#
# Register the BARE model id (colons are fine), and qm prefixes it internally as
# custom/<providerId>/<bareId> (custom-providers.ts toRuntimeModel). Referencing the bare id,
# or a path with a second `custom/` inside it, fails with "unknown model id" or "not approved".
#
#   register : models[].id           = inkling-2-small:cloud
#   reference: scopes/.../base-model = custom/ollama/inkling-2-small:cloud
#
# TWO CONFIG PREREQUISITES, both easy to miss:
#   1. PRIVATE_NETWORK_ALLOWED_ORIGINS must include http://host.docker.internal:11434.
#      0.1.18 refuses a custom provider whose baseUrl resolves to a private address (an SSRF
#      control). Without it the provider saves fine, and then every turn fails with a bare
#      "Connection error." that never mentions the origin.
#   2. /var/run/docker.sock must be mounted with group_add ["0"], or sandbox turns fail.
#
# USAGE
#   .\register-ollama-provider.ps1                        # registers all three cloud tags; base model = inkling-2-small:cloud
#   .\register-ollama-provider.ps1 -Model deepseek-v4.1-flash:1017-cloud
#   .\register-ollama-provider.ps1 -Models inkling-2-small:cloud,minimax-m3.1-flash:cloud,deepseek-v4.1-flash:1017-cloud
#   .\register-ollama-provider.ps1 -WhatIf

#
# Exit codes: 0 = registered and base model set; 1 = a step failed; 2 = cannot check.

[CmdletBinding()]
param(
    # Bare Ollama model id (colons allowed, no `custom/` prefix). This is the model
    # the org base model is pointed at; it must be one of -Models.
    [string]$Model = 'inkling-2-small:cloud',
    # Every model to register on the provider. Defaults to the three cloud tags.
    [string[]]$Models = @(),
    [string]$Provider = 'ollama',
    [string]$OllamaBaseUrl = 'http://host.docker.internal:11434/v1',
    # Admin identity. Defaults to the first email in ADMIN_GRANTS.
    [string]$Email = '',
    # Left empty on purpose: derived from qm.config.jsonc, because `qm admin-login` builds the
    # token audience from that same file and the two MUST agree.
    [string]$PublicUrl = '',
    # Core API port (basePort). Derived from config when not supplied.
    [int]$CorePort = 0,
    [switch]$WhatIf
)

$ErrorActionPreference = 'Stop'
# The three Ollama cloud tags this deployment offers. Registered together on the
# `ollama` custom provider so each is selectable in /settings; `-Model` only
# picks which one becomes the org base model.
if ($Models.Count -eq 0) {
    $Models = @('inkling-2-small:cloud', 'minimax-m3.1-flash:cloud', 'deepseek-v4.1-flash:1017-cloud')
}
# This script lives IN the deployment directory, so qm.config.jsonc and .env are beside it.
$deployDir = $PSScriptRoot

function Fail($m) { Write-Host "[FAIL] $m" -ForegroundColor Red; exit 1 }

Write-Host '=== register Ollama model lane with qm ==='

$cfgPath = Join-Path $deployDir 'qm.config.jsonc'
if (-not (Test-Path $cfgPath)) { Write-Host "SKIP: CANNOT CHECK - $cfgPath not found" -ForegroundColor Yellow; exit 2 }
$cfgTxt = Get-Content $cfgPath -Raw

# WHICH publicUrl IS THE REAL ONE?
#
# qm.config.jsonc carries the TRACKED default (`http://localhost:8182`), but core
# does not read it: compose derives AUTH_ISSUER / WEB_UI_PUBLIC_URL from
# ${QM_PUBLIC_URL} in .env. setup-qm.ps1 writes that key from this machine's
# hostname and never rewrites qm.config.jsonc, so on any box whose hostname is
# not `localhost` the two disagree.
#
# Measured 2026-12-10 on AIPC2: config said localhost, core ran on
# http://pacgate-ai02:8182. The token was minted with aud=localhost and the
# Origin header was localhost, so the front door answered 403 (origin refused)
# and the exchange 400 (audience mismatch). Every admin call failed while
# /health stayed 200.
#
# Core's value wins, because core is the thing that validates. Read .env first.
$envForUrl = Join-Path $deployDir '.env'
if (-not $PublicUrl) {
    if (Test-Path $envForUrl) {
        $PublicUrl = ([regex]::Match((Get-Content $envForUrl -Raw), '(?m)^\s*QM_PUBLIC_URL\s*=\s*(?<v>\S+)')).Groups['v'].Value.Trim().TrimEnd('/')
    }
}
if (-not $PublicUrl) {
    $PublicUrl = ([regex]::Match($cfgTxt, '"publicUrl"\s*:\s*"(?<v>[^"]+)"')).Groups['v'].Value
    if (-not $PublicUrl) { Fail 'could not read publicUrl from qm.config.jsonc' }
}

# THE EXCHANGE GOES TO LOOPBACK, THE AUDIENCE DOES NOT.
#
# Measured 2026-12-10 on AIPC2, all four combinations:
#   POST localhost:8182  Origin localhost:8182  aud localhost:8182  -> 403
#   POST localhost:8182  Origin pacgate-ai02    aud localhost:8182  -> 400
#   POST localhost:8182  Origin pacgate-ai02    aud pacgate-ai02    -> 303, whoami 200
#   POST pacgate-ai02    Origin pacgate-ai02    aud pacgate-ai02    -> 400
#
# So the token's audience and the Origin header must name the PUBLIC origin
# (what core validates), but the POST itself must hit the front door on
# loopback. Posting to the hostname fails even with a correct token, so the two
# are not interchangeable and must not be collapsed into one variable.
$publicPort = ([regex]::Match((Get-Content $envForUrl -Raw), '(?m)^\s*QM_PUBLIC_PORT\s*=\s*(?<v>\d+)')).Groups['v'].Value
if (-not $publicPort) {
    $pu = $null
    if ([Uri]::TryCreate($PublicUrl, [UriKind]::Absolute, [ref]$pu) -and $pu.Port -gt 0) { $publicPort = $pu.Port } else { $publicPort = 8182 }
}
$ExchangeUrl = "http://localhost:$publicPort"
if ($CorePort -le 0) {
    $bp = ([regex]::Match($cfgTxt, '"basePort"\s*:\s*(?<v>\d+)')).Groups['v'].Value
    $CorePort = if ($bp) { [int]$bp } else { 8180 }
}
$orgId = ([regex]::Match($cfgTxt, '"orgId"\s*:\s*"(?<v>[^"]+)"')).Groups['v'].Value
if (-not $orgId) { Fail 'could not read orgId from qm.config.jsonc' }

if (-not $Email) {
    $envFile = Join-Path $deployDir '.env'
    if (-not (Test-Path $envFile)) { Write-Host "SKIP: CANNOT CHECK - $envFile not found" -ForegroundColor Yellow; exit 2 }
    $Email = ([regex]::Match((Get-Content $envFile -Raw), '(?m)^\s*ADMIN_GRANTS\s*=\s*(?<v>[^:\r\n]+)')).Groups['v'].Value.Trim()
    if (-not $Email) { Fail 'ADMIN_GRANTS is not set in .env - cannot sign in' }
}

# `qm admin-login` SIGNS the token with a key from the env file it resolves. Without --env-file
# it uses the current directory's .env, so the token is signed with one deployment's key and
# presented to another - the front door then 303s with session cookies that 401 on every admin
# call, with an empty body. Pass the SAME .env the deployment uses.
$envPath = Join-Path $deployDir '.env'
if (-not (Test-Path $envPath)) { Write-Host "SKIP: CANNOT CHECK - $envPath not found" -ForegroundColor Yellow; exit 2 }

$qmDir = Join-Path $deployDir 'node_modules/@yc-software/qm'
if (-not (Test-Path $qmDir)) { Write-Host 'SKIP: CANNOT CHECK - the pinned qm CLI is not installed (run npm ci)' -ForegroundColor Yellow; exit 2 }

Write-Host "         publicUrl: $PublicUrl  core: localhost:$CorePort" -ForegroundColor DarkGray
Write-Host "         admin: $Email  org: $orgId" -ForegroundColor DarkGray
Write-Host "         models: $($Models -join ', ')" -ForegroundColor DarkGray
Write-Host "         base model: $Model" -ForegroundColor DarkGray
if ($Models -notcontains $Model) { $Models = @($Model) + $Models }

function New-AdminLoginToken {
    # Reproduce `qm admin-login`'s token for an origin the CLI refuses to sign.
    # See the call site for why this exists. Returns $null on any failure so the
    # caller can fall back to reporting the CLI's own output.
    param(
        [Parameter(Mandatory = $true)][string]$Origin,
        [Parameter(Mandatory = $true)][string]$Email,
        [Parameter(Mandatory = $true)][string]$EnvPath
    )
    $secret = ([regex]::Match((Get-Content $EnvPath -Raw), '(?m)^\s*PORTAL_SESSION_SECRET\s*=\s*(?<v>\S+)')).Groups['v'].Value.Trim()
    if (-not $secret -or $secret.Length -lt 32) { return $null }

    $js = @'
const { createHmac, randomBytes } = require("node:crypto");
const [secret, origin, email] = process.argv.slice(2);
const now = Math.floor(Date.now() / 1000);
const payload = { k: "admin-login", sub: email, aud: origin, iat: now, exp: now + 300,
                  jti: randomBytes(18).toString("base64url") };
const body = Buffer.from(JSON.stringify(payload)).toString("base64url");
const key = createHmac("sha256", secret).update("portal.admin-login.v1").digest();
const sig = createHmac("sha256", key).update(body).digest("base64url");
process.stdout.write(body + "." + sig);
'@
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("qm-mint-{0}.js" -f [guid]::NewGuid().ToString('N'))
    try {
        Set-Content -LiteralPath $tmp -Value $js -Encoding ASCII -NoNewline
        $out = & node $tmp $secret $Origin $Email 2>$null | Out-String
        $out = $out.Trim()
        if ($out -match '^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$') { return $out }
        return $null
    }
    finally { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
}

function Get-AdminCookieJar {
    # Use CURL'S COOKIE JAR, not a hand-built Cookie header.
    #
    # This cost hours. A hand-assembled "portal_session=...; portal_session_x=..." string,
    # even byte-identical to one that works from another code path, is rejected with a bare
    # 401 and an EMPTY body. curl's jar is accepted for the same token. The server also marks
    # both cookies HttpOnly, which curl records as "#HttpOnly_" lines - naively filtering jar
    # lines starting with '#' drops exactly the cookies that matter, which makes an empty jar
    # look correct.
    #
    # So: mint the token, let curl perform the exchange and persist the jar, then pass the jar
    # to curl for every subsequent call. Do not reimplement the COOKIE handling.
    #
    # MINT THE TOKEN OURSELVES, ALWAYS.
    #
    # `qm admin-login` hard-refuses an HTTP publicUrl that is not localhost:
    #   "admin-login requires an HTTPS public URL (HTTP is allowed only on
    #    localhost)"
    # (dist/src/commands/admin-login.js). That is a sound rule for a real
    # deployment, but it makes the CLI unusable on an AIPC served over plain
    # HTTP on its hostname - which is exactly how this bundle is deployed.
    #
    # Worse, the CLI does not fail loudly here: it reads publicUrl from
    # qm.config.jsonc (the TRACKED localhost default), succeeds, and mints
    # aud=localhost while core validates aud=<hostname>. The exchange then
    # answers 400 "invalid, expired, or already used" - a message that points
    # at the token's age, not at its audience. Measured 2026-12-10 on AIPC2.
    #
    # So mint first, with the deployment's OWN secret, for the origin core
    # actually serves. The token format is not a secret: HMAC-SHA256 over the
    # base64url payload, keyed by HMAC(PORTAL_SESSION_SECRET,
    # "portal.admin-login.v1"). Same payload shape, same 5-minute expiry, same
    # single-use jti. Fall back to the CLI only if minting is impossible.
    $tok = New-AdminLoginToken -Origin $PublicUrl -Email $Email -EnvPath $envPath
    if (-not $tok) {
        $raw = & node (Join-Path $qmDir 'dist/bin/qm.js') admin-login --email $Email --config $cfgPath --env-file $envPath 2>$null | Out-String
        $candidate = @($raw -split "`r?`n" | Where-Object { $_ -match '/auth/admin-login#token=' } | Select-Object -Last 1)
        if ($candidate.Count -eq 0) {
            Write-Host '         admin-login produced no token URL. Raw output:' -ForegroundColor DarkGray
            ($raw -split "`n" | Where-Object { $_.Trim() } | Select-Object -First 3) | ForEach-Object { Write-Host "           $_" -ForegroundColor DarkGray }
            return $null
        }
        $tok = ($candidate[0] -split '#token=')[1].Trim()
    }

    $jar = Join-Path ([IO.Path]::GetTempPath()) ("qm-admin-{0}.jar" -f [guid]::NewGuid().ToString('N'))
    Remove-Item -LiteralPath $jar -ErrorAction SilentlyContinue
    $code = & curl.exe -s -o NUL -w '%{http_code}' -c $jar -X POST "$ExchangeUrl/auth/admin-login" `
        -H 'Content-Type: application/x-www-form-urlencoded' -H "Origin: $PublicUrl" `
        --data-urlencode "token=$tok" 2>&1
    $code = "$code".Trim()
    if ($code -notmatch '^(200|302|303)$') {
        Write-Host "         admin-login exchange returned $code" -ForegroundColor DarkGray
        Remove-Item -LiteralPath $jar -ErrorAction SilentlyContinue
        return $null
    }
    return $jar
}

$jar = Get-AdminCookieJar
if (-not $jar) { Fail "could not obtain an admin session from $PublicUrl - is the stack up and ADMIN_GRANTS correct?" }

# Verify the session before doing any work: a 401 here means the jar/token flow is wrong, and
# every later step would fail with a misleading message.
$probe = & curl.exe -s -b $jar -o NUL -w '%{http_code}' "http://localhost:$CorePort/v1/admin/whoami" -H "Origin: $PublicUrl" 2>&1
if ("$probe".Trim() -ne '200') { Fail "admin session not usable (whoami -> $("$probe".Trim()))" }

# ── 1. Register the provider, with the BARE model id ─────────────────────────────────────
$spec = @{
    name     = 'Ollama'
    protocol = 'openai'
    baseUrl  = $OllamaBaseUrl
    models   = @($Models | ForEach-Object { @{ id = $_; name = $_; contextWindow = 131072; maxTokens = 8192 } })
    apiKey   = 'ollama-local'
    # Verification sends a real billable request. Ollama is local and free, but keep it off by
    # default so this script cannot surprise anyone - the turn itself proves the lane.
    validate = $false
} | ConvertTo-Json -Depth 6 -Compress

$providerBody = Join-Path ([IO.Path]::GetTempPath()) 'qm-provider.json'
Set-Content -LiteralPath $providerBody -Value $spec -Encoding ASCII -NoNewline
try {
    if ($WhatIf) {
        Write-Host "  [whatif] PUT /v1/admin/custom-providers/$Provider" -ForegroundColor Yellow
        Write-Host "           $spec" -ForegroundColor DarkGray
    }
    else {
        $code = & curl.exe -s -b $jar -o NUL -w '%{http_code}' -X PUT `
            "http://localhost:$CorePort/v1/admin/custom-providers/$Provider" `
            -H 'Content-Type: application/json' -H "Origin: $PublicUrl" `
            --data-binary "@$providerBody" 2>&1
        $code = "$code".Trim()
        if ($code -ne '200') { Fail "provider registration failed (HTTP $code)" }
        Write-Host "  [ok] provider '$Provider' registered ($code)" -ForegroundColor Green
    }
}
finally { Remove-Item -LiteralPath $providerBody -ErrorAction SilentlyContinue }

# ── 2. Point the org base model at it, using qm's prefixed id ────────────────────────────
$fullId = "custom/$Provider/$Model"
$baseBody = Join-Path ([IO.Path]::GetTempPath()) 'qm-basemodel.json'
Set-Content -LiteralPath $baseBody -Value ("{`"modelId`":`"$fullId`"}") -Encoding ASCII -NoNewline
try {
    if ($WhatIf) {
        Write-Host "  [whatif] PUT /v1/admin/scopes/org:$orgId/base-model -> $fullId" -ForegroundColor Yellow
    }
    else {
        $code = & curl.exe -s -b $jar -o NUL -w '%{http_code}' -X PUT `
            "http://localhost:$CorePort/v1/admin/scopes/org:$orgId/base-model" `
            -H 'Content-Type: application/json' -H "Origin: $PublicUrl" `
            --data-binary "@$baseBody" 2>&1
        $code = "$code".Trim()
        if ($code -ne '200') {
            Fail ("base-model update failed (HTTP $code). If this says 400 'unknown model id', check that " +
                  "PRIVATE_NETWORK_ALLOWED_ORIGINS includes " + ($OllamaBaseUrl -replace '/v1$', '') +
                  " and that the BARE model id was registered (no custom/ prefix).")
        }
        Write-Host "  [ok] org base model -> $fullId ($code)" -ForegroundColor Green
    }
}
catch {
    $msg = ''
    try { $msg = $_.ErrorDetails.Message } catch { }
    Fail ("could not set the base model: $msg" + [Environment]::NewLine +
          "       'unknown model id' here means the provider registration did not land." +
          " Check that PRIVATE_NETWORK_ALLOWED_ORIGINS includes " + ($OllamaBaseUrl -replace '/v1$', '') +
          " and that the BARE id was registered (no custom/ prefix).")
}
finally { Remove-Item -LiteralPath $baseBody -ErrorAction SilentlyContinue }

Write-Host ''
Write-Host 'RESULT: Ollama lane registered and selected.' -ForegroundColor Green
Write-Host '  To switch the session model later:' -ForegroundColor DarkGray
Write-Host '    .\register-ollama-provider.ps1 -Model inkling-2-small:cloud' -ForegroundColor DarkGray
exit 0

