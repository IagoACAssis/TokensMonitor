# TokensMonitor - busca o uso 5h/7d na OAuth usage API e grava usage-cache.json.
# Usado so quando o Claude Code nao manda `rate_limits` no stdin do statusline.
#
# Em falha: mantem o ultimo cache bom e grava `last_error` (HTTP <codigo>) + `last_error_at`.
# Sem cache anterior, grava so o erro: o mtime do arquivo segura o throttle e evita 429 em cascata.

$ErrorActionPreference = 'SilentlyContinue'
$OutputEncoding = [System.Text.Encoding]::UTF8

$cred_path  = Join-Path $env:USERPROFILE '.claude\.credentials.json'
$cache_path = Join-Path $PSScriptRoot 'usage-cache.json'
$tmp_path   = "$cache_path.tmp"

function Save-Cache($obj) {
    $obj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $tmp_path -Encoding UTF8
    Move-Item -LiteralPath $tmp_path -Destination $cache_path -Force
}

if (-not (Test-Path -LiteralPath $cred_path)) { exit 1 }

try {
    $cred = Get-Content -LiteralPath $cred_path -Raw | ConvertFrom-Json
    $tok  = $cred.claudeAiOauth.accessToken
    if (-not $tok) { exit 1 }
} catch { exit 1 }

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$now = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')

try {
    $resp = Invoke-RestMethod -Uri 'https://api.anthropic.com/api/oauth/usage' `
        -Headers @{
            Authorization    = "Bearer $tok"
            'anthropic-beta' = 'oauth-2025-04-20'
        } `
        -TimeoutSec 5 `
        -ErrorAction Stop
} catch {
    $code = '000'
    if ($_.Exception.Response) { $code = [string][int]$_.Exception.Response.StatusCode }

    $old = $null
    if (Test-Path -LiteralPath $cache_path) {
        try { $old = Get-Content -LiteralPath $cache_path -Raw | ConvertFrom-Json -ErrorAction Stop } catch {}
    }
    if (-not $old) { $old = [pscustomobject]@{} }
    $old | Add-Member -NotePropertyName 'last_error'    -NotePropertyValue "HTTP $code" -Force
    $old | Add-Member -NotePropertyName 'last_error_at' -NotePropertyValue $now -Force
    try { Save-Cache $old } catch {}
    exit 1
}

Save-Cache ([pscustomobject]@{
    fetched_at  = $now
    five_hour   = $resp.five_hour
    seven_day   = $resp.seven_day
    extra_usage = $resp.extra_usage
})
exit 0
