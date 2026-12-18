-- =====================================================================
-- Fase 1 · Sprint 3 · Migração 0008 — painel administrativo v1 (somente aditiva)
-- Rodar DEPOIS da 0005 (denuncias, pode_moderar) e da 0006 (logs_auditoria,
-- registrar_auditoria). Pode rodar de novo sem perder dados. Não apaga
-- tabelas, colunas nem linhas.
--
-- O que faz (tudo por RPC security definer; a checagem de papel fica DENTRO
-- de cada função e devolve erro 42501 para quem não pode):
--  1. admin_denuncias(filtros, cursor, limite)     — fila de denúncias      (admin, editor, moderador)
--  2. admin_moderar_denuncia(id, status, resposta, situacao_questao)        (admin, editor, moderador)
--  3. admin_usuarios(busca, cursor, limite)        — contas, e-mail, papel  (só admin)
--  4. admin_definir_papel(usuario, papel)          — troca de papel         (só admin)
--     O último administrador não pode ser rebaixado.
--  5. admin_auditoria(filtros, cursor, limite)     — log de auditoria       (admin, suporte)
--  6. admin_indicadores()                          — números básicos        (só admin)
-- Toda ação que altera dados grava em logs_auditoria.
-- Paginação por chave (keyset): o cursor é opaco para o site (texto).
-- As permissões de coluna da 0005 em denuncias continuam como estão; o
-- painel usa só a RPC, que também registra a auditoria.
-- =====================================================================

-- índices de apoio (indicadores e filtros do log)
create index if not exists tentativas_criada_idx      on public.tentativas (criada_em);
create index if not exists logs_auditoria_acao_idx    on public.logs_auditoria (acao, id desc);
create index if not exists logs_auditoria_alvo_idx    on public.logs_auditoria (alvo);

-- ---------------------------------------------------------------------
-- Auxiliares internos (sem execute para o navegador)
-- ---------------------------------------------------------------------
-- papel de quem chama (null = sem login / sem perfil)
create or replace function public.admin_papel_atual() returns text
language sql stable security definer set search_path = '' as $$
  select coalesce((select papel from public.perfis where user_id = auth.uid()),
                  case when auth.uid() is null then null else 'estudante' end)
$$;
revoke all on function public.admin_papel_atual() from public, anon, authenticated;

-- aborta com 42501 se o papel de quem chama não estiver na lista
create or replace function public.admin_exigir(p_papeis text[]) returns text
language plpgsql stable security definer set search_path = '' as $$
declare v_p text := public.admin_papel_atual();
begin
  if v_p is null or not (v_p = any (p_papeis)) then
    raise exception 'Acesso negado: esta área é restrita à equipe.' using errcode = '42501';
  end if;
  return v_p;
end $$;
revoke all on function public.admin_exigir(text[]) from public, anon, authenticated;

-- limite de página entre 1 e 100
create or replace function public.admin_limite(p_limite int) returns int
language sql immutable set search_path = '' as $$
  select least(greatest(coalesce(p_limite, 20), 1), 100)
$$;
revoke all on function public.admin_limite(int) from public, anon, authenticated;

-- texto de busca para LIKE, com % e _ escapados
create or replace function public.admin_like(p_txt text) returns text
language sql immutable set search_path = '' as $$
  select '%' || replace(replace(replace(btrim(p_txt), '\', '\\'), '%', '\%'), '_', '\_') || '%'
$$;
revoke all on function public.admin_like(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 1) Fila de denúncias
-- p_filtros: {"status": "aberta"|"em_analise"|"resolvida"|"rejeitada",
--             "motivo": "...", "questao_id": "...", "ordem": "antigas"|"recentes"}
-- Cursor: id da última denúncia da página anterior.
-- O e-mail do autor e de quem moderou só aparece para administradores.
-- ---------------------------------------------------------------------
create or replace function public.admin_denuncias(
  p_filtros jsonb default '{}', p_cursor text default null, p_limite int default 20)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_papel  text := public.admin_exigir(array['admin','editor','moderador']);
  v_admin  boolean := v_papel = 'admin';
  v_f      jsonb := coalesce(p_filtros, '{}'::jsonb);
  v_status text := nullif(v_f->>'status', '');
  v_motivo text := nullif(v_f->>'motivo', '');
  v_qid    text := nullif(v_f->>'questao_id', '');
  v_rec    boolean := coalesce(v_f->>'ordem', 'antigas') = 'recentes';
  v_lim    int := public.admin_limite(p_limite);
  v_cur    bigint;
  v_itens  jsonb;
  v_n      int;
begin
  if jsonb_typeof(v_f) <> 'object' then raise exception 'Filtros inválidos.' using errcode = '22023'; end if;
  if v_status is not null and v_status not in ('aberta','em_analise','resolvida','rejeitada') then
    raise exception 'Status inválido.' using errcode = '22023';
  end if;
  if v_motivo is not null and v_motivo not in ('gabarito_errado','enunciado_errado','desatualizada','anulada','outro') then
    raise exception 'Motivo inválido.' using errcode = '22023';
  end if;
  begin v_cur := nullif(p_cursor, '')::bigint;
  exception when others then raise exception 'Cursor inválido.' using errcode = '22023'; end;

  select coalesce(jsonb_agg(x.item order by x.ord), '[]'::jsonb), count(*)
    into v_itens, v_n
  from (
    select d.ord, jsonb_build_object(
      'id', d.id, 'status', d.status, 'motivo', d.motivo, 'detalhe', d.detalhe, 'resposta', d.resposta,
      'criado_em', d.criado_em, 'resolvido_em', d.resolvido_em,
      'autor_email', case when v_admin then (select u.email from auth.users u where u.id = d.user_id) end,
      'resolvido_por_email', case when v_admin then (select u.email from auth.users u where u.id = d.resolvido_por) end,
      'questao', (select jsonb_build_object(
          'id', q.id, 'oficial', q.dono is null, 'tipo', q.tipo, 'area', q.area, 'banca', q.banca,
          'orgao', q.orgao, 'ano', q.ano, 'prova', q.prova, 'num', q.num, 'materia', q.materia,
          'ctx', q.ctx, 'enun', q.enun, 'alts', q.alts, 'gab', q.gab, 'situacao', q.situacao)
        from public.questoes q where q.id = d.questao_id),
      'outras_denuncias', (select count(*) from public.denuncias o
                            where o.questao_id = d.questao_id and o.id <> d.id),
      'historico', coalesce((select jsonb_agg(jsonb_build_object(
            'ocorrido_em', l.ocorrido_em, 'acao', l.acao, 'detalhes', l.detalhes,
            'ator_email', case when v_admin then (select u.email from auth.users u where u.id = l.ator) end)
            order by l.id)
          from public.logs_auditoria l where l.alvo = 'denuncia:' || d.id), '[]'::jsonb)
    ) as item
    from (
      select d0.*, row_number() over (order by case when v_rec then -d0.id else d0.id end) as ord
        from public.denuncias d0
       where (v_status is null or d0.status = v_status)
         and (v_motivo is null or d0.motivo = v_motivo)
         and (v_qid    is null or d0.questao_id = v_qid)
         and (v_cur is null or (case when v_rec then d0.id < v_cur else d0.id > v_cur end))
       order by case when v_rec then -d0.id else d0.id end
       limit v_lim
    ) d
  ) x;

  return jsonb_build_object(
    'itens', v_itens,
    'proximo', case when v_n = v_lim then (v_itens->(v_n - 1)->>'id') end,
    'contagem', (select coalesce(jsonb_object_agg(s, n), '{}'::jsonb)
                   from (select status as s, count(*) as n from public.denuncias group by status) c),
    'pode_ver_email', v_admin);
end $$;
revoke all on function public.admin_denuncias(jsonb, text, int) from public, anon;
grant execute on function public.admin_denuncias(jsonb, text, int) to authenticated;

-- ---------------------------------------------------------------------
-- 2) Moderar uma denúncia
-- p_status: em_analise | resolvida | rejeitada (rejeitar exige nota)
-- p_situacao_questao (opcional): nova situação da questão OFICIAL denunciada
--   (ativa | anulada | desatualizada | em_revisao — valores de questoes_situacao_ck)
-- ---------------------------------------------------------------------
create or replace function public.admin_moderar_denuncia(
  p_id bigint, p_status text, p_resposta text default null, p_situacao_questao text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid   uuid := auth.uid();
  v_d     public.denuncias%rowtype;
  v_resp  text;
  v_sit   text := nullif(btrim(coalesce(p_situacao_questao, '')), '');
  v_q     record;
begin
  perform public.admin_exigir(array['admin','editor','moderador']);
  if p_status is null or p_status not in ('em_analise','resolvida','rejeitada') then
    raise exception 'Status inválido: use em_analise, resolvida ou rejeitada.' using errcode = '22023';
  end if;
  if v_sit is not null and v_sit not in ('ativa','anulada','desatualizada','em_revisao') then
    raise exception 'Situação da questão inválida.' using errcode = '22023';
  end if;
  select * into v_d from public.denuncias where id = p_id for update;
  if not found then raise exception 'Denúncia não encontrada.' using errcode = 'P0002'; end if;
  v_resp := btrim(coalesce(p_resposta, v_d.resposta));
  if char_length(v_resp) > 1000 then
    raise exception 'A resposta pode ter no máximo 1.000 caracteres.' using errcode = '22001';
  end if;
  if p_status = 'rejeitada' and v_resp = '' then
    raise exception 'Para rejeitar, escreva uma resposta explicando o motivo.' using errcode = '22023';
  end if;

  begin
    update public.denuncias set status = p_status, resposta = v_resp where id = p_id;
  exception when unique_violation then
    raise exception 'O autor já tem outra denúncia em aberto para esta questão.' using errcode = '23505';
  end;
  perform public.registrar_auditoria('denuncia_moderada', 'denuncia:' || p_id,
    jsonb_build_object('questao_id', v_d.questao_id, 'status_anterior', v_d.status, 'status', p_status,
                       'resposta', v_resp), v_uid);

  if v_sit is not null then
    select id, dono, situacao into v_q from public.questoes where id = v_d.questao_id for update;
    if v_q.dono is not null then
      raise exception 'Só questões oficiais têm a situação alterada pela moderação.' using errcode = '22023';
    end if;
    if v_q.situacao is distinct from v_sit then
      update public.questoes set situacao = v_sit where id = v_q.id;
      perform public.registrar_auditoria('questao_situacao', 'questao:' || v_q.id,
        jsonb_build_object('situacao_anterior', v_q.situacao, 'situacao', v_sit, 'denuncia_id', p_id), v_uid);
      perform public.registrar_auditoria('denuncia_questao_marcada', 'denuncia:' || p_id,
        jsonb_build_object('questao_id', v_q.id, 'situacao_anterior', v_q.situacao, 'situacao', v_sit), v_uid);
    end if;
  end if;

  return (select jsonb_build_object('id', d.id, 'status', d.status, 'resposta', d.resposta,
                                    'resolvido_em', d.resolvido_em,
                                    'situacao_questao', (select situacao from public.questoes where id = d.questao_id))
            from public.denuncias d where d.id = p_id);
end $$;
revoke all on function public.admin_moderar_denuncia(bigint, text, text, text) from public, anon;
grant execute on function public.admin_moderar_denuncia(bigint, text, text, text) to authenticated;

-- ---------------------------------------------------------------------
-- 3) Usuários (só admin): e-mail, papel, criação, última atividade, respostas
-- Cursor: "<criado_em ISO>|<uuid>" da última linha (ordem: mais novos primeiro).
-- ---------------------------------------------------------------------
create or replace function public.admin_usuarios(
  p_busca text default null, p_cursor text default null, p_limite int default 20)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_lim   int := public.admin_limite(p_limite);
  v_busca text := nullif(btrim(coalesce(p_busca, '')), '');
  v_cts   timestamptz;
  v_cid   uuid;
  v_itens jsonb;
  v_n     int;
begin
  perform public.admin_exigir(array['admin']);
  if v_busca is not null and char_length(v_busca) > 200 then
    raise exception 'Busca longa demais.' using errcode = '22023';
  end if;
  if nullif(p_cursor, '') is not null then
    begin
      v_cts := split_part(p_cursor, '|', 1)::timestamptz;
      v_cid := split_part(p_cursor, '|', 2)::uuid;
    exception when others then raise exception 'Cursor inválido.' using errcode = '22023'; end;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'user_id', u.id, 'email', u.email, 'papel', coalesce(p.papel, 'estudante'),
           'criado_em', u.criado_em,
           'ultima_atividade', (select max(r.respondida_em) from public.respostas r where r.user_id = u.id),
           'tentativas', (select count(*) from public.tentativas t where t.user_id = u.id),
           'questoes_respondidas', (select count(*) from public.respostas r where r.user_id = u.id),
           'cursor', to_char(u.criado_em at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') || '|' || u.id)
         order by u.criado_em desc, u.id desc), '[]'::jsonb), count(*)
    into v_itens, v_n
  from (
    select x.id, x.email, coalesce(x.created_at, 'epoch'::timestamptz) as criado_em
      from auth.users x
     where (v_busca is null or x.email ilike public.admin_like(v_busca))
       and (v_cts is null or (coalesce(x.created_at, 'epoch'::timestamptz), x.id) < (v_cts, v_cid))
     order by coalesce(x.created_at, 'epoch'::timestamptz) desc, x.id desc
     limit v_lim
  ) u
  left join public.perfis p on p.user_id = u.id;

  return jsonb_build_object(
    'itens', v_itens,
    'proximo', case when v_n = v_lim then v_itens->(v_n - 1)->>'cursor' end,
    'admins', (select count(*) from public.perfis where papel = 'admin'));
end $$;
revoke all on function public.admin_usuarios(text, text, int) from public, anon;
grant execute on function public.admin_usuarios(text, text, int) to authenticated;

-- ---------------------------------------------------------------------
-- 4) Trocar o papel de uma conta (só admin). O último admin não sai.
-- ---------------------------------------------------------------------
create or replace function public.admin_definir_papel(p_user uuid, p_papel text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid   uuid := auth.uid();
  v_antes text;
begin
  perform public.admin_exigir(array['admin']);
  if p_papel is null or p_papel not in ('admin','editor','professor','moderador','suporte','estudante') then
    raise exception 'Papel inválido.' using errcode = '22023';
  end if;
  if p_user is null or not exists (select 1 from auth.users where id = p_user) then
    raise exception 'Usuário não encontrado.' using errcode = 'P0002';
  end if;
  -- serializa trocas de papel E exclusões de conta de admin (mesma trava que
  -- excluir_minha_conta usa na 0007): nenhuma combinação simultânea deixa o site sem admin
  perform pg_advisory_xact_lock(hashtext('excluir_admin'));
  insert into public.perfis (user_id) values (p_user) on conflict (user_id) do nothing;
  select papel into v_antes from public.perfis where user_id = p_user for update;
  if v_antes = p_papel then
    return jsonb_build_object('user_id', p_user, 'papel', p_papel, 'anterior', v_antes, 'alterado', false);
  end if;
  if v_antes = 'admin' and (select count(*) from public.perfis where papel = 'admin') <= 1 then
    raise exception 'Esta é a última conta de administrador. Promova outra conta antes de mudar este papel.'
      using errcode = 'P0001';
  end if;
  update public.perfis set papel = p_papel where user_id = p_user;
  perform public.registrar_auditoria('papel_alterado', 'usuario:' || p_user,
    jsonb_build_object('papel_anterior', v_antes, 'papel', p_papel), v_uid);
  return jsonb_build_object('user_id', p_user, 'papel', p_papel, 'anterior', v_antes, 'alterado', true);
end $$;
revoke all on function public.admin_definir_papel(uuid, text) from public, anon;
grant execute on function public.admin_definir_papel(uuid, text) to authenticated;

-- ---------------------------------------------------------------------
-- 5) Log de auditoria (admin e suporte)
-- p_filtros: {"acao": "...", "ator_email": "parte do e-mail", "de": "AAAA-MM-DD", "ate": "AAAA-MM-DD"}
-- ("ate" inclui o dia inteiro). Cursor: id da última linha (mais novos primeiro).
-- ---------------------------------------------------------------------
create or replace function public.admin_auditoria(
  p_filtros jsonb default '{}', p_cursor text default null, p_limite int default 50)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_f     jsonb := coalesce(p_filtros, '{}'::jsonb);
  v_acao  text := nullif(btrim(coalesce(v_f->>'acao', '')), '');
  v_email text := nullif(btrim(coalesce(v_f->>'ator_email', '')), '');
  v_de    timestamptz;
  v_ate   timestamptz;
  v_cur   bigint;
  v_lim   int := public.admin_limite(p_limite);
  v_itens jsonb;
  v_n     int;
begin
  perform public.admin_exigir(array['admin','suporte']);
  if jsonb_typeof(v_f) <> 'object' then raise exception 'Filtros inválidos.' using errcode = '22023'; end if;
  begin
    v_de  := nullif(v_f->>'de', '')::timestamptz;
    v_ate := nullif(v_f->>'ate', '')::timestamptz;
    if v_ate is not null and (v_f->>'ate') ~ '^\d{4}-\d{2}-\d{2}$' then v_ate := v_ate + interval '1 day'; end if;
    v_cur := nullif(p_cursor, '')::bigint;
  exception when others then raise exception 'Data ou cursor inválido.' using errcode = '22023'; end;

  select coalesce(jsonb_agg(jsonb_build_object(
           'id', l.id, 'ocorrido_em', l.ocorrido_em, 'acao', l.acao, 'alvo', l.alvo, 'detalhes', l.detalhes,
           'ator', l.ator, 'ator_email', (select u.email from auth.users u where u.id = l.ator))
         order by l.id desc), '[]'::jsonb), count(*)
    into v_itens, v_n
  from (
    select * from public.logs_auditoria l0
     where (v_acao is null or l0.acao = v_acao)
       and (v_email is null or l0.ator in (select u.id from auth.users u where u.email ilike public.admin_like(v_email)))
       and (v_de  is null or l0.ocorrido_em >= v_de)
       and (v_ate is null or l0.ocorrido_em <  v_ate)
       and (v_cur is null or l0.id < v_cur)
     order by l0.id desc
     limit v_lim
  ) l;

  return jsonb_build_object(
    'itens', v_itens,
    'proximo', case when v_n = v_lim then v_itens->(v_n - 1)->>'id' end,
    'acoes', coalesce((select jsonb_agg(a order by a) from (select distinct acao as a from public.logs_auditoria) s), '[]'::jsonb));
end $$;
revoke all on function public.admin_auditoria(jsonb, text, int) from public, anon;
grant execute on function public.admin_auditoria(jsonb, text, int) to authenticated;

-- ---------------------------------------------------------------------
-- 6) Indicadores básicos (só admin). Dias contados no fuso de Brasília.
-- "Ativo" = respondeu pelo menos uma questão (tabela tentativas) no período.
-- ---------------------------------------------------------------------
create or replace function public.admin_indicadores()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  perform public.admin_exigir(array['admin']);
  return jsonb_build_object(
    'gerado_em', now(),
    'usuarios_total', (select count(*) from auth.users),
    'novos_7d',  (select count(*) from auth.users where created_at > now() - interval '7 days'),
    'novos_30d', (select count(*) from auth.users where created_at > now() - interval '30 days'),
    'ativos_7d',  (select count(distinct user_id) from public.tentativas where criada_em > now() - interval '7 days'),
    'ativos_30d', (select count(distinct user_id) from public.tentativas where criada_em > now() - interval '30 days'),
    'denuncias_abertas',    (select count(*) from public.denuncias where status = 'aberta'),
    'denuncias_em_analise', (select count(*) from public.denuncias where status = 'em_analise'),
    'respostas_por_dia', (
      select jsonb_agg(jsonb_build_object('dia', g.dia, 'respostas', coalesce(c.n, 0)) order by g.dia)
        from (select (v_hoje - i) as dia from generate_series(0, 29) as i) g
        left join (select (criada_em at time zone 'America/Sao_Paulo')::date as dia, count(*) as n
                     from public.tentativas
                    where criada_em >= ((v_hoje - 29)::timestamp at time zone 'America/Sao_Paulo')
                    group by 1) c on c.dia = g.dia)
  );
end $$;
revoke all on function public.admin_indicadores() from public, anon;
grant execute on function public.admin_indicadores() to authenticated;
