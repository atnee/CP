-- Conta e LGPD (migração 0006): aceite dos termos, exportação, exclusão de
-- conta, registro anônimo e log de auditoria. Tudo numa transação desfeita
-- no fim (não interfere nos outros arquivos de teste).
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;

-- Contas: D1 (admin), D2 e D3 (comuns). Para testar "único admin", os outros
-- admins de testes anteriores viram estudantes dentro desta transação.
insert into auth.users (id, email, created_at) values
  ('00000000-0000-0000-0000-0000000000d1','d1@x', now()),
  ('00000000-0000-0000-0000-0000000000d2','d2@x', now()),
  ('00000000-0000-0000-0000-0000000000d3','d3@x', now());
update public.perfis set papel = 'estudante' where papel = 'admin';
update public.perfis set papel = 'admin' where user_id = '00000000-0000-0000-0000-0000000000d1';

insert into public.questoes (id, src, area, tipo, enun, alts, gab, origem, licenca)
values ('conta-of-1','oficial','Direito','CE','Item oficial',null,'C','oficial_publica','a_validar')
on conflict (id) do nothing;
-- questões próprias de D2 e D3
insert into public.questoes (id, dono, src, area, tipo, enun, gab) values
  ('u-conta-d2','00000000-0000-0000-0000-0000000000d2','minha','Direito','CE','Minha D2','C'),
  ('u-conta-d3','00000000-0000-0000-0000-0000000000d3','minha','Direito','CE','Minha D3','E');
insert into public.estado_usuario (user_id, dados) values
  ('00000000-0000-0000-0000-0000000000d2','{"profile":{"name":"Dois"}}'),
  ('00000000-0000-0000-0000-0000000000d3','{"profile":{"name":"Tres"}}');
insert into public.favoritos (user_id, questao_id) values
  ('00000000-0000-0000-0000-0000000000d2','conta-of-1'),
  ('00000000-0000-0000-0000-0000000000d3','conta-of-1');

-- anotacoes/denuncias podem não existir (migrações 0004/0005 em paralelo):
-- se não existirem, criamos versões mínimas aqui para exercitar o SQL dinâmico.
do $$ begin
  if to_regclass('public.anotacoes') is null then
    create table public.anotacoes (id bigserial primary key,
      user_id uuid not null references auth.users(id) on delete cascade, questao_id text, texto text);
  end if;
  if to_regclass('public.denuncias') is null then
    create table public.denuncias (id bigserial primary key,
      user_id uuid references auth.users(id) on delete set null, questao_id text, motivo text,
      resolvida_por uuid references auth.users(id) on delete set null);
  end if;
end $$;
do $$ declare c text; begin
  c := public.coluna_dono_opcional('anotacoes');
  execute format('insert into public.anotacoes (%I, questao_id, texto) values ($1, ''conta-of-1'', ''nota D2''), ($2, ''conta-of-1'', ''nota D3'')', c)
    using '00000000-0000-0000-0000-0000000000d2'::uuid, '00000000-0000-0000-0000-0000000000d3'::uuid;
  c := public.coluna_dono_opcional('denuncias');
  if c is not null then
    begin
      execute format('insert into public.denuncias (%I, questao_id, motivo) values ($1, ''conta-of-1'', ''erro D2''), ($2, ''conta-of-1'', ''erro D3'')', c)
        using '00000000-0000-0000-0000-0000000000d2'::uuid, '00000000-0000-0000-0000-0000000000d3'::uuid;
    exception when others then raise notice 'aviso  denuncias com formato diferente: %', sqlerrm;
    end;
  end if;
end $$;

-- 1) todas as tabelas de usuário apagam em cascata com auth.users
do $$ declare r record; faltando text := ''; begin
  for r in
    select x.tab, x.col, (select c.confdeltype from pg_constraint c
                            join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
                           where c.contype = 'f' and c.confrelid = 'auth.users'::regclass
                             and c.conrelid = ('public.' || x.tab)::regclass and a.attname = x.col) as tipo
      from (values ('questoes','dono'),('respostas','user_id'),('estado_usuario','user_id'),
                   ('perfis','user_id'),('tentativas','user_id'),('favoritos','user_id')) as x(tab, col)
  loop
    if r.tipo is distinct from 'c' then faltando := faltando || ' ' || r.tab || '.' || r.col; end if;
  end loop;
  if faltando <> '' then raise exception 'FALHA: sem on delete cascade:%', faltando; end if;
  raise notice 'ok  tabelas de usuário apagam em cascata com auth.users';
end $$;

-- tabela "futura" sem cascata, para testar a rede de segurança da exclusão
create table public.teste_fk_sem_cascata (
  id serial primary key,
  dono uuid not null references auth.users(id),
  revisor uuid references auth.users(id)
);
insert into public.teste_fk_sem_cascata (dono, revisor) values
  ('00000000-0000-0000-0000-0000000000d2', null),
  ('00000000-0000-0000-0000-0000000000d3', '00000000-0000-0000-0000-0000000000d2');

-- 2) respostas e tentativas reais via responder()
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000d2';
select public.responder('conta-of-1', 'C');
select public.responder('u-conta-d2', 'E');
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000d3';
select public.responder('conta-of-1', 'E');

-- 3) aceitar_termos
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000d2';
do $$ declare r json; begin
  r := public.aceitar_termos('2026-12-18-rascunho');
  if (select versao_termos from public.perfis where user_id = auth.uid()) <> '2026-12-18-rascunho'
     or (select aceitou_termos_em from public.perfis where user_id = auth.uid()) is null then
    raise exception 'FALHA: aceitar_termos não gravou versão/data'; end if;
  begin perform public.aceitar_termos('   '); raise exception 'FALHA: versão vazia aceita';
  exception when invalid_parameter_value then null; end;
  raise notice 'ok  aceitar_termos grava versão e data no perfil';
end $$;

-- 4) exportar_meus_dados: tudo do D2, nada do D3
do $$ declare j jsonb; t text; begin
  j := public.exportar_meus_dados();
  if j->'conta'->>'email' <> 'd2@x' or j->'conta'->>'criado_em' is null then raise exception 'FALHA: export sem e-mail/data da conta'; end if;
  if j->'perfil'->>'versao_termos' <> '2026-12-18-rascunho' then raise exception 'FALHA: export sem perfil'; end if;
  if j->'estado_usuario'->'dados'->'profile'->>'name' <> 'Dois' then raise exception 'FALHA: export sem estado_usuario'; end if;
  if jsonb_array_length(j->'respostas') <> 2 then raise exception 'FALHA: export respostas %', j->'respostas'; end if;
  if jsonb_array_length(j->'tentativas') <> 2 then raise exception 'FALHA: export tentativas'; end if;
  if jsonb_array_length(j->'minhas_questoes') <> 1 or j->'minhas_questoes'->0->>'id' <> 'u-conta-d2' then raise exception 'FALHA: export questões próprias'; end if;
  if jsonb_array_length(j->'favoritos') <> 1 then raise exception 'FALHA: export favoritos'; end if;
  if jsonb_array_length(j->'anotacoes') <> 1 or j->'anotacoes'->0->>'texto' <> 'nota D2' then raise exception 'FALHA: export anotacoes %', j->'anotacoes'; end if;
  if j ? 'denuncias' and jsonb_array_length(j->'denuncias') > 1 then raise exception 'FALHA: export denuncias de outros'; end if;
  t := j::text;
  if t like '%d3@x%' or t like '%0000000000d3%' or t like '%Minha D3%' or t like '%nota D3%' or t like '%Tres%' then
    raise exception 'FALHA: export contém dados de outro usuário'; end if;
  raise notice 'ok  exportar_meus_dados traz os dados da conta e nenhum dado de outra pessoa';
end $$;

-- 5) usuário comum não lê logs nem exclusões, e não grava no log
do $$ begin
  if (select count(*) from public.logs_auditoria) <> 0 then raise exception 'FALHA: usuário comum leu logs_auditoria'; end if;
  if (select count(*) from public.exclusoes_conta) <> 0 then raise exception 'FALHA: usuário comum leu exclusoes_conta'; end if;
  begin insert into public.logs_auditoria (acao) values ('forjado'); raise exception 'FALHA: insert direto em logs_auditoria';
  exception when insufficient_privilege then null; end;
  begin perform public.registrar_auditoria('forjado'); raise exception 'FALHA: cliente chamou registrar_auditoria';
  exception when insufficient_privilege then null; end;
  raise notice 'ok  usuário comum não lê nem grava logs_auditoria (nem chama registrar_auditoria)';
end $$;

-- 6) confirmação errada é recusada
do $$ begin
  begin perform public.excluir_minha_conta('excluir'); raise exception 'FALHA: confirmação errada aceita';
  exception when invalid_parameter_value then null; end;
  begin perform public.excluir_minha_conta(null); raise exception 'FALHA: confirmação nula aceita';
  exception when invalid_parameter_value then null; end;
  if not exists (select 1 from public.perfis where user_id = auth.uid()) then raise exception 'FALHA: apagou com confirmação errada'; end if;
  raise notice 'ok  exclusão exige digitar EXCLUIR exatamente';
end $$;

-- 7) único admin não pode se excluir
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000d1';
do $$ begin
  begin perform public.excluir_minha_conta('EXCLUIR'); raise exception 'FALHA: único admin se excluiu';
  exception when raise_exception then
    if sqlerrm not like '%único administrador%' then raise; end if;
  end;
  if not exists (select 1 from public.perfis where user_id = auth.uid()) then raise exception 'FALHA: admin apagado'; end if;
  raise notice 'ok  único administrador não consegue excluir a própria conta';
end $$;

-- 8) D2 exclui a conta
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000d2';
do $$ declare r json; begin
  r := public.excluir_minha_conta('EXCLUIR', 'teste automatizado');
  if not (r->>'excluida')::boolean then raise exception 'FALHA: retorno inesperado %', r; end if;
end $$;
reset role;
do $$ declare u uuid := '00000000-0000-0000-0000-0000000000d2'; c text; n int; begin
  if exists (select 1 from auth.users where id = u) then raise exception 'FALHA: auth.users ainda tem a conta'; end if;
  if exists (select 1 from public.perfis where user_id = u) then raise exception 'FALHA: perfil ficou'; end if;
  if exists (select 1 from public.respostas where user_id = u) then raise exception 'FALHA: respostas ficaram'; end if;
  if exists (select 1 from public.tentativas where user_id = u) then raise exception 'FALHA: tentativas ficaram'; end if;
  if exists (select 1 from public.estado_usuario where user_id = u) then raise exception 'FALHA: estado ficou'; end if;
  if exists (select 1 from public.favoritos where user_id = u) then raise exception 'FALHA: favoritos ficaram'; end if;
  if exists (select 1 from public.questoes where dono = u) then raise exception 'FALHA: questões próprias ficaram'; end if;
  c := public.coluna_dono_opcional('anotacoes');
  execute format('select count(*) from public.anotacoes where %I = $1', c) into n using u;
  if n <> 0 then raise exception 'FALHA: anotações ficaram'; end if;
  c := public.coluna_dono_opcional('denuncias');
  if c is not null then
    execute format('select count(*) from public.denuncias where %I = $1', c) into n using u;
    if n <> 0 then raise exception 'FALHA: denúncias ficaram'; end if;
  end if;
  if exists (select 1 from public.teste_fk_sem_cascata where dono = u or revisor = u) then raise exception 'FALHA: FK sem cascata não tratada'; end if;
  if not exists (select 1 from public.teste_fk_sem_cascata where dono = '00000000-0000-0000-0000-0000000000d3' and revisor is null) then
    raise exception 'FALHA: linha de outra pessoa apagada (devia só anular o revisor)'; end if;
  -- dados do D3 intactos
  if not exists (select 1 from public.respostas where user_id = '00000000-0000-0000-0000-0000000000d3')
     or not exists (select 1 from public.questoes where id = 'u-conta-d3')
     or not exists (select 1 from public.favoritos where user_id = '00000000-0000-0000-0000-0000000000d3') then
    raise exception 'FALHA: excluir D2 apagou dados de D3'; end if;
  raise notice 'ok  exclusão remove conta, perfil, respostas, tentativas, estado, favoritos, questões próprias e anotações';
  -- registro anônimo + auditoria
  if (select count(*) from public.exclusoes_conta) <> 1 then raise exception 'FALHA: sem registro em exclusoes_conta'; end if;
  if (select to_jsonb(e)::text from public.exclusoes_conta e) like '%d2%' then raise exception 'FALHA: exclusoes_conta guarda identificador'; end if;
  if (select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'exclusoes_conta'
       and column_name in ('user_id','email','ator')) <> 0 then raise exception 'FALHA: exclusoes_conta tem coluna identificadora'; end if;
  if not exists (select 1 from public.logs_auditoria where acao = 'conta_excluida' and ator is null) then
    raise exception 'FALHA: sem log de auditoria anônimo da exclusão'; end if;
  if exists (select 1 from public.logs_auditoria where acao = 'conta_excluida' and detalhes::text like '%d2%') then
    raise exception 'FALHA: log da exclusão identifica a conta'; end if;
  raise notice 'ok  exclusão deixa registro anônimo em exclusoes_conta e entrada em logs_auditoria';
end $$;

-- 9) admin e suporte leem o log; anon não chama nada
update public.perfis set papel = 'suporte' where user_id = '00000000-0000-0000-0000-0000000000d3';
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000d3';
do $$ begin
  if not exists (select 1 from public.logs_auditoria where acao = 'conta_excluida') then raise exception 'FALHA: suporte não lê logs'; end if;
  if (select count(*) from public.exclusoes_conta) <> 1 then raise exception 'FALHA: suporte não lê exclusoes_conta'; end if;
  raise notice 'ok  suporte lê logs_auditoria e exclusoes_conta';
end $$;
reset role;
set local role anon;
do $$ begin
  begin perform public.exportar_meus_dados(); raise exception 'FALHA: anon exportou';
  exception when insufficient_privilege then null; end;
  begin perform public.excluir_minha_conta('EXCLUIR'); raise exception 'FALHA: anon chamou excluir';
  exception when insufficient_privilege then null; end;
  begin perform public.aceitar_termos('x'); raise exception 'FALHA: anon chamou aceitar_termos';
  exception when insufficient_privilege then null; end;
  begin perform count(*) from public.logs_auditoria; raise exception 'FALHA: anon leu logs';
  exception when insufficient_privilege then null; end;
  raise notice 'ok  anon não chama exportar/excluir/aceitar_termos nem lê logs';
end $$;
reset role;
rollback;
