-- Migração 0021 (reconciliação com o Asaas): permissões, trava, fila, correção pelas
-- mesmas regras do aviso, "não encontrada" com freio, avisos presos e painel.
-- Transação desfeita no fim (now() é o mesmo no teste inteiro: o tempo é simulado
-- mudando as datas gravadas).
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) select ('00000000-0000-0000-0000-0000000021a' || n)::uuid, 'conta' || n || '@x21' from generate_series(1, 9) n;
insert into public.perfis (user_id) select id from auth.users where email like '%@x21' on conflict do nothing;
update public.perfis set papel = 'admin' where user_id = '00000000-0000-0000-0000-0000000021a1';
update public.perfis set papel = 'suporte' where user_id = '00000000-0000-0000-0000-0000000021a9';

create function pg_temp.falha(p_sql text, p_estado text, p_trecho text default '') returns void language plpgsql as $$
begin
  execute p_sql;
  raise exception 'FALHA: deveria recusar: %', p_sql using errcode = 'XX999';
exception when others then
  if sqlstate = 'XX999' then raise; end if;
  if sqlstate <> p_estado or position(lower(p_trecho) in lower(sqlerrm)) = 0 then
    raise exception 'FALHA: % => % % (esperado % %)', p_sql, sqlstate, sqlerrm, p_estado, p_trecho; end if;
end $$;
create function pg_temp.igual(p_oque text, p_veio anyelement, p_esperado anyelement) returns void language plpgsql as $$
begin
  if p_veio is distinct from p_esperado then raise exception 'FALHA: %: veio %, esperado %', p_oque, p_veio, p_esperado; end if;
end $$;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('00000000-0000-0000-0000-0000000021a' || n)::uuid $$;
-- pedido de produção já registrado no Asaas
create function pg_temp.ped(n int, p_ref text, p_status text default 'pendente', p_amb text default 'producao') returns uuid language sql as $$
  insert into public.pedidos_assinatura (user_id, plano_id, ciclo, valor_centavos, ambiente, status, assinatura_ref, primeira_cobranca)
  values (pg_temp.u(n), 'premium', 'mensal', 3000, p_amb, p_status, p_ref, public.dia_cota()) returning id $$;
create function pg_temp.cob(p_id text, p_st text, p_venc date default public.dia_cota(), p_valor numeric default 30, p_mais jsonb default '{}') returns jsonb language sql as $$
  select jsonb_build_object('id', p_id, 'status', p_st, 'deleted', false, 'value', p_valor, 'dueDate', p_venc, 'invoiceUrl', 'https://www.asaas.com/i/' || p_id) || p_mais $$;
-- execução nova (fecha a anterior)
create function pg_temp.nova() returns bigint language plpgsql as $$
declare j jsonb; begin
  update public.reconciliacoes set status = 'concluida', fim = now() where status = 'rodando';
  j := public.reconciliacao_iniciar('producao', 'cron');
  return (j->>'execucao')::bigint;
end $$;
create function pg_temp.lida(p_ex bigint, p_ped uuid, p_ref text, p_cobs jsonb, p_st text default 'ACTIVE', p_del boolean default false) returns jsonb language sql as $$
  select public.reconciliacao_aplicar(p_ex, p_ped, 'lida', jsonb_build_object('assinatura', jsonb_build_object('id', p_ref, 'status', p_st, 'deleted', p_del), 'cobrancas', p_cobs)) $$;
create function pg_temp.codigos(p_ex bigint, p_ped uuid) returns text language sql as $$
  select string_agg(classe || ':' || codigo, ',' order by id) from public.reconciliacao_itens where execucao_id = p_ex and pedido_id = p_ped $$;
create function pg_temp.ass(p_ped uuid) returns public.assinaturas language sql as $$ select a from public.assinaturas a where pedido_id = p_ped $$;

-- ------------------------------------------------------------ 1) nada liga; permissões
do $$ declare f text; t text; c jsonb := public.configuracoes_publicas(); begin
  if c->'checkout_ativo' <> 'false' or c->>'pagamentos_ambiente' <> 'sandbox' or c->'cobranca_ativa' <> 'false' then raise exception 'FALHA: a migração ligou algo %', c; end if;
  foreach f in array array['reconciliacao_iniciar(text,text,uuid,int)','reconciliacao_aplicar(bigint,uuid,text,jsonb)','reconciliacao_encerrar(bigint,text,text)'] loop
    if has_function_privilege('authenticated', 'public.' || f, 'execute') or has_function_privilege('anon', 'public.' || f, 'execute')
       or not has_function_privilege('service_role', 'public.' || f, 'execute') then raise exception 'FALHA: permissão de %', f; end if;
  end loop;
  foreach f in array array['reconciliacao_presos(uuid,text)','reconciliacao_fila(text)','reconciliacao_anotar(bigint,uuid,text,text,boolean,text,text,text,text)',
      'reconciliacao_cobrancas(public.reconciliacoes,public.pedidos_assinatura,jsonb)'] loop
    if has_function_privilege('authenticated', 'public.' || f, 'execute') or has_function_privilege('anon', 'public.' || f, 'execute') then raise exception 'FALHA: % aberta', f; end if;
  end loop;
  foreach t in array array['reconciliacoes','reconciliacao_itens','reconciliacao_pedidos'] loop
    if has_table_privilege('authenticated', 'public.' || t, 'select,insert,update,delete') or has_table_privilege('anon', 'public.' || t, 'select')
       or not (select relrowsecurity from pg_class where oid = ('public.' || t)::regclass) then raise exception 'FALHA: tabela %', t; end if;
  end loop;
  if has_function_privilege('anon', 'public.admin_reconciliacao(int)', 'execute') then raise exception 'FALHA: anon no painel'; end if;
  raise notice 'ok  nada ligado; RPCs do servidor só para service_role; tabelas fechadas';
end $$;

-- ------------------------------------------------------------ 2) iniciar: papel, ambiente, trava que se solta, rodízio
do $$ declare j jsonb; v_ex bigint; a uuid; b uuid; c uuid; d uuid; begin
  perform pg_temp.falha($q$select public.reconciliacao_iniciar('producao', 'cron')$q$, 'P0001', 'ambiente');
  update public.configuracoes set valor = '"producao"' where chave = 'pagamentos_ambiente';
  perform pg_temp.falha($q$select public.reconciliacao_iniciar('sandbox', 'cron')$q$, 'P0001', 'ambiente');
  perform pg_temp.falha(format('select public.reconciliacao_iniciar(''producao'', ''admin'', %L)', pg_temp.u(2)), '42501');
  perform pg_temp.falha(format('select public.reconciliacao_iniciar(''producao'', ''admin'', %L)', pg_temp.u(9)), '42501');
  perform pg_temp.falha($q$select public.reconciliacao_iniciar('producao', 'admin')$q$, '22023');
  perform pg_temp.falha(format('select public.reconciliacao_iniciar(''producao'', ''cron'', %L)', pg_temp.u(1)), '22023');
  perform pg_temp.falha($q$select public.reconciliacao_iniciar('producao', 'outra')$q$, '22023');

  a := pg_temp.ped(2, 'f_a'); b := pg_temp.ped(3, 'f_b'); c := pg_temp.ped(4, 'f_c', 'cancelado'); d := pg_temp.ped(5, null);
  update public.pedidos_assinatura set cancelada_em = now() - interval '61 days' where id = c;   -- velho: fora
  update public.pedidos_assinatura set reservado_ate = now() + interval '1 minute' where id = d; -- checkout em curso: fora
  perform pg_temp.ped(6, 'f_s', 'pendente', 'sandbox');                                         -- outro ambiente: fora
  insert into public.reconciliacao_pedidos (pedido_id, tentado_em) values (a, now() - interval '1 day');
  insert into public.pagamentos (pagamento_ref, pedido_id, user_id, status) values ('f_p1', a, pg_temp.u(2), 'pendente'), ('f_p2', a, pg_temp.u(2), 'pago');
  j := public.reconciliacao_iniciar('producao', 'admin', pg_temp.u(1));
  if (select array_agg(x->>'pedido_id') from jsonb_array_elements(j->'itens') x) <> array[b::text, a::text] then raise exception 'FALHA: fila %', j; end if;
  perform pg_temp.igual('abertas', j->'itens'->1->'abertas', '["f_p1"]'::jsonb);
  perform pg_temp.igual('quem disparou', (select disparada_por from public.reconciliacoes where id = (j->>'execucao')::bigint), pg_temp.u(1));
  if j::text ~ '@' or not exists (select 1 from public.logs_auditoria where acao = 'reconciliacao_iniciada' and ator = pg_temp.u(1)) then raise exception 'FALHA: auditoria do início'; end if;
  v_ex := (j->>'execucao')::bigint;
  perform pg_temp.igual('trava', public.reconciliacao_iniciar('producao', 'cron')->>'acao', 'em_andamento');
  update public.reconciliacoes set expira_em = now() where id = v_ex;
  perform pg_temp.falha(format('select public.reconciliacao_aplicar(%s, %L, ''erro'')', v_ex, a), 'P0001', 'já terminou');
  update public.pedidos_assinatura set reservado_ate = now() - interval '1 second' where id = d;   -- reserva venceu: entra
  update public.pedidos_assinatura set criado_em = now() - interval '31 days' where id = d;        -- velho demais: sai
  perform pg_temp.igual('fila sem o velho', (select count(*)::int from public.reconciliacao_fila('producao')), 2);
  update public.pedidos_assinatura set criado_em = now() where id = d;
  j := public.reconciliacao_iniciar('producao', 'cron', null, 1);
  perform pg_temp.igual('solta sozinha', j->>'acao', 'rodar');
  perform pg_temp.igual('a morta', (select status from public.reconciliacoes where id = v_ex), 'expirada');
  perform pg_temp.igual('limite', jsonb_array_length(j->'itens') * 10 + (j->>'restantes')::int, 12);
  -- erro também roda a fila, mas não conta como conferido nem muda o pedido
  perform public.reconciliacao_aplicar((j->>'execucao')::bigint, a, 'erro', '{"codigo":"sem_resposta"}');
  perform pg_temp.igual('erro', (select tentado_em = now() and conferido_em is null from public.reconciliacao_pedidos where pedido_id = a), true);
  perform pg_temp.igual('nada mudou', (select status from public.pedidos_assinatura where id = a), 'pendente');
  perform public.reconciliacao_encerrar((j->>'execucao')::bigint, 'concluida');
  delete from public.pedidos_assinatura where id in (a, b, c, d);
  raise notice 'ok  papel e ambiente conferidos; uma por vez, trava vence; menos recentemente verificado primeiro';
end $$;

-- ------------------------------------------------------------ 3) avisos perdidos: ativa, não repete, regras iguais às do aviso
do $$ declare h date := public.dia_cota(); p uuid := pg_temp.ped(2, 'sub_2'); e bigint; j jsonb; a public.assinaturas; n int; begin
  e := pg_temp.nova();
  j := pg_temp.lida(e, p, 'sub_2', jsonb_build_array(pg_temp.cob('p2a', 'RECEIVED'), pg_temp.cob('p2b', 'PENDING', h + 30)));
  perform pg_temp.igual('corrigiu', j->>'correcoes', '2');
  a := pg_temp.ass(p);
  if a.status <> 'ativa' or a.periodo_fim <> public.pagamento_fim_periodo(h, 'mensal', h) or a.fim <> a.periodo_fim + interval '3 days' then raise exception 'FALHA: acesso %', a; end if;
  perform pg_temp.igual('códigos', pg_temp.codigos(e, p), 'correcao:ativada,correcao:registrado');
  perform pg_temp.igual('não finge aviso', (select count(*)::int from public.eventos_pagamento where resumo->>'assinatura' = 'sub_2'), 0);
  select count(*) into n from public.logs_auditoria;
  j := pg_temp.lida(e, p, 'sub_2', jsonb_build_array(pg_temp.cob('p2a', 'RECEIVED'), pg_temp.cob('p2b', 'PENDING', h + 30)));
  perform pg_temp.igual('de novo: nada', j->>'resultado', 'ok');
  perform pg_temp.igual('sem auditoria nova', (select count(*)::int from public.logs_auditoria), n);
  -- vencida, depois data nova (volta a pendente), depois removida
  perform pg_temp.lida(e, p, 'sub_2', jsonb_build_array(pg_temp.cob('p2a', 'RECEIVED'), pg_temp.cob('p2b', 'OVERDUE', h + 30)));
  if (pg_temp.ass(p)).inadimplente_desde is null then raise exception 'FALHA: inadimplência'; end if;
  perform pg_temp.lida(e, p, 'sub_2', jsonb_build_array(pg_temp.cob('p2b', 'PENDING', h + 30)));
  perform pg_temp.igual('voltou a pendente', (select status from public.pagamentos where pagamento_ref = 'p2b'), 'pendente');
  perform pg_temp.lida(e, p, 'sub_2', jsonb_build_array(pg_temp.cob('p2b', 'PENDING', h + 30, 30, '{"deleted":true}')));
  perform pg_temp.igual('removida', (select status from public.pagamentos where pagamento_ref = 'p2b'), 'removido');
  perform pg_temp.lida(e, p, 'sub_2', jsonb_build_array(pg_temp.cob('p2b', 'OVERDUE', h + 30)));
  perform pg_temp.igual('restaurada e vencida', (select status from public.pagamentos where pagamento_ref = 'p2b'), 'vencido');
  -- lista vazia não tira nada
  perform pg_temp.lida(e, p, 'sub_2', '[]');
  perform pg_temp.igual('lista vazia', (pg_temp.ass(p)).status, 'ativa');
  -- estorno em andamento não muda; estorno encerra; "recebida" depois é final e só avisa
  perform pg_temp.lida(e, p, 'sub_2', jsonb_build_array(pg_temp.cob('p2a', 'REFUND_IN_PROGRESS')));
  perform pg_temp.igual('em andamento', (pg_temp.ass(p)).status, 'ativa');
  perform pg_temp.lida(e, p, 'sub_2', jsonb_build_array(pg_temp.cob('p2a', 'REFUNDED')));
  perform pg_temp.igual('estorno', (pg_temp.ass(p)).status, 'cancelada');
  e := pg_temp.nova();
  j := pg_temp.lida(e, p, 'sub_2', jsonb_build_array(pg_temp.cob('p2a', 'RECEIVED')));
  perform pg_temp.igual('final', pg_temp.codigos(e, p), 'atencao:ignorado_final');
  perform pg_temp.igual('segue estornada', (select status from public.pagamentos where pagamento_ref = 'p2a'), 'estornado');
  -- valor menor, situação desconhecida, cobrança que sumiu
  e := pg_temp.nova();
  perform pg_temp.lida(e, p, 'sub_2', jsonb_build_array(pg_temp.cob('p2c', 'RECEIVED', h, 1), pg_temp.cob('p2d', 'NOVIDADE'), '{"id":"p2b","ausente":true}'::jsonb));
  perform pg_temp.igual('atenções', (select string_agg(codigo, ',' order by codigo) from public.reconciliacao_itens where execucao_id = e and atencao), 'cobranca_nao_encontrada,status_sem_regra,valor_divergente');
  perform pg_temp.igual('não ativou', (pg_temp.ass(p)).status, 'cancelada');
  select count(*) into n from public.logs_auditoria;
  e := pg_temp.nova(); perform pg_temp.lida(e, p, 'sub_2', jsonb_build_array(pg_temp.cob('p2c', 'RECEIVED', h, 1)));
  perform pg_temp.igual('divergente continua à vista', pg_temp.codigos(e, p), 'atencao:valor_divergente');
  perform pg_temp.igual('sem auditoria repetida', (select count(*)::int from public.logs_auditoria), n);
  -- entrada inválida não muda nada
  perform pg_temp.falha(format('select public.reconciliacao_aplicar(%s, %L, ''lida'', ''{"assinatura":{"id":"sub_2"}}'')', e, p), '22023');
  perform pg_temp.falha(format('select public.reconciliacao_aplicar(%s, %L, ''lida'', ''{"assinatura":{"id":"sub_x"},"cobrancas":[]}'')', e, p), '22023');
  perform pg_temp.falha(format('select public.reconciliacao_aplicar(%s, %L, ''cancelar'')', e, p), '22023');
  raise notice 'ok  aviso perdido corrigido pelas regras da 0016; repetir não muda; finais e valor respeitados';
end $$;

-- ------------------------------------------------------------ 4) aviso que chegou durante a leitura vence
do $$ declare h date := public.dia_cota(); p uuid := pg_temp.ped(3, 'sub_3'); e bigint; begin
  e := pg_temp.nova();
  update public.reconciliacoes set inicio = now() - interval '2 minutes' where id = e;
  insert into public.pagamentos (pagamento_ref, pedido_id, user_id, status, valor_centavos, vencimento, atualizado_em)
  values ('p3a', p, pg_temp.u(3), 'removido', 3000, h, now() - interval '1 minute');
  perform pg_temp.lida(e, p, 'sub_3', jsonb_build_array(pg_temp.cob('p3a', 'PENDING')));
  perform pg_temp.igual('não desfez o aviso', (select status from public.pagamentos where pagamento_ref = 'p3a'), 'removido');
  update public.pagamentos set atualizado_em = now() - interval '1 hour' where pagamento_ref = 'p3a';
  perform pg_temp.lida(e, p, 'sub_3', jsonb_build_array(pg_temp.cob('p3a', 'PENDING')));
  perform pg_temp.igual('na próxima, corrige', (select status from public.pagamentos where pagamento_ref = 'p3a'), 'pendente');
  raise notice 'ok  o que mudou por aviso durante a execução não é tocado';
end $$;

-- ------------------------------------------------------------ 5) cancelamento só com confirmação
do $$ declare h date := public.dia_cota(); p uuid := pg_temp.ped(4, 'sub_4'); e bigint; a public.assinaturas; begin
  e := pg_temp.nova();
  perform pg_temp.lida(e, p, 'sub_4', jsonb_build_array(pg_temp.cob('p4a', 'CONFIRMED')));
  perform pg_temp.lida(e, p, 'sub_4', jsonb_build_array(pg_temp.cob('p4a', 'CONFIRMED')), 'INACTIVE');
  perform pg_temp.igual('inativa só avisa', (select cancelada_em is null from public.pedidos_assinatura where id = p), true);
  if pg_temp.codigos(e, p) !~ 'atencao:parada_no_asaas' then raise exception 'FALHA: %', pg_temp.codigos(e, p); end if;
  perform pg_temp.lida(e, p, 'sub_4', jsonb_build_array(pg_temp.cob('p4a', 'CONFIRMED')), 'INACTIVE', true);
  a := pg_temp.ass(p);
  if a.cancelada_em is null or a.status <> 'ativa' or a.fim <> a.periodo_fim then raise exception 'FALHA: removida mantém o período pago %', a; end if;
  e := pg_temp.nova();
  perform pg_temp.lida(e, p, 'sub_4', jsonb_build_array(pg_temp.cob('p4a', 'CONFIRMED')), 'INACTIVE', true);
  perform pg_temp.igual('já cancelada', pg_temp.codigos(e, p), null::text);
  perform pg_temp.lida(e, p, 'sub_4', '[]');
  perform pg_temp.igual('ativa lá, cancelada aqui', pg_temp.codigos(e, p), 'atencao:cancelada_aqui_ativa_no_asaas');
  perform pg_temp.igual('404 de cancelada é esperado', public.reconciliacao_aplicar(e, p, 'nao_encontrada')->>'atencao', 'true');
  perform pg_temp.igual('sem item de 404', (select count(*)::int from public.reconciliacao_itens where pedido_id = p and codigo = 'nao_encontrada'), 0);
  raise notice 'ok  deleted=true cancela e mantém o período pago; inativa e divergência só avisam';
end $$;

-- ------------------------------------------------------------ 6) 404: duas execuções, 20 h e freio
do $$ declare h date := public.dia_cota(); p uuid := pg_temp.ped(5, 'sub_5', 'pago'); q uuid := pg_temp.ped(6, 'sub_6', 'pago'); o uuid; e bigint; j jsonb; begin
  select id into o from public.pedidos_assinatura where assinatura_ref = 'sub_3';
  -- sozinho: nada prova que a chave é da conta certa
  e := pg_temp.nova(); perform public.reconciliacao_aplicar(e, p, 'nao_encontrada');
  j := public.reconciliacao_encerrar(e, 'concluida');
  perform pg_temp.igual('freio sem prova', (j->>'freio')::boolean, true);
  perform pg_temp.igual('recomeça a contagem', (select nao_encontrada_em from public.reconciliacao_pedidos where pedido_id = p), null::timestamptz);
  -- 1ª vez com prova: só marca
  e := pg_temp.nova(); perform pg_temp.lida(e, o, 'sub_3', '[]'); perform public.reconciliacao_aplicar(e, p, 'nao_encontrada');
  j := public.reconciliacao_encerrar(e, 'concluida');
  if (j->>'freio')::boolean or (j->>'corrigidos')::int <> 0 or (j->>'atencao')::int <> 1 then raise exception 'FALHA: 1ª vez %', j; end if;
  -- de novo antes de 20 h: ainda não
  update public.reconciliacao_pedidos set nao_encontrada_em = now() - interval '19 hours' where pedido_id = p;
  e := pg_temp.nova(); perform pg_temp.lida(e, o, 'sub_3', '[]'); perform public.reconciliacao_aplicar(e, p, 'nao_encontrada'); perform public.reconciliacao_encerrar(e, 'concluida');
  perform pg_temp.igual('19 h', (select cancelada_em from public.pedidos_assinatura where id = p), null::timestamptz);
  update public.reconciliacao_pedidos set nao_encontrada_em = now() - interval '21 hours' where pedido_id = p;
  -- execução que falhou não cancela; muitas de uma vez: freio
  e := pg_temp.nova(); perform pg_temp.lida(e, o, 'sub_3', '[]'); perform public.reconciliacao_aplicar(e, p, 'nao_encontrada'); perform public.reconciliacao_encerrar(e, 'falhou', 'chave_recusada');
  perform pg_temp.igual('falhou', (select cancelada_em from public.pedidos_assinatura where id = p), null::timestamptz);
  e := pg_temp.nova(); perform pg_temp.lida(e, o, 'sub_3', '[]');
  perform public.reconciliacao_aplicar(e, p, 'nao_encontrada'); perform public.reconciliacao_aplicar(e, q, 'nao_encontrada');
  j := public.reconciliacao_encerrar(e, 'concluida');
  if not (j->>'freio')::boolean or exists (select 1 from public.pedidos_assinatura where id in (p, q) and cancelada_em is not null) then raise exception 'FALHA: freio %', j; end if;
  -- achou no meio: a série zera
  e := pg_temp.nova(); perform public.reconciliacao_aplicar(e, p, 'nao_encontrada'); perform pg_temp.lida(e, p, 'sub_5', '[]');
  perform pg_temp.igual('zera ao achar', (select nao_encontrada_em from public.reconciliacao_pedidos where pedido_id = p), null::timestamptz);
  -- 2ª vez, com prova e 20 h: cancela pela mesma regra
  update public.reconciliacao_pedidos set nao_encontrada_em = now() - interval '21 hours' where pedido_id = p;
  e := pg_temp.nova(); perform pg_temp.lida(e, o, 'sub_3', '[]'); perform public.reconciliacao_aplicar(e, p, 'nao_encontrada');
  j := public.reconciliacao_encerrar(e, 'concluida');
  if (j->>'corrigidos')::int <> 1 or (j->>'atencao')::int <> 0 or (select cancelada_em from public.pedidos_assinatura where id = p) is null then raise exception 'FALHA: cancelar %', j; end if;
  perform pg_temp.igual('encerrar de novo só mostra', public.reconciliacao_encerrar(e, 'falhou')->>'status', 'concluida');
  raise notice 'ok  404 só cancela na 2ª execução, com 20 h e sem freio';
end $$;

-- ------------------------------------------------------------ 7) sem assinatura registrada e avisos presos
do $$ declare h date := public.dia_cota(); p uuid; q uuid; e bigint; j jsonb; begin
  p := pg_temp.ped(7, null);
  perform public.pagamento_webhook(jsonb_build_object('id', 'r_ev1', 'event', 'PAYMENT_OVERDUE', 'payment', jsonb_build_object('id', 'p7a', 'subscription', 'sub_7', 'value', 30, 'dueDate', h)), 'producao');
  perform pg_temp.igual('preso', (select resultado from public.eventos_pagamento where evento_id = 'r_ev1'), 'sem_pedido');
  e := pg_temp.nova();
  perform public.reconciliacao_aplicar(e, p, 'sem_assinatura');
  perform pg_temp.igual('nada achado, nada cancelado', (select status from public.pedidos_assinatura where id = p), 'pendente');
  perform public.reconciliacao_aplicar(e, p, 'duplicada');
  perform pg_temp.igual('duplicada só avisa', pg_temp.codigos(e, p), 'atencao:assinaturas_duplicadas');
  e := pg_temp.nova();
  perform pg_temp.lida(e, p, 'sub_7', jsonb_build_array(pg_temp.cob('p7a', 'RECEIVED')));
  perform pg_temp.igual('vinculou', (select assinatura_ref || status from public.pedidos_assinatura where id = p), 'sub_7pago');
  perform pg_temp.igual('acesso', (pg_temp.ass(p)).status, 'ativa');
  -- ambiente divergente: o pedido vai para o começo da fila e o aviso é encerrado depois da leitura
  q := pg_temp.ped(8, 'sub_8');
  perform pg_temp.lida(e, q, 'sub_8', '[]');
  update public.reconciliacao_pedidos set tentado_em = now() - interval '1 hour' where pedido_id = q;
  perform public.pagamento_webhook(jsonb_build_object('id', 'r_ev2', 'event', 'PAYMENT_RECEIVED', 'payment', jsonb_build_object('id', 'p8a', 'subscription', 'sub_8', 'value', 30, 'dueDate', h)), 'sandbox');
  update public.reconciliacoes set status = 'concluida' where status = 'rodando';
  j := public.reconciliacao_iniciar('producao', 'cron');
  perform pg_temp.igual('primeiro da fila', j->'itens'->0->>'pedido_id', q::text);
  perform pg_temp.lida((j->>'execucao')::bigint, q, 'sub_8', jsonb_build_array(pg_temp.cob('p8a', 'RECEIVED')));
  perform pg_temp.igual('aviso encerrado', (select resultado from public.eventos_pagamento where evento_id = 'r_ev2'), 'reconciliado');
  perform pg_temp.igual('ativou', (pg_temp.ass(q)).status, 'ativa');
  -- sandbox: dinheiro fictício não libera acesso para quem não é admin
  update public.configuracoes set valor = '"sandbox"' where chave = 'pagamentos_ambiente';
  update public.reconciliacoes set status = 'concluida' where status = 'rodando';
  j := public.reconciliacao_iniciar('sandbox', 'cron');
  select id into p from public.pedidos_assinatura where assinatura_ref = 'f_s';
  perform pg_temp.lida((j->>'execucao')::bigint, p, 'f_s', jsonb_build_array(pg_temp.cob('ps1', 'RECEIVED')));
  if (pg_temp.ass(p)).id is not null then raise exception 'FALHA: sandbox liberou acesso'; end if;
  perform pg_temp.igual('pedido de outro ambiente é ignorado', public.reconciliacao_aplicar((j->>'execucao')::bigint, q, 'nao_encontrada')->>'resultado', 'sem_pedido');
  update public.configuracoes set valor = '"producao"' where chave = 'pagamentos_ambiente';
  raise notice 'ok  assinatura achada pela referência, avisos presos resolvidos, sandbox sem acesso';
end $$;

-- ------------------------------------------------------------ 8) painel
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000021a2';
do $$ begin
  perform pg_temp.falha('select public.admin_reconciliacao()', '42501');
  perform pg_temp.falha('select * from public.reconciliacao_itens', '42501');
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000021a9';
do $$ begin perform pg_temp.falha('select public.admin_reconciliacao()', '42501'); end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000021a1';
do $$ declare j jsonb := public.admin_reconciliacao(1); begin
  if j->>'ambiente' <> 'producao' or j->'ultima'->>'origem' <> 'cron' or jsonb_array_length(j->'pendencias') <> 1 or (j->>'pendencias_total')::int < 2 or j::text ~ '@x21' then
    raise exception 'FALHA: painel %', j; end if;
  if public.admin_reconciliacao(100)->'pendencias' @> '[{"codigo":"assinatura_divergente"}]' then raise exception 'FALHA: pendência inesperada'; end if;
  raise notice 'ok  painel só para admin, sem dados pessoais';
end $$;
reset role;
rollback;
