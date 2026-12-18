-- Migração 0010: admin_assinaturas_usuario (painel "Planos e cobrança").
-- Só admin (42501 para aluno, suporte e quem não tem perfil), conta
-- inexistente (P0002), plano vigente e histórico depois de concessões.
-- Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000010a1','adm10@x'),
  ('00000000-0000-0000-0000-0000000010a2','aluno10@x'),
  ('00000000-0000-0000-0000-0000000010a3','sup10@x')
  on conflict do nothing;
insert into public.perfis (user_id) values
  ('00000000-0000-0000-0000-0000000010a1'),('00000000-0000-0000-0000-0000000010a2'),('00000000-0000-0000-0000-0000000010a3')
  on conflict do nothing;
update public.perfis set papel = 'admin'   where user_id = '00000000-0000-0000-0000-0000000010a1';
update public.perfis set papel = 'suporte' where user_id = '00000000-0000-0000-0000-0000000010a3';

set local role authenticated;

-- ------------------------------------------------------------ 1) quem não é admin
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000010a2';
do $$ begin
  begin perform public.admin_assinaturas_usuario('00000000-0000-0000-0000-0000000010a2');
    raise exception 'FALHA: aluno leu assinaturas pelo painel';
  exception when insufficient_privilege then null; end;
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000010a3';
do $$ begin
  begin perform public.admin_assinaturas_usuario('00000000-0000-0000-0000-0000000010a2');
    raise exception 'FALHA: suporte usou RPC só de admin';
  exception when insufficient_privilege then null; end;
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000010ff';   -- sem perfil
do $$ begin
  begin perform public.admin_assinaturas_usuario('00000000-0000-0000-0000-0000000010a2');
    raise exception 'FALHA: conta sem perfil usou RPC de admin';
  exception when insufficient_privilege then null; end;
  raise notice 'ok  admin_assinaturas_usuario recusa aluno, suporte e conta sem perfil (42501)';
end $$;
reset role;
do $$ begin
  if has_function_privilege('anon', 'public.admin_assinaturas_usuario(uuid)', 'execute') then
    raise exception 'FALHA: anon pode executar admin_assinaturas_usuario'; end if;
  raise notice 'ok  anon sem execute';
end $$;
set local role authenticated;

-- ------------------------------------------------------------ 2) admin
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000010a1';
do $$ declare j jsonb; begin
  begin perform public.admin_assinaturas_usuario('00000000-0000-0000-0000-00000000dead');
    raise exception 'FALHA: conta inexistente aceita';
  exception when no_data_found then null; end;

  j := public.admin_assinaturas_usuario('00000000-0000-0000-0000-0000000010a2');
  if j->'usuario'->>'email' <> 'aluno10@x' or j->'usuario'->>'papel' <> 'estudante'
     or j->'vigente'->>'plano' <> 'gratis' or jsonb_array_length(j->'assinaturas') <> 0
     or (j->>'equipe_sem_limite')::boolean then
    raise exception 'FALHA: conta sem assinatura: %', j; end if;

  perform public.admin_conceder_plano('00000000-0000-0000-0000-0000000010a2', 'premium_ia', null, 'manual');
  perform public.admin_conceder_plano('00000000-0000-0000-0000-0000000010a2', 'premium', now() + interval '10 days', 'cortesia', 'parceria');
  j := public.admin_assinaturas_usuario('00000000-0000-0000-0000-0000000010a2');
  if j->'vigente'->>'plano' <> 'premium' or j->'vigente'->>'origem' <> 'cortesia' then
    raise exception 'FALHA: vigente depois da cortesia: %', j; end if;
  if jsonb_array_length(j->'assinaturas') <> 2 then raise exception 'FALHA: histórico: %', j; end if;
  if j->'assinaturas'->0->>'plano_id' <> 'premium' or (j->'assinaturas'->0->>'vigente')::boolean is not true
     or j->'assinaturas'->0->>'plano_nome' <> 'Premium' or j->'assinaturas'->0->>'observacao' <> 'parceria'
     or j->'assinaturas'->0->>'concedido_por_email' <> 'adm10@x' then
    raise exception 'FALHA: assinatura mais recente: %', j->'assinaturas'->0; end if;
  if j->'assinaturas'->1->>'status' <> 'cancelada' or (j->'assinaturas'->1->>'vigente')::boolean then
    raise exception 'FALHA: anterior deveria estar cancelada: %', j->'assinaturas'->1; end if;

  j := public.admin_assinaturas_usuario('00000000-0000-0000-0000-0000000010a3');
  if (j->>'equipe_sem_limite')::boolean is not true then raise exception 'FALHA: suporte deveria ser equipe sem limite: %', j; end if;
  raise notice 'ok  admin vê plano vigente, histórico (mais recente primeiro, quem concedeu) e se a conta é da equipe';
end $$;

rollback;
