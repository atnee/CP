# 13 — Changelog

Formato: data · fase · o que mudou · arquivos · migrações · testes.

## 18/12/2026 — Fase 1 · Sprint 1 (fundamentos e segurança)

- **O que foi implementado:** papéis de acesso (`perfis`, `tem_papel`), fim da regra “primeira conta é admin”; proteção de IDs de questões oficiais; limites de tamanho/quantidade; colunas `origem`, `licenca`, `situacao`; tabela `tentativas` e RPC `responder()` (correção no servidor); RPC `sincronizar_respostas()`; navegador perde permissão de gravar acertos; app passa a usar as RPCs com compatibilidade para banco sem a migração; Tailwind Play CDN removido; pdf.js servido pelo próprio site; CSP; contraste do modo claro (AA); importador sem menção a concorrente; suíte de testes do banco; testes E2E; CI no GitHub Actions.
- **Arquivos:** `index.html`; `supabase/migrations/20261218000002_seguranca.sql`; `supabase/tests/run.sh`, `01_rls_test.sql`; `tests/e2e/app.test.mjs`; `vendor/pdfjs-3.11.174/`; `.github/workflows/ci.yml`; docs.
- **Migração necessária:** `supabase/migrations/20261218000002_seguranca.sql` (aditiva, reexecutável). Aplicar no SQL Editor **depois** que o PR for mesclado e o site atualizado.
- **Testes:** `supabase/tests/run.sh`: 19 verificações ok (conflitos de sincronização decididos pelo nº de tentativas, não pelo relógio), 1 pendência conhecida (S-01, gabarito por `select`); controle negativo: sem a migração a suíte falha. Migração rodada 2x seguidas sem erro; backfill testado (primeira conta vira admin, oficiais existentes recebem `oficial_publica/a_validar`). E2E: 8/8 (login e filtros, responder via RPC, resposta lenta sem contagem dupla, refazer com servidor lento e com correção terminando no meio da sincronização, compatibilidade sem migração, questão própria `u-…`, edital em PDF com CSP e sem CDNs).
- **Problemas/limitações:** não testado contra o Supabase real (sem acesso de rede); contadores antigos de acertos vindos do navegador são aceitos com teto e marcados como legados; respostas dadas sem conexão não geram linha em `tentativas`.

## 18/12/2026 — Fase 0 (diagnóstico)

- **O que foi feito:** auditoria completa do repositório e do esquema declarado em `supabase/01_estrutura.sql`; criação da pasta `docs/` com os 15 documentos; roteiro reproduzível de testes de segurança.
- **Arquivos adicionados:** `docs/00…14_*.md`, `supabase/tests/00_stub_supabase_local.sql`, `supabase/tests/fase0_auditoria_rls.sql`.
- **Arquivos modificados:** nenhum arquivo do aplicativo.
- **Migrações:** nenhuma.
- **Testes:** `fase0_auditoria_rls.sql` executado em Postgres 16 local com stub do Supabase. Confirmou S-01 (gabarito legível), S-02 (acerto forjado), S-03 (sequestro de ID), S-04 (sem limite de tamanho); confirmou isolamento entre usuários (T3) e bloqueio do `anon` (T6).
- **Limitações:** sem acesso ao projeto Supabase real nem ao site publicado (bloqueio de rede do ambiente de análise).

## Histórico anterior (do git)

- `1d2d9f1` Botão no site para carregar as questões oficiais
- `065e922` Extrator: editais de Diário Oficial (versalete), cargos sem a palavra CARGO
- `1e91b4f` Extrator lê só o conteúdo programático, escolhe o cargo, botão de excluir edital
- `5f5ea59` Site de estudos com login no Supabase
- `9bbfa3a` Initial commit
