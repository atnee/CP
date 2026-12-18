# 09 — Plano de testes

Estado atual (Sprint 1): `supabase/tests/run.sh` (17 verificações de autorização/RPC em Postgres) e `tests/e2e/app.test.mjs` (5 fluxos com Supabase simulado), rodando no CI (`.github/workflows/ci.yml`). Os testes de banco usam SQL com asserções em vez de pgTAP, para não depender de extensão. O roteiro histórico da Fase 0 é `supabase/tests/fase0_auditoria_rls.sql`.

## 1. Pirâmide e ferramentas

| Camada | Ferramenta | Escopo | Meta |
|---|---|---|---|
| Unitários | Vitest | Funções puras: `parseQuestions`, `parseEdital`, FSRS, regras de simulado (penalidade, pesos), cálculo de métricas | ≥ 80% das regras puras |
| Banco / RLS | pgTAP (`supabase test db`) | Cada política, cada RPC, papéis, cotas, IDOR entre usuários | 100% das tabelas com dados de usuário |
| Integração | Vitest + Supabase local | RPCs `buscar_questoes`, `responder`, webhooks com payloads reais do sandbox | Fluxos críticos |
| E2E | Playwright | Cadastro, login, filtros, responder, favoritos, caderno, simulado, checkout sandbox, exclusão de conta | Fluxos de receita e de dados |
| Acessibilidade | axe-core via Playwright + revisão manual com leitor de tela | Telas principais | 0 violações sérias/críticas |
| Responsividade | Playwright em 360×800, 768×1024, 1366×768 | Telas principais | Sem rolagem horizontal; alvos ≥ 44 px |
| Desempenho | Lighthouse CI; `EXPLAIN ANALYZE` em RPCs com 100 mil questões sintéticas | Landing e app | LCP < 2,5 s (4G), RPC p95 < 300 ms |
| Carga | k6 contra homologação | Busca, responder, login | Ver metas abaixo |
| Regressão | Toda a suíte no CI a cada PR | — | PR não mescla com falha |

## 2. Casos obrigatórios de autorização (RLS)

1. Usuário A não lê/edita/apaga respostas, tentativas, anotações, favoritos, cadernos privados, estado e assinaturas de B.
2. `authenticated` não lê gabarito por `select`; só por `responder()` ou permissão de plano.
3. `authenticated` não insere em `tentativas` diretamente; não altera `acertou`.
4. Usuário não cria questão com ID fora do padrão `u-…` nem altera `src`/`dono`.
5. Usuário não altera o próprio `papel` nem o próprio plano.
6. Free não ultrapassa cota diária via chamadas diretas à API.
7. Webhook sem assinatura válida → 401, sem efeito; evento repetido → sem efeito duplicado.
8. Staff sem MFA (`aal1`) não acessa RPCs administrativas.
9. `anon` não acessa nada além da landing e de RPCs públicas explícitas.

## 3. Pagamentos

Sandbox do provedor: criação, renovação, falha de cartão, Pix pago/expirado, cancelamento, reembolso, upgrade pró-rata, downgrade no fim do período, chargeback, webhook fora de ordem.

## 4. Metas iniciais de carga (a validar)

| Cenário | Meta |
|---|---|
| 200 usuários simultâneos resolvendo (1 resposta a cada 20 s) | p95 `responder` < 250 ms, 0 erros |
| Busca com filtros combinados, 50 req/s | p95 < 300 ms |
| Pico de login (100/min) | Sem 429 indevido |

Nenhum número de capacidade será divulgado como comprovado sem esses testes.

## 5. Ambientes e CI/CD

- **local** (Supabase CLI/Docker) → **homologação** (projeto Supabase separado, deploy de preview por PR) → **produção** (deploy manual aprovado).
- Pipeline: lint → unitários → `supabase db reset` + pgTAP → build → E2E em preview → aprovação → migração em produção → deploy.
- Rollback: front por redeploy da versão anterior; banco por migrações expand/contract (sem remoções no mesmo deploy) e backup/PITR.

## 6. Definição de pronto

Funcionalidade só é “concluída” com: critérios de aceitação do backlog atendidos, testes automatizados correspondentes verdes no CI, verificação em homologação e registro em `13_CHANGELOG.md` e `14_STATUS_IMPLEMENTACAO.md`.
