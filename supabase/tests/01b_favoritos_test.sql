-- favoritos: cada um só vê e grava os seus
\set ON_ERROR_STOP 1
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000f1','fa@x'),('00000000-0000-0000-0000-0000000000f2','fb@x')
  on conflict do nothing;
insert into public.questoes (id, area, tipo, enun, gab) values ('fav-q1','Direito','CE','x','C') on conflict do nothing;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000f1';
insert into public.favoritos (user_id, questao_id) values ('00000000-0000-0000-0000-0000000000f1','fav-q1');
do $$ begin
  begin
    insert into public.favoritos (user_id, questao_id) values ('00000000-0000-0000-0000-0000000000f2','fav-q1');
    raise exception 'FALHA: gravou favorito de outro usuário';
  exception when insufficient_privilege or check_violation then null; end;
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000f2';
do $$ begin
  if (select count(*) from public.favoritos) <> 0 then raise exception 'FALHA: viu favorito alheio'; end if;
  raise notice 'ok favoritos isolados por usuário';
end $$;
rollback;
