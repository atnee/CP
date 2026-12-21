-- Migração 0015: exportar_meus_dados inclui cadernos (com questões escolhidas)
-- e simulados (com questões e respostas), só os da própria conta.
-- Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000015a1','exp1@x'),
  ('00000000-0000-0000-0000-0000000015a2','exp2@x')
  on conflict do nothing;
insert into public.perfis (user_id) values
  ('00000000-0000-0000-0000-0000000015a1'),('00000000-0000-0000-0000-0000000015a2')
  on conflict do nothing;
insert into public.questoes (id, src, area, banca, materia, tipo, enun, gab)
  select 'ex-' || g, 'oficial', 'ExpTeste', 'Cebraspe', 'Constitucional', 'CE', 'Item ' || g, 'C'
  from generate_series(1, 6) g on conflict do nothing;

set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000015a2';
do $$ declare j jsonb; begin
  j := public.salvar_caderno(null, 'Da outra conta', '', '{"area":"ExpTeste"}', false);
  perform public.criar_simulado('Da outra conta', '{"area":"ExpTeste"}', 5);
end $$;

set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000015a1';
do $$ declare j jsonb; c jsonb; s jsonb; v_cad uuid; v_sim uuid; begin
  j := public.exportar_meus_dados();
  if j->'cadernos' <> '[]'::jsonb or j->'simulados' <> '[]'::jsonb then raise exception 'FALHA: conta nova deveria exportar listas vazias %', j; end if;

  v_cad := (public.salvar_caderno(null, 'Meu caderno', 'desc', null, false)->>'id')::uuid;
  perform public.adicionar_ao_caderno(v_cad, array['ex-1', 'ex-2']);
  v_sim := public.criar_simulado('Meu simulado', '{"area":"ExpTeste"}', 5);
  perform public.responder_simulado(v_sim, (select questao_id from public.simulado_questoes where simulado_id = v_sim and ordem = 1), 'C');

  j := public.exportar_meus_dados();
  if jsonb_array_length(j->'cadernos') <> 1 or jsonb_array_length(j->'simulados') <> 1 then
    raise exception 'FALHA: deveria exportar só o caderno e o simulado da própria conta %', j; end if;
  c := j->'cadernos'->0; s := j->'simulados'->0;
  if c->>'nome' <> 'Meu caderno' or jsonb_array_length(c->'questoes') <> 2 then raise exception 'FALHA: caderno exportado %', c; end if;
  if s->>'titulo' <> 'Meu simulado' or jsonb_array_length(s->'questoes') <> 5
     or (select count(*) from jsonb_array_elements(s->'questoes') e where e->>'resposta' = 'C') <> 1 then
    raise exception 'FALHA: simulado exportado %', s; end if;
  if j::text like '%Da outra conta%' then raise exception 'FALHA: exportação vazou dados de outra conta'; end if;
  raise notice 'ok  exportar_meus_dados inclui cadernos e simulados (com questões) só da própria conta';
end $$;
rollback;
