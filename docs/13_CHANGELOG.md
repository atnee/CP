# 13 — Changelog

Formato: data · fase · o que mudou · arquivos · migrações · testes.

## 24/12/2026 — Revisão de segurança

- **O que mudou:** achados S-15 a S-20 de `03_AUDITORIA_SEGURANCA.md`. Site: link de login de outra conta pede confirmação, senha nova com 10 caracteres ou mais (senhas antigas continuam valendo), leitor de PDF com `isEvalSupported: false`. Banco: teto diário, tamanhos, log de aceite e permissões mínimas.
- **Arquivos:** `index.html`; migração `20261218000028_seguranca_limites.sql`; stub local com os grants padrão do Supabase; teste `27` do banco; E2E `conta`.
- **Migração:** 0028, em `/mnt/project-files/seguranca/seguranca_migracao_0028.sql`. Site e banco funcionam em qualquer ordem.
- **Testes:** banco 28/28 arquivos; E2E 174/174; funções 27/27.
- **Limitações:** não testado no Supabase real; o teto dificulta a cópia do banco, mas não impede quem criar muitas contas (precisa de CAPTCHA).

## 23/12/2026 — Banco ampliado para mais de 10 mil questões

- **O que foi implementado:** cartão "Carregar banco pronto" em Questões > Importar no painel (só administrador): confere o arquivo inteiro antes de enviar, manda em lotes de 60 por `carregar_oficiais`, mostra o andamento e pode ser repetido depois de uma falha. O site passa a ler `opcoes_filtros` em páginas de 1.000 linhas, porque o banco novo tem 3.291 combinações e o Supabase corta em 1.000.
- **Conteúdo (fora do repositório, que é público):** `/mnt/project-files/banco-questoes/banco-questoes-oficiais.json`, 18.440 questões de 464 provas (Cebraspe 2018 a 2025 e CNU 2024) com gabarito definitivo e link da prova. Scripts em `fontes/`, na mesma pasta.
- **Ficaram de fora:** questões com figura, fórmula ou texto de apoio ausente, anuladas, repetidas e as de lei revogada ou muito alterada que foi possível identificar. FGV e FCC não foram coletadas (termos de uso e robots.txt).
- **Correção na tela de login:** o foco ia para o e-mail com atraso e podia desviar a senha digitada para esse campo. Era a causa provável da falha intermitente do teste de cadastro.
- **Arquivos:** `index.html`, `admin.html`; E2E `admin_questoes` e `busca`. Sem migração.
- **Testes:** E2E 171/171. Carga de 19.051 questões em Postgres local com as migrações até a 0027. 400 questões do Cebraspe sorteadas conferiram com o PDF e o gabarito oficiais.
- **Limitações:** não testado no Supabase real; matéria atribuída por regras automáticas, com alguns erros; nenhuma questão nova tem assunto; a conferência por sorteio não incluiu o CNU; pode restar questão desatualizada por mudança de lei; uso comercial depende do parecer jurídico.

## 23/12/2026 — Sprint 8 (correção das questões, figuras, assinaturas, erros, desempenho por edital)

- **Questões:** as 611 oficiais foram comparadas com os PDFs das provas. 44 corrigidas pela 0023: enunciados cortados (`ceb-justia-2024-eng-115` a `120`), alternativa C de `fgv-tjmt-2024-dir-63`, hifens perdidos, símbolos trocados (Ω, π, µ, °), 9 matérias ou assuntos. `fgv-tjmt-2024-dir-52` foi anulada pela banca no gabarito definitivo e passa a `anulada`. Nenhum gabarito mudou: os suspeitos conferem com o oficial; `fgv-tjmt-2024-eng-62` e `69` ganharam comentário porque o cálculo não bate com o gabarito da banca. Só muda o que ainda tem o erro original: edição da equipe é mantida.
- **O que foi implementado:** envio de figura nova no cadastro de questões (PNG, JPEG, WebP; as grandes são reduzidas no navegador); figura só pode ser lida por quem pode ver uma questão que a usa; aba "Assinaturas" (resumo, filtros, abrir conta, encerrar concessão; suporte só consulta); aba "Erros" com os defeitos que acontecem no navegador, somados e sem identificar a pessoa (`assets/erros.js`); Desempenho com "Conta inteira" ou o edital ativo.
- **Arquivos:** `index.html`, `admin.html`, `privacidade.html`, `assets/erros.js`; migrações 0023–0027; testes `22`–`26` do banco; E2E `assinaturas_erros` e `desempenho`.
- **Migrações (depois do site publicado, em ordem):** 0023 a 0027. Juntas em `/mnt/project-files/sprint8/sprint8_migracoes_0023_a_0027.sql`.
- **Testes:** banco 27/27 arquivos ok; funções 27/27; E2E 169 testes (4 precisaram de ajuste no próprio teste e passaram depois).
- **Limitações:** nada testado no Supabase real; gabaritos da OAB não foram reconferidos; `dados/questoes.json` e os SQL 02 e 03 continuam com o texto antigo (em instalação nova, rodar `aplicar_assuntos_oficiais()` e `aplicar_correcoes_oficiais()` depois da carga); desempenho por edital depende do nome da disciplina coincidir com a matéria do banco, porque as respostas não guardam o edital; erros das Edge Functions não entram na aba Erros.

## 22/12/2026 — Redesign Gabariva

- **O que foi implementado:** marca Gabariva centralizada em `assets/marca.js`; variáveis semânticas e componentes em `assets/gabariva.css` (claro e escuro); menu lateral por tarefa, navegação inferior com "Mais" no celular, menu de perfil e tela de Configurações; "Meus editais" com exemplo sem gravação e importação com conferência antes de salvar; Início com a próxima ação; Questões, Disciplinas, Revisões, Cadernos, Desempenho e Simulados no mesmo sistema. Telas que dependem de edital não ficam mais esmaecidas: abrem e explicam o pré-requisito. Falha de sincronização mostra "Tentar novamente".
- **Preservado:** chaves de armazenamento, RPCs, RLS, esquema, autenticação, backup e regra de ativação do edital. Sem migração.
- **Arquivos:** `index.html`, `inicio.html`, `admin.html`, `termos.html`, `privacidade.html`, `assets/`; testes `gabariva`, `gabariva_visual` e ajustes nos que dependiam do menu antigo.
- **Testes:** E2E 160/160; funções 27/27; suíte do banco sem falhas. Visual em 360, 683 (1366 com zoom de 200%), 768, 1366 e 1920 px nos dois temas: sem rolagem lateral e contraste mínimo de 4,5:1.
- **Limitações:** desempenho é da conta inteira, porque `respostas` não guarda o edital; "Praticar" só aparece quando o nome da matéria ou do assunto do edital coincide com o do banco; não testado com leitor de tela nem no Supabase real.

## 22/12/2026 — Sprint 7 (questões no painel, assuntos, relatório de simulado, reconciliação)

- **O que foi implementado:** aba "Questões" no painel (listar, criar, editar, revisar, publicar, excluir rascunho, importar CSV/JSON com conferência; nada publica sem revisão; edição concorrente recusada; tudo na auditoria); 611 questões oficiais classificadas em 172 assuntos (`dados/assuntos.json`, lidas uma a uma por IA); "Refazer simulado" e relatório com comparação entre tentativas, por matéria e por assunto, evolução e impressão em PDF; conferência com o Asaas (Edge Function `asaas-reconciliar`, desligada, com botão no painel e agendamento opcional); menu do celular vira barra rolável (os botões de backup cobriam as últimas abas).
- **Segurança:** oficial em rascunho ou em revisão só é visível e respondível por quem já a respondeu (`responder`, `sincronizar_respostas_v2`, `denunciar`, favoritos e anotações aceitavam qualquer id).
- **Arquivos:** `index.html`, `admin.html`; migrações 0019–0022; `supabase/functions/asaas-reconciliar`; `supabase/scripts/gerar_assuntos.py` (a 0022 é gerada); testes `18`–`21` do banco, `reconciliacao` (unitário e E2E), E2E `admin_questoes`, `relatorio_simulado`, `menu_celular`.
- **Migrações (depois do site publicado, em ordem):** `20261218000019_admin_questoes.sql`, `20261218000020_relatorio_simulado.sql`, `20261218000021_reconciliacao.sql`, `20261218000022_assuntos_oficiais.sql`. Juntas em `/mnt/project-files/sprint7/sprint7_migracoes_0019_a_0022.sql`.
- **Revisão do PR:** refazer o mesmo simulado em duas abas não cria duas tentativas; o formulário de questões trava enquanto salva, para não perder o que for digitado.
- **Testes:** banco 22/22 arquivos ok; funções 27/27; E2E 144/144.
- **Limitações:** nada testado no Supabase, no Deno nem no Asaas reais; sem envio de figura nova pelo painel; a importação não define assuntos; mudar o gabarito não recalcula o histórico; `imagens` continua legível por qualquer conta logada, inclusive figura de questão fora do ar.
- **Questões para conferir com a prova original (nada foi corrigido):** texto: `ceb-justia-2024-eng-115` a `120` (enunciado cortado), `fgv-tjmt-2024-dir-63` (alternativa C dentro da B), `fgv-tjmt-2024-dir-52`, `fgv-oab46-2026-dir-37`; gabarito suspeito: `fgv-tjmt-2024-eng-69`, `62`, `47`, `55`, `ceb-justia-2024-dir-103`, `fgv-tjmt-2024-dir-58`; matéria duvidosa: `ceb-justia-2024-eng-61` e `64`, `ceb-fubunb-2025-eng-80`, `98`, `99` e `118` a `120`, `fgv-tjmt-2024-eng-61`, `fgv-tjmt-2024-dir-32`.

## 22/12/2026 — Sprint 6 (Asaas em sandbox, figuras no Storage, taxonomia)

- **O que foi implementado:** assinatura recorrente via Asaas com checkout, webhook idempotente, cancelamento, estorno e inadimplência, desligada e em sandbox (só administradores); figuras das questões em bucket privado com URL assinada e envio pelo painel; bancas, órgãos, matérias e assuntos normalizados, com renomear, mesclar e classificar questões no painel e filtro "Assunto" para o estudante.
- **Arquivos:** `index.html`, `admin.html`, `supabase/functions/`, `supabase/config.toml`; migrações 0016–0018; testes `14`–`17` do banco, `tests/unit/pagamentos`, E2E `pagamentos`, `storage`, `taxonomia`; CI (job `funcoes`); `docs/15_PAGAMENTOS_ASAAS.md`.
- **Migrações (depois do site publicado, em ordem):** `20261218000016_pagamentos.sql`, `20261218000017_storage_imagens.sql`, `20261218000018_taxonomia.sql`. Juntas em `/mnt/project-files/sprint6/sprint6_migracoes_0016_a_0018.sql`.
- **Testes:** banco 18/18 arquivos ok; funções 15/15; E2E 124/124. As 611 questões reais receberam matéria, banca e órgão em banco local.
- **Limitações:** nada foi testado no Supabase, no Deno nem no Asaas reais; sem reconciliação diária; nenhuma questão tem assunto ainda (classificação manual no painel); `imagens.dados` continua no banco.

## 21/12/2026 — Sprint 5 (cadernos, simulados v1, landing e onboarding)

- **O que foi implementado:** cadernos personalizados (filtros salvos com auto-inclusão, questões escolhidas à mão, duplicar, público por link `#caderno=<código>`, reiniciar ciclo sem perder histórico, progresso por matéria); simulados v1 (regras de banca com penalidade Cebraspe, sorteio proporcional por matéria/pesos, cronômetro com prazo no servidor, autosave, retomada, resultado bruto/líquido por matéria, cota `simulados_por_mes`); landing `inicio.html` com `robots.txt`/`sitemap.xml` e cartão "Primeiros passos" para conta nova; `exportar_meus_dados` passa a incluir cadernos e simulados.
- **Arquivos:** `index.html`, `inicio.html`, `robots.txt`, `sitemap.xml`; migrações 0013–0015; testes `11`–`13` do banco; E2E `cadernos`, `simulados`, `landing`, `onboarding`; README; docs.
- **Migrações (depois do site publicado, em ordem):** `20261218000013_cadernos.sql`, `20261218000014_simulados.sql`, `20261218000015_exportar_cadernos_simulados.sql`. Juntas em `/mnt/project-files/sprint5/sprint5_migracoes_0013_a_0015.sql`.
- **Revisão do PR:** sair/finalizar o simulado esperam as respostas pendentes serem gravadas (senão ficam bloqueados com aviso); finalizar não troca a última resposta por uma mais velha; a aba Questões atualiza respostas e totais depois de finalizar; se finalizar falhar, o relógio volta a correr; a finalização automática tenta gravar o que falta e nunca atinge outra prova; a questão reaberta pelo ciclo do caderno só fica "para responder" dentro do caderno.
- **Testes:** banco 14/14 arquivos ok; E2E 100/100.
- **Limitações:** simulados sem ranking entre alunos; caderno público exige conta para abrir; landing sem preços (planos ainda sem valor); não testado no Supabase real.

## 18/12/2026 — Sprint 4 (planos no admin, revisão espaçada, desempenho)

- **O que foi implementado:** aba "Planos e cobrança" no `admin.html` (preços, limites, recursos, chave `cobranca_ativa` com confirmação digitada, cortesias); caderno de erros e revisão espaçada FSRS-5 (`revisoes` gravada por gatilho em `tentativas`, "Revisar hoje", motivo do erro, resumo por matéria); painel de desempenho (`meu_desempenho`: 1ª tentativa × repetições com Wilson 95%, por matéria/banca/área, evolução diária, calendário de estudo, sequência, comparação de períodos).
- **Migrações (depois do site publicado):** `20261218000010_admin_planos.sql`, `20261218000011_revisao.sql`, `20261218000012_desempenho.sql`.
- **Testes:** banco 11/11 arquivos ok; E2E 73/73.
- **Limitações:** respostas só sincronizadas (sem `tentativas`) não entram no caderno nem no desempenho; FSRS com parâmetros padrão e retenção 0,9; fuso fixo America/Sao_Paulo no SQL; não testado no Supabase real.

## 18/12/2026 — Fase 1 · Sprint 3 + Fase 2 (planos)

- **O que foi implementado:** correção dos 6 achados da revisão do Sprint 2 (anotações serializadas, comentário após responder via `detalhes_questao`, cache atualizado após sincronizar, filtro "Só favoritas", trava contra exclusão simultânea do último admin, exportação espera a sincronização). Painel administrativo v1 em `admin.html` (denúncias, usuários e papéis, auditoria, indicadores). Planos e cotas no servidor (`planos`, `assinaturas`, `configuracoes`, `uso_diario`, `plano_atual`, cota diária em `responder()`), com `cobranca_ativa = false` (beta liberado) e preços vazios.
- **Arquivos:** `index.html`, `admin.html`; migrações 0007–0009; testes `05`–`07` do banco; E2E `correcoes`, `admin`, `planos`; README; docs.
- **Migrações necessárias (depois do site publicado):** `20261218000007_correcoes.sql`, `20261218000008_admin.sql`, `20261218000009_planos.sql`.
- **Testes:** banco 8/8 arquivos ok; E2E 56/56.
- **Limitações:** não testado no Supabase real; sincronização acima da cota: `sincronizar_respostas_v2` grava o que cabe e o navegador guarda as pendentes para os dias seguintes; só `questoes_por_dia` é aplicado; planos são editados por RPC (sem tela ainda); sem provedor de pagamento.

## 18/12/2026 — Fase 1 · Sprint 2 (busca, resolução v2, conta/LGPD)

- **O que foi implementado:** busca no servidor (`buscar_questoes`, `contar_questoes`, `opcoes_filtros`) com texto em português sem acento, filtros, status, favoritas e paginação por cursor; gabarito de oficial só depois de responder; select direto em `questoes` restrito à própria conta (fecha S-01). Favoritos, anotações, eliminar alternativas, tempo por questão, atalhos de teclado, fonte, modo foco e "Reportar erro" (`denuncias` + `denunciar()`, limite 20/dia e 1 aberta por questão). Conta/LGPD: aceite versionado dos termos, "Baixar meus dados", "Excluir minha conta", `logs_auditoria`, `exclusoes_conta`, páginas `termos.html` e `privacidade.html` (rascunhos).
- **Arquivos:** `index.html`, `termos.html`, `privacidade.html`; migrações 0003–0006; `supabase/tests/01b,02,03,04_*`; `tests/e2e/_infra.mjs`, `busca`, `estudo`, `conta`; README; docs.
- **Migrações necessárias (aplicar depois do site publicado, em ordem):** `20261218000003_favoritos.sql`, `20261218000004_busca.sql`, `20261218000005_estudo.sql`, `20261218000006_conta.sql`. Todas aditivas e reexecutáveis.
- **Testes:** banco 5/5 arquivos ok (cerca de 55 verificações, cada migração aplicada 2x); E2E 35/35.
- **Problemas/limitações:** não testado no Supabase real; sem conexão, questão oficial nunca respondida não é corrigida (gabarito só no servidor); comentário da questão aparece após recarregar; exclusão de `auth.users` por função ainda precisa ser confirmada no Supabase real; termos e privacidade dependem de revisão jurídica e dos dados do controlador.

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
