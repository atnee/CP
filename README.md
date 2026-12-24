# Estudos para concursos

Site de estudos (editais, disciplinas e banco de questões) com login e dados no Supabase.

- `index.html`: o site. Publicado pelo GitHub Pages.
- `supabase/01_estrutura.sql`: cria as tabelas, a segurança (RLS) e o carregador. É o único arquivo que precisa ser colado no SQL Editor do Supabase.
- Depois, no site, aba Questões → **Carregar questões oficiais** (só a primeira conta criada pode fazer isso). O site lê `dados/questoes.json`.
- `supabase/02` a `06`: carga alternativa das questões direto pelo SQL Editor, se preferir.

A chave que aparece no `index.html` é a chave pública (anon) do Supabase. Ela é feita para ficar no navegador: os dados são protegidos pelo login e pelas regras de segurança das tabelas.

## Atualizações do banco (migrações)

Arquivos em `supabase/migrations/` são aplicados **em ordem**, depois do `01_estrutura.sql`, colando no SQL Editor do Supabase. Todos podem rodar de novo sem perder dados.

- `20261218000002_seguranca.sql`: papéis de acesso, correção das respostas no servidor (histórico de tentativas), proteção dos IDs das questões oficiais, limites de tamanho e colunas de origem/licença. Rode depois que o site novo estiver publicado. Em banco que já tem contas, a primeira conta vira admin. Em instalação nova, depois de criar sua conta rode `update public.perfis set papel = 'admin' where user_id = (select id from auth.users where email = 'SEU_EMAIL');`
- `20261218000003_favoritos.sql`: tabela de questões favoritas (cada conta só vê as suas).
- `20261218000004_busca.sql`: busca no servidor (texto em português sem acento, filtros e paginação) pelas RPCs `buscar_questoes`, `contar_questoes` e `opcoes_filtros`. O gabarito de uma questão oficial só chega ao navegador depois que a pessoa a responde, e o select direto em `questoes` passa a mostrar só as questões da própria conta (administradores veem todas). Rode depois que o site novo estiver publicado. Se rodar o `01_estrutura.sql` de novo, rode as migrações de novo em seguida.
- `20261218000005_estudo.sql`: resolução v2 — anotação pessoal por questão (`anotacoes`), "Reportar erro" (`denuncias` + RPC `denunciar()`, com limite de 20 por dia e 1 em aberto por questão; moderadores, editores e admins leem e resolvem). O tempo por questão usa o parâmetro opcional `p_tempo_ms` que `responder()` já tem desde a 0002. O site funciona antes desta migração: os recursos novos ficam ocultos com um aviso.

- `20261218000006_conta.sql`: conta e LGPD — aceite dos termos (versão e data no perfil), "Baixar meus dados" (`exportar_meus_dados`), "Excluir minha conta" (`excluir_minha_conta`, exige digitar EXCLUIR; o único admin não pode se excluir), registro anônimo de exclusões e log de auditoria (`logs_auditoria`, só admin/suporte leem). Não depende das migrações 0004/0005.
- `20261218000007_correcoes.sql`: correções da Sprint 3 — `excluir_minha_conta` passa a usar uma trava de transação antes de contar os administradores (duas exclusões simultâneas não deixam o sistema sem admin) e a RPC nova `detalhes_questao(p_id)` devolve gabarito e comentário de uma questão só para quem já a respondeu (ou é dono), para o comentário aparecer logo depois de responder. O site funciona antes desta migração.
- `20261218000008_admin.sql`: painel administrativo v1 (`admin.html`) — RPCs `admin_denuncias`, `admin_moderar_denuncia` (admin/editor/moderador), `admin_usuarios`, `admin_definir_papel` (só admin; o último admin não pode ser rebaixado), `admin_auditoria` (admin/suporte) e `admin_indicadores` (só admin). Checagem de papel dentro de cada função (erro 42501), paginação por chave e toda alteração registrada em `logs_auditoria`. Rode depois da 0005 e da 0006. Sem ela, o painel mostra um aviso.
- `20261218000009_planos.sql`: planos e cotas (Sprint 3) — tabelas `planos` (Grátis, Premium, Premium IA; limites e preços editáveis, preços nulos até o dono definir), `assinaturas` (uma vigente por conta; cliente só lê as próprias), `configuracoes` (`cobranca_ativa` = false: beta gratuito, tudo liberado), `uso_diario`; `plano_atual()`, `planos_publicos()`; `responder()` passa a contar a cota `questoes_por_dia` (cada questão oficial uma vez por dia); RPCs de admin auditadas (`admin_planos`, `admin_salvar_plano`, `admin_conceder_plano`, `admin_definir_configuracao`). Nenhum provedor de pagamento ainda. Depende da 0006 (auditoria).
- `20261218000010_admin_planos.sql`: aba "Planos e cobrança" do painel (Sprint 4) — RPC `admin_assinaturas_usuario(p_user)` (só admin, 42501): conta, plano vigente, se é da equipe e as últimas 20 assinaturas com quem concedeu. Só leitura. Rode depois da 0008 e da 0009. Sem ela, o painel lê a tabela `assinaturas` direto (RLS de admin da 0009); sem a 0009, a aba mostra um aviso.
- `20261218000011_revisao.sql`: caderno de erros e revisão espaçada (Sprint 4) — tabela `revisoes` (um cartão por questão errada; cliente só lê os próprios), agenda FSRS-5 com os parâmetros padrão (retenção 0,9; errou = Again, acertou = Good), gatilho em `tentativas` (errar cria/atualiza o cartão, acertar depois avança; acerto de primeira não entra) com carga inicial das tentativas antigas; RPCs `revisoes_hoje`, `caderno_erros`, `resumo_erros`, `definir_motivo_erro`; `exportar_meus_dados` passa a incluir `revisoes`. Rode depois da 0009. Sem ela, a aba Revisão fica oculta.
- `20261218000012_desempenho.sql`: painel de desempenho (Sprint 4) — RPC `meu_desempenho(p_de, p_ate)` calcula no servidor, a partir de `tentativas`, o acerto em 1ª tentativa x repetições (com intervalo de Wilson 95%), evolução diária, calendário de 17 semanas, matérias/bancas/áreas do pior para o melhor (aviso de amostra < 10), tempo (teto de 10 min por resposta), sequência de dias e comparação com o período anterior. Dias no horário de Brasília. Depende só da 0002. Sem ela, a aba Desempenho mostra um aviso e um resumo local.
- `20261218000013_cadernos.sql`: cadernos personalizados (Sprint 5) — tabelas `cadernos` (nome, descrição, filtros com as mesmas chaves da busca, público + código para o link `#caderno=<código>`, ciclo para reiniciar sem perder histórico) e `caderno_questoes` (escolhidas à mão); cliente só lê os próprios; limites por gatilho (200 cadernos por conta, 5000 questões escolhidas por caderno); RPCs `meus_cadernos`, `salvar_caderno`, `excluir_caderno`, `adicionar_ao_caderno`, `remover_do_caderno`, `duplicar_caderno`, `reiniciar_caderno`, `questoes_do_caderno` (mesmas regras de `buscar_questoes`: sem gabarito antes de responder), `progresso_caderno` (ciclo atual, por matéria) e `caderno_publico` (sem dados do dono). Rode depois da 0005. Sem ela, a aba Cadernos fica oculta.
- `20261218000014_simulados.sql`: simulados v1 (Sprint 5) — tabelas `regras_banca` (penalidade por erro: `padrao` 0, `cebraspe` 1; só admin grava via `admin_salvar_regra_banca`, auditada), `simulados` e `simulado_questoes` (respostas guardadas sem correção até finalizar; cliente só lê as próprias). RPCs `criar_simulado` (sorteio entre oficiais ativas + próprias com os filtros de `buscar_questoes`, distribuição proporcional por matéria/pesos, prazo calculado no servidor, consome `simulados_por_mes`), `simulado_questoes_lista` (sem gabarito em andamento), `responder_simulado` (autosave; recusa após o prazo), `finalizar_simulado` (nota bruta/líquida com penalidade, por matéria com pesos, grava `tentativas` origem `simulado` e `respostas`; acima da cota diária finaliza mas marca como não contabilizadas), `resultado_simulado`, `meus_simulados`, `abandonar_simulado`. Rode depois da 0012 (não depende da 0013). Sem ela, a aba Simulados fica oculta.
- `20261218000015_exportar_cadernos_simulados.sql`: "Baixar meus dados" (Sprint 5) — `exportar_meus_dados` passa a incluir `cadernos` e `simulados` da conta, cada um com as suas questões (e respostas, no simulado). Cada bloco só entra se a tabela existir. Rode depois da 0013 e da 0014.
- `20261218000016_pagamentos.sql`: assinatura via Asaas (Sprint 6), desligada e em sandbox por padrão. Usa as Edge Functions de `supabase/functions/`. Passo a passo em `docs/15_PAGAMENTOS_ASAAS.md`.
- `20261218000017_storage_imagens.sql`: bucket privado `figuras` no Storage (Sprint 6). Depois de aplicar, abra Painel > Figuras e clique em "Enviar figuras para o Storage"; os originais continuam na tabela `imagens`.
- `20261218000018_taxonomia.sql`: bancas, órgãos, matérias e assuntos normalizados (Sprint 6), aba Taxonomia no painel e filtro por assunto. Se rodar de novo a 0004, a 0013 ou a 0014, rode a 0018 depois.
- `20261218000019_admin_questoes.sql`: aba Questões no painel (cadastro, revisão, importação) e fim do acesso do aluno a oficiais fora do ar (Sprint 7). Se rodar de novo a 0002, 0003, 0005, 0008 ou 0009, rode a 0019 depois.
- `20261218000020_relatorio_simulado.sql`: refazer simulado e relatório com comparação entre tentativas (Sprint 7). Se rodar de novo a 0014, rode a 0018 e a 0020 depois.
- `20261218000021_reconciliacao.sql`: conferência dos pagamentos com o Asaas (Sprint 7), usada pela Edge Function `asaas-reconciliar`; nada roda sozinho até ser agendado.
- `20261218000022_assuntos_oficiais.sql`: assuntos das 611 questões oficiais (Sprint 7). Arquivo gerado de `dados/assuntos.json` por `python3 supabase/scripts/gerar_assuntos.py`.
- `20261218000023_correcoes_questoes.sql`: corrige 44 questões oficiais conferidas com as provas (Sprint 8). Não mexe em questão que a equipe já editou. Em instalação nova, rode `select public.aplicar_assuntos_oficiais(); select public.aplicar_correcoes_oficiais();` depois de carregar as questões.
- `20261218000024_figuras.sql`: envio de figura nova pelo painel e leitura restrita às figuras de questões que a pessoa pode ver. Se rodar de novo o `01_estrutura.sql` ou a 0017, rode a 0024 depois.
- `20261218000025_admin_assinaturas.sql`: aba Assinaturas no painel.
- `20261218000026_erros.sql`: registro de erros do site e aba Erros no painel.
- `20261218000027_desempenho_edital.sql`: desempenho por edital. Se rodar de novo a 0012, rode a 0027 depois.
- `20261218000028_seguranca_limites.sql`: teto diário, limites de tamanho por conta e permissões mínimas. Se rodar de novo a 0006 ou a 0009, rode a 0028 depois.

## Página inicial (landing) e onboarding (Sprint 5)

- `inicio.html`: página de apresentação estática (sem fontes nem scripts externos), com os recursos que já existem, como funciona, planos (lidos ao vivo de `planos_publicos`; se falhar, mostra "Preço em definição"), perguntas frequentes e link para criar conta no `index.html`. A tela de login do app tem o link "Conhecer a plataforma".
- `sitemap.xml` e `robots.txt` na raiz. No GitHub Pages de projeto (`atnee.github.io/CP/`) os buscadores não leem `/CP/robots.txt`; ele passa a valer com domínio próprio. O sitemap pode ser enviado direto no Search Console.
- Onboarding no `index.html`: na primeira entrada de uma conta sem respostas e sem editais aparece "Primeiros passos" (área de interesse, meta diária de questões salva no perfil e atalho para Questões já filtrada). Concluir ou dispensar grava uma marca por usuário neste navegador. Não precisa de migração.

## Termos de uso e privacidade

- `termos.html` e `privacidade.html`: **rascunhos** (versão `2026-12-18-rascunho`, `noindex`) com campos entre colchetes a preencher na revisão jurídica. Ao trocar a versão, atualize também `TERMOS_VERSAO` no `index.html`: o site pede novo aceite a quem aceitou a versão anterior.
- No site: caixa de aceite obrigatória no cadastro, painel **Minha conta** (menu lateral; no celular, ícone de pessoa na barra superior) com baixar dados e excluir conta.

## Testes

- Banco: `PGHOST=... PGUSER=postgres bash supabase/tests/run.sh` (Postgres local, nunca o Supabase real).
- Edge Functions: `node --test tests/unit/*.test.mjs`.
- Site: `npm install --no-save playwright && npx playwright install chromium && node --test tests/e2e/*.test.mjs`.
- O GitHub Actions roda os dois em cada pull request.

Documentação do projeto: pasta `docs/` (comece por `docs/14_STATUS_IMPLEMENTACAO.md`).
