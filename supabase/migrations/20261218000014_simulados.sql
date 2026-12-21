-- =====================================================================
-- Fase 1 · Sprint 5 · Migração 0014 — simulados v1 (somente aditiva)
-- Rodar DEPOIS das migrações 0002–0012 (usa questoes, respostas, tentativas,
-- validar_filtros_questoes/filtro_questoes_txt da 0004, registrar_auditoria
-- da 0006; cobrar_questao/consumir_cota da 0009 e o gatilho de revisão da
-- 0011 são usados SE existirem). Não depende da 0013 (cadernos).
-- Pode rodar de novo sem perder dados. Não apaga tabelas, colunas nem linhas.
--
-- O que faz:
--  1. regras_banca (codigo, nome, penalidade, em_branco_permitido, descricao):
--     penalidade = fração de um acerto descontada por erro ('padrao' 0,
--     'cebraspe' 1 = um erro anula um acerto). em_branco_permitido = false faz
--     a questão em branco contar como erro na nota líquida. Leitura para quem
--     está logado; gravação só pela RPC admin_salvar_regra_banca (auditada).
--  2. simulados + simulado_questoes. As respostas ficam gravadas SEM correção
--     até a finalização (nenhuma RPC devolve gabarito/comentário enquanto o
--     simulado está em andamento). Leitura direta só das próprias linhas;
--     escrita só pelas RPCs.
--  3. RPCs (todas security definer, isoladas por auth.uid()):
--     criar_simulado, simulado_questoes_lista, responder_simulado,
--     finalizar_simulado, resultado_simulado, meus_simulados,
--     abandonar_simulado, admin_salvar_regra_banca.
--     Simulado de outra pessoa = "Simulado não encontrado." (P0002), sem
--     diferenciar de id inexistente.
--
-- Prazo: prazo_em = iniciado_em + duracao_min, calculado no servidor.
-- Respostas depois do prazo são recusadas (tolerância de 2 s para a latência
-- da rede). Qualquer chamada de finalizar/lista/resultado/meus_simulados
-- depois do prazo finaliza o simulado com as respostas gravadas até ali.
--
-- Finalização (no servidor): acertos, erros, brancos, nota bruta (= acertos),
-- nota líquida = acertos − penalidade × erros (brancos contam como erro se a
-- regra não permite branco), notas ponderadas por matéria com os pesos
-- (peso ausente = 1), tempo. Cada questão RESPONDIDA vira uma linha em
-- tentativas (origem 'simulado', criada_em = hora em que foi respondida) e
-- atualiza respostas como responder() — assim revisão (gatilho da 0011),
-- desempenho (0012) e o banco de questões enxergam o simulado.
-- Cota (0009): cada questão oficial respondida passa por cobrar_questao().
-- Se o plano recusar (limite_plano), o simulado é finalizado mesmo assim e
-- a nota conta normalmente, mas aquela questão NÃO vira tentativa/resposta
-- (simulado_questoes.contabilizada = false; resultado.nao_contabilizadas).
-- Criar um simulado consome 1 de 'simulados_por_mes' (consumir_cota, se
-- existir); acima do limite do plano a criação é recusada.
--
-- Fora do escopo (futuro): ranking entre usuários, simulados compartilhados,
-- tempo por questão.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) Regras de banca
-- ---------------------------------------------------------------------
create table if not exists public.regras_banca (
  codigo              text primary key check (codigo ~ '^[a-z][a-z0-9_]{1,39}$'),
  nome                text not null check (char_length(nome) between 1 and 80),
  penalidade          numeric(6,4) not null default 0 check (penalidade between 0 and 10),
  em_branco_permitido boolean not null default true,
  descricao           text check (descricao is null or char_length(descricao) <= 500),
  atualizado_em       timestamptz not null default now()
);
alter table public.regras_banca enable row level security;
drop policy if exists "ler regras de banca" on public.regras_banca;
create policy "ler regras de banca" on public.regras_banca for select to authenticated using (true);
revoke all on public.regras_banca from public, anon, authenticated;
grant select on public.regras_banca to authenticated;

insert into public.regras_banca (codigo, nome, penalidade, em_branco_permitido, descricao) values
  ('padrao', 'Padrão (sem penalidade)', 0, true, 'Erro não desconta: a nota é o número de acertos.'),
  ('cebraspe', 'Cebraspe (um erro anula um acerto)', 1, true,
   'Cada resposta errada anula uma certa; em branco não pontua nem desconta.')
on conflict (codigo) do nothing;

create or replace function public.admin_salvar_regra_banca(
  p_codigo text, p_nome text, p_penalidade numeric, p_em_branco_permitido boolean default true,
  p_descricao text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_cod text := lower(btrim(coalesce(p_codigo, ''))); v_antes jsonb; v_r public.regras_banca%rowtype;
begin
  if not public.tem_papel('admin') then
    raise exception 'Só administradores.' using errcode = '42501';
  end if;
  if v_cod !~ '^[a-z][a-z0-9_]{1,39}$' then
    raise exception 'Código inválido (letras minúsculas, números e _).' using errcode = '22023';
  end if;
  if char_length(btrim(coalesce(p_nome, ''))) not between 1 and 80 then
    raise exception 'Nome deve ter de 1 a 80 caracteres.' using errcode = '22023';
  end if;
  if p_penalidade is null or p_penalidade < 0 or p_penalidade > 10 then
    raise exception 'Penalidade deve estar entre 0 e 10.' using errcode = '22023';
  end if;
  if p_descricao is not null and char_length(p_descricao) > 500 then
    raise exception 'Descrição com no máximo 500 caracteres.' using errcode = '22023';
  end if;
  select to_jsonb(r) into v_antes from public.regras_banca r where r.codigo = v_cod;
  insert into public.regras_banca as r (codigo, nome, penalidade, em_branco_permitido, descricao, atualizado_em)
  values (v_cod, btrim(p_nome), round(p_penalidade, 4), coalesce(p_em_branco_permitido, true),
          nullif(btrim(p_descricao), ''), now())
  on conflict (codigo) do update set
    nome = excluded.nome, penalidade = excluded.penalidade,
    em_branco_permitido = excluded.em_branco_permitido, descricao = excluded.descricao,
    atualizado_em = now()
  returning * into v_r;
  perform public.registrar_auditoria('regra_banca_salva', 'regra_banca:' || v_cod,
    jsonb_build_object('antes', v_antes, 'depois', to_jsonb(v_r)), auth.uid());
  return to_jsonb(v_r);
end $$;
revoke all on function public.admin_salvar_regra_banca(text, text, numeric, boolean, text) from public, anon;
grant execute on function public.admin_salvar_regra_banca(text, text, numeric, boolean, text) to authenticated;

-- ---------------------------------------------------------------------
-- 2) Simulados
-- ---------------------------------------------------------------------
create table if not exists public.simulados (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null references auth.users(id) on delete cascade,
  titulo        text not null check (char_length(titulo) between 1 and 120),
  filtros       jsonb not null default '{}'::jsonb check (jsonb_typeof(filtros) = 'object'),
  regra         text not null references public.regras_banca(codigo),
  pesos         jsonb not null default '{}'::jsonb check (jsonb_typeof(pesos) = 'object'),
  proporcional  boolean not null default false,
  quantidade    int not null check (quantidade between 1 and 120),
  duracao_min   int check (duracao_min is null or duracao_min between 5 and 600),
  status        text not null default 'em_andamento' check (status in ('em_andamento','finalizado','abandonado')),
  iniciado_em   timestamptz not null default now(),
  prazo_em      timestamptz,
  finalizado_em timestamptz,
  resultado     jsonb
);
create index if not exists simulados_user_idx on public.simulados (user_id, iniciado_em desc);
alter table public.simulados enable row level security;
drop policy if exists "meus simulados" on public.simulados;
create policy "meus simulados" on public.simulados for select to authenticated
  using (user_id = (select auth.uid()));
revoke all on public.simulados from public, anon, authenticated;
grant select on public.simulados to authenticated;

create table if not exists public.simulado_questoes (
  simulado_id     uuid not null references public.simulados(id) on delete cascade,
  ordem           int not null check (ordem between 1 and 120),
  questao_id      text not null references public.questoes(id) on delete cascade,
  resposta        text check (resposta is null or resposta ~ '^[A-E]$'),
  respondida_em   timestamptz,
  marcada_revisao boolean not null default false,
  contabilizada   boolean,     -- preenchido ao finalizar: true = virou tentativa; false = cota recusou; null = em branco
  primary key (simulado_id, ordem),
  unique (simulado_id, questao_id)
);
create index if not exists simulado_questoes_questao_idx on public.simulado_questoes (questao_id);
alter table public.simulado_questoes enable row level security;
drop policy if exists "questoes dos meus simulados" on public.simulado_questoes;
create policy "questoes dos meus simulados" on public.simulado_questoes for select to authenticated
  using (exists (select 1 from public.simulados s where s.id = simulado_id and s.user_id = (select auth.uid())));
revoke all on public.simulado_questoes from public, anon, authenticated;
grant select on public.simulado_questoes to authenticated;

-- ---------------------------------------------------------------------
-- 3) Funções internas
-- ---------------------------------------------------------------------
-- pesos: objeto { "matéria": número entre 0 e 100 }, no máximo 200 chaves
create or replace function public.simulado_validar_pesos(p_pesos jsonb)
returns jsonb language plpgsql immutable set search_path = '' as $$
declare k text; v jsonb;
begin
  if p_pesos is null or jsonb_typeof(p_pesos) = 'null' then return '{}'::jsonb; end if;
  if jsonb_typeof(p_pesos) <> 'object' then
    raise exception 'Pesos devem ser um objeto { matéria: peso }.' using errcode = '22023';
  end if;
  if (select count(*) from jsonb_object_keys(p_pesos)) > 200 then
    raise exception 'No máximo 200 matérias com peso.' using errcode = '22023';
  end if;
  for k, v in select key, value from jsonb_each(p_pesos) loop
    if char_length(k) not between 1 and 200 or jsonb_typeof(v) <> 'number'
       or (v)::numeric < 0 or (v)::numeric > 100 then
      raise exception 'Peso inválido para "%": use um número de 0 a 100.', left(k, 60) using errcode = '22023';
    end if;
  end loop;
  return p_pesos;
end $$;
revoke all on function public.simulado_validar_pesos(jsonb) from public, anon, authenticated;

-- rótulo da matéria usado nos pesos e no resultado
create or replace function public.simulado_materia(p_materia text)
returns text language sql immutable set search_path = '' as $$
  select coalesce(nullif(btrim(p_materia), ''), '(sem matéria)')
$$;
revoke all on function public.simulado_materia(text) from public, anon, authenticated;

-- busca o simulado de quem chama, travado; outro dono = não encontrado
create or replace function public.simulado_do_usuario(p_id uuid)
returns public.simulados language plpgsql security definer set search_path = '' as $$
declare v_s public.simulados%rowtype;
begin
  if auth.uid() is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  select * into v_s from public.simulados where id = p_id and user_id = auth.uid() for update;
  if not found then raise exception 'Simulado não encontrado.' using errcode = 'P0002'; end if;
  return v_s;
end $$;
revoke all on function public.simulado_do_usuario(uuid) from public, anon, authenticated;

-- prazo vencido (com 2 s de tolerância para a latência)
create or replace function public.simulado_vencido(p_s public.simulados)
returns boolean language sql stable set search_path = '' as $$
  select p_s.status = 'em_andamento' and p_s.prazo_em is not null and now() > p_s.prazo_em + interval '2 seconds'
$$;
revoke all on function public.simulado_vencido(public.simulados) from public, anon, authenticated;

-- Finaliza (interna). Supõe a linha já travada por simulado_do_usuario.
create or replace function public.simulado_finalizar(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid   uuid := auth.uid();
  v_s     public.simulados%rowtype;
  v_regra public.regras_banca%rowtype;
  v_it    record;
  v_cont  boolean;
  v_ok    boolean;
  v_quando timestamptz;
  v_tem_cota boolean := to_regprocedure('public.cobrar_questao(text)') is not null;
  v_res   jsonb;
  v_pen   numeric;
  v_fim   timestamptz;
begin
  select * into v_s from public.simulados where id = p_id and user_id = v_uid for update;
  if not found then raise exception 'Simulado não encontrado.' using errcode = 'P0002'; end if;
  if v_s.status = 'finalizado' then return v_s.resultado; end if;
  if v_s.status <> 'em_andamento' then
    raise exception 'Simulado abandonado não pode ser finalizado.' using errcode = '55000';
  end if;
  select * into v_regra from public.regras_banca where codigo = v_s.regra;
  v_pen := coalesce(v_regra.penalidade, 0);
  v_fim := case when v_s.prazo_em is not null then least(now(), v_s.prazo_em) else now() end;

  -- 1) cada resposta vira tentativa (na ordem em que foi respondida)
  for v_it in
    select sq.ordem, sq.questao_id, sq.resposta, sq.respondida_em, q.gab, q.dono
      from public.simulado_questoes sq
      join public.questoes q on q.id = sq.questao_id
     where sq.simulado_id = p_id and sq.resposta is not null
     order by sq.respondida_em, sq.ordem
  loop
    v_cont := true;
    if v_it.dono is null and v_tem_cota then
      begin
        perform public.cobrar_questao(v_it.questao_id);
      exception when sqlstate 'P0001' then
        if sqlerrm like 'limite_plano:%' then v_cont := false; else raise; end if;
      end;
    end if;
    update public.simulado_questoes set contabilizada = v_cont
     where simulado_id = p_id and ordem = v_it.ordem;
    if not v_cont then continue; end if;
    v_ok := (v_it.resposta = v_it.gab);
    v_quando := least(coalesce(v_it.respondida_em, now()), now());
    -- o cartão de revisão (0011) não pode andar para trás no tempo
    if to_regclass('public.revisoes') is not null then
      select greatest(v_quando, coalesce(max(r.ultima_revisao), v_quando)) into v_quando
        from public.revisoes r where r.user_id = v_uid and r.questao_id = v_it.questao_id;
    end if;
    insert into public.tentativas (user_id, questao_id, resposta, correta, tempo_ms, origem, criada_em)
    values (v_uid, v_it.questao_id, v_it.resposta, v_ok, null, 'simulado', v_quando);
    insert into public.respostas as r (user_id, questao_id, marcada, acertou, acertos, erros, respondida_em)
    values (v_uid, v_it.questao_id, v_it.resposta, v_ok, case when v_ok then 1 else 0 end,
            case when v_ok then 0 else 1 end, v_quando)
    on conflict (user_id, questao_id) do update set
      -- a última resposta só muda se a do simulado for mais nova (respondeu a mesma questão
      -- depois, em Questões ou noutro simulado: aquela continua valendo); contadores sempre somam
      marcada = case when r.respondida_em is null or excluded.respondida_em >= r.respondida_em then excluded.marcada else r.marcada end,
      acertou = case when r.respondida_em is null or excluded.respondida_em >= r.respondida_em then excluded.acertou else r.acertou end,
      acertos = r.acertos + excluded.acertos, erros = r.erros + excluded.erros,
      respondida_em = greatest(r.respondida_em, excluded.respondida_em);
  end loop;

  -- 2) notas
  with itens as (
    select public.simulado_materia(q.materia) as materia, sq.resposta,
           case when sq.resposta is null then 'branco' when sq.resposta = q.gab then 'certa' else 'errada' end as sit,
           sq.contabilizada
      from public.simulado_questoes sq join public.questoes q on q.id = sq.questao_id
     where sq.simulado_id = p_id
  ), pm as (
    select materia,
           coalesce((v_s.pesos ->> materia)::numeric, 1) as peso,
           count(*) as total,
           count(*) filter (where sit = 'certa') as acertos,
           count(*) filter (where sit = 'errada') as erros,
           count(*) filter (where sit = 'branco') as brancos
      from itens group by materia
  ), pm2 as (
    select pm.*,
           pm.acertos - v_pen * (pm.erros + case when v_regra.em_branco_permitido then 0 else pm.brancos end) as liquida
      from pm
  )
  select jsonb_build_object(
    'versao', 1,
    'regra', jsonb_build_object('codigo', v_regra.codigo, 'nome', v_regra.nome,
                                'penalidade', v_pen, 'em_branco_permitido', v_regra.em_branco_permitido),
    'total', coalesce(sum(total), 0),
    'acertos', coalesce(sum(acertos), 0),
    'erros', coalesce(sum(erros), 0),
    'brancos', coalesce(sum(brancos), 0),
    'nota_bruta', coalesce(sum(acertos), 0),
    'nota_liquida', round(coalesce(sum(liquida), 0), 4),
    'nota_maxima', coalesce(sum(total), 0),
    'percentual_liquido', round(coalesce(sum(liquida), 0) / nullif(sum(total), 0), 4),
    'nota_ponderada', round(coalesce(sum(peso * liquida), 0), 4),
    'nota_ponderada_maxima', round(coalesce(sum(peso * total), 0), 4),
    'percentual_ponderado', round(sum(peso * liquida) / nullif(sum(peso * total), 0), 4),
    'por_materia', coalesce(jsonb_agg(jsonb_build_object(
        'materia', materia, 'peso', peso, 'total', total, 'acertos', acertos, 'erros', erros,
        'brancos', brancos, 'nota_liquida', round(liquida, 4), 'nota_ponderada', round(peso * liquida, 4),
        'maximo_ponderado', round(peso * total, 4)) order by materia), '[]'::jsonb),
    'tempo_s', greatest(0, floor(extract(epoch from (v_fim - v_s.iniciado_em))))::int,
    'encerrado_por', case when v_s.prazo_em is not null and now() > v_s.prazo_em then 'prazo' else 'usuario' end,
    'contabilizadas', (select count(*) from itens where contabilizada),
    'nao_contabilizadas', (select count(*) from itens where contabilizada = false))
  into v_res from pm2;

  update public.simulados set status = 'finalizado', finalizado_em = now(), resultado = v_res
   where id = p_id;
  return v_res;
end $$;
revoke all on function public.simulado_finalizar(uuid) from public, anon, authenticated;

-- dados do simulado para o site (sem o resultado completo)
create or replace function public.simulado_cabecalho(p_s public.simulados)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'id', p_s.id, 'titulo', p_s.titulo, 'status', p_s.status, 'filtros', p_s.filtros,
    'regra', p_s.regra, 'regra_nome', r.nome, 'penalidade', r.penalidade,
    'em_branco_permitido', r.em_branco_permitido, 'pesos', p_s.pesos, 'proporcional', p_s.proporcional,
    'quantidade', p_s.quantidade, 'duracao_min', p_s.duracao_min, 'iniciado_em', p_s.iniciado_em,
    'prazo_em', p_s.prazo_em, 'finalizado_em', p_s.finalizado_em, 'agora', now())
  from public.regras_banca r where r.codigo = p_s.regra
$$;
revoke all on function public.simulado_cabecalho(public.simulados) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 4) RPCs
-- ---------------------------------------------------------------------
-- Filtros: as mesmas chaves de buscar_questoes (area, banca, prova, materia,
-- ano, tipo, src, texto, status, favoritas) e, além delas, "materias"
-- (lista de matérias, qualquer uma). Questões elegíveis: oficiais ATIVAS
-- (situacao = 'ativa') e as da própria conta.
-- p_proporcional = true: a quantidade é repartida entre as matérias
-- elegíveis em proporção aos pesos (peso ausente = 1, ou seja, partes iguais;
-- peso 0 = a matéria fica de fora), pelo método de Sainte-Laguë; matéria com
-- poucas questões recebe o que tem e a sobra vai para as outras.
-- p_proporcional = false: sorteio simples entre todas as elegíveis.
-- As questões ficam agrupadas por matéria (como numa prova) e sorteadas dentro dela.
create or replace function public.criar_simulado(
  p_titulo text, p_filtros jsonb default '{}', p_quantidade int default 20,
  p_regra text default 'padrao', p_duracao_min int default null,
  p_proporcional boolean default false, p_pesos jsonb default '{}')
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_uid    uuid := auth.uid();
  f        jsonb;
  v_pesos  jsonb;
  v_tit    text := btrim(coalesce(p_titulo, ''));
  v_tsq    tsquery;
  v_status text;
  v_mats   text[];
  v_id     uuid;
  v_disp   int;
  c_id     text[];
  c_mat    text[];
  c_r      double precision[];
  -- repartição proporcional
  a_mat    text[];
  a_disp   int[];
  a_peso   numeric[];
  a_cota   int[];
  v_best   int;
  v_bval   numeric;
  v_val    numeric;
  i        int;
  k        int;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  if char_length(v_tit) not between 1 and 120 then
    raise exception 'Dê um título de 1 a 120 caracteres.' using errcode = '22023';
  end if;
  if p_quantidade is null or p_quantidade not between 5 and 120 then
    raise exception 'Quantidade deve ser de 5 a 120 questões.' using errcode = '22023';
  end if;
  if p_duracao_min is not null and p_duracao_min not between 5 and 600 then
    raise exception 'Duração deve ser de 5 a 600 minutos (ou sem cronômetro).' using errcode = '22023';
  end if;
  if not exists (select 1 from public.regras_banca where codigo = coalesce(p_regra, 'padrao')) then
    raise exception 'Regra de correção desconhecida.' using errcode = '22023';
  end if;
  f := public.validar_filtros_questoes(p_filtros);
  if f ? 'materias' then
    if jsonb_typeof(f -> 'materias') <> 'array' or jsonb_array_length(f -> 'materias') > 100
       or exists (select 1 from jsonb_array_elements(f -> 'materias') e where jsonb_typeof(e) <> 'string') then
      raise exception 'Filtro "materias" deve ser uma lista de textos.' using errcode = '22023';
    end if;
    select array_agg(e) into v_mats from jsonb_array_elements_text(f -> 'materias') e where btrim(e) <> '';
  end if;
  v_pesos := public.simulado_validar_pesos(p_pesos);

  -- limites contra abuso: 30 criações por hora, 5 em andamento ao mesmo tempo
  if (select count(*) from public.simulados where user_id = v_uid and iniciado_em > now() - interval '1 hour') >= 30 then
    raise exception 'Muitos simulados criados em pouco tempo. Aguarde um pouco.' using errcode = 'P0001';
  end if;
  if (select count(*) from public.simulados s where s.user_id = v_uid and s.status = 'em_andamento'
        and not public.simulado_vencido(s)) >= 5 then
    raise exception 'Você já tem 5 simulados em andamento. Finalize ou abandone um deles.' using errcode = 'P0001';
  end if;

  v_tsq := public.questao_tsquery(public.filtro_questoes_txt(f, 'texto'));
  v_status := coalesce(public.filtro_questoes_txt(f, 'status'), 'todas');

  -- elegíveis (mesmos filtros de buscar_questoes, visibilidade mais estrita: oficiais ativas),
  -- já sorteadas: c_r é a chave aleatória de cada questão
  select coalesce(array_agg(x.id), '{}'), coalesce(array_agg(x.materia), '{}'), coalesce(array_agg(x.r), '{}')
    into c_id, c_mat, c_r
    from (
  select q.id, public.simulado_materia(q.materia) as materia, random() as r
    from public.questoes q
    left join public.respostas r on r.user_id = v_uid and r.questao_id = q.id
   where ((q.dono is null and q.situacao = 'ativa') or q.dono = v_uid)
     and (public.filtro_questoes_txt(f, 'area')    is null or q.area    = public.filtro_questoes_txt(f, 'area'))
     and (public.filtro_questoes_txt(f, 'banca')   is null or q.banca   = public.filtro_questoes_txt(f, 'banca'))
     and (public.filtro_questoes_txt(f, 'prova')   is null or q.prova   = public.filtro_questoes_txt(f, 'prova'))
     and (public.filtro_questoes_txt(f, 'materia') is null or q.materia = public.filtro_questoes_txt(f, 'materia'))
     and (v_mats is null or q.materia = any (v_mats))
     and (public.filtro_questoes_txt(f, 'ano')     is null or q.ano     = public.filtro_questoes_txt(f, 'ano')::int)
     and (public.filtro_questoes_txt(f, 'tipo')    is null or q.tipo    = public.filtro_questoes_txt(f, 'tipo'))
     and (public.filtro_questoes_txt(f, 'src')     is null or q.src     = public.filtro_questoes_txt(f, 'src'))
     and (v_tsq is null or public.questao_tsv(q.ctx, q.enun, q.alts) @@ v_tsq)
     and (v_status = 'todas'
          or (v_status = 'respondidas'     and r.questao_id is not null)
          or (v_status = 'nao_respondidas' and r.questao_id is null)
          or (v_status = 'acertadas'       and r.acertou)
          or (v_status = 'erradas'         and r.acertou = false))
     and (coalesce(f -> 'favoritas', 'false'::jsonb) <> 'true'::jsonb
          or exists (select 1 from public.favoritos fv where fv.user_id = v_uid and fv.questao_id = q.id))
     -- proporcional: matéria com peso 0 fica de fora
     and (not coalesce(p_proporcional, false)
          or coalesce((v_pesos ->> public.simulado_materia(q.materia))::numeric, 1) > 0)
    ) x;
  v_disp := cardinality(c_id);
  if v_disp < p_quantidade then
    raise exception 'Só há % questões com esses filtros (pedidas: %).', v_disp, p_quantidade
      using errcode = 'P0001', hint = jsonb_build_object('disponiveis', v_disp)::text;
  end if;

  -- 'simulados_por_mes' do plano (0009), se existir
  if to_regprocedure('public.consumir_cota(text,integer)') is not null then
    perform public.consumir_cota('simulados_por_mes', 1);
  end if;

  insert into public.simulados (user_id, titulo, filtros, regra, pesos, proporcional, quantidade, duracao_min, prazo_em)
  values (v_uid, v_tit, f, coalesce(p_regra, 'padrao'), v_pesos, coalesce(p_proporcional, false), p_quantidade,
          p_duracao_min, case when p_duracao_min is not null then now() + make_interval(mins => p_duracao_min) end)
  returning id into v_id;

  if coalesce(p_proporcional, false) then
    -- matérias em ordem aleatória (desempate sem favorecer a ordem alfabética)
    select array_agg(materia order by rnd), array_agg(n order by rnd), array_agg(peso order by rnd)
      into a_mat, a_disp, a_peso
      from (select c.materia, count(*)::int n, coalesce((v_pesos ->> c.materia)::numeric, 1) peso, random() rnd
              from unnest(c_id, c_mat, c_r) as c(id, materia, r) group by c.materia) x;
    a_cota := array_fill(0, array[array_length(a_mat, 1)]);
    for k in 1 .. p_quantidade loop
      v_best := null; v_bval := null;
      for i in 1 .. array_length(a_mat, 1) loop
        if a_cota[i] < a_disp[i] then
          v_val := a_peso[i] / (2 * a_cota[i] + 1);   -- Sainte-Laguë
          if v_bval is null or v_val > v_bval then v_best := i; v_bval := v_val; end if;
        end if;
      end loop;
      exit when v_best is null;
      a_cota[v_best] := a_cota[v_best] + 1;
    end loop;
    insert into public.simulado_questoes (simulado_id, ordem, questao_id)
    select v_id, row_number() over (order by x.materia, x.r), x.id
      from (select c.id, c.materia, c.r, row_number() over (partition by c.materia order by c.r) rn
              from unnest(c_id, c_mat, c_r) as c(id, materia, r)) x
      join unnest(a_mat, a_cota) as m(materia, cota) on m.materia = x.materia
     where x.rn <= m.cota;
  else
    insert into public.simulado_questoes (simulado_id, ordem, questao_id)
    select v_id, row_number() over (order by x.materia, x.r), x.id
      from (select c.id, c.materia, c.r from unnest(c_id, c_mat, c_r) as c(id, materia, r)
             order by c.r limit p_quantidade) x;
  end if;
  return v_id;
end $$;
revoke all on function public.criar_simulado(text, jsonb, int, text, int, boolean, jsonb) from public, anon;
grant execute on function public.criar_simulado(text, jsonb, int, text, int, boolean, jsonb) to authenticated;

-- Questões do simulado. Em andamento: SEM gabarito e comentário (gab/obs = null).
-- Prazo vencido: finaliza antes de responder.
create or replace function public.simulado_questoes_lista(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_s public.simulados%rowtype; v_fin boolean;
begin
  v_s := public.simulado_do_usuario(p_id);
  if public.simulado_vencido(v_s) then
    perform public.simulado_finalizar(p_id);
    select * into v_s from public.simulados where id = p_id;
  end if;
  v_fin := v_s.status = 'finalizado';
  return jsonb_build_object(
    'simulado', public.simulado_cabecalho(v_s),
    'questoes', coalesce((select jsonb_agg(jsonb_build_object(
        'ordem', sq.ordem, 'questao_id', q.id, 'src', q.src, 'area', q.area, 'banca', q.banca,
        'orgao', q.orgao, 'ano', q.ano, 'cargo', q.cargo, 'prova', q.prova, 'num', q.num,
        'materia', q.materia, 'tipo', q.tipo, 'ctx', q.ctx, 'enun', q.enun, 'alts', q.alts,
        'img', q.img, 'fonte', q.fonte,
        'gab', case when v_fin then q.gab end, 'obs', case when v_fin then q.obs end,
        'resposta', sq.resposta, 'respondida_em', sq.respondida_em,
        'marcada_revisao', sq.marcada_revisao, 'contabilizada', sq.contabilizada) order by sq.ordem)
      from public.simulado_questoes sq join public.questoes q on q.id = sq.questao_id
      where sq.simulado_id = p_id), '[]'::jsonb));
end $$;
revoke all on function public.simulado_questoes_lista(uuid) from public, anon;
grant execute on function public.simulado_questoes_lista(uuid) to authenticated;

-- Grava (autosave) a resposta de uma questão. p_resposta null/'' = deixar em
-- branco; p_marcada null = não mexe na marcação. Não diz se está certa.
create or replace function public.responder_simulado(p_id uuid, p_questao text, p_resposta text default null, p_marcada boolean default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_s   public.simulados%rowtype;
  v_q   record;
  v_r   text := nullif(upper(btrim(coalesce(p_resposta, ''))), '');
  v_n   int;
begin
  v_s := public.simulado_do_usuario(p_id);
  if v_s.status <> 'em_andamento' then
    raise exception 'Este simulado já foi encerrado.' using errcode = '55000';
  end if;
  if public.simulado_vencido(v_s) then
    raise exception 'Tempo esgotado: a resposta não foi gravada.' using errcode = '55000', hint = 'prazo';
  end if;
  select sq.ordem, q.tipo, q.alts into v_q
    from public.simulado_questoes sq join public.questoes q on q.id = sq.questao_id
   where sq.simulado_id = p_id and sq.questao_id = p_questao;
  if not found then raise exception 'Questão não faz parte deste simulado.' using errcode = 'P0002'; end if;
  if v_r is not null and ((v_q.tipo = 'CE' and v_r not in ('C', 'E'))
     or (v_q.tipo = 'ME' and (v_r !~ '^[A-E]$' or not coalesce(v_q.alts ? v_r, false)))) then
    raise exception 'Resposta inválida.' using errcode = '22023';
  end if;
  update public.simulado_questoes set
    resposta = case when p_resposta is null and p_marcada is not null then resposta else v_r end,
    respondida_em = case when p_resposta is null and p_marcada is not null then respondida_em
                         when v_r is null then null else now() end,
    marcada_revisao = coalesce(p_marcada, marcada_revisao)
   where simulado_id = p_id and ordem = v_q.ordem;
  select count(*) filter (where resposta is not null) into v_n from public.simulado_questoes where simulado_id = p_id;
  return jsonb_build_object('ok', true, 'respondidas', v_n, 'prazo_em', v_s.prazo_em, 'agora', now());
end $$;
revoke all on function public.responder_simulado(uuid, text, text, boolean) from public, anon;
grant execute on function public.responder_simulado(uuid, text, text, boolean) to authenticated;

create or replace function public.finalizar_simulado(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform public.simulado_do_usuario(p_id);
  return public.simulado_finalizar(p_id);
end $$;
revoke all on function public.finalizar_simulado(uuid) from public, anon;
grant execute on function public.finalizar_simulado(uuid) to authenticated;

-- Resultado com gabarito e comentário: só depois de finalizado.
create or replace function public.resultado_simulado(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_s public.simulados%rowtype;
begin
  v_s := public.simulado_do_usuario(p_id);
  if public.simulado_vencido(v_s) then
    perform public.simulado_finalizar(p_id);
    select * into v_s from public.simulados where id = p_id;
  end if;
  if v_s.status = 'em_andamento' then
    raise exception 'O simulado ainda está em andamento.' using errcode = '55000';
  end if;
  if v_s.status = 'abandonado' then
    raise exception 'Simulado abandonado não tem resultado.' using errcode = '55000';
  end if;
  return jsonb_build_object(
    'simulado', public.simulado_cabecalho(v_s),
    'resultado', v_s.resultado,
    'questoes', coalesce((select jsonb_agg(jsonb_build_object(
        'ordem', sq.ordem, 'questao_id', q.id, 'src', q.src, 'area', q.area, 'banca', q.banca,
        'orgao', q.orgao, 'ano', q.ano, 'prova', q.prova, 'num', q.num,
        'materia', public.simulado_materia(q.materia), 'tipo', q.tipo, 'ctx', q.ctx, 'enun', q.enun,
        'alts', q.alts, 'img', q.img, 'fonte', q.fonte, 'gab', q.gab, 'obs', q.obs,
        'resposta', sq.resposta, 'marcada_revisao', sq.marcada_revisao, 'contabilizada', sq.contabilizada,
        'situacao', case when sq.resposta is null then 'branco' when sq.resposta = q.gab then 'certa' else 'errada' end)
        order by sq.ordem)
      from public.simulado_questoes sq join public.questoes q on q.id = sq.questao_id
      where sq.simulado_id = p_id), '[]'::jsonb));
end $$;
revoke all on function public.resultado_simulado(uuid) from public, anon;
grant execute on function public.resultado_simulado(uuid) to authenticated;

-- Histórico (mais recentes primeiro). Finaliza os em andamento com prazo vencido.
create or replace function public.meus_simulados(p_limite int default 50)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_id uuid;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  for v_id in select s.id from public.simulados s
               where s.user_id = v_uid and public.simulado_vencido(s) order by s.iniciado_em for update loop
    perform public.simulado_finalizar(v_id);
  end loop;
  return coalesce((select jsonb_agg(x.j order by x.iniciado_em desc) from (
    select s.iniciado_em, public.simulado_cabecalho(s) || jsonb_build_object(
             'respondidas', (select count(*) from public.simulado_questoes sq where sq.simulado_id = s.id and sq.resposta is not null),
             'marcadas', (select count(*) from public.simulado_questoes sq where sq.simulado_id = s.id and sq.marcada_revisao),
             'total_questoes', (select count(*) from public.simulado_questoes sq where sq.simulado_id = s.id),
             'resumo', case when s.resultado is not null then jsonb_build_object(
                 'acertos', s.resultado -> 'acertos', 'erros', s.resultado -> 'erros', 'brancos', s.resultado -> 'brancos',
                 'nota_liquida', s.resultado -> 'nota_liquida', 'nota_maxima', s.resultado -> 'nota_maxima',
                 'percentual_liquido', s.resultado -> 'percentual_liquido') end) as j
      from public.simulados s where s.user_id = v_uid
     order by s.iniciado_em desc limit least(greatest(coalesce(p_limite, 50), 1), 200)) x), '[]'::jsonb);
end $$;
revoke all on function public.meus_simulados(int) from public, anon;
grant execute on function public.meus_simulados(int) to authenticated;

-- Abandonar: só em andamento; nada vira tentativa e o gabarito não é revelado.
-- Com o prazo vencido o simulado já acabou: finaliza em vez de abandonar.
create or replace function public.abandonar_simulado(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_s public.simulados%rowtype;
begin
  v_s := public.simulado_do_usuario(p_id);
  if public.simulado_vencido(v_s) then
    perform public.simulado_finalizar(p_id);
    return jsonb_build_object('status', 'finalizado');
  end if;
  if v_s.status <> 'em_andamento' then
    raise exception 'Este simulado já foi encerrado.' using errcode = '55000';
  end if;
  update public.simulados set status = 'abandonado', finalizado_em = now() where id = p_id;
  return jsonb_build_object('status', 'abandonado');
end $$;
revoke all on function public.abandonar_simulado(uuid) from public, anon;
grant execute on function public.abandonar_simulado(uuid) to authenticated;
