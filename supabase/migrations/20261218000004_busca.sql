-- =====================================================================
-- Fase 1 · Sprint 2 · Migração 0004 — busca no servidor (somente aditiva)
-- Rodar DEPOIS da 0003 e DEPOIS de publicar o site novo (o site antigo
-- baixava o banco inteiro por select e deixaria de ver as questões oficiais).
-- Pode rodar de novo sem perder dados. Não apaga tabelas, colunas nem linhas.
--
-- O que faz:
--  1. Busca em português sem acento: configuração de texto
--     public.pt_sem_acento (portuguese + unaccent), função imutável
--     public.questao_tsv() e índice GIN sobre enunciado + texto-base +
--     alternativas. Índices btree para os filtros e para a paginação.
--  2. RPC buscar_questoes(filtros, cursor, limite): só questões oficiais +
--     as do próprio usuário, paginação por cursor (ordem nulls last, id),
--     SEM gabarito/comentário enquanto o usuário não respondeu a questão
--     (questão própria sempre mostra). Traz junto a resposta do usuário e
--     se é favorita.
--  3. RPC contar_questoes(filtros) e opcoes_filtros() (valores dos filtros,
--     com totais e desempenho do usuário por grupo).
--  4. Fecha S-01: select direto em questoes passa a devolver só as questões
--     do próprio usuário (administrador continua vendo tudo). As oficiais
--     ficam acessíveis só pelas RPCs. responder() e sincronizar_respostas()
--     são security definer e continuam funcionando.
--
-- Atenção: rodar 01_estrutura.sql de novo recria a política antiga
-- ("ler questoes", aberta). Depois dele, rode de novo as migrações.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) Busca textual
-- ---------------------------------------------------------------------
create schema if not exists extensions;
create extension if not exists unaccent with schema extensions;

-- configuração "portuguese" que tira acentos antes do radical
do $$ begin
  create text search configuration public.pt_sem_acento (copy = pg_catalog.portuguese);
exception when unique_violation or duplicate_object then null; end $$;
-- o dicionário unaccent fica no schema onde a extensão estiver instalada
-- (extensions no Supabase; projetos antigos podem tê-la em public)
do $$
declare v_schema text;
begin
  select n.nspname into v_schema from pg_catalog.pg_extension e
    join pg_catalog.pg_namespace n on n.oid = e.extnamespace where e.extname = 'unaccent';
  execute format('alter text search configuration public.pt_sem_acento
                    alter mapping for hword, hword_part, word with %I.unaccent, pg_catalog.portuguese_stem', v_schema);
end $$;

-- texto pesquisável da questão: texto-base + enunciado + alternativas (só os textos, sem as letras)
create or replace function public.questao_tsv(p_ctx text, p_enun text, p_alts jsonb)
returns tsvector language sql immutable parallel safe set search_path = '' as $$
  select pg_catalog.to_tsvector('public.pt_sem_acento'::pg_catalog.regconfig,
           coalesce(p_ctx, '') || ' ' || coalesce(p_enun, '') || ' ' ||
           coalesce(case when pg_catalog.jsonb_typeof(p_alts) = 'object'
                         then (select pg_catalog.string_agg(v.value, ' ') from pg_catalog.jsonb_each_text(p_alts) v) end, ''))
$$;
revoke all on function public.questao_tsv(text, text, jsonb) from public, anon;
grant execute on function public.questao_tsv(text, text, jsonb) to authenticated;

-- consulta de prefixo: cada palavra digitada vira "radical:*" (tudo com E).
-- "transfor" encontra "transformador"; acentos e maiúsculas não importam.
create or replace function public.questao_tsquery(p_texto text)
returns tsquery language sql immutable parallel safe set search_path = '' as $$
  select case when count(*) = 0 then null
              else pg_catalog.to_tsquery('simple', pg_catalog.string_agg(pg_catalog.quote_literal(l) || ':*', ' & ')) end
  from pg_catalog.unnest(pg_catalog.tsvector_to_array(
         pg_catalog.to_tsvector('public.pt_sem_acento'::pg_catalog.regconfig, pg_catalog.left(coalesce(p_texto, ''), 200)))) as l
$$;
revoke all on function public.questao_tsquery(text) from public, anon;
grant execute on function public.questao_tsquery(text) to authenticated;

create index if not exists questoes_busca_idx on public.questoes
  using gin (public.questao_tsv(ctx, enun, alts));
-- filtros e paginação (área+matéria já existe: questoes_materia_idx)
create index if not exists questoes_ordem_idx on public.questoes (ordem asc nulls last, id);
create index if not exists questoes_banca_idx on public.questoes (banca);
create index if not exists questoes_prova_idx on public.questoes (prova);
create index if not exists questoes_ano_idx   on public.questoes (ano);
create index if not exists questoes_tipo_idx  on public.questoes (tipo);
-- pg_trgm não foi usado: a busca por radical com prefixo cobre o caso de uso
-- (digitar parte da palavra) sem um segundo índice grande.

-- ---------------------------------------------------------------------
-- 2) Leitura dos filtros (uso interno das RPCs)
-- ---------------------------------------------------------------------
-- Filtros aceitos (todos opcionais; vazio = não filtra):
--   area, banca, prova, materia (texto exato), ano (número), tipo ('ME'|'CE'),
--   src ('oficial'|'minha'), texto (busca), status ('respondidas',
--   'nao_respondidas','acertadas','erradas'), favoritas (true).
create or replace function public.filtro_questoes_txt(p_filtros jsonb, p_campo text)
returns text language sql immutable set search_path = '' as $$
  select nullif(pg_catalog.btrim(p_filtros ->> p_campo), '')
$$;
revoke all on function public.filtro_questoes_txt(jsonb, text) from public, anon, authenticated;

create or replace function public.validar_filtros_questoes(p_filtros jsonb)
returns jsonb language plpgsql immutable set search_path = '' as $$
declare f jsonb := coalesce(p_filtros, '{}'::jsonb);
begin
  if jsonb_typeof(f) <> 'object' then
    raise exception 'Filtros inválidos.' using errcode = '22023';
  end if;
  if public.filtro_questoes_txt(f, 'ano') is not null and public.filtro_questoes_txt(f, 'ano') !~ '^\d{4}$' then
    raise exception 'Ano inválido.' using errcode = '22023';
  end if;
  if coalesce(public.filtro_questoes_txt(f, 'tipo'), 'ME') not in ('ME', 'CE')
     or coalesce(public.filtro_questoes_txt(f, 'src'), 'oficial') not in ('oficial', 'minha')
     or coalesce(public.filtro_questoes_txt(f, 'status'), 'todas')
          not in ('todas', 'respondidas', 'nao_respondidas', 'acertadas', 'erradas')
     or coalesce(jsonb_typeof(f -> 'favoritas'), 'null') not in ('boolean', 'null') then
    raise exception 'Filtro inválido.' using errcode = '22023';
  end if;
  return f;
end $$;
revoke all on function public.validar_filtros_questoes(jsonb) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 3) RPC buscar_questoes
-- ---------------------------------------------------------------------
-- Cursor: texto "ordem:id" da última linha recebida (ordem vazia = sem ordem).
-- Cada linha traz proximo_cursor; para a página seguinte, envie o da última.
create or replace function public.buscar_questoes(p_filtros jsonb default '{}', p_cursor text default null, p_limite int default 20)
returns table (
  id text, src text, area text, banca text, orgao text, ano int, cargo text, prova text, num text,
  materia text, tipo text, ctx text, enun text, alts jsonb, gab text, img text[], fonte text, obs text,
  ordem int, situacao text, marcada text, acertou boolean, acertos int, erros int,
  respondida_em timestamptz, favorita boolean, proximo_cursor text
)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  v_uid    uuid := auth.uid();
  f        jsonb;
  v_lim    int := least(greatest(coalesce(p_limite, 20), 1), 50);
  v_co     int;            -- ordem do cursor (null = cursor já está nas sem ordem)
  v_ci     text;           -- id do cursor
  v_tem_c  boolean := nullif(p_cursor, '') is not null;
  v_tsq    tsquery;
  v_status text;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  f := public.validar_filtros_questoes(p_filtros);
  if v_tem_c then
    if position(':' in p_cursor) = 0 or split_part(p_cursor, ':', 1) !~ '^-?\d{0,9}$' then
      raise exception 'Cursor inválido.' using errcode = '22023';
    end if;
    v_co := nullif(split_part(p_cursor, ':', 1), '')::int;
    v_ci := substr(p_cursor, position(':' in p_cursor) + 1);
  end if;
  v_tsq := public.questao_tsquery(public.filtro_questoes_txt(f, 'texto'));
  v_status := coalesce(public.filtro_questoes_txt(f, 'status'), 'todas');

  return query
  select q.id, q.src, q.area, q.banca, q.orgao, q.ano, q.cargo, q.prova, q.num, q.materia, q.tipo,
         q.ctx, q.enun, q.alts,
         case when q.dono = v_uid or r.questao_id is not null then q.gab end,
         q.img, q.fonte,
         case when q.dono = v_uid or r.questao_id is not null then q.obs end,
         q.ordem, q.situacao, r.marcada, r.acertou, r.acertos, r.erros, r.respondida_em,
         exists (select 1 from public.favoritos fv where fv.user_id = v_uid and fv.questao_id = q.id),
         coalesce(q.ordem::text, '') || ':' || q.id
  from public.questoes q
  left join public.respostas r on r.user_id = v_uid and r.questao_id = q.id
  where ((q.dono is null and q.situacao not in ('rascunho', 'em_revisao')) or q.dono = v_uid)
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
         or exists (select 1 from public.favoritos fv where fv.user_id = v_uid and fv.questao_id = q.id))
    -- paginação por cursor: depois de (v_co, v_ci) na ordem "ordem nulls last, id"
    and (not v_tem_c
         or (v_co is not null and (q.ordem > v_co or (q.ordem = v_co and q.id > v_ci) or q.ordem is null))
         or (v_co is null and q.ordem is null and q.id > v_ci))
  order by q.ordem asc nulls last, q.id asc
  limit v_lim;
end $$;
revoke all on function public.buscar_questoes(jsonb, text, int) from public, anon;
grant execute on function public.buscar_questoes(jsonb, text, int) to authenticated;

-- total de questões com os mesmos filtros (mesmas regras de visibilidade)
create or replace function public.contar_questoes(p_filtros jsonb default '{}')
returns int language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid    uuid := auth.uid();
  f        jsonb;
  v_tsq    tsquery;
  v_status text;
  v_n      int;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  f := public.validar_filtros_questoes(p_filtros);
  v_tsq := public.questao_tsquery(public.filtro_questoes_txt(f, 'texto'));
  v_status := coalesce(public.filtro_questoes_txt(f, 'status'), 'todas');
  select count(*) into v_n
  from public.questoes q
  left join public.respostas r on r.user_id = v_uid and r.questao_id = q.id
  where ((q.dono is null and q.situacao not in ('rascunho', 'em_revisao')) or q.dono = v_uid)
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
         or exists (select 1 from public.favoritos fv where fv.user_id = v_uid and fv.questao_id = q.id));
  return v_n;
end $$;
revoke all on function public.contar_questoes(jsonb) from public, anon;
grant execute on function public.contar_questoes(jsonb) to authenticated;

-- valores para os filtros: uma linha por combinação visível ao usuário, com
-- total de questões e quantas ele respondeu/acertou (o site monta as listas,
-- os contadores em cascata e o "desempenho por matéria" a partir disso)
create or replace function public.opcoes_filtros()
returns table (src text, area text, banca text, prova text, materia text, ano int, tipo text,
               total int, respondidas int, acertadas int)
language sql stable security definer set search_path = '' as $$
  select q.src, q.area, q.banca, q.prova, q.materia, q.ano, q.tipo,
         count(*)::int, count(r.questao_id)::int, count(*) filter (where r.acertou)::int
  from public.questoes q
  left join public.respostas r on r.user_id = auth.uid() and r.questao_id = q.id
  where auth.uid() is not null
    and ((q.dono is null and q.situacao not in ('rascunho', 'em_revisao')) or q.dono = auth.uid())
  group by q.src, q.area, q.banca, q.prova, q.materia, q.ano, q.tipo
  order by q.area, q.banca, q.prova, q.materia, q.ano, q.tipo
$$;
revoke all on function public.opcoes_filtros() from public, anon;
grant execute on function public.opcoes_filtros() to authenticated;

-- Imagens: a tabela imagens continua legível por select (figuras não contêm
-- o gabarito); o site passa a pedir só as da página atual (id=in.(...)).

-- ---------------------------------------------------------------------
-- 4) S-01: select direto só nas próprias questões (admin vê tudo)
-- ---------------------------------------------------------------------
-- Mesmo nome da política de 01_estrutura.sql, para haver uma só política de leitura.
drop policy if exists "ler questoes" on public.questoes;
create policy "ler questoes" on public.questoes for select to authenticated
  using (dono = (select auth.uid()) or (select public.tem_papel('admin')));
