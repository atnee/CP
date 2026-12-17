# Estudos para concursos

Site de estudos (editais, disciplinas e banco de questões) com login e dados no Supabase.

- `index.html`: o site. Publicado pelo GitHub Pages.
- `supabase/`: SQL para criar as tabelas, a segurança (RLS) e carregar as 611 questões oficiais e as figuras. Rode no SQL Editor do Supabase, na ordem 01 → 06.

A chave que aparece no `index.html` é a chave pública (anon) do Supabase. Ela é feita para ficar no navegador: os dados são protegidos pelo login e pelas regras de segurança das tabelas.
