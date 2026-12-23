-- =====================================================================
-- Fase 2 · Sprint 8 · Migração 0027 — desempenho por edital
-- Rodar DEPOIS da 0012 e da 0018. Pode rodar de novo; não grava nada.
--
-- As respostas não guardam para qual edital a pessoa estudava. O recorte é pelas
-- MATÉRIAS: contam as questões, de todo o histórico, cuja matéria é uma das
-- disciplinas do edital. Assim vale também para o que já foi respondido, e uma
-- questão de matéria comum a dois editais conta nos dois.
--
-- Como a disciplina do edital encontra a matéria do banco (sem acento e sem
-- maiúsculas): mesmo nome, ou nome antigo da matéria; ou, em "A e B", "A, B" e
-- "A/B", o nome de uma das partes; "Noções de", "Fundamentos de" e parecidos são
-- ignorados. Sem nome igual, a disciplina volta em "sem_correspondencia".
--
--  1. desempenho_calcular (interna): o cálculo da 0012, com filtro de matérias.
--  2. meu_desempenho: o mesmo de antes, agora chamando a 1.
--  3. meu_desempenho_edital(p_disciplinas, p_de, p_ate): a 1 com o recorte, mais
--     {"edital": {"materias": [...], "sem_correspondencia": [...]}}.
-- =====================================================================

create or replace function public.desempenho_calcular(p_de date, p_ate date, p_disciplinas int[])
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid   uuid := auth.uid();
  v_tz    constant text := 'America/Sao_Paulo';
  v_teto  constant int := 600000;          -- 10 min por tentativa
  v_min   constant int := 10;              -- amostra mínima (1ªs tentativas)
  v_hoje  date := (now() at time zone 'America/Sao_Paulo')::date;
  v_ate   date;
  v_de    date;
  v_len   int;
  v_pde   date;
  v_pate  date;
  v_cal   date;
  v_res   jsonb;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  v_ate := coalesce(p_ate, v_hoje);
  v_de  := coalesce(p_de, v_ate - 29);
  if v_de > v_ate then raise exception 'Período inválido: início depois do fim.' using errcode = '22023'; end if;
  v_len := v_ate - v_de + 1;
  if v_len > 731 then raise exception 'Período máximo: 2 anos.' using errcode = '22023'; end if;
  v_pate := v_de - 1;
  v_pde  := v_de - v_len;
  v_cal  := v_ate - 118;                   -- calendário: 17 semanas terminando no fim do período

  with base as materialized (
    select t.questao_id, t.correta,
           case when t.tempo_ms is not null then least(t.tempo_ms, v_teto) end as tempo_ms,  -- least() ignora null
           (t.criada_em at time zone v_tz)::date as dia,
           (row_number() over w = 1
             and coalesce(r.acertos + r.erros, 0) <= count(*) over (partition by t.questao_id)) as primeira
      from public.tentativas t
      left join public.respostas r on r.user_id = v_uid and r.questao_id = t.questao_id
     where t.user_id = v_uid
       and (p_disciplinas is null or exists (select 1 from public.questoes f where f.id = t.questao_id and f.disciplina_id = any (p_disciplinas)))
    window w as (partition by t.questao_id order by t.criada_em, t.id)
  ),
  per as materialized (
    select b.*, coalesce(nullif(btrim(q.materia), ''), '(sem matéria)') as materia,
                coalesce(nullif(btrim(q.banca), ''), '(sem banca)')     as banca,
                coalesce(nullif(btrim(q.area), ''), '(sem área)')       as area
      from base b left join public.questoes q on q.id = b.questao_id
     where b.dia between v_de and v_ate
  ),
  tot as (
    select count(*) as n, count(distinct questao_id) as qu,
           count(*) filter (where correta) as ac,
           count(*) filter (where primeira) as n1,
           count(*) filter (where primeira and correta) as ac1,
           count(*) filter (where not primeira) as nr,
           count(*) filter (where not primeira and correta) as acr,
           count(tempo_ms) as nt,
           avg(tempo_ms) as tmed,
           percentile_cont(0.5) within group (order by tempo_ms) as tmediana,
           coalesce(sum(tempo_ms), 0) as tsum
      from per
  ),
  ant as (
    select count(*) as n, count(distinct questao_id) as qu,
           count(*) filter (where correta) as ac,
           count(*) filter (where primeira) as n1,
           count(*) filter (where primeira and correta) as ac1
      from base where dia between v_pde and v_pate
  ),
  dias as (                                 -- dias estudados (todo o histórico)
    select distinct dia from base
  ),
  ilhas as (
    select min(dia) as ini, max(dia) as fim, count(*) as len
      from (select dia, dia - (row_number() over (order by dia))::int as g from dias) s
     group by g
  ),
  grupos as (
    select dim, nome, count(*) as n, count(distinct questao_id) as qu,
           count(*) filter (where correta) as ac,
           count(*) filter (where primeira) as n1,
           count(*) filter (where primeira and correta) as ac1
      from per
     cross join lateral (values ('materia', per.materia), ('banca', per.banca), ('area', per.area)) v(dim, nome)
     group by dim, nome
  ),
  grupos_j as (
    select dim, jsonb_agg(jsonb_build_object(
             'nome', nome, 'n', n, 'questoes', qu, 'acertos', ac,
             'taxa_geral', round(ac::numeric / nullif(n, 0), 4),
             'primeiras', n1, 'acertos_primeira', ac1,
             'taxa_primeira', round(ac1::numeric / nullif(n1, 0), 4),
             'ic95_primeira', to_jsonb(public.desempenho_wilson(ac1, n1)),
             'amostra_pequena', n1 < v_min)
           order by (ac1::numeric / nullif(n1, 0)) asc nulls last, n desc, nome) as itens
      from (select g.*, row_number() over (partition by dim order by n desc, nome) as pos from grupos g) g
     where pos <= 100                       -- no máximo 100 grupos por dimensão (os de mais tentativas)
     group by dim
  )
  select jsonb_build_object(
    'versao', 1,
    'fuso', v_tz,
    'teto_tempo_ms', v_teto,
    'amostra_minima', v_min,
    'hoje', v_hoje,
    'periodo', jsonb_build_object('de', v_de, 'ate', v_ate, 'dias', v_len),
    'totais', (select jsonb_build_object(
        'tentativas', n, 'questoes_unicas', qu, 'acertos', ac, 'erros', n - ac,
        'taxa_acerto', round(ac::numeric / nullif(n, 0), 4),
        'primeira', jsonb_build_object('n', n1, 'acertos', ac1,
                      'taxa', round(ac1::numeric / nullif(n1, 0), 4),
                      'ic95', to_jsonb(public.desempenho_wilson(ac1, n1))),
        'repeticao', jsonb_build_object('n', nr, 'acertos', acr,
                      'taxa', round(acr::numeric / nullif(nr, 0), 4),
                      'ic95', to_jsonb(public.desempenho_wilson(acr, nr))),
        'tempo', jsonb_build_object('n_com_tempo', nt,
                      'medio_ms', round(tmed)::bigint, 'mediana_ms', round(tmediana::numeric)::bigint),
        'horas_estudo', round(tsum / 3600000.0, 2)) from tot),
    'estado_atual', (select jsonb_build_object(
        'questoes_respondidas', count(*),
        'ultima_certa', count(*) filter (where r.acertou),
        'ultima_errada', count(*) filter (where not r.acertou))
        from public.respostas r where r.user_id = v_uid
       and (p_disciplinas is null or exists (select 1 from public.questoes f where f.id = r.questao_id and f.disciplina_id = any (p_disciplinas)))),
    'por_dia', coalesce((select jsonb_agg(jsonb_build_object(
        'dia', dia, 'tentativas', n, 'acertos', ac, 'primeiras', n1, 'acertos_primeira', ac1,
        'taxa_primeira', round(ac1::numeric / nullif(n1, 0), 4)) order by dia)
        from (select dia, count(*) n, count(*) filter (where correta) ac,
                     count(*) filter (where primeira) n1, count(*) filter (where primeira and correta) ac1
                from per group by dia) d), '[]'::jsonb),
    'calendario', jsonb_build_object('de', v_cal, 'ate', v_ate,
        'dias', coalesce((select jsonb_agg(jsonb_build_object('dia', dia, 'n', n) order by dia)
                            from (select dia, count(*) n from base where dia between v_cal and v_ate group by dia) c),
                         '[]'::jsonb)),
    'por_materia', coalesce((select itens from grupos_j where dim = 'materia'), '[]'::jsonb),
    'por_banca',   coalesce((select itens from grupos_j where dim = 'banca'), '[]'::jsonb),
    'por_area',    coalesce((select itens from grupos_j where dim = 'area'), '[]'::jsonb),
    'sequencia', jsonb_build_object(
        'atual', coalesce((select len from ilhas where fim >= v_hoje - 1 and ini <= v_hoje), 0),
        'maior', coalesce((select max(len) from ilhas), 0),
        'estudou_hoje', exists (select 1 from dias where dia = v_hoje),
        'dias_estudados_30', (select count(*) from dias where dia between v_hoje - 29 and v_hoje)),
    'comparacao', (select jsonb_build_object(
        'anterior', jsonb_build_object('de', v_pde, 'ate', v_pate,
            'tentativas', a.n, 'questoes_unicas', a.qu, 'acertos', a.ac,
            'taxa_acerto', round(a.ac::numeric / nullif(a.n, 0), 4),
            'primeiras', a.n1, 'taxa_primeira', round(a.ac1::numeric / nullif(a.n1, 0), 4)),
        'atual', jsonb_build_object('de', v_de, 'ate', v_ate,
            'tentativas', t.n, 'questoes_unicas', t.qu, 'acertos', t.ac,
            'taxa_acerto', round(t.ac::numeric / nullif(t.n, 0), 4),
            'primeiras', t.n1, 'taxa_primeira', round(t.ac1::numeric / nullif(t.n1, 0), 4)),
        'delta', jsonb_build_object(
            'tentativas', t.n - a.n,
            'taxa_acerto_pp', round(100 * (t.ac::numeric / nullif(t.n, 0) - a.ac::numeric / nullif(a.n, 0)), 1),
            'taxa_primeira_pp', round(100 * (t.ac1::numeric / nullif(t.n1, 0) - a.ac1::numeric / nullif(a.n1, 0)), 1)))
        from tot t, ant a)
  ) into v_res;
  return v_res;
end $$;
revoke all on function public.desempenho_calcular(date, date, int[]) from public, anon, authenticated;

create or replace function public.meu_desempenho(p_de date default null, p_ate date default null)
returns jsonb language sql stable security definer set search_path = '' as $$
  select public.desempenho_calcular(p_de, p_ate, null)
$$;
revoke all on function public.meu_desempenho(date, date) from public, anon;
grant execute on function public.meu_desempenho(date, date) to authenticated;

create or replace function public.meu_desempenho_edital(p_disciplinas text[], p_de date default null, p_ate date default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_ids int[]; v_edital jsonb;
begin
  if auth.uid() is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  if p_disciplinas is null or cardinality(p_disciplinas) > 200 then
    raise exception 'Envie de 0 a 200 disciplinas.' using errcode = '22023';
  end if;
  with nomes as (
    select x.n, left(btrim(x.nome), 200) as nome, public.taxo_norm(left(x.nome, 200)) as norm
      from unnest(p_disciplinas) with ordinality x(nome, n) where btrim(coalesce(x.nome, '')) <> ''
  ), partes as (
    select n, norm as parte from nomes
    union select n, p from nomes, regexp_split_to_table(norm, '\s*[,;/+]\s*|\s+e\s+|\s+[-–]\s+') p
  ), limpas as (
    select n, parte from partes
    union select n, regexp_replace(parte, '^(nocoes|fundamentos|conhecimentos|introducao|topicos)( gerais| basicas| basicos)? (de|do|da|dos|das|em|a|ao|sobre) ', '') from partes
  ), conhecidas as (
    select d.id, d.nome_norm from public.disciplinas d where d.mesclada_em is null
    union select a.disciplina_id, a.nome_norm from public.disciplinas_apelidos a
  ), achadas as (
    select distinct l.n, c.id from limpas l join conhecidas c on c.nome_norm = l.parte
  )
  select coalesce((select array_agg(distinct a.id) from achadas a), '{}'),
         jsonb_build_object(
           'materias', coalesce((select jsonb_agg(d.nome order by d.nome) from (select distinct x.nome from public.disciplinas x where x.id in (select a.id from achadas a)) d), '[]'::jsonb),
           'sem_correspondencia', coalesce((select jsonb_agg(o.nome order by o.n) from nomes o where not exists (select 1 from achadas a where a.n = o.n)), '[]'::jsonb))
    into v_ids, v_edital;
  return public.desempenho_calcular(p_de, p_ate, v_ids) || jsonb_build_object('edital', v_edital);
end $$;
revoke all on function public.meu_desempenho_edital(text[], date, date) from public, anon;
grant execute on function public.meu_desempenho_edital(text[], date, date) to authenticated;
