-- Correções da Sprint 3 (migração 0007).
-- detalhes_questao: gabarito/comentário só depois de responder (ou se for dono).
-- excluir_minha_conta: dois administradores excluindo a conta ao mesmo tempo
-- não podem deixar o sistema sem admin. O teste abre duas conexões reais
-- (dblink) para provocar a corrida; precisa gravar dados de verdade (commit),
-- por isso desfaz tudo no fim. Sem a extensão dblink, testa só a trava.
\set ON_ERROR_STOP 1
set client_min_messages = notice;

-- 1) a função ainda tem a mesma assinatura e só authenticated executa
do $$ begin
  if to_regprocedure('public.excluir_minha_conta(text, text)') is null then
    raise exception 'FALHA: excluir_minha_conta(text, text) sumiu';
  end if;
  if has_function_privilege('anon', 'public.excluir_minha_conta(text, text)', 'execute')
     or not has_function_privilege('authenticated', 'public.excluir_minha_conta(text, text)', 'execute') then
    raise exception 'FALHA: permissões de excluir_minha_conta mudaram';
  end if;
  raise notice 'ok  excluir_minha_conta mantém assinatura e permissões';
end $$;

-- 2) exclusão de admin toma a trava de transação (numa transação desfeita)
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000e1', 'e1@x'), ('00000000-0000-0000-0000-0000000000e2', 'e2@x');
update public.perfis set papel = 'admin'
 where user_id in ('00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000e2');
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000e1';
do $$ declare r json; begin
  r := public.excluir_minha_conta('EXCLUIR');
  if not (r->>'excluida')::boolean then raise exception 'FALHA: retorno inesperado %', r; end if;
end $$;
reset role;
do $$ begin
  if not exists (select 1 from pg_locks where locktype = 'advisory' and pid = pg_backend_pid()
                   and granted and objid = (hashtext('excluir_admin')::bigint & 4294967295)::oid) then
    raise exception 'FALHA: exclusão de admin não tomou a trava excluir_admin';
  end if;
  if exists (select 1 from auth.users where id = '00000000-0000-0000-0000-0000000000e1') then
    raise exception 'FALHA: admin (não o último) não foi excluído';
  end if;
  raise notice 'ok  exclusão de admin toma a trava de transação e continua funcionando';
end $$;
rollback;

-- 3) detalhes_questao(p_id): libera gab/obs só para quem respondeu ou é dono
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000d7', 'd7@x'), ('00000000-0000-0000-0000-0000000000d8', 'd8@x')
  on conflict do nothing;
insert into public.questoes (id, src, area, tipo, enun, gab, obs, origem, licenca)
  values ('dq-1', 'oficial', 'TesteDQ', 'CE', 'Oficial DQ', 'C', 'comentário da oficial', 'oficial_publica', 'a_validar');
insert into public.questoes (id, src, area, tipo, enun, gab, obs, situacao, origem, licenca)
  values ('dq-rasc', 'oficial', 'TesteDQ', 'CE', 'Rascunho DQ', 'E', 'segredo', 'rascunho', 'oficial_publica', 'a_validar');
insert into public.questoes (id, dono, src, area, tipo, enun, gab, obs)
  values ('u-dq-minha', '00000000-0000-0000-0000-0000000000d8', 'minha', 'TesteDQ', 'CE', 'Própria de D8', 'E', 'nota de D8');
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000d7';
do $$ declare v record; r json; begin
  if exists (select 1 from public.detalhes_questao('dq-1')) then
    raise exception 'FALHA: detalhes_questao liberou gabarito antes de responder';
  end if;
  if exists (select 1 from public.detalhes_questao('u-dq-minha')) then
    raise exception 'FALHA: detalhes_questao mostrou questão própria de outra pessoa';
  end if;
  if exists (select 1 from public.detalhes_questao('nao-existe')) then
    raise exception 'FALHA: detalhes_questao devolveu linha para id inexistente';
  end if;
  r := public.responder('dq-1', 'E');
  select * into v from public.detalhes_questao('dq-1');
  if not found or v.gab <> 'C' or v.obs <> 'comentário da oficial' or v.id <> 'dq-1' then
    raise exception 'FALHA: detalhes_questao depois de responder %', v;
  end if;
  -- rascunho continua fechado mesmo com resposta gravada por fora
  perform set_config('role', 'postgres', true);
  insert into public.respostas (user_id, questao_id, marcada, acertou, acertos, erros)
    values ('00000000-0000-0000-0000-0000000000d7', 'dq-rasc', 'E', true, 1, 0);
  perform set_config('role', 'authenticated', true);
  if exists (select 1 from public.detalhes_questao('dq-rasc')) then
    raise exception 'FALHA: detalhes_questao mostrou questão em rascunho';
  end if;
  raise notice 'ok  detalhes_questao: só depois de responder, nunca de outros nem rascunho';
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000d8';
do $$ declare v record; begin
  select * into v from public.detalhes_questao('u-dq-minha');
  if not found or v.gab <> 'E' or v.obs <> 'nota de D8' then
    raise exception 'FALHA: dono não vê detalhes da própria questão %', v;
  end if;
  raise notice 'ok  detalhes_questao: dono vê gabarito e comentário da própria questão';
end $$;
reset role;
do $$ begin
  if has_function_privilege('anon', 'public.detalhes_questao(text)', 'execute')
     or not has_function_privilege('authenticated', 'public.detalhes_questao(text)', 'execute') then
    raise exception 'FALHA: permissões de detalhes_questao';
  end if;
  raise notice 'ok  detalhes_questao: anon sem acesso, authenticated executa';
end $$;
rollback;

-- 4) corrida real entre dois admins (duas conexões)
do $$
declare
  v_con text;
  v_ok boolean := false;
  v_err text := '';
  v_busy int;
  v_admins text[];
begin
  begin
    create extension if not exists dblink;
  exception when others then
    raise notice 'aviso  dblink indisponível: corrida entre conexões não testada (%)', sqlerrm;
    return;
  end;
  v_con := format('dbname=%s port=%s host=%s user=%s', current_database(), current_setting('port'),
                  split_part(current_setting('unix_socket_directories'), ',', 1), current_user);
  -- cenário gravado de verdade: só F1 e F2 são admins
  select coalesce(array_agg(user_id::text), '{}') into v_admins from public.perfis where papel = 'admin';
  perform dblink_exec(v_con, $q$
    insert into auth.users (id, email) values
      ('00000000-0000-0000-0000-0000000000f1', 'f1@x'), ('00000000-0000-0000-0000-0000000000f2', 'f2@x')
      on conflict do nothing;
    update public.perfis set papel = 'estudante' where papel = 'admin';
    update public.perfis set papel = 'admin'
     where user_id in ('00000000-0000-0000-0000-0000000000f1', '00000000-0000-0000-0000-0000000000f2');
  $q$);
  begin
    perform dblink_connect('c1', v_con);
    perform dblink_connect('c2', v_con);
    -- c1: F1 exclui a conta e segura a transação aberta
    perform dblink_exec('c1', 'begin');
    perform dblink_exec('c1', $q$set local role authenticated; set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000f1'$q$);
    perform * from dblink('c1', $q$select public.excluir_minha_conta('EXCLUIR')::text$q$) as t(r text);
    -- c2: F2 tenta ao mesmo tempo; deve esperar a trava
    perform dblink_exec('c2', 'begin');
    perform dblink_exec('c2', $q$set local role authenticated; set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000f2'$q$);
    perform dblink_send_query('c2', $q$select public.excluir_minha_conta('EXCLUIR')::text$q$);
    perform pg_sleep(0.5);
    v_busy := dblink_is_busy('c2');
    perform dblink_exec('c1', 'commit');
    begin
      perform * from dblink_get_result('c2') as t(r text);
      v_ok := true;
    exception when others then v_err := sqlerrm;
    end;
    perform * from dblink_get_result('c2', false) as t(r text);   -- consome o fim da resposta
    perform dblink_exec('c2', 'rollback');
    perform dblink_disconnect('c1');
    perform dblink_disconnect('c2');
  exception when others then
    v_err := 'erro no cenário: ' || sqlerrm; v_ok := true;
    begin perform dblink_disconnect('c1'); exception when others then null; end;
    begin perform dblink_disconnect('c2'); exception when others then null; end;
  end;
  -- desfaz o cenário (restaura os admins de antes)
  perform dblink_exec(v_con, format($q$
    delete from auth.users where id in ('00000000-0000-0000-0000-0000000000f1', '00000000-0000-0000-0000-0000000000f2');
    update public.perfis set papel = 'admin' where user_id::text = any (%L::text[]);
  $q$, v_admins));
  if v_busy <> 1 then raise exception 'FALHA: a segunda exclusão não esperou a trava (busy=%)', v_busy; end if;
  if v_ok or v_err not like '%único administrador%' then
    raise exception 'FALHA: dois admins se excluíram ao mesmo tempo (ok=%, erro=%)', v_ok, v_err;
  end if;
  raise notice 'ok  corrida entre dois admins: o segundo espera e é recusado (sistema não fica sem admin)';
end $$;
