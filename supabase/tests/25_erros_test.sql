-- Migração 0026: registro de erros do site. Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
delete from public.erros_app;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000025a1','er1@x'), ('00000000-0000-0000-0000-0000000025a2','er2@x'), ('00000000-0000-0000-0000-0000000025a3','er3@x');
insert into public.perfis (user_id) select id from auth.users where email like 'er_@x' on conflict do nothing;
update public.perfis set papel = 'admin' where user_id = '00000000-0000-0000-0000-0000000025a3';
set local role anon;
do $$ begin perform public.registrar_erro('app', 'x'); raise exception 'FALHA: anon gravou'; exception when insufficient_privilege then null; end $$;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000025a1';
do $$ declare i int; begin
  begin perform count(*) from public.erros_app; raise exception 'FALHA: leu a tabela'; exception when insufficient_privilege then null; end;
  begin perform public.admin_erros(); raise exception 'FALHA: aluno leu a lista'; exception when insufficient_privilege then null; end;
  if not public.registrar_erro('app', 'Falha 12 em joao.silva@exemplo.com id 11111111-2222-3333-4444-555555555555 tok eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.abc', 'index.html:10:5', 'Chrome 140') then raise exception 'FALHA: não gravou'; end if;
  perform public.registrar_erro('app', 'Falha 99 em ana@exemplo.com id 11111111-2222-3333-4444-555555555556 tok eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.xyz', 'index.html:10:5', 'Firefox 150');
  if public.registrar_erro('outra', 'x') or public.registrar_erro('app', '  ') or public.registrar_erro('app', null) or public.registrar_erro(null, 'x') then raise exception 'FALHA: aceitou inválido'; end if;
  for i in 3 .. 30 loop perform public.registrar_erro('app', 'erro ' || repeat('z', i), 'l'); end loop;
end $$;
reset role;
do $$ begin
  if (select quantidade from public.uso_diario where user_id = '00000000-0000-0000-0000-0000000025a1' and recurso = 'erros_enviados') <> 20 then raise exception 'FALHA: limite do dia'; end if;
  if (select sum(ocorrencias) from public.erros_app) <> 20 then raise exception 'FALHA: gravou além do limite: %', (select sum(ocorrencias) from public.erros_app); end if;
  if (select mensagem || '|' || navegador || '|' || ocorrencias from public.erros_app where local = 'index.html:10:5') <> 'Falha 99 em [e-mail] id [id] tok [código]|Firefox 150|2' then raise exception 'FALHA: limpeza ou agrupamento: %', (select mensagem from public.erros_app where local = 'index.html:10:5'); end if;
  raise notice 'ok  agrupa, limpa dados pessoais e respeita o limite por conta';
  update public.erros_app set ultima_em = now() - interval '91 days' where local = 'l';
end $$;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000025a3';
do $$ declare r jsonb; a text; begin
  r := public.admin_erros(); a := (select x ->> 'assinatura' from jsonb_array_elements(r -> 'itens') x where x ->> 'local' = 'index.html:10:5');
  perform public.admin_resolver_erro(a);
  if (public.admin_erros('resolvidos') ->> 'resolvidos')::int <> 1 then raise exception 'FALHA: resolver'; end if;
  begin perform public.admin_resolver_erro('nada'); raise exception 'FALHA: inexistente'; exception when no_data_found then null; end;
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000025a2';
do $$ begin perform public.registrar_erro('app', 'Falha 7 em x@y.z id 11111111-2222-3333-4444-555555555556 tok eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.xyz', 'index.html:10:5', 'Safari 26'); perform public.registrar_erro('painel', 'novo', ''); end $$;
reset role;
do $$ begin
  if not exists (select 1 from public.erros_app where local = 'index.html:10:5' and resolvido_em is null and reaberto_em is not null and ocorrencias = 3) then raise exception 'FALHA: não reabriu'; end if;
  if (select count(*) from public.erros_app) <> 2 then raise exception 'FALHA: não apagou os de 90 dias'; end if;
  if (select count(*) from public.logs_auditoria where acao = 'erro_resolvido' and ator = '00000000-0000-0000-0000-0000000025a3') <> 1 then raise exception 'FALHA: auditoria'; end if;
  insert into public.erros_app (assinatura, pagina, mensagem, ultima_em) values ('velho', 'app', 'm', now() - interval '91 days');
end $$;
-- abrir a lista também limpa, sem erro novo nenhum
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000025a3';
do $$ begin if (public.admin_erros() ->> 'abertos')::int <> 2 then raise exception 'FALHA: lista mostrou vencido'; end if; end $$;
reset role;
do $$ begin
  insert into public.erros_app (assinatura, pagina, mensagem, ultima_em) values ('velho', 'app', 'm', now() - interval '91 days');
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000025a2', true);
  perform public.registrar_erro('painel', 'novo', '');   -- erro já conhecido
  if exists (select 1 from public.erros_app where assinatura = 'velho') then raise exception 'FALHA: erro repetido não limpou'; end if;
  insert into public.erros_app (assinatura, pagina, mensagem) select 'cheio' || g, 'app', 'm' from generate_series(1, 498) g;
end $$;
set local role authenticated;
do $$ begin
  if public.registrar_erro('app', 'mais um', '') then raise exception 'FALHA: passou de 500'; end if;
  raise notice 'ok  resolver, reabrir, retenção de 90 dias e teto de 500';
end $$;
rollback;
