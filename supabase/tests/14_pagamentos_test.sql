-- Migração 0016 (assinatura paga via Asaas): configurações, permissões,
-- iniciar/registrar/cancelar, webhook idempotente e tolerante a ordem trocada,
-- estorno, inadimplência, exclusão de conta, exportação e painel.
-- Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000016a1','adm16@x'),
  ('00000000-0000-0000-0000-0000000016a2','aluno16@x'),
  ('00000000-0000-0000-0000-0000000016a3','outra16@x'),
  ('00000000-0000-0000-0000-0000000016a4',null)
  on conflict do nothing;
insert into public.perfis (user_id) select id from auth.users where id::text like '%16a_' on conflict do nothing;
update public.perfis set papel = 'admin' where user_id = '00000000-0000-0000-0000-0000000016a1';

-- auxiliares do teste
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
-- evento de pagamento: devolve o resultado
create function pg_temp.pg(p_ev text, p_tipo text, p_pag text, p_ass text, p_valor numeric, p_venc date, p_ext text default null, p_amb text default 'producao')
returns text language sql as $$
  select public.pagamento_webhook(jsonb_build_object('id', p_ev, 'event', p_tipo, 'dateCreated', '2026-12-22 10:00:00',
    'payment', jsonb_build_object('id', p_pag, 'customer', 'cus_segredo', 'subscription', p_ass, 'status', 'X', 'value', p_valor,
      'dueDate', p_venc, 'invoiceUrl', 'https://www.asaas.com/i/' || p_pag, 'externalReference', p_ext, 'description', 'Fulano de Tal')), p_amb)->>'resultado'
$$;
create function pg_temp.sub(p_ev text, p_tipo text, p_ass text, p_ext text default null, p_amb text default 'producao')
returns text language sql as $$
  select public.pagamento_webhook(jsonb_build_object('id', p_ev, 'event', p_tipo,
    'subscription', jsonb_build_object('id', p_ass, 'customer', 'cus_segredo', 'externalReference', p_ext, 'value', 30)), p_amb)->>'resultado'
$$;
create function pg_temp.sp(d date) returns timestamptz language sql as $$ select d::timestamp at time zone 'America/Sao_Paulo' $$;
create function pg_temp.ass(p_user text) returns public.assinaturas language sql as $$
  select a from public.assinaturas a where user_id = ('00000000-0000-0000-0000-0000000016' || p_user)::uuid
   order by (status in ('ativa','em_teste')) desc, id desc limit 1 $$;

-- ------------------------------------------------------------ 1) nasce desligado, preços nulos
do $$ declare c jsonb := public.configuracoes_publicas(); begin
  if c->'checkout_ativo' <> 'false' or c->>'pagamentos_ambiente' <> 'sandbox' or c->'cobranca_ativa' <> 'false' then
    raise exception 'FALHA: padrões %', c; end if;
  if exists (select 1 from public.planos where preco_mensal_centavos is not null or preco_anual_centavos is not null) then
    raise exception 'FALHA: a migração não pode criar preço'; end if;
  raise notice 'ok  checkout desligado, sandbox, cobrança desligada e preços nulos';
end $$;

-- ------------------------------------------------------------ 2) permissões
do $$ declare f text; t text; begin
  foreach f in array array['pagamento_iniciar(uuid,text,text)','pagamento_registrar(uuid,text,text,text)','pagamento_liberar(uuid)',
      'pagamento_cancelar_info(uuid)','pagamento_cancelada(uuid)','pagamento_webhook(jsonb,text)'] loop
    if has_function_privilege('authenticated', 'public.' || f, 'execute') or has_function_privilege('anon', 'public.' || f, 'execute')
       or not has_function_privilege('service_role', 'public.' || f, 'execute') then raise exception 'FALHA: permissão de %', f; end if;
  end loop;
  foreach f in array array['pagamento_aplicar(text,jsonb,text,text)','pagamento_recalcular(uuid,text)','pagamento_encerrar_pedido(uuid)','pagamento_em_aberto(uuid)'] loop
    if has_function_privilege('authenticated', 'public.' || f, 'execute') then raise exception 'FALHA: % aberta', f; end if;
  end loop;
  foreach t in array array['clientes_pagamento','eventos_pagamento'] loop
    if has_table_privilege('authenticated', 'public.' || t, 'select') then raise exception 'FALHA: navegador lê %', t; end if;
  end loop;
  foreach t in array array['pedidos_assinatura','pagamentos'] loop
    if has_table_privilege('authenticated', 'public.' || t, 'insert,update,delete') or has_table_privilege('anon', 'public.' || t, 'select') then
      raise exception 'FALHA: permissões de %', t; end if;
  end loop;
  if has_function_privilege('anon', 'public.minha_assinatura()', 'execute') or has_function_privilege('anon', 'public.admin_pagamentos(int)', 'execute') then
    raise exception 'FALHA: anon'; end if;
  raise notice 'ok  RPCs do servidor só para service_role; navegador não grava nem lê eventos e clientes';
end $$;

-- ------------------------------------------------------------ 3) configurações conferidas
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000016a1';
do $$ begin
  perform pg_temp.falha($q$select public.admin_definir_configuracao('checkout_ativo', '"sim"')$q$, '22023');
  perform pg_temp.falha($q$select public.admin_definir_configuracao('pagamentos_ambiente', '"teste"')$q$, '22023');
  perform pg_temp.falha($q$select public.admin_definir_configuracao('pagamentos_ambiente', 'true')$q$, '22023');
  perform public.admin_definir_configuracao('checkout_ativo', 'true');
end $$;
reset role;

-- ------------------------------------------------------------ 4) iniciar: regras
do $$ declare a1 uuid := '00000000-0000-0000-0000-0000000016a1'; begin
  perform pg_temp.falha($q$select public.pagamento_iniciar('00000000-0000-0000-0000-0000000016a1', 'premium', 'mensal')$q$, 'P0001', 'não está à venda');
  update public.planos set preco_mensal_centavos = 3000, preco_anual_centavos = 30000 where id = 'premium';
  update public.planos set preco_mensal_centavos = 5000 where id = 'premium_ia';
  perform pg_temp.falha($q$select public.pagamento_iniciar('00000000-0000-0000-0000-0000000016a2', 'premium', 'mensal')$q$, 'P0001', 'testes');
  perform pg_temp.falha($q$select public.pagamento_iniciar('00000000-0000-0000-0000-0000000016a1', 'gratis', 'mensal')$q$, 'P0001');
  perform pg_temp.falha($q$select public.pagamento_iniciar('00000000-0000-0000-0000-0000000016a1', 'premium_ia', 'anual')$q$, 'P0001');
  perform pg_temp.falha($q$select public.pagamento_iniciar('00000000-0000-0000-0000-0000000016a1', 'premium', 'semanal')$q$, '22023');
  update public.configuracoes set valor = 'false' where chave = 'checkout_ativo';
  perform pg_temp.falha($q$select public.pagamento_iniciar('00000000-0000-0000-0000-0000000016a1', 'premium', 'mensal')$q$, 'P0001', 'disponíveis');
  update public.configuracoes set valor = 'true' where chave = 'checkout_ativo';
  raise notice 'ok  iniciar recusa checkout desligado, não admin em sandbox, plano grátis/sem preço e ciclo inválido';
end $$;

-- ------------------------------------------------------------ 5) sandbox (admin): fluxo e clique duplo
do $$ declare a1 uuid := '00000000-0000-0000-0000-0000000016a1'; j jsonb; k jsonb; h date := public.dia_cota(); a public.assinaturas; begin
  j := public.pagamento_iniciar(a1, 'premium', 'mensal');
  if j->>'acao' <> 'criar' or j->>'email' <> 'adm16@x' or (j->>'valor_centavos')::int <> 3000 or (j->>'primeira_cobranca')::date <> h then
    raise exception 'FALHA: iniciar %', j; end if;
  perform pg_temp.falha(format('select public.pagamento_iniciar(%L, ''premium'', ''mensal'')', a1), 'P0001', 'já está sendo gerada');
  perform pg_temp.falha(format('select public.pagamento_cancelar_info(%L)', a1), 'P0001');
  -- a função morreu: passada a reserva, retoma o MESMO pedido (mesma externalReference)
  update public.pedidos_assinatura set reservado_ate = now() - interval '1 second' where user_id = a1;
  k := public.pagamento_iniciar(a1, 'premium', 'mensal');
  perform pg_temp.igual('mesmo pedido', k->>'pedido_id', j->>'pedido_id');
  -- registrar sem link e depois com link
  k := public.pagamento_registrar((j->>'pedido_id')::uuid, 'cus_1', 'sub_s1', null);
  if not (k->>'ok')::boolean then raise exception 'FALHA: registrar %', k; end if;
  perform pg_temp.igual('sem link', public.pagamento_iniciar(a1, 'premium', 'mensal')->>'acao', 'buscar_link');
  perform public.pagamento_registrar((j->>'pedido_id')::uuid, null, 'sub_s1', 'https://sandbox.asaas.com/i/abc');
  k := public.pagamento_iniciar(a1, 'premium', 'mensal');
  if k->>'acao' <> 'reaproveitar' or k->>'link' <> 'https://sandbox.asaas.com/i/abc' then raise exception 'FALHA: reaproveitar %', k; end if;
  -- uma segunda assinatura para o mesmo pedido deve ser apagada pela função
  if not (public.pagamento_registrar((j->>'pedido_id')::uuid, 'cus_1', 'sub_dup', null)->>'cancelar')::boolean then raise exception 'FALHA: duplicata aceita'; end if;
  perform pg_temp.igual('apagar a cópia não cancela a boa', pg_temp.sub('ev_dup', 'SUBSCRIPTION_DELETED', 'sub_dup', j->>'pedido_id', 'sandbox'), 'assinatura_divergente');
  -- outro ciclo: manda limpar a pendente antes
  k := public.pagamento_iniciar(a1, 'premium', 'anual');
  if k->>'acao' <> 'limpar' or k->>'assinatura_ref' <> 'sub_s1' then raise exception 'FALHA: limpar %', k; end if;
  perform pg_temp.igual('cancelar pendente', public.pagamento_cancelada((k->>'pedido_id')::uuid), 'pedido_cancelado');
  perform pg_temp.igual('idempotente', public.pagamento_cancelada((k->>'pedido_id')::uuid), 'ja_cancelada');
  k := public.pagamento_iniciar(a1, 'premium', 'anual');
  if k->>'acao' <> 'criar' or k->>'cliente_ref' <> 'cus_1' or (k->>'valor_centavos')::int <> 30000 then raise exception 'FALHA: anual %', k; end if;
  -- Asaas recusou: libera e a próxima tentativa é um pedido novo, sem esperar
  perform public.pagamento_liberar((k->>'pedido_id')::uuid);
  j := public.pagamento_iniciar(a1, 'premium', 'mensal');
  perform pg_temp.igual('depois de liberar', j->>'acao', 'criar');
  -- aviso chega ANTES do registrar: acha pela externalReference
  perform pg_temp.igual('pago antes de registrar', pg_temp.pg('ev_s1', 'PAYMENT_RECEIVED', 'pay_s1', 'sub_s2', 30, h, j->>'pedido_id', 'sandbox'), 'ativada');
  k := public.pagamento_registrar((j->>'pedido_id')::uuid, 'cus_1', 'sub_s2', 'https://sandbox.asaas.com/i/z');
  if not (k->>'ok')::boolean then raise exception 'FALHA: registrar depois do aviso %', k; end if;
  a := pg_temp.ass('a1');
  if a.plano_id <> 'premium' or a.origem <> 'provedor' or a.provedor <> 'asaas' or a.provedor_ref <> 'sub_s2' or a.ciclo <> 'mensal' then raise exception 'FALHA: assinatura %', a; end if;
  perform pg_temp.igual('ambiente trocado', pg_temp.pg('ev_s2', 'PAYMENT_REFUNDED', 'pay_s1', 'sub_s2', 30, h, null, 'producao'), 'ambiente_divergente');
  perform pg_temp.igual('reenviado no ambiente certo', pg_temp.pg('ev_s2', 'PAYMENT_REFUNDED', 'pay_s1', 'sub_s2', 30, h, null, 'sandbox'), 'encerrada');
  -- quem deixou de ser admin não ganha acesso com dinheiro fictício
  update public.perfis set papel = 'estudante' where user_id = a1;
  perform pg_temp.igual('sandbox sem admin', pg_temp.pg('ev_s3', 'PAYMENT_RECEIVED', 'pay_s2', 'sub_s2', 30, h, null, 'sandbox'), 'sandbox_sem_acesso');
  update public.perfis set papel = 'admin' where user_id = a1;
  -- pedido de sandbox não prende a conta depois que o ambiente vira produção
  perform pg_temp.igual('renova no sandbox', public.pagamento_em_aberto(a1), 'renova');
  update public.configuracoes set valor = '"producao"' where chave = 'pagamentos_ambiente';
  perform pg_temp.igual('sandbox não prende em produção', public.pagamento_em_aberto(a1), null::text);
  raise notice 'ok  sandbox: reserva contra clique duplo, retomada, reaproveitamento, troca, aviso antes do registro, ambiente';
end $$;

-- ------------------------------------------------------------ 6) produção: ativação, idempotência e período
do $$ declare a2 uuid := '00000000-0000-0000-0000-0000000016a2'; j jsonb; h date := public.dia_cota(); a public.assinaturas; pf timestamptz; n int; begin
  perform pg_temp.falha($q$select public.pagamento_iniciar('00000000-0000-0000-0000-0000000016a4', 'premium', 'mensal')$q$, 'P0001', 'e-mail');
  j := public.pagamento_iniciar(a2, 'premium', 'mensal');
  -- aviso sem externalReference e antes do registrar: fica guardado e é aplicado depois
  perform pg_temp.igual('sem pedido', pg_temp.pg('ev_1', 'PAYMENT_CREATED', 'pay_1', 'sub_1', 30, h), 'sem_pedido');
  perform public.pagamento_registrar((j->>'pedido_id')::uuid, 'cus_2', 'sub_1', 'https://www.asaas.com/i/pay_1');
  perform pg_temp.igual('reprocessado', (select resultado from public.eventos_pagamento where evento_id = 'ev_1'), 'registrado');
  perform pg_temp.igual('cobrança gravada', (select status from public.pagamentos where pagamento_ref = 'pay_1'), 'pendente');

  perform pg_temp.igual('valor menor', pg_temp.pg('ev_2', 'PAYMENT_CONFIRMED', 'pay_x', 'sub_1', 29.99, h), 'valor_divergente');
  if (pg_temp.ass('a2')).id is not null then raise exception 'FALHA: valor divergente ativou'; end if;

  insert into public.assinaturas (user_id, plano_id, origem) values (a2, 'premium_ia', 'cortesia');   -- vigente anterior
  perform pg_temp.igual('confirmado', pg_temp.pg('ev_3', 'PAYMENT_CONFIRMED', 'pay_1', 'sub_1', 30, h), 'ativada');
  a := pg_temp.ass('a2'); pf := public.pagamento_fim_periodo(h, 'mensal', h);
  perform pg_temp.igual('periodo_fim', a.periodo_fim, pf);
  perform pg_temp.igual('carência', a.fim, pf + interval '3 days');
  perform pg_temp.igual('uma vigente', (select count(*)::int from public.assinaturas where user_id = a2 and status in ('ativa','em_teste')), 1);
  perform pg_temp.igual('mesmo evento', pg_temp.pg('ev_3', 'PAYMENT_CONFIRMED', 'pay_1', 'sub_1', 30, h), 'duplicado');
  perform pg_temp.igual('recebido depois', pg_temp.pg('ev_4', 'PAYMENT_RECEIVED', 'pay_1', 'sub_1', 30, h), 'ja_pago');
  perform pg_temp.igual('não somou', (pg_temp.ass('a2')).periodo_fim, pf);
  perform pg_temp.igual('vencida atrasada', pg_temp.pg('ev_5', 'PAYMENT_OVERDUE', 'pay_1', 'sub_1', 30, h), 'ignorado_ordem');
  perform pg_temp.igual('desconhecido', pg_temp.pg('ev_6', 'PAYMENT_BANK_SLIP_VIEWED', 'pay_1', 'sub_1', 30, h), 'ignorado');
  perform pg_temp.igual('inválido', public.pagamento_webhook('{"id":"ev_7"}', 'producao')->>'resultado', 'invalido');
  perform pg_temp.igual('auditoria', (select count(*)::int from public.logs_auditoria where acao = 'assinatura_ativada' and alvo = 'assinaturas:' || (pg_temp.ass('a2')).id), 1);

  -- não guarda dados pessoais
  if exists (select 1 from public.eventos_pagamento where resumo::text ~* 'cus_|fulano|customer|description|http') then raise exception 'FALHA: evento guardou dado a mais'; end if;

  -- já tem assinatura que renova
  perform pg_temp.falha(format('select public.pagamento_iniciar(%L, ''premium_ia'', ''mensal'')', a2), 'P0001', 'Cancele a atual');

  -- renovação paga adiantado; depois chega aviso do período velho: não encurta
  perform pg_temp.igual('renova', pg_temp.pg('ev_8', 'PAYMENT_RECEIVED', 'pay_2', 'sub_1', 30, (h + interval '1 month')::date), 'renovada');
  pf := (pg_temp.ass('a2')).periodo_fim;
  perform pg_temp.igual('mês velho', pg_temp.pg('ev_9', 'PAYMENT_RECEIVED', 'pay_0', 'sub_1', 30, (h - interval '1 month')::date), 'renovada');
  perform pg_temp.igual('não encurtou', (pg_temp.ass('a2')).periodo_fim, pf);
  -- estorno do período futuro volta ao atual; estorno do atual encerra já
  perform pg_temp.igual('estorno futuro', pg_temp.pg('ev_10', 'PAYMENT_REFUNDED', 'pay_2', 'sub_1', 30, (h + interval '1 month')::date), 'periodo_reduzido');
  perform pg_temp.igual('voltou', (pg_temp.ass('a2')).periodo_fim, public.pagamento_fim_periodo(h, 'mensal', h));
  perform pg_temp.igual('estorno do mês velho', pg_temp.pg('ev_10b', 'PAYMENT_REFUNDED', 'pay_0', 'sub_1', 30, (h - interval '1 month')::date), 'registrado');
  perform pg_temp.igual('parcial', pg_temp.pg('ev_10c', 'PAYMENT_PARTIALLY_REFUNDED', 'pay_1', 'sub_1', 30, h), 'registrado');
  perform pg_temp.igual('contestação', pg_temp.pg('ev_11', 'PAYMENT_CHARGEBACK_REQUESTED', 'pay_1', 'sub_1', 30, h), 'encerrada');
  perform pg_temp.igual('sem acesso', public.plano_vigente(a2)->>'plano', 'gratis');
  perform pg_temp.igual('confirmado atrasado', pg_temp.pg('ev_12', 'PAYMENT_CONFIRMED', 'pay_1', 'sub_1', 30, h), 'ignorado_final');
  perform pg_temp.igual('segue sem acesso', public.plano_vigente(a2)->>'plano', 'gratis');
  perform pg_temp.igual('mas ainda renova no Asaas', public.pagamento_em_aberto(a2), 'renova');
  raise notice 'ok  produção: ativa uma vez, não soma, não encurta, valor conferido, estorno e contestação encerram, final não volta';
end $$;

-- estado visto pela pessoa e pelo admin; recusas com assinatura renovando
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000016a2';
do $$ declare j jsonb := public.minha_assinatura(); begin
  if j->>'situacao' <> 'suspensa' or not (j->>'renova')::boolean or (j->>'pode_assinar')::boolean then raise exception 'FALHA: suspensa %', j; end if;
  perform pg_temp.falha($q$select public.excluir_minha_conta('EXCLUIR')$q$, 'P0001', 'Cancele a assinatura');
  perform pg_temp.falha('select public.admin_pagamentos()', '42501');
  perform pg_temp.falha('select * from public.eventos_pagamento', '42501');
  if (select count(*) from public.pedidos_assinatura) <> 1 or (select count(*) from public.pagamentos) <> 4 then raise exception 'FALHA: leitura dos próprios pedidos/pagamentos'; end if;
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000016a3';
do $$ declare j jsonb := public.minha_assinatura(); begin
  if (select count(*) from public.pedidos_assinatura) + (select count(*) from public.pagamentos) <> 0 then raise exception 'FALHA: viu pedidos de outra conta'; end if;
  if j->>'situacao' <> 'nenhuma' or not (j->>'pode_assinar')::boolean or j->'pendente' <> 'null' then raise exception 'FALHA: conta sem assinatura %', j; end if;
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000016a1';
do $$ declare j jsonb; begin
  perform pg_temp.falha($q$select public.admin_conceder_plano('00000000-0000-0000-0000-0000000016a2', 'premium')$q$, 'P0001', 'ainda renova');
  j := public.admin_pagamentos(5);
  if jsonb_array_length(j->'eventos') <> 5 or j->'eventos'->0->>'resultado' <> 'ignorado_final' or j->>'ambiente' <> 'producao'
     or (j->>'assinaturas_renovando')::int <> 1 or j::text ~ '@x' then raise exception 'FALHA: admin_pagamentos %', j; end if;
  raise notice 'ok  RLS, minha_assinatura, excluir_minha_conta, admin_conceder_plano e admin_pagamentos';
end $$;
reset role;

-- ------------------------------------------------------------ 7) inadimplência e cancelamento
do $$ declare a2 uuid := '00000000-0000-0000-0000-0000000016a2'; h date := public.dia_cota(); a public.assinaturas; j jsonb; k jsonb; begin
  -- paga de novo depois da contestação: reabre
  perform pg_temp.igual('reabre', pg_temp.pg('ev_20', 'PAYMENT_RECEIVED', 'pay_3', 'sub_1', 30, h), 'ativada');
  perform pg_temp.igual('vencida', pg_temp.pg('ev_21', 'PAYMENT_OVERDUE', 'pay_4', 'sub_1', 30, (h + interval '1 month')::date), 'registrado');
  a := pg_temp.ass('a2');
  if a.inadimplente_desde is null or a.status <> 'ativa' or a.fim <= now() then raise exception 'FALHA: inadimplente mantém acesso até o fim %', a; end if;
  perform set_config('request.jwt.claim.sub', a2::text, true);
  j := public.minha_assinatura();
  if j->>'situacao' <> 'inadimplente' or j->>'link_regularizar' <> 'https://www.asaas.com/i/pay_4' then raise exception 'FALHA: minha_assinatura inadimplente %', j; end if;
  perform pg_temp.igual('pagou a vencida', pg_temp.pg('ev_22', 'PAYMENT_RECEIVED', 'pay_4', 'sub_1', 30, (h + interval '1 month')::date), 'renovada');
  if (pg_temp.ass('a2')).inadimplente_desde is not null then raise exception 'FALHA: inadimplência não limpou'; end if;

  -- cancela: sem carência, acesso até periodo_fim
  j := public.pagamento_cancelar_info(a2);
  if jsonb_array_length(j->'itens') <> 1 or j->'itens'->0->>'assinatura_ref' <> 'sub_1' then raise exception 'FALHA: cancelar_info %', j; end if;
  perform pg_temp.igual('aviso', pg_temp.sub('ev_23', 'SUBSCRIPTION_DELETED', 'sub_1'), 'cancelada');
  perform pg_temp.igual('função depois do aviso', public.pagamento_cancelada((j->'itens'->0->>'pedido_id')::uuid), 'ja_cancelada');
  a := pg_temp.ass('a2');
  if a.status <> 'ativa' or a.cancelada_em is null or a.fim <> a.periodo_fim then raise exception 'FALHA: cancelada %', a; end if;
  -- aviso repetido/velho não faz renovar
  perform pg_temp.igual('velho', pg_temp.pg('ev_24', 'PAYMENT_CONFIRMED', 'pay_4', 'sub_1', 30, (h + interval '1 month')::date), 'ja_pago');
  perform pg_temp.igual('nada em aberto', public.pagamento_em_aberto(a2), null::text);
  j := public.minha_assinatura();
  if j->>'situacao' <> 'cancelada' or (j->>'renova')::boolean or not (j->>'pode_assinar')::boolean then raise exception 'FALHA: minha_assinatura cancelada %', j; end if;

  -- assina de novo: a 1ª cobrança é no fim do período já pago
  j := public.pagamento_iniciar(a2, 'premium_ia', 'mensal');
  perform pg_temp.igual('1ª cobrança', (j->>'primeira_cobranca')::date, (a.periodo_fim at time zone 'America/Sao_Paulo')::date);
  perform public.pagamento_registrar((j->>'pedido_id')::uuid, null, 'sub_9', 'https://www.asaas.com/i/9');
  -- conta com pedido pendente no Asaas não pode ser excluída
  perform pg_temp.falha($q$select public.excluir_minha_conta('EXCLUIR')$q$, 'P0001', 'Cancele a assinatura');
  -- pagou uma cobrança já em trânsito da assinatura cancelada: o período conta, mas não volta a renovar
  perform pg_temp.igual('pago de verdade', pg_temp.pg('ev_25', 'PAYMENT_RECEIVED', 'pay_5', 'sub_1', 30, (h + interval '2 months')::date), 'renovada');
  a := pg_temp.ass('a2');
  if a.cancelada_em is null or a.fim <> a.periodo_fim then raise exception 'FALHA: cancelada voltou a renovar %', a; end if;
  -- pedido nunca pago cancelado; pagamento que chega depois ainda conta
  perform pg_temp.igual('pendente apagada', pg_temp.sub('ev_26', 'SUBSCRIPTION_INACTIVATED', 'sub_9'), 'pedido_cancelado');
  perform pg_temp.igual('pago depois de apagada', pg_temp.pg('ev_27', 'PAYMENT_RECEIVED', 'pay_9', 'sub_9', 50, (h + interval '3 months')::date), 'ativada');
  a := pg_temp.ass('a2');
  if a.plano_id <> 'premium_ia' or a.cancelada_em is null then raise exception 'FALHA: troca %', a; end if;
  perform pg_temp.igual('uma vigente', (select count(*)::int from public.assinaturas where user_id = a2 and status in ('ativa','em_teste')), 1);
  -- a assinatura antiga não derruba a nova, que vai mais longe
  perform pg_temp.igual('antiga', pg_temp.pg('ev_28', 'PAYMENT_RECEIVED', 'pay_6', 'sub_1', 30, (h - interval '1 day')::date), 'pago_sem_troca');
  perform pg_temp.igual('ficou a nova', (pg_temp.ass('a2')).plano_id, 'premium_ia');

  k := public.exportar_meus_dados();
  if jsonb_array_length(k->'pedidos_assinatura') <> 2 or jsonb_array_length(k->'pagamentos') < 6 or k->'pedidos_assinatura'->0 ? 'reservado_ate' then
    raise exception 'FALHA: exportação %', k->'pedidos_assinatura'; end if;
  k := public.excluir_minha_conta('EXCLUIR');
  if exists (select 1 from public.pedidos_assinatura where user_id = a2) or exists (select 1 from public.pagamentos where user_id = a2) then raise exception 'FALHA: sobrou dado'; end if;
  perform pg_temp.igual('aviso de conta excluída', pg_temp.pg('ev_30', 'PAYMENT_OVERDUE', 'pay_9', 'sub_9', 50, h), 'sem_pedido');
  raise notice 'ok  inadimplência, cancelamento, nova assinatura no fim do período, exportação e exclusão';
end $$;

-- ------------------------------------------------------------ 8) estorno antes do pagamento, vencida há muito, datas
do $$ declare a3 uuid := '00000000-0000-0000-0000-0000000016a3'; h date := public.dia_cota(); j jsonb; begin
  j := public.pagamento_iniciar(a3, 'premium', 'mensal');
  perform public.pagamento_registrar((j->>'pedido_id')::uuid, 'cus_3', 'sub_3', 'https://www.asaas.com/i/3');
  perform pg_temp.igual('estorno chega antes', pg_temp.pg('ev_40', 'PAYMENT_REFUNDED', 'pay_30', 'sub_3', 30, h), 'registrado');
  perform pg_temp.igual('confirmado depois', pg_temp.pg('ev_41', 'PAYMENT_CONFIRMED', 'pay_30', 'sub_3', 30, h), 'ignorado_final');
  if (pg_temp.ass('a3')).id is not null then raise exception 'FALHA: ativou pagamento estornado'; end if;
  perform pg_temp.igual('pago com período já encerrado', pg_temp.pg('ev_42', 'PAYMENT_RECEIVED', 'pay_31', 'sub_3', 30, (h - interval '3 months')::date), 'pago_periodo_encerrado');
  perform pg_temp.igual('data impossível e valor texto', public.pagamento_webhook(
    '{"id":"ev_43","event":"PAYMENT_CREATED","payment":{"id":"pay_32","subscription":"sub_3","value":"30","dueDate":"2026-02-31","invoiceUrl":"javascript:alert(1)"}}', 'producao')->>'resultado', 'registrado');
  if (select link from public.pagamentos where pagamento_ref = 'pay_32') is not null then raise exception 'FALHA: link inseguro gravado'; end if;

  update public.pedidos_assinatura set status = 'cancelado', cancelada_em = now() where user_id = a3;
  j := public.pagamento_iniciar(a3, 'premium', 'mensal');
  perform public.pagamento_registrar((j->>'pedido_id')::uuid, null, 'sub_4', 'https://www.asaas.com/i/4');
  update public.pedidos_assinatura set primeira_cobranca = h - 4 where assinatura_ref = 'sub_4';
  perform pg_temp.igual('pendente vencida refaz', public.pagamento_iniciar(a3, 'premium', 'mensal')->>'acao', 'limpar');

  perform pg_temp.igual('31/01', public.pagamento_fim_periodo('2027-01-31', 'mensal', '2027-01-31'), pg_temp.sp('2027-02-28'));
  perform pg_temp.igual('28/02 com âncora 31', public.pagamento_fim_periodo('2027-02-28', 'mensal', '2027-01-31'), pg_temp.sp('2027-03-31'));
  perform pg_temp.igual('28/02 sem âncora', public.pagamento_fim_periodo('2027-02-28', 'mensal', '2027-01-28'), pg_temp.sp('2027-03-28'));
  perform pg_temp.igual('anual bissexto', public.pagamento_fim_periodo('2028-02-29', 'anual', '2028-02-29'), pg_temp.sp('2029-02-28'));
  raise notice 'ok  estorno antes do pagamento, período encerrado, dados estranhos, pendente vencida e fim de mês';
end $$;
rollback;
