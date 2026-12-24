# 05 — Backlog priorizado

Legenda — Prioridade: P0 crítico · P1 alta · P2 média · P3 futura. Impacto comercial: A alto · M médio · B baixo. Complexidade: PP (≤0,5 PD) · P (1–2) · M (3–5) · G (6–10) · GG (>10). Status: `todo` · `doing` · `done` · `blocked`.

## Fase 1 — Consolidação

| ID | Funcionalidade | Descrição | Prior. | Impacto | Compl. | Depende de | Critérios de aceitação | Status |
|---|---|---|---|---|---|---|---|---|
| B-001 | Repo privado e dados fora do git | Tornar `atnee/cp` privado; mover `dados/questoes.json` e `supabase/02–06` para armazenamento privado | P0 | A | PP | Autorização do dono | Repo privado; nenhum gabarito acessível sem login; README atualizado | blocked (dono) |
| B-002 | Migrações versionadas | Supabase CLI; `0001_base.sql` gerado do banco real | P0 | M | P | Dump do banco real | `supabase db reset` local recria o esquema igual ao de produção | todo |
| B-003 | Ambiente de homologação | Segundo projeto Supabase + deploy de preview | P0 | M | P | B-002 | Deploy de cada PR em homologação | todo |
| B-004 | CI | GitHub Actions: lint, testes unitários, pgTAP, E2E | P0 | M | P | B-002 | PR bloqueado se algum teste falhar | doing (CI no PR; falta deploy de preview) |
| B-005 | E2E de regressão | Playwright cobrindo login, filtros, responder, importar, editais, sync | P0 | M | M | B-003 | Suíte verde contra homologação | done (5 testes, Supabase simulado) |
| B-006 | Testes de RLS | Transformar `supabase/tests/fase0_auditoria_rls.sql` em pgTAP com expectativas | P0 | A | P | B-002 | T1–T5 passam a falhar → corrigidos → verdes | done (sem pgTAP: SQL com asserções, roda em qualquer Postgres) |
| B-010 | Papéis | `perfis.papel` + `tem_papel()`; fim da regra “1ª conta” | P0 | A | P | B-002 | Só `admin` carrega oficiais; teste pgTAP | done (migração 0002, falta aplicar) |
| B-011 | Corrigir sequestro de IDs (S-03) | Restrição de `id` para questões de usuário; upsert oficial seguro | P1 | M | PP | — | T4 não reproduz | done (migração 0002, falta aplicar) |
| B-012 | Limites de armazenamento | `check` em `estado_usuario`; cota de questões próprias | P1 | M | PP | — | T5 rejeitado | done (migração 0002, falta aplicar) |
| B-013 | Higiene de front-end | Remover Tailwind CDN; empacotar pdf.js; CSP | P1 | M | P | B-050 ou isolado | Nenhum script de terceiro sem SRI; Lighthouse sem regressão | done |
| B-014 | Auth endurecida | Senha ≥10 + vazadas, CAPTCHA, MFA staff | P1 | A | P | B-010 | Cadastro exige CAPTCHA; admin sem MFA não acessa painel | todo |
| B-020 | Taxonomia normalizada | Tabelas de referência e árvore de assuntos; migrar 611 questões | P1 | A | M | B-002 | Todas as questões com `disciplina_id`; filtros por FK | done (Sprint 6, migração 0018; assuntos das 611 na 0022, Sprint 7) |
| B-021 | Situação, origem e licença | Colunas novas com padrões | P0 | A | PP | B-002 | Toda questão tem `origem` e `licenca`; publicação exige licença ≠ `a_validar` | done (colunas; validação das licenças pendente) |
| B-022 | Imagens no Storage | Migrar `imagens` → bucket privado com URL assinada ou CDN | P1 | M | P | B-002 | Payload inicial da tela de questões < 200 KB | done (Sprint 6, migração 0017; dono envia as figuras pelo painel; apagar `imagens.dados` depende de aval) |
| B-030 | RPC de busca | `buscar_questoes(filtros, cursor, limite)` sem gabarito, FTS português | P0 | A | M | B-020 | p95 < 300 ms com 100 mil questões sintéticas em homologação | done (Sprint 2; p95 não medido sem banco real) |
| B-031 | RPC responder + tentativas | Correção no servidor, tempo, histórico | P0 | A | P | B-002 | T2 não reproduz; cada tentativa registrada | done (migração 0002 + app, falta aplicar) |
| B-032 | App usa RPCs | Substituir `loadBank` e sync de respostas | P0 | A | M | B-030, B-031 | E2E verde; sem download do banco inteiro | done (Sprint 2) |
| B-033 | Revogar select direto | Conteúdo oficial só por RPC | P0 | A | PP | B-032 | T1 não reproduz | done (Sprint 2) |
| B-040 | Favoritos | Marcar/desmarcar, filtro | P1 | M | P | B-030 | Persiste entre dispositivos | done (Sprint 2; filtro "Só favoritas" no Sprint 3) |
| B-041 | Anotações por questão | Texto privado por questão | P1 | M | P | B-030 | Persiste; RLS testada | done (Sprint 2) |
| B-042 | Tempo por questão | Cronômetro discreto, gravado na tentativa | P1 | M | PP | B-031 | `tempo_ms` gravado | done (Sprint 2) |
| B-043 | Atalhos de teclado | A–E, C/E, Enter, ←/→, F (favorito) | P2 | M | PP | — | Documentados e com teste E2E | done (Sprint 2) |
| B-044 | Fonte e modo foco | Ajuste de tamanho; ocultar navegação | P2 | M | PP | — | Preferência salva | done (Sprint 2) |
| B-045 | Denúncia de erro | Formulário → fila de moderação | P1 | M | P | B-010 | Admin vê denúncias | done (Sprint 3: fila de moderação no admin.html) |
| B-050 | Modularização (Vite) | Separar CSS/JS em módulos sem mudar comportamento | P1 | M | M | B-005 | E2E idêntico antes/depois | todo |

## Fase 2 — MVP comercial

| ID | Funcionalidade | Descrição | Prior. | Impacto | Compl. | Depende de | Critérios de aceitação | Status |
|---|---|---|---|---|---|---|---|---|
| B-060 | Planos configuráveis | `planos.limites jsonb` editável pelo admin | P0 | A | P | B-010 | Mudar limite no admin altera comportamento sem deploy | done (Sprint 4: tela "Planos e cobrança" no admin.html) |
| B-061 | Cotas no servidor | `plano_atual()`, contagem diária de questões, bloqueio de recursos | P0 | A | M | B-060, B-031 | Usuário Free bloqueado no limite mesmo chamando a API direto | doing (cota diária de questões em responder(); demais limites só armazenados) |
| B-062 | Checkout e assinatura | Provedor escolhido (07) | P0 | A | M | B-060 | Pagamento em sandbox ativa plano | doing (Sprint 6: código pronto e desligado; falta rodar no sandbox real) |
| B-063 | Webhook idempotente | Edge Function com verificação de assinatura | P0 | A | M | B-062 | Evento duplicado não duplica efeito; teste automatizado | done (Sprint 6, migração 0016; falta validar com avisos reais) |
| B-064 | Ciclo de vida da assinatura | Falha de pagamento, carência, cancelamento, upgrade/downgrade, reembolso | P0 | A | M | B-063 | Cenários cobertos por testes | doing (Sprint 6: carência, cancelamento, estorno e contestação; reconciliação no Sprint 7, migração 0021; faltam pró-rata e e-mails) |
| B-070 | Caderno de erros | Lista priorizada, motivo do erro, recorrentes × pontuais | P1 | A | M | B-031 | Erro vira item automaticamente | done (Sprint 4: caderno de erros com motivo, recorrentes, resumo por matéria) |
| B-071 | Revisão espaçada por questão | FSRS (ver 08) com fila diária | P1 | A | M | B-031 | Fila do dia gerada; parâmetros padrão documentados | done (Sprint 4: FSRS-5 com parâmetros padrão; sem otimização por usuário) |
| B-080 | Dashboard v1 | Indicadores de 09 com 1ª tentativa × repetidas | P1 | A | M | B-031 | Números conferem com consulta SQL de referência | done (Sprint 4: meu_desempenho, 1ª tentativa × repetidas, Wilson 95%) |
| B-090 | Admin: questões | CRUD, revisão, publicação, importação CSV/JSON com staging | P0 | A | G | B-020, B-010 | Questão só publica após revisão | done (Sprint 7, migração 0019; envio de figura nova no Sprint 8, 0024) |
| B-091 | Admin: usuários e assinaturas | Busca, detalhes, ações de suporte | P0 | A | M | B-063 | Ações registradas em auditoria | done (Sprint 8, migração 0025: aba Assinaturas) |
| B-092 | Logs de auditoria | Trigger em tabelas administrativas | P1 | M | P | B-010 | Toda alteração admin rastreável | doing (logs_auditoria em todas as ações do admin; falta trigger genérico) |
| B-100 | Landing page | Proposta de valor, planos, FAQ, SEO | P0 | A | M | B-060 | Lighthouse ≥ 90 em todas as categorias | doing (Sprint 5: inicio.html, robots.txt, sitemap.xml e onboarding de primeiros passos; falta medir Lighthouse no site publicado e preços reais) |
| B-101 | Termos, privacidade, cookies | Textos revisados por advogado | P0 | A | P | Jurídico | Aceite versionado no cadastro | doing (rascunhos e aceite versionado; falta revisão jurídica) |
| B-102 | Exclusão e exportação de conta | RPC + Edge Function | P0 | A | P | B-010 | Exclusão remove dados pessoais e cancela assinatura | done (Sprint 2; RPC, sem Edge Function; Sprint 5: exportação inclui cadernos e simulados, migração 0015) |
| B-110 | Monitoramento de erros | Registro próprio no banco e aba Erros no painel (sem Sentry); Edge Functions ficam nos logs do Supabase | P1 | M | PP | — | Erro de teste aparece no painel | done para o site (Sprint 8, migração 0026) |
| B-111 | Backups testados | Plano Pro + dump externo + restauração mensal | P0 | A | P | — | Restauração documentada e cronometrada | todo |
| B-112 | E-mail transacional | SMTP próprio (domínio) | P1 | M | PP | Domínio | E-mails não caem em spam (SPF/DKIM/DMARC) | todo |
| B-113 | Banco com mais de 10 mil questões | Carga pelo painel e filtros paginados | P0 | A | M | B-090 | Questões aparecem e filtram no site | doing (código e arquivo prontos; falta publicar e carregar) |

## Fases 3–5 (resumo; detalhar ao iniciar a fase)

| ID | Funcionalidade | Prior. | Impacto | Compl. | Depende de |
|---|---|---|---|---|---|
| B-120 | Cadernos personalizados (filtros, manuais, auto-inclusão, duplicar, público/privado, reinício sem perder histórico) — **done (Sprint 5, migração 0013)** | P1 | A | G | B-030 |
| B-130 | Simulados (regras por banca, penalização, pesos, cronômetro, retomada, relatório, ranking opcional) — **doing (Sprint 5, migração 0014: v1 sem ranking)** | P1 | A | GG | B-031 |
| B-140 | Estatísticas da comunidade e distribuição de respostas | P2 | M | M | B-031 |
| B-150 | Plano de estudos gerado e replanejamento | P1 | A | G | B-180, B-080 |
| B-160 | Comentários (professor/comunidade), votos, moderação, bloqueio | P2 | M | G | B-010 |
| B-170 | Metas, sequência, conquistas moderadas, notificações | P3 | M | M | B-080 |
| B-180 | Normalizar editais do `jsonb` | P2 | M | M | B-002 |
| B-200 | Gateway de IA (cotas, custos, cache, fallback) | P1 | A | G | B-061 |
| B-210 | Tutor contextual | P1 | A | M | B-200 |
| B-220 | Comentários por IA com revisão humana | P1 | A | M | B-200, B-090 |
| B-230 | Análise de editais com IA e trechos de origem | P2 | A | M | B-200, B-180 |
| B-240 | Recomendação da próxima questão (heurística) | P2 | M | M | B-071 |
| B-250 | Geração de questões com validação | P2 | M | G | B-200, B-090 |
| B-300 | TRI/Rasch e qualidade de itens | P3 | M | G | Volume de dados |
| B-310 | Planos institucionais | P3 | M | G | B-060 |
