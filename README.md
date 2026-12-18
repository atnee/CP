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

- `20261218000003_favoritos.sql`: questões favoritas de cada pessoa.
- `20261218000006_conta.sql`: conta e LGPD — aceite dos termos (versão e data no perfil), "Baixar meus dados" (`exportar_meus_dados`), "Excluir minha conta" (`excluir_minha_conta`, exige digitar EXCLUIR; o único admin não pode se excluir), registro anônimo de exclusões e log de auditoria (`logs_auditoria`, só admin/suporte leem). Não depende das migrações 0004/0005.

## Termos de uso e privacidade

- `termos.html` e `privacidade.html`: **rascunhos** (versão `2026-12-18-rascunho`, `noindex`) com campos entre colchetes a preencher na revisão jurídica. Ao trocar a versão, atualize também `TERMOS_VERSAO` no `index.html`: o site pede novo aceite a quem aceitou a versão anterior.
- No site: caixa de aceite obrigatória no cadastro, painel **Minha conta** (menu lateral; no celular, ícone de pessoa na barra superior) com baixar dados e excluir conta.

## Testes

- Banco: `PGHOST=... PGUSER=postgres bash supabase/tests/run.sh` (Postgres local, nunca o Supabase real).
- Site: `npm install --no-save playwright && npx playwright install chromium && node --test tests/e2e/*.test.mjs`.
- O GitHub Actions roda os dois em cada pull request.

Documentação do projeto: pasta `docs/` (comece por `docs/14_STATUS_IMPLEMENTACAO.md`).
