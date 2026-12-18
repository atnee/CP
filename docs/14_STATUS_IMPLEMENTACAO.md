# 14 — Status de implementação (memória do projeto)

**Última atualização:** 18/12/2026 · **Fase atual:** Fase 1, Sprint 1 entregue no PR #1 (aguardando mesclagem e aplicação da migração 0002).

## Contexto técnico em uma página

- App: `index.html` único (JS puro, sem build), GitHub Pages, repositório **público** `atnee/cp`.
- Backend: Supabase `wdrmgxennmrtgjbldznz` (chave `anon` no front; nunca usar `service_role` no cliente). Acesso por `fetch` direto (`sbRest`, `sbAuth`).
- Tabelas: `questoes` (611 oficiais: 338 ME FGV, 273 CE Cebraspe; 344 Direito, 267 Eng. Elétrica; 225 só com imagem), `imagens` (96, base64), `respostas` (última tentativa), `estado_usuario` (jsonb com editais e perfil).
- Admin implícito: 1ª conta do `auth.users` (`carregar_oficiais`).
- Testes: `supabase/tests/run.sh` (banco, Postgres local/CI) e `tests/e2e/app.test.mjs` (Playwright com Supabase simulado). CI em `.github/workflows/ci.yml`.
- Migrações: base = `supabase/01_estrutura.sql` (até haver dump do banco real); novas em `supabase/migrations/` (aplicar no SQL Editor, em ordem).
- Papéis: `perfis.papel` (admin, editor, professor, moderador, suporte, estudante). Correção de respostas: RPC `responder()`; histórico em `tentativas`.
- Limitação do ambiente de desenvolvimento por IA: não alcança `*.supabase.co` nem `atnee.github.io`; mudanças no banco real são aplicadas pelo dono.

## Maturidade (ver 00, seção 6)

Média ~15%. Maiores: Autenticação 46%, Sincronização 40%, Questões do usuário 36%. Zerados: cadernos, simulados, comunidade, IA, billing, admin, landing, LGPD, testes/CI, monitoramento.

## Bloqueios P0 abertos

D-01/S-05 repo público com dados · D-02/S-01 gabaritos legíveis (próximo: RPC de busca) · D-03 planos/pagamentos (papéis já feitos) · D-04 validação jurídica das licenças · D-05 LGPD · D-06 falta ambiente de homologação (testes e CI feitos).

## Decisões tomadas

- 18/12/2026: dono aprovou a Fase 1 (Sprint 1).
- Testes de banco em SQL puro com asserções (sem pgTAP) para rodar em qualquer Postgres e no CI sem dependências.
- pdf.js 3.11.174 servido em `vendor/` (licença Apache-2.0) em vez de CDN.
- 18/12/2026: durante a fase de testes a plataforma fica gratuita e o Supabase continua no plano Free (sem backup automático; projeto pausa após 1 semana sem uso). Mitigação: `pg_dump` manual semanal. Plano Pro só antes de cobrar (item B-111). ADRs em 01 seguem como “Proposta”.

## Decisões pendentes do dono

1. Autorizar tornar o repositório privado (e decidir se limpa o histórico com os dados).
2. Fornecer dump do esquema real do Supabase.
3. Mesclar o PR #1 e depois rodar a migração 0002 no SQL Editor.
4. Aprovar o provedor de pagamento recomendado (Asaas).
4. Criar projeto Supabase de homologação.
5. Contratar validação jurídica sobre conteúdo.

## Próxima etapa recomendada

Fase 1, Sprint 2: RPC `buscar_questoes` paginada sem gabarito + revogação do `select` direto (fecha S-01), imagens no Storage, taxonomia normalizada.
