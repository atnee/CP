# 04 — Roadmap

Estimativas em pessoa-dia (PD) de um desenvolvedor sênior full-stack; ±30%. Não incluem produção de conteúdo nem validação jurídica.

## Reavaliação da ordem proposta no briefing

A auditoria mostrou que **segurança de conteúdo e modelo de dados** bloqueiam tudo (cobrança, estatísticas, simulados, IA). Por isso:

- A Fase 1 passa a começar por **infraestrutura de engenharia** (repo privado, migrações, homologação, CI, testes de RLS), porque sem isso cada mudança em produção é arriscada.
- **Histórico de tentativas e correção no servidor** sobem para a Fase 1: dashboard, caderno de erros, revisão espaçada e simulados dependem disso.
- **Caderno de erros e revisão espaçada por questão** sobem da Fase 3 para o MVP comercial (Fase 2), porque são o principal argumento do Premium e reaproveitam o Jardim existente.
- **Simulados avançados, plano de estudos gerado e gamificação** continuam na Fase 3.
- **IA** só depois de gateway de custos e cotas (Fase 4), exceto um piloto interno de comentários gerados com revisão humana (ajuda a produzir conteúdo).

## Fase 0 — Diagnóstico ✅ (este conjunto de documentos)

## Fase 1 — Consolidação (≈ 28–36 PD)

| Etapa | Itens do backlog | PD |
|---|---|---|
| 1.1 Fundamentos de engenharia | B-001 repo privado e dados fora do git · B-002 Supabase CLI + migração base · B-003 projeto de homologação · B-004 CI (lint, testes, pgTAP) · B-005 E2E de regressão do app atual | 6–8 |
| 1.2 Segurança imediata | B-010 papéis (`perfis`) · B-011 correção S-03 · B-012 limites de tamanho · B-013 remover Tailwind CDN, empacotar pdf.js, CSP · B-014 Auth endurecida (senha, CAPTCHA, MFA staff) | 4–5 |
| 1.3 Modelo de questões | B-020 taxonomia normalizada (bancas, órgãos, disciplinas, assuntos) com migração das 611 · B-021 colunas de situação, origem, licença · B-022 imagens no Storage | 5–7 |
| 1.4 Servir conteúdo pelo servidor | B-030 RPC `buscar_questoes` (filtros combinados, keyset, FTS) · B-031 RPC `responder` + `tentativas` · B-032 app passa a usar as RPCs · B-033 revogar `select` direto | 6–8 |
| 1.5 Resolução de questões v2 | B-040 favoritos · B-041 anotações por questão · B-042 tempo por questão · B-043 atalhos de teclado · B-044 ajuste de fonte e modo foco · B-045 denúncia de erro | 4–5 |
| 1.6 Modularização do front | B-050 Vite + módulos (sem mudar comportamento) | 3–4 |

Critério de saída: testes de RLS verdes; nenhum gabarito legível por `select`; E2E de regressão verde; app funcionando em homologação.

## Fase 2 — MVP comercial (≈ 28–38 PD)

| Etapa | Itens | PD |
|---|---|---|
| 2.1 Planos e cotas | B-060 tabelas `planos/assinaturas` · B-061 função `plano_atual()` e cotas no servidor | 3–4 |
| 2.2 Pagamentos (1 provedor) | B-062 checkout + assinatura recorrente · B-063 webhook idempotente · B-064 inadimplência, cancelamento, upgrade/downgrade | 6–8 |
| 2.3 Caderno de erros + revisão por questão (FSRS) | B-070, B-071 | 4–5 |
| 2.4 Dashboard v1 | B-080 (1ª tentativa × repetidas, por disciplina/assunto/banca, sequência) | 3–4 |
| 2.5 Admin v1 | B-090 questões (CRUD, revisão, publicação) · B-091 usuários/assinaturas (leitura + ações básicas) · B-092 logs de auditoria | 5–7 |
| 2.6 Landing, legais e LGPD | B-100 landing · B-101 termos/privacidade/cookies · B-102 exclusão e exportação de conta | 4–5 |
| 2.7 Operação | B-110 Sentry · B-111 backups testados · B-112 e-mail transacional próprio | 2–3 |

Critério de saída: checklist de lançamento (11) cumprido; teste de carga básico; parecer jurídico sobre conteúdo.

## Fase 3 — Diferenciação educacional (≈ 30–40 PD)

Cadernos personalizados (B-120), simulados com regras de banca e penalização (B-130), estatísticas da comunidade e distribuição de respostas (B-140), plano de estudos gerado a partir do edital (B-150), comentários de professores e comunidade com moderação (B-160), metas, sequência e conquistas moderadas (B-170), normalização dos editais (B-180).

## Fase 4 — IA (≈ 25–35 PD)

Gateway de IA com cotas, custos e cache (B-200, pré-requisito), tutor contextual (B-210), comentários automáticos com fontes e revisão humana (B-220), análise de editais com trechos de origem (B-230), recomendação heurística da próxima questão (B-240), geração de questões inéditas com fluxo de validação (B-250).

## Fase 5 — Expansão (sob demanda validada)

TRI/Rasch e análise de qualidade das questões (quando houver ≥ 200–500 respostas por item), testes adaptativos, planos institucionais, réplicas de leitura, otimizações de custo.

## Linha do tempo indicativa (1 dev em tempo integral)

| Mês | Entrega |
|---|---|
| 1–2 | Fase 1 |
| 3–4 | Fase 2 → lançamento beta pago (nicho) |
| 5–6 | Fase 3 |
| 7–8 | Fase 4 |

## Proposta de implementação da próxima etapa (aguardando autorização)

**Fase 1, Sprint 1 — Fundamentos e segurança imediata (≈ 10–13 PD), em PRs pequenos:**

1. **PR 1 — Testes de RLS como suíte** (B-006): converter `supabase/tests/fase0_auditoria_rls.sql` em pgTAP com expectativas; CI rodando em Postgres local (B-004 parcial). Os testes T1, T2, T4 e T5 começam falhando de propósito.
2. **PR 2 — Migração `0002_seguranca.sql`** (B-010, B-011, B-012, B-021): `perfis` + papéis; fim da regra “1ª conta”; proteção de IDs; limite de `estado_usuario`; colunas `origem/licenca/situacao`. Só aditiva, sem apagar dados. Aplicada primeiro em homologação. T4 e T5 passam.
3. **PR 3 — `tentativas` + RPC `responder()`** (B-031) e ajuste do app para usá-la, mantendo compatibilidade com `respostas`. T2 passa.
4. **PR 4 — Higiene do front** (B-013): remover Tailwind CDN, fixar pdf.js com SRI (ou empacotar), corrigir contraste UX-01, remover menção a concorrente do importador.
5. **PR 5 — E2E de regressão** (B-005) com Playwright e mock do Supabase.

Depois disso: RPC de busca paginada + revogação do `select` direto (B-030/B-032/B-033), que fecha T1.

**Ações necessárias do dono antes/durante o Sprint 1:**
- Autorizar tornar o repositório privado (B-001).
- Rodar `supabase db dump --schema-only` (ou copiar o esquema pelo SQL Editor) para confirmar que produção = `01_estrutura.sql`.
- Criar um projeto Supabase de homologação.
- Aplicar no Supabase as migrações aprovadas (este ambiente de desenvolvimento não alcança o Supabase).
