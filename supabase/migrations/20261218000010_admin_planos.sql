-- =====================================================================
-- Fase 1 · Sprint 4 · Migração 0010 — painel: assinaturas de uma conta
-- (somente aditiva; pode rodar de novo). Rodar DEPOIS da 0008 e da 0009.
--
-- O que faz:
--  1. admin_assinaturas_usuario(p_user): para a aba "Planos e cobrança" do
--     painel (admin.html), devolve a conta (e-mail, papel), o plano vigente
--     calculado do mesmo jeito que a cota (plano_vigente da 0009), se a conta
--     é da equipe (sem limite) e as últimas 20 assinaturas, mais recentes
--     primeiro, com o e-mail de quem concedeu. Só administradores (42501).
--     Só leitura: não grava auditoria (as concessões já são auditadas pela
--     admin_conceder_plano da 0009).
-- =====================================================================

create or replace function public.admin_assinaturas_usuario(p_user uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_email text; v_papel text;
begin
  if not public.tem_papel('admin') then
    raise exception 'Só administradores.' using errcode = '42501';
  end if;
  select u.email into v_email from auth.users u where u.id = p_user;
  if not found then
    raise exception 'Conta não encontrada.' using errcode = 'P0002';
  end if;
  select p.papel into v_papel from public.perfis p where p.user_id = p_user;
  return jsonb_build_object(
    'usuario', jsonb_build_object('id', p_user, 'email', v_email, 'papel', coalesce(v_papel, 'estudante')),
    'vigente', public.plano_vigente(p_user),
    'equipe_sem_limite', public.sem_limite_equipe(p_user),
    'assinaturas', coalesce((
      select jsonb_agg(x.j order by x.criado_em desc, x.id desc) from (
        select a.id, a.criado_em, jsonb_build_object(
                 'id', a.id, 'plano_id', a.plano_id, 'plano_nome', pl.nome,
                 'status', a.status, 'origem', a.origem, 'inicio', a.inicio, 'fim', a.fim,
                 'observacao', a.observacao, 'criado_em', a.criado_em,
                 'concedido_por_email', cu.email,
                 'vigente', a.status in ('ativa', 'em_teste') and a.inicio <= now()
                            and (a.fim is null or a.fim > now())) as j
          from public.assinaturas a
          left join public.planos pl on pl.id = a.plano_id
          left join auth.users cu on cu.id = a.concedido_por
         where a.user_id = p_user
         order by a.criado_em desc, a.id desc
         limit 20) x), '[]'::jsonb));
end $$;
revoke all on function public.admin_assinaturas_usuario(uuid) from public, anon;
grant execute on function public.admin_assinaturas_usuario(uuid) to authenticated;
