-- =====================================================================
-- Fase 1 · Sprint 3 · Migração 0009 — planos e cotas (somente aditiva)
-- Rodar DEPOIS das migrações 0002–0006. Pode rodar de novo sem perder dados
-- (os planos e as configurações semeados aqui NÃO são sobrescritos numa
-- segunda execução: o que o administrador editou fica).
--
-- O que faz:
--  1. planos: Grátis, Premium e Premium IA, com limites (jsonb) e preços
--     editáveis sem mexer no código. Preços ficam NULOS: quem define é o dono.
--  2. assinaturas: qual plano cada conta tem (no máximo uma ativa/em teste
--     por conta). Nenhum cliente grava; só RPCs de administrador (e, no
--     futuro, o webhook do provedor de pagamento, via security definer).
--  3. configuracoes: chave/valor. cobranca_ativa = false (padrão) significa
--     BETA: todo mundo tem acesso ilimitado, os limites não são aplicados.
--  4. plano_atual(): plano, limites e situação de quem chama.
--  5. uso_diario + consumir_cota() (interna): contador atômico por dia e
--     recurso; acima do limite levanta erro 'limite_plano: ...' (P0001).
--  6. responder() (da 0002) passa a consumir a cota questoes_por_dia.
--  7. RPCs de administrador (admin_planos, admin_salvar_plano,
--     admin_conceder_plano, admin_definir_configuracao), todas auditadas,
--     e RPCs públicas planos_publicos() e configuracoes_publicas().
--
-- Nenhum provedor de pagamento está integrado ainda (recomendação: Asaas).
-- Convenção dos limites: número inteiro = máximo; null (ou -1) = sem limite;
-- chave ausente = sem limite. Recursos "_por_dia" contam por dia (horário de
-- Brasília); "_por_mes" somam o mês corrente.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) Planos
-- ---------------------------------------------------------------------
create table if not exists public.planos (
  id                    text primary key check (id ~ '^[a-z][a-z0-9_]{1,39}$'),
  nome                  text not null check (char_length(nome) between 1 and 60),
  descricao             text check (descricao is null or char_length(descricao) <= 500),
  preco_mensal_centavos int check (preco_mensal_centavos is null or preco_mensal_centavos between 0 and 100000000),
  preco_anual_centavos  int check (preco_anual_centavos is null or preco_anual_centavos between 0 and 100000000),
  ativo                 boolean not null default true,
  ordem                 int not null default 0,
  limites               jsonb not null default '{}'::jsonb check (jsonb_typeof(limites) = 'object'),
  recursos              jsonb not null default '[]'::jsonb check (jsonb_typeof(recursos) = 'array'),
  criado_em             timestamptz not null default now(),
  atualizado_em         timestamptz not null default now()
);
alter table public.planos enable row level security;
drop policy if exists "ler planos ativos" on public.planos;
create policy "ler planos ativos" on public.planos for select to authenticated
  using (ativo or public.tem_papel('admin'));
revoke all on public.planos from public, anon, authenticated;
grant select on public.planos to authenticated;   -- escrita só pelas RPCs de admin

-- Valores INICIAIS sugeridos, para o dono revisar no painel/RPC.
-- PREÇOS FICAM NULOS DE PROPÓSITO: não inventamos preço; o dono decide
-- (admin_salvar_plano). Enquanto cobranca_ativa = false, nada disso é aplicado.
insert into public.planos (id, nome, descricao, ordem, limites, recursos) values
  ('gratis', 'Grátis', 'Para conhecer a plataforma.', 1,
   '{"questoes_por_dia": 30, "cadernos": 0, "simulados_por_mes": 1, "ia_mensagens_por_dia": 0, "filtros_avancados": false, "estatisticas_avancadas": false}',
   '["30 questões por dia", "1 simulado por mês", "Estatísticas básicas"]'),
  ('premium', 'Premium', 'Questões ilimitadas, cadernos, simulados e estatísticas completas.', 2,
   '{"questoes_por_dia": null, "cadernos": null, "simulados_por_mes": null, "ia_mensagens_por_dia": 0, "filtros_avancados": true, "estatisticas_avancadas": true}',
   '["Questões ilimitadas", "Cadernos ilimitados", "Simulados ilimitados", "Filtros avançados", "Estatísticas avançadas"]'),
  ('premium_ia', 'Premium IA', 'Tudo do Premium, mais assistente de estudos com IA.', 3,
   '{"questoes_por_dia": null, "cadernos": null, "simulados_por_mes": null, "ia_mensagens_por_dia": 50, "filtros_avancados": true, "estatisticas_avancadas": true}',
   '["Tudo do Premium", "Assistente com IA (50 mensagens por dia)"]')
on conflict (id) do nothing;

-- ---------------------------------------------------------------------
-- 2) Assinaturas
-- concedido_por sem chave estrangeira de propósito (como logs_auditoria.ator).
-- ---------------------------------------------------------------------
create table if not exists public.assinaturas (
  id            bigint generated always as identity primary key,
  user_id       uuid not null references auth.users(id) on delete cascade,
  plano_id      text not null references public.planos(id) on update cascade,
  status        text not null default 'ativa'
                check (status in ('ativa','em_teste','inadimplente','cancelada','expirada')),
  origem        text not null default 'manual' check (origem in ('manual','cortesia','provedor')),
  provedor      text check (provedor is null or char_length(provedor) <= 40),
  provedor_ref  text unique check (provedor_ref is null or char_length(provedor_ref) <= 200),
  inicio        timestamptz not null default now(),
  fim           timestamptz,
  concedido_por uuid,
  observacao    text check (observacao is null or char_length(observacao) <= 500),
  criado_em     timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  check (fim is null or fim >= inicio)
);
-- no máximo UMA assinatura ativa ou em teste por conta
create unique index if not exists assinaturas_uma_vigente
  on public.assinaturas (user_id) where status in ('ativa','em_teste');
create index if not exists assinaturas_user_idx on public.assinaturas (user_id, criado_em desc);
alter table public.assinaturas enable row level security;
drop policy if exists "minhas assinaturas" on public.assinaturas;
create policy "minhas assinaturas" on public.assinaturas for select to authenticated
  using (user_id = (select auth.uid()) or public.tem_papel('admin') or public.tem_papel('suporte'));
revoke all on public.assinaturas from public, anon, authenticated;
grant select on public.assinaturas to authenticated;
revoke all on sequence public.assinaturas_id_seq from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 3) Configurações (chave/valor). publica = legível por configuracoes_publicas().
-- ---------------------------------------------------------------------
create table if not exists public.configuracoes (
  chave          text primary key check (chave ~ '^[a-z][a-z0-9_]{1,62}$'),
  valor          jsonb not null default 'null'::jsonb,
  publica        boolean not null default false,
  descricao      text check (descricao is null or char_length(descricao) <= 500),
  atualizado_em  timestamptz not null default now(),
  atualizado_por uuid
);
alter table public.configuracoes enable row level security;
revoke all on public.configuracoes from public, anon, authenticated;   -- só via RPC
insert into public.configuracoes (chave, valor, publica, descricao) values
  ('cobranca_ativa', 'false', true,
   'false = beta gratuito: todos têm acesso ilimitado e os limites dos planos não são aplicados.')
on conflict (chave) do nothing;

create or replace function public.cobranca_ativa() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select valor = 'true'::jsonb from public.configuracoes where chave = 'cobranca_ativa'), false)
$$;
revoke all on function public.cobranca_ativa() from public, anon, authenticated;

-- dia das cotas: horário de Brasília (o dia "vira" à meia-noite de lá)
create or replace function public.dia_cota() returns date
language sql stable set search_path = '' as $$
  select (now() at time zone 'America/Sao_Paulo')::date
$$;
create or replace function public.inicio_dia_cota() returns timestamptz
language sql stable set search_path = '' as $$
  select (public.dia_cota()::timestamp at time zone 'America/Sao_Paulo')
$$;
revoke all on function public.dia_cota() from public, anon, authenticated;
revoke all on function public.inicio_dia_cota() from public, anon, authenticated;

-- equipe (admin, editor, moderador, suporte) não tem limite de cota
create or replace function public.sem_limite_equipe(p_uid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.perfis where user_id = p_uid
                  and papel in ('admin','editor','moderador','suporte'))
$$;
revoke all on function public.sem_limite_equipe(uuid) from public, anon, authenticated;

-- plano vigente de uma conta: assinatura ativa/em teste dentro do prazo, senão 'gratis'
create or replace function public.plano_vigente(p_uid uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_a record; v_p record;
begin
  select a.plano_id, a.status, a.origem, a.inicio, a.fim into v_a
    from public.assinaturas a
   where a.user_id = p_uid and a.status in ('ativa','em_teste')
     and a.inicio <= now() and (a.fim is null or a.fim > now())
   limit 1;
  select id, nome, limites into v_p from public.planos
   where id = coalesce(v_a.plano_id, 'gratis');
  return jsonb_build_object(
    'plano', coalesce(v_p.id, 'gratis'),
    'nome', coalesce(v_p.nome, 'Grátis'),
    'limites', coalesce(v_p.limites, '{}'::jsonb),
    'status', v_a.status,
    'origem', v_a.origem,
    'fim', v_a.fim);
end $$;
revoke all on function public.plano_vigente(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 5) Uso diário + consumir_cota (interna)
-- ---------------------------------------------------------------------
create table if not exists public.uso_diario (
  user_id    uuid not null references auth.users(id) on delete cascade,
  dia        date not null,
  recurso    text not null check (recurso ~ '^[a-z][a-z0-9_]{1,62}$'),
  quantidade int not null default 0 check (quantidade >= 0),
  primary key (user_id, dia, recurso)
);
alter table public.uso_diario enable row level security;
drop policy if exists "meu uso" on public.uso_diario;
create policy "meu uso" on public.uso_diario for select to authenticated
  using (user_id = (select auth.uid()) or public.tem_papel('admin') or public.tem_papel('suporte'));
revoke all on public.uso_diario from public, anon, authenticated;
grant select on public.uso_diario to authenticated;

-- Incrementa o uso de hoje e confere o limite do plano. O incremento e a
-- conferência acontecem na mesma linha travada (upsert), então duas chamadas
-- simultâneas não passam juntas do limite. Se passar, levanta erro e a
-- transação inteira (inclusive o incremento) é desfeita.
-- No beta (cobranca_ativa = false) e para a equipe, só conta, não limita.
create or replace function public.consumir_cota(p_recurso text, p_quantidade int default 1)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid   uuid := auth.uid();
  v_dia   date := public.dia_cota();
  v_usado int;
  v_plano jsonb;
  v_lim   jsonb;
  v_max   int;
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
revoke all on function public.consumir_cota(text, int) from public, anon, authenticated;   -- só uso interno

-- ---------------------------------------------------------------------
-- 4) plano_atual — plano de quem chama
-- Questões já cobradas no dia (chave única = cobra cada questão uma vez por dia,
-- mesmo com respostas simultâneas de dois aparelhos).
create table if not exists public.uso_questoes_dia (
  user_id    uuid not null references auth.users(id) on delete cascade,
  dia        date not null,
  questao_id text not null,
  primary key (user_id, dia, questao_id)
);
alter table public.uso_questoes_dia enable row level security;
drop policy if exists "minhas questoes do dia" on public.uso_questoes_dia;
create policy "minhas questoes do dia" on public.uso_questoes_dia for select to authenticated
  using (user_id = (select auth.uid()));
revoke all on public.uso_questoes_dia from public, anon, authenticated;
grant select on public.uso_questoes_dia to authenticated;

create or replace function public.cobrar_questao(p_questao text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  -- trava por usuário ANTES de qualquer registro de uso: responder() e a sincronização
  -- da mesma conta passam a travar sempre na mesma ordem (sem impasse entre aparelhos).
  -- A trava é reentrante na mesma transação e solta no commit.
  perform pg_advisory_xact_lock(hashtext('cota:' || auth.uid()::text));
  insert into public.uso_questoes_dia (user_id, dia, questao_id)
  values (auth.uid(), public.dia_cota(), p_questao)
  on conflict do nothing;
  if found then
    perform public.consumir_cota('questoes_por_dia', 1);   -- se estourar, a transação desfaz o insert acima
  end if;
end $$;
revoke all on function public.cobrar_questao(text) from public, anon, authenticated;   -- só uso interno

-- ---------------------------------------------------------------------
-- ---------------------------------------------------------------------
create or replace function public.plano_atual()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_p jsonb; v_beta boolean;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  v_p := public.plano_vigente(v_uid);
  v_beta := not public.cobranca_ativa();
  return v_p || jsonb_build_object(
    'beta', v_beta,
    -- no beta (ou para a equipe) os limites acima são só informativos
    'ilimitado', v_beta or public.sem_limite_equipe(v_uid),
    'uso_hoje', coalesce((select jsonb_object_agg(recurso, quantidade) from public.uso_diario
                           where user_id = v_uid and dia = public.dia_cota()), '{}'::jsonb));
end $$;
revoke all on function public.plano_atual() from public, anon;
grant execute on function public.plano_atual() to authenticated;

-- ---------------------------------------------------------------------
-- 6) responder() — MESMA assinatura e MESMO corpo da 0002, mais a cota.
-- Regra da cota questoes_por_dia: conta cada questão OFICIAL respondida no
-- dia; refazer a mesma questão no mesmo dia não conta de novo. Motivo: o
-- limite é de "questões por dia" (o que o estudante enxerga e o que tem
-- valor: acesso a questões diferentes). Refazer depois de ler o comentário
-- ou corrigir um clique errado não deveria gastar cota, e não abre brecha
-- para ver mais questões. Questões próprias (dono = quem responde) não
-- contam: o conteúdo é do próprio estudante. Respostas recusadas (inválidas,
-- excesso por minuto) não contam porque a cota é conferida depois dessas
-- validações; e se a cota estourar, nada é gravado (a transação é desfeita).
-- ---------------------------------------------------------------------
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
  select id, tipo, gab, alts, dono into v_q from public.questoes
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
  -- planos (0009): cota diária de questões (primeira resposta do dia a cada questão
  -- oficial). cobrar_questao() usa uma chave única por usuário/dia/questão, então
  -- duas respostas simultâneas à mesma questão cobram uma vez só.
  if v_q.dono is null then
    perform public.cobrar_questao(v_q.id);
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

-- ---------------------------------------------------------------------
-- 7) RPCs de administrador
-- ---------------------------------------------------------------------
-- valida as chaves e os tipos de um objeto de limites
create or replace function public.validar_limites(p_limites jsonb) returns void
language plpgsql immutable set search_path = '' as $$
declare k text; v jsonb;
begin
  if p_limites is null then return; end if;
  if jsonb_typeof(p_limites) <> 'object' then
    raise exception 'limites deve ser um objeto JSON.' using errcode = '22023';
  end if;
  for k, v in select key, value from jsonb_each(p_limites) loop
    if k in ('questoes_por_dia', 'cadernos', 'simulados_por_mes', 'ia_mensagens_por_dia') then
      if jsonb_typeof(v) = 'null' then continue; end if;
      if jsonb_typeof(v) <> 'number' or (v)::numeric <> trunc((v)::numeric)
         or (v)::numeric < -1 or (v)::numeric > 1000000 then
        raise exception 'Limite "%" deve ser um inteiro entre -1 e 1000000, ou null (sem limite).', k using errcode = '22023';
      end if;
    elsif k in ('filtros_avancados', 'estatisticas_avancadas') then
      if jsonb_typeof(v) <> 'boolean' then
        raise exception 'Limite "%" deve ser true ou false.', k using errcode = '22023';
      end if;
    else
      raise exception 'Limite desconhecido: "%".', k using errcode = '22023';
    end if;
  end loop;
end $$;
revoke all on function public.validar_limites(jsonb) from public, anon, authenticated;

create or replace function public.admin_planos()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.tem_papel('admin') then
    raise exception 'Só administradores.' using errcode = '42501';
  end if;
  return coalesce((select jsonb_agg(to_jsonb(p) || jsonb_build_object('assinaturas_vigentes',
                     (select count(*) from public.assinaturas a
                       where a.plano_id = p.id and a.status in ('ativa','em_teste')
                         and (a.fim is null or a.fim > now())))
                   order by p.ordem, p.id)
                     from public.planos p), '[]'::jsonb);
end $$;
revoke all on function public.admin_planos() from public, anon;
grant execute on function public.admin_planos() to authenticated;

-- cria ou edita um plano. p_limites é MESCLADO aos limites atuais
-- (para tirar um limite, envie a chave com null). Parâmetros nulos mantêm o
-- valor atual, exceto os preços (null = "a definir").
create or replace function public.admin_salvar_plano(
  p_id text, p_nome text, p_descricao text default null,
  p_preco_mensal_centavos int default null, p_preco_anual_centavos int default null,
  p_limites jsonb default null, p_ativo boolean default null,
  p_recursos jsonb default null, p_ordem int default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_antes jsonb; v_depois jsonb; v_nome text := btrim(coalesce(p_nome, ''));
begin
  if not public.tem_papel('admin') then
    raise exception 'Só administradores.' using errcode = '42501';
  end if;
  if p_id is null or p_id !~ '^[a-z][a-z0-9_]{1,39}$' then
    raise exception 'Identificador de plano inválido (minúsculas, números e _).' using errcode = '22023';
  end if;
  if char_length(v_nome) not between 1 and 60 then
    raise exception 'Nome do plano obrigatório (até 60 caracteres).' using errcode = '22023';
  end if;
  if char_length(coalesce(p_descricao, '')) > 500 then
    raise exception 'Descrição com mais de 500 caracteres.' using errcode = '22023';
  end if;
  if coalesce(p_preco_mensal_centavos, 0) not between 0 and 100000000
     or coalesce(p_preco_anual_centavos, 0) not between 0 and 100000000 then
    raise exception 'Preço inválido (em centavos, 0 ou mais).' using errcode = '22023';
  end if;
  perform public.validar_limites(p_limites);
  if p_recursos is not null and (jsonb_typeof(p_recursos) <> 'array' or jsonb_array_length(p_recursos) > 30
     or exists (select 1 from jsonb_array_elements(p_recursos) e
                 where jsonb_typeof(e) <> 'string' or char_length(e #>> '{}') not between 1 and 200)) then
    raise exception 'recursos deve ser uma lista de até 30 textos (até 200 caracteres cada).' using errcode = '22023';
  end if;
  if p_id = 'gratis' and p_ativo is false then
    raise exception 'O plano Grátis não pode ser desativado (é o plano padrão).' using errcode = '22023';
  end if;

  select to_jsonb(p) into v_antes from public.planos p where id = p_id;
  insert into public.planos as p (id, nome, descricao, preco_mensal_centavos, preco_anual_centavos,
                                  ativo, ordem, limites, recursos)
  values (p_id, v_nome, nullif(btrim(coalesce(p_descricao, '')), ''), p_preco_mensal_centavos, p_preco_anual_centavos,
          coalesce(p_ativo, true), coalesce(p_ordem, 0), coalesce(p_limites, '{}'::jsonb), coalesce(p_recursos, '[]'::jsonb))
  on conflict (id) do update set
    nome = excluded.nome,
    descricao = coalesce(nullif(btrim(coalesce(p_descricao, '')), ''), p.descricao),
    preco_mensal_centavos = excluded.preco_mensal_centavos,
    preco_anual_centavos = excluded.preco_anual_centavos,
    ativo = coalesce(p_ativo, p.ativo),
    ordem = coalesce(p_ordem, p.ordem),
    limites = p.limites || coalesce(p_limites, '{}'::jsonb),
    recursos = coalesce(p_recursos, p.recursos),
    atualizado_em = now()
  returning to_jsonb(p) into v_depois;
  perform public.registrar_auditoria('plano_salvo', 'planos:' || p_id,
                                     jsonb_build_object('antes', v_antes, 'depois', v_depois), auth.uid());
  return v_depois;
end $$;
revoke all on function public.admin_salvar_plano(text, text, text, int, int, jsonb, boolean, jsonb, int) from public, anon;
grant execute on function public.admin_salvar_plano(text, text, text, int, int, jsonb, boolean, jsonb, int) to authenticated;

-- concede um plano manualmente / por cortesia. A assinatura vigente anterior
-- (se houver) é cancelada. Conceder 'gratis' apenas cancela a vigente.
create or replace function public.admin_conceder_plano(
  p_user uuid, p_plano text, p_fim timestamptz default null,
  p_origem text default 'cortesia', p_observacao text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_ant jsonb; v_nova public.assinaturas%rowtype;
begin
  if not public.tem_papel('admin') then
    raise exception 'Só administradores.' using errcode = '42501';
  end if;
  if not exists (select 1 from auth.users where id = p_user) then
    raise exception 'Conta não encontrada.' using errcode = 'P0002';
  end if;
  if not exists (select 1 from public.planos where id = p_plano) then
    raise exception 'Plano não encontrado.' using errcode = 'P0002';
  end if;
  if p_origem is null or p_origem not in ('manual', 'cortesia') then
    raise exception 'Origem deve ser manual ou cortesia.' using errcode = '22023';
  end if;
  if p_fim is not null and p_fim <= now() then
    raise exception 'A data de fim precisa estar no futuro.' using errcode = '22023';
  end if;
  if char_length(coalesce(p_observacao, '')) > 500 then
    raise exception 'Observação com mais de 500 caracteres.' using errcode = '22023';
  end if;

  update public.assinaturas
     set status = 'cancelada', fim = greatest(inicio, least(coalesce(fim, now()), now())), atualizado_em = now()
   where user_id = p_user and status in ('ativa', 'em_teste')
  returning jsonb_build_object('id', id, 'plano_id', plano_id, 'origem', origem) into v_ant;

  if p_plano <> 'gratis' then
    insert into public.assinaturas (user_id, plano_id, status, origem, inicio, fim, concedido_por, observacao)
    values (p_user, p_plano, 'ativa', p_origem, now(), p_fim, auth.uid(), nullif(btrim(coalesce(p_observacao, '')), ''))
    returning * into v_nova;
  end if;
  perform public.registrar_auditoria('plano_concedido', 'assinaturas:' || coalesce(v_nova.id::text, 'cancelada'),
    jsonb_build_object('usuario', p_user, 'plano', p_plano, 'origem', p_origem, 'fim', p_fim, 'anterior', v_ant),
    auth.uid());
  return jsonb_build_object('usuario', p_user, 'plano', p_plano, 'assinatura', v_nova.id,
                            'fim', p_fim, 'anterior', v_ant);
end $$;
revoke all on function public.admin_conceder_plano(uuid, text, timestamptz, text, text) from public, anon;
grant execute on function public.admin_conceder_plano(uuid, text, timestamptz, text, text) to authenticated;

-- define uma configuração. Chaves conhecidas têm o tipo conferido.
create or replace function public.admin_definir_configuracao(p_chave text, p_valor jsonb, p_publica boolean default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_antes jsonb; v_depois public.configuracoes%rowtype;
begin
  if not public.tem_papel('admin') then
    raise exception 'Só administradores.' using errcode = '42501';
  end if;
  if p_chave is null or p_chave !~ '^[a-z][a-z0-9_]{1,62}$' then
    raise exception 'Chave inválida (minúsculas, números e _).' using errcode = '22023';
  end if;
  if p_valor is null then
    raise exception 'Valor obrigatório (use null em JSON para limpar).' using errcode = '22023';
  end if;
  if p_chave = 'cobranca_ativa' and jsonb_typeof(p_valor) <> 'boolean' then
    raise exception 'cobranca_ativa deve ser true ou false.' using errcode = '22023';
  end if;
  if pg_column_size(p_valor) > 16384 then
    raise exception 'Valor grande demais.' using errcode = '22023';
  end if;
  select valor into v_antes from public.configuracoes where chave = p_chave;
  insert into public.configuracoes as c (chave, valor, publica, atualizado_em, atualizado_por)
  values (p_chave, p_valor, coalesce(p_publica, false), now(), auth.uid())
  on conflict (chave) do update set valor = excluded.valor, publica = coalesce(p_publica, c.publica),
    atualizado_em = now(), atualizado_por = auth.uid()
  returning * into v_depois;
  perform public.registrar_auditoria('configuracao_alterada', 'configuracoes:' || p_chave,
    jsonb_build_object('antes', v_antes, 'depois', p_valor, 'publica', v_depois.publica), auth.uid());
  return jsonb_build_object('chave', v_depois.chave, 'valor', v_depois.valor, 'publica', v_depois.publica);
end $$;
revoke all on function public.admin_definir_configuracao(text, jsonb, boolean) from public, anon;
grant execute on function public.admin_definir_configuracao(text, jsonb, boolean) to authenticated;

-- ---------------------------------------------------------------------
-- RPCs públicas (também para visitantes sem login)
-- ---------------------------------------------------------------------
create or replace function public.planos_publicos()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'nome', nome, 'descricao', descricao,
           'preco_mensal_centavos', preco_mensal_centavos, 'preco_anual_centavos', preco_anual_centavos,
           'limites', limites, 'recursos', recursos, 'ordem', ordem) order by ordem, id), '[]'::jsonb)
    from public.planos where ativo
$$;
revoke all on function public.planos_publicos() from public;
grant execute on function public.planos_publicos() to anon, authenticated;

create or replace function public.configuracoes_publicas()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_object_agg(chave, valor), '{}'::jsonb) from public.configuracoes where publica
$$;
revoke all on function public.configuracoes_publicas() from public;
grant execute on function public.configuracoes_publicas() to anon, authenticated;

-- ---------------------------------------------------------------------
-- sincronizar_respostas (0002) também passa pela cota: uma questão oficial
-- que ainda não tinha resposta conta como questão do dia. As que passariam do
-- limite não são gravadas (não liberam gabarito/comentário); a v2 devolve quais
-- ficaram pendentes e a versão antiga recusa o lote (nada liberado, nada perdido).
-- Mesma assinatura e mesmo comportamento da 0002 fora isso.
-- ---------------------------------------------------------------------
-- v2: grava o que cabe na cota e devolve {gravadas, pendentes:[ids]}; as pendentes
-- (acima do limite) não são gravadas nem cobradas e o navegador as reenvia depois.
-- Assim um acúmulo maior que a cota de um dia vai sendo enviado ao longo dos dias.
create or replace function public.sincronizar_respostas_v2(p_itens jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_n int; v_id text; v_bloq text[] := '{}';
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  if jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) > 1000 then
    raise exception 'Envie no máximo 1.000 respostas por vez.' using errcode = '22023';
  end if;
  for v_id in
    select distinct q.id
      from jsonb_to_recordset(p_itens) as x(questao_id text, marcada text)
      join public.questoes q on q.id = x.questao_id and q.dono is null
     where x.marcada ~ '^[A-E]$'
       and not exists (select 1 from public.respostas r where r.user_id = v_uid and r.questao_id = q.id)
     order by q.id
  loop
    begin
      perform public.cobrar_questao(v_id);
    exception when sqlstate 'P0001' then
      if sqlerrm like 'limite_plano:%' then v_bloq := v_bloq || v_id; else raise; end if;
    end;
  end loop;
  insert into public.respostas as r (user_id, questao_id, marcada, acertou, acertos, erros, respondida_em)
  select v_uid, q.id, x.marcada, (x.marcada = q.gab),
         least(greatest(coalesce(x.acertos, 0), 0), 1000), least(greatest(coalesce(x.erros, 0), 0), 1000),
         least(coalesce(x.respondida_em, now()), now())
  from jsonb_to_recordset(p_itens) as x(questao_id text, marcada text, acertos int, erros int, respondida_em timestamptz)
  join public.questoes q on q.id = x.questao_id and (q.dono is null or q.dono = v_uid)
  where x.marcada ~ '^[A-E]$' and not (q.id = any (v_bloq))
  on conflict (user_id, questao_id) do update set
    marcada = excluded.marcada, acertou = excluded.acertou, acertos = excluded.acertos,
    erros = excluded.erros, respondida_em = excluded.respondida_em
  where (excluded.acertos + excluded.erros) > (r.acertos + r.erros)
     or ((excluded.acertos + excluded.erros) = (r.acertos + r.erros) and excluded.respondida_em > r.respondida_em);
  get diagnostics v_n = row_count;
  return jsonb_build_object('gravadas', v_n, 'pendentes', to_jsonb(v_bloq));
end $$;
revoke all on function public.sincronizar_respostas_v2(jsonb) from public, anon;
grant execute on function public.sincronizar_respostas_v2(jsonb) to authenticated;

create or replace function public.sincronizar_respostas(p_itens jsonb)
returns int language plpgsql security definer set search_path = '' as $$
declare v_r jsonb;
begin
  v_r := public.sincronizar_respostas_v2(p_itens);
  -- versão antiga (navegador sem a v2): se algo ficou acima da cota, recusa o lote
  -- inteiro (o raise desfaz o que a v2 gravou) para o navegador manter tudo pendente.
  if jsonb_array_length(v_r->'pendentes') > 0 then
    raise exception 'limite_plano: questoes_por_dia — % resposta(s) acima do limite diário ficaram pendentes.', jsonb_array_length(v_r->'pendentes')
      using errcode = 'P0001';
  end if;
  return (v_r->>'gravadas')::int;
end $$;
revoke all on function public.sincronizar_respostas(jsonb) from public, anon;
grant execute on function public.sincronizar_respostas(jsonb) to authenticated;

-- ---------------------------------------------------------------------
-- exportar_meus_dados (0006) passa a incluir assinaturas e uso da cota.
-- Corpo igual ao da 0006; só a lista de tabelas opcionais cresceu e o campo
-- concedido_por (quem concedeu, outra pessoa) é retirado.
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
  foreach v_tab in array array['anotacoes', 'denuncias', 'assinaturas', 'uso_diario', 'uso_questoes_dia'] loop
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
