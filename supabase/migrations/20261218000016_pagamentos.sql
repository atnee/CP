-- =====================================================================
-- Sprint 6 · Migração 0016 — assinatura paga via Asaas (somente aditiva)
-- Rodar DEPOIS da 0009, 0010 e 0015. Pode rodar de novo sem perder dados.
--
-- NÃO LIGA NADA SOZINHA: checkout_ativo nasce false, pagamentos_ambiente nasce
-- "sandbox" (dinheiro fictício), cobranca_ativa não é tocada e os preços dos
-- planos continuam nulos (sem preço não dá para assinar).
--
-- O que faz:
--  1. configuracoes: checkout_ativo e pagamentos_ambiente (públicas; tipo
--     conferido em admin_definir_configuracao).
--  2. tabelas clientes_pagamento, pedidos_assinatura, pagamentos e
--     eventos_pagamento; assinaturas ganha ciclo, periodo_fim, cancelada_em,
--     pedido_id e inadimplente_desde.
--  3. RPCs só do servidor (service_role, chamadas pelas Edge Functions
--     asaas-checkout e asaas-webhook): pagamento_iniciar, pagamento_registrar,
--     pagamento_liberar, pagamento_cancelar_info, pagamento_cancelada e
--     pagamento_webhook.
--  4. RPC minha_assinatura() (quem está logado) e admin_pagamentos() (admin).
--  5. excluir_minha_conta, exportar_meus_dados, admin_conceder_plano e
--     admin_definir_configuracao: mesmas assinaturas, com as regras de pagamento.
--
-- Regras principais:
--  * O acesso só muda por aviso (webhook) conferido ou por administrador.
--  * O período é sempre RECALCULADO a partir dos pagamentos pagos (maior
--    vencimento + ciclo), nunca somado: aviso repetido ou fora de ordem não
--    dá tempo a mais nem a menos.
--  * CPF/CNPJ não passa por aqui: vai da Edge Function direto para o Asaas.
--    eventos_pagamento guarda só um resumo (ids, valor, datas), sem o corpo
--    recebido e sem dados pessoais.
--  * "Ainda renova" é medido no PEDIDO (pago e não cancelado), não no acesso:
--    um estorno tira o acesso, mas o Asaas continua cobrando até cancelar.
--
-- Travas: por assinatura do Asaas (pagamento_travar_ref) e depois por conta
-- (pagamento_travar_conta), sempre nessa ordem.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) Configurações
-- ---------------------------------------------------------------------
insert into public.configuracoes (chave, valor, publica, descricao) values
  ('checkout_ativo', 'false', true,
   'true = quem pode assinar vê a área de assinatura. Em sandbox, só administradores podem assinar.'),
  ('pagamentos_ambiente', '"sandbox"', true,
   'Ambiente do Asaas: "sandbox" (testes, dinheiro fictício) ou "producao" (cobrança real).')
on conflict (chave) do nothing;

create or replace function public.checkout_ativo() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select valor = 'true'::jsonb from public.configuracoes where chave = 'checkout_ativo'), false)
$$;
-- qualquer valor inesperado vale como sandbox (nunca cobra de verdade por engano)
create or replace function public.pagamentos_ambiente() returns text
language sql stable security definer set search_path = '' as $$
  select case when (select valor from public.configuracoes where chave = 'pagamentos_ambiente') = '"producao"'::jsonb
              then 'producao' else 'sandbox' end
$$;
revoke all on function public.checkout_ativo() from public, anon, authenticated;
revoke all on function public.pagamentos_ambiente() from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 2) Tabelas
-- ---------------------------------------------------------------------
create table if not exists public.clientes_pagamento (
  user_id     uuid not null references auth.users(id) on delete cascade,
  provedor    text not null default 'asaas' check (char_length(provedor) between 1 and 40),
  ambiente    text not null check (ambiente in ('sandbox','producao')),
  cliente_ref text not null check (char_length(cliente_ref) between 1 and 100),
  criado_em   timestamptz not null default now(),
  primary key (user_id, provedor, ambiente)
);
alter table public.clientes_pagamento enable row level security;   -- sem política: navegador não lê
revoke all on public.clientes_pagamento from public, anon, authenticated;

create table if not exists public.pedidos_assinatura (
  id                 uuid primary key default gen_random_uuid(),   -- externalReference no Asaas
  user_id            uuid not null references auth.users(id) on delete cascade,
  plano_id           text not null references public.planos(id) on update cascade,
  ciclo              text not null check (ciclo in ('mensal','anual')),
  valor_centavos     int not null check (valor_centavos > 0),
  provedor           text not null default 'asaas' check (char_length(provedor) between 1 and 40),
  ambiente           text not null check (ambiente in ('sandbox','producao')),
  status             text not null default 'pendente' check (status in ('pendente','pago','cancelado')),
  assinatura_ref     text unique check (assinatura_ref is null or char_length(assinatura_ref) between 1 and 100),
  link_pagamento     text check (link_pagamento is null or link_pagamento ~ '^https://([a-z0-9-]+\.)*asaas\.com/'),
  primeira_cobranca  date not null,
  reservado_ate      timestamptz,   -- uma Edge Function está criando a assinatura no Asaas agora
  cancelada_em       timestamptz,   -- não renova mais
  criado_em          timestamptz not null default now(),
  atualizado_em      timestamptz not null default now()
);
create unique index if not exists pedidos_um_pendente
  on public.pedidos_assinatura (user_id, ambiente) where status = 'pendente';
create index if not exists pedidos_assinatura_user_idx on public.pedidos_assinatura (user_id, criado_em desc);
alter table public.pedidos_assinatura enable row level security;
drop policy if exists "meus pedidos" on public.pedidos_assinatura;
create policy "meus pedidos" on public.pedidos_assinatura for select to authenticated
  using (user_id = (select auth.uid()));
revoke all on public.pedidos_assinatura from public, anon, authenticated;
grant select on public.pedidos_assinatura to authenticated;

create table if not exists public.pagamentos (
  id             bigint generated always as identity primary key,
  provedor       text not null default 'asaas' check (char_length(provedor) between 1 and 40),
  pagamento_ref  text not null check (char_length(pagamento_ref) between 1 and 100),
  pedido_id      uuid not null references public.pedidos_assinatura(id) on delete cascade,
  user_id        uuid not null references auth.users(id) on delete cascade,
  status         text not null check (status in ('pendente','pago','vencido','estornado','contestado','removido','divergente')),
  valor_centavos bigint,
  vencimento     date,
  pago_em        timestamptz,
  link           text check (link is null or link ~ '^https://([a-z0-9-]+\.)*asaas\.com/'),
  criado_em      timestamptz not null default now(),
  atualizado_em  timestamptz not null default now(),
  unique (provedor, pagamento_ref)
);
create index if not exists pagamentos_pedido_idx on public.pagamentos (pedido_id);
create index if not exists pagamentos_user_idx on public.pagamentos (user_id);
alter table public.pagamentos enable row level security;
drop policy if exists "meus pagamentos" on public.pagamentos;
create policy "meus pagamentos" on public.pagamentos for select to authenticated
  using (user_id = (select auth.uid()));
revoke all on public.pagamentos from public, anon, authenticated;
grant select on public.pagamentos to authenticated;
revoke all on sequence public.pagamentos_id_seq from public, anon, authenticated;

create table if not exists public.eventos_pagamento (
  id            bigint generated always as identity primary key,
  provedor      text not null default 'asaas' check (char_length(provedor) between 1 and 40),
  evento_id     text not null check (char_length(evento_id) between 1 and 200),
  ambiente      text not null check (ambiente in ('sandbox','producao')),
  tipo          text not null check (char_length(tipo) between 1 and 80),
  resumo        jsonb not null default '{}'::jsonb,   -- ids, status, valor e datas; sem dados pessoais
  recebido_em   timestamptz not null default now(),
  processado_em timestamptz,
  resultado     text,
  unique (provedor, evento_id)
);
create index if not exists eventos_pagamento_sem_pedido_idx
  on public.eventos_pagamento ((resumo->>'assinatura')) where resultado = 'sem_pedido';
alter table public.eventos_pagamento enable row level security;   -- sem política: navegador não lê
revoke all on public.eventos_pagamento from public, anon, authenticated;
revoke all on sequence public.eventos_pagamento_id_seq from public, anon, authenticated;

alter table public.assinaturas add column if not exists ciclo text;
alter table public.assinaturas add column if not exists periodo_fim timestamptz;         -- fim do período pago (fim = periodo_fim + carência)
alter table public.assinaturas add column if not exists cancelada_em timestamptz;        -- não renova mais
alter table public.assinaturas add column if not exists pedido_id uuid references public.pedidos_assinatura(id) on delete set null;
alter table public.assinaturas add column if not exists inadimplente_desde timestamptz;
create unique index if not exists assinaturas_pedido_idx on public.assinaturas (pedido_id) where pedido_id is not null;

-- ---------------------------------------------------------------------
-- 3) Auxiliares internas
-- ---------------------------------------------------------------------
create or replace function public.pagamento_travar_conta(p_user uuid) returns void
language sql security definer set search_path = '' as $$
  select pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('pagamento:' || p_user::text))
$$;
create or replace function public.pagamento_travar_ref(p_ref text) returns void
language sql security definer set search_path = '' as $$
  select pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('asaas_assinatura:' || p_ref)) where p_ref is not null
$$;

-- fim do período coberto por uma cobrança: vencimento + 1 mês/ano, à meia-noite
-- de Brasília. p_ancora = 1ª cobrança: assinatura do dia 31 que venceu em 28/02
-- vai até 31/03 (e não 28/03).
create or replace function public.pagamento_fim_periodo(p_vencimento date, p_ciclo text, p_ancora date)
returns timestamptz language plpgsql immutable set search_path = '' as $$
declare
  v_dia int := extract(day from p_vencimento);
  v_mes date := date_trunc('month', p_vencimento)::date;
  v_prox date := (v_mes + case when p_ciclo = 'anual' then interval '1 year' else interval '1 month' end)::date;
  v_ult int := extract(day from (v_prox + interval '1 month' - interval '1 day'));
begin
  if p_ancora is not null and extract(day from p_ancora) > v_dia
     and p_vencimento = (v_mes + interval '1 month' - interval '1 day')::date then
    v_dia := extract(day from p_ancora);
  end if;
  return ((v_prox + least(v_dia, v_ult) - 1)::timestamp at time zone 'America/Sao_Paulo');
end $$;

-- há algo no provedor que ainda pode gerar cobrança para esta conta?
-- 'renova' = assinatura paga e não cancelada; 'pendente' = pedido sem pagamento.
-- Pedidos de sandbox não prendem ninguém depois que o ambiente vira producao.
create or replace function public.pagamento_em_aberto(p_user uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case p.status when 'pago' then 'renova' else 'pendente' end
    from public.pedidos_assinatura p
   where p.user_id = p_user and p.cancelada_em is null and p.status in ('pago', 'pendente')
     and (p.ambiente = 'producao' or public.pagamentos_ambiente() = 'sandbox')
   order by (p.status = 'pago') desc limit 1
$$;

create or replace function public.pagamento_texto(p jsonb, p_max int default 100) returns text
language sql immutable set search_path = '' as $$
  select case when jsonb_typeof(p) in ('string', 'number') then nullif(left(btrim(p #>> '{}'), p_max), '') end
$$;
create or replace function public.pagamento_data(p jsonb) returns date
language plpgsql immutable set search_path = '' as $$
begin
  if jsonb_typeof(p) is distinct from 'string' or (p #>> '{}') !~ '^\d{4}-\d{2}-\d{2}' then return null; end if;
  return left(p #>> '{}', 10)::date;
exception when others then return null;   -- data impossível
end $$;

revoke all on function public.pagamento_travar_conta(uuid) from public, anon, authenticated;
revoke all on function public.pagamento_travar_ref(text) from public, anon, authenticated;
revoke all on function public.pagamento_fim_periodo(date, text, date) from public, anon, authenticated;
revoke all on function public.pagamento_em_aberto(uuid) from public, anon, authenticated;
revoke all on function public.pagamento_texto(jsonb, int) from public, anon, authenticated;
revoke all on function public.pagamento_data(jsonb) from public, anon, authenticated;

-- Recalcula o acesso de um pedido a partir dos pagamentos gravados.
-- p_motivo: 'pago' | 'estorno' | 'cancelada' | 'cobranca' (vencida/removida).
-- Quem chama já travou a conta.
create or replace function public.pagamento_recalcular(p_pedido uuid, p_motivo text)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_ped  public.pedidos_assinatura%rowtype;
  v_a    public.assinaturas%rowtype;
  v_out  record;
  v_pf   timestamptz;   -- fim do período pago
  v_fim  timestamptz;   -- fim do acesso (com carência, se ainda renova)
  v_venc date;          -- maior vencimento pago
  v_inad boolean;
  v_nova boolean;
begin
  select * into v_ped from public.pedidos_assinatura where id = p_pedido;
  select max(vencimento), max(public.pagamento_fim_periodo(vencimento, v_ped.ciclo, v_ped.primeira_cobranca))
    into v_venc, v_pf
    from public.pagamentos where pedido_id = p_pedido and status = 'pago';
  v_fim := v_pf + case when v_ped.cancelada_em is null then interval '3 days' else interval '0' end;
  v_inad := exists (select 1 from public.pagamentos where pedido_id = p_pedido and status = 'vencido'
                      and vencimento > coalesce(v_venc, '-infinity'::date));
  select * into v_a from public.assinaturas where pedido_id = p_pedido for update;

  if p_motivo = 'pago' then
    if v_fim <= now() then
      perform public.registrar_auditoria('pagamento_atencao', 'pedidos_assinatura:' || p_pedido,
        jsonb_build_object('motivo', 'pago_periodo_encerrado', 'periodo_fim', v_pf));
      return 'pago_periodo_encerrado';
    end if;
    -- pagamento de uma assinatura antiga não derruba outra mais nova que vai mais longe
    if exists (select 1 from public.assinaturas o
                where o.user_id = v_ped.user_id and o.status in ('ativa', 'em_teste') and o.origem = 'provedor'
                  and o.pedido_id is distinct from p_pedido and o.fim > now() and o.periodo_fim >= v_pf
                  and exists (select 1 from public.pedidos_assinatura op where op.id = o.pedido_id and op.ambiente = v_ped.ambiente)) then
      perform public.registrar_auditoria('pagamento_atencao', 'pedidos_assinatura:' || p_pedido,
        jsonb_build_object('motivo', 'pago_sem_troca', 'periodo_fim', v_pf));
      return 'pago_sem_troca';
    end if;
    for v_out in
      update public.assinaturas
         set status = case when fim <= now() then 'expirada' else 'cancelada' end,
             fim = greatest(inicio, least(coalesce(fim, now()), now())), atualizado_em = now()
       where user_id = v_ped.user_id and status in ('ativa', 'em_teste') and pedido_id is distinct from p_pedido
      returning id, plano_id, origem
    loop
      perform public.registrar_auditoria('assinatura_encerrada', 'assinaturas:' || v_out.id,
        jsonb_build_object('motivo', 'substituida', 'plano', v_out.plano_id, 'origem', v_out.origem, 'pedido', p_pedido));
    end loop;
    v_nova := v_a.id is null or v_a.status not in ('ativa', 'em_teste') or v_a.fim <= now();
    if v_a.id is null then
      insert into public.assinaturas (user_id, plano_id, status, origem, provedor, provedor_ref, inicio, fim,
                                      ciclo, periodo_fim, cancelada_em, pedido_id, inadimplente_desde)
      values (v_ped.user_id, v_ped.plano_id, 'ativa', 'provedor', v_ped.provedor, v_ped.assinatura_ref, now(), v_fim,
              v_ped.ciclo, v_pf, v_ped.cancelada_em, p_pedido, case when v_inad then now() end)
      returning * into v_a;
    else
      update public.assinaturas
         set status = 'ativa', provedor_ref = coalesce(provedor_ref, v_ped.assinatura_ref), fim = v_fim, periodo_fim = v_pf,
             cancelada_em = v_ped.cancelada_em, atualizado_em = now(),
             inadimplente_desde = case when v_inad then coalesce(inadimplente_desde, now()) end
       where id = v_a.id;
    end if;
    perform public.registrar_auditoria(case when v_nova then 'assinatura_ativada' else 'assinatura_renovada' end,
      'assinaturas:' || v_a.id, jsonb_build_object('plano', v_ped.plano_id, 'ciclo', v_ped.ciclo, 'ambiente', v_ped.ambiente,
        'periodo_fim', v_pf, 'pedido', p_pedido));
    return case when v_nova then 'ativada' else 'renovada' end;
  end if;

  if v_a.id is null or v_a.status not in ('ativa', 'em_teste') then return 'registrado'; end if;

  if p_motivo = 'estorno' and v_pf is distinct from v_a.periodo_fim then
    if v_pf > now() then   -- o estorno foi de um período futuro já pago: volta ao período atual
      update public.assinaturas set periodo_fim = v_pf, fim = v_fim, atualizado_em = now() where id = v_a.id;
      perform public.registrar_auditoria('assinatura_reduzida', 'assinaturas:' || v_a.id,
        jsonb_build_object('motivo', 'estorno', 'periodo_fim', v_pf, 'pedido', p_pedido));
      return 'periodo_reduzido';
    end if;
    update public.assinaturas set status = 'cancelada', fim = greatest(inicio, least(fim, now())), atualizado_em = now() where id = v_a.id;
    perform public.registrar_auditoria('assinatura_encerrada', 'assinaturas:' || v_a.id,
      jsonb_build_object('motivo', 'estorno', 'plano', v_a.plano_id, 'pedido', p_pedido));
    return 'encerrada';
  end if;

  if p_motivo = 'cancelada' then   -- sem renovação não há carência: acesso até o fim do período pago
    update public.assinaturas set cancelada_em = v_ped.cancelada_em, fim = greatest(inicio, least(fim, periodo_fim)), atualizado_em = now()
     where id = v_a.id;
    perform public.registrar_auditoria('assinatura_cancelada', 'assinaturas:' || v_a.id,
      jsonb_build_object('acesso_ate', v_a.periodo_fim, 'pedido', p_pedido));
    return 'cancelada';
  end if;

  update public.assinaturas
     set inadimplente_desde = case when v_inad then coalesce(inadimplente_desde, now()) end, atualizado_em = now()
   where id = v_a.id;
  return 'registrado';
end $$;
revoke all on function public.pagamento_recalcular(uuid, text) from public, anon, authenticated;

-- marca o pedido como "não renova mais" (idempotente). Quem chama já travou a conta.
create or replace function public.pagamento_encerrar_pedido(p_pedido uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare v_ped public.pedidos_assinatura%rowtype;
begin
  select * into v_ped from public.pedidos_assinatura where id = p_pedido for update;
  if not found then return 'sem_pedido'; end if;
  if v_ped.cancelada_em is not null then return 'ja_cancelada'; end if;
  update public.pedidos_assinatura
     set cancelada_em = now(), status = case when status = 'pendente' then 'cancelado' else status end,
         reservado_ate = null, atualizado_em = now()
   where id = p_pedido;
  if v_ped.status = 'pendente' then return 'pedido_cancelado'; end if;
  perform public.pagamento_recalcular(p_pedido, 'cancelada');
  return 'cancelada';
end $$;
revoke all on function public.pagamento_encerrar_pedido(uuid) from public, anon, authenticated;

-- Aplica um evento já resumido. Devolve o resultado (texto curto, sem dados pessoais).
create or replace function public.pagamento_aplicar(p_tipo text, p_r jsonb, p_ambiente text, p_link text default null)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_ped  public.pedidos_assinatura%rowtype;
  v_pag  public.pagamentos%rowtype;
  v_id   uuid;
  v_user uuid;
  v_ref  text := p_r->>'assinatura';
  v_pref text := p_r->>'pagamento';
  v_val  bigint := (p_r->>'valor_centavos')::bigint;
  v_venc date := (p_r->>'vencimento')::date;
  v_novo text;
  v_res  text;
begin
  v_novo := case
    when p_tipo in ('PAYMENT_CONFIRMED', 'PAYMENT_RECEIVED') then 'pago'
    when p_tipo = 'PAYMENT_OVERDUE' then 'vencido'
    when p_tipo = 'PAYMENT_REFUNDED' then 'estornado'
    when p_tipo in ('PAYMENT_CHARGEBACK_REQUESTED', 'PAYMENT_CHARGEBACK_DISPUTE', 'PAYMENT_AWAITING_CHARGEBACK_REVERSAL') then 'contestado'
    when p_tipo = 'PAYMENT_DELETED' then 'removido'
    when p_tipo in ('PAYMENT_CREATED', 'PAYMENT_UPDATED', 'PAYMENT_RESTORED') then 'pendente'
  end;
  if v_novo is null and p_tipo not in ('PAYMENT_PARTIALLY_REFUNDED', 'PAYMENT_REFUND_IN_PROGRESS',
       'SUBSCRIPTION_CREATED', 'SUBSCRIPTION_UPDATED', 'SUBSCRIPTION_INACTIVATED', 'SUBSCRIPTION_DELETED') then
    return 'ignorado';
  end if;
  if p_tipo like 'PAYMENT\_%' and v_pref is null then return 'ignorado'; end if;

  -- pedido: pela assinatura do Asaas, pela referência externa (id do pedido) ou por cobrança já conhecida
  select id, user_id into v_id, v_user from public.pedidos_assinatura where assinatura_ref = v_ref;
  if v_id is null then
    select id, user_id into v_id, v_user from public.pedidos_assinatura where id = (p_r->>'pedido')::uuid;
  end if;
  if v_id is null and v_pref is not null then
    select pedido_id, user_id into v_id, v_user from public.pagamentos where provedor = 'asaas' and pagamento_ref = v_pref;
  end if;
  if v_id is null then return 'sem_pedido'; end if;

  perform public.pagamento_travar_conta(v_user);
  select * into v_ped from public.pedidos_assinatura where id = v_id for update;
  if not found then return 'sem_pedido'; end if;   -- conta excluída enquanto esperava a trava
  if v_ped.ambiente is distinct from p_ambiente then return 'ambiente_divergente'; end if;

  -- a função pode ter parado antes de registrar: o aviso traz a assinatura
  if v_ped.assinatura_ref is null and v_ref is not null then
    update public.pedidos_assinatura set assinatura_ref = v_ref, reservado_ate = null, atualizado_em = now() where id = v_id;
    v_ped.assinatura_ref := v_ref;
  end if;

  if p_tipo like 'SUBSCRIPTION\_%' then
    if v_ped.assinatura_ref is distinct from v_ref then return 'assinatura_divergente'; end if;   -- cópia apagada, p.ex.
    if p_tipo in ('SUBSCRIPTION_DELETED', 'SUBSCRIPTION_INACTIVATED') then return public.pagamento_encerrar_pedido(v_id); end if;
    return 'registrado';
  end if;
  if v_novo is null then return 'registrado'; end if;   -- estorno parcial ou em andamento: só fica no histórico

  select * into v_pag from public.pagamentos where provedor = 'asaas' and pagamento_ref = v_pref for update;
  if found then
    if v_pag.pedido_id <> v_id then return 'assinatura_divergente'; end if;
    if v_pag.status = 'estornado' and v_novo <> 'estornado'
       or v_pag.status = 'contestado' and v_novo not in ('contestado', 'estornado') then
      return 'ignorado_final';
    end if;
    if v_pag.status = 'pago' and v_novo = 'pago' then return 'ja_pago'; end if;
    if v_pag.status in ('pago', 'divergente') and v_novo in ('pendente', 'vencido', 'removido')
       or v_pag.status = 'removido' and (v_novo = 'vencido' or v_novo = 'pendente' and p_tipo <> 'PAYMENT_RESTORED')
       or v_pag.status = 'vencido' and v_novo = 'pendente' and p_tipo <> 'PAYMENT_RESTORED'
          and not (p_tipo = 'PAYMENT_UPDATED' and v_venc > v_pag.vencimento) then
      return 'ignorado_ordem';   -- aviso antigo que chegou depois
    end if;
  end if;

  if v_novo = 'pago' and coalesce(v_val, 0) < v_ped.valor_centavos then v_novo := 'divergente'; end if;
  if v_novo = 'pago' then   -- sem vencimento não há período: usa o dia do pagamento
    v_venc := coalesce(v_venc, v_pag.vencimento, (p_r->>'pago_em')::date, public.dia_cota());
  end if;
  insert into public.pagamentos as g (provedor, pagamento_ref, pedido_id, user_id, status, valor_centavos, vencimento, pago_em, link)
  values ('asaas', v_pref, v_id, v_user, v_novo, v_val, v_venc,
          case when v_novo = 'pago' then coalesce((p_r->>'pago_em')::date::timestamp at time zone 'America/Sao_Paulo', now()) end, p_link)
  on conflict (provedor, pagamento_ref) do update set
    status = excluded.status, valor_centavos = coalesce(excluded.valor_centavos, g.valor_centavos),
    vencimento = coalesce(excluded.vencimento, g.vencimento), pago_em = coalesce(excluded.pago_em, g.pago_em),
    link = coalesce(excluded.link, g.link), atualizado_em = now();
  if p_link is not null and v_ped.link_pagamento is null and v_ped.assinatura_ref = v_ref then
    update public.pedidos_assinatura set link_pagamento = p_link, atualizado_em = now() where id = v_id;
  end if;

  if v_novo = 'divergente' then
    perform public.registrar_auditoria('pagamento_atencao', 'pedidos_assinatura:' || v_id,
      jsonb_build_object('motivo', 'valor_divergente', 'esperado', v_ped.valor_centavos, 'recebido', v_val));
    return 'valor_divergente';
  end if;
  if v_novo = 'pago' then
    update public.pedidos_assinatura set status = 'pago', reservado_ate = null, atualizado_em = now() where id = v_id;
    -- dinheiro fictício nunca libera acesso para quem não é administrador
    if v_ped.ambiente = 'sandbox'
       and not exists (select 1 from public.perfis where user_id = v_user and papel = 'admin') then
      return 'sandbox_sem_acesso';
    end if;
    return public.pagamento_recalcular(v_id, 'pago');
  end if;
  v_res := public.pagamento_recalcular(v_id, case when v_novo in ('estornado', 'contestado') then 'estorno' else 'cobranca' end);
  return v_res;
end $$;
revoke all on function public.pagamento_aplicar(text, jsonb, text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 4) RPCs das Edge Functions (só service_role)
-- ---------------------------------------------------------------------
-- Começa (ou retoma) uma assinatura. Devolve o que a função deve fazer:
--   {"acao":"reaproveitar","link":...}      cobrança igual em aberto: é só abrir
--   {"acao":"buscar_link","assinatura_ref"} já existe no Asaas, falta o link
--   {"acao":"limpar","pedido_id","assinatura_ref"|null} apagar a pendente antiga no
--       Asaas (sem ref: procurar por externalReference), avisar pagamento_cancelada
--       e chamar esta função de novo
--   {"acao":"criar", ...}                   procurar por externalReference = pedido_id
--       e, se não achar, criar. O pedido fica reservado por 2 min, então um clique
--       duplo recebe "aguarde" e não cria outra. Se a função morrer no meio, a
--       tentativa seguinte (depois da reserva) acha a assinatura pela referência.
create or replace function public.pagamento_iniciar(p_user uuid, p_plano text, p_ciclo text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_amb   text;
  v_hoje  date := public.dia_cota();
  v_email text;
  v_pl    public.planos%rowtype;
  v_valor int;
  v_ped   public.pedidos_assinatura%rowtype;
  v_prim  date;
  v_base  jsonb;
begin
  if p_user is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  perform public.pagamento_travar_conta(p_user);
  v_amb := public.pagamentos_ambiente();
  if not public.checkout_ativo() then
    raise exception 'As assinaturas ainda não estão disponíveis.' using errcode = 'P0001';
  end if;
  if v_amb = 'sandbox' and not exists (select 1 from public.perfis where user_id = p_user and papel = 'admin') then
    raise exception 'As assinaturas ainda estão em testes. Tente de novo mais tarde.' using errcode = 'P0001';
  end if;
  select email into v_email from auth.users where id = p_user;
  if coalesce(btrim(v_email), '') = '' then
    raise exception 'Sua conta precisa de um e-mail para assinar.' using errcode = 'P0001';
  end if;
  if p_ciclo is null or p_ciclo not in ('mensal', 'anual') then
    raise exception 'Escolha o ciclo mensal ou anual.' using errcode = '22023';
  end if;
  select * into v_pl from public.planos where id = p_plano and ativo and id <> 'gratis';
  v_valor := case when p_ciclo = 'anual' then v_pl.preco_anual_centavos else v_pl.preco_mensal_centavos end;
  if v_pl.id is null or coalesce(v_valor, 0) <= 0 then
    raise exception 'Este plano não está à venda.' using errcode = 'P0001';
  end if;
  if public.pagamento_em_aberto(p_user) = 'renova' then
    raise exception 'Você já tem uma assinatura que renova. Cancele a atual antes de trocar.' using errcode = 'P0001';
  end if;

  -- cancelou e ainda tem período pago: a 1ª cobrança é no fim dele
  select greatest(v_hoje, (a.periodo_fim at time zone 'America/Sao_Paulo')::date) into v_prim
    from public.assinaturas a join public.pedidos_assinatura p on p.id = a.pedido_id
   where a.user_id = p_user and a.status = 'ativa' and a.cancelada_em is not null
     and a.periodo_fim > now() and a.fim > now() and p.ambiente = v_amb
   order by a.periodo_fim desc limit 1;
  v_prim := coalesce(v_prim, v_hoje);

  select * into v_ped from public.pedidos_assinatura
   where user_id = p_user and ambiente = v_amb and status = 'pendente' for update;
  if found then
    if v_ped.assinatura_ref is null and v_ped.reservado_ate > now() then
      raise exception 'Sua cobrança já está sendo gerada. Aguarde dois minutos e tente de novo.' using errcode = 'P0001';
    end if;
    -- diferente do que a pessoa quer agora, ou vencida há mais de 3 dias (o período seria curto demais)
    if v_ped.plano_id <> p_plano or v_ped.ciclo <> p_ciclo or v_ped.valor_centavos <> v_valor
       or (v_ped.assinatura_ref is not null and v_ped.primeira_cobranca < v_hoje - 3) then
      return jsonb_build_object('acao', 'limpar', 'pedido_id', v_ped.id, 'assinatura_ref', v_ped.assinatura_ref, 'ambiente', v_amb);
    end if;
    if v_ped.assinatura_ref is not null then
      return jsonb_build_object('acao', case when v_ped.link_pagamento is null then 'buscar_link' else 'reaproveitar' end,
        'pedido_id', v_ped.id, 'assinatura_ref', v_ped.assinatura_ref, 'link', v_ped.link_pagamento, 'ambiente', v_amb);
    end if;
    update public.pedidos_assinatura
       set reservado_ate = now() + interval '2 minutes', primeira_cobranca = v_prim, atualizado_em = now()
     where id = v_ped.id returning * into v_ped;
  else
    if (select count(*) from public.pedidos_assinatura where user_id = p_user and criado_em > now() - interval '1 hour') >= 10 then
      raise exception 'Muitas tentativas em pouco tempo. Tente de novo em uma hora.' using errcode = 'P0001';
    end if;
    insert into public.pedidos_assinatura (user_id, plano_id, ciclo, valor_centavos, ambiente, primeira_cobranca, reservado_ate)
    values (p_user, p_plano, p_ciclo, v_valor, v_amb, v_prim, now() + interval '2 minutes')
    returning * into v_ped;
  end if;
  return jsonb_build_object('acao', 'criar', 'pedido_id', v_ped.id, 'ambiente', v_amb, 'email', v_email,
    'cliente_ref', (select cliente_ref from public.clientes_pagamento where user_id = p_user and provedor = 'asaas' and ambiente = v_amb),
    'plano_nome', v_pl.nome, 'ciclo', v_ped.ciclo, 'valor_centavos', v_ped.valor_centavos, 'primeira_cobranca', v_ped.primeira_cobranca);
end $$;

-- Grava o que a função criou no Asaas e aplica avisos que chegaram antes.
-- {"cancelar": true} = o pedido já tem outra assinatura ou foi cancelado: a
-- função deve apagar a que acabou de criar.
create or replace function public.pagamento_registrar(p_pedido uuid, p_cliente_ref text, p_assinatura_ref text, p_link text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_ped  public.pedidos_assinatura%rowtype;
  v_user uuid;
  v_ev   record;
begin
  if coalesce(p_assinatura_ref, '') = '' then raise exception 'Assinatura não informada.' using errcode = '22023'; end if;
  perform public.pagamento_travar_ref(p_assinatura_ref);
  select user_id into v_user from public.pedidos_assinatura where id = p_pedido;
  if not found then return jsonb_build_object('ok', false, 'cancelar', true); end if;   -- conta excluída
  perform public.pagamento_travar_conta(v_user);
  select * into v_ped from public.pedidos_assinatura where id = p_pedido for update;
  if not found then return jsonb_build_object('ok', false, 'cancelar', true); end if;
  if p_cliente_ref is not null then
    insert into public.clientes_pagamento (user_id, provedor, ambiente, cliente_ref)
    values (v_user, 'asaas', v_ped.ambiente, p_cliente_ref)
    on conflict (user_id, provedor, ambiente) do update set cliente_ref = excluded.cliente_ref;
  end if;
  if v_ped.assinatura_ref is distinct from p_assinatura_ref
     and (v_ped.assinatura_ref is not null or v_ped.cancelada_em is not null) then
    return jsonb_build_object('ok', false, 'cancelar', true);
  end if;
  update public.pedidos_assinatura
     set assinatura_ref = p_assinatura_ref, link_pagamento = coalesce(p_link, link_pagamento), reservado_ate = null, atualizado_em = now()
   where id = p_pedido;
  for v_ev in
    select id, tipo, resumo, ambiente from public.eventos_pagamento
     where resultado = 'sem_pedido' and resumo->>'assinatura' = p_assinatura_ref order by id for update
  loop
    update public.eventos_pagamento
       set resultado = public.pagamento_aplicar(v_ev.tipo, v_ev.resumo, v_ev.ambiente), processado_em = now()
     where id = v_ev.id;
  end loop;
  return jsonb_build_object('ok', true, 'cancelar', false, 'link', coalesce(p_link, v_ped.link_pagamento));
end $$;

-- O Asaas recusou e NADA foi criado: solta a reserva para a pessoa tentar de novo já.
create or replace function public.pagamento_liberar(p_pedido uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update public.pedidos_assinatura
     set status = 'cancelado', cancelada_em = now(), reservado_ate = null, atualizado_em = now()
   where id = p_pedido and status = 'pendente' and assinatura_ref is null;
end $$;

-- O que cancelar no Asaas para esta conta (assinatura que renova e/ou pedido pendente).
create or replace function public.pagamento_cancelar_info(p_user uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform public.pagamento_travar_conta(p_user);
  if exists (select 1 from public.pedidos_assinatura where user_id = p_user and status = 'pendente'
              and assinatura_ref is null and reservado_ate > now()) then
    raise exception 'Sua cobrança está sendo gerada. Aguarde dois minutos e tente de novo.' using errcode = 'P0001';
  end if;
  return jsonb_build_object('itens', coalesce((
    select jsonb_agg(jsonb_build_object('pedido_id', id, 'assinatura_ref', assinatura_ref, 'ambiente', ambiente) order by criado_em)
      from public.pedidos_assinatura
     where user_id = p_user and cancelada_em is null and status in ('pago', 'pendente')
       and (ambiente = 'producao' or public.pagamentos_ambiente() = 'sandbox')), '[]'::jsonb));
end $$;

-- A função já apagou a assinatura no Asaas (o aviso SUBSCRIPTION_DELETED também chega; tanto faz a ordem).
create or replace function public.pagamento_cancelada(p_pedido uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare v_user uuid;
begin
  select user_id into v_user from public.pedidos_assinatura where id = p_pedido;
  if not found then return 'sem_pedido'; end if;
  perform public.pagamento_travar_conta(v_user);
  return public.pagamento_encerrar_pedido(p_pedido);
end $$;

-- Recebe um evento do Asaas. p_ambiente = ambiente em que a função está configurada.
-- Evento repetido => 'duplicado'. Um que ficou sem pedido ou com ambiente trocado
-- pode ser reenviado pelo painel do Asaas e é processado de novo.
create or replace function public.pagamento_webhook(p_evento jsonb, p_ambiente text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_ev    text := public.pagamento_texto(p_evento->'id', 200);
  v_tipo  text := public.pagamento_texto(p_evento->'event', 80);
  v_p     jsonb := case when jsonb_typeof(p_evento->'payment') = 'object' then p_evento->'payment' end;
  v_s     jsonb := case when jsonb_typeof(p_evento->'subscription') = 'object' then p_evento->'subscription' end;
  v_o     jsonb := coalesce(v_p, v_s, '{}'::jsonb);
  v_ext   text := public.pagamento_texto(v_o->'externalReference');
  v_link  text := public.pagamento_texto(v_p->'invoiceUrl', 500);
  v_r     jsonb;
  v_linha record;
  v_res   text;
begin
  if p_ambiente is null or p_ambiente not in ('sandbox', 'producao') then
    raise exception 'Ambiente inválido.' using errcode = '22023';
  end if;
  if v_ev is null or v_tipo is null then return jsonb_build_object('resultado', 'invalido'); end if;
  if v_link !~ '^https://([a-z0-9-]+\.)*asaas\.com/' then v_link := null; end if;
  v_r := jsonb_strip_nulls(jsonb_build_object(
    'pagamento',      public.pagamento_texto(v_p->'id'),
    'assinatura',     coalesce(public.pagamento_texto(v_p->'subscription'), public.pagamento_texto(v_s->'id')),
    'pedido',         case when v_ext ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then lower(v_ext) end,
    'status',         left(public.pagamento_texto(v_o->'status'), 40),
    'valor_centavos', case when jsonb_typeof(v_o->'value') = 'number' and abs((v_o->>'value')::numeric) < 1000000000
                           then round((v_o->>'value')::numeric * 100)::bigint end,
    'vencimento',     coalesce(public.pagamento_data(v_p->'dueDate'), public.pagamento_data(v_s->'nextDueDate')),
    'pago_em',        public.pagamento_data(v_p->'paymentDate')));
  perform public.pagamento_travar_ref(v_r->>'assinatura');

  insert into public.eventos_pagamento (provedor, evento_id, ambiente, tipo, resumo)
  values ('asaas', v_ev, p_ambiente, v_tipo, v_r)
  on conflict (provedor, evento_id) do nothing;
  if not found then
    select id, resultado into v_linha from public.eventos_pagamento where provedor = 'asaas' and evento_id = v_ev for update;
    if v_linha.resultado is distinct from 'sem_pedido' and v_linha.resultado is distinct from 'ambiente_divergente' then
      return jsonb_build_object('resultado', 'duplicado');
    end if;
    update public.eventos_pagamento set ambiente = p_ambiente, tipo = v_tipo, resumo = v_r where id = v_linha.id;
  end if;
  v_res := public.pagamento_aplicar(v_tipo, v_r, p_ambiente, v_link);
  update public.eventos_pagamento set resultado = v_res, processado_em = now()
   where provedor = 'asaas' and evento_id = v_ev;
  return jsonb_build_object('resultado', v_res);
end $$;

do $$
declare f text;
begin
  foreach f in array array[
    'pagamento_iniciar(uuid, text, text)', 'pagamento_registrar(uuid, text, text, text)', 'pagamento_liberar(uuid)',
    'pagamento_cancelar_info(uuid)', 'pagamento_cancelada(uuid)', 'pagamento_webhook(jsonb, text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
    execute 'grant execute on function public.' || f || ' to service_role';
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- 5) minha_assinatura — para a área da conta
-- situacao: nenhuma | ativa | inadimplente (acesso segue até "fim") |
--   cancelada (não renova; acesso até periodo_fim) | suspensa (sem acesso, mas
--   ainda renova no Asaas: dá para pagar a cobrança aberta ou cancelar)
-- ---------------------------------------------------------------------
create or replace function public.minha_assinatura()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid  uuid := auth.uid();
  v_amb  text := public.pagamentos_ambiente();
  v_on   boolean := public.checkout_ativo();
  v_a    public.assinaturas%rowtype;
  v_ped  public.pedidos_assinatura%rowtype;
  v_pen  public.pedidos_assinatura%rowtype;
  v_pode boolean;
  v_acesso boolean;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  -- o pedido que ainda renova tem prioridade; senão, a assinatura cancelada com período pago
  select * into v_ped from public.pedidos_assinatura
   where user_id = v_uid and status = 'pago' and cancelada_em is null
     and (ambiente = 'producao' or v_amb = 'sandbox')
   order by criado_em desc limit 1;
  if v_ped.id is not null then
    select * into v_a from public.assinaturas where pedido_id = v_ped.id;
  else
    select * into v_a from public.assinaturas
     where user_id = v_uid and origem = 'provedor' and status = 'ativa' and fim > now() and cancelada_em is not null limit 1;
    select * into v_ped from public.pedidos_assinatura where id = v_a.pedido_id;
  end if;
  v_acesso := coalesce(v_a.status in ('ativa', 'em_teste') and v_a.fim > now(), false);
  select * into v_pen from public.pedidos_assinatura
   where user_id = v_uid and status = 'pendente' and (ambiente = 'producao' or v_amb = 'sandbox')
   order by criado_em desc limit 1;
  v_pode := v_on and coalesce(public.pagamento_em_aberto(v_uid), '') <> 'renova'
    and (v_amb = 'producao' or public.tem_papel('admin'))
    and exists (select 1 from public.planos where ativo and id <> 'gratis'
                  and (preco_mensal_centavos > 0 or preco_anual_centavos > 0));
  return jsonb_build_object(
    'checkout_ativo', v_on, 'ambiente', v_amb, 'pode_assinar', v_pode,
    'situacao', case when v_ped.id is null then 'nenhuma'
                     when v_ped.cancelada_em is not null then 'cancelada'
                     when not v_acesso then 'suspensa'
                     when v_a.inadimplente_desde is not null then 'inadimplente'
                     else 'ativa' end,
    'plano', v_ped.plano_id, 'plano_nome', (select nome from public.planos where id = v_ped.plano_id),
    'ciclo', v_ped.ciclo, 'valor_centavos', v_ped.valor_centavos,
    'inicio', v_a.inicio, 'periodo_fim', v_a.periodo_fim, 'fim', v_a.fim,
    'renova', v_ped.id is not null and v_ped.cancelada_em is null,
    'cancelada_em', v_ped.cancelada_em, 'inadimplente_desde', v_a.inadimplente_desde,
    'link_regularizar', case when v_ped.cancelada_em is null then
      (select g.link from public.pagamentos g where g.pedido_id = v_ped.id and g.link is not null
        and (g.status = 'vencido' or (g.status = 'pendente' and not v_acesso)) order by g.vencimento desc limit 1) end,
    'pendente', case when v_pen.id is not null then jsonb_build_object(
      'pedido_id', v_pen.id, 'plano', v_pen.plano_id, 'plano_nome', (select nome from public.planos where id = v_pen.plano_id),
      'ciclo', v_pen.ciclo, 'valor_centavos', v_pen.valor_centavos, 'primeira_cobranca', v_pen.primeira_cobranca,
      'vencida', v_pen.primeira_cobranca < public.dia_cota() - 3, 'link', v_pen.link_pagamento, 'criado_em', v_pen.criado_em) end);
end $$;
revoke all on function public.minha_assinatura() from public, anon;
grant execute on function public.minha_assinatura() to authenticated;

-- ---------------------------------------------------------------------
-- 6) admin_pagamentos — últimos avisos do Asaas, sem dados pessoais
-- ---------------------------------------------------------------------
create or replace function public.admin_pagamentos(p_limite int default 30)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.tem_papel('admin') then
    raise exception 'Só administradores.' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'ambiente', public.pagamentos_ambiente(), 'checkout_ativo', public.checkout_ativo(),
    'assinaturas_renovando', (select count(*) from public.pedidos_assinatura where status = 'pago' and cancelada_em is null
                                and ambiente = public.pagamentos_ambiente()),
    'pedidos_pendentes', (select count(*) from public.pedidos_assinatura where status = 'pendente'
                                and ambiente = public.pagamentos_ambiente()),
    'eventos', coalesce((select jsonb_agg(to_jsonb(x) order by x.id desc) from (
        select e.id, e.tipo, e.ambiente, e.resultado, e.recebido_em, e.processado_em,
               e.resumo->>'pagamento' as pagamento, e.resumo->>'assinatura' as assinatura,
               (e.resumo->>'valor_centavos')::bigint as valor_centavos, e.resumo->>'vencimento' as vencimento
          from public.eventos_pagamento e order by e.id desc limit least(greatest(coalesce(p_limite, 30), 1), 100)) x), '[]'::jsonb));
end $$;
revoke all on function public.admin_pagamentos(int) from public, anon;
grant execute on function public.admin_pagamentos(int) to authenticated;

-- ---------------------------------------------------------------------
-- 7) admin_definir_configuracao (0009) + tipos das chaves novas
-- ---------------------------------------------------------------------
create or replace function public.admin_definir_configuracao(p_chave text, p_valor jsonb, p_publica boolean default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_antes jsonb; v_depois public.configuracoes%rowtype;
begin
  if not public.tem_papel('admin') then
    raise exception 'Só administradores.' using errcode = '42501';
  end if;
  if p_chave is null or p_chave !~ '^[a-z][a-z0-9_]{1,62}$' then
    raise exception 'Chave inválida (minúsculas, números e _).' using errcode = '22023';
  end if;
  if p_valor is null then
    raise exception 'Valor obrigatório (use null em JSON para limpar).' using errcode = '22023';
  end if;
  if p_chave = 'cobranca_ativa' and jsonb_typeof(p_valor) <> 'boolean' then
    raise exception 'cobranca_ativa deve ser true ou false.' using errcode = '22023';
  end if;
  if p_chave = 'checkout_ativo' and jsonb_typeof(p_valor) <> 'boolean' then
    raise exception 'checkout_ativo deve ser true ou false.' using errcode = '22023';
  end if;
  if p_chave = 'pagamentos_ambiente' and p_valor not in ('"sandbox"'::jsonb, '"producao"'::jsonb) then
    raise exception 'pagamentos_ambiente deve ser "sandbox" ou "producao".' using errcode = '22023';
  end if;
  if pg_column_size(p_valor) > 16384 then
    raise exception 'Valor grande demais.' using errcode = '22023';
  end if;
  select valor into v_antes from public.configuracoes where chave = p_chave;
  insert into public.configuracoes as c (chave, valor, publica, atualizado_em, atualizado_por)
  values (p_chave, p_valor, coalesce(p_publica, false), now(), auth.uid())
  on conflict (chave) do update set valor = excluded.valor, publica = coalesce(p_publica, c.publica),
    atualizado_em = now(), atualizado_por = auth.uid()
  returning * into v_depois;
  perform public.registrar_auditoria('configuracao_alterada', 'configuracoes:' || p_chave,
    jsonb_build_object('antes', v_antes, 'depois', p_valor, 'publica', v_depois.publica), auth.uid());
  return jsonb_build_object('chave', v_depois.chave, 'valor', v_depois.valor, 'publica', v_depois.publica);
end $$;
revoke all on function public.admin_definir_configuracao(text, jsonb, boolean) from public, anon;
grant execute on function public.admin_definir_configuracao(text, jsonb, boolean) to authenticated;

-- ---------------------------------------------------------------------
-- 8) admin_conceder_plano (0009) + recusa se há assinatura paga renovando
-- ---------------------------------------------------------------------
create or replace function public.admin_conceder_plano(
  p_user uuid, p_plano text, p_fim timestamptz default null,
  p_origem text default 'cortesia', p_observacao text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_ant jsonb; v_nova public.assinaturas%rowtype;
begin
  if not public.tem_papel('admin') then
    raise exception 'Só administradores.' using errcode = '42501';
  end if;
  if not exists (select 1 from auth.users where id = p_user) then
    raise exception 'Conta não encontrada.' using errcode = 'P0002';
  end if;
  if not exists (select 1 from public.planos where id = p_plano) then
    raise exception 'Plano não encontrado.' using errcode = 'P0002';
  end if;
  if p_origem is null or p_origem not in ('manual', 'cortesia') then
    raise exception 'Origem deve ser manual ou cortesia.' using errcode = '22023';
  end if;
  if p_fim is not null and p_fim <= now() then
    raise exception 'A data de fim precisa estar no futuro.' using errcode = '22023';
  end if;
  if char_length(coalesce(p_observacao, '')) > 500 then
    raise exception 'Observação com mais de 500 caracteres.' using errcode = '22023';
  end if;

  -- 0016: não troca uma assinatura paga que ainda renova (a pessoa seguiria sendo cobrada)
  perform public.pagamento_travar_conta(p_user);
  if public.pagamento_em_aberto(p_user) = 'renova' then
    raise exception 'Esta conta tem uma assinatura paga que ainda renova. Ela precisa ser cancelada antes.' using errcode = 'P0001';
  end if;

  update public.assinaturas
     set status = 'cancelada', fim = greatest(inicio, least(coalesce(fim, now()), now())), atualizado_em = now()
   where user_id = p_user and status in ('ativa', 'em_teste')
  returning jsonb_build_object('id', id, 'plano_id', plano_id, 'origem', origem) into v_ant;

  if p_plano <> 'gratis' then
    insert into public.assinaturas (user_id, plano_id, status, origem, inicio, fim, concedido_por, observacao)
    values (p_user, p_plano, 'ativa', p_origem, now(), p_fim, auth.uid(), nullif(btrim(coalesce(p_observacao, '')), ''))
    returning * into v_nova;
  end if;
  perform public.registrar_auditoria('plano_concedido', 'assinaturas:' || coalesce(v_nova.id::text, 'cancelada'),
    jsonb_build_object('usuario', p_user, 'plano', p_plano, 'origem', p_origem, 'fim', p_fim, 'anterior', v_ant),
    auth.uid());
  return jsonb_build_object('usuario', p_user, 'plano', p_plano, 'assinatura', v_nova.id,
                            'fim', p_fim, 'anterior', v_ant);
end $$;
revoke all on function public.admin_conceder_plano(uuid, text, timestamptz, text, text) from public, anon;
grant execute on function public.admin_conceder_plano(uuid, text, timestamptz, text, text) to authenticated;

-- ---------------------------------------------------------------------
-- 9) excluir_minha_conta (0007) + recusa se há cobrança em aberto no Asaas
-- ---------------------------------------------------------------------
create or replace function public.excluir_minha_conta(p_confirmacao text, p_motivo text default null)
returns json language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_exc bigint;
  v_tab text;
  v_col text;
  v_fk record;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  if p_confirmacao is distinct from 'EXCLUIR' then
    raise exception 'Confirmação incorreta: digite EXCLUIR.' using errcode = '22023';
  end if;
  if exists (select 1 from public.perfis where user_id = v_uid and papel = 'admin') then
    -- correções Sprint 3: serializa exclusões de administradores. Sem a trava, dois
    -- admins excluindo ao mesmo tempo contavam 2 admins cada um e os dois passavam.
    -- A trava vale até o fim da transação; a contagem abaixo (nova leitura em
    -- READ COMMITTED) já enxerga a exclusão que terminou antes.
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('excluir_admin'));
  end if;
  if exists (select 1 from public.perfis where user_id = v_uid and papel = 'admin')
     and (select count(*) from public.perfis where papel = 'admin') <= 1 then
    raise exception 'Você é o único administrador. Promova outra conta a administrador antes de excluir a sua.'
      using errcode = 'P0001';
  end if;

  -- 0016: sem isto o Asaas continuaria cobrando uma conta que não existe mais
  perform public.pagamento_travar_conta(v_uid);
  if public.pagamento_em_aberto(v_uid) is not null then
    raise exception 'Você tem uma assinatura ou cobrança em aberto. Cancele a assinatura antes de excluir a conta.'
      using errcode = 'P0001';
  end if;

  -- registro anônimo (sem id nem e-mail)
  insert into public.exclusoes_conta (motivo)
  values (nullif(left(btrim(coalesce(p_motivo, '')), 500), ''))
  returning id into v_exc;
  perform public.registrar_auditoria('conta_excluida', 'exclusoes_conta:' || v_exc,
                                     jsonb_build_object('exclusao_id', v_exc), null);

  -- tabelas opcionais de outras migrações (apagadas explicitamente)
  foreach v_tab in array array['anotacoes', 'denuncias'] loop
    v_col := public.coluna_dono_opcional(v_tab);
    if v_col is not null then
      execute format('delete from public.%I where %I = $1', v_tab, v_col) using v_uid;
    end if;
  end loop;

  -- rede de segurança: chaves estrangeiras para auth.users sem cascata
  for v_fk in
    select c.conrelid::regclass as tabela, a.attname as coluna, a.attnotnull as obrigatoria
      from pg_constraint c
      join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
     where c.contype = 'f' and c.confrelid = 'auth.users'::regclass
       and array_length(c.conkey, 1) = 1
       and c.confdeltype not in ('c', 'n', 'd')
       and c.connamespace = 'public'::regnamespace
  loop
    if v_fk.obrigatoria then
      execute format('delete from %s where %I = $1', v_fk.tabela, v_fk.coluna) using v_uid;
    else
      execute format('update %s set %I = null where %I = $1', v_fk.tabela, v_fk.coluna, v_fk.coluna) using v_uid;
    end if;
  end loop;

  -- apaga a conta; respostas, tentativas, estado, favoritos, questões
  -- próprias e perfil vão junto (on delete cascade)
  delete from auth.users where id = v_uid;
  return json_build_object('excluida', true, 'excluida_em', now());
end $$;
revoke all on function public.excluir_minha_conta(text, text) from public, anon;
grant execute on function public.excluir_minha_conta(text, text) to authenticated;

-- ---------------------------------------------------------------------
-- 10) exportar_meus_dados (0015) + clientes_pagamento, pedidos e pagamentos
-- ---------------------------------------------------------------------
create or replace function public.exportar_meus_dados()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_out jsonb;
  v_tab text;
  v_col text;
  v_lin jsonb;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  v_out := jsonb_build_object(
    'formato', 'estudos-concurso/exportacao-lgpd',
    'versao_formato', 1,
    'gerado_em', now(),
    'conta', (select jsonb_build_object('id', u.id, 'email', u.email, 'criado_em', u.created_at)
                from auth.users u where u.id = v_uid),
    'perfil', (select to_jsonb(p) from public.perfis p where p.user_id = v_uid),
    'estado_usuario', (select to_jsonb(e) from public.estado_usuario e where e.user_id = v_uid),
    'respostas', coalesce((select jsonb_agg(to_jsonb(r) order by r.questao_id)
                             from public.respostas r where r.user_id = v_uid), '[]'::jsonb),
    'tentativas', coalesce((select jsonb_agg(to_jsonb(t) order by t.id)
                              from public.tentativas t where t.user_id = v_uid), '[]'::jsonb),
    'minhas_questoes', coalesce((select jsonb_agg(to_jsonb(q) order by q.criada_em, q.id)
                                   from public.questoes q where q.dono = v_uid), '[]'::jsonb),
    'favoritos', coalesce((select jsonb_agg(to_jsonb(f) order by f.criado_em)
                             from public.favoritos f where f.user_id = v_uid), '[]'::jsonb)
  );
  -- tabelas de outras migrações, se existirem. Campos que identificam OUTRAS
  -- pessoas (ex.: quem moderou) são retirados.
  foreach v_tab in array array['anotacoes', 'denuncias', 'assinaturas', 'uso_diario', 'uso_questoes_dia', 'revisoes',
                                'clientes_pagamento', 'pedidos_assinatura', 'pagamentos'] loop
    v_col := public.coluna_dono_opcional(v_tab);
    if v_col is not null then
      execute format(
        'select coalesce(jsonb_agg(to_jsonb(t) - array[''resolvida_por'',''resolvido_por'',''moderador'',''moderador_id'',''revisor'',''revisor_id'',''concedido_por'',''reservado_ate'']), ''[]''::jsonb)
           from public.%I t where t.%I = $1', v_tab, v_col)
        into v_lin using v_uid;
      v_out := v_out || jsonb_build_object(v_tab, v_lin);
    end if;
  end loop;
  -- cadernos (0013), com as questões escolhidas à mão
  if to_regclass('public.cadernos') is not null and to_regclass('public.caderno_questoes') is not null then
    execute $q$
      select coalesce(jsonb_agg(to_jsonb(c) || jsonb_build_object('questoes',
               coalesce((select jsonb_agg(to_jsonb(cq) order by cq.posicao, cq.questao_id)
                           from public.caderno_questoes cq where cq.caderno_id = c.id), '[]'::jsonb))
             order by c.criado_em, c.id), '[]'::jsonb)
        from public.cadernos c where c.user_id = $1 $q$
      into v_lin using v_uid;
    v_out := v_out || jsonb_build_object('cadernos', v_lin);
  end if;
  -- simulados (0014), com as questões sorteadas e as respostas dadas
  if to_regclass('public.simulados') is not null and to_regclass('public.simulado_questoes') is not null then
    execute $q$
      select coalesce(jsonb_agg(to_jsonb(s) || jsonb_build_object('questoes',
               coalesce((select jsonb_agg(to_jsonb(sq) order by sq.ordem)
                           from public.simulado_questoes sq where sq.simulado_id = s.id), '[]'::jsonb))
             order by s.iniciado_em, s.id), '[]'::jsonb)
        from public.simulados s where s.user_id = $1 $q$
      into v_lin using v_uid;
    v_out := v_out || jsonb_build_object('simulados', v_lin);
  end if;
  return v_out;
end $$;
revoke all on function public.exportar_meus_dados() from public, anon;
grant execute on function public.exportar_meus_dados() to authenticated;
