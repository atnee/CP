# 14 — Status de implementação (memória do projeto)

**Última atualização:** 23/12/2026 · **Fase atual:** Sprint 8 (migrações até 0022 aplicadas pelo dono; 0023 a 0027 entregues para colar no SQL Editor).

## Contexto técnico em uma página

- App: `index.html` único (JS puro, sem build), GitHub Pages, repositório **público** `atnee/cp`.
- Backend: Supabase `wdrmgxennmrtgjbldznz` (chave `anon` no front; nunca usar `service_role` no cliente). Acesso por `fetch` direto (`sbRest`, `sbAuth`).
- Tabelas: `questoes` (611 oficiais: 338 ME FGV, 273 CE Cebraspe; 344 Direito, 267 Eng. Elétrica; 225 só com imagem), `imagens` (96, base64), `respostas` (última tentativa), `estado_usuario` (jsonb com editais e perfil).
- Interface: marca Gabariva (`assets/marca.js`), variáveis e componentes em `assets/gabariva.css`; ver 06.
- Admin: `perfis.papel = admin` (a 1ª conta virou admin no backfill da 0002).
- Sprint 2: questões oficiais só por RPC (`buscar_questoes`); `favoritos`, `anotacoes`, `denuncias`, `logs_auditoria`, `exclusoes_conta`; RPCs `exportar_meus_dados`, `excluir_minha_conta`, `aceitar_termos`. Versão dos termos: `TERMOS_VERSAO` em index.html = `#versao` em termos/privacidade.
- Sprint 3: `admin.html` (painel separado, RPCs `admin_*` com checagem de papel); planos em `planos`/`assinaturas`/`configuracoes` (`cobranca_ativa` false = beta ilimitado); `plano_atual()`; cota em `responder()`.
- Sprint 4: aba Planos no admin; `revisoes` (FSRS-5, gatilho em `tentativas`), abas "Revisão" e "Desempenho" (`meu_desempenho`).
- Sprint 5: `cadernos`/`caderno_questoes` (0013, aba Cadernos, link público `#caderno=`), `regras_banca`/`simulados`/`simulado_questoes` (0014, aba Simulados, prazo no servidor), `exportar_meus_dados` com cadernos e simulados (0015); landing `inicio.html` e onboarding "Primeiros passos" (perfil ganha meta diária e área).
- Sprint 6: `pedidos_assinatura`/`pagamentos`/`eventos_pagamento` e Edge Functions `asaas-checkout`/`asaas-webhook` (0016, desligado e em sandbox, ver 15); bucket `figuras` e `imagens.caminho` (0017); `disciplinas`/`assuntos`/`bancas`/`orgaos` com ids em `questoes` mantidos por gatilho (0018; os textos continuam valendo para os filtros).
- Sprint 7: aba Questões no admin, `questoes_edicao` e fluxo rascunho → em_revisao → ativa (0019); `simulados.grupo_id`, `refazer_simulado`, `relatorio_simulado` (0020); `reconciliacoes*` e Edge Function `asaas-reconciliar` (0021, desligada); assuntos das 611 oficiais (0022, gerada de `dados/assuntos.json` por `supabase/scripts/gerar_assuntos.py`).
- Sprint 8: correções das oficiais (0023, `aplicar_correcoes_oficiais()`), leitura de figura por `figura_visivel()` e `admin_nova_figura` (0024), `admin_assinaturas` (0025), `erros_app`/`registrar_erro` e `assets/erros.js` (0026), `meu_desempenho_edital` (0027; `meu_desempenho` virou casca de `desempenho_calcular`).
- Rodar de novo uma migração antiga pode recriar versões velhas de funções: depois da 0002, 0003, 0005, 0008 ou 0009, rodar a 0019; depois da 0014, a 0018 e a 0020; depois de `01_estrutura.sql` ou da 0017, a 0024; depois da 0012, a 0027; depois da 0006 ou da 0009, a 0028.
- Revisão de segurança (24/12/2026): 0028 (`consumir_cota` com teto diário, tamanhos por conta, tabelas novas nascem sem grant). Toda migração precisa de `grant`/`revoke` explícitos; o teste 27 confere.
- Testes: `supabase/tests/run.sh` (banco, Postgres local/CI) e `tests/e2e/*.test.mjs` (infra comum em `_infra.mjs`) (Playwright com Supabase simulado). CI em `.github/workflows/ci.yml`.
- Migrações: base = `supabase/01_estrutura.sql` (até haver dump do banco real); novas em `supabase/migrations/` (aplicar no SQL Editor, em ordem).
- Papéis: `perfis.papel` (admin, editor, professor, moderador, suporte, estudante). Correção de respostas: RPC `responder()`; histórico em `tentativas`.
- Limitação do ambiente de desenvolvimento por IA: não alcança `*.supabase.co` nem `atnee.github.io`; mudanças no banco real são aplicadas pelo dono.

## Maturidade (ver 00, seção 6)

Média ~15%. Maiores: Autenticação 46%, Sincronização 40%, Questões do usuário 36%. Zerados na Fase 0: cadernos, simulados, comunidade, IA, billing, admin, landing, LGPD, testes/CI, monitoramento. Já entregues desde então: testes/CI, LGPD (sem revisão jurídica), admin v1, cadernos, simulados v1, landing v1.

## Bloqueios P0 abertos

D-01/S-05 repo público com dados · D-02/S-01 gabaritos legíveis (resolvido no código do Sprint 2; vale após aplicar a 0004) · D-03 planos/pagamentos (papéis já feitos) · D-04 validação jurídica das licenças · D-05 LGPD (exportar/excluir prontos; falta revisão jurídica dos textos) · D-06 falta ambiente de homologação (testes e CI feitos).

## Decisões tomadas

- 18/12/2026: dono aprovou a Fase 1 (Sprint 1).
- Testes de banco em SQL puro com asserções (sem pgTAP) para rodar em qualquer Postgres e no CI sem dependências.
- pdf.js 3.11.174 servido em `vendor/` (licença Apache-2.0) em vez de CDN.
- 18/12/2026: dono autorizou seguir sprints sem aval a cada etapa e quer participação mínima; pedidos a ele são agrupados (SQL a colar, decisões irreversíveis).
- 18/12/2026: durante a fase de testes a plataforma fica gratuita e o Supabase continua no plano Free (sem backup automático; projeto pausa após 1 semana sem uso). Mitigação: `pg_dump` manual semanal. Plano Pro só antes de cobrar (item B-111). ADRs em 01 seguem como “Proposta”.

## Decisões pendentes do dono

1. Repositório privado: no plano grátis do GitHub isso tira o site do ar. Antes, mudar a hospedagem ou assinar o GitHub Pro (e decidir se limpa o histórico com os dados).
2. Fornecer dump do esquema real do Supabase.
3. Colar no SQL Editor `/mnt/project-files/sprint8/sprint8_migracoes_0023_a_0027.sql` (0001–0022 já aplicadas).
4. Carregar `/mnt/project-files/banco-questoes/banco-questoes-oficiais.json` no painel, em Questões > Importar > "Carregar banco pronto" (depois do site publicado).
4. Criar conta no sandbox do Asaas e seguir `docs/15_PAGAMENTOS_ASAAS.md` (quando quiser testar pagamento); definir preços.
4. Criar projeto Supabase de homologação.
5. Contratar validação jurídica sobre conteúdo.

## Próxima etapa recomendada

O produto está pronto para a fase de testes. Antes de cobrar (depende do dono): repo privado, Supabase Pro, preços, revisão jurídica e teste do Asaas em sandbox. Do lado técnico, o próximo sprint pode ser o ranking e a comunidade ou a IA (B-200), conforme a prioridade do dono.
