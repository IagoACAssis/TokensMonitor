# Claude Code Tokens Monitor

Statusline para [Claude Code](https://claude.com/claude-code) no Windows (PowerShell) e no Linux/WSL (bash). Mostra o contexto da sessão em tokens e a utilização da janela de 5 horas e 7 dias em barras coloridas.

```
ctx 62k/1M (6%) | 5h [##--------] 21% (1h31m) | 7d [----------] 4% (6d16h)
```

- Contexto: **verde** < 120k · **amarelo** ≥ 120k · **vermelho** ≥ 140k tokens (ajuste `$ctx_warn` / `$ctx_crit` no `.ps1`, `ctx_warn` / `ctx_crit` no `.sh`). A cor segue os tokens, não o percentual, porque em janelas de 1M o percentual fica baixo.
- Uso 5h/7d: **verde** < 50% · **amarelo** ≥ 50% · **vermelho** ≥ 80%.
- O uso 5h/7d vem do campo `rate_limits` que o próprio Claude Code manda no stdin, sem chamada de rede. Se esse campo não vier, cai para a OAuth usage API com cache em disco (throttle de 60s; com 5s o endpoint responde 429).
- Sem daemon, sem agendamento, sem processo residente.
- Windows: zero dependências externas, só PowerShell 5.1 nativo. Linux/WSL: `bash`, `curl` e `jq`.

## Requisitos

- Windows 10/11
- PowerShell 5.1+ (já vem no Windows)
- Claude Code instalado e logado (`claude` rodado pelo menos uma vez — gera `~/.claude/.credentials.json`)

## Instalação

```powershell
git clone https://github.com/<seu-usuario>/claude-tokens-monitor.git
cd claude-tokens-monitor
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

O installer:

1. Copia scripts para `%USERPROFILE%\.claude\statusline-tokens\`.
2. Adiciona chave `statusLine` em `%USERPROFILE%\.claude\settings.json` (preserva o resto do JSON; se inválido, salva `.bak`).
3. Limpa resíduos de instalações antigas (hook `UserPromptSubmit` e `commands\monitor-refresh.md` legados, se existirem).
4. Roda o fetcher uma vez para popular `usage-cache.json`.

Reinicie o Claude Code. Pronto.

## Desinstalação

```powershell
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1
```

Remove o diretório de instalação, retira `statusLine` do `settings.json` (com backup `.bak`) e limpa resíduos legados (hook `UserPromptSubmit` e `commands\monitor-refresh.md`, se existirem). Só mexe na chave `statusLine` se ela apontar para `statusline-tokens.ps1` — configs custom de outras ferramentas são preservadas.

## Linux / WSL (bash)

Port em bash do statusline, em um único script: `statusline-tokens.sh`, com a mesma saída do Windows. Requer `bash`, `curl` e `jq`.

Instalação:

```bash
mkdir -p ~/.claude/statusline-tokens
cp statusline-tokens.sh ~/.claude/statusline-tokens/
chmod +x ~/.claude/statusline-tokens/statusline-tokens.sh
```

Em `~/.claude/settings.json`:

```json
"statusLine": {
  "type": "command",
  "command": "bash ~/.claude/statusline-tokens/statusline-tokens.sh",
  "padding": 0
}
```

Refresh manual: `touch ~/.claude/statusline-tokens/usage-cache.refresh`.

Para controlar a compactação manualmente (`/compact` e `/clear` continuam funcionando), desative a automática em `settings.json`:

```json
"env": { "DISABLE_AUTO_COMPACT": "1" }
```

## Como funciona

| Arquivo | Função |
|---------|--------|
| `statusline-tokens.ps1` | Entry point. Claude Code injeta JSON via stdin a cada render. |
| `usage-fetcher.ps1` | Fallback. Lê OAuth token de `~/.claude/.credentials.json`, GET no usage endpoint, grava `usage-cache.json`. Timeout 5s. |
| `refresh.ps1` | Refresh manual. Roda o fetcher; se falhar, cria `usage-cache.refresh` para o próximo render tentar. |
| `usage-cache.json` | Cache da última resposta (`five_hour` / `seven_day` / `extra_usage`), ou só `last_error` se nunca houve resposta boa. |
| `usage-cache.refresh` | Flag opcional. Se existir, força refetch no próximo render. Deletada após uso. |
| `tests/run-tests.ps1` | Testes do statusline Windows. PowerShell puro, sem rede. |

Fluxo por render:

1. Claude Code chama `statusline-tokens.ps1` via stdin JSON.
2. Contexto: soma `input_tokens + cache_creation_input_tokens + cache_read_input_tokens` de `context_window.current_usage` e mostra contra `context_window_size`.
3. Uso 5h/7d: se o stdin traz `rate_limits`, usa direto (sem rede, sem cache).
4. Senão: checa idade do `usage-cache.json`. Se > 60s **ou** flag `.refresh` presente → roda `usage-fetcher.ps1` inline (spawn child `powershell`, bloqueia até ~5s no pior caso). Lê o cache.
5. Renderiza a linha ANSI e sai. Nenhum processo residente.

Throttle de 60s (`$min_refetch_sec` em `statusline-tokens.ps1`) evita 429 no endpoint quando o Claude Code chama o statusline várias vezes seguidas. Em falha, o fetcher mantém o último cache bom e grava `last_error` (`HTTP <código>`, ou `HTTP 000` sem resposta); sem cache anterior, grava só o erro, e o mtime do arquivo segura o throttle.

## Testes (Windows)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

Cada caso roda o statusline num diretório temporário com uma home falsa sem credenciais, então nenhum teste chama a API.

## Refresh manual

Rode no PowerShell (fora do Claude Code, ou via prefixo `!` numa sessão Claude Code):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.claude\statusline-tokens\refresh.ps1"
```

Ou só criar a flag — o próximo render do statusline faz o fetch automaticamente:

```powershell
New-Item -ItemType File "$env:USERPROFILE\.claude\statusline-tokens\usage-cache.refresh" -Force
```

> Não existe slash command `/monitor-refresh`. Versões antigas registravam um, mas slashes desconhecidos são interceptados pelo Claude Code antes de qualquer hook — não havia como fazer funcionar de forma confiável. Use os comandos acima.

## Verificar estado

```powershell
cd $env:USERPROFILE\.claude\statusline-tokens
Get-Item .\usage-cache.json | Select LastWriteTime    # idade do último fetch
Get-Content .\usage-cache.json                        # conteúdo bruto
```

Nenhum processo persistente. Confirmar:

```powershell
Get-Process powershell -ErrorAction SilentlyContinue |
    Where-Object { $_.MainWindowTitle -like '*usage-*' -or $_.Path -like '*statusline*' }
```

## Troubleshooting

**Statusline mostra `usage:loading`**
- `usage-cache.json` ainda não foi criado. Rode `refresh.ps1` (ver [Refresh manual](#refresh-manual)). Se persistir, OAuth pode estar expirado — rode `claude` e refaça login.

**Statusline mostra `usage:cache-err`**
- `usage-cache.json` corrompido. Delete e rode `refresh.ps1`.

**Statusline some sem motivo**
- Cheque `settings.json`: `Get-Content "$env:USERPROFILE\.claude\settings.json" | Select-String 'statusline-tokens'`. Se a chave sumiu, rode `install.ps1` de novo.

**Fetch falha silenciosamente**
- Fetcher mantém o último cache bom e grava `last_error` + `last_error_at` no JSON. Olhe `usage-cache.json` para a mensagem.

**Path do repo com caracteres especiais (parênteses, espaços)**
- O installer copia tudo para `%USERPROFILE%\.claude\statusline-tokens\`, então o path do clone não importa em runtime.

## Privacidade

- Token OAuth lido de `~/.claude/.credentials.json` (mesmo arquivo que o Claude Code já usa).
- Único endpoint chamado: `api.anthropic.com/api/oauth/usage`.
- Cache fica local em `%USERPROFILE%\.claude\statusline-tokens\usage-cache.json`. Nada é enviado para terceiros.

## Limitações conhecidas

- Token OAuth pode expirar — fetcher não faz refresh, só falha silenciosa (resolve com `claude` login novo).
- Sem retry/backoff no fetcher (timeout 5s, exit 1 em falha).
- Sem `rate_limits` no stdin, um render a cada 60s gasta spawn powershell + HTTP. Com `rate_limits` (versões atuais do Claude Code), nenhuma chamada de rede.
- Sem custo em dinheiro: só contexto e uso 5h/7d.

## Roadmap

- [x] Port Linux/WSL (bash)
- [x] Contexto da sessão e `rate_limits` do stdin também no Windows
- [ ] Testar o port bash no macOS (usa `date -d` e `stat -c`, do GNU)
- [ ] Modo verboso opcional (custo)
- [ ] Refresh transparente do token OAuth

## Licença

MIT
