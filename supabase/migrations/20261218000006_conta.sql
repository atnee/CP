-- =====================================================================
-- Fase 1 · Sprint 2 · Migração 0006 — conta e LGPD (somente aditiva)
-- Rodar DEPOIS da 0002 (perfis, tem_papel). Pode rodar de novo sem perder
-- dados. Não depende das migrações 0004 (busca) e 0005 (anotações,
-- denúncias): as tabelas opcionais são lidas com to_regclass + SQL dinâmico.
--
-- O que faz:
--  1. perfis.aceitou_termos_em / perfis.versao_termos + RPC aceitar_termos().
--  2. logs_auditoria (só admin/suporte leem; ninguém grava direto) e o
--     auxiliar interno registrar_auditoria().
--  3. exclusoes_conta: registro ANÔNIMO de cada conta excluída (sem id, sem
--     e-mail), só para estatística/prestação de contas.
--  4. RPC exportar_meus_dados(): tudo o que é do usuário, em JSON (art. 18,
--     II e V, da LGPD).
--  5. RPC excluir_minha_conta('EXCLUIR'): apaga a conta e todos os dados
--     ligados a ela (art. 18, VI).
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) Aceite dos termos
-- ---------------------------------------------------------------------
alter table public.perfis add column if not exists aceitou_termos_em timestamptz;
alter table public.perfis add column if not exists versao_termos     text;
do $$ begin
  alter table public.perfis add constraint perfis_versao_termos_ck
    check (versao_termos is null or char_length(versao_termos) between 1 and 64);
exception when duplicate_object then null; end $$;
-- (perfis continua só leitura para o navegador: grant select da 0002)

-- ---------------------------------------------------------------------
-- 2) Log de auditoria
-- ator sem chave estrangeira de propósito: o registro sobrevive à exclusão
-- da conta. Nenhum cliente grava aqui; só funções security definer.
-- ---------------------------------------------------------------------
create table if not exists public.logs_auditoria (
  id          bigserial primary key,
  ocorrido_em timestamptz not null default now(),
  ator        uuid,
  acao        text not null check (char_length(acao) between 1 and 100),
  alvo        text,
  detalhes    jsonb not null default '{}'::jsonb
);
create index if not exists logs_auditoria_ocorrido_idx on public.logs_auditoria (ocorrido_em desc);
create index if not exists logs_auditoria_ator_idx     on public.logs_auditoria (ator);
alter table public.logs_auditoria enable row level security;
drop policy if exists "equipe le auditoria" on public.logs_auditoria;
create policy "equipe le auditoria" on public.logs_auditoria for select to authenticated
  using (public.tem_papel('admin') or public.tem_papel('suporte'));
revoke all on public.logs_auditoria from public, anon, authenticated;
grant select on public.logs_auditoria to authenticated;   -- filtrado pela política acima
revoke all on sequence public.logs_auditoria_id_seq from public, anon, authenticated;

create or replace function public.registrar_auditoria(
  p_acao text, p_alvo text default null, p_detalhes jsonb default '{}'::jsonb, p_ator uuid default null)
returns bigint language plpgsql security definer set search_path = '' as $$
declare v_id bigint;
begin
  insert into public.logs_auditoria (ator, acao, alvo, detalhes)
  values (p_ator, p_acao, p_alvo, coalesce(p_detalhes, '{}'::jsonb))
  returning id into v_id;
  return v_id;
end $$;
-- só uso interno (outras funções security definer do dono do banco)
revoke all on function public.registrar_auditoria(text, text, jsonb, uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 3) Registro anônimo de exclusões
-- ---------------------------------------------------------------------
create table if not exists public.exclusoes_conta (
  id          bigint generated always as identity primary key,
  excluida_em timestamptz not null default now(),
  motivo      text check (motivo is null or char_length(motivo) <= 500)
);
alter table public.exclusoes_conta enable row level security;
drop policy if exists "equipe le exclusoes" on public.exclusoes_conta;
create policy "equipe le exclusoes" on public.exclusoes_conta for select to authenticated
  using (public.tem_papel('admin') or public.tem_papel('suporte'));
revoke all on public.exclusoes_conta from public, anon, authenticated;
grant select on public.exclusoes_conta to authenticated;

-- ---------------------------------------------------------------------
-- RPC aceitar_termos
-- ---------------------------------------------------------------------
create or replace function public.aceitar_termos(p_versao text)
returns json language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_v text := btrim(coalesce(p_versao, '')); v_em timestamptz := now();
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  if char_length(v_v) not between 1 and 64 then
    raise exception 'Versão dos termos inválida.' using errcode = '22023';
  end if;
  insert into public.perfis (user_id) values (v_uid) on conflict (user_id) do nothing;
  update public.perfis set aceitou_termos_em = v_em, versao_termos = v_v where user_id = v_uid;
  perform public.registrar_auditoria('termos_aceitos', null, jsonb_build_object('versao', v_v), v_uid);
  return json_build_object('versao_termos', v_v, 'aceitou_termos_em', v_em);
end $$;
revoke all on function public.aceitar_termos(text) from public, anon;
grant execute on function public.aceitar_termos(text) to authenticated;

-- ---------------------------------------------------------------------
-- Auxiliar: coluna "dona" de uma tabela opcional (anotacoes, denuncias...)
-- Devolve o primeiro nome que existir, ou null se a tabela não existir.
-- ---------------------------------------------------------------------
create or replace function public.coluna_dono_opcional(p_tabela text)
returns text language sql stable security definer set search_path = '' as $$
  select c.column_name::text
    from information_schema.columns c
   where c.table_schema = 'public' and c.table_name = p_tabela
     and c.column_name in ('user_id', 'autor', 'autor_id', 'usuario_id', 'dono')
     and to_regclass('public.' || quote_ident(p_tabela)) is not null
   order by array_position(array['user_id','autor','autor_id','usuario_id','dono'], c.column_name::text)
   limit 1
$$;
revoke all on function public.coluna_dono_opcional(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 4) RPC exportar_meus_dados — só dados de quem chama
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
  foreach v_tab in array array['anotacoes', 'denuncias'] loop
    v_col := public.coluna_dono_opcional(v_tab);
    if v_col is not null then
      execute format(
        'select coalesce(jsonb_agg(to_jsonb(t) - array[''resolvida_por'',''resolvido_por'',''moderador'',''moderador_id'',''revisor'',''revisor_id'']), ''[]''::jsonb)
           from public.%I t where t.%I = $1', v_tab, v_col)
        into v_lin using v_uid;
      v_out := v_out || jsonb_build_object(v_tab, v_lin);
    end if;
  end loop;
  return v_out;
end $$;
revoke all on function public.exportar_meus_dados() from public, anon;
grant execute on function public.exportar_meus_dados() to authenticated;

-- ---------------------------------------------------------------------
-- 5) RPC excluir_minha_conta
-- Apagar de auth.users dentro de uma função security definer funciona no
-- Supabase porque a função pertence ao usuário "postgres" (dono das
-- migrações), que tem permissão em auth.users; as tabelas internas do
-- Supabase (auth.identities, auth.sessions, ...) apagam em cascata.
-- Todas as tabelas de usuário deste projeto têm "on delete cascade" para
-- auth.users (questoes.dono, respostas, estado_usuario, perfis, tentativas,
-- favoritos — conferido em supabase/tests/04_conta_test.sql). Por garantia,
-- qualquer chave estrangeira para auth.users SEM cascata (de migrações
-- futuras) é tratada antes: coluna que aceita nulo vira nulo; senão a linha
-- é apagada. Tudo numa transação: se algo falhar, nada é apagado.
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
