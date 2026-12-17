-- =====================================================================
-- Estudos para concursos – estrutura do banco (rodar 1 vez, antes das cargas)
-- Pode rodar de novo sem perder dados.
-- =====================================================================

-- 1) Questões (oficiais e as que você adicionar)
create table if not exists public.questoes (
  id        text primary key,
  dono      uuid references auth.users(id) on delete cascade,   -- vazio = questão oficial
  src       text not null default 'oficial' check (src in ('oficial','minha')),
  area      text not null,
  banca     text,
  orgao     text,
  ano       int,
  cargo     text,
  prova     text,
  num       text,
  materia   text,
  tipo      text not null check (tipo in ('ME','CE')),   -- ME = múltipla escolha, CE = certo/errado
  ctx       text,
  enun      text not null,
  alts      jsonb,                                        -- {"A": "...", "B": "..."}
  gab       text not null,                                -- gabarito: A–E, C ou E
  img       text[] not null default '{}',                 -- ids da tabela imagens
  fonte     text,
  obs       text,
  ordem     int,                                          -- ordem de exibição das oficiais
  criada_em timestamptz not null default now(),
  constraint questoes_minha_tem_dono check ((src = 'oficial') = (dono is null))
);
alter table public.questoes add column if not exists ordem int;
create index if not exists questoes_dono_idx    on public.questoes (dono);
create index if not exists questoes_materia_idx on public.questoes (area, materia);

-- 2) Figuras recortadas das provas
create table if not exists public.imagens (
  id    text primary key,
  dados text not null            -- imagem em data:image/png;base64,...
);

-- 3) Suas respostas (uma linha por questão respondida)
create table if not exists public.respostas (
  user_id       uuid not null default auth.uid() references auth.users(id) on delete cascade,
  questao_id    text not null references public.questoes(id) on delete cascade,
  marcada       text not null,                 -- alternativa que você marcou por último
  acertou       boolean not null,              -- a última tentativa acertou?
  acertos       int not null default 0 check (acertos >= 0),
  erros         int not null default 0 check (erros >= 0),
  respondida_em timestamptz not null default now(),
  primary key (user_id, questao_id)
);
create index if not exists respostas_questao_idx on public.respostas (questao_id);

-- 4) Resto do site (perfil, editais, disciplinas, histórico de estudo)
create table if not exists public.estado_usuario (
  user_id       uuid primary key default auth.uid() references auth.users(id) on delete cascade,
  dados         jsonb not null,
  atualizado_em bigint not null default 0      -- milissegundos (marca de versão do site)
);

-- ---------------------------------------------------------------------
-- Segurança (RLS): cada pessoa só vê e mexe no que é dela.
-- Questões oficiais e imagens: só leitura, e só para quem fez login.
-- ---------------------------------------------------------------------
alter table public.questoes       enable row level security;
alter table public.imagens        enable row level security;
alter table public.respostas      enable row level security;
alter table public.estado_usuario enable row level security;

drop policy if exists "ler questoes"        on public.questoes;
drop policy if exists "criar minhas"        on public.questoes;
drop policy if exists "editar minhas"       on public.questoes;
drop policy if exists "apagar minhas"       on public.questoes;
create policy "ler questoes"  on public.questoes for select to authenticated
  using (dono is null or dono = (select auth.uid()));
create policy "criar minhas"  on public.questoes for insert to authenticated
  with check (dono = (select auth.uid()) and src = 'minha');
create policy "editar minhas" on public.questoes for update to authenticated
  using (dono = (select auth.uid())) with check (dono = (select auth.uid()) and src = 'minha');
create policy "apagar minhas" on public.questoes for delete to authenticated
  using (dono = (select auth.uid()));

drop policy if exists "ler imagens" on public.imagens;
create policy "ler imagens" on public.imagens for select to authenticated using (true);

drop policy if exists "minhas respostas" on public.respostas;
create policy "minhas respostas" on public.respostas for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists "meu estado" on public.estado_usuario;
create policy "meu estado" on public.estado_usuario for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

revoke all on public.questoes, public.imagens, public.respostas, public.estado_usuario from anon;
grant select, insert, update, delete on public.questoes, public.respostas, public.estado_usuario to authenticated;
grant select on public.imagens to authenticated;

-- ---------------------------------------------------------------------
-- Relatório pronto: seu desempenho por área e matéria
-- (veja em Table Editor > desempenho_por_materia, ou no site)
-- ---------------------------------------------------------------------
create or replace view public.desempenho_por_materia
with (security_invoker = true) as
select q.area,
       q.materia,
       count(*)                                         as questoes,
       count(r.questao_id)                              as respondidas,
       count(*) filter (where r.acertou)                as certas_na_ultima,
       count(*) filter (where r.acertou = false)        as erradas_na_ultima,
       round(100.0 * count(*) filter (where r.acertou) / nullif(count(r.questao_id), 0), 1) as pct_acerto
from public.questoes q
left join public.respostas r on r.questao_id = q.id and r.user_id = (select auth.uid())
group by q.area, q.materia;

revoke all on public.desempenho_por_materia from anon;
grant select on public.desempenho_por_materia to authenticated;

-- ---------------------------------------------------------------------
-- Carga das questões oficiais pelo próprio site (botão "Carregar questões
-- oficiais"). Só a PRIMEIRA conta criada no projeto pode usar.
-- ---------------------------------------------------------------------
create or replace function public.carregar_oficiais(p_questoes jsonb default '[]', p_imagens jsonb default '[]')
returns json language plpgsql security definer set search_path = public as $$
declare primeiro uuid;
begin
  select id into primeiro from auth.users order by created_at asc limit 1;
  if auth.uid() is null or auth.uid() is distinct from primeiro then
    raise exception 'Só a primeira conta criada neste projeto pode carregar as questões oficiais.';
  end if;
  insert into public.questoes (id, src, area, banca, orgao, ano, cargo, prova, num, materia, tipo, ctx, enun, alts, gab, img, fonte, ordem)
  select id, 'oficial', area, banca, orgao, ano, cargo, prova, num, materia, tipo, ctx, enun, alts, gab, coalesce(img, '{}'), fonte, ordem
  from jsonb_populate_recordset(null::public.questoes, p_questoes)
  on conflict (id) do update set
    area = excluded.area, banca = excluded.banca, orgao = excluded.orgao, ano = excluded.ano, cargo = excluded.cargo,
    prova = excluded.prova, num = excluded.num, materia = excluded.materia, tipo = excluded.tipo, ctx = excluded.ctx,
    enun = excluded.enun, alts = excluded.alts, gab = excluded.gab, img = excluded.img, fonte = excluded.fonte, ordem = excluded.ordem;
  insert into public.imagens (id, dados)
  select id, dados from jsonb_populate_recordset(null::public.imagens, p_imagens)
  on conflict (id) do update set dados = excluded.dados;
  return json_build_object('questoes', (select count(*) from public.questoes where src = 'oficial'),
                           'imagens',  (select count(*) from public.imagens));
end $$;
revoke all on function public.carregar_oficiais(jsonb, jsonb) from public, anon;
grant execute on function public.carregar_oficiais(jsonb, jsonb) to authenticated;
