-- =====================================================================
-- Migração 0028 — limites contra abuso e permissões mínimas (auditoria de 24/12/2026)
-- Rodar DEPOIS da 0009 e da 0027. Pode rodar de novo. Não apaga dados.
-- Se rodar de novo a 0006 ou a 0009, rode a 0028 depois.
--
-- O que faz:
--  1. Tira do navegador permissões que o Supabase dá por padrão e o site não usa
--     (TRUNCATE ignora a RLS). Tabelas novas passam a nascer fechadas:
--     cada migração precisa dar o grant que quiser (todas já fazem isso).
--  2. Teto de segurança por dia em consumir_cota(): 2.000 questões oficiais novas e
--     40 simulados. Antes, uma conta comum baixava 1.000 gabaritos por pedido
--     em sincronizar_respostas_v2(). O que passar do teto fica pendente no aparelho.
--  3. Limite de tamanho nos campos das questões próprias que não tinham nenhum
--     (fonte, cargo, prova...) e total por conta: 20 MB em questões, 10 MB em anotações.
--  4. aceitar_termos() não escreve mais no log de auditoria sem limite.
-- =====================================================================

-- 1) Permissões mínimas ------------------------------------------------
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;
revoke insert, update, delete on public.imagens, public.desempenho_por_materia from anon, authenticated;
alter default privileges in schema public revoke all on tables    from anon, authenticated;
alter default privileges in schema public revoke all on sequences from anon, authenticated;
alter default privileges in schema public revoke all on functions from anon, authenticated;
-- (função nova ainda nasce com EXECUTE para PUBLIC, padrão do Postgres: a migração precisa do revoke)

-- 2) Teto diário -------------------------------------------------------
create or replace function public.consumir_cota(p_recurso text, p_quantidade integer DEFAULT 1)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $$
declare
  v_uid   uuid := auth.uid();
  v_dia   date := public.dia_cota();
  v_usado int;
  v_plano jsonb;
  v_lim   jsonb;
  v_max   int;
  v_teto  int;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  if p_recurso is null or p_recurso !~ '^[a-z][a-z0-9_]{1,62}$' then
    raise exception 'Recurso inválido.' using errcode = '22023';
  end if;
  if p_quantidade is null or p_quantidade not between 1 and 1000 then
    raise exception 'Quantidade inválida.' using errcode = '22023';
  end if;
  insert into public.uso_diario as u (user_id, dia, recurso, quantidade)
  values (v_uid, v_dia, p_recurso, p_quantidade)
  on conflict (user_id, dia, recurso) do update set quantidade = u.quantidade + excluded.quantidade
  returning quantidade into v_usado;
  -- 0028: teto de segurança por dia, igual para todos os planos e também no beta. Fica muito
  -- acima do uso de uma pessoa; existe para uma conta não copiar o banco de gabaritos por robô.
  v_teto := case p_recurso when 'questoes_por_dia' then 2000 when 'simulados_por_mes' then 40 end;
  if v_usado > v_teto and not public.sem_limite_equipe(v_uid) then
    raise exception 'limite_plano: % — teto de segurança de % por dia. Tente de novo amanhã.', p_recurso, v_teto
      using errcode = 'P0001', hint = jsonb_build_object('recurso', p_recurso, 'limite', v_teto, 'teto', true)::text;
  end if;
  if p_recurso like '%\_por\_mes' then
    select coalesce(sum(quantidade), 0) into v_usado from public.uso_diario
     where user_id = v_uid and recurso = p_recurso and dia >= date_trunc('month', v_dia)::date;
  end if;

  if not public.cobranca_ativa() or public.sem_limite_equipe(v_uid) then
    return jsonb_build_object('recurso', p_recurso, 'usado', v_usado, 'limite', null, 'ilimitado', true);
  end if;
  v_plano := public.plano_vigente(v_uid);
  v_lim := v_plano->'limites'->p_recurso;
  if v_lim is null or jsonb_typeof(v_lim) <> 'number' or (v_lim)::numeric < 0 then
    return jsonb_build_object('recurso', p_recurso, 'usado', v_usado, 'limite', null, 'ilimitado', true);
  end if;
  v_max := (v_lim)::numeric::int;
  if v_usado > v_max then
    raise exception 'limite_plano: % — limite de % no plano %.', p_recurso, v_max, v_plano->>'nome'
      using errcode = 'P0001',
            hint = jsonb_build_object('recurso', p_recurso, 'limite', v_max, 'plano', v_plano->>'plano')::text;
  end if;
  return jsonb_build_object('recurso', p_recurso, 'usado', v_usado, 'limite', v_max, 'ilimitado', false);
end $$;
revoke all on function public.consumir_cota(text, int) from public, anon, authenticated;

-- 3) Tamanhos ----------------------------------------------------------
-- NOT VALID: vale para linhas novas e alteradas, sem travar a migração por linhas antigas
do $$ begin
  alter table public.questoes add constraint questoes_usuario_campos_ck
    check (src = 'oficial' or (octet_length(id) <= 200 and pg_column_size(img) <= 4096
           and octet_length(area) + octet_length(gab) + octet_length(coalesce(banca, '')) + octet_length(coalesce(orgao, ''))
             + octet_length(coalesce(cargo, '')) + octet_length(coalesce(prova, '')) + octet_length(coalesce(num, ''))
             + octet_length(coalesce(materia, '')) + octet_length(coalesce(fonte, '')) <= 16384)) not valid;
exception when duplicate_object then null; end $$;

-- Confere o total uma vez por comando (não por linha). Só barra quem ainda está crescendo:
-- apagar, ou alterar sem aumentar, funciona mesmo em conta que já passou do total. A trava por conta impede dois pedidos juntos de passar do total.
create or replace function public.limitar_total_questoes() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_dono uuid;
begin
  for v_dono in select distinct n.dono from novas n where n.dono is not null order by 1 loop
    if tg_op = 'UPDATE' then   -- if separado: "antigas" só existe no gatilho de update
      if (select sum(pg_column_size(n.enun)::bigint + pg_column_size(n.id) + pg_column_size(n.area) + pg_column_size(n.gab) + pg_column_size(n.img)
                 + coalesce(pg_column_size(n.ctx), 0) + coalesce(pg_column_size(n.alts), 0) + coalesce(pg_column_size(n.obs), 0) + coalesce(pg_column_size(n.fonte), 0)
                 + coalesce(pg_column_size(n.cargo), 0) + coalesce(pg_column_size(n.prova), 0) + coalesce(pg_column_size(n.num), 0) + coalesce(pg_column_size(n.materia), 0)
                 + coalesce(pg_column_size(n.banca), 0) + coalesce(pg_column_size(n.orgao), 0)) from novas n where n.dono = v_dono)
        <= (select sum(pg_column_size(v.enun)::bigint + pg_column_size(v.id) + pg_column_size(v.area) + pg_column_size(v.gab) + pg_column_size(v.img)
                 + coalesce(pg_column_size(v.ctx), 0) + coalesce(pg_column_size(v.alts), 0) + coalesce(pg_column_size(v.obs), 0) + coalesce(pg_column_size(v.fonte), 0)
                 + coalesce(pg_column_size(v.cargo), 0) + coalesce(pg_column_size(v.prova), 0) + coalesce(pg_column_size(v.num), 0) + coalesce(pg_column_size(v.materia), 0)
                 + coalesce(pg_column_size(v.banca), 0) + coalesce(pg_column_size(v.orgao), 0)) from antigas v where v.dono = v_dono) then continue; end if;
    end if;
    perform pg_advisory_xact_lock(hashtextextended('total_questoes:' || v_dono::text, 0));
    if (select sum(pg_column_size(q.enun)::bigint + pg_column_size(q.id) + pg_column_size(q.area) + pg_column_size(q.gab) + pg_column_size(q.img)
                 + coalesce(pg_column_size(q.ctx), 0) + coalesce(pg_column_size(q.alts), 0) + coalesce(pg_column_size(q.obs), 0) + coalesce(pg_column_size(q.fonte), 0)
                 + coalesce(pg_column_size(q.cargo), 0) + coalesce(pg_column_size(q.prova), 0) + coalesce(pg_column_size(q.num), 0) + coalesce(pg_column_size(q.materia), 0)
                 + coalesce(pg_column_size(q.banca), 0) + coalesce(pg_column_size(q.orgao), 0))
          from public.questoes q where q.dono = v_dono) > 20971520 then
      raise exception 'Suas questões passaram de 20 MB no total. Apague algumas para adicionar outras.' using errcode = 'P0001';
    end if;
  end loop;
  return null;
end $$;
revoke all on function public.limitar_total_questoes() from public, anon, authenticated;
drop trigger if exists questoes_total_ins on public.questoes;
create trigger questoes_total_ins after insert on public.questoes
  referencing new table as novas for each statement execute function public.limitar_total_questoes();
drop trigger if exists questoes_total_upd on public.questoes;
create trigger questoes_total_upd after update on public.questoes
  referencing old table as antigas new table as novas for each statement execute function public.limitar_total_questoes();

create or replace function public.limitar_total_anotacoes() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_dono uuid;
begin
  for v_dono in select distinct n.user_id from novas n order by 1 loop
    if tg_op = 'UPDATE' then   -- if separado: "antigas" só existe no gatilho de update
      if (select sum(pg_column_size(n.texto)::bigint) from novas n where n.user_id = v_dono)
        <= (select sum(pg_column_size(v.texto)::bigint) from antigas v where v.user_id = v_dono) then continue; end if;
    end if;
    perform pg_advisory_xact_lock(hashtextextended('total_anotacoes:' || v_dono::text, 0));
    if (select sum(pg_column_size(a.texto)::bigint) from public.anotacoes a where a.user_id = v_dono) > 10485760 then
      raise exception 'Suas anotações passaram de 10 MB no total. Apague algumas para adicionar outras.' using errcode = 'P0001';
    end if;
  end loop;
  return null;
end $$;
revoke all on function public.limitar_total_anotacoes() from public, anon, authenticated;
drop trigger if exists anotacoes_total_ins on public.anotacoes;
create trigger anotacoes_total_ins after insert on public.anotacoes
  referencing new table as novas for each statement execute function public.limitar_total_anotacoes();
drop trigger if exists anotacoes_total_upd on public.anotacoes;
create trigger anotacoes_total_upd after update on public.anotacoes
  referencing old table as antigas new table as novas for each statement execute function public.limitar_total_anotacoes();

-- 4) Aceite dos termos -------------------------------------------------
create or replace function public.aceitar_termos(p_versao text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $$
declare v_uid uuid := auth.uid(); v_v text := btrim(coalesce(p_versao, '')); v_em timestamptz := now(); v_antes timestamptz; v_n int;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  if char_length(v_v) not between 1 and 64 then
    raise exception 'Versão dos termos inválida.' using errcode = '22023';
  end if;
  insert into public.perfis (user_id) values (v_uid) on conflict (user_id) do nothing;
  -- 0028: aceitar de novo a mesma versão não muda nada nem escreve no log; trocar de versão, até 20 por dia
  select aceitou_termos_em into v_antes from public.perfis where user_id = v_uid and versao_termos = v_v and aceitou_termos_em is not null;
  if found then return json_build_object('versao_termos', v_v, 'aceitou_termos_em', v_antes); end if;
  insert into public.uso_diario as u (user_id, dia, recurso, quantidade) values (v_uid, public.dia_cota(), 'termos_aceitos', 1)
  on conflict (user_id, dia, recurso) do update set quantidade = u.quantidade + 1 where u.quantidade < 20
  returning quantidade into v_n;
  if v_n is null then raise exception 'Muitos aceites em um dia. Tente de novo amanhã.' using errcode = 'P0001'; end if;
  update public.perfis set aceitou_termos_em = v_em, versao_termos = v_v where user_id = v_uid;
  perform public.registrar_auditoria('termos_aceitos', null, jsonb_build_object('versao', v_v), v_uid);
  return json_build_object('versao_termos', v_v, 'aceitou_termos_em', v_em);
end $$;
revoke all on function public.aceitar_termos(text) from public, anon;
grant execute on function public.aceitar_termos(text) to authenticated;
