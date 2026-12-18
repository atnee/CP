-- Migração 0009 (planos e cotas): beta ilimitado, limite diário do plano
-- Grátis, refazer no mesmo dia não conta, cortesia Premium, bloqueio de
-- escrita pelo cliente, RPCs de admin e auditoria. Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000009a1','adm9@x'),    -- admin
  ('00000000-0000-0000-0000-0000000009a2','aluno9a@x'), -- aluno (beta e depois cortesia)
  ('00000000-0000-0000-0000-0000000009a3','aluno9b@x')  -- aluno (plano Grátis com cobrança)
  on conflict do nothing;
insert into public.perfis (user_id) values
  ('00000000-0000-0000-0000-0000000009a1'),('00000000-0000-0000-0000-0000000009a2'),('00000000-0000-0000-0000-0000000009a3')
  on conflict do nothing;
update public.perfis set papel = 'admin' where user_id = '00000000-0000-0000-0000-0000000009a1';
insert into public.questoes (id, src, area, tipo, enun, gab)
  select 'pl-' || g, 'oficial', 'Direito', 'CE', 'Item ' || g, 'C' from generate_series(1, 40) g
  on conflict do nothing;
insert into public.questoes (id, dono, src, area, tipo, enun, gab)
  values ('u-pl-propria', '00000000-0000-0000-0000-0000000009a3', 'minha', 'Direito', 'CE', 'minha', 'C') on conflict do nothing;

do $$ begin
  if (select count(*) from public.planos where id in ('gratis','premium','premium_ia')) <> 3 then
    raise exception 'FALHA: planos semeados'; end if;
  if exists (select 1 from public.planos where preco_mensal_centavos is not null or preco_anual_centavos is not null) then
    raise exception 'FALHA: preços inventados na semente'; end if;
  if (select valor from public.configuracoes where chave = 'cobranca_ativa') <> 'false'::jsonb then
    raise exception 'FALHA: cobranca_ativa deveria começar false'; end if;
  raise notice 'ok  três planos semeados sem preço; cobranca_ativa = false';
end $$;

set local role authenticated;

-- ------------------------------------------------------------ 1) beta
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000009a2';
do $$ declare j jsonb; begin
  for i in 1..31 loop perform public.responder('pl-' || i, 'C'); end loop;   -- acima das 30 do Grátis
  j := public.plano_atual();
  if j->>'plano' <> 'gratis' or (j->>'beta')::boolean is not true or (j->>'ilimitado')::boolean is not true then
    raise exception 'FALHA: plano_atual no beta: %', j; end if;
  if (j->'uso_hoje'->>'questoes_por_dia')::int <> 31 then raise exception 'FALHA: uso no beta não contado: %', j; end if;
  if (j->'limites'->>'questoes_por_dia')::int <> 30 then raise exception 'FALHA: limites informativos: %', j; end if;
  raise notice 'ok  beta (cobranca_ativa = false): 31 questões sem limite, uso contado, beta = true';
end $$;

-- ------------------------------------------------------------ 2) admin liga a cobrança
do $$ begin
  begin perform public.admin_definir_configuracao('cobranca_ativa', 'true'); raise exception 'FALHA: aluno ligou a cobrança';
  exception when insufficient_privilege then null; end;
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000009a1';
do $$ begin
  begin perform public.admin_definir_configuracao('cobranca_ativa', '"sim"'); raise exception 'FALHA: cobranca_ativa não booleana aceita';
  exception when invalid_parameter_value then null; end;
  perform public.admin_definir_configuracao('cobranca_ativa', 'true');
  if (public.configuracoes_publicas()->>'cobranca_ativa')::boolean is not true then raise exception 'FALHA: configuração não gravada'; end if;
  raise notice 'ok  só admin liga cobranca_ativa (tipo conferido)';
end $$;

-- ------------------------------------------------------------ 3) aluno Grátis atinge o limite
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000009a3';
do $$ declare j jsonb; n int; begin
  for i in 1..30 loop perform public.responder('pl-' || i, 'C'); end loop;
  perform public.responder('pl-1', 'E');          -- refazer no mesmo dia: não conta de novo
  perform public.responder('pl-2', 'C');
  if (select quantidade from public.uso_diario where recurso = 'questoes_por_dia' and user_id = auth.uid()) <> 30 then
    raise exception 'FALHA: refazer a mesma questão contou de novo'; end if;
  raise notice 'ok  mesma questão duas vezes no mesmo dia conta uma vez';
  begin
    perform public.responder('pl-31', 'C');
    raise exception 'FALHA: passou do limite diário do Grátis';
  exception when raise_exception then
    if sqlerrm not like 'limite_plano:%' then raise exception 'FALHA: mensagem do limite: %', sqlerrm; end if;
  end;
  if exists (select 1 from public.tentativas where user_id = auth.uid() and questao_id = 'pl-31')
     or exists (select 1 from public.respostas where user_id = auth.uid() and questao_id = 'pl-31') then
    raise exception 'FALHA: resposta acima do limite foi gravada'; end if;
  if (select quantidade from public.uso_diario where recurso = 'questoes_por_dia' and user_id = auth.uid()) <> 30 then
    raise exception 'FALHA: tentativa recusada contou no uso'; end if;
  perform public.responder('pl-3', 'C');          -- refazer continua liberado mesmo no limite
  perform public.responder('u-pl-propria', 'C');  -- questão própria não conta
  j := public.plano_atual();
  if (j->>'beta')::boolean or (j->>'ilimitado')::boolean or j->>'plano' <> 'gratis' then raise exception 'FALHA: plano_atual com cobrança: %', j; end if;
  raise notice 'ok  com cobrança, Grátis para na 31ª questão (P0001 limite_plano:), sem gravar nada';
end $$;

-- 3b) a sincronização não fura a cota e a exportação traz os dados de plano
do $$ declare n int; j jsonb; begin
  begin
    n := public.sincronizar_respostas('[{"questao_id":"pl-32","marcada":"C","acertos":1,"erros":0},
                                        {"questao_id":"pl-3","marcada":"E","acertos":1,"erros":5}]'::jsonb);
    raise exception 'FALHA: sincronizar_respostas furou a cota';
  exception when raise_exception then
    if sqlerrm not like 'limite_plano:%' then raise exception 'FALHA: mensagem da sincronização: %', sqlerrm; end if;
  end;
  if exists (select 1 from public.respostas where user_id = auth.uid() and questao_id = 'pl-32') then
    raise exception 'FALHA: sincronizar_respostas furou a cota (pl-32 gravada)'; end if;
  j := public.sincronizar_respostas_v2('[{"questao_id":"pl-33","marcada":"C","acertos":1,"erros":0},
                                         {"questao_id":"pl-3","marcada":"E","acertos":1,"erros":5}]'::jsonb);
  if j->'pendentes' <> '["pl-33"]'::jsonb or (j->>'gravadas')::int <> 1 then
    raise exception 'FALHA: v2 deveria gravar pl-3 e deixar pl-33 pendente: %', j; end if;
  if exists (select 1 from public.respostas where user_id = auth.uid() and questao_id = 'pl-33') then
    raise exception 'FALHA: v2 gravou questão acima da cota'; end if;
  if (select erros from public.respostas where user_id = auth.uid() and questao_id = 'pl-3') <> 5 then
    raise exception 'FALHA: sincronizar deixou de atualizar questão já respondida'; end if;
  if (select quantidade from public.uso_diario where recurso = 'questoes_por_dia' and user_id = auth.uid()) <> 30 then
    raise exception 'FALHA: sincronização recusada contou no uso'; end if;
  if (select count(*) from public.uso_questoes_dia where user_id = auth.uid()) <> 30 then
    raise exception 'FALHA: uso_questoes_dia deveria ter 30 linhas'; end if;
  j := public.exportar_meus_dados();
  if not (j ? 'uso_diario' and j ? 'assinaturas' and j ? 'uso_questoes_dia') then
    raise exception 'FALHA: exportação sem dados de plano/uso'; end if;
  if jsonb_array_length(j->'uso_questoes_dia') <> 30 then raise exception 'FALHA: exportação uso_questoes_dia'; end if;
  raise notice 'ok  sincronização respeita a cota (v2 grava o que cabe e devolve as pendentes; antiga recusa o lote); exportação inclui assinaturas e uso';
end $$;

-- ------------------------------------------------------------ 4) cortesia Premium libera
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000009a2';
do $$ begin
  begin perform public.responder('pl-32', 'C'); raise exception 'FALHA: aluno com 31 usadas respondeu nova';
  exception when raise_exception then if sqlerrm not like 'limite_plano:%' then raise; end if; end;
  begin perform public.admin_conceder_plano('00000000-0000-0000-0000-0000000009a2', 'premium'); raise exception 'FALHA: aluno concedeu plano';
  exception when insufficient_privilege then null; end;
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000009a1';
do $$ declare r jsonb; begin
  begin perform public.admin_conceder_plano('00000000-0000-0000-0000-0000000009a2', 'premium', null, 'provedor');
    raise exception 'FALHA: origem provedor aceita'; exception when invalid_parameter_value then null; end;
  begin perform public.admin_conceder_plano('00000000-0000-0000-0000-0000000009a2', 'premium', now() - interval '1 day');
    raise exception 'FALHA: fim no passado aceito'; exception when invalid_parameter_value then null; end;
  begin perform public.admin_conceder_plano('00000000-0000-0000-0000-0000000009a2', 'nao_existe');
    raise exception 'FALHA: plano inexistente aceito'; exception when no_data_found then null; end;
  perform public.admin_conceder_plano('00000000-0000-0000-0000-0000000009a2', 'premium_ia', now() + interval '30 days', 'manual');
  r := public.admin_conceder_plano('00000000-0000-0000-0000-0000000009a2', 'premium', now() + interval '30 days');
  if r->'anterior'->>'plano_id' <> 'premium_ia' then raise exception 'FALHA: assinatura anterior não cancelada: %', r; end if;
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000009a2';
do $$ declare j jsonb; begin
  perform public.responder('pl-32', 'C');
  perform public.responder('pl-33', 'C');
  j := public.plano_atual();
  if j->>'plano' <> 'premium' or j->>'origem' <> 'cortesia' or j->>'status' <> 'ativa' or (j->>'beta')::boolean then
    raise exception 'FALHA: plano_atual com cortesia: %', j; end if;
  if (select count(*) from public.assinaturas) <> 2 then raise exception 'FALHA: aluno deveria ver só as 2 próprias'; end if;
  if (select count(*) from public.assinaturas where status = 'ativa') <> 1 then raise exception 'FALHA: mais de uma vigente'; end if;
  raise notice 'ok  cortesia Premium libera o limite; a anterior é cancelada (uma vigente por conta)';
end $$;
-- índice parcial: duas vigentes para a mesma conta são impossíveis
reset role;
do $$ begin
  begin
    insert into public.assinaturas (user_id, plano_id, status, origem)
    values ('00000000-0000-0000-0000-0000000009a2', 'premium_ia', 'em_teste', 'manual');
    raise exception 'FALHA: duas assinaturas vigentes';
  exception when unique_violation then null; end;
  raise notice 'ok  índice parcial impede duas assinaturas ativas/em teste';
end $$;
-- assinatura vencida (fim no passado) volta ao Grátis
update public.assinaturas set inicio = now() - interval '40 days', fim = now() - interval '1 day'
 where user_id = '00000000-0000-0000-0000-0000000009a2' and status = 'ativa';
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000009a2';
do $$ begin
  if public.plano_atual()->>'plano' <> 'gratis' then raise exception 'FALHA: assinatura vencida ainda vale'; end if;
  begin perform public.responder('pl-34', 'C'); raise exception 'FALHA: vencida liberou questão nova';
  exception when raise_exception then if sqlerrm not like 'limite_plano:%' then raise; end if; end;
  raise notice 'ok  assinatura vencida volta ao Grátis';
end $$;

-- ------------------------------------------------------------ 5) aluno não grava nada
do $$ begin
  begin insert into public.assinaturas (user_id, plano_id) values (auth.uid(), 'premium'); raise exception 'FALHA: aluno inseriu assinatura';
  exception when insufficient_privilege then null; end;
  begin update public.assinaturas set plano_id = 'premium_ia'; raise exception 'FALHA: aluno alterou assinatura';
  exception when insufficient_privilege then null; end;
  begin update public.planos set limites = '{}'; raise exception 'FALHA: aluno alterou plano';
  exception when insufficient_privilege then null; end;
  begin insert into public.planos (id, nome) values ('hack', 'Hack'); raise exception 'FALHA: aluno criou plano';
  exception when insufficient_privilege then null; end;
  begin update public.configuracoes set valor = 'false'; raise exception 'FALHA: aluno alterou configuração';
  exception when insufficient_privilege then null; end;
  begin perform count(*) from public.configuracoes; raise exception 'FALHA: aluno leu configuracoes direto';
  exception when insufficient_privilege then null; end;
  begin delete from public.uso_diario; raise exception 'FALHA: aluno zerou o uso';
  exception when insufficient_privilege then null; end;
  begin perform public.consumir_cota('questoes_por_dia', 1); raise exception 'FALHA: aluno chamou consumir_cota';
  exception when insufficient_privilege then null; end;
  if (select count(*) from public.uso_diario where user_id <> auth.uid()) <> 0 then raise exception 'FALHA: aluno vê uso de outros'; end if;
  if (select count(*) from public.planos) <> 3 then raise exception 'FALHA: aluno deveria ler os planos ativos'; end if;
  raise notice 'ok  aluno não grava assinaturas, planos, configuracoes nem uso_diario';
end $$;

-- ------------------------------------------------------------ 6) RPCs de admin
do $$ begin
  begin perform public.admin_planos(); raise exception 'FALHA: aluno listou planos de admin';
  exception when insufficient_privilege then null; end;
  begin perform public.admin_salvar_plano('gratis', 'Grátis', null, 0, 0, '{"questoes_por_dia": 1000}'); raise exception 'FALHA: aluno salvou plano';
  exception when insufficient_privilege then null; end;
  raise notice 'ok  RPCs de admin recusam aluno (42501)';
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000009a1';
do $$ declare j jsonb; begin
  j := public.admin_planos();
  if jsonb_array_length(j) <> 3 or (j->0->>'id') <> 'gratis' then raise exception 'FALHA: admin_planos: %', j; end if;
  begin perform public.admin_salvar_plano('gratis', 'Grátis', null, null, null, '{"questoes_dia": 5}');
    raise exception 'FALHA: chave de limite desconhecida aceita'; exception when invalid_parameter_value then null; end;
  begin perform public.admin_salvar_plano('gratis', 'Grátis', null, null, null, '{"questoes_por_dia": "5"}');
    raise exception 'FALHA: limite com tipo errado aceito'; exception when invalid_parameter_value then null; end;
  begin perform public.admin_salvar_plano('gratis', 'Grátis', null, null, null, '{"filtros_avancados": 1}');
    raise exception 'FALHA: booleano com tipo errado aceito'; exception when invalid_parameter_value then null; end;
  begin perform public.admin_salvar_plano('gratis', 'Grátis', null, null, null, '{"questoes_por_dia": 2.5}');
    raise exception 'FALHA: limite fracionário aceito'; exception when invalid_parameter_value then null; end;
  begin perform public.admin_salvar_plano('gratis', 'Grátis', null, null, null, null, false);
    raise exception 'FALHA: Grátis desativado'; exception when invalid_parameter_value then null; end;
  begin perform public.admin_salvar_plano('premium', 'Premium', null, -1);
    raise exception 'FALHA: preço negativo aceito'; exception when invalid_parameter_value then null; end;
  -- edição válida: mescla os limites e grava o preço
  j := public.admin_salvar_plano('gratis', 'Grátis', null, null, null, '{"questoes_por_dia": 40}');
  if (j->'limites'->>'questoes_por_dia')::int <> 40 or (j->'limites'->>'simulados_por_mes')::int <> 1 then
    raise exception 'FALHA: limites não mesclados: %', j->'limites'; end if;
  j := public.admin_salvar_plano('premium', 'Premium', null, 1990, null, null, null, '["Questões ilimitadas"]');
  if (j->>'preco_mensal_centavos')::int <> 1990 or j->>'descricao' is null or jsonb_array_length(j->'recursos') <> 1 then
    raise exception 'FALHA: edição do Premium: %', j; end if;
  j := public.admin_salvar_plano('premium_ia', 'Premium IA', null, null, null, null, false);
  raise notice 'ok  admin_salvar_plano valida chaves/tipos, mescla limites, grava preço';
end $$;
-- com o limite do Grátis em 40, o aluno 9a3 (30 usadas) volta a responder
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000009a3';
do $$ begin
  perform public.responder('pl-31', 'C');
  if (select count(*) from public.planos) <> 2 then raise exception 'FALHA: plano inativo visível ao aluno'; end if;
  raise notice 'ok  limite editado pelo admin vale na hora (sem mudar código)';
end $$;

-- ------------------------------------------------------------ 7) auditoria
reset role;
do $$ begin
  if (select count(*) from public.logs_auditoria where acao = 'configuracao_alterada'
        and ator = '00000000-0000-0000-0000-0000000009a1' and alvo = 'configuracoes:cobranca_ativa'
        and detalhes->'depois' = 'true'::jsonb and detalhes->'antes' = 'false'::jsonb) <> 1 then
    raise exception 'FALHA: auditoria de configuração'; end if;
  if (select count(*) from public.logs_auditoria where acao = 'plano_concedido'
        and ator = '00000000-0000-0000-0000-0000000009a1'
        and detalhes->>'usuario' = '00000000-0000-0000-0000-0000000009a2') <> 2 then
    raise exception 'FALHA: auditoria de concessão'; end if;
  if (select count(*) from public.logs_auditoria where acao = 'plano_salvo'
        and ator = '00000000-0000-0000-0000-0000000009a1') <> 3 then
    raise exception 'FALHA: auditoria de plano salvo'; end if;
  if exists (select 1 from public.logs_auditoria where acao in ('plano_salvo','plano_concedido','configuracao_alterada')
               and ator <> '00000000-0000-0000-0000-0000000009a1') then
    raise exception 'FALHA: auditoria de tentativa recusada'; end if;
  raise notice 'ok  auditoria de configuração, concessões e planos salvos (só as aceitas)';
end $$;

-- ------------------------------------------------------------ 8) equipe e anônimo
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000009a1';
do $$ begin
  for i in 1..40 loop perform public.responder('pl-' || i, 'C'); end loop;
  if (public.plano_atual()->>'ilimitado')::boolean is not true then raise exception 'FALHA: admin deveria ser ilimitado'; end if;
  raise notice 'ok  equipe (admin) não tem cota';
end $$;
reset role;
set local role anon;
do $$ declare j jsonb; begin
  j := public.planos_publicos();
  if jsonb_array_length(j) <> 2 or j->0 ? 'ativo' or j->0 ? 'criado_em' or not (j->0 ? 'limites') then
    raise exception 'FALHA: planos_publicos: %', j; end if;
  if not (public.configuracoes_publicas() ? 'cobranca_ativa') then raise exception 'FALHA: configuracoes_publicas'; end if;
  begin perform public.plano_atual(); raise exception 'FALHA: anônimo chamou plano_atual';
  exception when insufficient_privilege then null; end;
  begin perform count(*) from public.assinaturas; raise exception 'FALHA: anônimo leu assinaturas';
  exception when insufficient_privilege then null; end;
  raise notice 'ok  anônimo vê planos_publicos (sem campos internos) e nada mais';
end $$;
do $$ begin
  if (select prosrc from pg_proc where proname = 'cobrar_questao') not like '%pg_advisory_xact_lock(hashtext(''cota:''%' then
    raise exception 'FALHA: cobrar_questao deve travar por usuário antes de registrar uso'; end if;
  raise notice 'ok  cobrança trava por usuário antes de registrar uso (sem impasse entre responder e sincronização)';
end $$;

rollback;
