-- Migração 0013 (cadernos personalizados): CRUD, filtros normalizados,
-- questões por filtro (entram sozinhas) e escolhidas à mão, gabarito escondido
-- (mesma regra de buscar_questoes), progresso por ciclo e reinício sem perder
-- tentativas, compartilhamento público e duplicação, isolamento entre contas
-- (IDOR), limites por gatilho e anon. Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000013a1','cad1@x'),
  ('00000000-0000-0000-0000-0000000013a2','cad2@x'),
  ('00000000-0000-0000-0000-0000000013a3','cad3@x')
  on conflict do nothing;
insert into public.perfis (user_id) values
  ('00000000-0000-0000-0000-0000000013a1'),('00000000-0000-0000-0000-0000000013a2'),('00000000-0000-0000-0000-0000000013a3')
  on conflict do nothing;
insert into public.questoes (id, src, dono, area, banca, materia, tipo, enun, gab, obs, ordem, situacao) values
  ('cd-1', 'oficial', null, 'Direito', 'FGV', 'Constitucional', 'CE', 'Item 1', 'C', 'coment 1', 9001, 'ativa'),
  ('cd-2', 'oficial', null, 'Direito', 'FGV', 'Constitucional', 'CE', 'Item 2', 'E', 'coment 2', 9002, 'ativa'),
  ('cd-3', 'oficial', null, 'Direito', 'FGV', 'Administrativo', 'CE', 'Item 3', 'C', 'coment 3', 9003, 'ativa'),
  ('cd-4', 'oficial', null, 'Direito', 'Cebraspe', 'Constitucional', 'CE', 'Item 4', 'C', null, 9004, 'ativa'),
  ('cd-5', 'oficial', null, 'Direito', 'FGV', 'Constitucional', 'CE', 'Item 5 rascunho', 'C', null, 9005, 'rascunho'),
  ('u-cd6', 'minha', '00000000-0000-0000-0000-0000000013a2', 'Direito', 'FGV', 'Constitucional', 'CE', 'Particular da conta 2', 'C', 'segredo', null, 'ativa'),
  ('u-cd7', 'minha', '00000000-0000-0000-0000-0000000013a1', 'Direito', 'FGV', 'Administrativo', 'CE', 'Particular da conta 1', 'E', 'minha obs', null, 'ativa')
  on conflict do nothing;

create temp table ids (k text primary key, v text);
grant select, insert, update on ids to authenticated, anon;

set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000013a1';

-- ------------------------------------------------------------ 1) CRUD e filtros
do $$ declare j jsonb; k jsonb; begin
  j := public.salvar_caderno(null, '  Constitucional FGV  ', 'Só FGV',
         '{"banca":"FGV","materia":"Constitucional","area":"","lixo":"x","favoritas":false}'::jsonb, false);
  if j->>'nome' <> 'Constitucional FGV' or j->>'descricao' <> 'Só FGV' or (j->>'publico')::boolean
     or (j->>'ciclo')::int <> 1 or length(j->>'codigo') <> 16 or j ? 'user_id' then
    raise exception 'FALHA: caderno criado %', j; end if;
  if j->'filtros' <> '{"banca":"FGV","materia":"Constitucional"}'::jsonb then
    raise exception 'FALHA: filtros não normalizados: %', j->'filtros'; end if;
  insert into ids values ('filtro', j->>'id'), ('codigo', j->>'codigo');
  k := public.salvar_caderno(null, 'Escolhidas', '', null, null);
  if k->'filtros' <> '{}'::jsonb then raise exception 'FALHA: caderno sem filtros %', k; end if;
  insert into ids values ('manual', k->>'id');
  -- edição: nome muda, filtros/publico nulos mantêm
  j := public.salvar_caderno((j->>'id')::uuid, 'Constitucional (FGV)', 'Só FGV', null, null);
  if j->>'nome' <> 'Constitucional (FGV)' or j->'filtros' <> '{"banca":"FGV","materia":"Constitucional"}'::jsonb then
    raise exception 'FALHA: edição %', j; end if;
  begin perform public.salvar_caderno(null, '   ', '', null, null); raise exception 'FALHA: nome vazio aceito';
  exception when invalid_parameter_value then null; end;
  begin perform public.salvar_caderno(null, repeat('x', 121), '', null, null); raise exception 'FALHA: nome de 121 aceito';
  exception when invalid_parameter_value then null; end;
  begin perform public.salvar_caderno(null, 'ok', repeat('x', 1001), null, null); raise exception 'FALHA: descrição de 1001 aceita';
  exception when invalid_parameter_value then null; end;
  begin perform public.salvar_caderno(null, 'ok', '', '{"ano":"abc"}', null); raise exception 'FALHA: ano inválido aceito';
  exception when invalid_parameter_value then null; end;
  begin perform public.salvar_caderno(null, 'ok', '', '[1]', null); raise exception 'FALHA: filtros não-objeto aceitos';
  exception when invalid_parameter_value then null; end;
  if (select count(*) from public.meus_cadernos()) <> 2 then raise exception 'FALHA: meus_cadernos deveria listar 2'; end if;
  raise notice 'ok  criar/editar caderno, filtros normalizados (só chaves da busca), validações de nome/descrição/filtros';
end $$;

-- ------------------------------------------------------------ 2) escolhidas à mão
do $$ declare j jsonb; v_m uuid := (select v::uuid from ids where k = 'manual'); begin
  j := public.adicionar_ao_caderno(v_m, array['cd-3', 'cd-5', 'u-cd6', 'u-cd7', 'nao-existe', 'cd-3']);
  if (j->>'adicionadas')::int <> 2 or (j->>'ignoradas')::int <> 4 or (j->>'n_manuais')::int <> 2 then
    raise exception 'FALHA: adicionar (rascunho, de outra conta, inexistente e repetida ignoradas) %', j; end if;
  j := public.adicionar_ao_caderno(v_m, array['cd-3']);
  if (j->>'adicionadas')::int <> 0 or (j->>'n_manuais')::int <> 2 then raise exception 'FALHA: readicionar %', j; end if;
  if (select array_agg(questao_id order by posicao) from public.caderno_questoes where caderno_id = v_m) <> array['cd-3', 'u-cd7'] then
    raise exception 'FALHA: posições'; end if;
  if not public.remover_do_caderno(v_m, 'u-cd7') or public.remover_do_caderno(v_m, 'u-cd7') then
    raise exception 'FALHA: remover deveria devolver true e depois false'; end if;
  perform public.adicionar_ao_caderno(v_m, array['u-cd7']);
  if (select n_manuais from public.cadernos where id = v_m) <> 2 then raise exception 'FALHA: contador após remover/adicionar'; end if;
  begin perform public.adicionar_ao_caderno(v_m, array_fill('cd-1'::text, array[501])); raise exception 'FALHA: 501 ids aceitos';
  exception when invalid_parameter_value then null; end;
  raise notice 'ok  adicionar/remover: ignora rascunho, questão de outra conta, inexistente e repetida; contador e posição';
end $$;

-- ------------------------------------------------------------ 3) questões do caderno e gabarito
do $$ declare r record; n int; v_f uuid := (select v::uuid from ids where k = 'filtro'); v_m uuid := (select v::uuid from ids where k = 'manual'); begin
  select array_agg(id order by ordem) as ids, bool_or(gab is not null) as gab, bool_or(obs is not null) as obs, bool_or(manual) as manual
    into r from public.questoes_do_caderno(v_f, null, 20);
  if r.ids <> array['cd-1', 'cd-2'] then raise exception 'FALHA: filtro deveria trazer cd-1 e cd-2 (sem rascunho/particular alheia), veio %', r.ids; end if;
  if r.gab or r.obs then raise exception 'FALHA: gabarito/comentário vazou antes de responder'; end if;
  if r.manual then raise exception 'FALHA: questões do filtro marcadas como manuais'; end if;
  -- manual: oficial não respondida sem gabarito; questão própria com gabarito
  for r in select * from public.questoes_do_caderno(v_m, null, 20) loop
    if r.id = 'cd-3' and (r.gab is not null or r.obs is not null or not r.manual) then raise exception 'FALHA: cd-3 vazou %', row_to_json(r); end if;
    if r.id = 'u-cd7' and (r.gab <> 'E' or r.obs <> 'minha obs') then raise exception 'FALHA: questão própria sem gabarito'; end if;
  end loop;
  -- paginação com o mesmo cursor da buscar_questoes
  select array_agg(id) into r from public.questoes_do_caderno(v_f, '9001:cd-1', 20);
  if (select array_agg(id) from public.questoes_do_caderno(v_f, '9001:cd-1', 20)) <> array['cd-2'] then raise exception 'FALHA: cursor'; end if;
  if (select count(*) from public.questoes_do_caderno(v_f, null, 1)) <> 1 then raise exception 'FALHA: limite'; end if;
  begin perform public.questoes_do_caderno(v_f, 'abc', 20); raise exception 'FALHA: cursor inválido aceito';
  exception when invalid_parameter_value then null; end;
  raise notice 'ok  questoes_do_caderno: só visíveis, gabarito/comentário escondidos até responder, cursor e limite';
end $$;

-- questão nova compatível entra sozinha (filtro); publicar rascunho também
reset role;
insert into public.questoes (id, src, area, banca, materia, tipo, enun, gab, ordem) values
  ('cd-8', 'oficial', 'Direito', 'FGV', 'Constitucional', 'CE', 'Item 8 novo', 'C', 9008);
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000013a1';
do $$ declare v_f uuid := (select v::uuid from ids where k = 'filtro'); begin
  if (select array_agg(id order by ordem) from public.questoes_do_caderno(v_f, null, 20)) <> array['cd-1', 'cd-2', 'cd-8'] then
    raise exception 'FALHA: questão nova compatível não entrou'; end if;
  raise notice 'ok  questão nova que casa com os filtros entra sozinha no caderno';
end $$;

-- ------------------------------------------------------------ 4) progresso e reinício
do $$ declare j jsonb; r record; v_f uuid := (select v::uuid from ids where k = 'filtro'); begin
  perform public.responder('cd-1', 'C');   -- acerto
  perform public.responder('cd-2', 'C');   -- erro (gabarito E)
  j := public.progresso_caderno(v_f);
  if (j->>'total')::int <> 3 or (j->>'respondidas')::int <> 2 or (j->>'acertos')::int <> 1 or (j->>'ciclo')::int <> 1 then
    raise exception 'FALHA: progresso %', j; end if;
  if j->'por_materia' <> '[{"materia":"Constitucional","total":3,"respondidas":2,"acertos":1}]'::jsonb then
    raise exception 'FALHA: por matéria %', j->'por_materia'; end if;
  select * into r from public.questoes_do_caderno(v_f, null, 20) where id = 'cd-1';
  if r.gab <> 'C' or r.obs <> 'coment 1' or not r.respondida_ciclo or not r.acertou_ciclo then
    raise exception 'FALHA: cd-1 respondida %', row_to_json(r); end if;
  select * into r from public.questoes_do_caderno(v_f, null, 20) where id = 'cd-8';
  if r.gab is not null or r.respondida_ciclo then raise exception 'FALHA: cd-8 deveria seguir sem gabarito'; end if;
  if (select acertos from public.meus_cadernos() where id = v_f) <> 1 or (select respondidas from public.meus_cadernos() where id = v_f) <> 2 then
    raise exception 'FALHA: progresso na lista'; end if;
  raise notice 'ok  progresso do ciclo (total, respondidas, acertos, por matéria) e gabarito liberado só da respondida';
end $$;
-- as respostas acima ficam "antes" do reinício (na mesma transação now() não anda)
reset role;
update public.tentativas set criada_em = criada_em - interval '1 minute'
 where user_id = '00000000-0000-0000-0000-0000000013a1';
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000013a1';
do $$ declare j jsonb; n int; v_f uuid := (select v::uuid from ids where k = 'filtro'); begin
  n := (select count(*) from public.tentativas);
  j := public.reiniciar_caderno(v_f);
  if (j->>'ciclo')::int <> 2 then raise exception 'FALHA: reiniciar %', j; end if;
  if (select count(*) from public.tentativas) <> n or n <> 2 then raise exception 'FALHA: reiniciar apagou tentativas'; end if;
  if not exists (select 1 from public.respostas where questao_id = 'cd-1') then raise exception 'FALHA: reiniciar apagou respostas'; end if;
  j := public.progresso_caderno(v_f);
  if (j->>'respondidas')::int <> 0 or (j->>'acertos')::int <> 0 or (j->>'total')::int <> 3 then
    raise exception 'FALHA: progresso após reiniciar %', j; end if;
  if exists (select 1 from public.questoes_do_caderno(v_f, null, 20) where respondida_ciclo) then
    raise exception 'FALHA: respondida_ciclo após reiniciar'; end if;
  perform public.responder('cd-2', 'E');
  j := public.progresso_caderno(v_f);
  if (j->>'respondidas')::int <> 1 or (j->>'acertos')::int <> 1 then raise exception 'FALHA: progresso no ciclo 2 %', j; end if;
  if (select count(*) from public.tentativas) <> 3 then raise exception 'FALHA: histórico'; end if;
  raise notice 'ok  reiniciar: ciclo 2 zera o progresso, tentativas e respostas antigas continuam';
end $$;

-- ------------------------------------------------------------ 5) IDOR (conta 2 tenta o caderno da conta 1)
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000013a2';
do $$ declare v_f uuid := (select v::uuid from ids where k = 'filtro'); v_m uuid := (select v::uuid from ids where k = 'manual');
              v_cod text := (select v from ids where k = 'codigo'); begin
  if exists (select 1 from public.meus_cadernos()) or exists (select 1 from public.cadernos)
     or exists (select 1 from public.caderno_questoes) then
    raise exception 'FALHA: conta 2 enxerga cadernos da conta 1'; end if;
  begin perform public.questoes_do_caderno(v_f, null, 20); raise exception 'FALHA: IDOR questoes_do_caderno';
  exception when raise_exception then if sqlerrm <> 'Caderno não encontrado.' then raise; end if; end;
  begin perform public.progresso_caderno(v_f); raise exception 'FALHA: IDOR progresso';
  exception when raise_exception then if sqlerrm <> 'Caderno não encontrado.' then raise; end if; end;
  begin perform public.salvar_caderno(v_f, 'roubado', '', null, true); raise exception 'FALHA: IDOR salvar';
  exception when raise_exception then if sqlerrm <> 'Caderno não encontrado.' then raise; end if; end;
  begin perform public.excluir_caderno(v_f); raise exception 'FALHA: IDOR excluir';
  exception when raise_exception then if sqlerrm <> 'Caderno não encontrado.' then raise; end if; end;
  begin perform public.adicionar_ao_caderno(v_m, array['cd-1']); raise exception 'FALHA: IDOR adicionar';
  exception when raise_exception then if sqlerrm <> 'Caderno não encontrado.' then raise; end if; end;
  begin perform public.remover_do_caderno(v_m, 'cd-3'); raise exception 'FALHA: IDOR remover';
  exception when raise_exception then if sqlerrm <> 'Caderno não encontrado.' then raise; end if; end;
  begin perform public.reiniciar_caderno(v_f); raise exception 'FALHA: IDOR reiniciar';
  exception when raise_exception then if sqlerrm <> 'Caderno não encontrado.' then raise; end if; end;
  begin perform public.duplicar_caderno(v_f, null); raise exception 'FALHA: IDOR duplicar por id';
  exception when raise_exception then if sqlerrm <> 'Caderno não encontrado.' then raise; end if; end;
  begin perform public.duplicar_caderno(null, v_cod); raise exception 'FALHA: duplicou caderno privado pelo código';
  exception when raise_exception then if sqlerrm <> 'Caderno não encontrado.' then raise; end if; end;
  begin perform public.caderno_publico(v_cod); raise exception 'FALHA: caderno privado visível pelo código';
  exception when raise_exception then if sqlerrm not like 'Caderno não encontrado%' then raise; end if; end;
  begin insert into public.cadernos (user_id, nome) values ('00000000-0000-0000-0000-0000000013a1', 'x'); raise exception 'FALHA: insert direto';
  exception when insufficient_privilege then null; end;
  begin update public.cadernos set publico = true; raise exception 'FALHA: update direto';
  exception when insufficient_privilege then null; end;
  begin insert into public.caderno_questoes (caderno_id, questao_id) values (v_m, 'cd-1'); raise exception 'FALHA: insert direto em caderno_questoes';
  exception when insufficient_privilege then null; end;
  raise notice 'ok  IDOR: outra conta não lê, edita, exclui, reinicia, duplica nem vê pelo código um caderno privado';
end $$;
reset role;
do $$ begin
  if (select nome from public.cadernos where id = (select v::uuid from ids where k = 'filtro')) <> 'Constitucional (FGV)'
     or (select publico from public.cadernos where id = (select v::uuid from ids where k = 'filtro')) then
    raise exception 'FALHA: caderno da conta 1 foi alterado'; end if;
end $$;
set local role authenticated;

-- ------------------------------------------------------------ 6) público e duplicação
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000013a1';
do $$ declare v_m uuid := (select v::uuid from ids where k = 'manual'); j jsonb; begin
  j := public.salvar_caderno(v_m, 'Escolhidas', 'Minha seleção', null, true);
  if not (j->>'publico')::boolean then raise exception 'FALHA: tornar público'; end if;
  update ids set v = j->>'codigo' where k = 'codigo';
  j := public.duplicar_caderno(v_m, null);   -- duplicar o próprio
  if j->>'nome' <> 'Escolhidas (cópia)' or (j->>'publico')::boolean or (j->>'n_manuais')::int <> 2 or j->>'codigo' = (select v from ids where k = 'codigo') then
    raise exception 'FALHA: duplicar o próprio %', j; end if;
  raise notice 'ok  tornar público e duplicar o próprio caderno (cópia privada, código novo)';
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000013a2';
do $$ declare v_cod text := (select v from ids where k = 'codigo'); j jsonb; r record; begin
  j := public.caderno_publico(v_cod);
  if j->>'nome' <> 'Escolhidas' or j->>'descricao' <> 'Minha seleção' or (j->>'meu')::boolean then raise exception 'FALHA: caderno_publico %', j; end if;
  if j ? 'user_id' or j ? 'id' or j::text like '%cad1@x%' or j::text like '%0000000013a1%' then
    raise exception 'FALHA: caderno_publico expôs o dono %', j; end if;
  if (j->>'total')::int <> 1 or (j->>'manuais')::int <> 1 then
    raise exception 'FALHA: caderno_publico deveria contar só a oficial (não a particular do dono) %', j; end if;
  j := public.duplicar_caderno(null, v_cod);
  if j->>'nome' <> 'Escolhidas' or (j->>'publico')::boolean or (j->>'n_manuais')::int <> 1 then raise exception 'FALHA: duplicar público %', j; end if;
  if (select array_agg(questao_id) from public.caderno_questoes where caderno_id = (j->>'id')::uuid) <> array['cd-3'] then
    raise exception 'FALHA: cópia levou questão particular do dono'; end if;
  select array_agg(id) as ids, bool_or(gab is not null) as gab into r from public.questoes_do_caderno((j->>'id')::uuid, null, 20);
  if r.ids <> array['cd-3'] or r.gab then raise exception 'FALHA: cópia vazou gabarito ou questão %', row_to_json(r); end if;
  if (select count(*) from public.meus_cadernos()) <> 1 then raise exception 'FALHA: cópia não aparece para a conta 2'; end if;
  if jsonb_array_length(public.exportar_meus_dados()->'tentativas') <> 0 then raise exception 'FALHA: exportação'; end if;
  raise notice 'ok  caderno público: metadados sem dono; duplicar copia só questões visíveis, cópia privada e sem gabarito';
end $$;

-- ------------------------------------------------------------ 7) excluir
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000013a1';
do $$ declare v_m uuid := (select v::uuid from ids where k = 'manual'); v_cod text := (select v from ids where k = 'codigo'); begin
  if not public.excluir_caderno(v_m) then raise exception 'FALHA: excluir'; end if;
  if exists (select 1 from public.cadernos where id = v_m) or exists (select 1 from public.caderno_questoes where caderno_id = v_m) then
    raise exception 'FALHA: excluir deixou linhas'; end if;
  begin perform public.excluir_caderno(v_m); raise exception 'FALHA: excluir duas vezes';
  exception when raise_exception then if sqlerrm <> 'Caderno não encontrado.' then raise; end if; end;
  begin perform public.caderno_publico(v_cod); raise exception 'FALHA: caderno excluído ainda público';
  exception when raise_exception then if sqlerrm not like 'Caderno não encontrado%' then raise; end if; end;
  raise notice 'ok  excluir apaga o caderno e as questões escolhidas (cópia da outra conta continua)';
end $$;

-- ------------------------------------------------------------ 8) limites (gatilhos)
reset role;
insert into public.cadernos (user_id, nome) select '00000000-0000-0000-0000-0000000013a3', 'c' || g from generate_series(1, 199) g;
insert into public.questoes (id, src, area, banca, materia, tipo, enun, gab)
  select 'lote-' || g, 'oficial', 'Lote', 'Lote', 'Lote', 'CE', 'Lote ' || g, 'C' from generate_series(1, 5001) g;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000013a3';
do $$ declare j jsonb; v uuid; i int; begin
  j := public.salvar_caderno(null, 'O 200º', '', null, null);   -- 200º: ainda cabe
  v := (j->>'id')::uuid;
  begin perform public.salvar_caderno(null, 'O 201º', '', null, null); raise exception 'FALHA: 201º caderno aceito';
  exception when raise_exception then if sqlerrm not like 'Limite de 200 cadernos%' then raise; end if; end;
  for i in 0..9 loop
    perform public.adicionar_ao_caderno(v, array(select 'lote-' || g from generate_series(i * 500 + 1, i * 500 + 500) g));
  end loop;
  if (select n_manuais from public.cadernos where id = v) <> 5000 then raise exception 'FALHA: 5000 questões'; end if;
  begin perform public.adicionar_ao_caderno(v, array['lote-5001']); raise exception 'FALHA: 5001ª questão aceita';
  exception when raise_exception then if sqlerrm not like 'Limite de 5000%' then raise; end if; end;
  perform public.remover_do_caderno(v, 'lote-1');
  j := public.adicionar_ao_caderno(v, array['lote-5001']);
  if (j->>'adicionadas')::int <> 1 or (j->>'n_manuais')::int <> 5000 then raise exception 'FALHA: depois de remover deveria caber %', j; end if;
  begin perform public.duplicar_caderno(v, null); raise exception 'FALHA: duplicar passou do limite de cadernos';
  exception when raise_exception then if sqlerrm not like 'Limite de 200 cadernos%' then raise; end if; end;
  raise notice 'ok  limites por gatilho: 200 cadernos por conta e 5000 questões escolhidas por caderno';
end $$;
reset role;
do $$ begin
  begin
    insert into public.cadernos (user_id, nome) values ('00000000-0000-0000-0000-0000000013a3', 'direto');
    raise exception 'FALHA: gatilho não barrou insert direto do 201º';
  exception when raise_exception then if sqlerrm not like 'Limite de 200%' then raise; end if; end;
  raise notice 'ok  o gatilho vale também fora das RPCs';
end $$;

-- ------------------------------------------------------------ 9) anon
set local role anon;
do $$ declare u uuid := gen_random_uuid(); begin
  begin perform public.meus_cadernos(); raise exception 'FALHA: anon meus_cadernos'; exception when insufficient_privilege then null; end;
  begin perform public.salvar_caderno(null, 'x', '', null, null); raise exception 'FALHA: anon salvar'; exception when insufficient_privilege then null; end;
  begin perform public.excluir_caderno(u); raise exception 'FALHA: anon excluir'; exception when insufficient_privilege then null; end;
  begin perform public.adicionar_ao_caderno(u, array['cd-1']); raise exception 'FALHA: anon adicionar'; exception when insufficient_privilege then null; end;
  begin perform public.remover_do_caderno(u, 'cd-1'); raise exception 'FALHA: anon remover'; exception when insufficient_privilege then null; end;
  begin perform public.duplicar_caderno(null, 'x'); raise exception 'FALHA: anon duplicar'; exception when insufficient_privilege then null; end;
  begin perform public.reiniciar_caderno(u); raise exception 'FALHA: anon reiniciar'; exception when insufficient_privilege then null; end;
  begin perform public.questoes_do_caderno(u, null, 20); raise exception 'FALHA: anon questoes'; exception when insufficient_privilege then null; end;
  begin perform public.progresso_caderno(u); raise exception 'FALHA: anon progresso'; exception when insufficient_privilege then null; end;
  begin perform public.caderno_publico('x'); raise exception 'FALHA: anon caderno_publico'; exception when insufficient_privilege then null; end;
  begin perform 1 from public.cadernos; raise exception 'FALHA: anon leu cadernos'; exception when insufficient_privilege then null; end;
  begin perform 1 from public.caderno_questoes; raise exception 'FALHA: anon leu caderno_questoes'; exception when insufficient_privilege then null; end;
  raise notice 'ok  anon bloqueado (RPCs e tabelas)';
end $$;
-- funções internas não são chamáveis pelo navegador
set local role authenticated;
do $$ begin
  begin perform public.caderno_ids('00000000-0000-0000-0000-0000000013a1', gen_random_uuid()); raise exception 'FALHA: caderno_ids exposta';
  exception when insufficient_privilege then null; end;
  begin perform public.caderno_situacao('00000000-0000-0000-0000-0000000013a1', gen_random_uuid()); raise exception 'FALHA: caderno_situacao exposta';
  exception when insufficient_privilege then null; end;
  raise notice 'ok  auxiliares internas (caderno_ids, caderno_situacao) sem permissão para authenticated';
end $$;
rollback;
