# TokensMonitor

Statusline para Claude Code: Windows (PowerShell, `*.ps1`) e Linux/WSL (bash, `statusline-tokens.sh`). Mostra contexto da sessão em tokens + utilização 5h/7d. Os dois ports têm a mesma saída: mudança em um deve ir para o outro.

## Stack

- Windows PowerShell 5.1 (`powershell.exe`)
- Encoding UTF-8 forçado em stdin/stdout
- Sem deps externas. Tudo `Invoke-RestMethod` + IO nativo.
- Sem processos background. Sem locks. Nenhum handle preso após render.

## Arquivos

| Arquivo | Função |
|---------|--------|
| `statusline-tokens.ps1` | Entry point. Claude Code injeta JSON via stdin. Contexto de `context_window`; 5h/7d de `rate_limits` ou, sem ele, do cache (fetcher inline se cache > 60s ou flag). Renderiza ANSI. |
| `usage-fetcher.ps1` | Standalone. Lê OAuth token, GET usage endpoint, grava `usage-cache.json`. Timeout 5s. |
| `refresh.ps1` | Comando manual. Força fetcher. Se falhar, cria `usage-cache.refresh` pra próximo render tentar. |
| `usage-cache.json` | Cache `five_hour` / `seven_day` / `extra_usage`. |
| `usage-cache.refresh` | Flag opcional. Existência força refetch no próximo render. Deletada após uso. |
| `statusline-tokens.sh` | Port bash (Linux/WSL), mesma saída. Requer `curl` + `jq`. |
| `tests/run-tests.ps1` | Testes do port Windows. PowerShell puro, sem Pester, sem rede (home falsa sem credencial). |

## Fluxo

1. Claude Code chama `statusline-tokens.ps1` via stdin JSON (`context_window`, `rate_limits`).
2. Contexto: `input_tokens + cache_creation_input_tokens + cache_read_input_tokens` de `context_window.current_usage` / `context_window_size`. Cor por tokens: < 120k verde, ≥ 120k amarelo, ≥ 140k vermelho (`$ctx_warn` / `$ctx_crit`).
3. 5h/7d: `rate_limits.*.used_percentage` do stdin, se vier (sem rede).
4. Senão: cache > 60s ou flag `.refresh` → roda `usage-fetcher.ps1` inline; lê `usage-cache.json` (`*.utilization`).
5. Escreve string ANSI: `ctx 62k/1M (6%) | 5h [bar] X% (1h31m) | 7d [bar] Z% (6d16h)`. Sem dados de uso: `usage:loading`; cache corrompido: `usage:cache-err`.
6. Sai. Nenhum processo permanece.

## Refresh manual

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\refresh.ps1
```

Ou crie a flag sem rodar nada (próximo render pega):

```powershell
New-Item -ItemType File .\usage-cache.refresh -Force
```

## Cores ANSI

- pct ≥ 80 → vermelho (`\e[31m`)
- pct ≥ 50 → amarelo (`\e[33m`)
- < 50 → verde (`\e[32m`)
- Dim (`\e[2m`) labels.

## Endpoint OAuth

`GET https://api.anthropic.com/api/oauth/usage`
Headers:
- `Authorization: Bearer <accessToken>`
- `anthropic-beta: oauth-2025-04-20`

Timeout 5s. Falha → fetcher mantém cache antigo, adiciona `last_error` (`HTTP <código>`, `HTTP 000` sem resposta) + `last_error_at`. Sem cache anterior, grava só o erro (mtime segura o throttle). Escrita atômica via `.tmp` + `Move-Item`.

## Throttle

`$min_refetch_sec = 60` em `statusline-tokens.ps1` (e `min_refetch_sec` no `.sh`). Com 5s o endpoint responde 429. Só vale para o fallback: com `rate_limits` no stdin não há fetch.

## Gotchas Windows / PowerShell 5.1

- Path do projeto contém `(((` — sempre `-LiteralPath`, nunca glob.
- `$ErrorActionPreference = 'SilentlyContinue'` em todos scripts. Erros silenciosos (statusline não pode travar Claude Code).
- Sem `&&` em PS 5.1 — usar `;` ou `if ($?)`.
- Encoding UTF-8 forçado (`[Console]::OutputEncoding`) para chars ANSI/acentos.
- Fetcher spawn como child `powershell` (não `Start-Process`). Bloqueia render por até ~5s no pior caso. Aceitável.
- Nunca `[int]` para truncar: arredonda (banker's rounding) — 1,6 dia virava `2d`, 45,7% virava `46%`. Usar `[math]::Floor`. Coberto por teste de regressão.
- Datas: `[DateTimeOffset]::Parse(..., InvariantCulture)`, não `[datetime]::Parse` (cultura pt-BR, fuso).
- `[Console]::InputEncoding` = UTF-8 antes de ler stdin (paths com acento no JSON).

## Integração Claude Code

Referenciado em `~/.claude/settings.json` como `statusLine.command`. Verificar:

```powershell
Get-Content "$env:USERPROFILE\.claude\settings.json" | Select-String -Pattern 'statusline-tokens'
```

## Verificação rápida

```powershell
Get-Item .\usage-cache.json | Select LastWriteTime    # idade do último fetch
Get-Content .\usage-cache.json                        # conteúdo
```

Nenhum processo deve permanecer entre renders. Confirmar:

```powershell
Get-Process powershell -ErrorAction SilentlyContinue | Where-Object { $_.Path -like '*statusline*' -or $_.CommandLine -like '*usage-*' }
```

## Manutenção

- Cache stale → fetcher mantém último bom, adiciona `last_error`.
- Reset manual: deletar `usage-cache.json`.
- Forçar próximo refetch sem rodar: `New-Item .\usage-cache.refresh -Force`.

## TODO/Risco conhecido

- Sem custo em dinheiro (só contexto + 5h/7d).
- Token OAuth pode expirar — fetcher não faz refresh, só falha silenciosa.
- Sem retry/backoff no fetcher (timeout 5s, exit 1).
- Sem `rate_limits` no stdin: um render a cada 60s gasta spawn powershell + HTTP.

## Testes

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .	estsun-tests.ps1
```

Rodar antes e depois de qualquer mudança no `.ps1`. Bug corrigido ganha caso de regressão (nome começa com `regressao:`).
