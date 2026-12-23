-- Migração 0025: lista de assinaturas do painel. Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
delete from public.assinaturas;
insert into auth.users (id, email) select ('00000000-0000-0000-0000-0000000024a' || g)::uuid, 'as' || g || '@x' from generate_series(1, 7) g;
insert into public.perfis (user_id) select id from auth.users where email ~ '^as\d@x$' on conflict do nothing;
update public.perfis set papel = 'admin' where user_id = '00000000-0000-0000-0000-0000000024a1';
update public.perfis set papel = 'suporte' where user_id = '00000000-0000-0000-0000-0000000024a2';
insert into public.assinaturas (user_id, plano_id, status, origem, inicio, fim, cancelada_em, concedido_por) values
  ('00000000-0000-0000-0000-0000000024a3', 'premium', 'ativa', 'cortesia', now() - interval '5 days', null, null, '00000000-0000-0000-0000-0000000024a1'),
  ('00000000-0000-0000-0000-0000000024a4', 'premium', 'ativa', 'manual', now() - interval '5 days', now() + interval '3 days', null, null),
  ('00000000-0000-0000-0000-0000000024a5', 'premium_ia', 'ativa', 'provedor', now() - interval '5 days', now() + interval '3 days', null, null),       -- renova sozinha
  ('00000000-0000-0000-0000-0000000024a6', 'premium', 'ativa', 'provedor', now() - interval '40 days', now() + interval '3 days', now(), null),          -- cancelou a renovação
  ('00000000-0000-0000-0000-0000000024a7', 'premium', 'ativa', 'manual', now() - interval '40 days', now() - interval '3 days', null, null),            -- venceu
  ('00000000-0000-0000-0000-0000000024a3', 'premium', 'cancelada', 'manual', now() - interval '40 days', now() - interval '30 days', null, null),
  ('00000000-0000-0000-0000-0000000024a2', 'premium', 'inadimplente', 'provedor', now() - interval '40 days', now() - interval '1 day', null, null);
create function pg_temp.emails(f jsonb) returns text language sql as $$ select coalesce(string_agg(x ->> 'email', ' ' order by x ->> 'email'), '') from jsonb_array_elements(public.admin_assinaturas(f) -> 'itens') x $$;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000024a3';
do $$ begin perform public.admin_assinaturas(); raise exception 'FALHA: aluno leu'; exception when insufficient_privilege then null; end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000024a2';
do $$ declare r jsonb; p jsonb; n int := 0; c text; f jsonb; begin
  r := public.admin_assinaturas();
  if r -> 'resumo' <> '{"vigentes": 4, "pagas": 2, "vencendo": 2, "inadimplentes": 1}' or (r ->> 'total')::int <> 7 then raise exception 'FALHA: resumo %', r; end if;
  if pg_temp.emails('{"situacao":"vigente"}') <> 'as3@x as4@x as5@x as6@x' then raise exception 'FALHA: vigente'; end if;
  if pg_temp.emails('{"situacao":"vencendo"}') <> 'as4@x as6@x' then raise exception 'FALHA: vencendo %', pg_temp.emails('{"situacao":"vencendo"}'); end if;
  if pg_temp.emails('{"situacao":"encerrada"}') <> 'as3@x as7@x' or pg_temp.emails('{"situacao":"inadimplente"}') <> 'as2@x' then raise exception 'FALHA: encerrada'; end if;
  if pg_temp.emails('{"plano":"premium_ia"}') <> 'as5@x' or pg_temp.emails('{"origem":"cortesia"}') <> 'as3@x' or pg_temp.emails('{"busca":"AS7"}') <> 'as7@x' or pg_temp.emails('{"busca":"%"}') <> '' then raise exception 'FALHA: filtros'; end if;
  loop
    p := public.admin_assinaturas('{}', c, 3); n := n + jsonb_array_length(p -> 'itens'); c := p ->> 'proximo'; exit when c is null;
  end loop;
  if n <> 7 then raise exception 'FALHA: paginação %', n; end if;
  foreach f in array array['{"situacao":"x"}', '{"origem":"x"}', '[]']::jsonb[] loop
    begin perform public.admin_assinaturas(f); raise exception 'FALHA: aceitou %', f; exception when invalid_parameter_value then null; end;
  end loop;
  begin perform public.admin_assinaturas('{}', '1;drop'); raise exception 'FALHA: cursor'; exception when invalid_parameter_value then null; end;
  if has_function_privilege('anon', 'public.admin_assinaturas(jsonb, text, int)', 'execute') then raise exception 'FALHA: anon'; end if;
  raise notice 'ok  lista, filtros, resumo, paginação e papéis';
end $$;
do $$ begin perform public.admin_encerrar_assinatura(1); raise exception 'FALHA: suporte encerrou'; exception when insufficient_privilege then null; end $$;
reset role;
select set_config('t.velha', (select id::text from public.assinaturas where user_id = '00000000-0000-0000-0000-0000000024a3' and status = 'ativa'), true) \g /dev/null
select set_config('t.paga', (select id::text from public.assinaturas where user_id = '00000000-0000-0000-0000-0000000024a5'), true) \g /dev/null
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000024a1';
do $$ declare v_nova bigint; begin
  v_nova := (public.admin_conceder_plano('00000000-0000-0000-0000-0000000024a3', 'premium_ia') ->> 'assinatura')::bigint;
  begin perform public.admin_encerrar_assinatura(current_setting('t.velha')::bigint); raise exception 'FALHA: a linha velha derrubou a nova'; exception when raise_exception then if sqlerrm like 'FALHA%' then raise; end if; end;
  begin perform public.admin_encerrar_assinatura(current_setting('t.paga')::bigint); raise exception 'FALHA: encerrou a paga'; exception when raise_exception then if sqlerrm like 'FALHA%' then raise; end if; end;
  if pg_temp.emails('{"plano":"premium_ia","situacao":"vigente"}') <> 'as3@x as5@x' then raise exception 'FALHA: a nova caiu'; end if;
  perform public.admin_encerrar_assinatura(v_nova);
  if pg_temp.emails('{"plano":"premium_ia","situacao":"vigente"}') <> 'as5@x' then raise exception 'FALHA: não encerrou'; end if;
  raise notice 'ok  encerra só a assinatura escolhida e só se vigente';
end $$;
rollback;
