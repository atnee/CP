-- Migração 0024: figura nova pelo painel e leitura restrita. Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000023a1','ed23@x'), ('00000000-0000-0000-0000-0000000023a2','al23@x'), ('00000000-0000-0000-0000-0000000023a3','ou23@x');
insert into public.perfis (user_id) select id from auth.users where email in ('ed23@x','al23@x','ou23@x') on conflict do nothing;
update public.perfis set papel = 'editor' where user_id = '00000000-0000-0000-0000-0000000023a1';
insert into public.imagens (id, dados, caminho) values ('g-ativa','data:image/png;base64,AA==','g-ativa.png'), ('g-rasc','data:image/png;base64,AA==','g-rasc.png'), ('g-solta','data:image/png;base64,AA==','g-solta.png'), ('g-dupla','data:image/png;base64,AA==','g-dupla.png');
update public.imagens set caminho = id || '.png' where id like 'g-%';
insert into storage.objects (bucket_id, name) select 'figuras', id || '.png' from public.imagens where id like 'g-%';
insert into public.questoes (id, src, area, materia, tipo, enun, gab, img, situacao) values
  ('g23-1','oficial','Direito','Penal','CE','x','C','{g-ativa,g-dupla}','ativa'), ('g23-2','oficial','Direito','Penal','CE','x','C','{g-rasc,g-dupla}','em_revisao');
-- questão própria apontando para figura escondida não abre a figura
insert into public.questoes (id, dono, src, area, materia, tipo, enun, gab, img) values ('u-23','00000000-0000-0000-0000-0000000023a2','minha','Direito','Penal','CE','x','C','{g-rasc}');
create function pg_temp.ve() returns text language sql as $$ select coalesce(string_agg(id, ' ' order by id), '') from public.imagens where id like 'g-%' $$;
create function pg_temp.arq() returns text language sql as $$ select coalesce(string_agg(name, ' ' order by name), '') from storage.objects where bucket_id = 'figuras' and name like 'g-%' $$;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000023a2';
do $$ begin
  if pg_temp.ve() <> 'g-ativa g-dupla' or pg_temp.arq() <> 'g-ativa.png g-dupla.png' then raise exception 'FALHA: aluno vê % / %', pg_temp.ve(), pg_temp.arq(); end if;
  begin perform public.admin_nova_figura('data:image/png;base64,iVBORw0KGgo='); raise exception 'FALHA: aluno criou figura'; exception when insufficient_privilege then null; end;
end $$;
reset role;
insert into public.respostas (user_id, questao_id, marcada, acertou) values ('00000000-0000-0000-0000-0000000023a2','g23-2','C',true);
insert into public.simulados (id, user_id, titulo, regra, quantidade) select '00000000-0000-0000-0000-00000000237a', '00000000-0000-0000-0000-0000000023a3', 's', (select codigo from public.regras_banca limit 1), 1;
set local role authenticated;
do $$ begin
  if pg_temp.ve() <> 'g-ativa g-dupla g-rasc' or pg_temp.arq() <> 'g-ativa.png g-dupla.png g-rasc.png' then raise exception 'FALHA: quem já respondeu vê %', pg_temp.ve(); end if;
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000023a3';
do $$ begin if pg_temp.ve() <> 'g-ativa g-dupla' then raise exception 'FALHA: outro aluno vê %', pg_temp.ve(); end if;
  raise notice 'ok  aluno só lê figura de questão que pode ver; órfã e em revisão ficam escondidas';
end $$;
reset role;
insert into public.simulado_questoes (simulado_id, ordem, questao_id) values ('00000000-0000-0000-0000-00000000237a', 1, 'g23-2');
set local role authenticated;
do $$ begin if pg_temp.ve() <> 'g-ativa g-dupla g-rasc' then raise exception 'FALHA: questão do simulado da pessoa: %', pg_temp.ve(); end if; end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000023a1';
do $$ declare r jsonb; r2 jsonb; t text; begin
  if pg_temp.ve() <> 'g-ativa g-dupla g-rasc g-solta' then raise exception 'FALHA: editor vê %', pg_temp.ve(); end if;
  r := public.admin_nova_figura('data:image/png;base64,iVBORw0KGgo=');
  r2 := public.admin_nova_figura('data:image/png;base64,iVBORw0KGgo=');
  if r ->> 'id' !~ '^f[0-9a-f]{20}$' or not (r ->> 'nova')::boolean or r2 ->> 'id' <> r ->> 'id' or (r2 ->> 'nova')::boolean then raise exception 'FALHA: criar % %', r, r2; end if;
  if (select dados from public.imagens where id = r ->> 'id') <> 'data:image/png;base64,iVBORw0KGgo=' then raise exception 'FALHA: conteúdo'; end if;
  perform public.admin_nova_figura('data:image/jpeg;base64,/9j/4A==');
  perform public.admin_nova_figura('data:image/webp;base64,UklGRgAAAABXRUJQ');
  foreach t in array array['data:image/svg+xml;base64,PHN2Zz4=', 'data:image/png;base64,/9j/4A==', 'data:image/png;base64,@@@', 'data:image/png;base64,', 'https://x/y.png', '', null, 'data:image/png;base64,iVBORw0KGgo' || repeat('A', 1400000)] loop
    begin perform public.admin_nova_figura(t); raise exception 'FALHA: aceitou %', left(t, 40); exception when invalid_parameter_value then null; end;
  end loop;
  raise notice 'ok  editor cria figura (png, jpeg, webp), sem repetir; o resto é recusado';
end $$;
reset role;
do $$ begin
  if (select count(*) from public.logs_auditoria where acao = 'figura_criada' and ator = '00000000-0000-0000-0000-0000000023a1') <> 3 then raise exception 'FALHA: auditoria'; end if;
  if has_function_privilege('anon', 'public.admin_nova_figura(text)', 'execute') or has_function_privilege('anon', 'public.figura_visivel(text)', 'execute') then raise exception 'FALHA: anon'; end if;
end $$;
rollback;
