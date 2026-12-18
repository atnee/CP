-- =====================================================================
-- Fase 2 · Sprint 4 · Migração 0011 — caderno de erros + revisão espaçada
-- (FSRS) por questão. Somente aditiva; pode rodar de novo sem perder dados.
-- Rodar DEPOIS das migrações 0002–0009 (usa tentativas, respostas,
-- favoritos, questoes.situacao e redefine exportar_meus_dados da 0009).
--
-- O que faz:
--  1. Tabela revisoes (um "cartão" por usuário e questão): estado de memória
--     FSRS (estabilidade, dificuldade), agenda (proxima_revisao), contadores
--     e o motivo do erro escolhido pelo aluno. O navegador só LÊ (RLS: só as
--     próprias linhas); quem grava é o gatilho e as RPCs abaixo.
--  2. Funções FSRS-5 em plpgsql (parâmetros padrão publicados, w0..w18):
--     fsrs_w(), fsrs_recuperabilidade(), fsrs_intervalo(), fsrs_passo().
--  3. Gatilho AFTER INSERT em tentativas: errar uma questão cria/atualiza o
--     cartão (o erro entra sozinho no caderno); acertar avança um cartão que
--     já existe; acertar de primeira NÃO cria cartão. Também roda uma carga
--     inicial a partir das tentativas antigas (só pares sem cartão).
--  4. RPCs: revisoes_hoje(limite), caderno_erros(filtros, cursor, limite),
--     resumo_erros(), definir_motivo_erro(questao, motivo, nota).
--  5. exportar_meus_dados (corpo da 0009) passa a incluir revisoes.
--
-- Nota da resposta (FSRS: 1 Again, 2 Hard, 3 Good, 4 Easy):
--   errou = 1 (Again); acertou = 3 (Good). Não usamos Hard/Easy pelo tempo de
--   resposta: tempo_ms mede também leitura de texto longo, abas esquecidas
--   abertas e questões com figura, e é opcional (site antigo não envia).
--   Hard/Easy multiplicam a estabilidade (w15/w16), então um sinal ruidoso
--   distorceria a agenda mais do que ajuda. O documento 08 prevê usar o tempo
--   depois, quando houver dados para calibrar por aluno.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) Tabela revisoes
-- ---------------------------------------------------------------------
create table if not exists public.revisoes (
  user_id         uuid not null references auth.users(id) on delete cascade,
  questao_id      text not null references public.questoes(id) on delete cascade,
  estabilidade    real not null,                 -- S, em dias (FSRS)
  dificuldade     real not null,                 -- D, de 1 a 10 (FSRS)
  estado          text not null default 'aprendendo',
  reps            int not null default 0,        -- respostas registradas no cartão (inclui a que o criou)
  lapsos          int not null default 0,        -- erros registrados no cartão (inclui o que o criou)
  ultima_revisao  timestamptz not null,
  proxima_revisao timestamptz not null,
  ultima_nota     smallint not null,
  motivo_erro     text,
  nota_motivo     text,
  criado_em       timestamptz not null default now(),
  primary key (user_id, questao_id)
);
do $$ begin
  alter table public.revisoes add constraint revisoes_estado_ck
    check (estado in ('nova', 'aprendendo', 'revisao', 'reaprendendo'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.revisoes add constraint revisoes_nota_ck check (ultima_nota between 1 and 4);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.revisoes add constraint revisoes_motivo_ck
    check (motivo_erro is null or motivo_erro in
           ('nao_sabia', 'confundi_conceito', 'interpretacao', 'distracao', 'pegadinha', 'tempo', 'outro'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.revisoes add constraint revisoes_nota_motivo_ck
    check (nota_motivo is null or char_length(nota_motivo) <= 500);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.revisoes add constraint revisoes_contadores_ck
    check (reps >= 0 and lapsos >= 0 and estabilidade > 0 and dificuldade between 1 and 10);
exception when duplicate_object then null; end $$;
create index if not exists revisoes_agenda_idx on public.revisoes (user_id, proxima_revisao);
create index if not exists revisoes_recentes_idx on public.revisoes (user_id, ultima_revisao desc, questao_id desc);
create index if not exists revisoes_questao_idx on public.revisoes (questao_id);

alter table public.revisoes enable row level security;
drop policy if exists "minhas revisoes" on public.revisoes;
create policy "minhas revisoes" on public.revisoes for select to authenticated
  using (user_id = (select auth.uid()));
revoke all on public.revisoes from anon, authenticated;
grant select on public.revisoes to authenticated;

-- ---------------------------------------------------------------------
-- 2) FSRS-5
-- Fonte dos parâmetros e fórmulas: open-spaced-repetition, "The Algorithm"
-- (wiki do projeto fsrs4anki, seção FSRS-5) e DEFAULT_PARAMETERS do FSRS-5 em
-- fsrs-rs / py-fsrs 4.x (licença MIT):
--   w = [0.40255, 1.18385, 3.173, 15.69105, 7.1949, 0.5345, 1.4604, 0.0046,
--        1.54575, 0.1192, 1.01925, 1.9395, 0.11, 0.29605, 2.2698, 0.2315,
--        2.9898, 0.51655, 0.6621]
-- Fórmulas (G = nota 1..4, t = dias desde a última revisão):
--   R(t,S)  = (1 + FACTOR·t/S)^DECAY, DECAY = -0,5, FACTOR = 19/81
--   I(r,S)  = S/FACTOR·(r^(1/DECAY) − 1)   → com r = 0,9, I = S
--   S0(G)   = w[G−1];  D0(G) = w4 − e^(w5·(G−1)) + 1   (limitado a 1..10)
--   D'      = D − w6·(G−3)·(10−D)/9;  D'' = w7·D0(4) + (1−w7)·D'
--   acerto  : S' = S·(e^w8·(11−D)·S^(−w9)·(e^(w10·(1−R)) − 1)·[w15 se G=2]·[w16 se G=4] + 1)
--   erro    : S' = min(w11·D^(−w12)·((S+1)^w13 − 1)·e^(w14·(1−R)), S/e^(w17·w18))
--   mesmo dia (curto prazo): S' = S·e^(w17·(G−3+w18))
-- Aqui (D é o valor ANTES da revisão em S'), como nas implementações de referência.
-- Curto prazo só para cartões em aprendizagem (aprendendo/reaprendendo) com
-- t < 1 dia; um cartão em revisão respondido de novo no mesmo dia usa a fórmula
-- de longo prazo com t fracionário (R ≈ 1, quase não muda), para que refazer a
-- mesma questão várias vezes não infle a estabilidade.
-- ---------------------------------------------------------------------
create or replace function public.fsrs_w() returns double precision[]
language sql immutable set search_path = '' as $$
  -- índice SQL 1 = w0 (arrays do Postgres começam em 1)
  select array[0.40255, 1.18385, 3.173, 15.69105, 7.1949, 0.5345, 1.4604, 0.0046,
               1.54575, 0.1192, 1.01925, 1.9395, 0.11, 0.29605, 2.2698, 0.2315,
               2.9898, 0.51655, 0.6621]::double precision[]
$$;

-- R(t,S): probabilidade de lembrar depois de t dias com estabilidade S
create or replace function public.fsrs_recuperabilidade(p_t double precision, p_s double precision)
returns double precision language sql immutable set search_path = '' as $$
  select power(1 + (19.0 / 81.0) * greatest(p_t, 0) / greatest(p_s, 0.01), -0.5)
$$;

-- intervalo (dias, fracionário) para a retenção desejada (padrão 0,9)
create or replace function public.fsrs_intervalo(p_s double precision, p_retencao double precision default 0.9)
returns double precision language sql immutable set search_path = '' as $$
  select greatest(p_s, 0.01) / (19.0 / 81.0) * (power(p_retencao, 1.0 / -0.5) - 1)
$$;

create or replace function public.fsrs_d0(p_nota int) returns double precision
language sql immutable set search_path = '' as $$
  select least(10, greatest(1, w[5] - exp(w[6] * (p_nota - 1)) + 1)) from (select public.fsrs_w() as w) x
$$;

-- um passo do FSRS-5. p_s null = cartão novo (primeira resposta).
create or replace function public.fsrs_passo(
  p_s double precision, p_d double precision, p_estado text, p_t double precision, p_nota int,
  out estabilidade double precision, out dificuldade double precision)
language plpgsql immutable set search_path = '' as $$
declare
  w double precision[] := public.fsrs_w();
  g int := p_nota;
  t double precision := greatest(coalesce(p_t, 0), 0);
  r double precision;
  d2 double precision;
begin
  if g is null or g not between 1 and 4 then raise exception 'Nota FSRS inválida.' using errcode = '22023'; end if;
  if p_s is null then
    estabilidade := w[g];                       -- S0(G) = w[G-1]
    dificuldade := public.fsrs_d0(g);
    return;
  end if;
  -- dificuldade: delta linear com amortecimento + reversão à média D0(4)
  d2 := p_d - w[7] * (g - 3) * (10 - p_d) / 9;
  dificuldade := least(10, greatest(1, w[8] * public.fsrs_d0(4) + (1 - w[8]) * d2));
  if t < 1 and p_estado in ('aprendendo', 'reaprendendo') then
    estabilidade := p_s * exp(w[18] * (g - 3 + w[19]));
  else
    r := public.fsrs_recuperabilidade(t, p_s);
    if g = 1 then
      estabilidade := least(w[12] * power(p_d, -w[13]) * (power(p_s + 1, w[14]) - 1) * exp(w[15] * (1 - r)),
                            p_s / exp(w[18] * w[19]));
    else
      estabilidade := p_s * (exp(w[9]) * (11 - p_d) * power(p_s, -w[10]) * (exp(w[11] * (1 - r)) - 1)
                             * case when g = 2 then w[16] else 1 end
                             * case when g = 4 then w[17] else 1 end + 1);
    end if;
  end if;
  estabilidade := least(greatest(estabilidade, 0.01), 36500);
end $$;

revoke all on function public.fsrs_w() from public, anon, authenticated;
revoke all on function public.fsrs_recuperabilidade(double precision, double precision) from public, anon, authenticated;
revoke all on function public.fsrs_intervalo(double precision, double precision) from public, anon, authenticated;
revoke all on function public.fsrs_d0(int) from public, anon, authenticated;
revoke all on function public.fsrs_passo(double precision, double precision, text, double precision, int) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 3) Aplicar uma resposta ao cartão (interna) + gatilho em tentativas
-- Próxima revisão: acerto → arredonda I(0,9; S) para dias inteiros (mín. 1);
-- erro (Again) → usa I fracionário (S0 = 0,40 dia ≈ 10 h), para a questão
-- voltar ainda hoje/amanhã, não daqui a 1 dia cheio arredondado nem em minutos.
-- ---------------------------------------------------------------------
create or replace function public.revisao_aplicar(p_uid uuid, p_questao text, p_correta boolean, p_quando timestamptz)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_c     public.revisoes%rowtype;
  v_nota  int := case when p_correta then 3 else 1 end;
  v_t     double precision;
  v_p     record;
  v_dias  double precision;
  v_est   text;
begin
  select * into v_c from public.revisoes where user_id = p_uid and questao_id = p_questao for update;
  if not found then
    if p_correta then return; end if;               -- acerto de primeira não entra no caderno
    select * into v_p from public.fsrs_passo(null, null, null, 0, 1);
    insert into public.revisoes (user_id, questao_id, estabilidade, dificuldade, estado, reps, lapsos,
                                 ultima_revisao, proxima_revisao, ultima_nota)
    values (p_uid, p_questao, v_p.estabilidade, v_p.dificuldade, 'aprendendo', 1, 1, p_quando,
            p_quando + make_interval(secs => public.fsrs_intervalo(v_p.estabilidade) * 86400), 1)
    on conflict (user_id, questao_id) do nothing;
    if found then return; end if;
    -- outra transação criou o cartão ao mesmo tempo: aplica sobre ele
    select * into v_c from public.revisoes where user_id = p_uid and questao_id = p_questao for update;
  end if;
  v_t := extract(epoch from (p_quando - v_c.ultima_revisao)) / 86400.0;
  select * into v_p from public.fsrs_passo(v_c.estabilidade, v_c.dificuldade, v_c.estado, v_t, v_nota);
  if p_correta then
    v_est := 'revisao';
    v_dias := least(greatest(round(public.fsrs_intervalo(v_p.estabilidade)), 1), 36500);
  else
    v_est := case when v_c.estado = 'revisao' then 'reaprendendo'
                  when v_c.estado = 'nova' then 'aprendendo' else v_c.estado end;
    v_dias := public.fsrs_intervalo(v_p.estabilidade);
  end if;
  update public.revisoes set
    estabilidade = v_p.estabilidade, dificuldade = v_p.dificuldade, estado = v_est,
    reps = reps + 1, lapsos = lapsos + case when p_correta then 0 else 1 end,
    ultima_revisao = greatest(p_quando, v_c.ultima_revisao),
    proxima_revisao = p_quando + make_interval(secs => v_dias * 86400),
    ultima_nota = v_nota
  where user_id = p_uid and questao_id = p_questao;
end $$;
revoke all on function public.revisao_aplicar(uuid, text, boolean, timestamptz) from public, anon, authenticated;

create or replace function public.revisoes_tentativa() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform public.revisao_aplicar(new.user_id, new.questao_id, new.correta, new.criada_em);
  return null;
end $$;
revoke all on function public.revisoes_tentativa() from public, anon, authenticated;
drop trigger if exists revisoes_tentativa on public.tentativas;
create trigger revisoes_tentativa after insert on public.tentativas
  for each row execute function public.revisoes_tentativa();

-- carga inicial: repete, em ordem, as tentativas antigas dos pares (usuário,
-- questão) que já tiveram erro e ainda não têm cartão. Numa segunda execução
-- esses pares já têm cartão e nada muda.
do $$
declare v_ids bigint[]; v_t record;
begin
  select coalesce(array_agg(t.id order by t.id), '{}') into v_ids
    from public.tentativas t
   where exists (select 1 from public.tentativas e
                  where e.user_id = t.user_id and e.questao_id = t.questao_id and not e.correta)
     and not exists (select 1 from public.revisoes r
                      where r.user_id = t.user_id and r.questao_id = t.questao_id);
  for v_t in select t.user_id, t.questao_id, t.correta, t.criada_em
               from unnest(v_ids) with ordinality as u(id, n)
               join public.tentativas t on t.id = u.id
              order by u.n
  loop
    perform public.revisao_aplicar(v_t.user_id, v_t.questao_id, v_t.correta, v_t.criada_em);
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- 4) RPCs
-- ---------------------------------------------------------------------
-- questão visível no caderno: mesma regra de buscar_questoes (oficial publicada
-- ou da própria conta). Gabarito e comentário vêm junto: toda questão do
-- caderno já foi respondida por quem chama.
create or replace function public.revisao_item(r public.revisoes, q public.questoes)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'questao_id', q.id, 'src', q.src, 'area', q.area, 'banca', q.banca, 'orgao', q.orgao, 'ano', q.ano,
    'cargo', q.cargo, 'prova', q.prova, 'num', q.num, 'materia', q.materia, 'tipo', q.tipo,
    'ctx', q.ctx, 'enun', q.enun, 'alts', q.alts, 'gab', q.gab, 'obs', q.obs, 'img', to_jsonb(q.img),
    'fonte', q.fonte, 'situacao', q.situacao,
    'estado', r.estado, 'estabilidade', r.estabilidade, 'dificuldade', r.dificuldade,
    'reps', r.reps, 'lapsos', r.lapsos, 'ultima_revisao', r.ultima_revisao,
    'proxima_revisao', r.proxima_revisao, 'ultima_nota', r.ultima_nota,
    'motivo_erro', r.motivo_erro, 'nota_motivo', r.nota_motivo,
    'recorrente', r.lapsos >= 2,
    'acertada_depois', r.reps > 1 and r.ultima_nota >= 3,
    'dominada', r.estado = 'revisao' and r.ultima_nota >= 3 and r.estabilidade >= 21,
    'devida', r.proxima_revisao <= now())
$$;
revoke all on function public.revisao_item(public.revisoes, public.questoes) from public, anon, authenticated;

-- revisoes_hoje: cartões vencidos, do menos lembrado (menor R hoje) ao mais
create or replace function public.revisoes_hoje(p_limite int default 20)
returns table (
  id text, src text, area text, banca text, orgao text, ano int, cargo text, prova text, num text,
  materia text, tipo text, ctx text, enun text, alts jsonb, gab text, img text[], fonte text, obs text,
  ordem int, situacao text, marcada text, acertou boolean, acertos int, erros int,
  respondida_em timestamptz, favorita boolean,
  estado text, estabilidade real, dificuldade real, reps int, lapsos int,
  ultima_revisao timestamptz, proxima_revisao timestamptz, ultima_nota smallint,
  motivo_erro text, nota_motivo text, recuperabilidade double precision, total_devidas int
)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  v_uid uuid := auth.uid();
  v_lim int := least(greatest(coalesce(p_limite, 20), 1), 100);
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  return query
  select q.id, q.src, q.area, q.banca, q.orgao, q.ano, q.cargo, q.prova, q.num, q.materia, q.tipo,
         q.ctx, q.enun, q.alts, q.gab, q.img, q.fonte, q.obs, q.ordem, q.situacao,
         a.marcada, a.acertou, a.acertos, a.erros, a.respondida_em,
         exists (select 1 from public.favoritos fv where fv.user_id = v_uid and fv.questao_id = q.id),
         rv.estado, rv.estabilidade, rv.dificuldade, rv.reps, rv.lapsos, rv.ultima_revisao,
         rv.proxima_revisao, rv.ultima_nota, rv.motivo_erro, rv.nota_motivo,
         public.fsrs_recuperabilidade(extract(epoch from (now() - rv.ultima_revisao)) / 86400.0, rv.estabilidade),
         (count(*) over ())::int
  from public.revisoes rv
  join public.questoes q on q.id = rv.questao_id
  left join public.respostas a on a.user_id = v_uid and a.questao_id = q.id
  where rv.user_id = v_uid and rv.proxima_revisao <= now()
    and ((q.dono is null and q.situacao not in ('rascunho', 'em_revisao')) or q.dono = v_uid)
  order by public.fsrs_recuperabilidade(extract(epoch from (now() - rv.ultima_revisao)) / 86400.0, rv.estabilidade) asc,
           rv.proxima_revisao asc, q.id asc
  limit v_lim;
end $$;
revoke all on function public.revisoes_hoje(int) from public, anon;
grant execute on function public.revisoes_hoje(int) to authenticated;

-- caderno_erros: lista paginada (mais recentes primeiro) com filtros
--   materia, area, banca (texto exato), motivo (um da lista ou 'sem_motivo'),
--   recorrentes (true: lapsos >= 2), acertada_depois (true: acertou depois de
--   errar e a última resposta foi acerto), devidas (true: vence até agora).
-- Cursor: proximo_cursor da página anterior ("aaaa-mm-ddThh:mi:ss.us|id", UTC).
-- Devolve {itens, total, proximo_cursor, contagens{total, recorrentes,
-- acertadas_depois, devidas, dominadas}} — contagens ignoram os três filtros
-- booleanos (servem de rótulo para eles).
create or replace function public.caderno_erros(p_filtros jsonb default '{}', p_cursor text default null, p_limite int default 20)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid   uuid := auth.uid();
  f       jsonb := coalesce(p_filtros, '{}'::jsonb);
  v_lim   int := least(greatest(coalesce(p_limite, 20), 1), 50);
  v_mat   text; v_area text; v_banca text; v_mot text;
  v_rec   boolean; v_dep boolean; v_dev boolean;
  v_ct    timestamptz; v_ci text;
  v_itens jsonb; v_n int; v_cont jsonb; v_total int; v_ult text;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  if jsonb_typeof(f) <> 'object' then raise exception 'Filtros inválidos.' using errcode = '22023'; end if;
  v_mat   := nullif(btrim(f->>'materia'), '');
  v_area  := nullif(btrim(f->>'area'), '');
  v_banca := nullif(btrim(f->>'banca'), '');
  v_mot   := nullif(btrim(f->>'motivo'), '');
  if v_mot is not null and v_mot not in ('sem_motivo', 'nao_sabia', 'confundi_conceito', 'interpretacao',
                                         'distracao', 'pegadinha', 'tempo', 'outro') then
    raise exception 'Motivo inválido.' using errcode = '22023';
  end if;
  if coalesce(jsonb_typeof(f->'recorrentes'), 'null') not in ('boolean', 'null')
     or coalesce(jsonb_typeof(f->'acertada_depois'), 'null') not in ('boolean', 'null')
     or coalesce(jsonb_typeof(f->'devidas'), 'null') not in ('boolean', 'null') then
    raise exception 'Filtro inválido.' using errcode = '22023';
  end if;
  v_rec := coalesce((f->>'recorrentes')::boolean, false);
  v_dep := coalesce((f->>'acertada_depois')::boolean, false);
  v_dev := coalesce((f->>'devidas')::boolean, false);
  if nullif(p_cursor, '') is not null then
    begin
      v_ct := (split_part(p_cursor, '|', 1))::timestamp at time zone 'UTC';
      v_ci := substr(p_cursor, position('|' in p_cursor) + 1);
    exception when others then raise exception 'Cursor inválido.' using errcode = '22023';
    end;
    if position('|' in p_cursor) = 0 then raise exception 'Cursor inválido.' using errcode = '22023'; end if;
  end if;

  with base as (
    select rv as r, q as q from public.revisoes rv join public.questoes q on q.id = rv.questao_id
     where rv.user_id = v_uid
       and ((q.dono is null and q.situacao not in ('rascunho', 'em_revisao')) or q.dono = v_uid)
       and (v_mat is null or coalesce(nullif(q.materia, ''), 'Sem matéria') = v_mat)   -- mesmo rótulo de resumo_erros()
       and (v_area is null or q.area = v_area)
       and (v_banca is null or q.banca = v_banca)
       and (v_mot is null or (v_mot = 'sem_motivo' and rv.motivo_erro is null) or rv.motivo_erro = v_mot)
  ), filtrada as (
    select b.r, b.q from base b
     where (not v_rec or (b.r).lapsos >= 2)
       and (not v_dep or ((b.r).reps > 1 and (b.r).ultima_nota >= 3))
       and (not v_dev or (b.r).proxima_revisao <= now())
  ), pagina as (
    select x.r, x.q, row_number() over (order by (x.r).ultima_revisao desc, (x.q).id desc) as n
      from filtrada x
     where v_ct is null or ((x.r).ultima_revisao, (x.q).id) < (v_ct, v_ci)
     order by (x.r).ultima_revisao desc, (x.q).id desc
     limit v_lim
  )
  select (select jsonb_build_object(
            'total', count(*),
            'recorrentes', count(*) filter (where (b.r).lapsos >= 2),
            'acertadas_depois', count(*) filter (where (b.r).reps > 1 and (b.r).ultima_nota >= 3),
            'devidas', count(*) filter (where (b.r).proxima_revisao <= now()),
            'dominadas', count(*) filter (where (b.r).estado = 'revisao' and (b.r).ultima_nota >= 3 and (b.r).estabilidade >= 21))
            from base b),
         (select count(*) from filtrada),
         (select coalesce(jsonb_agg(public.revisao_item(p.r, p.q) order by p.n), '[]'::jsonb) from pagina p),
         (select count(*) from pagina),
         (select to_char((p.r).ultima_revisao at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US') || '|' || (p.q).id
            from pagina p order by p.n desc limit 1)
    into v_cont, v_total, v_itens, v_n, v_ult;

  return jsonb_build_object(
    'itens', v_itens, 'total', v_total, 'contagens', v_cont,
    'proximo_cursor', case when v_n = v_lim then v_ult end);
end $$;
revoke all on function public.caderno_erros(jsonb, text, int) from public, anon;
grant execute on function public.caderno_erros(jsonb, text, int) to authenticated;

-- resumo_erros: por matéria — total no caderno, recorrentes (2+ erros),
-- dominadas (em revisão, último acerto e estabilidade ≥ 21 dias) e vencidas hoje
create or replace function public.resumo_erros()
returns table (materia text, total int, recorrentes int, acertadas_depois int, dominadas int, devidas int)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  return query
  select coalesce(nullif(q.materia, ''), 'Sem matéria'),
         count(*)::int,
         (count(*) filter (where rv.lapsos >= 2))::int,
         (count(*) filter (where rv.reps > 1 and rv.ultima_nota >= 3))::int,
         (count(*) filter (where rv.estado = 'revisao' and rv.ultima_nota >= 3 and rv.estabilidade >= 21))::int,
         (count(*) filter (where rv.proxima_revisao <= now()))::int
    from public.revisoes rv
    join public.questoes q on q.id = rv.questao_id
   where rv.user_id = v_uid
     and ((q.dono is null and q.situacao not in ('rascunho', 'em_revisao')) or q.dono = v_uid)
   group by 1
   order by 2 desc, 1;
end $$;
revoke all on function public.resumo_erros() from public, anon;
grant execute on function public.resumo_erros() to authenticated;

-- definir_motivo_erro: motivo (null limpa) e observação curta (até 500 caracteres)
create or replace function public.definir_motivo_erro(p_questao text, p_motivo text, p_nota text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid  uuid := auth.uid();
  v_mot  text := nullif(btrim(coalesce(p_motivo, '')), '');
  v_nota text := nullif(btrim(coalesce(p_nota, '')), '');
  v_r    public.revisoes%rowtype;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  if v_mot is not null and v_mot not in ('nao_sabia', 'confundi_conceito', 'interpretacao', 'distracao',
                                         'pegadinha', 'tempo', 'outro') then
    raise exception 'Motivo inválido.' using errcode = '22023';
  end if;
  if char_length(coalesce(v_nota, '')) > 500 then
    raise exception 'A observação pode ter no máximo 500 caracteres.' using errcode = '22023';
  end if;
  update public.revisoes set motivo_erro = v_mot, nota_motivo = v_nota
   where user_id = v_uid and questao_id = p_questao
  returning * into v_r;
  if not found then raise exception 'Esta questão não está no seu caderno de erros.' using errcode = 'P0002'; end if;
  return jsonb_build_object('questao_id', v_r.questao_id, 'motivo_erro', v_r.motivo_erro, 'nota_motivo', v_r.nota_motivo);
end $$;
revoke all on function public.definir_motivo_erro(text, text, text) from public, anon;
grant execute on function public.definir_motivo_erro(text, text, text) to authenticated;

-- ---------------------------------------------------------------------
-- 5) exportar_meus_dados: corpo igual ao da 0009; a lista de tabelas
-- opcionais ganha 'revisoes' (cartões do caderno de erros).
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
  return v_out;
end $$;
revoke all on function public.exportar_meus_dados() from public, anon;
grant execute on function public.exportar_meus_dados() to authenticated;
