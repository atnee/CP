-- =====================================================================
-- Fase 2 · Sprint 8 · Migração 0025 — lista de assinaturas no painel (B-091)
-- Rodar DEPOIS da 0009 e da 0016. Não altera dados; pode rodar de novo.
--
-- admin_assinaturas(filtros, cursor, limite): todas as assinaturas, das mais
-- novas para as mais antigas, para admin e suporte (42501 para os demais).
--   p_filtros: {"busca": "parte do e-mail", "plano": id, "origem": manual|cortesia|provedor,
--               "situacao": vigente|vencendo|inadimplente|encerrada}
-- "vigente" = vale agora, pela mesma regra da cota. "vencendo" = vigente, com fim
-- nos próximos 7 dias e que não vai renovar sozinha. Assinatura "ativa" com data
-- de fim passada aparece como expirada. O resumo não depende dos filtros.
--
-- admin_encerrar_assinatura(id): só admin. Encerra aquela assinatura, e só se ela
-- ainda for a vigente: uma lista velha na tela não derruba a que veio depois.
-- =====================================================================
create or replace function public.admin_assinaturas(
  p_filtros jsonb default '{}', p_cursor text default null, p_limite int default 25)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  f       jsonb := coalesce(p_filtros, '{}'::jsonb);
  v_busca text; v_plano text; v_origem text; v_sit text;
  v_lim   int := public.admin_limite(p_limite);
  v_cur   bigint;
  v_itens jsonb; v_n int; v_total int; v_res jsonb;
begin
  perform public.admin_exigir(array['admin', 'suporte']);
  if jsonb_typeof(f) <> 'object' then raise exception 'Filtros inválidos.' using errcode = '22023'; end if;
  v_busca  := nullif(btrim(coalesce(f ->> 'busca', '')), '');
  v_plano  := nullif(f ->> 'plano', '');
  v_origem := nullif(f ->> 'origem', '');
  v_sit    := nullif(f ->> 'situacao', '');
  if char_length(v_busca) > 200 or coalesce(v_origem, 'manual') not in ('manual', 'cortesia', 'provedor')
     or coalesce(v_sit, 'vigente') not in ('vigente', 'vencendo', 'inadimplente', 'encerrada') then
    raise exception 'Filtro inválido.' using errcode = '22023';
  end if;
  if nullif(p_cursor, '') is not null and p_cursor !~ '^\d{1,18}$' then raise exception 'Cursor inválido.' using errcode = '22023'; end if;
  v_cur := nullif(p_cursor, '')::bigint;

  with base as materialized (
    select a.*, u.email,
           (a.status in ('ativa', 'em_teste') and a.inicio <= now() and (a.fim is null or a.fim > now())) as vigente,
           (a.origem = 'provedor' and a.cancelada_em is null and a.status in ('ativa', 'inadimplente')) as renova
      from public.assinaturas a join auth.users u on u.id = a.user_id
  ), marcada as materialized (
    select b.*, (b.vigente and not b.renova and b.fim is not null and b.fim <= now() + interval '7 days') as vencendo,
           case when b.status in ('ativa', 'em_teste') and b.fim <= now() then 'expirada' else b.status end as situacao
      from base b
  ), filtrada as materialized (
    select m.* from marcada m
     where (v_busca is null or m.email ilike public.admin_like(v_busca))
       and (v_plano is null or m.plano_id = v_plano)
       and (v_origem is null or m.origem = v_origem)
       and (v_sit is null or case v_sit when 'vigente' then m.vigente when 'vencendo' then m.vencendo
              when 'inadimplente' then m.situacao = 'inadimplente' else m.situacao in ('cancelada', 'expirada') end)
  ), pagina as (
    select x.* from filtrada x where v_cur is null or x.id < v_cur order by x.id desc limit v_lim
  )
  select (select count(*) from filtrada), (select count(*) from pagina),
         coalesce((select jsonb_agg(jsonb_build_object(
           'id', p.id, 'user_id', p.user_id, 'email', p.email, 'plano_id', p.plano_id, 'plano_nome', pl.nome,
           'situacao', p.situacao, 'vigente', p.vigente, 'vencendo', p.vencendo, 'renova', p.renova,
           'origem', p.origem, 'ciclo', p.ciclo, 'inicio', p.inicio, 'fim', p.fim, 'cancelada_em', p.cancelada_em,
           'inadimplente_desde', p.inadimplente_desde, 'observacao', p.observacao,
           'concedido_por_email', (select c.email from auth.users c where c.id = p.concedido_por)) order by p.id desc)
           from pagina p left join public.planos pl on pl.id = p.plano_id), '[]'::jsonb),
         jsonb_build_object(
           'vigentes', (select count(*) from marcada m where m.vigente),
           'pagas', (select count(*) from marcada m where m.vigente and m.origem = 'provedor'),
           'vencendo', (select count(*) from marcada m where m.vencendo),
           'inadimplentes', (select count(*) from marcada m where m.situacao = 'inadimplente'))
    into v_total, v_n, v_itens, v_res;

  return jsonb_build_object('itens', v_itens, 'total', v_total, 'resumo', v_res,
    'planos', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'nome', p.nome) order by p.ordem, p.id), '[]'::jsonb) from public.planos p),
    'proximo', case when v_n = v_lim then v_itens -> (v_n - 1) ->> 'id' end);
end $$;
revoke all on function public.admin_assinaturas(jsonb, text, int) from public, anon;
grant execute on function public.admin_assinaturas(jsonb, text, int) to authenticated;

create or replace function public.admin_encerrar_assinatura(p_id bigint)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_user uuid;
begin
  perform public.admin_exigir(array['admin']);
  select a.user_id into v_user from public.assinaturas a where a.id = p_id;
  if v_user is null then raise exception 'Assinatura não encontrada.' using errcode = 'P0002'; end if;
  perform public.pagamento_travar_conta(v_user);   -- a mesma trava de quem concede ou recebe pagamento
  if not exists (select 1 from public.assinaturas a where a.id = p_id and a.status in ('ativa', 'em_teste')
                  and a.origem <> 'provedor' and a.inicio <= now() and (a.fim is null or a.fim > now())) then
    raise exception 'Esta assinatura não está mais vigente ou é paga. Atualize a lista.' using errcode = 'P0001';
  end if;
  return public.admin_conceder_plano(v_user, 'gratis', null, 'manual', null);
end $$;
revoke all on function public.admin_encerrar_assinatura(bigint) from public, anon;
grant execute on function public.admin_encerrar_assinatura(bigint) to authenticated;
