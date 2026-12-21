-- =====================================================================
-- Fase 2 · Sprint 5 · Migração 0013 — cadernos personalizados.
-- Somente aditiva; pode rodar de novo sem perder dados.
-- Rodar DEPOIS das migrações 0002–0005 (usa questoes.situacao, tentativas,
-- respostas, favoritos e as funções de filtro da 0004). Não redefine
-- nenhuma função existente.
--
-- O que faz:
--  1. Tabela cadernos (do usuário): nome, descrição, filtros (as MESMAS
--     chaves que buscar_questoes aceita), público/privado, código aleatório
--     para compartilhar e "ciclo" (reiniciar o caderno sem perder histórico).
--  2. Tabela caderno_questoes: questões escolhidas à mão (posição e data).
--  3. Limites por usuário garantidos por gatilho: 200 cadernos e 5000
--     questões escolhidas à mão por caderno.
--  4. RLS: cada um só LÊ os próprios cadernos; ninguém grava direto nas
--     tabelas — tudo passa pelas RPCs (security definer) abaixo.
--  5. RPCs: meus_cadernos, salvar_caderno, excluir_caderno,
--     adicionar_ao_caderno, remover_do_caderno, duplicar_caderno,
--     reiniciar_caderno, questoes_do_caderno, progresso_caderno,
--     caderno_publico.
--
-- Questões de um caderno = (escolhidas à mão) ∪ (as que casam com os
-- filtros, se houver pelo menos um filtro preenchido). Questão nova que
-- casar com os filtros entra sozinha. Só entram questões visíveis para
-- quem chama (oficial publicada ou da própria conta), como buscar_questoes.
--
-- Ciclo: progresso conta as tentativas feitas a partir de ciclo_iniciado_em
-- (no 1º ciclo, a criação do caderno). reiniciar_caderno incrementa o ciclo
-- e move essa data para agora; as tentativas antigas continuam no banco
-- (histórico, desempenho e revisão não mudam).
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) Tabelas
-- ---------------------------------------------------------------------
create table if not exists public.cadernos (
  id                uuid primary key default gen_random_uuid(),
  user_id           uuid not null references auth.users(id) on delete cascade,
  nome              text not null,
  descricao         text not null default '',
  filtros           jsonb not null default '{}'::jsonb,
  publico           boolean not null default false,
  codigo            text not null default pg_catalog.substr(pg_catalog.replace(gen_random_uuid()::text, '-', ''), 1, 16),
  n_manuais         int not null default 0,             -- mantido pelo gatilho (limite de questões)
  ciclo             int not null default 1,
  ciclo_iniciado_em timestamptz not null default now(),
  criado_em         timestamptz not null default now(),
  atualizado_em     timestamptz not null default now()
);
do $$ begin
  alter table public.cadernos add constraint cadernos_nome_ck
    check (char_length(btrim(nome)) between 1 and 120 and char_length(nome) <= 120);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.cadernos add constraint cadernos_descricao_ck check (char_length(descricao) <= 1000);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.cadernos add constraint cadernos_filtros_ck
    check (jsonb_typeof(filtros) = 'object' and pg_column_size(filtros) <= 4000);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.cadernos add constraint cadernos_ciclo_ck check (ciclo >= 1 and n_manuais >= 0);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.cadernos add constraint cadernos_codigo_uk unique (codigo);
exception when duplicate_object or duplicate_table then null; end $$;
create index if not exists cadernos_user_idx on public.cadernos (user_id, atualizado_em desc);

create table if not exists public.caderno_questoes (
  caderno_id    uuid not null references public.cadernos(id) on delete cascade,
  questao_id    text not null references public.questoes(id) on delete cascade,
  posicao       int not null default 0,
  adicionada_em timestamptz not null default now(),
  primary key (caderno_id, questao_id)
);
create index if not exists caderno_questoes_questao_idx on public.caderno_questoes (questao_id);

-- progresso por ciclo: última tentativa de cada questão a partir de uma data
create index if not exists tentativas_user_questao_idx on public.tentativas (user_id, questao_id, criada_em desc);

alter table public.cadernos enable row level security;
alter table public.caderno_questoes enable row level security;
drop policy if exists "meus cadernos" on public.cadernos;
create policy "meus cadernos" on public.cadernos for select to authenticated
  using (user_id = (select auth.uid()));
drop policy if exists "questoes dos meus cadernos" on public.caderno_questoes;
create policy "questoes dos meus cadernos" on public.caderno_questoes for select to authenticated
  using (exists (select 1 from public.cadernos c where c.id = caderno_id and c.user_id = (select auth.uid())));
revoke all on public.cadernos from anon, authenticated;
revoke all on public.caderno_questoes from anon, authenticated;
grant select on public.cadernos to authenticated;
grant select on public.caderno_questoes to authenticated;

-- ---------------------------------------------------------------------
-- 2) Limites (gatilhos)
-- ---------------------------------------------------------------------
-- 200 cadernos por usuário. O lock por usuário serializa criações simultâneas.
create or replace function public.cadernos_limite() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('cadernos:' || new.user_id::text));
  if (select count(*) from public.cadernos where user_id = new.user_id) >= 200 then
    raise exception 'Limite de 200 cadernos atingido. Exclua algum para criar outro.' using errcode = 'P0001';
  end if;
  return new;
end $$;
revoke all on function public.cadernos_limite() from public, anon, authenticated;
drop trigger if exists cadernos_limite on public.cadernos;
create trigger cadernos_limite before insert on public.cadernos
  for each row execute function public.cadernos_limite();

-- 5000 questões escolhidas à mão por caderno: contador no próprio caderno
-- (AFTER: linhas ignoradas por "on conflict do nothing" não contam; o update
-- trava a linha do caderno e serializa inserções simultâneas).
create or replace function public.caderno_questoes_contar() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_n int;
begin
  if tg_op = 'INSERT' then
    update public.cadernos set n_manuais = n_manuais + 1 where id = new.caderno_id returning n_manuais into v_n;
    if v_n > 5000 then
      raise exception 'Limite de 5000 questões escolhidas por caderno atingido.' using errcode = 'P0001';
    end if;
    return new;
  end if;
  update public.cadernos set n_manuais = greatest(n_manuais - 1, 0) where id = old.caderno_id;
  return old;
end $$;
revoke all on function public.caderno_questoes_contar() from public, anon, authenticated;
drop trigger if exists caderno_questoes_contar on public.caderno_questoes;
create trigger caderno_questoes_contar after insert or delete on public.caderno_questoes
  for each row execute function public.caderno_questoes_contar();

-- ---------------------------------------------------------------------
-- 3) Auxiliares internas (sem grant: só as RPCs abaixo chamam)
-- ---------------------------------------------------------------------
-- filtros normalizados: só as chaves da buscar_questoes, sem valores vazios;
-- valida com validar_filtros_questoes (0004) e limita o texto a 200 caracteres
create or replace function public.caderno_normalizar_filtros(p_filtros jsonb)
returns jsonb language plpgsql immutable set search_path = '' as $$
declare f jsonb := public.validar_filtros_questoes(p_filtros); v_out jsonb := '{}'::jsonb; k text;
begin
  foreach k in array array['area', 'banca', 'prova', 'materia', 'ano', 'tipo', 'src', 'texto', 'status'] loop
    if public.filtro_questoes_txt(f, k) is not null then
      v_out := v_out || jsonb_build_object(k, pg_catalog.left(public.filtro_questoes_txt(f, k), case when k = 'texto' then 200 else 300 end));
    end if;
  end loop;
  if f -> 'favoritas' = 'true'::jsonb then v_out := v_out || '{"favoritas": true}'::jsonb; end if;
  return v_out;
end $$;
revoke all on function public.caderno_normalizar_filtros(jsonb) from public, anon, authenticated;

-- ids das questões do caderno vistas por p_uid: escolhidas à mão (visíveis)
-- ∪ as que casam com os filtros. Predicado igual ao de buscar_questoes.
create or replace function public.caderno_ids(p_uid uuid, p_caderno uuid)
returns table (questao_id text, manual boolean)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  f        jsonb;
  v_tem_f  boolean;
  v_tsq    tsquery;
  v_status text;
begin
  select c.filtros into f from public.cadernos c where c.id = p_caderno;
  if not found then return; end if;
  f := coalesce(f, '{}'::jsonb);
  v_tem_f := f <> '{}'::jsonb;   -- salvar_caderno guarda só filtros preenchidos
  v_tsq := public.questao_tsquery(public.filtro_questoes_txt(f, 'texto'));
  v_status := coalesce(public.filtro_questoes_txt(f, 'status'), 'todas');
  return query
  select x.id, bool_or(x.manual) from (
    select q.id, true as manual
      from public.caderno_questoes cq join public.questoes q on q.id = cq.questao_id
     where cq.caderno_id = p_caderno
       and ((q.dono is null and q.situacao not in ('rascunho', 'em_revisao')) or q.dono = p_uid)
    union all
    select q.id, false
      from public.questoes q
      left join public.respostas r on r.user_id = p_uid and r.questao_id = q.id
     where v_tem_f
       and ((q.dono is null and q.situacao not in ('rascunho', 'em_revisao')) or q.dono = p_uid)
       and (public.filtro_questoes_txt(f, 'area')    is null or q.area    = public.filtro_questoes_txt(f, 'area'))
       and (public.filtro_questoes_txt(f, 'banca')   is null or q.banca   = public.filtro_questoes_txt(f, 'banca'))
       and (public.filtro_questoes_txt(f, 'prova')   is null or q.prova   = public.filtro_questoes_txt(f, 'prova'))
       and (public.filtro_questoes_txt(f, 'materia') is null or q.materia = public.filtro_questoes_txt(f, 'materia'))
       and (public.filtro_questoes_txt(f, 'ano')     is null or q.ano     = public.filtro_questoes_txt(f, 'ano')::int)
       and (public.filtro_questoes_txt(f, 'tipo')    is null or q.tipo    = public.filtro_questoes_txt(f, 'tipo'))
       and (public.filtro_questoes_txt(f, 'src')     is null or q.src     = public.filtro_questoes_txt(f, 'src'))
       and (v_tsq is null or public.questao_tsv(q.ctx, q.enun, q.alts) @@ v_tsq)
       and (v_status = 'todas'
            or (v_status = 'respondidas'     and r.questao_id is not null)
            or (v_status = 'nao_respondidas' and r.questao_id is null)
            or (v_status = 'acertadas'       and r.acertou)
            or (v_status = 'erradas'         and r.acertou = false))
       and (coalesce(f -> 'favoritas', 'false'::jsonb) <> 'true'::jsonb
            or exists (select 1 from public.favoritos fv where fv.user_id = p_uid and fv.questao_id = q.id))
  ) x
  group by x.id;
end $$;
revoke all on function public.caderno_ids(uuid, uuid) from public, anon, authenticated;

-- situação de cada questão do caderno no ciclo atual (última tentativa desde
-- ciclo_iniciado_em)
create or replace function public.caderno_situacao(p_uid uuid, p_caderno uuid)
returns table (questao_id text, materia text, manual boolean, respondida boolean, acertou boolean)
language sql stable security definer set search_path = '' as $$
  select i.questao_id, coalesce(nullif(q.materia, ''), 'Sem matéria'), i.manual,
         t.correta is not null, coalesce(t.correta, false)
    from public.cadernos c
    cross join lateral public.caderno_ids(p_uid, c.id) i
    join public.questoes q on q.id = i.questao_id
    left join lateral (select tt.correta from public.tentativas tt
                        where tt.user_id = p_uid and tt.questao_id = i.questao_id
                          and tt.criada_em >= c.ciclo_iniciado_em
                        order by tt.criada_em desc, tt.id desc limit 1) t on true
   where c.id = p_caderno
$$;
revoke all on function public.caderno_situacao(uuid, uuid) from public, anon, authenticated;

-- caderno do próprio usuário (mesmo erro para "não existe" e "é de outra pessoa")
create or replace function public.caderno_meu(p_id uuid, p_travar boolean default false)
returns public.cadernos language plpgsql security definer set search_path = '' as $$
declare v public.cadernos%rowtype;
begin
  if auth.uid() is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  if p_travar then
    select * into v from public.cadernos where id = p_id and user_id = auth.uid() for update;
  else
    select * into v from public.cadernos where id = p_id and user_id = auth.uid();
  end if;
  if not found then raise exception 'Caderno não encontrado.' using errcode = 'P0001'; end if;
  return v;
end $$;
revoke all on function public.caderno_meu(uuid, boolean) from public, anon, authenticated;

-- dados públicos de um caderno (sem user_id e sem contador interno)
create or replace function public.caderno_json(c public.cadernos)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('id', c.id, 'nome', c.nome, 'descricao', c.descricao, 'filtros', c.filtros,
    'publico', c.publico, 'codigo', c.codigo, 'ciclo', c.ciclo, 'ciclo_iniciado_em', c.ciclo_iniciado_em,
    'criado_em', c.criado_em, 'atualizado_em', c.atualizado_em, 'n_manuais', c.n_manuais)
$$;
revoke all on function public.caderno_json(public.cadernos) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 4) RPCs
-- ---------------------------------------------------------------------
-- meus_cadernos: lista com progresso do ciclo atual (mais recentes primeiro)
create or replace function public.meus_cadernos()
returns table (id uuid, nome text, descricao text, filtros jsonb, publico boolean, codigo text,
               ciclo int, ciclo_iniciado_em timestamptz, criado_em timestamptz, atualizado_em timestamptz,
               n_manuais int, total int, respondidas int, acertos int)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  return query
  select c.id, c.nome, c.descricao, c.filtros, c.publico, c.codigo, c.ciclo, c.ciclo_iniciado_em,
         c.criado_em, c.atualizado_em, c.n_manuais,
         coalesce(s.total, 0), coalesce(s.respondidas, 0), coalesce(s.acertos, 0)
    from public.cadernos c
    left join lateral (select count(*)::int as total,
                              (count(*) filter (where x.respondida))::int as respondidas,
                              (count(*) filter (where x.acertou))::int as acertos
                         from public.caderno_situacao(v_uid, c.id) x) s on true
   where c.user_id = v_uid
   order by c.atualizado_em desc, c.id;
end $$;
revoke all on function public.meus_cadernos() from public, anon;
grant execute on function public.meus_cadernos() to authenticated;

-- salvar_caderno: p_id nulo cria; senão atualiza um caderno próprio.
-- p_filtros/p_publico nulos na edição mantêm o valor atual.
create or replace function public.salvar_caderno(p_id uuid default null, p_nome text default null,
  p_descricao text default null, p_filtros jsonb default null, p_publico boolean default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid  uuid := auth.uid();
  v_nome text := btrim(coalesce(p_nome, ''));
  v_desc text := btrim(coalesce(p_descricao, ''));
  v_f    jsonb;
  v      public.cadernos%rowtype;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  if char_length(v_nome) not between 1 and 120 then
    raise exception 'O nome do caderno deve ter de 1 a 120 caracteres.' using errcode = '22023';
  end if;
  if char_length(v_desc) > 1000 then
    raise exception 'A descrição pode ter no máximo 1000 caracteres.' using errcode = '22023';
  end if;
  if p_filtros is not null then v_f := public.caderno_normalizar_filtros(p_filtros); end if;
  if p_id is null then
    insert into public.cadernos (user_id, nome, descricao, filtros, publico)
    values (v_uid, v_nome, v_desc, coalesce(v_f, '{}'::jsonb), coalesce(p_publico, false))
    returning * into v;
  else
    perform public.caderno_meu(p_id, true);
    update public.cadernos c set nome = v_nome, descricao = v_desc,
           filtros = coalesce(v_f, c.filtros), publico = coalesce(p_publico, c.publico), atualizado_em = now()
     where c.id = p_id and c.user_id = v_uid
    returning * into v;
  end if;
  return public.caderno_json(v);
end $$;
revoke all on function public.salvar_caderno(uuid, text, text, jsonb, boolean) from public, anon;
grant execute on function public.salvar_caderno(uuid, text, text, jsonb, boolean) to authenticated;

create or replace function public.excluir_caderno(p_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  perform public.caderno_meu(p_id, true);
  delete from public.cadernos where id = p_id and user_id = auth.uid();
  return true;
end $$;
revoke all on function public.excluir_caderno(uuid) from public, anon;
grant execute on function public.excluir_caderno(uuid) to authenticated;

-- adicionar_ao_caderno: até 500 ids por chamada; ignora repetidas e as que
-- quem chama não enxerga (rascunho, em revisão, de outra pessoa, inexistente)
create or replace function public.adicionar_ao_caderno(p_caderno uuid, p_questoes text[])
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v     public.cadernos%rowtype;
  v_pos int;
  v_n   int;
  v_pedidas int;
begin
  v := public.caderno_meu(p_caderno, true);
  v_pedidas := coalesce(cardinality(p_questoes), 0);
  if v_pedidas > 500 then
    raise exception 'Envie no máximo 500 questões por vez.' using errcode = '22023';
  end if;
  select coalesce(max(posicao), 0) into v_pos from public.caderno_questoes where caderno_id = v.id;
  with novas as (
    select x.id, min(x.ord) as ord
      from unnest(coalesce(p_questoes, '{}'::text[])) with ordinality as x(id, ord)
      join public.questoes q on q.id = x.id
     where (q.dono is null and q.situacao not in ('rascunho', 'em_revisao')) or q.dono = v_uid
     group by x.id
  ), ins as (
    insert into public.caderno_questoes (caderno_id, questao_id, posicao)
    select v.id, n.id, v_pos + row_number() over (order by n.ord)::int from novas n
    on conflict (caderno_id, questao_id) do nothing
    returning 1
  )
  select count(*) into v_n from ins;
  update public.cadernos set atualizado_em = now() where id = v.id returning * into v;
  return jsonb_build_object('adicionadas', v_n, 'ignoradas', v_pedidas - v_n, 'n_manuais', v.n_manuais);
end $$;
revoke all on function public.adicionar_ao_caderno(uuid, text[]) from public, anon;
grant execute on function public.adicionar_ao_caderno(uuid, text[]) to authenticated;

create or replace function public.remover_do_caderno(p_caderno uuid, p_questao text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_ok boolean;
begin
  perform public.caderno_meu(p_caderno, true);
  delete from public.caderno_questoes where caderno_id = p_caderno and questao_id = p_questao;
  v_ok := found;
  if v_ok then update public.cadernos set atualizado_em = now() where id = p_caderno; end if;
  return v_ok;
end $$;
revoke all on function public.remover_do_caderno(uuid, text) from public, anon;
grant execute on function public.remover_do_caderno(uuid, text) to authenticated;

-- duplicar_caderno: um caderno próprio (p_id) ou um público (p_codigo).
-- Copia nome, descrição, filtros e as questões escolhidas que quem chama
-- enxerga (nunca as questões particulares do dono original). A cópia é
-- privada e começa no ciclo 1.
create or replace function public.duplicar_caderno(p_id uuid default null, p_codigo text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  o     public.cadernos%rowtype;
  v     public.cadernos%rowtype;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  if p_id is not null then
    o := public.caderno_meu(p_id);
  else
    select * into o from public.cadernos c
     where c.codigo = btrim(coalesce(p_codigo, '')) and (c.publico or c.user_id = v_uid);
    if not found then raise exception 'Caderno não encontrado.' using errcode = 'P0001'; end if;
  end if;
  insert into public.cadernos (user_id, nome, descricao, filtros)
  values (v_uid, pg_catalog.left(case when o.user_id = v_uid then o.nome || ' (cópia)' else o.nome end, 120),
          o.descricao, o.filtros)
  returning * into v;
  insert into public.caderno_questoes (caderno_id, questao_id, posicao)
  select v.id, cq.questao_id, cq.posicao
    from public.caderno_questoes cq join public.questoes q on q.id = cq.questao_id
   where cq.caderno_id = o.id
     and ((q.dono is null and q.situacao not in ('rascunho', 'em_revisao')) or q.dono = v_uid)
   order by cq.posicao
   limit 5000;
  select * into v from public.cadernos where id = v.id;
  return public.caderno_json(v);
end $$;
revoke all on function public.duplicar_caderno(uuid, text) from public, anon;
grant execute on function public.duplicar_caderno(uuid, text) to authenticated;

-- reiniciar_caderno: novo ciclo; tentativas antigas ficam (só deixam de
-- contar no progresso do caderno)
create or replace function public.reiniciar_caderno(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v public.cadernos%rowtype;
begin
  perform public.caderno_meu(p_id, true);
  update public.cadernos set ciclo = ciclo + 1, ciclo_iniciado_em = now(), atualizado_em = now()
   where id = p_id and user_id = auth.uid()
  returning * into v;
  return public.caderno_json(v);
end $$;
revoke all on function public.reiniciar_caderno(uuid) from public, anon;
grant execute on function public.reiniciar_caderno(uuid) to authenticated;

-- questoes_do_caderno: mesmas colunas e regras de buscar_questoes (gabarito e
-- comentário só depois de responder, salvo questão própria), mesma ordem e
-- cursor ("ordem:id"), mais: manual (escolhida à mão), respondida_ciclo e
-- acertou_ciclo (última tentativa do ciclo atual).
create or replace function public.questoes_do_caderno(p_id uuid, p_cursor text default null, p_limite int default 20)
returns table (
  id text, src text, area text, banca text, orgao text, ano int, cargo text, prova text, num text,
  materia text, tipo text, ctx text, enun text, alts jsonb, gab text, img text[], fonte text, obs text,
  ordem int, situacao text, marcada text, acertou boolean, acertos int, erros int,
  respondida_em timestamptz, favorita boolean, proximo_cursor text,
  manual boolean, respondida_ciclo boolean, acertou_ciclo boolean
)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  v_uid   uuid := auth.uid();
  v_lim   int := least(greatest(coalesce(p_limite, 20), 1), 50);
  v_co    int;
  v_ci    text;
  v_tem_c boolean := nullif(p_cursor, '') is not null;
  c       public.cadernos%rowtype;
begin
  c := public.caderno_meu(p_id);
  if v_tem_c then
    if position(':' in p_cursor) = 0 or split_part(p_cursor, ':', 1) !~ '^-?\d{0,9}$' then
      raise exception 'Cursor inválido.' using errcode = '22023';
    end if;
    v_co := nullif(split_part(p_cursor, ':', 1), '')::int;
    v_ci := substr(p_cursor, position(':' in p_cursor) + 1);
  end if;
  return query
  select q.id, q.src, q.area, q.banca, q.orgao, q.ano, q.cargo, q.prova, q.num, q.materia, q.tipo,
         q.ctx, q.enun, q.alts,
         case when q.dono = v_uid or r.questao_id is not null then q.gab end,
         q.img, q.fonte,
         case when q.dono = v_uid or r.questao_id is not null then q.obs end,
         q.ordem, q.situacao, r.marcada, r.acertou, r.acertos, r.erros, r.respondida_em,
         exists (select 1 from public.favoritos fv where fv.user_id = v_uid and fv.questao_id = q.id),
         coalesce(q.ordem::text, '') || ':' || q.id,
         i.manual, t.correta is not null, coalesce(t.correta, false)
    from public.caderno_ids(v_uid, c.id) i
    join public.questoes q on q.id = i.questao_id
    left join public.respostas r on r.user_id = v_uid and r.questao_id = q.id
    left join lateral (select tt.correta from public.tentativas tt
                        where tt.user_id = v_uid and tt.questao_id = q.id and tt.criada_em >= c.ciclo_iniciado_em
                        order by tt.criada_em desc, tt.id desc limit 1) t on true
   where (not v_tem_c
          or (v_co is not null and (q.ordem > v_co or (q.ordem = v_co and q.id > v_ci) or q.ordem is null))
          or (v_co is null and q.ordem is null and q.id > v_ci))
   order by q.ordem asc nulls last, q.id asc
   limit v_lim;
end $$;
revoke all on function public.questoes_do_caderno(uuid, text, int) from public, anon;
grant execute on function public.questoes_do_caderno(uuid, text, int) to authenticated;

-- progresso_caderno: total, respondidas e acertos no ciclo atual, por matéria
create or replace function public.progresso_caderno(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  c     public.cadernos%rowtype;
  v_out jsonb;
begin
  c := public.caderno_meu(p_id);
  with s as (select * from public.caderno_situacao(v_uid, c.id))
  select jsonb_build_object(
    'caderno_id', c.id, 'ciclo', c.ciclo, 'ciclo_iniciado_em', c.ciclo_iniciado_em,
    'total', (select count(*) from s),
    'manuais', (select count(*) from s where s.manual),
    'respondidas', (select count(*) from s where s.respondida),
    'acertos', (select count(*) from s where s.acertou),
    'por_materia', coalesce((select jsonb_agg(jsonb_build_object('materia', m.materia, 'total', m.total,
                                       'respondidas', m.respondidas, 'acertos', m.acertos) order by m.total desc, m.materia)
                               from (select s.materia, count(*) as total, count(*) filter (where s.respondida) as respondidas,
                                            count(*) filter (where s.acertou) as acertos
                                       from s group by s.materia) m), '[]'::jsonb))
    into v_out;
  return v_out;
end $$;
revoke all on function public.progresso_caderno(uuid) from public, anon;
grant execute on function public.progresso_caderno(uuid) to authenticated;

-- caderno_publico: metadados de um caderno público pelo código (sem dono,
-- sem e-mail). total = quantas questões quem abre teria ao duplicar.
create or replace function public.caderno_publico(p_codigo text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  c     public.cadernos%rowtype;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  select * into c from public.cadernos x where x.codigo = btrim(coalesce(p_codigo, '')) and x.publico;
  if not found then raise exception 'Caderno não encontrado ou não é público.' using errcode = 'P0001'; end if;
  return jsonb_build_object('nome', c.nome, 'descricao', c.descricao, 'filtros', c.filtros, 'codigo', c.codigo,
    'criado_em', c.criado_em, 'atualizado_em', c.atualizado_em,
    'meu', c.user_id = v_uid,
    'total', (select count(*) from public.caderno_ids(v_uid, c.id)),
    'manuais', (select count(*) from public.caderno_ids(v_uid, c.id) i where i.manual));
end $$;
revoke all on function public.caderno_publico(text) from public, anon;
grant execute on function public.caderno_publico(text) to authenticated;
