# Testes do statusline Windows (statusline-tokens.ps1 + usage-fetcher.ps1).
# Sem dependencias: PowerShell 5.1 puro, sem Pester, sem rede.
#
# Uso:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1 -ScriptDir <pasta com os .ps1>
#
# Cada caso roda o script num diretorio temporario, com USERPROFILE apontando para uma
# home falsa sem credenciais: o fetcher nunca chega a chamar a API.

param([string]$ScriptDir = (Split-Path -Parent $PSScriptRoot))

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$esc = [char]27
$script:passed = 0
$script:failed = 0

function New-Sandbox {
    $root = Join-Path ([IO.Path]::GetTempPath()) ('tokensmonitor-test-' + [guid]::NewGuid().ToString('N'))
    $dir  = Join-Path $root 'install'
    $home_dir = Join-Path $root 'home'
    New-Item -ItemType Directory -Path $dir, $home_dir -Force | Out-Null
    foreach ($f in 'statusline-tokens.ps1', 'usage-fetcher.ps1') {
        Copy-Item -LiteralPath (Join-Path $ScriptDir $f) -Destination $dir
    }
    [pscustomobject]@{ Root = $root; Dir = $dir; Home = $home_dir }
}

function Remove-Sandbox($sb) { Remove-Item -LiteralPath $sb.Root -Recurse -Force -ErrorAction SilentlyContinue }

function Invoke-Statusline($sb, $payload) {
    $json = if ($payload -is [string]) { $payload } else { $payload | ConvertTo-Json -Depth 10 -Compress }
    $old_home = $env:USERPROFILE
    $env:USERPROFILE = $sb.Home
    try {
        $out = $json | & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb.Dir 'statusline-tokens.ps1')
        $script:last_exit = $LASTEXITCODE
    } finally { $env:USERPROFILE = $old_home }
    return ($out -join "`n")
}

function Strip-Ansi([string]$s) { return ($s -replace "$esc\[[0-9;]*m", '') }

function Write-Cache($sb, $obj) {
    $obj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $sb.Dir 'usage-cache.json') -Encoding UTF8
}

function Epoch([int]$plus) { return [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + $plus }
function Iso([int]$plus, [int]$offset_h = 0) {
    return [DateTimeOffset]::UtcNow.AddSeconds($plus).ToOffset([TimeSpan]::FromHours($offset_h)).ToString('o')
}

function Assert-Equal($expected, $actual, [string]$what = 'valor') {
    if ($expected -cne $actual) { throw "$what`n      esperado: [$expected]`n      obtido:   [$actual]" }
}
function Assert-True([bool]$cond, [string]$what) { if (-not $cond) { throw $what } }

function Test-Case([string]$name, [scriptblock]$body) {
    $sb = New-Sandbox
    try {
        & $body $sb
        $script:passed++
        Write-Host "  ok    $name" -ForegroundColor Green
    } catch {
        $script:failed++
        Write-Host "  FALHA $name" -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkGray
    } finally { Remove-Sandbox $sb }
}

# Tempos de reset com folga de 30s para nao virar o minuto durante o teste.
$s_1h31m = 1 * 3600 + 31 * 60 + 30
$s_6d16h = 6 * 86400 + 16 * 3600 + 30 * 60

function Ctx-Payload([long]$used, [long]$size = 1000000, $pct = 6) {
    @{ context_window = @{
        context_window_size = $size
        used_percentage     = $pct
        current_usage       = @{ input_tokens = [long]($used - 2000); cache_creation_input_tokens = 1000; cache_read_input_tokens = 1000 }
    } }
}

Write-Host "TokensMonitor - testes do statusline Windows ($ScriptDir)" -ForegroundColor Cyan

# --- Contexto + rate_limits do stdin (paridade com o port bash) ---

Test-Case 'ctx + rate_limits com resets_at em epoch numerico' {
    param($sb)
    $p = Ctx-Payload 62000
    $p.rate_limits = @{
        five_hour = @{ used_percentage = 21.4; resets_at = (Epoch $s_1h31m) }
        seven_day = @{ used_percentage = 4.9;  resets_at = (Epoch $s_6d16h) }
    }
    Assert-Equal 'ctx 62k/1M (6%) | 5h [##--------] 21% (1h31m) | 7d [----------] 4% (6d16h)' (Strip-Ansi (Invoke-Statusline $sb $p)) 'linha'
}

Test-Case 'rate_limits com resets_at em ISO 8601 UTC' {
    param($sb)
    $p = Ctx-Payload 62000
    $p.rate_limits = @{
        five_hour = @{ used_percentage = 21; resets_at = (Iso $s_1h31m) }
        seven_day = @{ used_percentage = 4;  resets_at = (Iso $s_6d16h) }
    }
    Assert-Equal 'ctx 62k/1M (6%) | 5h [##--------] 21% (1h31m) | 7d [----------] 4% (6d16h)' (Strip-Ansi (Invoke-Statusline $sb $p)) 'linha'
}

Test-Case 'rate_limits com resets_at ISO em fuso -03:00 e epoch em string' {
    param($sb)
    $p = @{ rate_limits = @{
        five_hour = @{ used_percentage = 21; resets_at = (Iso $s_1h31m -3) }
        seven_day = @{ used_percentage = 4;  resets_at = "$(Epoch $s_6d16h)" }
    } }
    Assert-Equal '5h [##--------] 21% (1h31m) | 7d [----------] 4% (6d16h)' (Strip-Ansi (Invoke-Statusline $sb $p)) 'linha'
}

Test-Case 'cor do contexto segue tokens: verde < 120k, amarelo >= 120k, vermelho >= 140k' {
    param($sb)
    $rl = @{ five_hour = @{ used_percentage = 1 }; seven_day = @{ used_percentage = 1 } }
    $cases = @(@(119000, "$esc[32m119k"), @(120000, "$esc[33m120k"), @(139999, "$esc[33m139k"), @(140000, "$esc[31m140k"))
    foreach ($c in $cases) {
        $p = Ctx-Payload $c[0]; $p.rate_limits = $rl
        $out = Invoke-Statusline $sb $p
        Assert-True ($out.Contains($c[1])) "used=$($c[0]) deveria conter cor+valor '$(Strip-Ansi $c[1])': $out"
    }
}

Test-Case 'cor do uso: verde < 50, amarelo >= 50, vermelho >= 80' {
    param($sb)
    $p = @{ rate_limits = @{ five_hour = @{ used_percentage = 50 }; seven_day = @{ used_percentage = 80 } } }
    $out = Invoke-Statusline $sb $p
    Assert-True ($out.Contains("$esc[33m[#####-----] 50%")) "5h deveria ser amarelo: $out"
    Assert-True ($out.Contains("$esc[31m[########--] 80%")) "7d deveria ser vermelho: $out"
}

Test-Case 'sem context_window nao mostra ctx' {
    param($sb)
    $p = @{ rate_limits = @{ five_hour = @{ used_percentage = 10 }; seven_day = @{ used_percentage = 20 } } }
    Assert-Equal '5h [#---------] 10% () | 7d [##--------] 20% ()' (Strip-Ansi (Invoke-Statusline $sb $p)) 'linha'
}

Test-Case 'context_window_size 0 nao mostra ctx' {
    param($sb)
    $p = Ctx-Payload 5000 0; $p.rate_limits = @{ five_hour = @{ used_percentage = 10 }; seven_day = @{ used_percentage = 20 } }
    Assert-True (-not (Strip-Ansi (Invoke-Statusline $sb $p)).StartsWith('ctx')) 'ctx nao deveria aparecer'
}

Test-Case 'used_percentage fracionario e truncado; tokens < 1000 sem sufixo' {
    param($sb)
    $p = Ctx-Payload 2900 200000 6.7; $p.rate_limits = @{ five_hour = @{ used_percentage = 1 }; seven_day = @{ used_percentage = 1 } }
    Assert-True ((Strip-Ansi (Invoke-Statusline $sb $p)).StartsWith('ctx 2k/200k (6%) | ')) 'prefixo ctx'
    $p = Ctx-Payload 2000 200000 0; $p.context_window.current_usage = @{ input_tokens = 999 }
    $p.rate_limits = @{ five_hour = @{ used_percentage = 1 }; seven_day = @{ used_percentage = 1 } }
    Assert-True ((Strip-Ansi (Invoke-Statusline $sb $p)).StartsWith('ctx 999/200k (0%) | ')) 'prefixo ctx < 1000'
}

Test-Case 'seven_day ausente em rate_limits vira 0%' {
    param($sb)
    $p = @{ rate_limits = @{ five_hour = @{ used_percentage = 30 } } }
    Assert-Equal '5h [###-------] 30% () | 7d [----------] 0% ()' (Strip-Ansi (Invoke-Statusline $sb $p)) 'linha'
}

Test-Case 'uso acima de 100% mantem barra cheia' {
    param($sb)
    $p = @{ rate_limits = @{ five_hour = @{ used_percentage = 104 }; seven_day = @{ used_percentage = 0 } } }
    Assert-True ((Strip-Ansi (Invoke-Statusline $sb $p)).StartsWith('5h [##########] 104%')) 'barra cheia'
}

Test-Case 'reset no passado mostra now' {
    param($sb)
    $p = @{ rate_limits = @{ five_hour = @{ used_percentage = 1; resets_at = (Epoch -60) }; seven_day = @{ used_percentage = 1 } } }
    Assert-True ((Strip-Ansi (Invoke-Statusline $sb $p)).Contains('1% (now)')) 'now'
}

# --- Fallback: cache em disco (OAuth usage API) ---

Test-Case 'sem rate_limits usa cache recente, sem buscar' {
    param($sb)
    Write-Cache $sb @{ five_hour = @{ utilization = 45.7; resets_at = (Iso $s_1h31m) }; seven_day = @{ utilization = 12; resets_at = (Iso $s_6d16h) } }
    $p = Ctx-Payload 62000
    Assert-Equal 'ctx 62k/1M (6%) | 5h [####------] 45% (1h31m) | 7d [#---------] 12% (6d16h)' (Strip-Ansi (Invoke-Statusline $sb $p)) 'linha'
}

Test-Case 'sem rate_limits, sem cache e sem credencial mostra usage:loading com ctx' {
    param($sb)
    Assert-Equal 'ctx 62k/1M (6%) | usage:loading' (Strip-Ansi (Invoke-Statusline $sb (Ctx-Payload 62000))) 'linha'
}

Test-Case 'cache so com last_error (sem utilization) mostra usage:loading' {
    param($sb)
    Write-Cache $sb @{ last_error = 'HTTP 429'; last_error_at = (Iso 0) }
    Assert-Equal 'usage:loading' (Strip-Ansi (Invoke-Statusline $sb '{}')) 'linha'
}

Test-Case 'cache corrompido mostra usage:cache-err' {
    param($sb)
    Set-Content -LiteralPath (Join-Path $sb.Dir 'usage-cache.json') -Value '{ nao e json' -Encoding UTF8
    Assert-Equal 'usage:cache-err' (Strip-Ansi (Invoke-Statusline $sb '{}')) 'linha'
}

Test-Case 'stdin vazio nao quebra e sai com 0' {
    param($sb)
    Assert-Equal 'usage:loading' (Strip-Ansi (Invoke-Statusline $sb '')) 'linha'
    Assert-Equal 0 $script:last_exit 'exit code'
}

Test-Case 'flag usage-cache.refresh e consumida no render' {
    param($sb)
    $flag = Join-Path $sb.Dir 'usage-cache.refresh'
    New-Item -ItemType File -Path $flag -Force | Out-Null
    Write-Cache $sb @{ five_hour = @{ utilization = 10 }; seven_day = @{ utilization = 20 } }
    $out = Strip-Ansi (Invoke-Statusline $sb '{}')
    Assert-True (-not (Test-Path -LiteralPath $flag)) 'flag deveria ter sido apagada'
    Assert-Equal '5h [#---------] 10% () | 7d [##--------] 20% ()' $out 'mantem ultimo cache bom'
}

# --- Regressao: [int] arredondava (banker's rounding) dias/horas do reset para cima ---

Test-Case 'regressao: reset em 1,6 dia mostra 1d14h, nao 2d14h' {
    param($sb)
    $s = 1 * 86400 + 14 * 3600 + 24 * 60
    Write-Cache $sb @{ five_hour = @{ utilization = 10; resets_at = (Iso $s) }; seven_day = @{ utilization = 20; resets_at = (Iso $s) } }
    Assert-Equal '5h [#---------] 10% (1d14h) | 7d [##--------] 20% (1d14h)' (Strip-Ansi (Invoke-Statusline $sb '{}')) 'linha'
}

Test-Case 'regressao: reset em 1h45m mostra 1h45m, nao 2h45m' {
    param($sb)
    $s = 1 * 3600 + 45 * 60 + 30
    Write-Cache $sb @{ five_hour = @{ utilization = 10; resets_at = (Iso $s) }; seven_day = @{ utilization = 20; resets_at = (Iso 1830) } }
    Assert-Equal '5h [#---------] 10% (1h45m) | 7d [##--------] 20% (30m)' (Strip-Ansi (Invoke-Statusline $sb '{}')) 'linha'
}

# --- Fetcher ---

Test-Case 'fetcher sem credencial sai com 1 e nao cria cache' {
    param($sb)
    $old_home = $env:USERPROFILE; $env:USERPROFILE = $sb.Home
    try {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sb.Dir 'usage-fetcher.ps1') | Out-Null
        $code = $LASTEXITCODE
    } finally { $env:USERPROFILE = $old_home }
    Assert-Equal 1 $code 'exit code'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $sb.Dir 'usage-cache.json'))) 'cache nao deveria existir'
}

Write-Host ''
$color = if ($script:failed -eq 0) { 'Green' } else { 'Red' }
Write-Host ("{0} ok, {1} falha(s)" -f $script:passed, $script:failed) -ForegroundColor $color
exit ([int]($script:failed -gt 0))
