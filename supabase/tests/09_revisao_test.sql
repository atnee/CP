-- Migração 0011 (caderno de erros + revisão espaçada FSRS): matemática do
-- FSRS-5 contra valores calculados à parte com os parâmetros padrão, gatilho em
-- tentativas (erro cria cartão, acerto avança, acerto de primeira não cria),
-- RPCs revisoes_hoje / caderno_erros / resumo_erros / definir_motivo_erro,
-- RLS, exportação e anon. Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000011a1','rev1@x'),
  ('00000000-0000-0000-0000-0000000011a2','rev2@x')
  on conflict do nothing;
insert into public.perfis (user_id) values
  ('00000000-0000-0000-0000-0000000011a1'),('00000000-0000-0000-0000-0000000011a2')
  on conflict do nothing;
insert into public.questoes (id, src, area, banca, materia, tipo, enun, gab, obs) values
  ('rv-1', 'oficial', 'Direito', 'FGV', 'Constitucional', 'CE', 'Item 1', 'C', 'coment 1'),
  ('rv-2', 'oficial', 'Direito', 'FGV', 'Constitucional', 'CE', 'Item 2', 'C', null),
  ('rv-3', 'oficial', 'Direito', 'Cebraspe', 'Administrativo', 'CE', 'Item 3', 'C', null),
  ('rv-4', 'oficial', 'Direito', 'Cebraspe', 'Administrativo', 'CE', 'Item 4', 'C', null),
  ('rv-5', 'oficial', 'Direito', 'FGV', 'Administrativo', 'CE', 'Item 5 (vai virar rascunho)', 'C', null)
  on conflict do nothing;

-- ------------------------------------------------------------ 1) FSRS-5 (valores de referência)
-- Esperados calculados com uma implementação independente (Python) das
-- fórmulas do FSRS-5 com os parâmetros padrão (ver comentário da migração).
do $$
declare p record; tol constant double precision := 1e-5;
begin
  if abs(public.fsrs_intervalo(3.173) - 3.173) > 1e-9 or abs(public.fsrs_intervalo(42) - 42) > 1e-9 then
    raise exception 'FALHA: com retenção 0,9 o intervalo deveria ser igual a S'; end if;
  if abs(public.fsrs_recuperabilidade(7, 7) - 0.9) > 1e-9 or public.fsrs_recuperabilidade(0, 5) <> 1 then
    raise exception 'FALHA: R(S,S) = 0,9 e R(0,S) = 1'; end if;
  if abs(public.fsrs_recuperabilidade(3, 3.173) - 0.9046982108893272) > 1e-9 then
    raise exception 'FALHA: R(3; 3,173)'; end if;
  select * into p from public.fsrs_passo(null, null, null, 0, 3);
  if abs(p.estabilidade - 3.173) > tol or abs(p.dificuldade - 5.282434422319005) > tol then
    raise exception 'FALHA: cartão novo com Good: S = w2 = 3,173, D0(3) = 5,2824 (veio %)', p; end if;
  select * into p from public.fsrs_passo(null, null, null, 0, 1);
  if abs(p.estabilidade - 0.40255) > tol or abs(p.dificuldade - 7.1949) > tol then
    raise exception 'FALHA: cartão novo com Again: S = w0, D0(1) = w4 (veio %)', p; end if;
  -- sequência Again → (1 dia) Good → (2 dias) Good → (6 dias) Again
  select * into p from public.fsrs_passo(0.40255, 7.1949, 'aprendendo', 1, 3);
  if abs(p.estabilidade - 2.265009435089055) > tol or abs(p.dificuldade - 7.176636167311107) > tol then
    raise exception 'FALHA: Again→Good após 1 dia (veio %)', p; end if;
  select * into p from public.fsrs_passo(2.265009435089055, 7.176636167311107, 'revisao', 2, 3);
  if abs(p.estabilidade - 5.7986274369427235) > tol or abs(p.dificuldade - 7.158456348252584) > tol then
    raise exception 'FALHA: Good após 2 dias (veio %)', p; end if;
  select * into p from public.fsrs_passo(5.7986274369427235, 7.158456348252584, 'revisao', 6, 1);
  if abs(p.estabilidade - 1.5069627853877832) > tol or abs(p.dificuldade - 8.058293781563167) > tol then
    raise exception 'FALHA: lapso após 6 dias (veio %)', p; end if;
  -- curto prazo (mesmo dia, em aprendizagem): S·e^(w17·w18)
  select * into p from public.fsrs_passo(0.40255, 7.1949, 'aprendendo', 0, 3);
  if abs(p.estabilidade - 0.5666983024925972) > tol then raise exception 'FALHA: curto prazo (veio %)', p; end if;
  -- cartão em revisão respondido de novo no mesmo dia quase não muda
  select * into p from public.fsrs_passo(30, 5, 'revisao', 0, 3);
  if p.estabilidade < 30 or p.estabilidade > 30.01 then raise exception 'FALHA: revisão no mesmo dia inflou S (veio %)', p; end if;
  begin perform public.fsrs_passo(1, 5, 'revisao', 1, 5); raise exception 'FALHA: nota 5 aceita';
  exception when invalid_parameter_value then null; end;
  raise notice 'ok  FSRS-5: I(0,9)=S, R(S,S)=0,9, S0/D0 por nota, Again→Good→Good→lapso e curto prazo conferem';
end $$;

set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000011a1';

-- ------------------------------------------------------------ 2) gatilho em tentativas
do $$ declare j json; c public.revisoes%rowtype; begin
  j := public.responder('rv-1', 'E');                   -- erro
  if (j->>'correta')::boolean then raise exception 'FALHA: responder corrigiu errado'; end if;
  select * into c from public.revisoes where questao_id = 'rv-1';
  if not found then raise exception 'FALHA: erro não criou cartão'; end if;
  if c.estado <> 'aprendendo' or c.reps <> 1 or c.lapsos <> 1 or c.ultima_nota <> 1
     or abs(c.estabilidade - 0.40255) > 1e-5 then
    raise exception 'FALHA: cartão inicial %', row_to_json(c); end if;
  if c.proxima_revisao < now() + interval '9 hours' or c.proxima_revisao > now() + interval '10 hours' then
    raise exception 'FALHA: erro deveria voltar em ~9,7 h (veio %)', c.proxima_revisao - now(); end if;
  raise notice 'ok  erro cria o cartão (aprendendo, 1 lapso) com revisão em ~9,7 h';

  j := public.responder('rv-2', 'C');                   -- acerto de primeira
  if not (j->>'correta')::boolean then raise exception 'FALHA: responder'; end if;
  if exists (select 1 from public.revisoes where questao_id = 'rv-2') then
    raise exception 'FALHA: acerto de primeira criou cartão'; end if;
  raise notice 'ok  acerto de primeira não entra no caderno';
end $$;

-- volta o relógio do cartão 1 dia (como se a revisão fosse ontem)
reset role;
update public.revisoes set ultima_revisao = ultima_revisao - interval '1 day'
 where questao_id = 'rv-1' and user_id = '00000000-0000-0000-0000-0000000011a1';
set local role authenticated;
do $$ declare c public.revisoes%rowtype; begin
  perform public.responder('rv-1', 'C');
  select * into c from public.revisoes where questao_id = 'rv-1';
  if c.estado <> 'revisao' or c.reps <> 2 or c.lapsos <> 1 or c.ultima_nota <> 3
     or abs(c.estabilidade - 2.265009) > 1e-3 then
    raise exception 'FALHA: acerto não avançou o cartão %', row_to_json(c); end if;
  if c.proxima_revisao <> now() + interval '2 days' then
    raise exception 'FALHA: próxima revisão deveria ser em 2 dias (veio %)', c.proxima_revisao - now(); end if;
  raise notice 'ok  acerto 1 dia depois: estado revisao, S ≈ 2,265, próxima em 2 dias';
end $$;
reset role;
update public.revisoes set ultima_revisao = ultima_revisao - interval '2 days'
 where questao_id = 'rv-1' and user_id = '00000000-0000-0000-0000-0000000011a1';
set local role authenticated;
do $$ declare c public.revisoes%rowtype; begin
  perform public.responder('rv-1', 'C');
  select * into c from public.revisoes where questao_id = 'rv-1';
  if abs(c.estabilidade - 5.798627) > 1e-3 or c.proxima_revisao <> now() + interval '6 days' or c.reps <> 3 then
    raise exception 'FALHA: segundo acerto %', row_to_json(c); end if;
  raise notice 'ok  segundo acerto: S ≈ 5,799, intervalo cresce de 2 para 6 dias';
end $$;
reset role;
update public.revisoes set ultima_revisao = ultima_revisao - interval '6 days'
 where questao_id = 'rv-1' and user_id = '00000000-0000-0000-0000-0000000011a1';
set local role authenticated;
do $$ declare c public.revisoes%rowtype; begin
  perform public.responder('rv-1', 'E');
  select * into c from public.revisoes where questao_id = 'rv-1';
  if c.estado <> 'reaprendendo' or c.lapsos <> 2 or c.reps <> 4 or c.ultima_nota <> 1
     or abs(c.estabilidade - 1.506963) > 1e-3 or abs(c.dificuldade - 8.058294) > 1e-3 then
    raise exception 'FALHA: lapso %', row_to_json(c); end if;
  if c.proxima_revisao > now() + interval '2 days' then raise exception 'FALHA: lapso deveria voltar logo'; end if;
  raise notice 'ok  lapso: reaprendendo, lapsos = 2, S ≈ 1,507, D ≈ 8,058';
end $$;

-- ------------------------------------------------------------ 3) motivo do erro
do $$ declare j jsonb; begin
  j := public.definir_motivo_erro('rv-1', 'pegadinha', '  caí na troca de "sempre" por "nunca" ');
  if j->>'motivo_erro' <> 'pegadinha' or j->>'nota_motivo' <> 'caí na troca de "sempre" por "nunca"' then
    raise exception 'FALHA: motivo não gravado %', j; end if;
  if (select motivo_erro from public.revisoes where questao_id = 'rv-1') <> 'pegadinha' then
    raise exception 'FALHA: motivo não persistiu'; end if;
  begin perform public.definir_motivo_erro('rv-1', 'preguica', null); raise exception 'FALHA: motivo fora da lista aceito';
  exception when invalid_parameter_value then null; end;
  begin perform public.definir_motivo_erro('rv-1', 'outro', repeat('x', 501)); raise exception 'FALHA: nota > 500 aceita';
  exception when invalid_parameter_value then null; end;
  begin perform public.definir_motivo_erro('rv-2', 'outro', null); raise exception 'FALHA: motivo em questão fora do caderno';
  exception when no_data_found then null; end;
  begin
    update public.revisoes set lapsos = 0 where questao_id = 'rv-1';
    raise exception 'FALHA: cliente alterou revisoes direto';
  exception when insufficient_privilege then null; end;
  begin
    insert into public.revisoes (user_id, questao_id, estabilidade, dificuldade, ultima_revisao, proxima_revisao, ultima_nota)
    values (auth.uid(), 'rv-2', 1, 5, now(), now(), 3);
    raise exception 'FALHA: cliente inseriu em revisoes';
  exception when insufficient_privilege then null; end;
  raise notice 'ok  definir_motivo_erro valida lista, tamanho e dono; cliente não grava revisoes direto';
end $$;

-- ------------------------------------------------------------ 4) revisoes_hoje
do $$ begin
  perform public.responder('rv-3', 'E');
  perform public.responder('rv-4', 'E');
  perform public.responder('rv-5', 'E');
end $$;
reset role;
-- rv-3: vencida há muito (R baixo); rv-4: vencida há pouco; rv-1: futura; rv-5: vira rascunho
update public.revisoes set estabilidade = 1, ultima_revisao = now() - interval '10 days', proxima_revisao = now() - interval '9 days'
 where questao_id = 'rv-3' and user_id = '00000000-0000-0000-0000-0000000011a1';
update public.revisoes set estabilidade = 1, ultima_revisao = now() - interval '2 days', proxima_revisao = now() - interval '1 day'
 where questao_id = 'rv-4' and user_id = '00000000-0000-0000-0000-0000000011a1';
update public.revisoes set proxima_revisao = now() + interval '1 day'
 where questao_id = 'rv-1' and user_id = '00000000-0000-0000-0000-0000000011a1';
update public.revisoes set proxima_revisao = now() - interval '5 days'
 where questao_id = 'rv-5' and user_id = '00000000-0000-0000-0000-0000000011a1';
update public.questoes set situacao = 'rascunho' where id = 'rv-5';
set local role authenticated;
do $$ declare ids text[]; r record; begin
  select array_agg(h.id order by n) into ids from (select x.id, row_number() over () n from public.revisoes_hoje(20) x) h;
  if ids is distinct from array['rv-3', 'rv-4'] then raise exception 'FALHA: ordem de revisoes_hoje %', ids; end if;
  select * into r from public.revisoes_hoje(20) limit 1;
  if r.total_devidas <> 2 or r.gab <> 'C' or r.recuperabilidade >= 0.9 or r.lapsos <> 1 or r.marcada <> 'E' then
    raise exception 'FALHA: campos de revisoes_hoje %', row_to_json(r); end if;
  if (select count(*) from public.revisoes_hoje(1)) <> 1 then raise exception 'FALHA: limite'; end if;
  raise notice 'ok  revisoes_hoje: só vencidas e visíveis, menor recuperabilidade primeiro, com gabarito e total';
end $$;

-- ------------------------------------------------------------ 5) caderno_erros e resumo_erros
do $$ declare j jsonb; j2 jsonb; ids text[]; begin
  perform public.responder('rv-4', 'C');                -- rv-4 acertada depois de errar
  j := public.caderno_erros('{}', null, 20);
  if (j->>'total')::int <> 3 or jsonb_array_length(j->'itens') <> 3 then
    raise exception 'FALHA: caderno deveria ter rv-1, rv-3, rv-4 (rascunho fora): %', j->'total'; end if;
  if (j->'contagens'->>'recorrentes')::int <> 1 or (j->'contagens'->>'acertadas_depois')::int <> 1
     or (j->'contagens'->>'devidas')::int <> 1 then
    raise exception 'FALHA: contagens %', j->'contagens'; end if;
  if j->>'proximo_cursor' is not null then raise exception 'FALHA: cursor sem próxima página'; end if;
  j := public.caderno_erros('{"recorrentes": true}');
  if (j->>'total')::int <> 1 or j->'itens'->0->>'questao_id' <> 'rv-1' or (j->'itens'->0->>'recorrente')::boolean is not true then
    raise exception 'FALHA: filtro recorrentes %', j; end if;
  j := public.caderno_erros('{"acertada_depois": true}');
  if (j->>'total')::int <> 1 or j->'itens'->0->>'questao_id' <> 'rv-4' then raise exception 'FALHA: filtro acertada_depois %', j; end if;
  j := public.caderno_erros('{"motivo": "pegadinha"}');
  if (j->>'total')::int <> 1 or j->'itens'->0->>'nota_motivo' is null then raise exception 'FALHA: filtro motivo %', j; end if;
  j := public.caderno_erros('{"motivo": "sem_motivo", "materia": "Administrativo"}');
  if (j->>'total')::int <> 2 then raise exception 'FALHA: filtro sem_motivo + matéria %', j->'total'; end if;
  j := public.caderno_erros('{"banca": "Cebraspe", "devidas": true}');
  if (j->>'total')::int <> 1 or j->'itens'->0->>'questao_id' <> 'rv-3' then raise exception 'FALHA: banca + devidas %', j; end if;
  -- paginação: 2 por página
  j := public.caderno_erros('{}', null, 2);
  if jsonb_array_length(j->'itens') <> 2 or j->>'proximo_cursor' is null then raise exception 'FALHA: página 1 %', j; end if;
  j2 := public.caderno_erros('{}', j->>'proximo_cursor', 2);
  select array_agg(x->>'questao_id' order by x->>'questao_id') into ids
    from jsonb_array_elements((j->'itens') || (j2->'itens')) x;
  if ids is distinct from array['rv-1', 'rv-3', 'rv-4'] or jsonb_array_length(j2->'itens') <> 1 then
    raise exception 'FALHA: paginação repetiu ou perdeu itens %', ids; end if;
  begin perform public.caderno_erros('{"motivo": "xx"}'); raise exception 'FALHA: motivo inválido aceito';
  exception when invalid_parameter_value then null; end;
  begin perform public.caderno_erros('{}', 'lixo', 2); raise exception 'FALHA: cursor inválido aceito';
  exception when invalid_parameter_value then null; end;
  raise notice 'ok  caderno_erros: filtros (matéria, banca, motivo, recorrentes, acertada depois, vencidas), contagens e cursor';
end $$;
do $$ declare r record; n int := 0; begin
  for r in select * from public.resumo_erros() loop
    n := n + 1;
    if r.materia = 'Administrativo' and (r.total <> 2 or r.recorrentes <> 0 or r.acertadas_depois <> 1 or r.devidas <> 1) then
      raise exception 'FALHA: resumo Administrativo %', row_to_json(r); end if;
    if r.materia = 'Constitucional' and (r.total <> 1 or r.recorrentes <> 1 or r.dominadas <> 0) then
      raise exception 'FALHA: resumo Constitucional %', row_to_json(r); end if;
  end loop;
  if n <> 2 then raise exception 'FALHA: resumo deveria ter 2 matérias (veio %)', n; end if;
  raise notice 'ok  resumo_erros por matéria: total, recorrentes, acertadas depois, dominadas e vencidas';
end $$;

-- questão sem matéria: o rótulo 'Sem matéria' do resumo também funciona como filtro do caderno
reset role;
update public.questoes set materia = null where id = 'rv-3';
set local role authenticated;
do $$ declare j jsonb; begin
  if not exists (select 1 from public.resumo_erros() r where r.materia = 'Sem matéria') then raise exception 'FALHA: resumo sem o rótulo Sem matéria'; end if;
  j := public.caderno_erros('{"materia": "Sem matéria"}');
  if (j->>'total')::int <> 1 or j->'itens'->0->>'questao_id' <> 'rv-3' then raise exception 'FALHA: filtro Sem matéria %', j; end if;
  raise notice 'ok  filtro "Sem matéria" do caderno bate com o resumo';
end $$;
reset role;
update public.questoes set materia = 'Administrativo' where id = 'rv-3';
set local role authenticated;

-- ------------------------------------------------------------ 6) exportação
do $$ declare j jsonb; begin
  j := public.exportar_meus_dados();
  if jsonb_array_length(j->'revisoes') <> 4 then raise exception 'FALHA: exportação sem revisoes: %', j->'revisoes'; end if;
  if not exists (select 1 from jsonb_array_elements(j->'revisoes') x where x->>'motivo_erro' = 'pegadinha') then
    raise exception 'FALHA: exportação sem o motivo'; end if;
  raise notice 'ok  exportar_meus_dados inclui revisoes';
end $$;

-- ------------------------------------------------------------ 7) isolamento entre contas
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000011a2';
do $$ begin
  if exists (select 1 from public.revisoes) then raise exception 'FALHA: RLS deixou ver cartões de outra conta'; end if;
  if exists (select 1 from public.revisoes_hoje(20)) then raise exception 'FALHA: revisoes_hoje de outra conta'; end if;
  if (public.caderno_erros('{}')->>'total')::int <> 0 or exists (select 1 from public.resumo_erros()) then
    raise exception 'FALHA: caderno/resumo de outra conta'; end if;
  begin perform public.definir_motivo_erro('rv-1', 'outro', null); raise exception 'FALHA: alterou motivo de outra conta';
  exception when no_data_found then null; end;
  if jsonb_array_length(public.exportar_meus_dados()->'revisoes') <> 0 then raise exception 'FALHA: exportação vazou'; end if;
  perform public.responder('rv-1', 'C');                -- acerto de primeira desta conta: sem cartão
  if exists (select 1 from public.revisoes) then raise exception 'FALHA: acerto de primeira (conta 2) criou cartão'; end if;
  raise notice 'ok  RLS: cada conta só vê e altera os próprios cartões';
end $$;

-- ------------------------------------------------------------ 8) anon
set local role anon;
do $$ begin
  begin perform public.revisoes_hoje(20); raise exception 'FALHA: anon chamou revisoes_hoje';
  exception when insufficient_privilege then null; end;
  begin perform public.caderno_erros('{}'); raise exception 'FALHA: anon chamou caderno_erros';
  exception when insufficient_privilege then null; end;
  begin perform public.resumo_erros(); raise exception 'FALHA: anon chamou resumo_erros';
  exception when insufficient_privilege then null; end;
  begin perform public.definir_motivo_erro('rv-1', 'outro', null); raise exception 'FALHA: anon chamou definir_motivo_erro';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.revisoes; raise exception 'FALHA: anon leu revisoes';
  exception when insufficient_privilege then null; end;
  raise notice 'ok  anon bloqueado (RPCs e tabela)';
end $$;
rollback;
