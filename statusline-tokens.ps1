# TokensMonitor (Windows / PowerShell 5.1) - statusline com contexto da sessao e uso 5h/7d.
#
# Fonte do uso 5h/7d:
#   1. `rate_limits` do JSON que o Claude Code manda no stdin (sem chamada de rede).
#   2. Se nao vier, OAuth usage API via usage-fetcher.ps1, com cache em disco
#      (throttle de 60s; com 5s o endpoint responde 429).

$ErrorActionPreference = 'SilentlyContinue'
[Console]::InputEncoding  = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$cache_path   = Join-Path $PSScriptRoot 'usage-cache.json'
$fetcher_path = Join-Path $PSScriptRoot 'usage-fetcher.ps1'
$refresh_flag = Join-Path $PSScriptRoot 'usage-cache.refresh'
$min_refetch_sec = 60

# Faixa de trabalho do contexto, em tokens: verde < warn, amarelo < crit, vermelho >= crit.
$ctx_warn = 120000
$ctx_crit = 140000

$ctx = $null
try { $ctx = [Console]::In.ReadToEnd() | ConvertFrom-Json } catch {}

$esc    = [char]27
$reset  = "$esc[0m"
$dim    = "$esc[2m"
$red    = "$esc[31m"
$yellow = "$esc[33m"
$green  = "$esc[32m"

function Color-Pct([double]$p) {
    if ($p -ge 80) { return $red }
    if ($p -ge 50) { return $yellow }
    return $green
}

function Build-Bar([double]$pct, [int]$width = 10) {
    $p = [math]::Max(0, [math]::Min(100, $pct))
    $filled = [int][math]::Floor($p * $width / 100)
    return ('#' * $filled) + ('-' * ($width - $filled))
}

# Aceita epoch (segundos, numero ou string) ou data ISO 8601. Trunca, nunca arredonda.
function Fmt-ResetIn($v) {
    if ($null -eq $v -or "$v" -eq '' -or "$v" -eq 'null') { return '' }
    try {
        if ($v -is [datetime]) {
            $t = [DateTimeOffset]$v
        } elseif ("$v" -match '^\d+(\.\d+)?$') {
            $t = [DateTimeOffset]::FromUnixTimeSeconds([long][math]::Floor([double]"$v"))
        } else {
            $t = [DateTimeOffset]::Parse("$v", [Globalization.CultureInfo]::InvariantCulture)
        }
        $d = [long][math]::Floor(($t - [DateTimeOffset]::UtcNow).TotalSeconds)
        if ($d -le 0)     { return 'now' }
        if ($d -ge 86400) { return ('{0}d{1}h' -f [math]::Floor($d / 86400), [math]::Floor(($d % 86400) / 3600)) }
        if ($d -ge 3600)  { return ('{0}h{1}m' -f [math]::Floor($d / 3600), [math]::Floor(($d % 3600) / 60)) }
        return ('{0}m' -f [math]::Floor($d / 60))
    } catch { return '' }
}

function Fmt-Human([double]$n) {
    if ($n -ge 1000000) { return ('{0}M' -f [math]::Floor($n / 1000000)) }
    if ($n -ge 1000)    { return ('{0}k' -f [math]::Floor($n / 1000)) }
    return ('{0}' -f [math]::Floor($n))
}

# --- Contexto da sessao ---
$ctx_str = ''
$cw = $ctx.context_window
if ($cw) {
    $size = [double]$cw.context_window_size
    if ($size -gt 0) {
        $cu   = $cw.current_usage
        $used = [double]$cu.input_tokens + [double]$cu.cache_creation_input_tokens + [double]$cu.cache_read_input_tokens
        $pct  = [math]::Floor([double]$cw.used_percentage)
        if ($used -ge $ctx_crit) { $cc = $red } elseif ($used -ge $ctx_warn) { $cc = $yellow } else { $cc = $green }
        $ctx_str = "${dim}ctx${reset} ${cc}$(Fmt-Human $used)/$(Fmt-Human $size) (${pct}%)${reset} ${dim}|${reset} "
    }
}

# --- Uso 5h/7d ---
$p5 = $null
$rl = $ctx.rate_limits
if ($rl -and $null -ne $rl.five_hour.used_percentage) {
    $p5 = [math]::Floor([double]$rl.five_hour.used_percentage)
    $r5 = $rl.five_hour.resets_at
    $p7 = [math]::Floor([double]$rl.seven_day.used_percentage)
    $r7 = $rl.seven_day.resets_at
}

$cache_err = $false
if ($null -eq $p5) {
    $need_fetch = $true
    if (Test-Path -LiteralPath $cache_path) {
        $age = ((Get-Date) - (Get-Item -LiteralPath $cache_path).LastWriteTime).TotalSeconds
        if ($age -lt $min_refetch_sec) { $need_fetch = $false }
    }
    if (Test-Path -LiteralPath $refresh_flag) {
        $need_fetch = $true
        Remove-Item -LiteralPath $refresh_flag -Force -ErrorAction SilentlyContinue
    }
    if ($need_fetch -and (Test-Path -LiteralPath $fetcher_path)) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File $fetcher_path | Out-Null
    }

    if (Test-Path -LiteralPath $cache_path) {
        try {
            $u = Get-Content -LiteralPath $cache_path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if ($null -ne $u.five_hour.utilization) {
                $p5 = [math]::Floor([double]$u.five_hour.utilization)
                $r5 = $u.five_hour.resets_at
                $p7 = [math]::Floor([double]$u.seven_day.utilization)
                $r7 = $u.seven_day.resets_at
            }
        } catch { $cache_err = $true }
    }
}

if ($null -eq $p5) {
    $state = if ($cache_err) { 'usage:cache-err' } else { 'usage:loading' }
    [Console]::Write("${ctx_str}${dim}${state}${reset}")
    exit 0
}

$c5 = Color-Pct $p5
$c7 = Color-Pct $p7
[Console]::Write("${ctx_str}${dim}5h${reset} ${c5}[$(Build-Bar $p5)] ${p5}%${reset} ${dim}($(Fmt-ResetIn $r5))${reset} ${dim}|${reset} ${dim}7d${reset} ${c7}[$(Build-Bar $p7)] ${p7}%${reset} ${dim}($(Fmt-ResetIn $r7))${reset}")
