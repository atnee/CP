-- =====================================================================
-- Sprint 7 · Migração 0021 — reconciliação diária com o Asaas (somente aditiva)
-- Rodar DEPOIS da 0016. Pode rodar de novo sem perder dados.
--
-- NÃO LIGA NADA: não mexe em checkout_ativo, pagamentos_ambiente nem
-- cobranca_ativa, não cria agendamento e não depende de pg_cron/pg_net.
-- O agendamento é manual: supabase/functions/asaas-reconciliar/README.md.
--
-- Se um aviso (webhook) se perder, a Edge Function asaas-reconciliar lê a
-- assinatura e as cobranças no Asaas e o banco corrige o que está diferente,
-- pelas MESMAS regras do aviso (pagamento_registrar e pagamento_aplicar, 0016).
--
--  * Origem rastreável: nada é gravado em eventos_pagamento como se fosse aviso.
--    Execuções ficam em reconciliacoes e cada correção/problema em reconciliacao_itens.
--  * Só se mexe no que está diferente: conferir de novo não gera auditoria.
--  * O que mudou por aviso depois do início da execução não é tocado.
--  * Cancelar aqui só com deleted=true no Asaas ou com "não encontrada" (404) em
--    duas execuções, com 20 h ou mais entre elas, e SEM o freio: se nenhuma outra
--    assinatura foi achada, ou se mais de 1/4 deu 404 (chave ou conta trocada),
--    nada é cancelado e a contagem das duas execuções recomeça.
--
-- RPCs do servidor (só service_role): reconciliacao_iniciar, reconciliacao_aplicar,
-- reconciliacao_encerrar. RPC do painel (admin): admin_reconciliacao.
-- Travas: assinatura e depois conta, como na 0016.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) Tabelas (sem política: o navegador só vê o resumo por RPC)
-- ---------------------------------------------------------------------
create table if not exists public.reconciliacoes (
  id           bigint generated always as identity primary key,
  ambiente     text not null check (ambiente in ('sandbox','producao')),
  origem       text not null check (origem in ('cron','admin')),
  disparada_por uuid references auth.users(id) on delete set null,
  status       text not null default 'rodando' check (status in ('rodando','concluida','parcial','falhou','expirada')),
  motivo       text check (motivo is null or char_length(motivo) <= 60),
  inicio       timestamptz not null default now(),
  expira_em    timestamptz not null,   -- a trava se solta sozinha se a função morrer
  fim          timestamptz,
  verificados  int not null default 0,
  achadas      int not null default 0,   -- assinaturas que o Asaas confirmou (provam que a chave é da conta certa)
  corrigidos   int not null default 0,   -- pedidos com ao menos uma correção
  erros        int not null default 0,
  atencao      int not null default 0,
  restantes    int not null default 0,
  freio        boolean not null default false
);
create unique index if not exists reconciliacoes_uma_rodando on public.reconciliacoes (ambiente) where status = 'rodando';
alter table public.reconciliacoes enable row level security;
revoke all on public.reconciliacoes from public, anon, authenticated;
revoke all on sequence public.reconciliacoes_id_seq from public, anon, authenticated;

create table if not exists public.reconciliacao_itens (
  id          bigint generated always as identity primary key,
  execucao_id bigint not null references public.reconciliacoes(id) on delete cascade,
  pedido_id   uuid not null references public.pedidos_assinatura(id) on delete cascade,
  classe      text not null check (classe in ('correcao','atencao','erro')),
  codigo      text not null check (char_length(codigo) between 1 and 60),
  atencao     boolean not null default false,
  assinatura  text,
  pagamento   text,
  de          text,
  para        text,
  criado_em   timestamptz not null default now()
);
create index if not exists reconciliacao_itens_pedido_idx on public.reconciliacao_itens (pedido_id, criado_em desc);
create index if not exists reconciliacao_itens_execucao_idx on public.reconciliacao_itens (execucao_id);
alter table public.reconciliacao_itens enable row level security;
revoke all on public.reconciliacao_itens from public, anon, authenticated;
revoke all on sequence public.reconciliacao_itens_id_seq from public, anon, authenticated;

-- rodízio: fica fora de pedidos_assinatura porque a pessoa lê e exporta aquela tabela
create table if not exists public.reconciliacao_pedidos (
  pedido_id         uuid primary key references public.pedidos_assinatura(id) on delete cascade,
  tentado_em        timestamptz not null,   -- última tentativa, mesmo com erro
  conferido_em      timestamptz,            -- última leitura completa
  nao_encontrada_em timestamptz             -- 1º 404 da série atual
);
alter table public.reconciliacao_pedidos enable row level security;
revoke all on public.reconciliacao_pedidos from public, anon, authenticated;

create index if not exists eventos_pagamento_presos_idx on public.eventos_pagamento (id)
  where resultado in ('sem_pedido', 'ambiente_divergente');

-- ---------------------------------------------------------------------
-- 2) Auxiliares internas
-- ---------------------------------------------------------------------
-- avisos presos que pertencem a este pedido
create or replace function public.reconciliacao_presos(p_pedido uuid, p_ref text)
returns setof public.eventos_pagamento language sql stable security definer set search_path = '' as $$
  select e.* from public.eventos_pagamento e
   where e.resultado in ('sem_pedido', 'ambiente_divergente')
     and (e.resumo->>'assinatura' = p_ref
          or ((p_ref is null or e.resumo->>'assinatura' is null)
              and (e.resumo->>'pedido' = p_pedido::text
                   or exists (select 1 from public.pagamentos g where g.pedido_id = p_pedido and g.pagamento_ref = e.resumo->>'pagamento'))))
$$;

-- pedidos que ainda interessam no ambiente, com a posição no rodízio
create or replace function public.reconciliacao_fila(p_ambiente text)
returns table (pedido_id uuid, assinatura_ref text, preso boolean, tentado_em timestamptz)
language sql stable security definer set search_path = '' as $$
  select f.id, f.assinatura_ref, f.preso_em > coalesce(f.tentado_em, '-infinity'), f.tentado_em
    from (select p.*, r.tentado_em,
                 (select max(e.recebido_em) from public.reconciliacao_presos(p.id, p.assinatura_ref) e) as preso_em
            from public.pedidos_assinatura p
            left join public.reconciliacao_pedidos r on r.pedido_id = p.id
           where p.ambiente = p_ambiente and p.provedor = 'asaas') f
   where case when f.assinatura_ref is null
              -- a função parou no meio: só depois de vencida a reserva, e por 30 dias
              then f.status = 'pendente' and coalesce(f.reservado_ate, '-infinity') < now() and f.criado_em > now() - interval '30 days'
              else f.cancelada_em is null or f.cancelada_em > now() - interval '60 days' or f.preso_em is not null
                   or exists (select 1 from public.assinaturas a where a.pedido_id = f.id and a.periodo_fim > now())
         end
$$;

create or replace function public.reconciliacao_anotar(p_exec bigint, p_pedido uuid, p_classe text, p_codigo text, p_atencao boolean,
  p_ref text default null, p_pag text default null, p_de text default null, p_para text default null)
returns void language sql security definer set search_path = '' as $$
  insert into public.reconciliacao_itens (execucao_id, pedido_id, classe, codigo, atencao, assinatura, pagamento, de, para)
  values (p_exec, p_pedido, p_classe, left(p_codigo, 60), p_atencao, p_ref, p_pag, p_de, p_para)
$$;
revoke all on function public.reconciliacao_presos(uuid, text) from public, anon, authenticated;
revoke all on function public.reconciliacao_fila(text) from public, anon, authenticated;
revoke all on function public.reconciliacao_anotar(bigint, uuid, text, text, boolean, text, text, text, text) from public, anon, authenticated;

-- Compara as cobranças lidas no Asaas com as locais e aplica só as diferentes.
-- Quem chama já travou a assinatura e a conta. Devolve quantas corrigiu.
create or replace function public.reconciliacao_cobrancas(p_exec public.reconciliacoes, p_ped public.pedidos_assinatura, p_cobrancas jsonb)
returns int language plpgsql security definer set search_path = '' as $$
declare
  c record; g public.pagamentos%rowtype;
  v_esp text; v_tipo text; v_res text; v_depois text; v_link text; v_n int := 0;
begin
  for c in
    select x.*, x.st in ('CONFIRMED', 'RECEIVED', 'RECEIVED_IN_CASH') and not x.removida as paga
      from (select public.pagamento_texto(j->'id') as ref, public.pagamento_texto(j->'status', 40) as st,
                   coalesce(j->'deleted' = 'true'::jsonb, false) as removida, coalesce(j->'ausente' = 'true'::jsonb, false) as ausente,
                   case when jsonb_typeof(j->'value') = 'number' and abs((j->>'value')::numeric) < 1000000000
                        then round((j->>'value')::numeric * 100)::bigint end as valor,
                   public.pagamento_data(j->'dueDate') as venc,
                   coalesce(public.pagamento_data(j->'paymentDate'), public.pagamento_data(j->'clientPaymentDate')) as pago_em,
                   public.pagamento_texto(j->'invoiceUrl', 500) as link
              from jsonb_array_elements(p_cobrancas) j) x
     order by paga desc, x.venc desc nulls last   -- pagas primeiro, da mais nova para a mais velha
  loop
    if c.ref is null then raise exception 'Cobrança sem identificação.' using errcode = '22023'; end if;
    select * into g from public.pagamentos where provedor = 'asaas' and pagamento_ref = c.ref;
    -- um aviso mexeu nela depois que a leitura começou: o aviso é mais novo
    if g.id is not null and g.atualizado_em > p_exec.inicio and g.atualizado_em <> now() then continue; end if;
    if c.ausente then
      perform public.reconciliacao_anotar(p_exec.id, p_ped.id, 'atencao', 'cobranca_nao_encontrada', true, p_ped.assinatura_ref, c.ref, g.status);
      continue;
    end if;
    v_esp := case
      when c.removida then 'removido'
      when c.paga then case when coalesce(c.valor, 0) < p_ped.valor_centavos then 'divergente' else 'pago' end
      when c.st in ('PENDING', 'AWAITING_RISK_ANALYSIS') then 'pendente'
      when c.st in ('OVERDUE', 'DUNNING_REQUESTED') then 'vencido'
      when c.st = 'REFUNDED' then 'estornado'
      when c.st in ('CHARGEBACK_REQUESTED', 'CHARGEBACK_DISPUTE', 'AWAITING_CHARGEBACK_REVERSAL') then 'contestado'
    end;
    if v_esp is null then
      -- estorno pedido ou em andamento não muda nada, como no aviso; o resto é para uma pessoa olhar
      if c.st is null or c.st not in ('REFUND_REQUESTED', 'REFUND_IN_PROGRESS') then
        perform public.reconciliacao_anotar(p_exec.id, p_ped.id, 'atencao', 'status_sem_regra', true, p_ped.assinatura_ref, c.ref, g.status, c.st);
      end if;
      continue;
    end if;
    v_link := case when c.link ~ '^https://([a-z0-9-]+\.)*asaas\.com/' then c.link end;
    if g.id is null and v_esp = 'removido' then continue; end if;   -- nunca soubemos dela e já não vale
    if g.pedido_id = p_ped.id and (g.status = v_esp or g.status = 'estornado' and v_esp = 'contestado')
       and (v_esp not in ('pendente', 'vencido')
            or (g.vencimento is not distinct from coalesce(c.venc, g.vencimento)
                and g.valor_centavos is not distinct from coalesce(c.valor, g.valor_centavos)
                and (g.link is not null or v_link is null))) then
      if v_esp = 'divergente' then   -- já registrado, mas continua sem solução
        perform public.reconciliacao_anotar(p_exec.id, p_ped.id, 'atencao', 'valor_divergente', true, p_ped.assinatura_ref, c.ref);
      end if;
      continue;
    end if;

    v_tipo := case v_esp
      when 'pago' then 'PAYMENT_RECEIVED' when 'divergente' then 'PAYMENT_RECEIVED' when 'vencido' then 'PAYMENT_OVERDUE'
      when 'estornado' then 'PAYMENT_REFUNDED' when 'contestado' then 'PAYMENT_CHARGEBACK_REQUESTED' when 'removido' then 'PAYMENT_DELETED'
      -- é o estado atual no Asaas, não um aviso atrasado: pode voltar de removida/vencida
      else case when g.status in ('removido', 'vencido') then 'PAYMENT_RESTORED' else 'PAYMENT_UPDATED' end end;
    if v_esp = 'vencido' and g.status = 'removido' then
      perform public.pagamento_aplicar('PAYMENT_RESTORED', jsonb_build_object('pagamento', c.ref, 'assinatura', p_ped.assinatura_ref, 'vencimento', c.venc), p_ped.ambiente);
    end if;
    v_res := public.pagamento_aplicar(v_tipo, jsonb_strip_nulls(jsonb_build_object('pagamento', c.ref, 'assinatura', p_ped.assinatura_ref,
      'pedido', p_ped.id, 'status', c.st, 'valor_centavos', c.valor, 'vencimento', c.venc, 'pago_em', c.pago_em)), p_ped.ambiente, v_link);
    select status into v_depois from public.pagamentos where provedor = 'asaas' and pagamento_ref = c.ref and pedido_id = p_ped.id;
    if v_depois = v_esp then
      v_n := v_n + 1;
      perform public.reconciliacao_anotar(p_exec.id, p_ped.id, 'correcao', v_res,
        v_res in ('valor_divergente', 'pago_periodo_encerrado', 'pago_sem_troca'), p_ped.assinatura_ref, c.ref, g.status, v_esp);
    else   -- a regra não deixa mudar (ex.: estornada aqui e recebida lá)
      perform public.reconciliacao_anotar(p_exec.id, p_ped.id, 'atencao', v_res, true, p_ped.assinatura_ref, c.ref, g.status, v_esp);
    end if;
  end loop;
  return v_n;
end $$;
revoke all on function public.reconciliacao_cobrancas(public.reconciliacoes, public.pedidos_assinatura, jsonb) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 3) RPCs da Edge Function (só service_role)
-- ---------------------------------------------------------------------
-- Abre uma execução e devolve o lote (menos recentemente verificado primeiro).
-- p_user = quem clicou no painel (origem admin); o papel é conferido aqui.
--   {"acao":"em_andamento"} ou
--   {"acao":"rodar","execucao":1,"restantes":0,"itens":[{"pedido_id","assinatura_ref"|null,"abertas":["pay_..."]}]}
create or replace function public.reconciliacao_iniciar(p_ambiente text, p_origem text, p_user uuid default null, p_limite int default 200)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id bigint; v_itens jsonb; v_total int;
  v_lim int := least(greatest(coalesce(p_limite, 200), 1), 500);
begin
  if p_origem is null or p_origem not in ('cron', 'admin') or (p_origem = 'admin') <> (p_user is not null) then
    raise exception 'Origem inválida.' using errcode = '22023';
  end if;
  if p_origem = 'admin' and not exists (select 1 from public.perfis where user_id = p_user and papel = 'admin') then
    raise exception 'Só administradores.' using errcode = '42501';
  end if;
  if p_ambiente is distinct from public.pagamentos_ambiente() then
    raise exception 'O ambiente da função não é o mesmo configurado no banco. Nada foi conferido.' using errcode = 'P0001';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('reconciliacao:' || p_ambiente));
  update public.reconciliacoes set status = 'expirada', fim = now(), motivo = 'sem_resposta'
   where ambiente = p_ambiente and status = 'rodando' and expira_em <= now();
  if exists (select 1 from public.reconciliacoes where ambiente = p_ambiente and status = 'rodando') then
    return jsonb_build_object('acao', 'em_andamento');
  end if;
  insert into public.reconciliacoes (ambiente, origem, disparada_por, expira_em)
  values (p_ambiente, p_origem, p_user, now() + interval '5 minutes') returning id into v_id;
  select count(*) into v_total from public.reconciliacao_fila(p_ambiente);
  select coalesce(jsonb_agg(jsonb_build_object('pedido_id', f.pedido_id, 'assinatura_ref', f.assinatura_ref,
           'abertas', coalesce((select jsonb_agg(g.pagamento_ref order by g.id) from public.pagamentos g
                                 where g.pedido_id = f.pedido_id and g.status in ('pendente', 'vencido')), '[]'::jsonb)) order by f.ordem), '[]'::jsonb)
    into v_itens
    from (select x.*, row_number() over (order by x.preso desc nulls last, x.tentado_em nulls first, x.pedido_id) as ordem
            from public.reconciliacao_fila(p_ambiente) x) f
   where f.ordem <= v_lim;
  update public.reconciliacoes set restantes = v_total where id = v_id;
  if p_origem = 'admin' then
    perform public.registrar_auditoria('reconciliacao_iniciada', 'reconciliacoes:' || v_id, jsonb_build_object('ambiente', p_ambiente), p_user);
  end if;
  return jsonb_build_object('acao', 'rodar', 'execucao', v_id, 'restantes', v_total - jsonb_array_length(v_itens), 'itens', v_itens);
end $$;

-- Registra o que o Asaas respondeu sobre UM pedido e corrige o que for preciso.
-- p_situacao: lida | sem_assinatura (busca completa, nada achado) | duplicada (mais de
--   uma viva para o mesmo pedido) | nao_encontrada (404) | erro (p_dados.codigo)
-- p_dados (lida): {"assinatura":{"id","status","deleted"},"cobrancas":[{"id","status","deleted",
--   "value","dueDate","paymentDate","clientPaymentDate","invoiceUrl"} ou {"id","ausente":true}]}
create or replace function public.reconciliacao_aplicar(p_execucao bigint, p_pedido uuid, p_situacao text, p_dados jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_ex   public.reconciliacoes%rowtype;
  v_ped  public.pedidos_assinatura%rowtype;
  v_user uuid;
  v_ref  text;
  v_st   text := public.pagamento_texto(p_dados->'assinatura'->'status', 40);
  v_del  boolean := coalesce(p_dados->'assinatura'->'deleted' = 'true'::jsonb, false);
  v_n    int := 0;
  v_res  text;
  v_at   boolean;
begin
  if p_situacao is null or p_situacao not in ('lida', 'sem_assinatura', 'duplicada', 'nao_encontrada', 'erro') then
    raise exception 'Situação inválida.' using errcode = '22023';
  end if;
  select * into v_ex from public.reconciliacoes where id = p_execucao;
  if v_ex.id is null or v_ex.status <> 'rodando' or v_ex.expira_em <= now() then
    raise exception 'Esta conferência já terminou.' using errcode = 'P0001';
  end if;
  select user_id, assinatura_ref into v_user, v_ref from public.pedidos_assinatura where id = p_pedido and ambiente = v_ex.ambiente;
  if not found then return jsonb_build_object('resultado', 'sem_pedido'); end if;   -- conta excluída no caminho

  if p_situacao = 'erro' then
    insert into public.reconciliacao_pedidos as r (pedido_id, tentado_em) values (p_pedido, now())
    on conflict (pedido_id) do update set tentado_em = now();
    perform public.reconciliacao_anotar(p_execucao, p_pedido, 'erro', coalesce(public.pagamento_texto(p_dados->'codigo', 60), 'erro'), false, v_ref);
    update public.reconciliacoes set erros = erros + 1, restantes = greatest(restantes - 1, 0) where id = p_execucao;
    return jsonb_build_object('resultado', 'erro');
  end if;

  if p_situacao = 'lida' then
    if jsonb_typeof(p_dados->'cobrancas') is distinct from 'array' or public.pagamento_texto(p_dados->'assinatura'->'id') is null
       or (v_ref is not null and v_ref <> public.pagamento_texto(p_dados->'assinatura'->'id')) then
      raise exception 'Dados da assinatura inválidos.' using errcode = '22023';
    end if;
    v_ref := public.pagamento_texto(p_dados->'assinatura'->'id');
  end if;
  perform public.pagamento_travar_ref(v_ref);
  perform public.pagamento_travar_conta(v_user);
  select * into v_ped from public.pedidos_assinatura where id = p_pedido for update;
  if not found then return jsonb_build_object('resultado', 'sem_pedido'); end if;

  if p_situacao = 'lida' then
    if v_ped.assinatura_ref is null then   -- a função parou antes de registrar
      if (public.pagamento_registrar(p_pedido, null, v_ref, null)->>'cancelar')::boolean then
        perform public.reconciliacao_anotar(p_execucao, p_pedido, 'atencao', 'assinatura_sem_dono', true, v_ref);
      else
        v_n := v_n + 1;
        perform public.reconciliacao_anotar(p_execucao, p_pedido, 'correcao', 'vinculada', false, v_ref);
      end if;
      select * into v_ped from public.pedidos_assinatura where id = p_pedido;
    end if;
    if v_ped.assinatura_ref = v_ref then
      v_n := v_n + public.reconciliacao_cobrancas(v_ex, v_ped, p_dados->'cobrancas');
      select * into v_ped from public.pedidos_assinatura where id = p_pedido;
      if v_del and v_ped.cancelada_em is null then
        v_res := public.pagamento_aplicar('SUBSCRIPTION_DELETED', jsonb_build_object('assinatura', v_ref, 'pedido', p_pedido), v_ped.ambiente);
        v_n := v_n + 1;
        perform public.reconciliacao_anotar(p_execucao, p_pedido, 'correcao', v_res, false, v_ref, null, 'renova', 'cancelada');
      elsif not v_del and v_st = 'ACTIVE' and v_ped.cancelada_em <= v_ex.inicio then
        -- a pessoa pode continuar sendo cobrada; a conferência nunca apaga nada no Asaas
        perform public.reconciliacao_anotar(p_execucao, p_pedido, 'atencao', 'cancelada_aqui_ativa_no_asaas', true, v_ref);
      elsif not v_del and v_st is distinct from 'ACTIVE' and v_ped.cancelada_em is null then
        perform public.reconciliacao_anotar(p_execucao, p_pedido, 'atencao', 'parada_no_asaas', true, v_ref, null, null, v_st);
      end if;
      select * into v_ped from public.pedidos_assinatura where id = p_pedido;
      -- pagou, o período ainda vale e não há acesso (outra assinatura na frente, por exemplo)
      if v_ped.cancelada_em is null
         and (v_ped.ambiente = 'producao' or exists (select 1 from public.perfis where user_id = v_user and papel = 'admin'))
         and exists (select 1 from public.pagamentos g where g.pedido_id = p_pedido and g.status = 'pago'
                      and public.pagamento_fim_periodo(g.vencimento, v_ped.ciclo, v_ped.primeira_cobranca) > now())
         and not exists (select 1 from public.assinaturas a where a.pedido_id = p_pedido and a.status in ('ativa', 'em_teste') and a.fim > now()) then
        perform public.reconciliacao_anotar(p_execucao, p_pedido, 'atencao', 'pago_sem_acesso', true, v_ref);
      end if;
      -- o estado atual já foi aplicado: os avisos presos deste pedido não têm mais o que fazer
      update public.eventos_pagamento set resultado = 'reconciliado', processado_em = now()
       where recebido_em <= v_ex.inicio and id in (select e.id from public.reconciliacao_presos(p_pedido, v_ref) e);
    end if;
  elsif p_situacao = 'duplicada' then
    perform public.reconciliacao_anotar(p_execucao, p_pedido, 'atencao', 'assinaturas_duplicadas', true);
  elsif p_situacao = 'nao_encontrada' and v_ped.cancelada_em is null then
    -- quem decide se cancela é reconciliacao_encerrar, depois de ver o lote todo
    perform public.reconciliacao_anotar(p_execucao, p_pedido, 'atencao', 'nao_encontrada', true, v_ref);
  end if;

  insert into public.reconciliacao_pedidos as r (pedido_id, tentado_em, conferido_em, nao_encontrada_em)
  values (p_pedido, now(), now(), case when p_situacao = 'nao_encontrada' and v_ped.cancelada_em is null then now() end)
  on conflict (pedido_id) do update set tentado_em = now(), conferido_em = now(),
    nao_encontrada_em = case when excluded.nao_encontrada_em is not null then coalesce(r.nao_encontrada_em, now()) end;
  if v_n > 0 then
    perform public.registrar_auditoria('pagamento_reconciliado', 'pedidos_assinatura:' || p_pedido,
      jsonb_build_object('execucao', p_execucao, 'origem', v_ex.origem, 'correcoes', v_n), v_ex.disparada_por);
  end if;
  v_at := exists (select 1 from public.reconciliacao_itens where execucao_id = p_execucao and pedido_id = p_pedido and atencao);
  update public.reconciliacoes
     set verificados = verificados + 1, restantes = greatest(restantes - 1, 0),
         achadas = achadas + (p_situacao = 'lida')::int, corrigidos = corrigidos + (v_n > 0)::int, atencao = atencao + v_at::int
   where id = p_execucao;
  return jsonb_build_object('resultado', case when v_n > 0 then 'corrigido' else 'ok' end, 'correcoes', v_n, 'atencao', v_at);
end $$;

-- Fecha a execução e decide os "não encontrada" (ver o freio no cabeçalho).
-- p_status: concluida | parcial (acabou o tempo) | falhou. Repetir a chamada só devolve o resumo.
create or replace function public.reconciliacao_encerrar(p_execucao bigint, p_status text, p_motivo text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_ex public.reconciliacoes%rowtype;
  v_n int; v_freio boolean := false; v_canc int := 0; v_res text;
  c record;
begin
  if p_status is null or p_status not in ('concluida', 'parcial', 'falhou') then
    raise exception 'Situação inválida.' using errcode = '22023';
  end if;
  select * into v_ex from public.reconciliacoes where id = p_execucao for update;
  if not found then raise exception 'Conferência não encontrada.' using errcode = 'P0002'; end if;
  if v_ex.status = 'rodando' then
    select count(*) into v_n from public.reconciliacao_itens where execucao_id = p_execucao and codigo = 'nao_encontrada';
    if v_n > 0 then
      v_freio := v_ex.achadas = 0 or (v_n > 1 and v_n * 4 > v_n + v_ex.achadas);
      if v_freio then   -- chave ou conta trocada? recomeça a contagem de duas execuções
        update public.reconciliacao_pedidos set nao_encontrada_em = null
         where pedido_id in (select pedido_id from public.reconciliacao_itens where execucao_id = p_execucao and codigo = 'nao_encontrada');
      elsif p_status <> 'falhou' then
        -- todas as assinaturas e depois todas as contas: mesma ordem de travas da 0016
        perform public.pagamento_travar_ref(x.assinatura) from (select assinatura from public.reconciliacao_itens
          where execucao_id = p_execucao and codigo = 'nao_encontrada' order by assinatura) x;
        perform public.pagamento_travar_conta(x.user_id) from (select distinct p.user_id from public.reconciliacao_itens i
          join public.pedidos_assinatura p on p.id = i.pedido_id
          where i.execucao_id = p_execucao and i.codigo = 'nao_encontrada' order by p.user_id) x;
        for c in
          select i.id, i.pedido_id, p.assinatura_ref, p.ambiente
            from public.reconciliacao_itens i
            join public.pedidos_assinatura p on p.id = i.pedido_id
            join public.reconciliacao_pedidos r on r.pedido_id = p.id
           where i.execucao_id = p_execucao and i.codigo = 'nao_encontrada' and p.cancelada_em is null
             and r.nao_encontrada_em <= now() - interval '20 hours'
        loop
          v_res := public.pagamento_aplicar('SUBSCRIPTION_DELETED', jsonb_build_object('assinatura', c.assinatura_ref, 'pedido', c.pedido_id), c.ambiente);
          update public.reconciliacao_itens set atencao = false where id = c.id;
          perform public.reconciliacao_anotar(p_execucao, c.pedido_id, 'correcao', v_res, false, c.assinatura_ref, null, 'nao_encontrada', 'cancelada');
          perform public.registrar_auditoria('pagamento_reconciliado', 'pedidos_assinatura:' || c.pedido_id,
            jsonb_build_object('execucao', p_execucao, 'origem', v_ex.origem, 'correcoes', 1, 'motivo', 'nao_encontrada'), v_ex.disparada_por);
          v_canc := v_canc + 1;
        end loop;
      end if;
    end if;
    update public.reconciliacoes
       set status = p_status, motivo = left(p_motivo, 60), fim = now(), freio = v_freio,
           corrigidos = corrigidos + v_canc, atencao = greatest(atencao - v_canc, 0)
     where id = p_execucao returning * into v_ex;
  end if;
  return jsonb_build_object('execucao', v_ex.id, 'status', v_ex.status, 'motivo', v_ex.motivo, 'verificados', v_ex.verificados,
    'corrigidos', v_ex.corrigidos, 'erros', v_ex.erros, 'atencao', v_ex.atencao, 'restantes', v_ex.restantes, 'freio', v_ex.freio);
end $$;

do $$
declare f text;
begin
  foreach f in array array['reconciliacao_iniciar(text, text, uuid, int)', 'reconciliacao_aplicar(bigint, uuid, text, jsonb)',
    'reconciliacao_encerrar(bigint, text, text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
    execute 'grant execute on function public.' || f || ' to service_role';
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- 4) admin_reconciliacao — última execução e pendências, sem dados pessoais
-- ---------------------------------------------------------------------
create or replace function public.admin_reconciliacao(p_limite int default 20)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_amb text := public.pagamentos_ambiente(); v_at jsonb; v_n int;
begin
  perform public.admin_exigir(array['admin']);
  -- vale o que a última leitura completa de cada pedido apontou; correção com ressalva fica 7 dias
  select count(*), coalesce(jsonb_agg(to_jsonb(x) - 'n' order by x.n) filter (where x.n <= least(greatest(coalesce(p_limite, 20), 1), 100)), '[]'::jsonb)
    into v_n, v_at
    from (select row_number() over (order by i.id desc) as n, i.criado_em, i.pedido_id, i.codigo, i.assinatura, i.pagamento, i.de, i.para
            from public.reconciliacao_itens i
            join public.pedidos_assinatura p on p.id = i.pedido_id and p.ambiente = v_amb
            join public.reconciliacao_pedidos r on r.pedido_id = i.pedido_id
           where i.atencao and (i.criado_em >= r.conferido_em or (i.classe = 'correcao' and i.criado_em > now() - interval '7 days'))) x;
  return jsonb_build_object(
    'ambiente', v_amb,
    'ultima', (select jsonb_build_object('id', e.id, 'origem', e.origem, 'inicio', e.inicio, 'fim', e.fim, 'motivo', e.motivo,
                 'status', case when e.status = 'rodando' and e.expira_em <= now() then 'expirada' else e.status end,
                 'verificados', e.verificados, 'corrigidos', e.corrigidos, 'erros', e.erros, 'atencao', e.atencao,
                 'restantes', e.restantes, 'freio', e.freio)
                 from public.reconciliacoes e where e.ambiente = v_amb order by e.id desc limit 1),
    'na_fila', (select count(*) from public.reconciliacao_fila(v_amb)),
    'atrasados', (select count(*) from public.reconciliacao_fila(v_amb) f
                    join public.pedidos_assinatura p on p.id = f.pedido_id
                    left join public.reconciliacao_pedidos r on r.pedido_id = f.pedido_id
                   where coalesce(r.conferido_em, p.criado_em) < now() - interval '48 hours'),
    'avisos_presos', (select count(*) from public.eventos_pagamento where resultado in ('sem_pedido', 'ambiente_divergente')),
    'pendencias_total', v_n, 'pendencias', v_at);
end $$;
revoke all on function public.admin_reconciliacao(int) from public, anon;
grant execute on function public.admin_reconciliacao(int) to authenticated;
