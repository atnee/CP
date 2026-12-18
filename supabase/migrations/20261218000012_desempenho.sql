-- =====================================================================
-- Fase 1 · Sprint 4 · Migração 0012 — painel de desempenho (somente aditiva)
-- Rodar DEPOIS da 0002 (tabela tentativas). Não depende das outras.
-- Pode rodar de novo sem perder dados (só create or replace / if not exists).
--
-- O que faz:
--  1. desempenho_wilson(acertos, n) (interna): intervalo de Wilson 95%
--     para uma proporção — o painel mostra a incerteza das taxas.
--  2. meu_desempenho(p_de date, p_ate date): indicadores de quem chama,
--     calculados no servidor a partir de tentativas (histórico completo)
--     e respostas (estado mais recente). Datas em horário de Brasília
--     (America/Sao_Paulo), período inclusivo; padrão: últimos 30 dias.
--
-- Definições (as mesmas exibidas no site):
--  * 1ª tentativa: a tentativa mais antiga daquela questão em todo o
--    histórico da pessoa (não só no período). Se a questão já tinha
--    respostas antigas vindas do navegador (sincronizar_respostas, sem
--    registro em tentativas — o contador acertos+erros de respostas é maior
--    que o número de tentativas da questão), nenhuma tentativa dela conta
--    como 1ª: a pessoa já tinha visto a questão.
--  * Repetição: toda tentativa que não é 1ª.
--  * Taxa de acerto em 1ª tentativa = acertos em 1ª / nº de 1ªs — é a que
--    melhor estima o desempenho numa prova (questão nunca vista).
--  * Tempo: só tentativas com tempo_ms registrado; cada uma limitada a
--    10 minutos (teto_tempo_ms = 600000) para que uma aba esquecida aberta
--    não infle a média nem as horas. Horas de estudo = soma desses tempos.
--  * Amostra pequena: menos de 10 tentativas em 1ª naquele grupo.
--  * Sequência: dias seguidos (horário de Brasília) com pelo menos uma
--    tentativa. A atual conta até hoje, ou até ontem se ainda não houve
--    estudo hoje (não "quebra" de manhã cedo). Sempre sobre todo o histórico.
--  * Comparação: período anterior de mesmo tamanho, imediatamente antes.
--
-- Desempenho: uma única leitura das tentativas da pessoa pelo índice
-- tentativas_user_idx (user_id, criada_em desc), já criado na 0002; a CTE
-- base é materializada uma vez e todos os agregados saem dela. Testado com
-- 50 mil tentativas (ver supabase/tests/10_desempenho_test.sql).
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) Intervalo de Wilson 95% (z = 1,96). Devolve [inferior, superior]
--    arredondados em 4 casas, ou null quando n = 0.
-- ---------------------------------------------------------------------
create or replace function public.desempenho_wilson(p_acertos bigint, p_n bigint)
returns numeric[] language sql immutable set search_path = '' as $$
  select case when coalesce(p_n, 0) <= 0 then null else (
    select array[round(greatest(0, (c - m) / d)::numeric, 4), round(least(1, (c + m) / d)::numeric, 4)]
    from (select p + z * z / (2 * n)                                   as c,
                 z * sqrt(p * (1 - p) / n + z * z / (4 * n * n))        as m,
                 1 + z * z / n                                          as d
            from (select p_acertos::float8 / p_n as p, p_n::float8 as n, 1.96::float8 as z) s0) s1
  ) end
$$;
revoke all on function public.desempenho_wilson(bigint, bigint) from public, anon;
grant execute on function public.desempenho_wilson(bigint, bigint) to authenticated;

-- ---------------------------------------------------------------------
-- 2) meu_desempenho
-- ---------------------------------------------------------------------
create or replace function public.meu_desempenho(p_de date default null, p_ate date default null)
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
        from public.respostas r where r.user_id = v_uid),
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
revoke all on function public.meu_desempenho(date, date) from public, anon;
grant execute on function public.meu_desempenho(date, date) to authenticated;
