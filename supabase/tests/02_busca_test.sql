-- Busca no servidor (migração 0004): visibilidade, gabarito escondido,
-- filtros, paginação por cursor e permissões. Tudo dentro de uma transação
-- desfeita no fim (não deixa dados para os outros testes).
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;

-- D e E = contas comuns; A = admin (criado em 01_rls_test.sql, se existir)
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000d1','d@x'),
  ('00000000-0000-0000-0000-0000000000e1','e@x')
  on conflict do nothing;

-- 25 oficiais da área de teste (algumas sem ordem, para testar "nulls last")
insert into public.questoes (id, src, area, banca, prova, materia, tipo, ctx, enun, alts, gab, obs, ordem, origem, licenca)
select 'tb-' || lpad(g::text, 2, '0'), 'oficial', 'TesteBusca',
       case when g % 2 = 0 then 'FGV' else 'Cebraspe' end, 'Prova TB', 'Matéria ' || (g % 3),
       case when g % 2 = 0 then 'ME' else 'CE' end, '',
       case g when 1 then 'O transformador ideal não tem perdas.'
              when 2 then 'Sobre o habeas corpus, assinale a correta.'
              when 3 then 'A ação de improbidade administrativa prescreve.'
              else 'Enunciado genérico número ' || g end,
       case when g % 2 = 0 then '{"A":"opção um","B":"eletricidade estática","C":"três"}'::jsonb end,
       case when g % 2 = 0 then 'B' else 'C' end, 'comentário revela a resposta',
       case when g in (5, 12, 20) then null else 100 - g end,  -- ordem decrescente: força a ordenação pelo servidor
       'oficial_publica', 'a_validar'
from generate_series(1, 25) g;
-- uma oficial em rascunho (não aparece) e uma questão própria de E
insert into public.questoes (id, src, area, tipo, enun, gab, situacao, origem, licenca)
  values ('tb-rascunho', 'oficial', 'TesteBusca', 'CE', 'rascunho', 'C', 'rascunho', 'oficial_publica', 'a_validar');
insert into public.questoes (id, dono, src, area, tipo, enun, gab)
  values ('u-tb-e1', '00000000-0000-0000-0000-0000000000e1', 'minha', 'TesteBusca', 'CE', 'Questão própria de E', 'E');

set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000d1';

-- S-01: conta comum não lê questão oficial (nem o gabarito) por select
do $$ begin
  if exists (select 1 from public.questoes where dono is null) then
    raise exception 'FALHA: conta comum lê questões oficiais por select (S-01)';
  end if;
  if exists (select 1 from public.questoes where id = 'u-tb-e1') then
    raise exception 'FALHA: D lê questão própria de E por select';
  end if;
  raise notice 'ok  S-01: select direto não mostra oficiais nem questões de outros';
end $$;

-- gabarito escondido até responder; aparece depois de responder()
do $$ declare v record; r json; begin
  select * into v from public.buscar_questoes('{"area":"TesteBusca"}', null, 50) where id = 'tb-02';
  if not found then raise exception 'FALHA: oficial não veio na busca'; end if;
  if v.gab is not null or v.obs is not null then raise exception 'FALHA: gabarito/comentário antes de responder'; end if;
  if v.marcada is not null or v.favorita then raise exception 'FALHA: estado do usuário errado %', v; end if;
  if v.enun is null or v.alts is null then raise exception 'FALHA: faltou enunciado/alternativas'; end if;
  r := public.responder('tb-02', 'A');
  if (r->>'correta')::boolean or r->>'gabarito' <> 'B' then raise exception 'FALHA: responder %', r; end if;
  select * into v from public.buscar_questoes('{"area":"TesteBusca"}', null, 50) where id = 'tb-02';
  if v.gab <> 'B' or v.obs is null or v.marcada <> 'A' or v.acertou or v.erros <> 1 then
    raise exception 'FALHA: depois de responder %', v; end if;
  raise notice 'ok  gabarito só aparece depois de responder (com a resposta do usuário)';
end $$;

-- visibilidade: rascunho e questão de outro usuário não aparecem
do $$ begin
  if exists (select 1 from public.buscar_questoes('{"area":"TesteBusca"}', null, 50) where id in ('tb-rascunho', 'u-tb-e1')) then
    raise exception 'FALHA: rascunho ou questão de outro usuário na busca'; end if;
  if public.contar_questoes('{"area":"TesteBusca"}') <> 25 then
    raise exception 'FALHA: contar_questoes = %', public.contar_questoes('{"area":"TesteBusca"}'); end if;
  raise notice 'ok  busca mostra só oficiais publicadas + as próprias';
end $$;

-- filtros
do $$ declare n int; begin
  -- texto sem acento, com acento, maiúsculas e prefixo
  if (select array_agg(id) from public.buscar_questoes('{"area":"TesteBusca","texto":"TRANSFORMADOR"}')) <> '{tb-01}' then
    raise exception 'FALHA: texto simples'; end if;
  if (select array_agg(id) from public.buscar_questoes('{"area":"TesteBusca","texto":"açao improbidade"}')) <> '{tb-03}' then
    raise exception 'FALHA: texto com acento trocado'; end if;
  if (select array_agg(id) from public.buscar_questoes('{"area":"TesteBusca","texto":"nao"}')) <> '{tb-01}' then
    raise exception 'FALHA: "nao" deveria achar "não"'; end if;
  if (select array_agg(id) from public.buscar_questoes('{"area":"TesteBusca","texto":"transfor"}')) <> '{tb-01}' then
    raise exception 'FALHA: prefixo'; end if;
  -- texto das alternativas também é pesquisado
  if (select count(*) from public.buscar_questoes('{"area":"TesteBusca","texto":"eletricidade"}', null, 50)) <> 12 then
    raise exception 'FALHA: busca nas alternativas'; end if;
  if public.contar_questoes('{"area":"TesteBusca","texto":"eletricidade"}') <> 12 then
    raise exception 'FALHA: contar com texto'; end if;
  -- banca, tipo, materia
  if (select count(*) from public.buscar_questoes('{"area":"TesteBusca","banca":"FGV"}', null, 50)) <> 12 then raise exception 'FALHA: banca'; end if;
  if (select count(*) from public.buscar_questoes('{"area":"TesteBusca","tipo":"CE"}', null, 50)) <> 13 then raise exception 'FALHA: tipo'; end if;
  if (select count(*) from public.buscar_questoes('{"area":"TesteBusca","materia":"Matéria 0"}', null, 50)) <> 8 then raise exception 'FALHA: materia'; end if;
  if (select count(*) from public.buscar_questoes('{"area":"Inexistente"}', null, 50)) <> 0 then raise exception 'FALHA: area'; end if;
  raise notice 'ok  filtros: texto (sem acento, prefixo, alternativas), banca, tipo, matéria, área';

  -- status: tb-02 errada; responde tb-01 certo
  perform public.responder('tb-01', 'C');
  if (select array_agg(id order by id) from public.buscar_questoes('{"area":"TesteBusca","status":"respondidas"}')) <> '{tb-01,tb-02}' then raise exception 'FALHA: respondidas'; end if;
  if (select array_agg(id) from public.buscar_questoes('{"area":"TesteBusca","status":"acertadas"}')) <> '{tb-01}' then raise exception 'FALHA: acertadas'; end if;
  if (select array_agg(id) from public.buscar_questoes('{"area":"TesteBusca","status":"erradas"}')) <> '{tb-02}' then raise exception 'FALHA: erradas'; end if;
  if public.contar_questoes('{"area":"TesteBusca","status":"nao_respondidas"}') <> 23 then raise exception 'FALHA: nao_respondidas'; end if;
  raise notice 'ok  filtro de situação (respondidas, acertadas, erradas, não respondidas)';

  -- favoritas
  insert into public.favoritos (user_id, questao_id) values ('00000000-0000-0000-0000-0000000000d1', 'tb-07');
  if (select array_agg(id) from public.buscar_questoes('{"area":"TesteBusca","favoritas":true}')) <> '{tb-07}' then raise exception 'FALHA: favoritas'; end if;
  if not (select favorita from public.buscar_questoes('{"area":"TesteBusca"}', null, 50) where id = 'tb-07') then raise exception 'FALHA: coluna favorita'; end if;
  raise notice 'ok  filtro e marcação de favoritas';

  -- filtros inválidos são recusados
  begin perform public.buscar_questoes('{"status":"tudo"}'); raise exception 'FALHA: status inválido aceito';
  exception when invalid_parameter_value then null; end;
  begin perform public.buscar_questoes('[]'); raise exception 'FALHA: filtros não-objeto aceitos';
  exception when invalid_parameter_value then null; end;
  begin perform public.buscar_questoes('{}', 'lixo'); raise exception 'FALHA: cursor inválido aceito';
  exception when invalid_parameter_value then null; end;
  raise notice 'ok  filtros e cursor inválidos recusados';
end $$;

-- paginação por cursor: sem repetição nem buraco, ordem "ordem nulls last, id", limite com teto
do $$ declare
  v_cursor text := null; v_ids text[] := '{}'; v_pag text[]; v_ult text; v_esperado text[]; v_n int := 0;
begin
  loop
    select array_agg(x.id order by x.ordinality), (array_agg(x.proximo_cursor order by x.ordinality desc))[1] into v_pag, v_ult
      from public.buscar_questoes('{"area":"TesteBusca"}', v_cursor, 7) with ordinality as x;
    exit when v_pag is null;
    if array_length(v_pag, 1) > 7 then raise exception 'FALHA: página maior que o limite'; end if;
    v_ids := v_ids || v_pag; v_cursor := v_ult; v_n := v_n + 1;
    exit when v_n > 10;
  end loop;
  select array_agg(id order by ordem asc nulls last, id) into v_esperado
    from (select 'tb-' || lpad(g::text, 2, '0') as id, case when g in (5, 12, 20) then null else 100 - g end as ordem
            from generate_series(1, 25) g) e;
  if v_ids <> v_esperado then raise exception 'FALHA: paginação % <> %', v_ids, v_esperado; end if;
  if v_n <> 4 then raise exception 'FALHA: esperava 4 páginas, veio %', v_n; end if;
  if (select count(*) from public.buscar_questoes('{}', null, 1000)) > 50 then raise exception 'FALHA: limite sem teto'; end if;
  if (select count(*) from public.buscar_questoes('{"area":"TesteBusca"}', null, 0)) <> 1 then raise exception 'FALHA: limite mínimo'; end if;
  raise notice 'ok  paginação por cursor: 25 questões em 4 páginas, sem repetição nem buraco, na ordem certa';
end $$;

-- opções dos filtros: só o visível, com desempenho do usuário
do $$ begin
  if exists (select 1 from public.opcoes_filtros() where src = 'minha') then raise exception 'FALHA: opções com questão de outro'; end if;
  if (select sum(total) from public.opcoes_filtros() where area = 'TesteBusca') <> 25 then raise exception 'FALHA: total nas opções'; end if;
  if (select sum(respondidas) from public.opcoes_filtros() where area = 'TesteBusca') <> 2
     or (select sum(acertadas) from public.opcoes_filtros() where area = 'TesteBusca') <> 1 then raise exception 'FALHA: desempenho nas opções'; end if;
  raise notice 'ok  opcoes_filtros devolve só o visível, com respondidas/acertadas do usuário';
end $$;

-- E vê a própria questão com gabarito (mesmo sem responder), D não
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000e1';
do $$ declare v record; begin
  select * into v from public.buscar_questoes('{"area":"TesteBusca","src":"minha"}');
  if v.id <> 'u-tb-e1' or v.gab <> 'E' then raise exception 'FALHA: dono não vê a própria questão com gabarito %', v; end if;
  if exists (select 1 from public.buscar_questoes('{"area":"TesteBusca"}', null, 50) where gab is not null and src = 'oficial') then
    raise exception 'FALHA: respostas de D liberaram gabarito para E'; end if;
  if exists (select 1 from public.buscar_questoes('{"area":"TesteBusca","status":"respondidas"}')) then
    raise exception 'FALHA: E vê as respostas de D'; end if;
  if (select count(*) from public.questoes where dono is null) <> 0 or (select count(*) from public.questoes where id = 'u-tb-e1') <> 1 then
    raise exception 'FALHA: select de E'; end if;
  raise notice 'ok  questão própria: dono vê com gabarito; respostas de um usuário não valem para outro';
end $$;

-- responder() e sincronizar_respostas() continuam funcionando sem select nas oficiais
do $$ declare n int; begin
  if not (public.responder('tb-04', 'B')->>'correta')::boolean then raise exception 'FALHA: responder sem select'; end if;
  n := public.sincronizar_respostas('[{"questao_id":"tb-06","marcada":"B","acertos":1,"erros":0}]');
  if n <> 1 then raise exception 'FALHA: sincronizar sem select'; end if;
  raise notice 'ok  responder() e sincronizar_respostas() funcionam com o select fechado';
end $$;

-- administrador continua lendo tudo por select (carga e manutenção)
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
do $$ begin
  if not exists (select 1 from public.perfis where user_id = '00000000-0000-0000-0000-00000000000a' and papel = 'admin') then
    raise notice 'ok  (admin de 01_rls_test.sql ausente: verificação de admin pulada)';
  elsif (select count(*) from public.questoes where area = 'TesteBusca') <> 27 then
    raise exception 'FALHA: admin não vê todas as questões por select';
  else
    raise notice 'ok  admin continua vendo todas as questões por select';
  end if;
end $$;

-- anon não chama as RPCs
reset role;
set local role anon;
do $$ begin
  begin perform public.buscar_questoes('{}'); raise exception 'FALHA: anon chamou buscar_questoes';
  exception when insufficient_privilege then null; end;
  begin perform public.contar_questoes('{}'); raise exception 'FALHA: anon chamou contar_questoes';
  exception when insufficient_privilege then null; end;
  begin perform public.opcoes_filtros(); raise exception 'FALHA: anon chamou opcoes_filtros';
  exception when insufficient_privilege then null; end;
  raise notice 'ok  anon não chama buscar_questoes, contar_questoes nem opcoes_filtros';
end $$;
rollback;
