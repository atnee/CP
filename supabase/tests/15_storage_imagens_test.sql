-- Migração 0017: bucket "figuras", políticas do Storage, gatilho de imagens,
-- admin_registrar_imagem e admin_imagens_situacao. Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000017a1','adm17@x'),
  ('00000000-0000-0000-0000-0000000017a2','aluno17@x') on conflict do nothing;
insert into public.perfis (user_id) values
  ('00000000-0000-0000-0000-0000000017a1'),('00000000-0000-0000-0000-0000000017a2') on conflict do nothing;
update public.perfis set papel = 'admin' where user_id = '00000000-0000-0000-0000-0000000017a1';
delete from public.imagens;
insert into public.imagens (id, dados) values
  ('f17a', 'data:image/png;base64,iVBORw0KGgo='), ('f17b', 'data:image/jpeg;base64,/9j/4A==');
insert into storage.buckets (id, name) values ('outro17', 'outro17');
insert into storage.objects (bucket_id, name) values ('outro17', 'segredo');
create function pg_temp.sha(p text) returns text language sql as $$ select encode(sha256(convert_to(p, 'UTF8')), 'hex') $$;
create function pg_temp.nome(p_id text, p_ext text) returns text language sql as
  $$ select id || '-' || left(encode(sha256(convert_to(dados, 'UTF8')), 'hex'), 16) || '.' || p_ext from public.imagens where id = p_id $$;

-- ------------------------------------------------------------ 1) bucket e privilégios
do $$ declare b storage.buckets; begin
  select * into b from storage.buckets where id = 'figuras';
  if b.public is not false or b.file_size_limit <> 2097152
     or b.allowed_mime_types <> array['image/png','image/jpeg','image/webp'] then raise exception 'FALHA: bucket %', b; end if;
  if has_function_privilege('anon', 'public.admin_registrar_imagem(text,text,text,text,int)', 'execute')
     or has_function_privilege('anon', 'public.admin_imagens_situacao()', 'execute')
     or has_function_privilege('authenticated', 'public.imagens_dados_mudou()', 'execute') then raise exception 'FALHA: execute a mais'; end if;
  if exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and cmd in ('DELETE', 'ALL')) then
    raise exception 'FALHA: há política de delete'; end if;
  raise notice 'ok  bucket privado com limites; anon sem execute; nenhuma política de delete';
end $$;

-- ------------------------------------------------------------ 2) políticas
set local role anon;
do $$ begin
  if exists (select 1 from storage.objects) then raise exception 'FALHA: anon leu objetos'; end if;
  begin insert into storage.objects (bucket_id, name) values ('figuras', 'x'); raise exception 'FALHA: anon enviou';
  exception when insufficient_privilege then null; end;
end $$;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000017a1';
do $$ declare n int; begin
  insert into storage.objects (bucket_id, name, metadata) values ('figuras', pg_temp.nome('f17a', 'png'), '{"size": 8}');
  insert into storage.objects (bucket_id, name, metadata) values ('figuras', pg_temp.nome('f17a', 'png'), '{"size": 8}')
    on conflict (bucket_id, name) do update set metadata = excluded.metadata;
  begin insert into storage.objects (bucket_id, name) values ('outro17', 'x'); raise exception 'FALHA: admin enviou a outro bucket';
  exception when insufficient_privilege then null; end;
  begin update storage.objects set bucket_id = 'outro17' where bucket_id = 'figuras'; raise exception 'FALHA: moveu para outro bucket';
  exception when insufficient_privilege then null; end;
  delete from storage.objects; get diagnostics n = row_count;
  if n <> 0 then raise exception 'FALHA: apagou %', n; end if;
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000017a2';
do $$ declare n int; begin
  select count(*) into n from storage.objects;
  if n <> 0 then raise exception 'FALHA: aluno viu % objeto(s) sem questão visível (0024)', n; end if;
  begin insert into storage.objects (bucket_id, name) values ('figuras', 'x'); raise exception 'FALHA: aluno enviou';
  exception when insufficient_privilege then null; end;
  update storage.objects set metadata = '{}'; get diagnostics n = row_count;
  if n <> 0 then raise exception 'FALHA: aluno alterou objeto'; end if;
  begin perform public.admin_registrar_imagem('f17a', 'x', 'x', 'image/png', 1); raise exception 'FALHA: aluno registrou';
  exception when insufficient_privilege then null; end;
  begin perform public.admin_imagens_situacao(); raise exception 'FALHA: aluno viu a situação';
  exception when insufficient_privilege then null; end;
  -- colunas liberadas, mas nenhuma linha: as figuras do teste não são de questão visível (0024)
  if (select count(*) from (select id, dados from public.imagens) x) <> 0
     or (select count(*) from (select id, caminho from public.imagens) x) <> 0 then raise exception 'FALHA: select em imagens'; end if;
  raise notice 'ok  aluno lê só o bucket figuras e as imagens; admin envia e substitui; ninguém apaga; RPCs só para admin';
end $$;

-- ------------------------------------------------------------ 3) registro
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000017a1';
do $$
declare v_d text; v_sha text; v_nome text; j jsonb; c record;
begin
  j := public.admin_imagens_situacao();
  if j <> '{"total": 2, "migradas": 0, "pendentes": ["f17a", "f17b"]}' then raise exception 'FALHA: situação inicial %', j; end if;
  select dados into v_d from public.imagens where id = 'f17a';
  v_sha := pg_temp.sha(v_d); v_nome := pg_temp.nome('f17a', 'png');
  for c in select * from (values
      ('hash de outra versão', 'f17a', v_nome, pg_temp.sha('outra'), 'image/png', 8, '22023'),
      ('hash nulo',            'f17a', v_nome, null, 'image/png', 8, '22023'),
      ('caminho nulo',         'f17a', null, v_sha, 'image/png', 8, '22023'),
      ('caminho fora do padrão','f17a', '../' || v_nome, v_sha, 'image/png', 8, '22023'),
      ('extensão trocada',     'f17a', replace(v_nome, '.png', '.jpg'), v_sha, 'image/png', 8, '22023'),
      ('tipo trocado',         'f17a', replace(v_nome, '.png', '.jpg'), v_sha, 'image/jpeg', 8, '22023'),
      ('tipo não aceito',      'f17a', v_nome, v_sha, 'image/svg+xml', 8, '22023'),
      ('tamanho zero',         'f17a', v_nome, v_sha, 'image/png', 0, '22023'),
      ('grande demais',        'f17a', v_nome, v_sha, 'image/png', 2097153, '22023'),
      ('tamanho diferente do arquivo', 'f17a', v_nome, v_sha, 'image/png', 9, '22023'),
      ('figura inexistente',   'nada', v_nome, v_sha, 'image/png', 8, 'P0002'),
      ('arquivo não enviado',  'f17b', pg_temp.nome('f17b', 'jpg'), pg_temp.sha((select dados from public.imagens where id = 'f17b')), 'image/jpeg', 4, 'P0002')
    ) t(caso, id, cam, sha, tipo, bytes, cod) loop
    begin
      perform public.admin_registrar_imagem(c.id, c.cam, c.sha, c.tipo, c.bytes);
      raise exception 'aceitou' using errcode = 'XX999';
    exception when others then
      if sqlstate <> c.cod then raise exception 'FALHA: % => % %', c.caso, sqlstate, sqlerrm; end if;
    end;
  end loop;
  perform public.admin_registrar_imagem('f17a', v_nome, upper(v_sha), 'image/png', 8);
  perform public.admin_registrar_imagem('f17a', v_nome, v_sha, 'image/png', 8);
  j := public.admin_imagens_situacao();
  if j <> '{"total": 2, "migradas": 1, "pendentes": ["f17b"]}' then raise exception 'FALHA: situação %', j; end if;
  if not exists (select 1 from public.imagens where id = 'f17a' and caminho = v_nome and tipo = 'image/png' and bytes = 8 and migrada_em is not null and dados = v_d) then
    raise exception 'FALHA: registro não gravado'; end if;
  raise notice 'ok  registro confere hash, nome, tipo, tamanho e existência do arquivo; dados continua no banco';
end $$;
reset role;
do $$ begin
  if (select count(*) from public.logs_auditoria where acao = 'figura_migrada' and alvo = 'imagem:f17a'
        and ator = '00000000-0000-0000-0000-0000000017a1') <> 1 then raise exception 'FALHA: auditoria'; end if;
  raise notice 'ok  uma linha de auditoria, mesmo repetindo o registro';
end $$;

-- ------------------------------------------------------------ 4) carga das oficiais de novo
set local role authenticated;
do $$ declare v text; begin
  perform public.carregar_oficiais('[]', jsonb_build_array(jsonb_build_object('id', 'f17a', 'dados', 'data:image/png;base64,iVBORw0KGgo=')));
  select caminho into v from public.imagens where id = 'f17a';
  if v is null then raise exception 'FALHA: carga igual apagou o caminho'; end if;
  perform public.carregar_oficiais('[]', jsonb_build_array(jsonb_build_object('id', 'f17a', 'dados', 'data:image/png;base64,iVBORw0KGgoA')));
  if not exists (select 1 from public.imagens where id = 'f17a' and caminho is null and tipo is null and bytes is null and migrada_em is null) then
    raise exception 'FALHA: dados mudou e o caminho ficou'; end if;
  raise notice 'ok  carga igual mantém o caminho; figura alterada volta a pendente';
end $$;
reset role;

-- ------------------------------------------------------------ 5) arquivo sumiu do Storage
update public.imagens set caminho = 'sumiu.jpg' where id = 'f17b';
set local role authenticated;
do $$ begin
  if not public.admin_imagens_situacao()->'pendentes' ? 'f17b' then raise exception 'FALHA: arquivo ausente deveria ser pendente'; end if;
  raise notice 'ok  caminho sem arquivo no Storage conta como pendente';
end $$;
rollback;
