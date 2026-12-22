-- Migração 0018 (taxonomia): normalização e backfill, gatilho em questoes
-- (oficial × usuário, ids não podem ser forjados), apelidos ao recarregar as
-- oficiais, permissões, árvore de assuntos, classificação em lote, filtro
-- "assunto" na busca/cadernos/simulados, renomear e mesclar (cadernos, pesos de
-- simulados em andamento, simulados finalizados intactos).
-- Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000016a1','tx1@x'),
  ('00000000-0000-0000-0000-0000000016a2','tx2@x'),
  ('00000000-0000-0000-0000-0000000016a8','txed@x'),
  ('00000000-0000-0000-0000-0000000016a9','txadm@x') on conflict do nothing;
insert into public.perfis (user_id) select id from auth.users where email in ('tx1@x','tx2@x','txed@x','txadm@x') on conflict do nothing;
update public.perfis set papel = 'admin'  where user_id = '00000000-0000-0000-0000-0000000016a9';
update public.perfis set papel = 'editor' where user_id = '00000000-0000-0000-0000-0000000016a8';
create temporary table v (k text primary key, n int, u uuid, j jsonb);
grant all on v to authenticated;

-- ------------------------------------------------------------ 1) gatilho: oficiais
insert into public.questoes (id, src, area, banca, orgao, materia, tipo, enun, gab, ordem) values
  ('tx-c-1', 'oficial', 'TaxÁrea', 'Banca Tx',   'Órgão Tx', 'Matéria Um',     'CE', 'Um primeiro', 'C', 900001),
  ('tx-c-2', 'oficial', 'taxarea', ' BANCA  tx', 'orgao tx', 'MATERIA  um ',   'CE', 'Um segundo',  'C', 900002),
  ('tx-c-3', 'oficial', 'TaxÁrea', 'Banca Tx',   null,       'Matéria Um',     'CE', 'Um terceiro transformador', 'C', 900003),
  ('tx-c-4', 'oficial', 'TaxÁrea', 'Banca Tx',   null,       'Matéria Um',     'CE', 'Um quarto',   'C', 900004),
  ('tx-d-1', 'oficial', 'TaxÁrea', 'Banca Tx',   null,       'Matéria Dois',   'CE', 'Dois a',      'C', 900005),
  ('tx-d-2', 'oficial', 'TaxÁrea', 'Banca Tx',   null,       'Matéria Dois',   'CE', 'Dois b',      'C', 900006),
  ('tx-o-1', 'oficial', 'TaxOutra', 'Banca Tx',  null,       'Matéria Um',     'CE', 'Outra área',  'C', 900007),
  ('tx-n-1', 'oficial', 'TaxÁrea', null,         null,       null,             'CE', 'Sem matéria', 'C', 900008);
insert into public.questoes (id, src, area, banca, materia, tipo, enun, gab, situacao) values
  ('tx-r-1', 'oficial', 'TaxÁrea', 'Banca Tx', 'Matéria Um', 'CE', 'rascunho', 'C', 'rascunho');
do $$ declare d int; begin
  select disciplina_id into d from public.questoes where id = 'tx-c-1';
  if d is null or (select count(*) from public.questoes where disciplina_id = d) <> 5 then raise exception 'FALHA: grafias diferentes deveriam cair na mesma matéria'; end if;
  if (select materia || '|' || area from public.questoes where id = 'tx-c-2') <> 'Matéria Um|TaxÁrea' then raise exception 'FALHA: oficial não recebeu o nome da taxonomia'; end if;
  if (select count(distinct banca_id) from public.questoes where id in ('tx-c-1', 'tx-c-2')) <> 1
     or (select count(distinct orgao_id) from public.questoes where id in ('tx-c-1', 'tx-c-2')) <> 1 then raise exception 'FALHA: banca/órgão'; end if;
  if (select disciplina_id from public.questoes where id = 'tx-o-1') = d then raise exception 'FALHA: mesma matéria em áreas diferentes deveria ser separada'; end if;
  if (select disciplina_id from public.questoes where id = 'tx-n-1') is not null then raise exception 'FALHA: sem matéria deveria ficar sem id'; end if;
  if exists (select 1 from public.questoes where dono is null and coalesce(btrim(materia), '') <> '' and disciplina_id is null) then raise exception 'FALHA: oficial sem disciplina_id'; end if;
  if (select slug from public.disciplinas where id = d) <> 'materia-um' then raise exception 'FALHA: slug'; end if;
  insert into v (k, n) values ('um', d), ('dois', (select disciplina_id from public.questoes where id = 'tx-d-1')), ('outra', (select disciplina_id from public.questoes where id = 'tx-o-1'));
  begin insert into public.disciplinas (area, nome) values ('TAXAREA', 'materia UM'); raise exception 'FALHA: matéria repetida aceita'; exception when unique_violation then null; end;
  begin insert into public.bancas (nome) values ('BANCA TX'); raise exception 'FALHA: banca repetida aceita'; exception when unique_violation then null; end;
  raise notice 'ok  oficiais: referência criada uma vez só, texto trocado pelo nome da taxonomia, ids preenchidos';
end $$;

-- ------------------------------------------------------------ 2) questão de usuário
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000016a1';
do $$ declare q record; um int := (select n from v where k = 'um'); begin
  insert into public.questoes (id, dono, src, area, banca, orgao, materia, tipo, enun, gab, disciplina_id, banca_id)
  values ('u-tx-1', '00000000-0000-0000-0000-0000000016a1', 'minha', 'TaxArea', 'banca tx', 'Órgão Inventado', ' materia um', 'CE', 'minha', 'C',
          (select n from v where k = 'dois'), null);
  select * into q from public.questoes where id = 'u-tx-1';
  if q.materia <> ' materia um' or q.area <> 'TaxArea' or q.banca <> 'banca tx' then raise exception 'FALHA: texto da pessoa foi alterado: %', to_jsonb(q); end if;
  if q.disciplina_id is distinct from um or q.banca_id is null or q.orgao_id is not null then raise exception 'FALHA: ids da questão própria: %', to_jsonb(q); end if;
  update public.questoes set disciplina_id = (select n from v where k = 'dois'), banca_id = null where id = 'u-tx-1';
  select * into q from public.questoes where id = 'u-tx-1';
  if q.disciplina_id is distinct from um or q.banca_id is null then raise exception 'FALHA: id forjado no update'; end if;
  insert into public.questoes (id, dono, src, area, banca, materia, tipo, enun, gab, disciplina_id)
  values ('u-tx-2', '00000000-0000-0000-0000-0000000016a1', 'minha', 'TaxÁrea', 'Banca Só Minha', 'Matéria Só Minha', 'CE', 'minha 2', 'C', um);
  if (select disciplina_id from public.questoes where id = 'u-tx-2') is not null then raise exception 'FALHA: id forjado no insert'; end if;
  if exists (select 1 from public.disciplinas where nome = 'Matéria Só Minha') or exists (select 1 from public.bancas where nome = 'Banca Só Minha')
     or exists (select 1 from public.orgaos where nome = 'Órgão Inventado') then raise exception 'FALHA: usuário criou referência'; end if;
  begin insert into public.questoes (id, src, area, materia, tipo, enun, gab) values ('tx-hack', 'oficial', 'TaxÁrea', 'Hack', 'CE', 'x', 'C');
    raise exception 'FALHA: usuário criou oficial'; exception when insufficient_privilege then null; end;
  if exists (select 1 from public.disciplinas where nome = 'Hack') then raise exception 'FALHA: referência criada por insert recusado'; end if;
  raise notice 'ok  questão própria: só casa com o que existe, texto intacto, ids não podem ser forjados';
end $$;

-- ------------------------------------------------------------ 3) permissões
do $$ declare c text; begin
  foreach c in array array[
    $q$insert into public.disciplinas (area, nome) values ('a', 'b')$q$, $q$update public.disciplinas set nome = 'x'$q$,
    $q$insert into public.disciplinas_apelidos values ('a', 'b', 'b', 1)$q$, $q$insert into public.bancas (nome) values ('x')$q$,
    $q$insert into public.orgaos (nome) values ('x')$q$, $q$insert into public.assuntos (disciplina_id, nome) values (1, 'x')$q$,
    $q$insert into public.questao_assuntos (questao_id, assunto_id) values ('tx-c-1', 1)$q$, $q$delete from public.questao_assuntos$q$,
    $q$select public.admin_taxonomia()$q$, $q$select public.admin_salvar_disciplina(null, 'a', 'b')$q$, $q$select public.admin_mesclar_disciplinas(1, 2)$q$,
    $q$select public.admin_salvar_assunto(null, 1, null, 'x')$q$, $q$select public.admin_classificar_questoes(array['tx-c-1'], 1)$q$,
    $q$select public.admin_questoes_taxonomia()$q$, $q$select public.taxo_propagar_nome(1, 'a', 'b', 'c')$q$] loop
    begin execute c; raise exception 'FALHA: estudante conseguiu: %', c; exception when insufficient_privilege then null; end;
  end loop;
  if (select count(*) from public.disciplinas) = 0 then raise exception 'FALHA: leitura das referências'; end if;
  raise notice 'ok  permissões: estudante só lê; RPCs admin_* e auxiliares recusadas (42501)';
end $$;
reset role;
set local role anon;
do $$ begin
  begin perform 1 from public.disciplinas; raise exception 'FALHA: anon leu'; exception when insufficient_privilege then null; end;
  begin perform public.assuntos_filtros(); raise exception 'FALHA: anon chamou assuntos_filtros'; exception when insufficient_privilege then null; end;
end $$;
reset role;

-- ------------------------------------------------------------ 4) assuntos (editor)
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000016a8';
do $$ declare um int := (select n from v where k = 'um'); dois int := (select n from v where k = 'dois'); a int; b int; c int; x int; j jsonb; begin
  a := (public.admin_salvar_assunto(null, um, null, 'Raiz A') ->> 'id')::int;
  b := (public.admin_salvar_assunto(null, um, a, 'Filho B') ->> 'id')::int;
  c := (public.admin_salvar_assunto(null, um, b, 'Neto C') ->> 'id')::int;
  begin perform public.admin_salvar_assunto(null, um, c, 'Nível 4'); raise exception 'FALHA: 4 níveis'; exception when invalid_parameter_value then null; end;
  begin perform public.admin_salvar_assunto(a, um, c, 'Raiz A'); raise exception 'FALHA: ciclo'; exception when invalid_parameter_value then null; end;
  begin perform public.admin_salvar_assunto(a, um, a, 'Raiz A'); raise exception 'FALHA: pai de si mesmo'; exception when invalid_parameter_value then null; end;
  begin perform public.admin_salvar_assunto(null, um, null, 'RAIZ  á'); raise exception 'FALHA: raiz repetida'; exception when unique_violation then null; end;
  begin perform public.admin_salvar_assunto(null, um, a, 'filho b'); raise exception 'FALHA: filho repetido'; exception when unique_violation then null; end;
  begin perform public.admin_salvar_assunto(null, dois, a, 'x'); raise exception 'FALHA: pai de outra matéria'; exception when invalid_parameter_value then null; end;
  -- mover uma subárvore que passaria de 3 níveis
  x := (public.admin_salvar_assunto(null, um, null, 'Solto') ->> 'id')::int;
  begin perform public.admin_salvar_assunto(a, um, x, 'Raiz A'); raise exception 'FALHA: subárvore passou de 3 níveis'; exception when invalid_parameter_value then null; end;
  perform public.admin_salvar_assunto(x, um, a, 'Solto movido');
  if (select pai_id from public.assuntos where id = x) <> a then raise exception 'FALHA: mover assunto'; end if;
  -- classificar
  j := public.admin_classificar_questoes(array['tx-c-1', 'tx-c-1', 'tx-r-1'], c);
  if (j ->> 'alteradas')::int <> 2 then raise exception 'FALHA: classificar %', j; end if;
  j := public.admin_classificar_questoes(array['tx-c-2'], a);
  j := public.admin_classificar_questoes(array['tx-c-1'], a);
  begin perform public.admin_classificar_questoes(array['tx-c-3', 'tx-d-1'], a); raise exception 'FALHA: questão de outra matéria'; exception when invalid_parameter_value then null; end;
  if exists (select 1 from public.questao_assuntos where questao_id = 'tx-c-3') then raise exception 'FALHA: lote recusado gravou parte'; end if;
  begin perform public.admin_classificar_questoes(array['u-tx-1'], a); raise exception 'FALHA: questão de usuário'; exception when invalid_parameter_value then null; end;
  begin perform public.admin_classificar_questoes((select array_agg('q' || g) from generate_series(1, 201) g), a); raise exception 'FALHA: 201 questões'; exception when invalid_parameter_value then null; end;
  perform public.admin_classificar_questoes(array['tx-c-4'], x);
  if (public.admin_classificar_questoes(array['tx-c-4', 'tx-c-3'], x, true) ->> 'alteradas')::int <> 1 then raise exception 'FALHA: remover'; end if;
  insert into v (k, n) values ('a', a), ('b', b), ('c', c), ('x', x);
  -- lista para classificar
  j := public.admin_questoes_taxonomia(jsonb_build_object('disciplina', um), null, 2);
  if (j ->> 'total')::int <> 5 or jsonb_array_length(j -> 'itens') <> 2 or j -> 'itens' -> 0 ->> 'id' <> 'tx-c-1'
     or jsonb_array_length(j -> 'itens' -> 0 -> 'assuntos') <> 2 then raise exception 'FALHA: lista %', j; end if;
  j := public.admin_questoes_taxonomia(jsonb_build_object('disciplina', um), j ->> 'proximo', 10);
  if (select jsonb_agg(e ->> 'id') from jsonb_array_elements(j -> 'itens') e) <> '["tx-c-3","tx-c-4","tx-r-1"]'::jsonb or j ->> 'proximo' is not null then raise exception 'FALHA: página 2 %', j; end if;
  j := public.admin_questoes_taxonomia(jsonb_build_object('disciplina', um, 'sem_assunto', true, 'texto', 'transformadores'));
  if (select jsonb_agg(e ->> 'id') from jsonb_array_elements(j -> 'itens') e) <> '["tx-c-3"]'::jsonb then raise exception 'FALHA: sem assunto + texto %', j; end if;
  begin perform public.admin_questoes_taxonomia('{"disciplina":"x"}'); raise exception 'FALHA: filtro inválido'; exception when invalid_parameter_value then null; end;
  -- resumo
  j := public.admin_taxonomia();
  if (select (e ->> 'total') || '/' || (e ->> 'sem_assunto') from jsonb_array_elements(j -> 'disciplinas') e where (e ->> 'id')::int = um) <> '5/2'
     or (select (e ->> 'total') || '/' || (e ->> 'diretas') from jsonb_array_elements(j -> 'assuntos') e where (e ->> 'id')::int = a) <> '3/2'
     or not j -> 'areas' ? 'TaxÁrea' then raise exception 'FALHA: admin_taxonomia %', j; end if;
  raise notice 'ok  assuntos: 3 níveis, sem ciclo, sem repetição; classificação em lote tudo-ou-nada; lista e resumo';
end $$;
reset role;
do $$ begin
  begin insert into public.questao_assuntos (questao_id, assunto_id) values ('tx-d-1', (select n from v where k = 'a')); raise exception 'FALHA: vínculo de outra matéria';
  exception when invalid_parameter_value then null; end;
end $$;

-- ------------------------------------------------------------ 5) filtro "assunto" (aluno)
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000016a1';
do $$ declare a text := (select n::text from v where k = 'a'); c text := (select n::text from v where k = 'c'); x text := (select n::text from v where k = 'x'); r text[]; j jsonb; k uuid; begin
  select array_agg(id order by id) into r from public.buscar_questoes(jsonb_build_object('assunto', a));
  if r <> array['tx-c-1', 'tx-c-2'] then raise exception 'FALHA: busca por assunto com subassuntos (e sem rascunho): %', r; end if;
  if public.contar_questoes(jsonb_build_object('assunto', a::int)) <> 2 or public.contar_questoes(jsonb_build_object('assunto', c)) <> 1
     or public.contar_questoes(jsonb_build_object('assunto', x)) <> 0 or public.contar_questoes('{"assunto":"999999999"}') <> 0 then raise exception 'FALHA: contagem por assunto'; end if;
  if public.contar_questoes('{"area":"TaxÁrea","assunto":""}') <> 8 or public.contar_questoes('{"area":"TaxÁrea"}') <> 8 then raise exception 'FALHA: assunto vazio não deveria filtrar'; end if;
  begin perform public.contar_questoes('{"assunto":"1; drop"}'); raise exception 'FALHA: assunto inválido aceito'; exception when invalid_parameter_value then null; end;
  if (select array_agg(nome || ':' || total order by nome) from public.assuntos_filtros() where area = 'TaxÁrea') <> array['Filho B:1', 'Neto C:1', 'Raiz A:2'] then
    raise exception 'FALHA: assuntos_filtros %', (select jsonb_agg(to_jsonb(f)) from public.assuntos_filtros() f); end if;
  -- caderno: guarda a chave e usa o filtro
  j := public.salvar_caderno(null, 'Por assunto', null, jsonb_build_object('area', 'TaxÁrea', 'materia', 'Matéria Um', 'assunto', a));
  if j -> 'filtros' ->> 'assunto' <> a then raise exception 'FALHA: caderno perdeu o assunto %', j; end if;
  k := (j ->> 'id')::uuid; insert into v (k, u) values ('cad_ass', k);
  if (public.progresso_caderno(k) ->> 'total')::int <> 2 then raise exception 'FALHA: questões do caderno por assunto'; end if;
  begin perform public.criar_simulado('S', jsonb_build_object('assunto', a), 5); raise exception 'FALHA: deveria faltar questão';
  exception when raise_exception then if sqlerrm not like 'Só há 2 questões%' then raise; end if; end;
  raise notice 'ok  filtro assunto: inclui subassuntos em busca, contagem, caderno e simulado; vazio não filtra; inválido recusado';
end $$;

-- ------------------------------------------------------------ 6) preparar cadernos e simulados
do $$ declare s uuid; begin
  insert into v (k, u) select 'cad_area', (public.salvar_caderno(null, 'c1', null, '{"area":"TaxÁrea","materia":"Matéria Um"}') ->> 'id')::uuid;
  insert into v (k, u) select 'cad_sem_area', (public.salvar_caderno(null, 'c2', null, '{"materia":"Matéria Um"}') ->> 'id')::uuid;
  insert into v (k, u) select 'cad_minha', (public.salvar_caderno(null, 'c3', null, '{"area":"TaxÁrea","materia":"Matéria Um","src":"minha"}') ->> 'id')::uuid;
  insert into v (k, u) select 'cad_outra', (public.salvar_caderno(null, 'c4', null, '{"area":"TaxOutra","materia":"Matéria Um"}') ->> 'id')::uuid;
  insert into v (k, u) select 'cad_dois', (public.salvar_caderno(null, 'c5', null, '{"materia":"Matéria Dois"}') ->> 'id')::uuid;
  -- 6 oficiais: 4 de Um (peso 3) e 2 de Dois (peso 1,5)
  for i in 1 .. 2 loop
    s := public.criar_simulado('Sim ' || i, '{"area":"TaxÁrea","materias":["Matéria Um","Matéria Dois"],"src":"oficial"}', 6, 'padrao', null, false, '{"Matéria Um":3,"Matéria Dois":1.5}');
    perform public.responder_simulado(s, q, 'C') from unnest(array['tx-c-1', 'tx-c-2', 'tx-d-1']) q;
    insert into v (k, u) values ('sim' || i, s);
  end loop;
  insert into v (k, j) select 'fim1', public.finalizar_simulado((select u from v where k = 'sim1'));
  if (select (j ->> 'nota_ponderada')::numeric from v where k = 'fim1') <> 7.5 or (select (j ->> 'nota_ponderada_maxima')::numeric from v where k = 'fim1') <> 15 then
    raise exception 'FALHA: base do simulado %', (select j from v where k = 'fim1'); end if;
  -- simulado que também tem questão própria com o texto antigo
  insert into public.questoes (id, dono, src, area, materia, tipo, enun, gab)
  values ('u-tx-3', '00000000-0000-0000-0000-0000000016a1', 'minha', 'TaxÁrea', 'Matéria Um', 'CE', 'minha 3', 'C');
  s := public.criar_simulado('Sim próprio', '{"area":"TaxÁrea","materia":"Matéria Um"}', 5, 'padrao', null, false, '{"Matéria Um":2}');
  insert into v (k, u) values ('sim3', s);
end $$;
reset role;

-- ------------------------------------------------------------ 7) renomear
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000016a8';
do $$ declare um int := (select n from v where k = 'um'); j jsonb; begin
  begin perform public.admin_salvar_disciplina(um, null, 'matéria DOIS'); raise exception 'FALHA: nome de outra matéria aceito'; exception when unique_violation then null; end;
  begin perform public.admin_salvar_disciplina(um, 'TaxOutra', 'x'); raise exception 'FALHA: troca de área'; exception when invalid_parameter_value then null; end;
  begin perform public.admin_salvar_disciplina(um, null, 'Matéria Um', null, false); raise exception 'FALHA: desativar com questões'; exception when invalid_parameter_value then null; end;
  begin perform public.admin_salvar_disciplina(null, 'taxarea', 'MATERIA UM'); raise exception 'FALHA: criar repetida'; exception when unique_violation then null; end;
  j := public.admin_salvar_disciplina(null, 'taxarea', 'Matéria Vazia', 7);
  if j ->> 'area' <> 'TaxÁrea' or (j ->> 'ordem')::int <> 7 or (j ->> 'total')::int <> 0 then raise exception 'FALHA: criar matéria %', j; end if;
  j := public.admin_salvar_disciplina((j ->> 'id')::int, null, 'Matéria Vazia', null, false);
  if (j ->> 'ativo')::boolean or (j ->> 'ordem')::int <> 7 then raise exception 'FALHA: desativar vazia %', j; end if;
  j := public.admin_salvar_disciplina(um, null, '  Matéria   Renomeada ');
  if j ->> 'nome' <> 'Matéria Renomeada' or (j ->> 'questoes_alteradas')::int <> 5 or j -> 'apelidos' <> '["Matéria Um"]'::jsonb then raise exception 'FALHA: renomear %', j; end if;
  if (j ->> 'cadernos')::int <> 2 or (j ->> 'simulados')::int <> 2 then raise exception 'FALHA: propagação %', j; end if;
  -- o nome antigo é apelido: não vira matéria nova
  begin perform public.admin_salvar_disciplina(null, 'TaxÁrea', 'materia um'); raise exception 'FALHA: criar com nome que é apelido'; exception when unique_violation then null; end;
end $$;
reset role;
do $$ declare um int := (select n from v where k = 'um'); p jsonb; f jsonb; begin
  if exists (select 1 from public.questoes where disciplina_id = um and dono is null and materia <> 'Matéria Renomeada') then raise exception 'FALHA: texto das oficiais'; end if;
  if (select materia from public.questoes where id = 'tx-o-1') <> 'Matéria Um' then raise exception 'FALHA: outra área mudou'; end if;
  if (select materia from public.questoes where id = 'u-tx-1') <> ' materia um' or (select disciplina_id from public.questoes where id = 'u-tx-1') <> um then raise exception 'FALHA: questão própria mudou'; end if;
  select jsonb_object_agg(v.k, c.filtros ->> 'materia') into f from public.cadernos c join v on v.u = c.id;
  if f <> '{"cad_area":"Matéria Renomeada","cad_ass":"Matéria Renomeada","cad_sem_area":"Matéria Um","cad_minha":"Matéria Um","cad_outra":"Matéria Um","cad_dois":"Matéria Dois"}'::jsonb then
    raise exception 'FALHA: cadernos depois de renomear: %', f; end if;
  if (select count(*) from public.questao_assuntos where questao_id = 'tx-c-1') <> 2 then raise exception 'FALHA: renomear perdeu assuntos'; end if;
  select pesos into p from public.simulados where id = (select u from v where k = 'sim2');
  if p <> '{"Matéria Renomeada":3,"Matéria Dois":1.5}'::jsonb then raise exception 'FALHA: pesos em andamento %', p; end if;
  select pesos into p from public.simulados where id = (select u from v where k = 'sim3');
  if p <> '{"Matéria Renomeada":2,"Matéria Um":2}'::jsonb then raise exception 'FALHA: pesos com questão própria %', p; end if;
  select pesos into p from public.simulados where id = (select u from v where k = 'sim1');
  if p <> '{"Matéria Um":3,"Matéria Dois":1.5}'::jsonb or (select resultado from public.simulados where id = (select u from v where k = 'sim1')) <> (select j from v where k = 'fim1') then
    raise exception 'FALHA: simulado finalizado mudou'; end if;
  raise notice 'ok  renomear: oficiais, apelido, cadernos (mesma área) e pesos em andamento; finalizado e questão própria intactos';
end $$;

-- ------------------------------------------------------------ 8) recarregar oficiais não ressuscita o nome antigo
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000016a9';
select public.carregar_oficiais('[{"id":"tx-c-1","area":"TaxÁrea","banca":"Banca Tx","orgao":"Órgão Tx","materia":"Matéria Um","tipo":"CE","enun":"Um primeiro","gab":"C","ordem":900001},
  {"id":"tx-c-9","area":"TaxÁrea","banca":"Banca Tx","materia":"MATÉRIA UM","tipo":"CE","enun":"Nova","gab":"C","ordem":900009}]'::jsonb) is not null as carregou \gset
reset role;
do $$ declare um int := (select n from v where k = 'um'); begin
  if (select count(*) from public.questoes where id in ('tx-c-1', 'tx-c-9') and materia = 'Matéria Renomeada' and disciplina_id = um) <> 2 then raise exception 'FALHA: recarga ressuscitou o nome antigo'; end if;
  if (select count(*) from public.disciplinas where area = 'TaxÁrea' and nome_norm = 'materia um') <> 0 then raise exception 'FALHA: matéria antiga recriada'; end if;
  if (select count(*) from public.questao_assuntos where questao_id = 'tx-c-1') <> 2 then raise exception 'FALHA: recarga perdeu os assuntos'; end if;
  raise notice 'ok  recarregar oficiais com o nome antigo: continua o novo, sem perder assuntos';
end $$;

-- ------------------------------------------------------------ 9) mesclar
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000016a8';
do $$ declare um int := (select n from v where k = 'um'); dois int := (select n from v where k = 'dois'); a2 int; b2 int; e2 int; s2 int; j jsonb; begin
  a2 := (public.admin_salvar_assunto(null, dois, null, 'raiz a') ->> 'id')::int;      -- igual a "Raiz A"
  b2 := (public.admin_salvar_assunto(null, dois, a2, 'FILHO B') ->> 'id')::int;       -- igual a "Filho B"
  e2 := (public.admin_salvar_assunto(null, dois, b2, 'Extra') ->> 'id')::int;         -- só existe em Dois
  s2 := (public.admin_salvar_assunto(null, dois, null, 'Filho B') ->> 'id')::int;     -- mesmo nome, outro lugar: não unifica
  perform public.admin_classificar_questoes(array['tx-d-1'], b2);
  perform public.admin_classificar_questoes(array['tx-d-1', 'tx-d-2'], e2);
  insert into v (k, n) values ('a2', a2), ('b2', b2), ('e2', e2), ('s2', s2);
  begin perform public.admin_mesclar_disciplinas(dois, dois); raise exception 'FALHA: mesclar com ela mesma'; exception when invalid_parameter_value then null; end;
  begin perform public.admin_mesclar_disciplinas(dois, (select n from v where k = 'outra')); raise exception 'FALHA: mesclar áreas diferentes'; exception when invalid_parameter_value then null; end;
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000016a1';
insert into v (k, u) select 'cad_b2', (public.salvar_caderno(null, 'c6', null, jsonb_build_object('materia', 'Matéria Dois', 'assunto', (select n from v where k = 'b2'))) ->> 'id')::uuid;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000016a8';
do $$ declare um int := (select n from v where k = 'um'); dois int := (select n from v where k = 'dois'); j jsonb; begin
  j := public.admin_mesclar_disciplinas(dois, um);
  if (j ->> 'total')::int <> 8 or (j ->> 'assuntos_unificados')::int <> 2 or (j ->> 'assuntos_movidos')::int <> 2 or not j -> 'apelidos' ? 'Matéria Dois' then
    raise exception 'FALHA: mesclar %', j; end if;
  begin perform public.admin_mesclar_disciplinas(dois, um); raise exception 'FALHA: mesclar de novo'; exception when invalid_parameter_value then null; end;
  begin perform public.admin_salvar_disciplina(dois, null, 'X'); raise exception 'FALHA: editar mesclada'; exception when invalid_parameter_value then null; end;
  if exists (select 1 from jsonb_array_elements(public.admin_taxonomia() -> 'disciplinas') e where (e ->> 'id')::int = dois) then raise exception 'FALHA: mesclada na lista'; end if;
end $$;
reset role;
do $$ declare um int := (select n from v where k = 'um'); dois int := (select n from v where k = 'dois'); p jsonb; f jsonb; begin
  if not exists (select 1 from public.disciplinas where id = dois and not ativo and mesclada_em = um) then raise exception 'FALHA: origem deveria ficar desativada'; end if;
  if (select count(*) from public.questoes where id in ('tx-d-1', 'tx-d-2') and materia = 'Matéria Renomeada' and disciplina_id = um) <> 2 then raise exception 'FALHA: questões não foram movidas'; end if;
  if (select array_agg(assunto_id order by assunto_id) from public.questao_assuntos where questao_id = 'tx-d-1')
     <> (select array_agg(n order by n) from v where k in ('b', 'e2')) then raise exception 'FALHA: assuntos da questão depois de mesclar'; end if;
  if (select pai_id from public.assuntos where id = (select n from v where k = 'e2')) <> (select n from v where k = 'b')
     or (select disciplina_id from public.assuntos where id = (select n from v where k = 's2')) <> um then raise exception 'FALHA: árvore depois de mesclar'; end if;
  if exists (select 1 from public.questao_assuntos qa join public.assuntos a on a.id = qa.assunto_id join public.questoes q on q.id = qa.questao_id where a.disciplina_id is distinct from q.disciplina_id) then
    raise exception 'FALHA: vínculo de matéria diferente'; end if;
  select filtros into f from public.cadernos where id = (select u from v where k = 'cad_b2');
  if f <> jsonb_build_object('materia', 'Matéria Renomeada', 'assunto', (select n::text from v where k = 'b')) then raise exception 'FALHA: caderno com assunto unificado %', f; end if;
  if (select filtros ->> 'materia' from public.cadernos where id = (select u from v where k = 'cad_dois')) <> 'Matéria Renomeada' then raise exception 'FALHA: caderno da origem'; end if;
  select pesos into p from public.simulados where id = (select u from v where k = 'sim2');
  if (p ->> 'Matéria Renomeada')::numeric <> 2.5 or p ? 'Matéria Dois' then raise exception 'FALHA: peso médio na mesclagem %', p; end if;
end $$;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000016a1';
do $$ declare j jsonb; begin
  j := public.finalizar_simulado((select u from v where k = 'sim2'));
  if (j ->> 'nota_ponderada_maxima')::numeric <> 15 or (j ->> 'nota_ponderada')::numeric <> 7.5 or jsonb_array_length(j -> 'por_materia') <> 1 then raise exception 'FALHA: simulado depois de renomear e mesclar %', j; end if;
  perform public.responder_simulado((select u from v where k = 'sim3'), 'tx-c-1', 'C');
  perform public.responder_simulado((select u from v where k = 'sim3'), 'u-tx-3', 'C');
  j := public.finalizar_simulado((select u from v where k = 'sim3'));
  if (j ->> 'nota_ponderada_maxima')::numeric <> 10 or (j ->> 'nota_ponderada')::numeric <> 4 then raise exception 'FALHA: peso perdido no simulado com questão própria %', j; end if;
  if (public.resultado_simulado((select u from v where k = 'sim1')) -> 'resultado') <> (select v.j from v where k = 'fim1') then raise exception 'FALHA: finalizado mudou'; end if;
  raise notice 'ok  mesclar: questões, árvore, cadernos e apelidos; peso médio mantém a nota máxima; finalizados iguais';
end $$;

-- ------------------------------------------------------------ 10) depois da mesclagem
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000016a9';
select public.carregar_oficiais('[{"id":"tx-d-1","area":"TaxÁrea","banca":"Banca Tx","materia":"Matéria Dois","tipo":"CE","enun":"Dois a","gab":"C","ordem":900005}]'::jsonb) is not null as carregou \gset
do $$ declare um int := (select n from v where k = 'um'); j jsonb; begin
  -- voltar ao nome da mesclada e ao nome original continua possível
  j := public.admin_salvar_disciplina(um, null, 'Matéria Dois');
  if j ->> 'nome' <> 'Matéria Dois' or j -> 'apelidos' <> '["Matéria Renomeada", "Matéria Um"]'::jsonb then raise exception 'FALHA: usar o nome da mesclada %', j; end if;
  j := public.admin_salvar_disciplina(um, null, 'Matéria Um');
  if j -> 'apelidos' <> '["Matéria Dois", "Matéria Renomeada"]'::jsonb then raise exception 'FALHA: voltar ao nome original %', j; end if;
end $$;
reset role;
do $$ declare um int := (select n from v where k = 'um'); begin
  if (select disciplina_id from public.questoes where id = 'tx-d-1') <> um or (select count(*) from public.questao_assuntos where questao_id = 'tx-d-1') <> 2 then raise exception 'FALHA: recarga depois de mesclar'; end if;
  -- mudar de matéria tira só os assuntos incompatíveis
  update public.questoes set enun = enun || '.' where id = 'tx-d-1';
  if (select count(*) from public.questao_assuntos where questao_id = 'tx-d-1') <> 2 then raise exception 'FALHA: editar o enunciado tirou assuntos'; end if;
  update public.questoes set materia = 'Matéria Vazia' where id = 'tx-d-1';
  if exists (select 1 from public.questao_assuntos where questao_id = 'tx-d-1') then raise exception 'FALHA: assunto incompatível ficou'; end if;
  if not (select ativo from public.disciplinas where nome = 'Matéria Vazia' and area = 'TaxÁrea') then raise exception 'FALHA: matéria que recebeu oficial deveria reativar'; end if;
  if (select array_agg(distinct acao order by acao) from public.logs_auditoria where acao in ('disciplina_criada', 'disciplina_salva', 'disciplina_mesclada', 'assunto_salvo', 'questoes_classificadas'))
     <> array['assunto_salvo', 'disciplina_criada', 'disciplina_mesclada', 'disciplina_salva', 'questoes_classificadas'] then raise exception 'FALHA: auditoria'; end if;
  raise notice 'ok  depois: recarga segue o apelido da mescla, nome volta, mudar de matéria limpa assuntos, tudo auditado';
end $$;
rollback;
