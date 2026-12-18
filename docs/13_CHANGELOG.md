# 13 — Changelog

Formato: data · fase · o que mudou · arquivos · migrações · testes.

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
