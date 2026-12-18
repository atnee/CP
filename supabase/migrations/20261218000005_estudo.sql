-- =====================================================================
-- Fase 1 · Sprint 2 · Migração 0005 — resolução de questões v2 (somente aditiva)
-- Rodar DEPOIS da 0002 (segurança) e da 0003 (favoritos).
-- Pode rodar de novo sem perder dados. Não apaga tabelas, colunas nem linhas.
--
-- O que faz:
--  1. anotacoes: uma anotação pessoal por usuário e questão (até 5.000 caracteres).
--  2. denuncias: "Reportar erro" numa questão, com fila de moderação.
--     O aluno só cria denúncias pela RPC denunciar(), que aplica o anti-spam
--     (no máximo 20 por dia e 1 aberta por questão). Moderadores, editores e
--     administradores leem e atualizam todas.
--  3. Tempo por questão: NÃO precisa de mudança. responder(p_questao_id,
--     p_resposta, p_tempo_ms default null) já existe desde a 0002 e grava
--     tentativas.tempo_ms. O site novo passa a enviar p_tempo_ms; o site antigo
--     continua chamando só com os dois primeiros parâmetros. Não criamos outra
--     versão de responder() de propósito: uma segunda assinatura com parâmetro
--     padrão deixaria a chamada antiga ambígua no PostgREST/Postgres.
--     (supabase/tests/03_estudo_test.sql confere os dois jeitos de chamar.)
-- =====================================================================

-- ---------------------------------------------------------------------
-- 0) Quem modera: admin, editor ou moderador
-- ---------------------------------------------------------------------
create or replace function public.pode_moderar() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.perfis
                  where user_id = auth.uid() and papel in ('admin','editor','moderador'))
$$;
revoke all on function public.pode_moderar() from public, anon;
grant execute on function public.pode_moderar() to authenticated;

-- ---------------------------------------------------------------------
-- 1) Anotações pessoais por questão
-- ---------------------------------------------------------------------
create table if not exists public.anotacoes (
  user_id       uuid not null default auth.uid() references auth.users(id) on delete cascade,
  questao_id    text not null references public.questoes(id) on delete cascade,
  texto         text not null default '' check (char_length(texto) <= 5000),
  atualizado_em timestamptz not null default now(),
  primary key (user_id, questao_id)
);
create index if not exists anotacoes_questao_idx on public.anotacoes (questao_id);
alter table public.anotacoes enable row level security;
drop policy if exists "minhas anotacoes" on public.anotacoes;
-- Só nas questões que o usuário enxerga (oficiais ou as dele). Isso também limita
-- a quantidade de linhas por usuário ao número de questões visíveis.
-- A checagem usa uma função security definer porque, depois da migração 0004,
-- o select direto em questoes só mostra as questões da própria conta.
create or replace function public.questao_visivel(p_questao text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.questoes q
                  where q.id = p_questao and (q.dono is null or q.dono = auth.uid()))
$$;
revoke all on function public.questao_visivel(text) from public, anon;
grant execute on function public.questao_visivel(text) to authenticated;
create policy "minhas anotacoes" on public.anotacoes for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()) and public.questao_visivel(questao_id));
revoke all on public.anotacoes from anon, authenticated;
grant select, insert, update, delete on public.anotacoes to authenticated;

-- atualizado_em é sempre a hora do servidor (o navegador não escolhe)
create or replace function public.anotacoes_carimbo() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.atualizado_em := now();
  return new;
end $$;
revoke all on function public.anotacoes_carimbo() from public, anon, authenticated;
drop trigger if exists anotacoes_carimbo on public.anotacoes;
create trigger anotacoes_carimbo before insert or update on public.anotacoes
  for each row execute function public.anotacoes_carimbo();

-- ---------------------------------------------------------------------
-- 2) Denúncias ("Reportar erro")
-- ---------------------------------------------------------------------
create table if not exists public.denuncias (
  id            bigint generated always as identity primary key,
  user_id       uuid not null references auth.users(id) on delete cascade,
  questao_id    text not null references public.questoes(id) on delete cascade,
  motivo        text not null check (motivo in ('gabarito_errado','enunciado_errado','desatualizada','anulada','outro')),
  detalhe       text not null default '' check (char_length(detalhe) <= 1000),
  status        text not null default 'aberta' check (status in ('aberta','em_analise','resolvida','rejeitada')),
  resposta      text not null default '' check (char_length(resposta) <= 1000),   -- nota da moderação
  criado_em     timestamptz not null default now(),
  resolvido_por uuid references auth.users(id) on delete set null,
  resolvido_em  timestamptz
);
create index if not exists denuncias_user_idx    on public.denuncias (user_id, criado_em desc);
create index if not exists denuncias_status_idx  on public.denuncias (status, criado_em);
create index if not exists denuncias_questao_idx on public.denuncias (questao_id);
-- 1 denúncia em aberto (aberta ou em análise) por usuário e questão, garantido pelo banco
create unique index if not exists denuncias_uma_aberta_idx on public.denuncias (user_id, questao_id)
  where status in ('aberta','em_analise');

alter table public.denuncias enable row level security;
drop policy if exists "ver denuncias" on public.denuncias;
create policy "ver denuncias" on public.denuncias for select to authenticated
  using (user_id = (select auth.uid()) or (select public.pode_moderar()));
drop policy if exists "moderar denuncias" on public.denuncias;
create policy "moderar denuncias" on public.denuncias for update to authenticated
  using ((select public.pode_moderar()))
  with check ((select public.pode_moderar()));
revoke all on public.denuncias from anon, authenticated;
grant select on public.denuncias to authenticated;
-- moderação só altera estes campos (nunca autor, questão, motivo ou data)
grant update (status, resposta) on public.denuncias to authenticated;
-- Sem INSERT direto: criação só pela RPC denunciar() (ver abaixo).

-- quem resolveu e quando: preenchido pelo servidor, não dá para forjar
create or replace function public.denuncias_moderacao() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.status is distinct from old.status then
    if new.status in ('resolvida','rejeitada') then
      new.resolvido_por := auth.uid();
      new.resolvido_em  := now();
    else
      new.resolvido_por := null;
      new.resolvido_em  := null;
    end if;
  end if;
  return new;
end $$;
revoke all on function public.denuncias_moderacao() from public, anon, authenticated;
drop trigger if exists denuncias_moderacao on public.denuncias;
create trigger denuncias_moderacao before update on public.denuncias
  for each row execute function public.denuncias_moderacao();

-- denunciar: única porta de entrada para o aluno.
-- Por que RPC e não gatilho + INSERT liberado?
--  * o autor, o status inicial e a data ficam fixos pelo servidor (com INSERT
--    liberado, o aluno poderia mandar status = 'resolvida' e escapar do limite
--    de "1 aberta por questão");
--  * a trava por usuário (pg_advisory_xact_lock) serializa envios simultâneos,
--    então o limite diário não é furado por requisições em paralelo;
--  * os erros saem com códigos estáveis que o site traduz em mensagens claras.
-- O índice único parcial acima continua valendo como última barreira.
create or replace function public.denunciar(p_questao text, p_motivo text, p_detalhe text default '')
returns json language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_id  bigint;
  v_det text := btrim(coalesce(p_detalhe, ''));
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  if p_motivo is null or p_motivo not in ('gabarito_errado','enunciado_errado','desatualizada','anulada','outro') then
    raise exception 'Motivo inválido.' using errcode = '22023';
  end if;
  if char_length(v_det) > 1000 then
    raise exception 'O detalhe pode ter no máximo 1.000 caracteres.' using errcode = '22001';
  end if;
  if p_motivo = 'outro' and v_det = '' then
    raise exception 'Descreva o problema no campo de detalhes.' using errcode = '22023';
  end if;
  if not exists (select 1 from public.questoes where id = p_questao and (dono is null or dono = v_uid)) then
    raise exception 'Questão não encontrada.' using errcode = 'P0002';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('denunciar:' || v_uid::text, 0));
  if (select count(*) from public.denuncias
       where user_id = v_uid and criado_em > now() - interval '1 day') >= 20 then
    raise exception 'limite_diario: você já enviou 20 denúncias nas últimas 24 horas.' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.denuncias
              where user_id = v_uid and questao_id = p_questao and status in ('aberta','em_analise')) then
    raise exception 'ja_denunciada: você já tem uma denúncia em aberto para esta questão.' using errcode = '23505';
  end if;
  insert into public.denuncias (user_id, questao_id, motivo, detalhe)
  values (v_uid, p_questao, p_motivo, v_det)
  returning id into v_id;
  return json_build_object('id', v_id, 'status', 'aberta');
end $$;
revoke all on function public.denunciar(text, text, text) from public, anon;
grant execute on function public.denunciar(text, text, text) to authenticated;
