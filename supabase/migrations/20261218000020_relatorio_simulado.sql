-- =====================================================================
-- Fase 1 · Sprint 7 · Migração 0020 — relatório de simulado e comparação
-- entre tentativas (somente aditiva)
-- Rodar DEPOIS das migrações 0002–0018 (usa simulados/simulado_questoes da
-- 0014, consumir_cota da 0009, desempenho_wilson da 0012 e a taxonomia da
-- 0018). Pode rodar de novo sem perder dados. Não apaga nada.
--
-- O que faz:
--  1. simulados.grupo_id: id do PRIMEIRO simulado de uma série de tentativas.
--     Nulo = simulado avulso (todos os antigos) ou o próprio primeiro. O grupo
--     de um simulado é coalesce(grupo_id, id). Sem chave estrangeira de
--     propósito: se o primeiro sumir, as outras tentativas continuam ligadas
--     entre si. Só refazer_simulado grava a coluna, e toda leitura filtra
--     também pelo dono. exportar_meus_dados exporta a linha inteira, então a
--     coluna aparece sozinha na exportação.
--  2. simulado_cabecalho (0014) devolve também grupo_id: é por essa chave que o
--     site sabe que esta migração existe e mostra os botões novos.
--  3. refazer_simulado(p_id): nova tentativa de um simulado FINALIZADO, com as
--     mesmas questões, regra, pesos e duração.
--     · Ficam de fora as que não valem mais (excluídas ou, nas oficiais,
--       situacao <> 'ativa'); o retorno diz quantas saíram.
--     · Ordem: a mesma de criar_simulado — agrupadas por matéria e SORTEADAS de
--       novo dentro dela, para a pessoa não acertar pela posição.
--     · Pesos: se uma matéria foi renomeada ou unida depois da prova (0018), o
--       peso acompanha o nome novo (média pelas questões, como na 0018).
--     · Mesmos limites de criar_simulado: 30 por hora, 5 em andamento e a cota
--       'simulados_por_mes'. Se já há uma tentativa do grupo em andamento, ela
--       é devolvida (retomada = true) sem criar outra nem gastar cota.
--  4. relatorio_simulado(p_id, p_comparar): só do dono e só finalizado (em
--     andamento e abandonado são recusados, também em p_comparar). As outras
--     tentativas só entram depois de finalizadas; de uma em andamento sai
--     apenas a contagem. Não devolve o gabarito.
--
-- Leitura honesta: resumo e tentativas usam o resultado gravado na finalização.
-- A comparação questão a questão só usa as questões presentes nas duas
-- tentativas e corrige as duas com o gabarito ATUAL; anuladas ficam de fora.
--
-- Atenção: rodar de novo a 0014 recria simulado_cabecalho sem grupo_id. Depois
-- dela, rode esta de novo.
-- =====================================================================

alter table public.simulados add column if not exists grupo_id uuid;
create index if not exists simulados_grupo_idx on public.simulados (user_id, grupo_id) where grupo_id is not null;

create or replace function public.simulado_cabecalho(p_s public.simulados)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'id', p_s.id, 'titulo', p_s.titulo, 'status', p_s.status, 'filtros', p_s.filtros,
    'regra', p_s.regra, 'regra_nome', r.nome, 'penalidade', r.penalidade,
    'em_branco_permitido', r.em_branco_permitido, 'pesos', p_s.pesos, 'proporcional', p_s.proporcional,
    'quantidade', p_s.quantidade, 'duracao_min', p_s.duracao_min, 'iniciado_em', p_s.iniciado_em,
    'prazo_em', p_s.prazo_em, 'finalizado_em', p_s.finalizado_em, 'agora', now(), 'grupo_id', p_s.grupo_id)
  from public.regras_banca r where r.codigo = p_s.regra
$$;
revoke all on function public.simulado_cabecalho(public.simulados) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- Nova tentativa
-- ---------------------------------------------------------------------
create or replace function public.refazer_simulado(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid   uuid := auth.uid();
  v_s     public.simulados%rowtype;
  v_grupo uuid;
  v_aberto public.simulados%rowtype;
  v_ids   text[];
  v_n     int;
  v_pesos jsonb;
  v_novo  uuid;
begin
  v_s := public.simulado_do_usuario(p_id);
  if public.simulado_vencido(v_s) then
    perform public.simulado_finalizar(p_id);
    select * into v_s from public.simulados where id = p_id;
  end if;
  if v_s.status <> 'finalizado' then
    raise exception 'Só dá para refazer um simulado finalizado.' using errcode = '55000';
  end if;
  v_grupo := coalesce(v_s.grupo_id, v_s.id);
  -- a trava acima é só desta linha: duas abas refazendo tentativas diferentes do
  -- mesmo grupo entram uma de cada vez, para não criar (e cobrar) duas
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('refazer_simulado:' || v_grupo::text, 0));
  -- clique repetido ou outra aba: continua a tentativa que já está aberta
  select s.* into v_aberto from public.simulados s
   where s.user_id = v_uid and s.grupo_id = v_grupo and s.status = 'em_andamento' and not public.simulado_vencido(s)
   order by s.iniciado_em desc limit 1;
  if found then
    return jsonb_build_object('id', v_aberto.id, 'grupo_id', v_grupo, 'quantidade', v_aberto.quantidade,
                              'removidas', greatest(0, v_s.quantidade - v_aberto.quantidade), 'retomada', true);
  end if;

  -- limites contra abuso (iguais aos de criar_simulado)
  if (select count(*) from public.simulados where user_id = v_uid and iniciado_em > now() - interval '1 hour') >= 30 then
    raise exception 'Muitos simulados criados em pouco tempo. Aguarde um pouco.' using errcode = 'P0001';
  end if;
  if (select count(*) from public.simulados s where s.user_id = v_uid and s.status = 'em_andamento'
        and not public.simulado_vencido(s)) >= 5 then
    raise exception 'Você já tem 5 simulados em andamento. Finalize ou abandone um deles.' using errcode = 'P0001';
  end if;

  -- mesma visibilidade de criar_simulado: oficiais ativas e as da própria conta
  select coalesce(array_agg(q.id order by public.simulado_materia(q.materia), random()), '{}') into v_ids
    from public.simulado_questoes sq join public.questoes q on q.id = sq.questao_id
   where sq.simulado_id = p_id and ((q.dono is null and q.situacao = 'ativa') or q.dono = v_uid);
  v_n := cardinality(v_ids);
  if v_n = 0 then
    raise exception 'Nenhuma questão deste simulado está disponível para refazer.' using errcode = 'P0001';
  end if;

  -- pesos: parte dos usados na prova; matéria que mudou de nome leva o peso junto
  select v_s.pesos || coalesce(jsonb_object_agg(x.materia, x.peso) filter (where x.peso is distinct from coalesce((v_s.pesos ->> x.materia)::numeric, 1)), '{}'::jsonb)
    into v_pesos
    from (
      select m.materia, round(sum((pm ->> 'peso')::numeric * (pm ->> 'total')::numeric) / nullif(sum((pm ->> 'total')::numeric), 0), 6) as peso
        from (select distinct public.simulado_materia(q.materia) as materia, q.area, q.disciplina_id
                from public.questoes q where q.id = any (v_ids) and q.dono is null and q.disciplina_id is not null) m
        join jsonb_array_elements(case when jsonb_typeof(v_s.resultado -> 'por_materia') = 'array' then v_s.resultado -> 'por_materia' else '[]'::jsonb end) pm
          on pm ->> 'materia' = m.materia or public.taxo_disciplina(m.area, pm ->> 'materia') = m.disciplina_id
       group by m.materia) x
   where x.peso is not null;

  if to_regprocedure('public.consumir_cota(text,integer)') is not null then
    perform public.consumir_cota('simulados_por_mes', 1);
  end if;

  insert into public.simulados (user_id, titulo, filtros, regra, pesos, proporcional, quantidade, duracao_min, prazo_em, grupo_id)
  values (v_uid, v_s.titulo, v_s.filtros, v_s.regra, v_pesos, v_s.proporcional, v_n, v_s.duracao_min,
          case when v_s.duracao_min is not null then now() + make_interval(mins => v_s.duracao_min) end, v_grupo)
  returning id into v_novo;
  insert into public.simulado_questoes (simulado_id, ordem, questao_id)
  select v_novo, u.o, u.id from unnest(v_ids) with ordinality as u(id, o);

  return jsonb_build_object('id', v_novo, 'grupo_id', v_grupo, 'quantidade', v_n,
                            'removidas', greatest(0, v_s.quantidade - v_n), 'retomada', false);
end $$;
revoke all on function public.refazer_simulado(uuid) from public, anon;
grant execute on function public.refazer_simulado(uuid) to authenticated;

-- ---------------------------------------------------------------------
-- Relatório
-- ---------------------------------------------------------------------
-- números gravados na finalização, com o percentual bruto ao lado do líquido (interna)
create or replace function public.simulado_resumo(p_s public.simulados)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'id', p_s.id, 'titulo', p_s.titulo, 'iniciado_em', p_s.iniciado_em, 'finalizado_em', p_s.finalizado_em,
    'regra', p_s.resultado -> 'regra', 'total', p_s.resultado -> 'total', 'acertos', p_s.resultado -> 'acertos',
    'erros', p_s.resultado -> 'erros', 'brancos', p_s.resultado -> 'brancos',
    'nota_liquida', p_s.resultado -> 'nota_liquida', 'nota_maxima', p_s.resultado -> 'nota_maxima',
    'percentual_liquido', p_s.resultado -> 'percentual_liquido',
    'percentual_bruto', round((p_s.resultado ->> 'acertos')::numeric / nullif((p_s.resultado ->> 'total')::numeric, 0), 4),
    'tempo_s', p_s.resultado -> 'tempo_s')
$$;
revoke all on function public.simulado_resumo(public.simulados) from public, anon, authenticated;

-- p_comparar nulo = a tentativa finalizada anterior a esta (ou, se não houver,
-- a seguinte). A comparação é sempre em ordem de tempo: antes → depois.
create or replace function public.relatorio_simulado(p_id uuid, p_comparar uuid default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid   uuid := auth.uid();
  v_s     public.simulados%rowtype;
  v_c     public.simulados%rowtype;
  v_a     public.simulados%rowtype;   -- antes
  v_d     public.simulados%rowtype;   -- depois
  v_grupo uuid;
  v_id    uuid;
  v_n     int; v_ok int; v_err int; v_anul int;
  v_rem   int;
  v_ass   jsonb; v_sem int;
  v_tent  jsonb; v_abertas int;
  v_comp  jsonb;
  v_evo   jsonb;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  -- como em meus_simulados: o que já venceu é finalizado antes de responder
  for v_id in select s.id from public.simulados s
               where s.user_id = v_uid and public.simulado_vencido(s) order by s.iniciado_em for update loop
    perform public.simulado_finalizar(v_id);
  end loop;
  v_s := public.simulado_do_usuario(p_id);
  if v_s.status = 'em_andamento' then
    raise exception 'O simulado ainda está em andamento.' using errcode = '55000';
  elsif v_s.status <> 'finalizado' then
    raise exception 'Simulado abandonado não tem relatório.' using errcode = '55000';
  end if;
  v_grupo := coalesce(v_s.grupo_id, v_s.id);

  -- o que mudou nas questões depois da prova
  select count(*), count(*) filter (where sq.resposta = q.gab), count(*) filter (where sq.resposta <> q.gab),
         count(*) filter (where q.situacao = 'anulada')
    into v_n, v_ok, v_err, v_anul
    from public.simulado_questoes sq join public.questoes q on q.id = sq.questao_id where sq.simulado_id = p_id;
  v_rem := greatest(0, coalesce((v_s.resultado ->> 'total')::int, v_n) - v_n);

  -- por assunto: questão com mais de um assunto conta em cada um
  with it as (
    select sq.questao_id, case when sq.resposta is null then 'branco' when sq.resposta = q.gab then 'certa' else 'errada' end as sit
      from public.simulado_questoes sq join public.questoes q on q.id = sq.questao_id
     where sq.simulado_id = p_id and q.situacao <> 'anulada'
  ), g as (
    select a.id, d.nome as materia, concat_ws(' › ', a2.nome, a1.nome, a.nome) as assunto, count(*) as total,
           count(*) filter (where it.sit = 'certa') as acertos, count(*) filter (where it.sit = 'errada') as erros,
           count(*) filter (where it.sit = 'branco') as brancos
      from it join public.questao_assuntos qa on qa.questao_id = it.questao_id
      join public.assuntos a on a.id = qa.assunto_id
      join public.disciplinas d on d.id = a.disciplina_id
      left join public.assuntos a1 on a1.id = a.pai_id
      left join public.assuntos a2 on a2.id = a1.pai_id
     group by a.id, d.nome, a2.nome, a1.nome, a.nome
  )
  select coalesce((select jsonb_agg(jsonb_build_object('assunto_id', g.id, 'materia', g.materia, 'assunto', g.assunto,
             'total', g.total, 'acertos', g.acertos, 'erros', g.erros, 'brancos', g.brancos,
             'percentual_bruto', round(g.acertos::numeric / g.total, 4),
             'ic95', to_jsonb(public.desempenho_wilson(g.acertos, g.total)))
             order by g.acertos::numeric / g.total, g.total desc, g.materia, g.assunto) from g), '[]'::jsonb),
         (select count(*) from it where not exists (select 1 from public.questao_assuntos qa where qa.questao_id = it.questao_id))
    into v_ass, v_sem;

  -- tentativas do grupo: só as finalizadas
  select coalesce(jsonb_agg(public.simulado_resumo(s) || jsonb_build_object('numero', x.n, 'atual', s.id = p_id) order by x.n), '[]'::jsonb)
    into v_tent
    from (select s.id, row_number() over (order by s.iniciado_em, s.id) as n from public.simulados s
           where s.user_id = v_uid and s.status = 'finalizado' and (s.id = v_grupo or s.grupo_id = v_grupo)) x
    join public.simulados s on s.id = x.id;
  select count(*) into v_abertas from public.simulados s
   where s.user_id = v_uid and s.status = 'em_andamento' and s.grupo_id = v_grupo;

  -- com quem comparar
  if p_comparar is not null then
    if p_comparar = p_id then
      raise exception 'Escolha outra tentativa para comparar.' using errcode = '22023';
    end if;
    select * into v_c from public.simulados where id = p_comparar and user_id = v_uid;
    if not found then raise exception 'Simulado não encontrado.' using errcode = 'P0002'; end if;
    if coalesce(v_c.grupo_id, v_c.id) <> v_grupo then
      raise exception 'Só dá para comparar tentativas do mesmo simulado.' using errcode = '22023';
    end if;
    if v_c.status <> 'finalizado' then
      raise exception 'Só dá para comparar com uma tentativa finalizada.' using errcode = '55000';
    end if;
  else
    select s.* into v_c from public.simulados s
     where s.user_id = v_uid and s.status = 'finalizado' and (s.id = v_grupo or s.grupo_id = v_grupo) and s.id <> p_id
     order by (s.iniciado_em, s.id) < (v_s.iniciado_em, v_s.id) desc,
              abs(extract(epoch from (s.iniciado_em - v_s.iniciado_em))), s.id limit 1;
  end if;

  if v_c.id is not null then
    if (v_c.iniciado_em, v_c.id) < (v_s.iniciado_em, v_s.id) then v_a := v_c; v_d := v_s; else v_a := v_s; v_d := v_c; end if;
    with par as (
      select q.id, sa.ordem as ordem_antes, sd.ordem as ordem_depois, public.simulado_materia(q.materia) as materia,
             q.tipo, left(q.enun, 160) as trecho, q.situacao = 'anulada' as anulada,
             case when sa.resposta is null then 'branco' when sa.resposta = q.gab then 'certa' else 'errada' end as antes,
             case when sd.resposta is null then 'branco' when sd.resposta = q.gab then 'certa' else 'errada' end as depois
        from public.simulado_questoes sa
        join public.simulado_questoes sd on sd.simulado_id = v_d.id and sd.questao_id = sa.questao_id
        join public.questoes q on q.id = sa.questao_id
       where sa.simulado_id = v_a.id
    ), m as (
      select par.*, case when anulada then 'anulada'
                         when depois = 'certa' and antes = 'certa' then 'manteve_certo'
                         when depois = 'certa' then 'melhorou'
                         when antes = 'certa' then 'piorou'
                         when antes = 'errada' and depois = 'errada' then 'manteve_errado'
                         else 'branco' end as mudanca       -- sem acerto, com branco em pelo menos uma
        from par
    ), pm as (
      select materia, count(*) as total,
             count(*) filter (where antes = 'certa') as ca, count(*) filter (where antes = 'errada') as ea, count(*) filter (where antes = 'branco') as ba,
             count(*) filter (where depois = 'certa') as cd, count(*) filter (where depois = 'errada') as ed, count(*) filter (where depois = 'branco') as bd
        from m where not anulada group by materia
    )
    select jsonb_build_object(
      'id_antes', v_a.id, 'id_depois', v_d.id,
      -- a regra pode ter sido alterada pela equipe entre uma tentativa e outra
      'mesma_regra', coalesce((v_a.resultado #>> '{regra,penalidade}')::numeric = (v_d.resultado #>> '{regra,penalidade}')::numeric
                          and v_a.resultado #> '{regra,em_branco_permitido}' = v_d.resultado #> '{regra,em_branco_permitido}', false),
      'comuns', (select count(*) from m where not anulada),
      'anuladas', (select count(*) from m where anulada),
      'so_antes', (select count(*) from public.simulado_questoes x where x.simulado_id = v_a.id and not exists (select 1 from m where m.id = x.questao_id)),
      'so_depois', (select count(*) from public.simulado_questoes x where x.simulado_id = v_d.id and not exists (select 1 from m where m.id = x.questao_id)),
      'contagem', (select jsonb_build_object(
          'melhorou', count(*) filter (where mudanca = 'melhorou'), 'piorou', count(*) filter (where mudanca = 'piorou'),
          'manteve_certo', count(*) filter (where mudanca = 'manteve_certo'), 'manteve_errado', count(*) filter (where mudanca = 'manteve_errado'),
          'branco', count(*) filter (where mudanca = 'branco')) from m),
      'por_materia', coalesce((select jsonb_agg(jsonb_build_object('materia', materia, 'total', total,
          'antes', jsonb_build_object('acertos', ca, 'erros', ea, 'brancos', ba),
          'depois', jsonb_build_object('acertos', cd, 'erros', ed, 'brancos', bd)) order by materia) from pm), '[]'::jsonb),
      'questoes', coalesce((select jsonb_agg(jsonb_build_object('questao_id', id, 'tipo', tipo, 'materia', materia, 'trecho', trecho,
          'ordem', case when v_s.id = v_a.id then ordem_antes else ordem_depois end,
          'ordem_antes', ordem_antes, 'ordem_depois', ordem_depois, 'antes', antes, 'depois', depois, 'mudanca', mudanca)
          order by case when v_s.id = v_a.id then ordem_antes else ordem_depois end) from m), '[]'::jsonb))
      into v_comp;
  end if;

  -- evolução: só para avulsos/primeira tentativa, contra os finalizados anteriores.
  -- Tentativas refeitas ficam de fora: repetir as mesmas questões mede memória.
  if v_s.grupo_id is null then
    select coalesce(jsonb_agg(x.j order by x.iniciado_em, x.id), '[]'::jsonb) into v_evo from (
      select s.iniciado_em, s.id, public.simulado_resumo(s) || jsonb_build_object('atual', s.id = p_id,
               'ic95', to_jsonb(public.desempenho_wilson((s.resultado ->> 'acertos')::bigint, (s.resultado ->> 'total')::bigint))) as j
        from public.simulados s
       where s.user_id = v_uid and s.status = 'finalizado' and s.grupo_id is null
         and (s.iniciado_em, s.id) <= (v_s.iniciado_em, v_s.id)
       order by s.iniciado_em desc, s.id desc limit 20) x;
  end if;

  return jsonb_build_object(
    'versao', 1, 'amostra_minima', 10,
    'simulado', public.simulado_cabecalho(v_s), 'resultado', v_s.resultado, 'resumo', public.simulado_resumo(v_s),
    'questoes_removidas', v_rem, 'questoes_anuladas', v_anul,
    'gabarito_mudou', v_rem = 0 and (v_ok, v_err) is distinct from ((v_s.resultado ->> 'acertos')::int, (v_s.resultado ->> 'erros')::int),
    'por_assunto', v_ass, 'sem_assunto', v_sem,
    'tentativas', v_tent, 'tentativas_em_andamento', v_abertas,
    'comparacao', v_comp, 'evolucao', v_evo);
end $$;
revoke all on function public.relatorio_simulado(uuid, uuid) from public, anon;
grant execute on function public.relatorio_simulado(uuid, uuid) to authenticated;
