-- =====================================================================
-- Fase 2 · Sprint 6 · Migração 0018 — taxonomia (matérias, assuntos, bancas
-- e órgãos). Somente aditiva; pode rodar de novo sem perder dados.
-- Rodar DEPOIS das migrações 0002–0015 (não depende da 0016 nem da 0017).
--
-- O que faz:
--  1. Tabelas de referência: bancas, orgaos, disciplinas (matéria dentro de uma
--     área), disciplinas_apelidos (nomes antigos → matéria atual), assuntos
--     (árvore de até 3 níveis) e questao_assuntos. Nomes são únicos sem
--     diferenciar maiúsculas, acentos e espaços repetidos (taxo_norm).
--     Leitura para quem está logado; gravação só pelas RPCs.
--  2. questoes ganha disciplina_id, banca_id e orgao_id. As colunas de texto
--     (area, banca, orgao, materia) CONTINUAM e são a forma exibida e usada
--     pelos filtros; nada muda para o site antigo.
--  3. Gatilho em questoes: calcula os três ids a partir do texto, sempre (o que
--     vier do navegador nesses campos é ignorado).
--       · questão oficial: a matéria (e a grafia da área) vira o nome oficial da
--         taxonomia, seguindo os apelidos; referência que não existe é criada.
--         Por isso recarregar as oficiais não ressuscita um nome antigo.
--       · questão de usuário: só casa com o que já existe; não cria referência
--         e não altera o texto da pessoa.
--  4. Preenche o que já está no banco (backfill em lote).
--  5. RPCs da equipe (admin e editor, com auditoria): admin_taxonomia,
--     admin_salvar_disciplina, admin_mesclar_disciplinas, admin_salvar_assunto,
--     admin_classificar_questoes, admin_questoes_taxonomia.
--  6. Filtro novo "assunto" (id; inclui os subassuntos) em buscar_questoes,
--     contar_questoes, cadernos e criar_simulado — mesmas assinaturas e mesmos
--     retornos de antes. RPC assuntos_filtros() lista os assuntos para o aluno.
--
-- Renomear ou mesclar uma matéria:
--  · as questões oficiais passam a mostrar o nome novo; o antigo vira apelido;
--  · cadernos cujo filtro usa o nome antigo passam a usar o novo (menos os que
--    só pegam "minhas questões", porque o texto dessas questões não muda);
--  · simulados EM ANDAMENTO: o peso da matéria acompanha o nome novo. Numa
--    mesclagem, o peso da matéria unida é a média ponderada pela quantidade de
--    questões de cada uma na prova (a nota máxima ponderada não muda).
--    Simulados finalizados ficam como estão;
--  · na mesclagem a matéria de origem é desativada, nunca apagada.
--
-- Atenção: rodar de novo a 0004, a 0013 ou a 0014 recria as funções de busca
-- sem o filtro de assunto. Depois delas, rode esta de novo.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) Referências
-- ---------------------------------------------------------------------
-- forma de comparação: sem acento, minúsculas, espaços simples
create or replace function public.taxo_norm(p text) returns text
language sql immutable parallel safe set search_path = '' as $$
  select pg_catalog.btrim(pg_catalog.lower(pg_catalog.regexp_replace(pg_catalog.regexp_replace(
           pg_catalog.normalize(coalesce(p, ''), 'NFD'), '[\u0300-\u036f]', '', 'g'), '\s+', ' ', 'g')))
$$;
-- forma guardada de um nome: espaços simples, sem espaços nas pontas
create or replace function public.taxo_nome(p text) returns text
language sql immutable parallel safe set search_path = '' as $$
  select pg_catalog.btrim(pg_catalog.regexp_replace(pg_catalog.normalize(coalesce(p, ''), 'NFC'), '\s+', ' ', 'g'))
$$;
create or replace function public.taxo_slug(p text) returns text
language sql immutable parallel safe set search_path = '' as $$
  select pg_catalog.btrim(pg_catalog.regexp_replace(public.taxo_norm(p), '[^a-z0-9]+', '-', 'g'), '-')
$$;
revoke all on function public.taxo_norm(text) from public, anon, authenticated;
revoke all on function public.taxo_nome(text) from public, anon, authenticated;
revoke all on function public.taxo_slug(text) from public, anon, authenticated;

create table if not exists public.bancas (
  id        int generated always as identity primary key,
  nome      text not null check (btrim(nome) <> ''),
  nome_norm text generated always as (public.taxo_norm(nome)) stored,
  criado_em timestamptz not null default now()
);
create unique index if not exists bancas_nome_uk on public.bancas (nome_norm);

create table if not exists public.orgaos (
  id        int generated always as identity primary key,
  nome      text not null check (btrim(nome) <> ''),
  nome_norm text generated always as (public.taxo_norm(nome)) stored,
  criado_em timestamptz not null default now()
);
create unique index if not exists orgaos_nome_uk on public.orgaos (nome_norm);

create table if not exists public.disciplinas (
  id          int generated always as identity primary key,
  area        text not null check (btrim(area) <> ''),
  nome        text not null check (btrim(nome) <> ''),
  slug        text generated always as (public.taxo_slug(nome)) stored,
  ativo       boolean not null default true,
  ordem       int not null default 0,
  mesclada_em int references public.disciplinas(id),   -- preenchida = foi unida a outra (fica só como histórico)
  area_norm   text generated always as (public.taxo_norm(area)) stored,
  nome_norm   text generated always as (public.taxo_norm(nome)) stored,
  criado_em   timestamptz not null default now()
);
-- única por área + nome entre as que valem (as mescladas ficam de fora: o nome delas é apelido)
create unique index if not exists disciplinas_nome_uk on public.disciplinas (area_norm, nome_norm) where mesclada_em is null;

create table if not exists public.disciplinas_apelidos (
  area_norm     text not null,
  nome_norm     text not null,
  nome          text not null,                          -- como era escrito
  disciplina_id int not null references public.disciplinas(id),
  criado_em     timestamptz not null default now(),
  primary key (area_norm, nome_norm)
);
create index if not exists disciplinas_apelidos_disc_idx on public.disciplinas_apelidos (disciplina_id);

create table if not exists public.assuntos (
  id            int generated always as identity primary key,
  disciplina_id int not null references public.disciplinas(id),
  pai_id        int,
  nome          text not null check (btrim(nome) <> ''),
  nome_norm     text generated always as (public.taxo_norm(nome)) stored,
  criado_em     timestamptz not null default now(),
  constraint assuntos_disc_id_uk unique (disciplina_id, id),
  -- o pai é sempre da mesma matéria
  constraint assuntos_pai_fk foreign key (disciplina_id, pai_id) references public.assuntos (disciplina_id, id)
);
create unique index if not exists assuntos_nome_uk on public.assuntos (disciplina_id, (coalesce(pai_id, 0)), nome_norm);
create index if not exists assuntos_pai_idx on public.assuntos (pai_id);

create table if not exists public.questao_assuntos (
  questao_id text not null references public.questoes(id) on delete cascade,
  assunto_id int  not null references public.assuntos(id) on delete cascade,
  criado_em  timestamptz not null default now(),
  primary key (questao_id, assunto_id)
);
create index if not exists questao_assuntos_assunto_idx on public.questao_assuntos (assunto_id, questao_id);

do $$ declare t text; begin
  foreach t in array array['bancas', 'orgaos', 'disciplinas', 'disciplinas_apelidos', 'assuntos', 'questao_assuntos'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
  end loop;
  foreach t in array array['bancas', 'orgaos', 'disciplinas', 'assuntos'] loop
    execute format('revoke all on sequence public.%I from public, anon, authenticated', t || '_id_seq');
  end loop;
  foreach t in array array['bancas', 'orgaos', 'disciplinas', 'disciplinas_apelidos', 'assuntos'] loop
    execute format('drop policy if exists "ler taxonomia" on public.%I', t);
    execute format('create policy "ler taxonomia" on public.%I for select to authenticated using (true)', t);
  end loop;
end $$;
drop policy if exists "ler taxonomia" on public.questao_assuntos;
create policy "ler taxonomia" on public.questao_assuntos for select to authenticated
  using (public.questao_visivel(questao_id));

-- árvore de assuntos: sem ciclos e até 3 níveis (confere no fim do comando)
create or replace function public.assuntos_validar() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_acima int := 0; v_abaixo int; v_p int := new.pai_id;
begin
  while v_p is not null loop
    v_acima := v_acima + 1;
    if v_p = new.id then raise exception 'Um assunto não pode ficar dentro dele mesmo.' using errcode = '22023'; end if;
    if v_acima > 2 then raise exception 'Os assuntos têm no máximo 3 níveis.' using errcode = '22023'; end if;
    select a.pai_id into v_p from public.assuntos a where a.id = v_p;
  end loop;
  with recursive d(id, n) as (
    select new.id, 0
    union all
    select a.id, d.n + 1 from public.assuntos a join d on a.pai_id = d.id where d.n < 3
  ) select max(n) into v_abaixo from d;
  if v_acima + v_abaixo > 2 then
    raise exception 'Os assuntos têm no máximo 3 níveis.' using errcode = '22023';
  end if;
  return null;
end $$;
revoke all on function public.assuntos_validar() from public, anon, authenticated;
drop trigger if exists assuntos_validar on public.assuntos;
create trigger assuntos_validar after insert or update of pai_id, disciplina_id on public.assuntos
  for each row execute function public.assuntos_validar();

-- ---------------------------------------------------------------------
-- 2) Colunas em questoes
-- ---------------------------------------------------------------------
alter table public.questoes add column if not exists disciplina_id int references public.disciplinas(id);
alter table public.questoes add column if not exists banca_id      int references public.bancas(id);
alter table public.questoes add column if not exists orgao_id      int references public.orgaos(id);
create index if not exists questoes_disciplina_idx on public.questoes (disciplina_id);
create index if not exists questoes_banca_id_idx   on public.questoes (banca_id);
create index if not exists questoes_orgao_id_idx   on public.questoes (orgao_id);

-- matéria de um par (área, nome): primeiro os apelidos, depois o nome atual
create or replace function public.taxo_disciplina(p_area text, p_materia text) returns int
language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select x.disciplina_id from public.disciplinas_apelidos x
      where x.area_norm = public.taxo_norm(p_area) and x.nome_norm = public.taxo_norm(p_materia)),
    (select d.id from public.disciplinas d
      where d.mesclada_em is null and d.area_norm = public.taxo_norm(p_area) and d.nome_norm = public.taxo_norm(p_materia)))
$$;
revoke all on function public.taxo_disciplina(text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 3) Backfill (em lote; na segunda vez não encontra nada para fazer)
-- ---------------------------------------------------------------------
-- grafia escolhida: a mais usada entre as questões oficiais
insert into public.bancas (nome)
select distinct on (public.taxo_norm(x.banca)) public.taxo_nome(x.banca)
  from (select q.banca, count(*) n from public.questoes q where q.dono is null and public.taxo_norm(q.banca) <> '' group by 1) x
 order by public.taxo_norm(x.banca), x.n desc, x.banca
on conflict (nome_norm) do nothing;

insert into public.orgaos (nome)
select distinct on (public.taxo_norm(x.orgao)) public.taxo_nome(x.orgao)
  from (select q.orgao, count(*) n from public.questoes q where q.dono is null and public.taxo_norm(q.orgao) <> '' group by 1) x
 order by public.taxo_norm(x.orgao), x.n desc, x.orgao
on conflict (nome_norm) do nothing;

with uso as (
  select q.area, q.materia, count(*) n from public.questoes q
   where q.dono is null and public.taxo_norm(q.materia) <> '' and public.taxo_norm(q.area) <> '' group by 1, 2
), areas as (
  select distinct on (a.norm) a.norm, a.area from (
    select public.taxo_norm(d.area) norm, d.area, 0 pri, 0::bigint n from public.disciplinas d
    union all
    select public.taxo_norm(u.area), public.taxo_nome(u.area), 1, sum(u.n)::bigint from uso u group by 1, 2) a
   order by a.norm, a.pri, a.n desc, a.area
), novas as (
  select distinct on (public.taxo_norm(u.area), public.taxo_norm(u.materia))
         public.taxo_norm(u.area) area_norm, public.taxo_nome(u.materia) nome
    from uso u
   where public.taxo_disciplina(u.area, u.materia) is null
   order by public.taxo_norm(u.area), public.taxo_norm(u.materia), u.n desc, u.materia
)
insert into public.disciplinas (area, nome)
select a.area, n.nome from novas n join areas a on a.norm = n.area_norm order by a.area, n.nome
on conflict (area_norm, nome_norm) where mesclada_em is null do nothing;

-- (ao rodar de novo, o gatilho da seção 4 sai aqui e é recriado lá: ele trocaria o
-- texto antes de os cadernos e os pesos acompanharem)
drop trigger if exists questoes_taxonomia on public.questoes;
-- só os ids; a grafia dos textos é unificada na seção 5b, junto com os cadernos
-- e os pesos dos simulados em andamento que usam a grafia antiga
update public.questoes q
   set disciplina_id = r.disciplina_id, banca_id = r.banca_id, orgao_id = r.orgao_id
  from (
    select x.id, d.id as disciplina_id, b.id as banca_id, o.id as orgao_id
      from public.questoes x
      left join public.disciplinas_apelidos ap
             on ap.area_norm = public.taxo_norm(x.area) and ap.nome_norm = public.taxo_norm(x.materia)
      left join public.disciplinas dn
             on dn.mesclada_em is null and dn.area_norm = public.taxo_norm(x.area) and dn.nome_norm = public.taxo_norm(x.materia)
      left join public.disciplinas d on d.id = coalesce(ap.disciplina_id, dn.id)
      left join public.bancas b on b.nome_norm = public.taxo_norm(x.banca)
      left join public.orgaos o on o.nome_norm = public.taxo_norm(x.orgao)
  ) r
 where r.id = q.id
   and (q.disciplina_id, q.banca_id, q.orgao_id) is distinct from (r.disciplina_id, r.banca_id, r.orgao_id);

-- ---------------------------------------------------------------------
-- 4) Gatilhos em questoes e questao_assuntos
-- ---------------------------------------------------------------------
create or replace function public.questoes_taxonomia() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_oficial boolean := new.dono is null;
  v_d       public.disciplinas%rowtype;
begin
  -- os ids nunca vêm de quem grava: são sempre calculados aqui
  new.disciplina_id := null; new.banca_id := null; new.orgao_id := null;

  if public.taxo_norm(new.materia) <> '' and public.taxo_norm(new.area) <> '' then
    new.disciplina_id := public.taxo_disciplina(new.area, new.materia);
    if v_oficial and new.disciplina_id is null then
      insert into public.disciplinas (area, nome)
      values (coalesce((select d.area from public.disciplinas d where d.area_norm = public.taxo_norm(new.area) order by d.id limit 1),
                       public.taxo_nome(new.area)), public.taxo_nome(new.materia))
      on conflict (area_norm, nome_norm) where mesclada_em is null do nothing;
      new.disciplina_id := public.taxo_disciplina(new.area, new.materia);
    end if;
    if v_oficial then
      select * into v_d from public.disciplinas where id = new.disciplina_id;
      new.materia := v_d.nome; new.area := v_d.area;
      if not v_d.ativo then update public.disciplinas set ativo = true where id = v_d.id; end if;   -- voltou a ter questão oficial
    end if;
  end if;

  if public.taxo_norm(new.banca) <> '' then
    select b.id into new.banca_id from public.bancas b where b.nome_norm = public.taxo_norm(new.banca);
    if v_oficial and new.banca_id is null then
      insert into public.bancas (nome) values (public.taxo_nome(new.banca)) on conflict (nome_norm) do nothing;
      select b.id into new.banca_id from public.bancas b where b.nome_norm = public.taxo_norm(new.banca);
    end if;
  end if;
  if public.taxo_norm(new.orgao) <> '' then
    select o.id into new.orgao_id from public.orgaos o where o.nome_norm = public.taxo_norm(new.orgao);
    if v_oficial and new.orgao_id is null then
      insert into public.orgaos (nome) values (public.taxo_nome(new.orgao)) on conflict (nome_norm) do nothing;
      select o.id into new.orgao_id from public.orgaos o where o.nome_norm = public.taxo_norm(new.orgao);
    end if;
  end if;
  return new;
end $$;
revoke all on function public.questoes_taxonomia() from public, anon, authenticated;
drop trigger if exists questoes_taxonomia on public.questoes;
create trigger questoes_taxonomia before insert or update on public.questoes
  for each row execute function public.questoes_taxonomia();

-- mudou de matéria: os assuntos da matéria anterior deixam de valer
create or replace function public.questoes_limpar_assuntos() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  delete from public.questao_assuntos qa using public.assuntos a
   where qa.questao_id = new.id and a.id = qa.assunto_id and a.disciplina_id is distinct from new.disciplina_id;
  return null;
end $$;
revoke all on function public.questoes_limpar_assuntos() from public, anon, authenticated;
drop trigger if exists questoes_limpar_assuntos on public.questoes;
create trigger questoes_limpar_assuntos after update on public.questoes
  for each row when (old.disciplina_id is distinct from new.disciplina_id)
  execute function public.questoes_limpar_assuntos();

create or replace function public.questao_assuntos_validar() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_dq int; v_da int;
begin
  -- trava a questão: ela não troca de matéria enquanto o vínculo é gravado
  select q.disciplina_id into v_dq from public.questoes q where q.id = new.questao_id for share;
  select a.disciplina_id into v_da from public.assuntos a where a.id = new.assunto_id;
  if v_dq is distinct from v_da then
    raise exception 'O assunto precisa ser da mesma matéria da questão.' using errcode = '22023';
  end if;
  return new;
end $$;
revoke all on function public.questao_assuntos_validar() from public, anon, authenticated;
drop trigger if exists questao_assuntos_validar on public.questao_assuntos;
create trigger questao_assuntos_validar before insert or update on public.questao_assuntos
  for each row execute function public.questao_assuntos_validar();

-- ---------------------------------------------------------------------
-- 5) Auxiliares internas (sem grant)
-- ---------------------------------------------------------------------
-- o assunto e todos os que estão dentro dele ('{}' se não existe)
create or replace function public.assunto_descendentes(p_id int) returns int[]
language sql stable security definer set search_path = '' as $$
  with recursive d(id) as (
    select a.id from public.assuntos a where a.id = p_id
    union
    select a.id from public.assuntos a join d on a.pai_id = d.id
  ) select coalesce(array_agg(id), '{}'::int[]) from d
$$;
revoke all on function public.assunto_descendentes(int) from public, anon, authenticated;

-- as gravações da taxonomia entram uma de cada vez
create or replace function public.taxo_travar() returns void
language sql security definer set search_path = '' as $$
  select pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('taxonomia'))
$$;
revoke all on function public.taxo_travar() from public, anon, authenticated;

-- A matéria p_disc vai trocar o texto p_de por p_para nas questões oficiais:
-- acerta os simulados em andamento e os cadernos. Chamar ANTES de mudar as
-- questões (também trava os simulados: um que esteja sendo finalizado agora
-- termina com o nome antigo; os outros já finalizam com o novo).
create or replace function public.taxo_propagar_nome(p_disc int, p_area text, p_de text, p_para text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_s int; v_c int;
begin
  if p_de = p_para then return jsonb_build_object('simulados', 0, 'cadernos', 0); end if;
  -- pesos: chave = texto da matéria. n_de = questões que vão mudar de nome;
  -- resto = as que continuam com o texto antigo (questões próprias, outra área);
  -- n_para = as que já usam o nome novo.
  with c as (
    select s.id,
           count(*) filter (where q.dono is null and q.disciplina_id = p_disc and public.simulado_materia(q.materia) = p_de) as n_de,
           count(*) filter (where public.simulado_materia(q.materia) = p_de
                              and not (q.dono is null and coalesce(q.disciplina_id = p_disc, false))) as resto,
           count(*) filter (where public.simulado_materia(q.materia) = p_para) as n_para
      from public.simulados s
      join public.simulado_questoes sq on sq.simulado_id = s.id
      join public.questoes q on q.id = sq.questao_id
     where s.status = 'em_andamento' and (s.pesos ? p_de or s.pesos ? p_para)
     group by s.id
  )
  update public.simulados s
     set pesos = (case when c.resto > 0 then s.pesos else s.pesos - p_de end)
                 || jsonb_build_object(p_para, case
                      when c.n_para = 0 then coalesce((s.pesos ->> p_de)::numeric, 1)
                      else round((coalesce((s.pesos ->> p_de)::numeric, 1) * c.n_de
                                + coalesce((s.pesos ->> p_para)::numeric, 1) * c.n_para) / (c.n_de + c.n_para), 6) end)
    from c
   where c.id = s.id and c.n_de > 0 and s.status = 'em_andamento';
  get diagnostics v_s = row_count;

  -- cadernos: filtro com esta matéria nesta área; sem área no filtro, só se o
  -- nome antigo não existir em outra área (senão o filtro perderia a outra) ou
  -- se o filtro também aponta um assunto desta matéria
  update public.cadernos c
     set filtros = c.filtros || jsonb_build_object('materia', p_para)
   where c.filtros ->> 'materia' = p_de
     and coalesce(c.filtros ->> 'src', '') <> 'minha'
     and (c.filtros ->> 'area' = p_area
          or (not c.filtros ? 'area'
              and not exists (select 1 from public.disciplinas d where d.nome = p_de and d.id <> p_disc and d.mesclada_em is null))
          or exists (select 1 from public.assuntos a where a.id::text = c.filtros ->> 'assunto' and a.disciplina_id = p_disc))
     and pg_column_size(c.filtros || jsonb_build_object('materia', p_para)) <= 4000;
  get diagnostics v_c = row_count;
  return jsonb_build_object('simulados', v_s, 'cadernos', v_c);
end $$;
revoke all on function public.taxo_propagar_nome(int, text, text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 5b) Grafia única nas oficiais que já existiam ("DIREITO PENAL" e "Direito
-- Penal" viram uma só). Antes de trocar o texto, leva os filtros dos cadernos
-- e os pesos dos simulados em andamento para o nome novo.
-- ---------------------------------------------------------------------
do $$
declare v record;
begin
  update public.cadernos c set filtros = c.filtros || jsonb_build_object('area', x.nova)
    from (select distinct q.area as velha, d.area as nova
            from public.questoes q join public.disciplinas d on d.id = q.disciplina_id
           where q.dono is null and q.area <> d.area) x
   where c.filtros ->> 'area' = x.velha and coalesce(c.filtros ->> 'src', '') <> 'minha';
  for v in
    select distinct d.id, d.area, public.simulado_materia(q.materia) as velha, d.nome as nova
      from public.questoes q join public.disciplinas d on d.id = q.disciplina_id
     where q.dono is null and q.materia is distinct from d.nome
     order by 1, 3
  loop
    perform public.taxo_propagar_nome(v.id, v.area, v.velha, v.nova);
    -- um por vez: a média dos pesos conta quantas questões já usam o nome novo
    update public.questoes set area = v.area, materia = v.nova
     where dono is null and disciplina_id = v.id and public.simulado_materia(materia) = v.velha;
  end loop;
  update public.questoes q set area = d.area, materia = d.nome
    from public.disciplinas d
   where d.id = q.disciplina_id and q.dono is null and (q.area, q.materia) is distinct from (d.area, d.nome);
end $$;

create or replace function public.taxo_disciplina_json(p_id int)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'id', d.id, 'area', d.area, 'nome', d.nome, 'slug', d.slug, 'ativo', d.ativo, 'ordem', d.ordem,
    'total', (select count(*) from public.questoes q where q.disciplina_id = d.id and q.dono is null),
    'sem_assunto', (select count(*) from public.questoes q where q.disciplina_id = d.id and q.dono is null
                      and not exists (select 1 from public.questao_assuntos qa where qa.questao_id = q.id)),
    'apelidos', coalesce((select jsonb_agg(x.nome order by x.nome) from public.disciplinas_apelidos x where x.disciplina_id = d.id), '[]'::jsonb))
  from public.disciplinas d where d.id = p_id
$$;
revoke all on function public.taxo_disciplina_json(int) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 6) RPCs da equipe (admin e editor)
-- ---------------------------------------------------------------------
-- Contagens = questões oficiais (em qualquer situação). Matérias mescladas não
-- aparecem (o nome delas está em "apelidos" da matéria de destino).
-- Assunto: total = questões dele e dos subassuntos; diretas = só dele.
create or replace function public.admin_taxonomia()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.admin_exigir(array['admin','editor']);
  return jsonb_build_object(
    'areas', coalesce((select jsonb_agg(x.area order by x.area) from (select distinct d.area from public.disciplinas d where d.mesclada_em is null) x), '[]'::jsonb),
    'disciplinas', coalesce((select jsonb_agg(public.taxo_disciplina_json(d.id) order by d.area, d.ordem, d.nome)
                               from public.disciplinas d where d.mesclada_em is null), '[]'::jsonb),
    'assuntos', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'disciplina_id', a.disciplina_id, 'pai_id', a.pai_id, 'nome', a.nome,
                              'total', (select count(distinct qa.questao_id) from public.questao_assuntos qa
                                         where qa.assunto_id = any (public.assunto_descendentes(a.id))),
                              'diretas', (select count(*) from public.questao_assuntos qa where qa.assunto_id = a.id)) order by a.nome, a.id)
                            from public.assuntos a join public.disciplinas d on d.id = a.disciplina_id and d.mesclada_em is null), '[]'::jsonb),
    'bancas', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'nome', b.nome,
                            'total', (select count(*) from public.questoes q where q.banca_id = b.id and q.dono is null)) order by b.nome)
                          from public.bancas b), '[]'::jsonb),
    'orgaos', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'nome', o.nome,
                            'total', (select count(*) from public.questoes q where q.orgao_id = o.id and q.dono is null)) order by o.nome)
                          from public.orgaos o), '[]'::jsonb));
end $$;
revoke all on function public.admin_taxonomia() from public, anon;
grant execute on function public.admin_taxonomia() to authenticated;

-- p_id nulo cria; senão edita. Na edição a área não muda (p_area pode ser nula)
-- e p_ordem/p_ativo nulos mantêm o valor atual.
create or replace function public.admin_salvar_disciplina(
  p_id int default null, p_area text default null, p_nome text default null, p_ordem int default null, p_ativo boolean default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_nome text := public.taxo_nome(p_nome);
  v_area text := public.taxo_nome(p_area);
  v_d    public.disciplinas%rowtype;
  v_dono int;
  v_prop jsonb := jsonb_build_object('simulados', 0, 'cadernos', 0);
  v_n    int := 0;
begin
  perform public.admin_exigir(array['admin','editor']);
  if char_length(v_nome) not between 1 and 120 then
    raise exception 'O nome da matéria deve ter de 1 a 120 caracteres.' using errcode = '22023';
  end if;
  if public.taxo_norm(v_nome) = '' then raise exception 'Nome da matéria inválido.' using errcode = '22023'; end if;
  perform public.taxo_travar();
  if p_id is null then
    if char_length(v_area) not between 1 and 120 or public.taxo_norm(v_area) = '' then
      raise exception 'Informe a área da matéria (até 120 caracteres).' using errcode = '22023';
    end if;
    -- mesma grafia de uma área que já existe
    v_area := coalesce((select d.area from public.disciplinas d where d.area_norm = public.taxo_norm(v_area) order by d.id limit 1), v_area);
  else
    select * into v_d from public.disciplinas where id = p_id for update;
    if not found then raise exception 'Matéria não encontrada.' using errcode = 'P0002'; end if;
    if v_d.mesclada_em is not null then
      raise exception 'Esta matéria foi mesclada com outra e não pode mais ser editada.' using errcode = '22023';
    end if;
    if v_area <> '' and public.taxo_norm(v_area) <> v_d.area_norm then
      raise exception 'A área de uma matéria existente não pode ser trocada.' using errcode = '22023';
    end if;
    v_area := v_d.area;
  end if;

  -- o nome não pode ser de outra matéria da área, nem apelido de outra
  v_dono := public.taxo_disciplina(v_area, v_nome);
  if v_dono is not null and v_dono is distinct from p_id then
    raise exception 'Já existe a matéria "%" nesta área usando este nome (ou como nome antigo). Para juntar as duas, use Mesclar.',
      (select nome from public.disciplinas where id = v_dono) using errcode = '23505';
  end if;

  if p_id is null then
    insert into public.disciplinas (area, nome, ordem, ativo)
    values (v_area, v_nome, coalesce(p_ordem, 0), coalesce(p_ativo, true)) returning * into v_d;
    perform public.registrar_auditoria('disciplina_criada', 'disciplina:' || v_d.id,
      jsonb_build_object('area', v_d.area, 'nome', v_d.nome), auth.uid());
    return public.taxo_disciplina_json(v_d.id) || v_prop || jsonb_build_object('questoes_alteradas', 0);
  end if;

  if p_ativo = false and v_d.ativo and exists (select 1 from public.questoes q where q.disciplina_id = p_id and q.dono is null) then
    raise exception 'Esta matéria tem questões oficiais. Mescle com outra em vez de desativar.' using errcode = '22023';
  end if;
  if v_nome <> v_d.nome then
    v_prop := public.taxo_propagar_nome(p_id, v_d.area, v_d.nome, v_nome);
    -- nome antigo vira apelido; o novo deixa de ser (voltar a um nome anterior)
    delete from public.disciplinas_apelidos where disciplina_id = p_id and nome_norm = public.taxo_norm(v_nome);
    if public.taxo_norm(v_nome) <> v_d.nome_norm then
      insert into public.disciplinas_apelidos (area_norm, nome_norm, nome, disciplina_id)
      values (v_d.area_norm, v_d.nome_norm, v_d.nome, p_id)
      on conflict (area_norm, nome_norm) do update set disciplina_id = excluded.disciplina_id, nome = excluded.nome;
    end if;
  end if;
  update public.disciplinas set nome = v_nome, ordem = coalesce(p_ordem, ordem), ativo = coalesce(p_ativo, ativo) where id = p_id;
  if v_nome <> v_d.nome then
    update public.questoes set materia = v_nome where disciplina_id = p_id and dono is null;
    get diagnostics v_n = row_count;
  end if;
  perform public.registrar_auditoria('disciplina_salva', 'disciplina:' || p_id,
    jsonb_build_object('antes', jsonb_build_object('nome', v_d.nome, 'ordem', v_d.ordem, 'ativo', v_d.ativo),
                       'depois', (select jsonb_build_object('nome', d.nome, 'ordem', d.ordem, 'ativo', d.ativo) from public.disciplinas d where d.id = p_id),
                       'questoes_alteradas', v_n) || v_prop, auth.uid());
  return public.taxo_disciplina_json(p_id) || v_prop || jsonb_build_object('questoes_alteradas', v_n);
end $$;
revoke all on function public.admin_salvar_disciplina(int, text, text, int, boolean) from public, anon;
grant execute on function public.admin_salvar_disciplina(int, text, text, int, boolean) to authenticated;

-- Junta a origem no destino (mesma área). Assunto de mesmo nome no mesmo lugar
-- da árvore é unificado; os outros mudam de matéria com o mesmo id.
create or replace function public.admin_mesclar_disciplinas(p_origem int, p_destino int)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_o    public.disciplinas%rowtype;
  v_d    public.disciplinas%rowtype;
  v_a    record;
  v_pai  int;
  v_alvo int;
  v_map  jsonb := '{}'::jsonb;    -- assunto da origem (texto) → assunto igual do destino
  l_q    text[];
  l_a    int[];
  v_prop jsonb;
  v_n    int;
  v_mov  int;
begin
  perform public.admin_exigir(array['admin','editor']);
  if p_origem is null or p_destino is null or p_origem = p_destino then
    raise exception 'Escolha duas matérias diferentes.' using errcode = '22023';
  end if;
  perform public.taxo_travar();
  select * into v_o from public.disciplinas where id = p_origem for update;
  if not found then raise exception 'Matéria de origem não encontrada.' using errcode = 'P0002'; end if;
  select * into v_d from public.disciplinas where id = p_destino for update;
  if not found then raise exception 'Matéria de destino não encontrada.' using errcode = 'P0002'; end if;
  if v_o.mesclada_em is not null or v_d.mesclada_em is not null then
    raise exception 'Uma das matérias já foi mesclada com outra.' using errcode = '22023';
  end if;
  if v_o.area_norm <> v_d.area_norm then
    raise exception 'Só dá para mesclar matérias da mesma área.' using errcode = '22023';
  end if;
  if not v_d.ativo then raise exception 'A matéria de destino está desativada.' using errcode = '22023'; end if;

  v_prop := public.taxo_propagar_nome(p_origem, v_o.area, v_o.nome, v_d.nome);

  -- assuntos equivalentes, de cima para baixo na árvore
  for v_a in
    with recursive t as (
      select a.id, a.pai_id, a.nome_norm, 1 as nivel from public.assuntos a where a.disciplina_id = p_origem and a.pai_id is null
      union all
      select a.id, a.pai_id, a.nome_norm, t.nivel + 1 from public.assuntos a join t on a.pai_id = t.id
    ) select * from t order by nivel, id
  loop
    v_pai := null;
    if v_a.pai_id is not null then
      v_pai := (v_map ->> v_a.pai_id::text)::int;
      if v_pai is null then continue; end if;      -- o pai não tem igual no destino: muda junto com ele
    end if;
    select b.id into v_alvo from public.assuntos b
     where b.disciplina_id = p_destino and b.pai_id is not distinct from v_pai and b.nome_norm = v_a.nome_norm;
    if found then v_map := v_map || jsonb_build_object(v_a.id::text, v_alvo); end if;
  end loop;
  select array_agg(qa.questao_id), array_agg((v_map ->> qa.assunto_id::text)::int) into l_q, l_a
    from public.questao_assuntos qa where v_map ? qa.assunto_id::text;
  -- num comando só, para a árvore nunca ficar com pai e filho em matérias diferentes
  update public.assuntos a
     set disciplina_id = p_destino, pai_id = coalesce((v_map ->> a.pai_id::text)::int, a.pai_id)
   where a.disciplina_id = p_origem and not v_map ? a.id::text;
  get diagnostics v_mov = row_count;

  -- a origem sai de cena e o nome dela (e os apelidos) passam a levar ao destino
  update public.disciplinas set ativo = false, mesclada_em = p_destino where id = p_origem;
  update public.disciplinas set mesclada_em = p_destino where mesclada_em = p_origem;
  update public.disciplinas_apelidos set disciplina_id = p_destino where disciplina_id = p_origem;
  insert into public.disciplinas_apelidos (area_norm, nome_norm, nome, disciplina_id)
  values (v_o.area_norm, v_o.nome_norm, v_o.nome, p_destino)
  on conflict (area_norm, nome_norm) do update set disciplina_id = excluded.disciplina_id, nome = excluded.nome;

  -- questões (o gatilho recalcula o id pelo nome/apelido); as de usuário mantêm o texto
  update public.questoes set materia = case when dono is null then v_d.nome else materia end where disciplina_id = p_origem;
  select count(*) into v_n from public.questoes where disciplina_id = p_origem;
  if v_n > 0 then raise exception 'Não foi possível mover todas as questões. Nada foi alterado.' using errcode = 'P0001'; end if;
  insert into public.questao_assuntos (questao_id, assunto_id)
  select x.q, x.a from unnest(l_q, l_a) as x(q, a) on conflict do nothing;
  -- cadernos que filtram por um assunto unificado
  update public.cadernos c set filtros = c.filtros || jsonb_build_object('assunto', v_map ->> (c.filtros ->> 'assunto'))
   where c.filtros ? 'assunto' and v_map ? (c.filtros ->> 'assunto');

  v_prop := v_prop || jsonb_build_object('assuntos_movidos', v_mov,
              'assuntos_unificados', (select count(*) from jsonb_object_keys(v_map)));
  perform public.registrar_auditoria('disciplina_mesclada', 'disciplina:' || p_origem,
    jsonb_build_object('area', v_o.area, 'origem', v_o.nome, 'destino', v_d.nome, 'destino_id', p_destino) || v_prop, auth.uid());
  return public.taxo_disciplina_json(p_destino) || v_prop;
end $$;
revoke all on function public.admin_mesclar_disciplinas(int, int) from public, anon;
grant execute on function public.admin_mesclar_disciplinas(int, int) to authenticated;

-- p_id nulo cria; senão renomeia/move (p_pai nulo = assunto principal)
create or replace function public.admin_salvar_assunto(
  p_id int default null, p_disciplina int default null, p_pai int default null, p_nome text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_nome text := public.taxo_nome(p_nome); v_antes public.assuntos%rowtype; v public.assuntos%rowtype; v_disc int := p_disciplina;
begin
  perform public.admin_exigir(array['admin','editor']);
  if char_length(v_nome) not between 1 and 120 or public.taxo_norm(v_nome) = '' then
    raise exception 'O nome do assunto deve ter de 1 a 120 caracteres.' using errcode = '22023';
  end if;
  perform public.taxo_travar();
  if p_id is not null then
    select * into v_antes from public.assuntos where id = p_id for update;
    if not found then raise exception 'Assunto não encontrado.' using errcode = 'P0002'; end if;
    if v_disc is not null and v_disc <> v_antes.disciplina_id then
      raise exception 'Um assunto não muda de matéria.' using errcode = '22023';
    end if;
    v_disc := v_antes.disciplina_id;
  end if;
  if not exists (select 1 from public.disciplinas d where d.id = v_disc and d.mesclada_em is null) then
    raise exception 'Matéria não encontrada.' using errcode = 'P0002';
  end if;
  if p_pai is not null and not exists (select 1 from public.assuntos a where a.id = p_pai and a.disciplina_id = v_disc) then
    raise exception 'O assunto de cima precisa ser da mesma matéria.' using errcode = '22023';
  end if;
  begin
    if p_id is null then
      insert into public.assuntos (disciplina_id, pai_id, nome) values (v_disc, p_pai, v_nome) returning * into v;
    else
      update public.assuntos set pai_id = p_pai, nome = v_nome where id = p_id returning * into v;
    end if;
  exception when unique_violation then
    raise exception 'Já existe um assunto com este nome neste lugar.' using errcode = '23505';
  end;
  perform public.registrar_auditoria('assunto_salvo', 'assunto:' || v.id, jsonb_build_object(
    'disciplina_id', v.disciplina_id, 'antes', case when p_id is not null then jsonb_build_object('nome', v_antes.nome, 'pai_id', v_antes.pai_id) end,
    'depois', jsonb_build_object('nome', v.nome, 'pai_id', v.pai_id)), auth.uid());
  return jsonb_build_object('id', v.id, 'disciplina_id', v.disciplina_id, 'pai_id', v.pai_id, 'nome', v.nome);
end $$;
revoke all on function public.admin_salvar_assunto(int, int, int, text) from public, anon;
grant execute on function public.admin_salvar_assunto(int, int, int, text) to authenticated;

-- Marca (ou retira) um assunto em até 200 questões oficiais da mesma matéria.
-- Se alguma não puder receber o assunto, nada é gravado.
create or replace function public.admin_classificar_questoes(p_questoes text[], p_assunto int, p_remover boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_a public.assuntos%rowtype; v_ids text[]; v_ok int; v_n int;
begin
  perform public.admin_exigir(array['admin','editor']);
  select coalesce(array_agg(distinct x), '{}') into v_ids from unnest(p_questoes) x where x is not null;
  if cardinality(v_ids) = 0 then raise exception 'Escolha ao menos uma questão.' using errcode = '22023'; end if;
  if cardinality(p_questoes) > 200 then raise exception 'Envie no máximo 200 questões por vez.' using errcode = '22023'; end if;
  perform public.taxo_travar();
  select a.* into v_a from public.assuntos a join public.disciplinas d on d.id = a.disciplina_id and d.mesclada_em is null where a.id = p_assunto;
  if not found then raise exception 'Assunto não encontrado.' using errcode = 'P0002'; end if;
  if coalesce(p_remover, false) then
    delete from public.questao_assuntos where assunto_id = p_assunto and questao_id = any (v_ids);
    get diagnostics v_n = row_count;
  else
    select count(*) into v_ok from public.questoes q
     where q.id = any (v_ids) and q.dono is null and q.disciplina_id = v_a.disciplina_id;
    if v_ok <> cardinality(v_ids) then
      raise exception 'Há questões que não existem ou são de outra matéria. Nada foi gravado.' using errcode = '22023';
    end if;
    insert into public.questao_assuntos (questao_id, assunto_id)
    select x, p_assunto from unnest(v_ids) x on conflict do nothing;
    get diagnostics v_n = row_count;
  end if;
  if v_n > 0 then
    perform public.registrar_auditoria('questoes_classificadas', 'assunto:' || p_assunto,
      jsonb_build_object('assunto', v_a.nome, 'removido', coalesce(p_remover, false), 'alteradas', v_n, 'questoes', to_jsonb(v_ids)), auth.uid());
  end if;
  return jsonb_build_object('alteradas', v_n, 'sem_mudanca', cardinality(v_ids) - v_n);
end $$;
revoke all on function public.admin_classificar_questoes(text[], int, boolean) from public, anon;
grant execute on function public.admin_classificar_questoes(text[], int, boolean) to authenticated;

-- Questões oficiais para classificar.
-- p_filtros: {"disciplina": id, "sem_assunto": true, "texto": "..."} (todos opcionais).
-- Cursor "ordem:id", como em buscar_questoes.
create or replace function public.admin_questoes_taxonomia(p_filtros jsonb default '{}', p_cursor text default null, p_limite int default 20)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  f       jsonb := coalesce(p_filtros, '{}'::jsonb);
  v_lim   int := public.admin_limite(p_limite);
  v_disc  int;
  v_sem   boolean;
  v_txt   text;
  v_tsq   tsquery;
  v_tem_c boolean := nullif(p_cursor, '') is not null;
  v_co    int;
  v_ci    text;
  v_itens jsonb;
  v_n     int;
  v_total int;
begin
  perform public.admin_exigir(array['admin','editor']);
  if jsonb_typeof(f) <> 'object' or coalesce(f ->> 'disciplina', '0') !~ '^\d{1,9}$'
     or coalesce(jsonb_typeof(f -> 'sem_assunto'), 'null') not in ('boolean', 'null') then
    raise exception 'Filtros inválidos.' using errcode = '22023';
  end if;
  v_disc := (f ->> 'disciplina')::int;
  v_sem := coalesce((f ->> 'sem_assunto')::boolean, false);
  v_txt := public.filtro_questoes_txt(f, 'texto');
  v_tsq := public.questao_tsquery(v_txt);
  if v_tem_c then
    if position(':' in p_cursor) = 0 or split_part(p_cursor, ':', 1) !~ '^-?\d{0,9}$' then
      raise exception 'Cursor inválido.' using errcode = '22023';
    end if;
    v_co := nullif(split_part(p_cursor, ':', 1), '')::int;
    v_ci := substr(p_cursor, position(':' in p_cursor) + 1);
  end if;
  with base as (
    select q.* from public.questoes q
     where q.dono is null
       and (v_disc is null or q.disciplina_id = v_disc)
       and (v_tsq is null or q.id = v_txt or public.questao_tsv(q.ctx, q.enun, q.alts) @@ v_tsq)
       and (not v_sem or not exists (select 1 from public.questao_assuntos qa where qa.questao_id = q.id))
  ), pagina as (
    select b.* from base b
     where not v_tem_c
        or (v_co is not null and (b.ordem > v_co or (b.ordem = v_co and b.id > v_ci) or b.ordem is null))
        or (v_co is null and b.ordem is null and b.id > v_ci)
     order by b.ordem asc nulls last, b.id limit v_lim
  )
  select (select count(*) from base), (select count(*) from pagina),
         coalesce((select jsonb_agg(jsonb_build_object(
           'id', p.id, 'disciplina_id', p.disciplina_id, 'materia', p.materia, 'banca', p.banca, 'orgao', p.orgao, 'ano', p.ano,
           'prova', p.prova, 'num', p.num, 'tipo', p.tipo, 'situacao', p.situacao, 'enun', left(p.enun, 600),
           'cursor', coalesce(p.ordem::text, '') || ':' || p.id,
           'assuntos', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'nome', a.nome) order by a.nome)
                                   from public.questao_assuntos qa join public.assuntos a on a.id = qa.assunto_id
                                  where qa.questao_id = p.id), '[]'::jsonb)) order by p.ordem asc nulls last, p.id)
           from pagina p), '[]'::jsonb)
    into v_total, v_n, v_itens;
  return jsonb_build_object('itens', v_itens, 'total', v_total,
                            'proximo', case when v_n = v_lim then v_itens -> (v_n - 1) ->> 'cursor' end);
end $$;
revoke all on function public.admin_questoes_taxonomia(jsonb, text, int) from public, anon;
grant execute on function public.admin_questoes_taxonomia(jsonb, text, int) to authenticated;

-- ---------------------------------------------------------------------
-- 7) Assuntos para o aluno
-- ---------------------------------------------------------------------
-- Só assuntos com ao menos uma questão que a pessoa enxerga (nele ou nos
-- subassuntos). total = questões distintas, incluindo os subassuntos.
create or replace function public.assuntos_filtros()
returns table (id int, disciplina_id int, area text, materia text, pai_id int, nome text, total int)
language sql stable security definer set search_path = '' as $$
  with recursive sobe(alvo, questao_id) as (
    select qa.assunto_id, qa.questao_id
      from public.questao_assuntos qa join public.questoes q on q.id = qa.questao_id
     where auth.uid() is not null
       and ((q.dono is null and q.situacao not in ('rascunho', 'em_revisao')) or q.dono = auth.uid())
    union
    select a.pai_id, s.questao_id from sobe s join public.assuntos a on a.id = s.alvo where a.pai_id is not null
  )
  select a.id, a.disciplina_id, d.area, d.nome, a.pai_id, a.nome, c.n
    from (select alvo, count(*)::int n from sobe group by alvo) c
    join public.assuntos a on a.id = c.alvo
    join public.disciplinas d on d.id = a.disciplina_id
   order by d.area, d.nome, a.nome, a.id
$$;
revoke all on function public.assuntos_filtros() from public, anon;
grant execute on function public.assuntos_filtros() to authenticated;

-- ---------------------------------------------------------------------
-- 8) Filtro "assunto" nas funções que já existem
-- Corpos da 0004 (busca), 0013 (cadernos) e 0014 (simulados), só com o filtro
-- novo. Os ids do assunto e dos subassuntos são lidos UMA vez (v_ass); sem o
-- filtro, v_ass é nulo e a subconsulta nem é executada.
-- ---------------------------------------------------------------------
create or replace function public.validar_filtros_questoes(p_filtros jsonb)
returns jsonb language plpgsql immutable set search_path = '' as $$
declare f jsonb := coalesce(p_filtros, '{}'::jsonb);
begin
  if jsonb_typeof(f) <> 'object' then
    raise exception 'Filtros inválidos.' using errcode = '22023';
  end if;
  if public.filtro_questoes_txt(f, 'ano') is not null and public.filtro_questoes_txt(f, 'ano') !~ '^\d{4}$' then
    raise exception 'Ano inválido.' using errcode = '22023';
  end if;
  if coalesce(public.filtro_questoes_txt(f, 'assunto'), '0') !~ '^\d{1,9}$' then
    raise exception 'Assunto inválido.' using errcode = '22023';
  end if;
  if coalesce(public.filtro_questoes_txt(f, 'tipo'), 'ME') not in ('ME', 'CE')
     or coalesce(public.filtro_questoes_txt(f, 'src'), 'oficial') not in ('oficial', 'minha')
     or coalesce(public.filtro_questoes_txt(f, 'status'), 'todas')
          not in ('todas', 'respondidas', 'nao_respondidas', 'acertadas', 'erradas')
     or coalesce(jsonb_typeof(f -> 'favoritas'), 'null') not in ('boolean', 'null') then
    raise exception 'Filtro inválido.' using errcode = '22023';
  end if;
  return f;
end $$;
revoke all on function public.validar_filtros_questoes(jsonb) from public, anon, authenticated;

create or replace function public.buscar_questoes(p_filtros jsonb default '{}', p_cursor text default null, p_limite int default 20)
returns table (
  id text, src text, area text, banca text, orgao text, ano int, cargo text, prova text, num text,
  materia text, tipo text, ctx text, enun text, alts jsonb, gab text, img text[], fonte text, obs text,
  ordem int, situacao text, marcada text, acertou boolean, acertos int, erros int,
  respondida_em timestamptz, favorita boolean, proximo_cursor text
)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  v_uid    uuid := auth.uid();
  f        jsonb;
  v_lim    int := least(greatest(coalesce(p_limite, 20), 1), 50);
  v_co     int;            -- ordem do cursor (null = cursor já está nas sem ordem)
  v_ci     text;           -- id do cursor
  v_tem_c  boolean := nullif(p_cursor, '') is not null;
  v_tsq    tsquery;
  v_status text;
  v_ass    int[];          -- assunto do filtro + subassuntos (nulo = sem filtro)
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  f := public.validar_filtros_questoes(p_filtros);
  if v_tem_c then
    if position(':' in p_cursor) = 0 or split_part(p_cursor, ':', 1) !~ '^-?\d{0,9}$' then
      raise exception 'Cursor inválido.' using errcode = '22023';
    end if;
    v_co := nullif(split_part(p_cursor, ':', 1), '')::int;
    v_ci := substr(p_cursor, position(':' in p_cursor) + 1);
  end if;
  v_tsq := public.questao_tsquery(public.filtro_questoes_txt(f, 'texto'));
  v_status := coalesce(public.filtro_questoes_txt(f, 'status'), 'todas');
  if public.filtro_questoes_txt(f, 'assunto') is not null then
    v_ass := public.assunto_descendentes(public.filtro_questoes_txt(f, 'assunto')::int);
  end if;

  return query
  select q.id, q.src, q.area, q.banca, q.orgao, q.ano, q.cargo, q.prova, q.num, q.materia, q.tipo,
         q.ctx, q.enun, q.alts,
         case when q.dono = v_uid or r.questao_id is not null then q.gab end,
         q.img, q.fonte,
         case when q.dono = v_uid or r.questao_id is not null then q.obs end,
         q.ordem, q.situacao, r.marcada, r.acertou, r.acertos, r.erros, r.respondida_em,
         exists (select 1 from public.favoritos fv where fv.user_id = v_uid and fv.questao_id = q.id),
         coalesce(q.ordem::text, '') || ':' || q.id
  from public.questoes q
  left join public.respostas r on r.user_id = v_uid and r.questao_id = q.id
  where ((q.dono is null and q.situacao not in ('rascunho', 'em_revisao')) or q.dono = v_uid)
    and (public.filtro_questoes_txt(f, 'area')    is null or q.area    = public.filtro_questoes_txt(f, 'area'))
    and (public.filtro_questoes_txt(f, 'banca')   is null or q.banca   = public.filtro_questoes_txt(f, 'banca'))
    and (public.filtro_questoes_txt(f, 'prova')   is null or q.prova   = public.filtro_questoes_txt(f, 'prova'))
    and (public.filtro_questoes_txt(f, 'materia') is null or q.materia = public.filtro_questoes_txt(f, 'materia'))
    and (public.filtro_questoes_txt(f, 'ano')     is null or q.ano     = public.filtro_questoes_txt(f, 'ano')::int)
    and (public.filtro_questoes_txt(f, 'tipo')    is null or q.tipo    = public.filtro_questoes_txt(f, 'tipo'))
    and (public.filtro_questoes_txt(f, 'src')     is null or q.src     = public.filtro_questoes_txt(f, 'src'))
    and (v_ass is null or q.id in (select qa.questao_id from public.questao_assuntos qa where qa.assunto_id = any (v_ass)))
    and (v_tsq is null or public.questao_tsv(q.ctx, q.enun, q.alts) @@ v_tsq)
    and (v_status = 'todas'
         or (v_status = 'respondidas'     and r.questao_id is not null)
         or (v_status = 'nao_respondidas' and r.questao_id is null)
         or (v_status = 'acertadas'       and r.acertou)
         or (v_status = 'erradas'         and r.acertou = false))
    and (coalesce(f -> 'favoritas', 'false'::jsonb) <> 'true'::jsonb
         or exists (select 1 from public.favoritos fv where fv.user_id = v_uid and fv.questao_id = q.id))
    -- paginação por cursor: depois de (v_co, v_ci) na ordem "ordem nulls last, id"
    and (not v_tem_c
         or (v_co is not null and (q.ordem > v_co or (q.ordem = v_co and q.id > v_ci) or q.ordem is null))
         or (v_co is null and q.ordem is null and q.id > v_ci))
  order by q.ordem asc nulls last, q.id asc
  limit v_lim;
end $$;
revoke all on function public.buscar_questoes(jsonb, text, int) from public, anon;
grant execute on function public.buscar_questoes(jsonb, text, int) to authenticated;

create or replace function public.contar_questoes(p_filtros jsonb default '{}')
returns int language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid    uuid := auth.uid();
  f        jsonb;
  v_tsq    tsquery;
  v_status text;
  v_ass    int[];          -- assunto do filtro + subassuntos (nulo = sem filtro)
  v_n      int;
begin
  if v_uid is null then raise exception 'Faça login.' using errcode = '42501'; end if;
  f := public.validar_filtros_questoes(p_filtros);
  v_tsq := public.questao_tsquery(public.filtro_questoes_txt(f, 'texto'));
  v_status := coalesce(public.filtro_questoes_txt(f, 'status'), 'todas');
  if public.filtro_questoes_txt(f, 'assunto') is not null then
    v_ass := public.assunto_descendentes(public.filtro_questoes_txt(f, 'assunto')::int);
  end if;
  select count(*) into v_n
  from public.questoes q
  left join public.respostas r on r.user_id = v_uid and r.questao_id = q.id
  where ((q.dono is null and q.situacao not in ('rascunho', 'em_revisao')) or q.dono = v_uid)
    and (public.filtro_questoes_txt(f, 'area')    is null or q.area    = public.filtro_questoes_txt(f, 'area'))
    and (public.filtro_questoes_txt(f, 'banca')   is null or q.banca   = public.filtro_questoes_txt(f, 'banca'))
    and (public.filtro_questoes_txt(f, 'prova')   is null or q.prova   = public.filtro_questoes_txt(f, 'prova'))
    and (public.filtro_questoes_txt(f, 'materia') is null or q.materia = public.filtro_questoes_txt(f, 'materia'))
    and (public.filtro_questoes_txt(f, 'ano')     is null or q.ano     = public.filtro_questoes_txt(f, 'ano')::int)
    and (public.filtro_questoes_txt(f, 'tipo')    is null or q.tipo    = public.filtro_questoes_txt(f, 'tipo'))
    and (public.filtro_questoes_txt(f, 'src')     is null or q.src     = public.filtro_questoes_txt(f, 'src'))
    and (v_ass is null or q.id in (select qa.questao_id from public.questao_assuntos qa where qa.assunto_id = any (v_ass)))
    and (v_tsq is null or public.questao_tsv(q.ctx, q.enun, q.alts) @@ v_tsq)
    and (v_status = 'todas'
         or (v_status = 'respondidas'     and r.questao_id is not null)
         or (v_status = 'nao_respondidas' and r.questao_id is null)
         or (v_status = 'acertadas'       and r.acertou)
         or (v_status = 'erradas'         and r.acertou = false))
    and (coalesce(f -> 'favoritas', 'false'::jsonb) <> 'true'::jsonb
         or exists (select 1 from public.favoritos fv where fv.user_id = v_uid and fv.questao_id = q.id));
  return v_n;
end $$;
revoke all on function public.contar_questoes(jsonb) from public, anon;
grant execute on function public.contar_questoes(jsonb) to authenticated;

create or replace function public.caderno_normalizar_filtros(p_filtros jsonb)
returns jsonb language plpgsql immutable set search_path = '' as $$
declare f jsonb := public.validar_filtros_questoes(p_filtros); v_out jsonb := '{}'::jsonb; k text;
begin
  foreach k in array array['area', 'banca', 'prova', 'materia', 'ano', 'tipo', 'src', 'texto', 'status', 'assunto'] loop
    if public.filtro_questoes_txt(f, k) is not null then
      v_out := v_out || jsonb_build_object(k, pg_catalog.left(public.filtro_questoes_txt(f, k), case when k = 'texto' then 200 else 300 end));
    end if;
  end loop;
  if f -> 'favoritas' = 'true'::jsonb then v_out := v_out || '{"favoritas": true}'::jsonb; end if;
  return v_out;
end $$;
revoke all on function public.caderno_normalizar_filtros(jsonb) from public, anon, authenticated;

create or replace function public.caderno_ids(p_uid uuid, p_caderno uuid)
returns table (questao_id text, manual boolean)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  f        jsonb;
  v_tem_f  boolean;
  v_tsq    tsquery;
  v_status text;
  v_ass    int[];          -- assunto do filtro + subassuntos (nulo = sem filtro)
begin
  select c.filtros into f from public.cadernos c where c.id = p_caderno;
  if not found then return; end if;
  f := coalesce(f, '{}'::jsonb);
  v_tem_f := f <> '{}'::jsonb;   -- salvar_caderno guarda só filtros preenchidos
  v_tsq := public.questao_tsquery(public.filtro_questoes_txt(f, 'texto'));
  v_status := coalesce(public.filtro_questoes_txt(f, 'status'), 'todas');
  if public.filtro_questoes_txt(f, 'assunto') is not null then
    v_ass := public.assunto_descendentes(public.filtro_questoes_txt(f, 'assunto')::int);
  end if;
  return query
  select x.id, bool_or(x.manual) from (
    select q.id, true as manual
      from public.caderno_questoes cq join public.questoes q on q.id = cq.questao_id
     where cq.caderno_id = p_caderno
       and ((q.dono is null and q.situacao not in ('rascunho', 'em_revisao')) or q.dono = p_uid)
    union all
    select q.id, false
      from public.questoes q
      left join public.respostas r on r.user_id = p_uid and r.questao_id = q.id
     where v_tem_f
       and ((q.dono is null and q.situacao not in ('rascunho', 'em_revisao')) or q.dono = p_uid)
       and (public.filtro_questoes_txt(f, 'area')    is null or q.area    = public.filtro_questoes_txt(f, 'area'))
       and (public.filtro_questoes_txt(f, 'banca')   is null or q.banca   = public.filtro_questoes_txt(f, 'banca'))
       and (public.filtro_questoes_txt(f, 'prova')   is null or q.prova   = public.filtro_questoes_txt(f, 'prova'))
       and (public.filtro_questoes_txt(f, 'materia') is null or q.materia = public.filtro_questoes_txt(f, 'materia'))
       and (public.filtro_questoes_txt(f, 'ano')     is null or q.ano     = public.filtro_questoes_txt(f, 'ano')::int)
       and (public.filtro_questoes_txt(f, 'tipo')    is null or q.tipo    = public.filtro_questoes_txt(f, 'tipo'))
       and (public.filtro_questoes_txt(f, 'src')     is null or q.src     = public.filtro_questoes_txt(f, 'src'))
       and (v_ass is null or q.id in (select qa.questao_id from public.questao_assuntos qa where qa.assunto_id = any (v_ass)))
       and (v_tsq is null or public.questao_tsv(q.ctx, q.enun, q.alts) @@ v_tsq)
       and (v_status = 'todas'
            or (v_status = 'respondidas'     and r.questao_id is not null)
            or (v_status = 'nao_respondidas' and r.questao_id is null)
            or (v_status = 'acertadas'       and r.acertou)
            or (v_status = 'erradas'         and r.acertou = false))
       and (coalesce(f -> 'favoritas', 'false'::jsonb) <> 'true'::jsonb
            or exists (select 1 from public.favoritos fv where fv.user_id = p_uid and fv.questao_id = q.id))
  ) x
  group by x.id;
end $$;
revoke all on function public.caderno_ids(uuid, uuid) from public, anon, authenticated;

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
  v_ass    int[];          -- assunto do filtro + subassuntos (nulo = sem filtro)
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
  if public.filtro_questoes_txt(f, 'assunto') is not null then
    v_ass := public.assunto_descendentes(public.filtro_questoes_txt(f, 'assunto')::int);
  end if;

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
     and (v_ass is null or q.id in (select qa.questao_id from public.questao_assuntos qa where qa.assunto_id = any (v_ass)))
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
