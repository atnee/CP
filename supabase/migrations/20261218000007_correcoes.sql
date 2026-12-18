-- =====================================================================
-- Fase 1 · Sprint 3 · Migração 0007 — correções (somente aditiva)
-- Rodar DEPOIS da 0006. Pode rodar de novo sem perder dados.
--
-- O que faz:
--  1. excluir_minha_conta(p_confirmacao, p_motivo): mesma assinatura e mesmo
--     comportamento da 0006, mas a verificação "único administrador" passa a
--     tomar uma trava de transação (pg_advisory_xact_lock) antes de contar os
--     admins. Assim duas exclusões simultâneas de admins não deixam o sistema
--     sem nenhum administrador.
--  2. RPC detalhes_questao(p_id): gabarito e comentário (obs) de UMA questão,
--     só se quem chama já respondeu a questão ou é o dono dela (mesma regra da
--     buscar_questoes). O app chama logo depois de responder, para mostrar o
--     comentário sem baixar a página de novo. Questão não liberada, rascunho
--     ou inexistente: nenhuma linha.
-- =====================================================================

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
-- 2) RPC detalhes_questao
-- ---------------------------------------------------------------------
create or replace function public.detalhes_questao(p_id text)
returns table (id text, gab text, obs text)
language sql stable security definer set search_path = '' as $$
  select q.id, q.gab, q.obs
    from public.questoes q
   where q.id = p_id
     and (select auth.uid()) is not null
     and ((q.dono is null and q.situacao not in ('rascunho', 'em_revisao')) or q.dono = (select auth.uid()))
     and (q.dono = (select auth.uid())
          or exists (select 1 from public.respostas r
                      where r.user_id = (select auth.uid()) and r.questao_id = q.id))
$$;
revoke all on function public.detalhes_questao(text) from public, anon;
grant execute on function public.detalhes_questao(text) to authenticated;
