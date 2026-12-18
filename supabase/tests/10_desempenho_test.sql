-- Migração 0012 (painel de desempenho): meu_desempenho(p_de, p_ate).
-- 1ª tentativa x repetição, intervalo de Wilson, sequência de dias, limites de
-- dia no horário de Brasília, comparação de períodos, isolamento por usuário,
-- anon bloqueado e desempenho com 50 mil tentativas. Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000010a1','d1@x'),   -- aluno A (período fixo de junho)
  ('00000000-0000-0000-0000-0000000010a2','d2@x'),   -- aluno B (sequência relativa a hoje + ruído em junho)
  ('00000000-0000-0000-0000-0000000010a3','d3@x'),   -- aluno C (estudou ontem e anteontem)
  ('00000000-0000-0000-0000-0000000010a4','d4@x'),   -- aluno D (sem tentativas)
  ('00000000-0000-0000-0000-0000000010a5','d5@x')    -- aluno E (50 mil tentativas)
  on conflict do nothing;

insert into public.questoes (id, src, area, banca, materia, tipo, enun, alts, gab) values
  ('des-q1', 'oficial', 'Direito', 'CESPE', 'Direito Constitucional', 'CE', 'x', null, 'C'),
  ('des-q2', 'oficial', 'Direito', 'CESPE', 'Direito Constitucional', 'CE', 'x', null, 'C'),
  ('des-q3', 'oficial', 'Linguagens', 'FGV', 'Português', 'CE', 'x', null, 'C'),
  ('des-q4', 'oficial', 'Linguagens', 'FGV', 'Português', 'CE', 'x', null, 'C'),
  ('des-q5', 'oficial', 'Linguagens', 'FGV', 'Português', 'CE', 'x', null, 'C'),
  ('des-q6', 'oficial', 'Linguagens', 'FGV', 'Português', 'CE', 'x', null, 'C')
  on conflict do nothing;
insert into public.questoes (id, src, area, banca, materia, tipo, enun, gab)
  select 'des-m' || g, 'oficial', 'Exatas', 'VUNESP', 'Matemática', 'CE', 'x', 'C' from generate_series(1, 10) g
  on conflict do nothing;

-- Aluno A. Período testado: 2026-06-01..2026-06-10 (anterior: 05-22..05-31).
insert into public.tentativas (user_id, questao_id, resposta, correta, tempo_ms, criada_em) values
  -- q1: 1ª errada, depois 2 repetições certas
  ('00000000-0000-0000-0000-0000000010a1','des-q1','E',false,null,'2026-06-02 10:00-03'),
  ('00000000-0000-0000-0000-0000000010a1','des-q1','C',true, null,'2026-06-03 10:00-03'),
  ('00000000-0000-0000-0000-0000000010a1','des-q1','C',true, null,'2026-06-04 10:00-03'),
  -- q2: 1ª certa
  ('00000000-0000-0000-0000-0000000010a1','des-q2','C',true, null,'2026-06-02 11:00-03'),
  -- q3: 1ª (errada) no período anterior; a de junho é repetição
  ('00000000-0000-0000-0000-0000000010a1','des-q3','E',false,null,'2026-05-25 10:00-03'),
  ('00000000-0000-0000-0000-0000000010a1','des-q3','C',true, null,'2026-06-05 10:00-03'),
  -- q4: 1ª certa às 23:30 de 10/06 em Brasília (já 11/06 em UTC); tempo acima do teto
  ('00000000-0000-0000-0000-0000000010a1','des-q4','C',true, 2000000,'2026-06-10 23:30-03'),
  -- q5: 23:50 de 31/05 (01/06 em UTC) = período anterior; 00:10 de 01/06 = no período;
  --     00:30 de 11/06 = fora do período
  ('00000000-0000-0000-0000-0000000010a1','des-q5','E',false,null,'2026-05-31 23:50-03'),
  ('00000000-0000-0000-0000-0000000010a1','des-q5','C',true, null,'2026-06-01 00:10-03'),
  ('00000000-0000-0000-0000-0000000010a1','des-q5','C',true, null,'2026-06-11 00:30-03'),
  -- q6: já tinha histórico do navegador (respostas com 5 tentativas): não é 1ª
  ('00000000-0000-0000-0000-0000000010a1','des-q6','C',true, null,'2026-06-06 10:00-03');
-- Matemática: 10 primeiras, 7 certas, 1 min cada
insert into public.tentativas (user_id, questao_id, resposta, correta, tempo_ms, criada_em)
  select '00000000-0000-0000-0000-0000000010a1', 'des-m' || g, case when g <= 7 then 'C' else 'E' end,
         g <= 7, 60000, '2026-06-08 09:00-03'::timestamptz + g * interval '1 minute'
    from generate_series(1, 10) g;
insert into public.respostas (user_id, questao_id, marcada, acertou, acertos, erros, respondida_em) values
  ('00000000-0000-0000-0000-0000000010a1','des-q6','C',true,4,1,'2026-06-06 10:00-03'),
  ('00000000-0000-0000-0000-0000000010a1','des-q1','C',true,2,1,'2026-06-04 10:00-03'),
  ('00000000-0000-0000-0000-0000000010a1','des-m9','E',false,0,1,'2026-06-08 09:09-03');

-- Aluno B: ruído no mesmo período de junho (não pode aparecer para A) e
-- dias relativos a hoje: hoje, ontem, anteontem (atual = 3) e 10..14 dias atrás (maior = 5).
insert into public.tentativas (user_id, questao_id, resposta, correta, criada_em)
  select '00000000-0000-0000-0000-0000000010a2', 'des-q1', 'E', false, '2026-06-03 10:00-03'::timestamptz + g * interval '1 hour'
    from generate_series(1, 7) g;
insert into public.tentativas (user_id, questao_id, resposta, correta, criada_em)
  select '00000000-0000-0000-0000-0000000010a2', 'des-q2', 'C', true,
         (((now() at time zone 'America/Sao_Paulo')::date - k)::timestamp + time '12:00') at time zone 'America/Sao_Paulo'
    from unnest(array[0, 1, 2, 10, 11, 12, 13, 14]) k;
-- Aluno C: ontem e anteontem (às 00:05 de Brasília), nada hoje
insert into public.tentativas (user_id, questao_id, resposta, correta, criada_em)
  select '00000000-0000-0000-0000-0000000010a3', 'des-q2', 'C', true,
         (((now() at time zone 'America/Sao_Paulo')::date - k)::timestamp + time '00:05') at time zone 'America/Sao_Paulo'
    from unnest(array[1, 2]) k;

set local role authenticated;

-- ------------------------------------------------------------ 1ª x repetição
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000010a1';
do $$ declare d jsonb := public.meu_desempenho('2026-06-01', '2026-06-10'); t jsonb := d->'totais'; begin
  if (t->>'tentativas')::int <> 18 then raise exception 'FALHA: tentativas no período = % (esperado 18)', t->>'tentativas'; end if;
  if (t->>'questoes_unicas')::int <> 16 then raise exception 'FALHA: questões únicas = %', t->>'questoes_unicas'; end if;
  if (t->>'acertos')::int <> 14 or (t->>'erros')::int <> 4 then raise exception 'FALHA: acertos/erros %/%', t->>'acertos', t->>'erros'; end if;
  if (t#>>'{primeira,n}')::int <> 13 or (t#>>'{primeira,acertos}')::int <> 9 then
    raise exception 'FALHA: 1ª tentativa % (esperado 13 com 9 acertos)', t->'primeira'; end if;
  if (t#>>'{repeticao,n}')::int <> 5 or (t#>>'{repeticao,acertos}')::int <> 5 then
    raise exception 'FALHA: repetições % (esperado 5 com 5 acertos)', t->'repeticao'; end if;
  if (t#>>'{primeira,taxa}')::numeric <> 0.6923 or (t#>>'{repeticao,taxa}')::numeric <> 1 then
    raise exception 'FALHA: taxas 1ª/repetição %/%', t#>>'{primeira,taxa}', t#>>'{repeticao,taxa}'; end if;
  if (t#>>'{primeira,ic95,0}')::numeric <> 0.4237 or (t#>>'{primeira,ic95,1}')::numeric <> 0.8732 then
    raise exception 'FALHA: Wilson total %', t#>'{primeira,ic95}'; end if;
  raise notice 'ok  1ª tentativa (histórico todo) separada das repetições; histórico antigo do navegador não conta como 1ª';
end $$;

-- ------------------------------------------------------------ tempo e horas
do $$ declare t jsonb := public.meu_desempenho('2026-06-01', '2026-06-10')->'totais'; begin
  if (t#>>'{tempo,n_com_tempo}')::int <> 11 then raise exception 'FALHA: n com tempo %', t#>>'{tempo,n_com_tempo}'; end if;
  if (t#>>'{tempo,mediana_ms}')::int <> 60000 then raise exception 'FALHA: mediana %', t#>>'{tempo,mediana_ms}'; end if;
  if (t#>>'{tempo,medio_ms}')::int <> 109091 then raise exception 'FALHA: média (com teto de 10 min) %', t#>>'{tempo,medio_ms}'; end if;
  if (t->>'horas_estudo')::numeric <> 0.33 then raise exception 'FALHA: horas %', t->>'horas_estudo'; end if;
  raise notice 'ok  tempo médio/mediana e horas com teto de 10 min por tentativa';
end $$;

-- ------------------------------------------------------------ dias em Brasília
do $$ declare d jsonb := public.meu_desempenho('2026-06-01', '2026-06-10'); pd jsonb := d->'por_dia'; begin
  if pd->0->>'dia' <> '2026-06-01' or (pd->0->>'tentativas')::int <> 1 then
    raise exception 'FALHA: 00:10 de 01/06 (Brasília) deveria cair em 01/06: %', pd->0; end if;
  if pd->-1->>'dia' <> '2026-06-10' or (pd->-1->>'tentativas')::int <> 1 then
    raise exception 'FALHA: 23:30 de 10/06 (Brasília) deveria cair em 10/06: %', pd->-1; end if;
  if (select count(*) from jsonb_array_elements(pd) e where e->>'dia' = '2026-06-08') <> 1
     or (select (e->>'taxa_primeira')::numeric from jsonb_array_elements(pd) e where e->>'dia' = '2026-06-08') <> 0.7 then
    raise exception 'FALHA: dia 08/06 %', pd; end if;
  if jsonb_array_length(pd) <> 8 then raise exception 'FALHA: dias com estudo no período = %', jsonb_array_length(pd); end if;
  if d#>>'{calendario,de}' <> '2026-02-12' or jsonb_array_length(d#>'{calendario,dias}') <> 10 then
    raise exception 'FALHA: calendário de 17 semanas %', d->'calendario'; end if;
  raise notice 'ok  dias contados no horário de Brasília (23:30 e 00:10 nas bordas), calendário de 17 semanas';
end $$;

-- ------------------------------------------------------------ grupos e Wilson
do $$ declare d jsonb := public.meu_desempenho('2026-06-01', '2026-06-10'); m jsonb := d->'por_materia'; begin
  if m->0->>'nome' <> 'Direito Constitucional' or m->1->>'nome' <> 'Matemática' or m->2->>'nome' <> 'Português' then
    raise exception 'FALHA: ordem pior 1ª tentativa primeiro: %', m; end if;
  if (m->1->>'taxa_primeira')::numeric <> 0.7 or (m->1#>>'{ic95_primeira,0}')::numeric <> 0.3968
     or (m->1#>>'{ic95_primeira,1}')::numeric <> 0.8922 then
    raise exception 'FALHA: Wilson 7/10 %', m->1; end if;
  if (m->1->>'amostra_pequena')::boolean or not (m->0->>'amostra_pequena')::boolean then
    raise exception 'FALHA: amostra pequena (n<10) %/%', m->0->'amostra_pequena', m->1->'amostra_pequena'; end if;
  if (m->0->>'n')::int <> 4 or (m->0->>'taxa_geral')::numeric <> 0.75 or (m->0->>'primeiras')::int <> 2 then
    raise exception 'FALHA: Direito Constitucional %', m->0; end if;
  if (m->2->>'primeiras')::int <> 1 or (m->2->>'n')::int <> 4 then raise exception 'FALHA: Português %', m->2; end if;
  if jsonb_array_length(d->'por_banca') <> 3 or d->'por_banca'->0->>'nome' <> 'CESPE' then raise exception 'FALHA: bancas %', d->'por_banca'; end if;
  if jsonb_array_length(d->'por_area') <> 3 then raise exception 'FALHA: áreas %', d->'por_area'; end if;
  if public.desempenho_wilson(0, 5) <> array[0, 0.4345]::numeric[] or public.desempenho_wilson(1, 0) is not null
     or public.desempenho_wilson(1, 2) <> array[0.0945, 0.9055]::numeric[] then
    raise exception 'FALHA: desempenho_wilson bordas'; end if;
  raise notice 'ok  matéria/banca/área: pior taxa em 1ª primeiro, Wilson 95%% (7/10 = 0,3968–0,8922), aviso de amostra < 10';
end $$;

-- ------------------------------------------------------------ comparação
do $$ declare c jsonb := public.meu_desempenho('2026-06-01', '2026-06-10')->'comparacao'; begin
  if c#>>'{anterior,de}' <> '2026-05-22' or c#>>'{anterior,ate}' <> '2026-05-31' then raise exception 'FALHA: datas do período anterior %', c->'anterior'; end if;
  if (c#>>'{anterior,tentativas}')::int <> 2 or (c#>>'{anterior,taxa_acerto}')::numeric <> 0 or (c#>>'{anterior,primeiras}')::int <> 2 then
    raise exception 'FALHA: período anterior %', c->'anterior'; end if;
  if (c#>>'{delta,tentativas}')::int <> 16 or (c#>>'{delta,taxa_acerto_pp}')::numeric <> 77.8 or (c#>>'{delta,taxa_primeira_pp}')::numeric <> 69.2 then
    raise exception 'FALHA: delta %', c->'delta'; end if;
  raise notice 'ok  comparação com o período anterior de mesmo tamanho (volume e acerto em p.p.)';
end $$;

-- ------------------------------------------------------------ estado atual, padrões, validação
do $$ declare d jsonb := public.meu_desempenho(); begin
  if (d#>>'{estado_atual,questoes_respondidas}')::int <> 3 or (d#>>'{estado_atual,ultima_errada}')::int <> 1 then
    raise exception 'FALHA: estado atual (respostas) %', d->'estado_atual'; end if;
  if (d#>>'{periodo,dias}')::int <> 30 or (d#>>'{periodo,ate}')::date <> (now() at time zone 'America/Sao_Paulo')::date then
    raise exception 'FALHA: período padrão %', d->'periodo'; end if;
  begin
    perform public.meu_desempenho('2026-06-10', '2026-06-01');
    raise exception 'FALHA: aceitou início depois do fim';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.meu_desempenho('2020-01-01', '2026-06-01');
    raise exception 'FALHA: aceitou período acima de 2 anos';
  exception when invalid_parameter_value then null; end;
  raise notice 'ok  estado atual de respostas, período padrão de 30 dias, período inválido recusado (22023)';
end $$;

-- ------------------------------------------------------------ sequência
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000010a2';
do $$ declare d jsonb := public.meu_desempenho(); s jsonb := d->'sequencia'; begin
  if (s->>'atual')::int <> 3 or (s->>'maior')::int <> 5 or not (s->>'estudou_hoje')::boolean or (s->>'dias_estudados_30')::int <> 8 then
    raise exception 'FALHA: sequência do aluno B %', s; end if;
  -- isolamento: B vê só as próprias 7 tentativas de junho (e não as de A)
  if (public.meu_desempenho('2026-06-01', '2026-06-10')#>>'{totais,tentativas}')::int <> 7 then
    raise exception 'FALHA: aluno B vê dados de outro usuário'; end if;
  raise notice 'ok  sequência atual (3) e maior (5), dias estudados nos últimos 30; só dados próprios';
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000010a3';
do $$ declare s jsonb := public.meu_desempenho()->'sequencia'; begin
  if (s->>'atual')::int <> 2 or (s->>'estudou_hoje')::boolean or (s->>'maior')::int <> 2 then
    raise exception 'FALHA: sequência viva até ontem (00:05 de Brasília) %', s; end if;
  raise notice 'ok  sequência continua viva se o último estudo foi ontem';
end $$;

-- ------------------------------------------------------------ sem dados
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000010a4';
do $$ declare d jsonb := public.meu_desempenho(); begin
  if (d#>>'{totais,tentativas}')::int <> 0 or d#>'{totais,taxa_acerto}' <> 'null'::jsonb
     or d#>'{totais,primeira,ic95}' <> 'null'::jsonb or d->'por_dia' <> '[]'::jsonb or d->'por_materia' <> '[]'::jsonb
     or (d#>>'{sequencia,atual}')::int <> 0 or (d#>>'{totais,horas_estudo}')::numeric <> 0 then
    raise exception 'FALHA: usuário sem tentativas %', d; end if;
  raise notice 'ok  sem tentativas: zeros, taxas nulas e listas vazias (nada inventado)';
end $$;

-- ------------------------------------------------------------ sem login / anon
set local request.jwt.claim.sub = '';
do $$ begin
  perform public.meu_desempenho();
  raise exception 'FALHA: sem login leu desempenho';
exception when insufficient_privilege then
  raise notice 'ok  authenticated sem usuário recusado (42501)';
end $$;
reset role;
set local role anon;
do $$ begin
  perform public.meu_desempenho();
  raise exception 'FALHA: anon executou meu_desempenho';
exception when insufficient_privilege then
  raise notice 'ok  anon não executa meu_desempenho';
end $$;
reset role;

-- ------------------------------------------------------------ desempenho (50 mil)
insert into public.questoes (id, src, area, banca, materia, tipo, enun, gab)
  select 'des-p' || g, 'oficial', 'Área ' || (g % 5), 'Banca ' || (g % 7), 'Matéria ' || (g % 40), 'CE', 'x', 'C'
    from generate_series(1, 5000) g on conflict do nothing;
insert into public.tentativas (user_id, questao_id, resposta, correta, tempo_ms, criada_em)
  select '00000000-0000-0000-0000-0000000010a5', 'des-p' || (1 + g % 5000), 'C', (g % 3) <> 0, (g % 900) * 1000,
         now() - (g * interval '10 minutes')
    from generate_series(1, 50000) g;
analyze public.tentativas;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000010a5';
do $$ declare t0 timestamptz; ms numeric; d jsonb; begin
  perform public.meu_desempenho(null, null);   -- aquece
  t0 := clock_timestamp();
  d := public.meu_desempenho((now() at time zone 'America/Sao_Paulo')::date - 89, null);
  ms := extract(epoch from clock_timestamp() - t0) * 1000;
  if (d#>>'{totais,tentativas}')::int < 12000 then raise exception 'FALHA: volume do teste de carga %', d#>>'{totais,tentativas}'; end if;
  if ms > 5000 then raise exception 'FALHA: meu_desempenho levou % ms com 50 mil tentativas', round(ms); end if;
  raise notice 'ok  50 mil tentativas: meu_desempenho (90 dias, % tentativas no período) em % ms', d#>>'{totais,tentativas}', round(ms);
end $$;
reset role;

rollback;
