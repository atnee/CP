# 03 — Auditoria de segurança (OWASP)

## Revisão de 24/12/2026 (depois do Sprint 8)

Método: leitura das migrações 0001 a 0027, das três Edge Functions e do código do site; as 27 migrações foram aplicadas num Postgres 16 local **com os grants padrão do Supabase** (antes o stub não os tinha) e as falhas foram reproduzidas ali e num navegador com Supabase simulado. O Supabase de produção, o painel dele e o GitHub Pages não foram acessados.

| ID | Prior. | Achado (reproduzido) | Correção |
|---|---|---|---|
| S-15 | P1 | Link com `#access_token=` de outra conta trocava a sessão sem perguntar | `authFromHash` pede confirmação com o e-mail da conta |
| S-16 | P1 | `sincronizar_respostas_v2` devolvia 1.000 gabaritos por pedido a qualquer conta | 0028: teto de 2.000 questões novas e 40 simulados por dia |
| S-17 | P1 | `fonte`, `cargo` e outros campos da questão própria sem limite (53 MB aceitos numa linha); sem total por conta | 0028: limite por campo, 20 MB em questões e 10 MB em anotações |
| S-18 | P2 | `aceitar_termos` escrevia no log de auditoria sem limite | 0028: mesma versão não regrava; 20 por dia |
| S-19 | P3 | `authenticated` com `TRUNCATE` (ignora RLS) em cinco objetos; a API REST não expõe o comando | 0028: revoke e padrão fechado para tabelas novas |
| S-20 | P3 | pdf.js 3.11.174 na faixa da CVE-2024-4367; a CSP sem `unsafe-eval` já barra o caminho conhecido | `isEvalSupported: false` |
| S-09 | P1 | Senha mínima de 6 | Site exige 10 em senha nova; falta o mesmo valor no painel do Supabase |

Sem problema: isolamento entre contas (RLS em todas as tabelas), funções `admin_*` com checagem de papel, só duas funções abertas sem login, `search_path` fixo em toda `security definer`, webhook com token e idempotência, nenhum segredo no histórico do git, nenhuma injeção com HTML malicioso em todos os campos de um backup importado (nove telas do app).

Continuam abertos: S-05 (repositório e Pages públicos com as 611 questões; **no plano grátis do GitHub, tornar o repositório privado tira o site do ar**), S-10 (sem cabeçalhos no Pages), CSP com `script-src 'unsafe-inline'`, MFA de administrador, CAPTCHA no cadastro, `main` sem proteção e leitura em massa dos enunciados por `buscar_questoes` (sem teto).

---

## Auditoria original

Método: leitura integral de `index.html` e `supabase/01_estrutura.sql` + **testes reproduzíveis** em Postgres 16 local com um stub mínimo do Supabase (`supabase/tests/00_stub_supabase_local.sql` e `supabase/tests/fase0_auditoria_rls.sql`). O projeto Supabase real **não foi acessado** (bloqueio de rede); configurações de Auth, Storage e plano não foram verificadas.

Como reproduzir:
```bash
psql -d <banco_local> -f supabase/tests/00_stub_supabase_local.sql
psql -d <banco_local> -f supabase/01_estrutura.sql
psql -d <banco_local> -f supabase/tests/fase0_auditoria_rls.sql
```

## 1. Resultados dos testes (18/12/2026, antes da migração 0002)

> Atualização Sprint 1: S-02, S-03, S-04 e S-06 corrigidos pela migração `20261218000002_seguranca.sql` e S-07 pela remoção do Tailwind CDN, pdf.js local e CSP (verificado por `supabase/tests/run.sh` e pelos testes E2E). S-01 continua aberto até a RPC de busca. A correção só vale em produção depois que a migração for aplicada.

| Teste | Resultado observado | Achado |
|---|---|---|
| T1 — conta comum lê `gab` de questão oficial | Retornou `gab = B` | **S-01 confirmado** |
| T2 — gravar `acertou=true, acertos=999` em questão errada | Aceito | **S-02 confirmado** |
| T3 — usuário C lê respostas de B (IDOR) | 0 linhas | RLS correto |
| T4 — usuário cria questão “minha” com ID oficial futuro e depois a carga oficial roda | A linha ficou `src='minha'`, `dono=C`, com o texto oficial; outra conta vê 0 linhas | **S-03 confirmado** |
| T5 — ~5 MB de texto aleatório em `estado_usuario.dados` | Aceito (5.120.016 bytes) | **S-04 confirmado** |
| T6 — `anon` lê `questoes` | `permission denied` | Correto |

## 2. Achados

| ID | OWASP | Prior. | Achado | Evidência | Correção |
|---|---|---|---|---|---|
| S-01 | A01 Broken Access Control | **P0** | Qualquer conta autenticada lê todo o conteúdo pago, inclusive gabaritos, via `GET /rest/v1/questoes` | Política `ler questoes`; T1 | Revogar `select` em conteúdo; RPC paginada sem gabarito; gabarito só via `responder()`; cotas por plano no servidor |
| S-02 | A04 Insecure Design | P1 | Correção e contadores definidos pelo cliente | `ansToRow` (`index.html:2854`); política `for all` em `respostas`; T2 | `tentativas` só por RPC `security definer` que compara com o gabarito |
| S-03 | A01 | P1 | Sequestro de ID de questão oficial | Política `criar minhas` sem restrição de `id`; upsert em `carregar_oficiais` não corrige `dono/src`; T4 | `check (src='oficial' or id like 'u-%')` + upsert que recusa conflito com `dono` não nulo; ou IDs uuid no servidor |
| S-04 | A04 / abuso | P1 | Sem limite de tamanho em `estado_usuario` e questões próprias | T5 | `check (pg_column_size(dados) <= 524288)`; cotas; foto no Storage |
| S-05 | A01 | **P0** | Banco completo e gabaritos em repositório **público** | `dados/questoes.json`, `supabase/02–06`; `gh api repos/atnee/cp` → `public` | Repo privado; dados fora do git; considerar limpar histórico (destrutivo: requer autorização) |
| S-06 | A01 / A07 | P1 | Papel de administrador = primeira linha de `auth.users` | `carregar_oficiais` | Tabela de papéis; MFA obrigatório para staff; `logs_auditoria` |
| S-07 | A08 Software and Data Integrity | P1 | Scripts de terceiros sem SRI e sem CSP: Tailwind Play CDN (executa JS arbitrário da CDN), pdf.js do cdnjs | `index.html:13`, `:610` | Remover Tailwind; empacotar pdf.js; CSP `script-src 'self'` |
| S-08 | A07 Identification & Auth Failures | P1 | Tokens de sessão em `localStorage` | `SESS_KEY` (`index.html:2702`) | Aceitável com CSP forte e sem XSS (padrão Supabase). Mitigar com CSP, expiração curta do JWT e rotação de refresh token (verificar no painel) |
| S-09 | A07 | P1 | Senha mínima de 6 caracteres, sem CAPTCHA, sem MFA | `authSubmit` | Mínimo 10 + checagem de senhas vazadas (Auth do Supabase), Turnstile/hCaptcha no cadastro e recuperação, MFA TOTP para staff |
| S-10 | A05 Security Misconfiguration | P2 | GitHub Pages não permite cabeçalhos (CSP, HSTS, X-Frame-Options, Referrer-Policy) | Hospedagem | Migrar para hospedagem com cabeçalhos configuráveis |
| S-11 | A09 Logging & Monitoring | P2 | Sem logs de segurança e de auditoria | Ausência | `logs_auditoria` + alertas; logs do Supabase |
| S-12 | A05 | P2 | Mensagens de erro do PostgREST exibidas parcialmente ao usuário (`'Não deu para carregar agora: ' + m.slice(0,160)`) | `seedBank` | Mensagem genérica ao usuário + Sentry |
| S-13 | Privacidade | P3 | Google Fonts carregada de terceiro (IP do usuário) | `index.html:12` | Auto-hospedar fonte |
| S-14 | A03 Injection | P3 | Foto de perfil vinda do estado é inserida em `src` com `esc()` mas sem validar esquema | `avatarHTML` | Validar `^data:image/(png|jpeg|webp);base64,` ou URL do Storage (risco atual: só o próprio usuário) |

## 3. Itens verificados sem problema

- **XSS:** todas as interpolações de dados de usuário e do banco passam por `esc()`; imagens de questões exigem prefixo `data:image/`; links de prova exigem `https://`. Nenhum `eval`/`new Function`.
- **SQL Injection:** não há SQL montado no cliente; filtros REST usam `encodeURIComponent` (`inList`); a função usa `jsonb_populate_recordset` (sem SQL dinâmico) e `search_path` fixo.
- **IDOR:** RLS de `respostas` e `estado_usuario` isola usuários (T3).
- **CSRF:** não aplicável (autenticação por cabeçalho `Authorization`, sem cookies).
- **service_role:** **não** aparece no repositório; a chave embutida é `anon` (JWT com `role: anon`). Confirmado por decodificação do payload.
- **Webhooks:** inexistentes hoje.
- **Rate limiting:** apenas os limites padrão do Supabase Auth; PostgREST sem limite por usuário (necessário antes de liberar RPCs de IA ou busca pesada).

## 4. Requisitos de segurança para as próximas fases

1. Nenhuma chave de IA ou de pagamento no cliente; apenas em segredos de Edge Functions.
2. Webhooks com verificação de assinatura (HMAC/token do provedor), tabela de idempotência (`evento_id UNIQUE`), reprocessamento seguro e resposta 2xx rápida.
3. RPCs `security definer` com `set search_path = ''`, nomes qualificados, `revoke execute from public, anon` e testes pgTAP.
4. Rate limiting por usuário em RPCs de custo (IA, busca, exportação) via tabela de cotas + janela deslizante.
5. Prompt injection: conteúdo de editais e questões importadas sempre tratado como dado (delimitado, sem ferramentas com efeito colateral), saída validada por esquema.
6. MFA obrigatório para papéis administrativos; sessões de admin com expiração curta.
7. Backups + teste de restauração; plano de resposta a incidentes (ver 12).

## 5. Pendências que dependem do dono (sem acesso deste ambiente)

- Exportar o esquema real (`supabase db dump --schema-only` ou SQL Editor) para comparar com `01_estrutura.sql`.
- Informar: plano do Supabase, confirmação de e-mail ligada, provedor SMTP, expiração de JWT, rotação de refresh token, se há outros projetos/chaves.
- Autorizar tornar o repositório privado e, se desejado, limpar o histórico do git que contém os dados.
