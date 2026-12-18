-- =====================================================================
-- Fase 1 · Sprint 2 · Migração 0003 — favoritos (somente aditiva)
-- Base comum da busca (filtro "favoritas") e da tela de resolução (estrela).
-- Pode rodar de novo sem perder dados.
-- =====================================================================
create table if not exists public.favoritos (
  user_id    uuid not null references auth.users(id) on delete cascade,
  questao_id text not null references public.questoes(id) on delete cascade,
  criado_em  timestamptz not null default now(),
  primary key (user_id, questao_id)
);
create index if not exists favoritos_questao_idx on public.favoritos (questao_id);
alter table public.favoritos enable row level security;
drop policy if exists "meus favoritos" on public.favoritos;
create policy "meus favoritos" on public.favoritos for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));
revoke all on public.favoritos from anon, authenticated;
grant select, insert, delete on public.favoritos to authenticated;
