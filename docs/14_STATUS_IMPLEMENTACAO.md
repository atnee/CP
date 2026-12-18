# 14 — Status de implementação (memória do projeto)

**Última atualização:** 18/12/2026 · **Fase atual:** Sprint 4 (migrações até 0006 aplicadas; 0007–0009 entregues ao dono; 0010–0012 no PR do Sprint 4).

## Contexto técnico em uma página

- App: `index.html` único (JS puro, sem build), GitHub Pages, repositório **público** `atnee/cp`.
- Backend: Supabase `wdrmgxennmrtgjbldznz` (chave `anon` no front; nunca usar `service_role` no cliente). Acesso por `fetch` direto (`sbRest`, `sbAuth`).
- Tabelas: `questoes` (611 oficiais: 338 ME FGV, 273 CE Cebraspe; 344 Direito, 267 Eng. Elétrica; 225 só com imagem), `imagens` (96, base64), `respostas` (última tentativa), `estado_usuario` (jsonb com editais e perfil).
- Admin: `perfis.papel = admin` (a 1ª conta virou admin no backfill da 0002).
- Sprint 2: questões oficiais só por RPC (`buscar_questoes`); `favoritos`, `anotacoes`, `denuncias`, `logs_auditoria`, `exclusoes_conta`; RPCs `exportar_meus_dados`, `excluir_minha_conta`, `aceitar_termos`. Versão dos termos: `TERMOS_VERSAO` em index.html = `#versao` em termos/privacidade.
- Sprint 3: `admin.html` (painel separado, RPCs `admin_*` com checagem de papel); planos em `planos`/`assinaturas`/`configuracoes` (`cobranca_ativa` false = beta ilimitado); `plano_atual()`; cota em `responder()`.
- Sprint 4: aba Planos no admin; `revisoes` (FSRS-5, gatilho em `tentativas`), abas "Revisão" e "Desempenho" (`meu_desempenho`).
- Testes: `supabase/tests/run.sh` (banco, Postgres local/CI) e `tests/e2e/*.test.mjs` (infra comum em `_infra.mjs`) (Playwright com Supabase simulado). CI em `.github/workflows/ci.yml`.
- Migrações: base = `supabase/01_estrutura.sql` (até haver dump do banco real); novas em `supabase/migrations/` (aplicar no SQL Editor, em ordem).
- Papéis: `perfis.papel` (admin, editor, professor, moderador, suporte, estudante). Correção de respostas: RPC `responder()`; histórico em `tentativas`.
- Limitação do ambiente de desenvolvimento por IA: não alcança `*.supabase.co` nem `atnee.github.io`; mudanças no banco real são aplicadas pelo dono.

## Maturidade (ver 00, seção 6)

Média ~15%. Maiores: Autenticação 46%, Sincronização 40%, Questões do usuário 36%. Zerados: cadernos, simulados, comunidade, IA, billing, admin, landing, LGPD, testes/CI, monitoramento.

## Bloqueios P0 abertos

D-01/S-05 repo público com dados · D-02/S-01 gabaritos legíveis (resolvido no código do Sprint 2; vale após aplicar a 0004) · D-03 planos/pagamentos (papéis já feitos) · D-04 validação jurídica das licenças · D-05 LGPD (exportar/excluir prontos; falta revisão jurídica dos textos) · D-06 falta ambiente de homologação (testes e CI feitos).

## Decisões tomadas

- 18/12/2026: dono aprovou a Fase 1 (Sprint 1).
- Testes de banco em SQL puro com asserções (sem pgTAP) para rodar em qualquer Postgres e no CI sem dependências.
- pdf.js 3.11.174 servido em `vendor/` (licença Apache-2.0) em vez de CDN.
- 18/12/2026: dono autorizou seguir sprints sem aval a cada etapa e quer participação mínima; pedidos a ele são agrupados (SQL a colar, decisões irreversíveis).
- 18/12/2026: durante a fase de testes a plataforma fica gratuita e o Supabase continua no plano Free (sem backup automático; projeto pausa após 1 semana sem uso). Mitigação: `pg_dump` manual semanal. Plano Pro só antes de cobrar (item B-111). ADRs em 01 seguem como “Proposta”.

## Decisões pendentes do dono

1. Autorizar tornar o repositório privado (e decidir se limpa o histórico com os dados).
2. Fornecer dump do esquema real do Supabase.
3. Rodar as migrações 0003–0006 no SQL Editor depois que o site do Sprint 2 estiver publicado.
4. Aprovar o provedor de pagamento recomendado (Asaas).
4. Criar projeto Supabase de homologação.
5. Contratar validação jurídica sobre conteúdo.

## Próxima etapa recomendada

Sprint 5: cadernos personalizados (filtros salvos, públicos/privados), simulados v1 (regras de banca, cronômetro, correção), landing page e onboarding. Pagamento (Asaas) depende da conta do dono. Imagens no Storage e taxonomia normalizada continuam no backlog.
