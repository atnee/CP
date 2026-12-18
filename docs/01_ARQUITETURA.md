# 01 — Arquitetura

## 1. Arquitetura atual (as-is)

```
Navegador (GitHub Pages, repo público)
 └─ index.html (HTML + CSS + JS, ~200 KB, sem build)
     ├─ CDNs: cdn.tailwindcss.com (Play CDN), Google Fonts, cdnjs pdf.js 3.11.174
     ├─ localStorage: estado completo (estudosConcurso.v1), sessão (tokens), dono
     └─ fetch direto ─► Supabase
          ├─ /auth/v1   (e-mail + senha, refresh token)
          └─ /rest/v1   (PostgREST)
               ├─ questoes, imagens, respostas, estado_usuario (RLS)
               ├─ view desempenho_por_materia (não usada pelo site)
               └─ rpc/carregar_oficiais (security definer, 1ª conta)
```

### 1.1 Padrões identificados

| Aspecto | Padrão atual | Avaliação |
|---|---|---|
| Renderização | Funções `viewX()` retornam template strings; `render()` reescreve `innerHTML` da view inteira | Simples e rápido para o tamanho atual; re-render total perde foco/scroll (há compensações manuais) |
| Estado | Objeto global `S` + `ui`; `save()` grava em `localStorage` e agenda push | Acoplado; sem camada de dados testável |
| Eventos | Delegação global por `data-act` em `document` | Bom padrão, fácil de migrar para módulos |
| Segurança de saída | `esc()` aplicado de forma consistente; imagens aceitas só com prefixo `data:image/` | Bom |
| Acesso a dados | `sbRest()` genérico, paginação por `Range` de 1000 | Bom isolamento; falta camada de repositório |
| Sincronização | Snapshot/diff de chaves (`snapshotOf`) e upsert em lote | Engenhoso; frágil a relógio do cliente |
| Estilos | Variáveis CSS (tokens) para tema claro/escuro, glassmorphism | Base boa para design system |
| Código | 1 arquivo, ~145 funções, ~3.200 linhas | Limite prático de manutenção já atingido |

### 1.2 Tecnologias consolidadas (preservar)

- **Supabase (Postgres + Auth + PostgREST)**: adequado ao porte e ao objetivo; manter.
- **JavaScript sem framework no app do estudante**: funciona; não reescrever. Introduzir build e módulos.
- **GitHub** como controle de versão.

### 1.3 Tecnologias a substituir (com justificativa)

| Atual | Proposta | Justificativa |
|---|---|---|
| Tailwind Play CDN | Remover | Praticamente nenhuma classe utilitária é usada (`preflight` desligado); o próprio Tailwind desaconselha o Play CDN em produção; ~300 KB de JS e um ponto de ataque de cadeia de suprimentos |
| pdf.js via cdnjs | Pacote npm empacotado pelo Vite (carregado sob demanda) | Integridade (sem SRI hoje), versão fixa, CSP restritiva |
| GitHub Pages com repo público | Hospedagem estática com repo privado (Cloudflare Pages, Vercel ou Netlify) | Repo precisa ser privado (D-01); cabeçalhos de segurança (CSP, HSTS) configuráveis — o Pages não permite cabeçalhos |
| `fetch` manual para Auth | `supabase-js` v2 (só no módulo de auth/realtime) ou manter fetch | Opcional. Recomendo **manter o fetch** no app por ora (já funciona e é leve) e usar `supabase-js` apenas onde trouxer ganho claro (MFA, OAuth). Decisão registrada como ADR-003 |

## 2. Arquitetura alvo (to-be), evolutiva

```
Cliente web (Vite, módulos ES, TS gradual)
 ├─ app do estudante (SPA)          ─┐
 ├─ painel administrativo (SPA, rota separada, MFA)  ├─► Supabase
 └─ landing + páginas legais (HTML estático, SEO)   ─┘     ├─ Auth (+ MFA staff, CAPTCHA)
                                                          ├─ Postgres
                                                          │   ├─ schema public  (só views/RPCs expostas)
                                                          │   ├─ schema app     (tabelas, sem acesso direto do anon/authenticated quando houver conteúdo pago)
                                                          │   ├─ RLS em tudo, funções security definer auditadas
                                                          │   └─ pg_trgm / FTS / (pgvector na Fase 4)
                                                          ├─ Storage (imagens das questões, fotos, editais PDF)
                                                          ├─ Edge Functions
                                                          │   ├─ webhook-pagamentos (assinatura verificada, idempotente)
                                                          │   ├─ ia-gateway (provedores, cotas, cache, custos)
                                                          │   └─ importacao (validação e staging)
                                                          └─ pg_cron (materialized views, limpeza, revisões do dia)
Serviços externos: provedor de pagamento (1), provedor(es) de IA via gateway, Sentry, e-mail transacional (SMTP próprio)
```

### 2.1 Princípios

1. **Servidor decide**: correção, cotas, plano e permissões são validados no Postgres/Edge Functions, nunca só no cliente.
2. **Conteúdo pago não é legível por `select` direto**: questões são servidas por RPC paginada; o gabarito só sai após a resposta (ou para planos que permitam “ver gabarito”).
3. **Monólito modular**: um único projeto Supabase e um único repositório front, divididos em módulos (questões, cadernos, simulados, revisão, plano, IA, billing, admin). Sem microsserviços, sem filas externas até haver necessidade medida; `pg_cron` + tabelas de jobs resolvem o assíncrono inicial.
4. **Migrações versionadas** (`supabase/migrations/*.sql`) aplicadas por CI em homologação e, com aprovação manual, em produção.
5. **Ambientes**: local (Supabase CLI/Docker) → homologação (projeto Supabase separado) → produção.

### 2.2 Estrutura de pastas proposta

```
/apps/web            # app do estudante (Vite)
/apps/admin          # painel administrativo (Vite, mesma base de componentes)
/apps/site           # landing + legais (estático)
/packages/ui         # design system (CSS tokens + componentes JS)
/packages/core       # cliente Supabase, tipos, regras puras (parser, FSRS, simulados)
/supabase/migrations # SQL versionado
/supabase/functions  # Edge Functions (Deno)
/supabase/tests      # pgTAP (RLS e RPCs)
/tests/e2e           # Playwright
/docs                # esta documentação
```

A migração do `index.html` atual para `/apps/web` é **incremental**: primeiro mover CSS e JS para arquivos e módulos sem mudar comportamento (teste E2E de regressão antes e depois), depois extrair os módulos.

## 3. Decisões arquiteturais (ADR resumidas)

| ADR | Decisão | Status |
|---|---|---|
| ADR-001 | Manter Supabase como backend único | Proposta |
| ADR-002 | Introduzir Vite + módulos ES; TypeScript gradual (JSDoc + `checkJs` primeiro) | Proposta |
| ADR-003 | Manter `fetch` próprio para REST; avaliar `supabase-js` só para MFA/OAuth | Proposta |
| ADR-004 | Sem framework de UI no app do estudante na Fase 1; reavaliar antes do painel admin (opções: manter vanilla com Web Components ou Svelte). Recomendação inicial: Web Components leves para reutilização, sem dependência pesada | Proposta — decisão do produto |
| ADR-005 | Conteúdo de questões servido por RPC; tabelas de conteúdo sem `select` direto para `authenticated` | Proposta |
| ADR-006 | Um único provedor de pagamento (ver 07) | Proposta |
| ADR-007 | Gateway de IA próprio em Edge Function, interface por provedor, sem SDK de IA no cliente | Proposta |
| ADR-008 | Repositório privado e hospedagem com cabeçalhos de segurança | Proposta — requer ação do dono |

## 4. Escalabilidade (teórica — exige teste de carga)

| Questões | Comportamento atual | Com arquitetura alvo |
|---|---|---|
| 10 mil | `loadBank` baixaria ~25–30 MB (texto + imagens base64) por login: inviável em celular | RPC paginada (20 por página), índices compostos: trivial |
| 100 mil | Inviável | Precisa índices GIN (FTS/trigram) e filtros por FK; ~0,5–1 GB de texto; plano Pro com compute Small/Medium |
| 1 milhão | Inviável | Particionar `tentativas`; contadores pré-agregados; FTS com `tsvector` gerado; avaliar compute Large |
| 5 milhões | Inviável | Igual acima + materialized views por filtro frequente, busca em réplica de leitura, possivelmente motor de busca dedicado só se medido |

| Usuários cadastrados | Simultâneos estimados (5–10%) | Observação |
|---|---|---|
| 1 mil | 50–100 | Plano Pro com compute Micro provavelmente suficiente |
| 10 mil | 500–1.000 | Small/Medium; pooler de conexões (Supavisor) já é padrão no PostgREST |
| 50 mil | 2.500–5.000 | Medium/Large; `tentativas` cresce ~milhões de linhas/mês → particionar por mês |
| 100 mil | 5.000–10.000 | Large + réplica de leitura; cache de CDN para imagens; testes de carga obrigatórios |

O gargalo provável não é a leitura de questões, e sim **escrita de tentativas** e **agregações de estatística**. Por isso: tabela append-only enxuta, agregados incrementais por trigger ou `pg_cron`, e nada de `count(*)` sobre tabelas grandes em tempo real.
