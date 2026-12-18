# 14 — Status de implementação (memória do projeto)

**Última atualização:** 18/12/2026 · **Fase atual:** 0 concluída, aguardando autorização para a Fase 1.

## Contexto técnico em uma página

- App: `index.html` único (JS puro, sem build), GitHub Pages, repositório **público** `atnee/cp`.
- Backend: Supabase `wdrmgxennmrtgjbldznz` (chave `anon` no front; nunca usar `service_role` no cliente). Acesso por `fetch` direto (`sbRest`, `sbAuth`).
- Tabelas: `questoes` (611 oficiais: 338 ME FGV, 273 CE Cebraspe; 344 Direito, 267 Eng. Elétrica; 225 só com imagem), `imagens` (96, base64), `respostas` (última tentativa), `estado_usuario` (jsonb com editais e perfil).
- Admin implícito: 1ª conta do `auth.users` (`carregar_oficiais`).
- Testes: só `supabase/tests/fase0_auditoria_rls.sql` (manual, Postgres local).
- Limitação do ambiente de desenvolvimento por IA: não alcança `*.supabase.co` nem `atnee.github.io`; mudanças no banco real são aplicadas pelo dono.

## Maturidade (ver 00, seção 6)

Média ~15%. Maiores: Autenticação 46%, Sincronização 40%, Questões do usuário 36%. Zerados: cadernos, simulados, comunidade, IA, billing, admin, landing, LGPD, testes/CI, monitoramento.

## Bloqueios P0 abertos

D-01/S-05 repo público com dados · D-02/S-01 gabaritos legíveis · D-03 sem papéis/planos/pagamentos · D-04 licenças · D-05 LGPD · D-06 sem testes/CI/ambientes.

## Decisões tomadas

- 18/12/2026: durante a fase de testes a plataforma fica gratuita e o Supabase continua no plano Free (sem backup automático; projeto pausa após 1 semana sem uso). Mitigação: `pg_dump` manual semanal. Plano Pro só antes de cobrar (item B-111). ADRs em 01 seguem como “Proposta”.

## Decisões pendentes do dono

1. Autorizar tornar o repositório privado (e decidir se limpa o histórico com os dados).
2. Fornecer dump do esquema real do Supabase.
3. Aprovar a Fase 1 (escopo em 04) e o provedor de pagamento recomendado (Asaas).
4. Criar projeto Supabase de homologação.
5. Contratar validação jurídica sobre conteúdo.

## Próxima etapa recomendada

Fase 1, etapa 1.1 + 1.2 (fundamentos de engenharia e segurança imediata), em PRs pequenos. Ver proposta no fim de `04_ROADMAP.md` e na mensagem de entrega.
