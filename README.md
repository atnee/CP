# Estudos para concursos

Site de estudos (editais, disciplinas e banco de questões) com login e dados no Supabase.

- `index.html`: o site. Publicado pelo GitHub Pages.
- `supabase/01_estrutura.sql`: cria as tabelas, a segurança (RLS) e o carregador. É o único arquivo que precisa ser colado no SQL Editor do Supabase.
- Depois, no site, aba Questões → **Carregar questões oficiais** (só a primeira conta criada pode fazer isso). O site lê `dados/questoes.json`.
- `supabase/02` a `06`: carga alternativa das questões direto pelo SQL Editor, se preferir.

A chave que aparece no `index.html` é a chave pública (anon) do Supabase. Ela é feita para ficar no navegador: os dados são protegidos pelo login e pelas regras de segurança das tabelas.
