-- =====================================================================
-- Fase 1 · Sprint 1 · Migração 0002 — segurança (somente aditiva)
-- Rodar DEPOIS de 01_estrutura.sql. Pode rodar de novo sem perder dados.
-- Não apaga tabelas, colunas nem linhas.
--
-- O que faz:
--  1. Papéis de acesso (tabela perfis + função tem_papel). A conta que hoje
--     carrega as questões oficiais (a primeira criada) vira 'admin'.
--  2. Impede que usuários criem questões com IDs de questões oficiais (S-03).
--  3. Limites de tamanho/quantidade para dados de usuário (S-04).
--  4. Colunas de origem, licença e situação das questões (D-04).
--  5. Tabela tentativas (histórico) + RPC responder(), que corrige no
--     servidor (S-02), e RPC sincronizar_respostas() para respostas feitas
--     sem conexão / restauradas de backup.
--  6. Retira do navegador a permissão de gravar acertos diretamente.
--
-- Instalação nova (sem contas ainda): ninguém vira admin automaticamente.
-- Depois de criar a sua conta, rode UMA vez no SQL Editor:
--   update public.perfis set papel = 'admin'
--    where user_id = (select id from auth.users where email = 'SEU_EMAIL');
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) Papéis
-- ---------------------------------------------------------------------
create table if not exists public.perfis (
  user_id   uuid primary key references auth.users(id) on delete cascade,
  papel     text not null default 'estudante'
            check (papel in ('admin','editor','professor','moderador','suporte','estudante')),
  criado_em timestamptz not null default now()
);
alter table public.perfis enable row level security;
drop policy if exists "ver meu perfil" on public.perfis;
create policy "ver meu perfil" on public.perfis for select to authenticated
  using (user_id = (select auth.uid()));
revoke all on public.perfis from anon, authenticated;
grant select on public.perfis to authenticated;           -- ninguém altera o próprio papel

insert into public.perfis (user_id) select id from auth.users on conflict (user_id) do nothing;
-- mantém quem já era o "dono" (primeira conta) como administrador
update public.perfis set papel = 'admin'
 where user_id = (select id from auth.users order by created_at asc limit 1)
   and not exists (select 1 from public.perfis where papel = 'admin');

create or replace function public.criar_perfil() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.perfis (user_id) values (new.id) on conflict (user_id) do nothing;
  return new;
end $$;
revoke all on function public.criar_perfil() from public, anon, authenticated;
drop trigger if exists ao_criar_usuario_perfil on auth.users;
create trigger ao_criar_usuario_perfil after insert on auth.users
  for each row execute function public.criar_perfil();

create or replace function public.tem_papel(p_papel text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.perfis where user_id = auth.uid() and papel = p_papel)
$$;
revoke all on function public.tem_papel(text) from public, anon;
grant execute on function public.tem_papel(text) to authenticated;

-- ---------------------------------------------------------------------
-- 2) e 4) Questões: IDs protegidos, origem, licença, situação, limites
-- ---------------------------------------------------------------------
alter table public.questoes add column if not exists origem   text not null default 'usuario';
alter table public.questoes add column if not exists licenca  text not null default 'uso_pessoal';
alter table public.questoes add column if not exists situacao text not null default 'ativa';
update public.questoes set origem = 'oficial_publica', licenca = 'a_validar'
 where src = 'oficial' and origem = 'usuario';

do $$ begin
  alter table public.questoes add constraint questoes_origem_ck
    check (origem in ('oficial_publica','licenciada','autorizada','autoral','ia_revisada','usuario'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.questoes add constraint questoes_situacao_ck
    check (situacao in ('ativa','anulada','desatualizada','rascunho','em_revisao'));
exception when duplicate_object then null; end $$;
-- questão de usuário: id começa com 'u-' e origem/licença fixas
-- (NOT VALID: vale para linhas novas e alteradas, sem travar a migração por linhas antigas)
do $$ begin
  alter table public.questoes add constraint questoes_usuario_ck
    check (src = 'oficial' or (id like 'u-%' and origem = 'usuario' and licenca = 'uso_pessoal')) not valid;
exception when duplicate_object then null; end $$;
-- tamanho máximo do texto de questões de usuário (~60 KB)
do $$ begin
  alter table public.questoes add constraint questoes_usuario_tamanho_ck
    check (src = 'oficial' or (octet_length(coalesce(enun,'')) + octet_length(coalesce(ctx,''))
                               + coalesce(octet_length(alts::text), 0) + octet_length(coalesce(obs,''))) <= 61440) not valid;
exception when duplicate_object then null; end $$;

-- no máximo N questões próprias por usuário
create or replace function public.limitar_questoes_usuario() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  -- só conta quando a linha é nova (upsert de questão existente passa)
  if new.dono is not null
     and not exists (select 1 from public.questoes where id = new.id)
     and (select count(*) from public.questoes where dono = new.dono) >= 5000 then
    raise exception 'Limite de 5.000 questões próprias atingido.' using errcode = 'P0001';
  end if;
  return new;
end $$;
revoke all on function public.limitar_questoes_usuario() from public, anon, authenticated;
drop trigger if exists questoes_limite_usuario on public.questoes;
create trigger questoes_limite_usuario before insert on public.questoes
  for each row execute function public.limitar_questoes_usuario();

-- 3) estado do usuário: no máximo 2 MB (comprimido) por conta
do $$ begin
  alter table public.estado_usuario add constraint estado_usuario_tamanho_ck
    check (pg_column_size(dados) <= 2097152) not valid;
exception when duplicate_object then null; end $$;

-- carga das oficiais: agora só administradores, e sem sobrescrever questão de usuário
create or replace function public.carregar_oficiais(p_questoes jsonb default '[]', p_imagens jsonb default '[]')
returns json language plpgsql security definer set search_path = '' as $$
begin
  if not public.tem_papel('admin') then
    raise exception 'Só administradores podem carregar as questões oficiais.' using errcode = '42501';
  end if;
  if exists (select 1 from jsonb_to_recordset(p_questoes) as x(id text)
              join public.questoes q on q.id = x.id where q.dono is not null) then
    raise exception 'Há questões de usuários usando IDs desta carga. Nada foi gravado.' using errcode = '23505';
  end if;
  insert into public.questoes (id, src, area, banca, orgao, ano, cargo, prova, num, materia, tipo, ctx, enun, alts, gab, img, fonte, ordem, origem, licenca)
  select id, 'oficial', area, banca, orgao, ano, cargo, prova, num, materia, tipo, ctx, enun, alts, gab, coalesce(img, '{}'), fonte, ordem,
         'oficial_publica', 'a_validar'
  from jsonb_populate_recordset(null::public.questoes, p_questoes)
  on conflict (id) do update set
    area = excluded.area, banca = excluded.banca, orgao = excluded.orgao, ano = excluded.ano, cargo = excluded.cargo,
    prova = excluded.prova, num = excluded.num, materia = excluded.materia, tipo = excluded.tipo, ctx = excluded.ctx,
    enun = excluded.enun, alts = excluded.alts, gab = excluded.gab, img = excluded.img, fonte = excluded.fonte, ordem = excluded.ordem;
  insert into public.imagens (id, dados)
  select id, dados from jsonb_populate_recordset(null::public.imagens, p_imagens)
  on conflict (id) do update set dados = excluded.dados;
  return json_build_object('questoes', (select count(*) from public.questoes where src = 'oficial'),
                           'imagens',  (select count(*) from public.imagens));
end $$;
revoke all on function public.carregar_oficiais(jsonb, jsonb) from public, anon;
grant execute on function public.carregar_oficiais(jsonb, jsonb) to authenticated;

-- ---------------------------------------------------------------------
-- 5) Tentativas (histórico, só gravado pelo servidor)
-- ---------------------------------------------------------------------
create table if not exists public.tentativas (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references auth.users(id) on delete cascade,
  questao_id text not null references public.questoes(id) on delete cascade,
  resposta   text not null,
  correta    boolean not null,
  tempo_ms   int check (tempo_ms is null or tempo_ms between 0 and 86400000),
  origem     text not null default 'livre' check (origem in ('livre','caderno','simulado','revisao')),
  criada_em  timestamptz not null default now()
);
create index if not exists tentativas_user_idx    on public.tentativas (user_id, criada_em desc);
create index if not exists tentativas_questao_idx on public.tentativas (questao_id);
alter table public.tentativas enable row level security;
drop policy if exists "minhas tentativas" on public.tentativas;
create policy "minhas tentativas" on public.tentativas for select to authenticated
  using (user_id = (select auth.uid()));
revoke all on public.tentativas from anon, authenticated;
grant select on public.tentativas to authenticated;

-- responder: corrige no servidor, registra a tentativa e atualiza o resumo
create or replace function public.responder(p_questao_id text, p_resposta text, p_tempo_ms int default null)
returns json language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_q   record;
  v_r   text := upper(btrim(coalesce(p_resposta, '')));
  v_ok  boolean;
  v_res public.respostas%rowtype;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  select id, tipo, gab, alts into v_q from public.questoes
   where id = p_questao_id and (dono is null or dono = v_uid);
  if not found then raise exception 'Questão não encontrada.' using errcode = 'P0002'; end if;
  if (v_q.tipo = 'CE' and v_r not in ('C','E'))
     or (v_q.tipo = 'ME' and (v_r !~ '^[A-E]$' or not coalesce(v_q.alts ? v_r, false))) then
    raise exception 'Resposta inválida.' using errcode = '22023';
  end if;
  if (select count(*) from public.tentativas
       where user_id = v_uid and criada_em > now() - interval '1 minute') >= 60 then
    raise exception 'Muitas respostas em pouco tempo. Aguarde um instante.' using errcode = 'P0001';
  end if;
  v_ok := (v_r = v_q.gab);
  insert into public.tentativas (user_id, questao_id, resposta, correta, tempo_ms)
  values (v_uid, v_q.id, v_r, v_ok, p_tempo_ms);
  insert into public.respostas as r (user_id, questao_id, marcada, acertou, acertos, erros, respondida_em)
  values (v_uid, v_q.id, v_r, v_ok, case when v_ok then 1 else 0 end, case when v_ok then 0 else 1 end, now())
  on conflict (user_id, questao_id) do update set
    marcada = excluded.marcada, acertou = excluded.acertou,
    acertos = r.acertos + excluded.acertos, erros = r.erros + excluded.erros,
    respondida_em = excluded.respondida_em
  returning * into v_res;
  return json_build_object('correta', v_ok, 'gabarito', v_q.gab, 'acertos', v_res.acertos,
                           'erros', v_res.erros, 'respondida_em', v_res.respondida_em);
end $$;
revoke all on function public.responder(text, text, int) from public, anon;
grant execute on function public.responder(text, text, int) to authenticated;

-- sincronizar_respostas: respostas feitas sem conexão ou vindas de backup.
-- O acerto é recalculado pelo gabarito; contadores antigos são aceitos com teto
-- (são dados legados do navegador e NÃO entram em estatísticas oficiais,
-- que passam a usar só a tabela tentativas). Fica o registro com MAIS tentativas
-- (acertos + erros só crescem); em empate, o mais recente. Assim não dependemos do
-- relógio do aparelho para decidir conflitos.
create or replace function public.sincronizar_respostas(p_itens jsonb)
returns int language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_n int;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  if jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) > 1000 then
    raise exception 'Envie no máximo 1.000 respostas por vez.' using errcode = '22023';
  end if;
  insert into public.respostas as r (user_id, questao_id, marcada, acertou, acertos, erros, respondida_em)
  select v_uid, q.id, x.marcada, (x.marcada = q.gab),
         least(greatest(coalesce(x.acertos, 0), 0), 1000), least(greatest(coalesce(x.erros, 0), 0), 1000),
         least(coalesce(x.respondida_em, now()), now())
  from jsonb_to_recordset(p_itens) as x(questao_id text, marcada text, acertos int, erros int, respondida_em timestamptz)
  join public.questoes q on q.id = x.questao_id and (q.dono is null or q.dono = v_uid)
  where x.marcada ~ '^[A-E]$'
  on conflict (user_id, questao_id) do update set
    marcada = excluded.marcada, acertou = excluded.acertou, acertos = excluded.acertos,
    erros = excluded.erros, respondida_em = excluded.respondida_em
  where (excluded.acertos + excluded.erros) > (r.acertos + r.erros)
     or ((excluded.acertos + excluded.erros) = (r.acertos + r.erros) and excluded.respondida_em > r.respondida_em);
  get diagnostics v_n = row_count;
  return v_n;
end $$;
revoke all on function public.sincronizar_respostas(jsonb) from public, anon;
grant execute on function public.sincronizar_respostas(jsonb) to authenticated;

-- ---------------------------------------------------------------------
-- 6) O navegador não grava mais acertos diretamente (só lê e apaga)
-- ---------------------------------------------------------------------
revoke insert, update on public.respostas from authenticated;
grant select, delete on public.respostas to authenticated;
