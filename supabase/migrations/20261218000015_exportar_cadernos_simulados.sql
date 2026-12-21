-- =====================================================================
-- 20261218000015_exportar_cadernos_simulados.sql (Sprint 5)
-- exportar_meus_dados (corpo da 0011) passa a incluir os cadernos (0013)
-- e os simulados (0014) da conta, cada um com as suas questões.
--
--   cadernos:  [{ ...linha de cadernos, "questoes": [caderno_questoes] }]
--   simulados: [{ ...linha de simulados, "questoes": [simulado_questoes] }]
--
-- Cada bloco só entra se a tabela existir (to_regclass), então a função
-- funciona com ou sem a 0013/0014. Rode depois da 0011 (e de preferência
-- depois da 0013 e da 0014). Reexecutável.
-- =====================================================================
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
  foreach v_tab in array array['anotacoes', 'denuncias', 'assinaturas', 'uso_diario', 'uso_questoes_dia', 'revisoes'] loop
    v_col := public.coluna_dono_opcional(v_tab);
    if v_col is not null then
      execute format(
        'select coalesce(jsonb_agg(to_jsonb(t) - array[''resolvida_por'',''resolvido_por'',''moderador'',''moderador_id'',''revisor'',''revisor_id'',''concedido_por'']), ''[]''::jsonb)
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
