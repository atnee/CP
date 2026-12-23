-- =====================================================================
-- Fase 2 · Sprint 8 · Migração 0026 — registro de erros do site (B-110)
-- Rodar DEPOIS da 0008 e da 0009. Pode rodar de novo sem perder dados.
--
-- O site avisa o banco quando algo quebra no navegador e o admin vê a lista no
-- painel (aba Erros). Erros iguais viram uma linha só, com contagem.
--
-- Privacidade: a linha NÃO guarda quem teve o erro. E-mails, códigos longos e
-- identificadores são trocados por marcas antes de gravar.
-- Limites: 20 avisos por conta por dia (contados em uso_diario), 500 erros
-- diferentes no total, 90 dias sem repetir = apagado.
-- =====================================================================
create table if not exists public.erros_app (
  assinatura   text primary key,             -- resumo de página + local + mensagem
  pagina       text not null check (pagina in ('app', 'painel')),
  mensagem     text not null check (char_length(mensagem) <= 300),
  local        text not null default '' check (char_length(local) <= 200),
  navegador    text not null default '' check (char_length(navegador) <= 60),   -- da última vez
  ocorrencias  int not null default 1,
  primeira_em  timestamptz not null default now(),
  ultima_em    timestamptz not null default now(),
  resolvido_em timestamptz,
  reaberto_em  timestamptz                   -- voltou a acontecer depois de resolvido
);
create index if not exists erros_app_ultima_idx on public.erros_app (ultima_em desc);
alter table public.erros_app enable row level security;   -- sem política: só pelas RPCs
revoke all on public.erros_app from public, anon, authenticated;

create or replace function public.erro_limpar(p text, p_max int) returns text
language sql immutable set search_path = '' as $$
  select left(btrim(regexp_replace(regexp_replace(regexp_replace(regexp_replace(left(coalesce(p, ''), 2000),
    '[^\s@<>"'']+@[^\s@<>"'']+', '[e-mail]', 'g'),
    '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', '[id]', 'gi'),
    '[A-Za-z0-9_\-.]{32,}', '[código]', 'g'),
    '\s+', ' ', 'g')), p_max)
$$;
revoke all on function public.erro_limpar(text, int) from public, anon, authenticated;

-- Nunca falha por causa do conteúdo: devolve true se gravou.
-- Apaga o que passou de 90 dias sem repetir. Roda a cada aviso e a cada abertura da aba
-- Erros; se o projeto tiver o pg_cron ligado, também todo dia (fim do arquivo).
create or replace function public.erros_expirar() returns void
language sql security definer set search_path = '' as $$
  delete from public.erros_app where assinatura in (
    select e.assinatura from public.erros_app e where e.ultima_em < now() - interval '90 days' for update skip locked)
$$;
revoke all on function public.erros_expirar() from public, anon, authenticated;

create or replace function public.registrar_erro(p_pagina text, p_mensagem text, p_local text default '', p_navegador text default '')
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_msg text; v_loc text; v_nav text; v_ass text; v_n int;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  perform public.erros_expirar();
  v_msg := public.erro_limpar(p_mensagem, 300);
  v_loc := public.erro_limpar(p_local, 200);
  v_nav := public.erro_limpar(p_navegador, 60);
  if v_msg = '' or p_pagina is null or p_pagina not in ('app', 'painel') then return false; end if;
  insert into public.uso_diario as u (user_id, dia, recurso, quantidade) values (v_uid, public.dia_cota(), 'erros_enviados', 1)
  on conflict (user_id, dia, recurso) do update set quantidade = u.quantidade + 1 where u.quantidade < 20
  returning quantidade into v_n;
  if v_n is null then return false; end if;   -- limite do dia

  -- números mudam de um caso para outro (ids, posições na lista): não separam erros
  v_ass := pg_catalog.md5(p_pagina || '|' || v_loc || '|' || regexp_replace(v_msg, '\d+', '#', 'g'));
  update public.erros_app e set ocorrencias = e.ocorrencias + 1, ultima_em = now(), navegador = v_nav, mensagem = v_msg,
         reaberto_em = case when e.resolvido_em is not null then now() else e.reaberto_em end, resolvido_em = null
   where e.assinatura = v_ass;
  if found then return true; end if;

  perform pg_advisory_xact_lock(hashtext('erros_app'));
  if (select count(*) from public.erros_app) >= 500 then return false; end if;
  insert into public.erros_app as e (assinatura, pagina, mensagem, local, navegador) values (v_ass, p_pagina, v_msg, v_loc, v_nav)
  on conflict (assinatura) do update set ocorrencias = e.ocorrencias + 1, ultima_em = now();
  return true;
end $$;
revoke all on function public.registrar_erro(text, text, text, text) from public, anon;
grant execute on function public.registrar_erro(text, text, text, text) to authenticated;

create or replace function public.admin_erros(p_situacao text default 'abertos', p_limite int default 50)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
  perform public.admin_exigir(array['admin']);
  perform public.erros_expirar();
  if p_situacao is null or p_situacao not in ('abertos', 'resolvidos') then raise exception 'Situação inválida.' using errcode = '22023'; end if;
  return jsonb_build_object(
    'abertos', (select count(*) from public.erros_app where resolvido_em is null),
    'resolvidos', (select count(*) from public.erros_app where resolvido_em is not null),
    'ultimas_24h', (select count(*) from public.erros_app where ultima_em > now() - interval '24 hours'),
    'itens', coalesce((select jsonb_agg(to_jsonb(x) order by x.ultima_em desc, x.assinatura) from (
      select e.* from public.erros_app e where (e.resolvido_em is null) = (p_situacao = 'abertos')
       order by e.ultima_em desc, e.assinatura limit public.admin_limite(p_limite)) x), '[]'::jsonb));
end $$;
revoke all on function public.admin_erros(text, int) from public, anon;
grant execute on function public.admin_erros(text, int) to authenticated;

create or replace function public.admin_resolver_erro(p_assinatura text, p_resolvido boolean default true)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v public.erros_app%rowtype;
begin
  perform public.admin_exigir(array['admin']);
  update public.erros_app set resolvido_em = case when coalesce(p_resolvido, true) then now() end where assinatura = p_assinatura returning * into v;
  if not found then raise exception 'Erro não encontrado.' using errcode = 'P0002'; end if;
  perform public.registrar_auditoria(case when v.resolvido_em is null then 'erro_reaberto' else 'erro_resolvido' end, 'erro:' || p_assinatura,
    jsonb_build_object('mensagem', v.mensagem, 'local', v.local, 'ocorrencias', v.ocorrencias), auth.uid());
  return to_jsonb(v);
end $$;
revoke all on function public.admin_resolver_erro(text, boolean) from public, anon;
grant execute on function public.admin_resolver_erro(text, boolean) to authenticated;

do $$ begin
  if exists (select 1 from pg_catalog.pg_extension where extname = 'pg_cron') then
    execute $c$ select cron.schedule('erros-expirar', '17 6 * * *', 'select public.erros_expirar()') $c$;
  end if;
end $$;
