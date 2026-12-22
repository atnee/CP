-- =====================================================================
-- Fase 2 · Sprint 7 · Migração 0019 — cadastro e revisão de questões oficiais
-- (B-090). Somente aditiva; pode rodar de novo sem perder dados.
-- Rodar DEPOIS das migrações 0002–0018.
--
-- O que faz:
--  1. Tabela questoes_edicao (só o servidor lê e grava): quem criou, editou e
--     revisou cada questão no painel, a última nota e se foi excluída.
--  2. RPCs da equipe (admin e editor; toda gravação vai para a auditoria):
--     admin_questoes, admin_questao, admin_salvar_questao,
--     admin_situacao_questao, admin_excluir_questao, admin_importar_questoes.
--  3. Fecha o acesso do aluno a oficiais em rascunho/em revisão que ele nunca
--     respondeu: responder, sincronizar_respostas(_v2), denunciar, anotações e
--     favoritos (via questao_visivel). Busca, cadernos, revisão, simulados e
--     detalhes_questao já escondiam essas questões.
--  4. admin_moderar_denuncia não publica mais questão em rascunho; publicar uma
--     "em revisão" por ali exige admin/editor e questão sem pendência.
--  5. carregar_oficiais pula (e conta em "puladas") as questões editadas ou
--     excluídas no painel.
--
-- Regras de publicação
--  · Questão nova ou importada nasce em rascunho. Caminho: rascunho → em_revisao
--    → ativa. De em_revisao dá para devolver ao rascunho (com nota). Uma ativa
--    pode virar anulada, desatualizada ou voltar a em_revisao, e vice-versa.
--    Tudo que sai de em_revisao para o aluno, e tudo que volta a ser "ativa",
--    passa pela validação completa.
--  · Editar questão JÁ PUBLICADA (ativa, anulada ou desatualizada): se mudou o
--    que o aluno vê para responder ou o gabarito (tipo, texto-base, enunciado,
--    alternativas, gabarito, figuras), ela volta sozinha para em_revisao e sai do
--    ar até alguém publicar de novo. Dados de catálogo (área, matéria, banca,
--    órgão, ano, cargo, prova, número, fonte, origem, licença) e o comentário
--    não tiram a questão do ar.
--  · Questão em uso (respondida ou em algum simulado): não troca de tipo nem
--    perde letra de alternativa (as respostas guardadas ficariam sem sentido).
--  · Edição concorrente: quem salva manda a "versao" que leu (resumo do
--    conteúdo e da situação). Se algo mudou no meio, por qualquer caminho, a
--    gravação é recusada com "conflito: ...".
--
-- Mudar o gabarito ou anular uma questão que já tem respostas
--  · respostas.acertou e tentativas.correta NÃO são reescritos: o histórico e o
--    desempenho de cada aluno ficam com a correção feita na época. Quem refizer
--    a questão é corrigido pelo gabarito novo. Mudar o gabarito nessa situação
--    exige p_ciente = true.
--  · Simulado em andamento com a questão continua funcionando mesmo com ela fora
--    do ar, e é corrigido no fim com o gabarito que estiver valendo. Simulado
--    finalizado mantém a nota gravada.
--
-- Excluir: só rascunho que ninguém usou (nenhuma linha em nenhuma tabela que
-- aponte para a questão, fora os assuntos). As outras saem do ar pela situação.
--
-- Atenção: rodar de novo a 0002, 0003, 0005, 0008 ou 0009 recria as versões
-- antigas das funções dos itens 3 a 5. Depois delas, rode esta de novo.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) Quem criou, editou e revisou. Sem chave estrangeira para questoes de
-- propósito: a linha de uma questão excluída fica, para a carga das oficiais
-- não trazê-la de volta.
-- ---------------------------------------------------------------------
create table if not exists public.questoes_edicao (
  questao_id   text primary key,
  criada_por   uuid references auth.users(id) on delete set null,
  criada_em    timestamptz,                -- nulo = não foi criada pelo painel
  editada_por  uuid references auth.users(id) on delete set null,
  editada_em   timestamptz,                -- preenchida = a carga das oficiais não mexe mais
  revisada_por uuid references auth.users(id) on delete set null,
  revisada_em  timestamptz,
  nota         text check (nota is null or char_length(nota) <= 1000),   -- da última mudança de situação
  excluida_em  timestamptz
);
alter table public.questoes_edicao enable row level security;
revoke all on public.questoes_edicao from public, anon, authenticated;   -- só pelas RPCs

-- ---------------------------------------------------------------------
-- 2) Auxiliares internas (sem grant)
-- ---------------------------------------------------------------------
-- campos que o painel edita, no formato de entrada das RPCs
create or replace function public.questao_dados(q public.questoes)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('area', q.area, 'materia', q.materia, 'banca', q.banca, 'orgao', q.orgao, 'ano', q.ano,
    'cargo', q.cargo, 'prova', q.prova, 'num', q.num, 'tipo', q.tipo, 'ctx', q.ctx, 'enun', q.enun,
    'alts', q.alts, 'gab', q.gab, 'img', to_jsonb(q.img), 'fonte', q.fonte, 'obs', q.obs,
    'origem', q.origem, 'licenca', q.licenca)
$$;
revoke all on function public.questao_dados(public.questoes) from public, anon, authenticated;

-- resumo do que está gravado (controle de edição concorrente)
create or replace function public.questao_versao(q public.questoes)
returns text language sql stable set search_path = '' as $$
  select pg_catalog.md5(q.situacao || public.questao_dados(q)::text)
$$;
revoke all on function public.questao_versao(public.questoes) from public, anon, authenticated;

-- Limpa e valida os dados de uma questão. Devolve {dados, erros, avisos}:
-- dados = valores limpos (vazio vira nulo); erros/avisos = [{campo, erro}].
create or replace function public.questao_preparar(p jsonb)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_out  jsonb := '{}'::jsonb;
  v_err  jsonb := '[]'::jsonb;
  v_avi  jsonb := '[]'::jsonb;
  v_alts jsonb;
  v_img  text[] := '{}';
  v_t    text;
  v_max  int;
  v_let  text;
  v_ano  int;
  k      text;
  v      jsonb;
  c_rot  constant jsonb := '{"area":"Área","materia":"Matéria","banca":"Banca","orgao":"Órgão","ano":"Ano","cargo":"Cargo","prova":"Prova","num":"Número","tipo":"Tipo","ctx":"Texto-base","enun":"Enunciado","alts":"Alternativas","gab":"Gabarito","img":"Figuras","fonte":"Fonte","obs":"Comentário","origem":"Origem","licenca":"Licença"}';
  c_max  constant jsonb := '{"area":120,"materia":120,"banca":120,"orgao":200,"cargo":200,"prova":200,"num":20,"tipo":10,"gab":10,"fonte":500,"origem":40,"licenca":40,"ctx":40000,"enun":20000,"obs":20000}';
begin
  if p is null or jsonb_typeof(p) <> 'object' then
    return jsonb_build_object('dados', '{}'::jsonb, 'avisos', '[]'::jsonb,
      'erros', '[{"campo":"","erro":"A questão deve ser um objeto com os campos."}]'::jsonb);
  end if;
  for k in select key from jsonb_object_keys(p) key where not c_rot ? key order by 1 loop
    v_err := v_err || jsonb_build_object('campo', left(k, 60), 'erro', 'Campo desconhecido: "' || left(k, 60) || '".');
  end loop;

  -- textos
  for k, v_max in select key, value::int from jsonb_each_text(c_max) loop
    v := p -> k; v_t := null;
    if v is not null and jsonb_typeof(v) not in ('string', 'number', 'null') then
      v_err := v_err || jsonb_build_object('campo', k, 'erro', (c_rot ->> k) || ': deve ser um texto.');
    else
      if k in ('ctx', 'enun', 'obs') then
        v_t := btrim(replace(replace(p ->> k, E'\r\n', E'\n'), E'\r', E'\n'), E' \t\n');
      else
        v_t := public.taxo_nome(p ->> k);
      end if;
      if k in ('tipo', 'gab') then v_t := upper(v_t); end if;
      v_t := nullif(v_t, '');
      if char_length(v_t) > v_max then
        v_err := v_err || jsonb_build_object('campo', k, 'erro', (c_rot ->> k) || ': no máximo ' || v_max || ' caracteres.');
      end if;
    end if;
    v_out := v_out || jsonb_build_object(k, v_t);
  end loop;
  foreach k in array array['area', 'materia', 'enun', 'tipo', 'gab', 'origem', 'licenca'] loop
    if v_out ->> k is null then
      if not exists (select 1 from jsonb_array_elements(v_err) e where e ->> 'campo' = k) then
        v_err := v_err || jsonb_build_object('campo', k, 'erro', (c_rot ->> k) || ': obrigatório.');
      end if;
    elsif k in ('area', 'materia') and public.taxo_norm(v_out ->> k) = '' then
      v_err := v_err || jsonb_build_object('campo', k, 'erro', (c_rot ->> k) || ': nome inválido.');
    end if;
  end loop;
  if v_out ->> 'origem' not in ('oficial_publica', 'licenciada', 'autorizada', 'autoral', 'ia_revisada') then
    v_err := v_err || jsonb_build_object('campo', 'origem', 'erro', 'Origem inválida.');
  end if;
  if v_out ->> 'licenca' not in ('a_validar', 'dominio_publico', 'propria', 'licenciada', 'autorizada') then
    v_err := v_err || jsonb_build_object('campo', 'licenca', 'erro', 'Licença inválida.');
  end if;
  if v_out ->> 'origem' = 'oficial_publica' and v_out ->> 'banca' is null then
    v_err := v_err || jsonb_build_object('campo', 'banca', 'erro', 'Banca: obrigatória para questão de prova oficial.');
  end if;

  -- ano
  v_t := nullif(btrim(coalesce(p ->> 'ano', '')), '');
  if v_t ~ '^\d{4}$' and v_t::int between 1950 and extract(year from now())::int + 1 then
    v_ano := v_t::int;
  elsif v_t is not null then
    v_err := v_err || jsonb_build_object('campo', 'ano', 'erro', 'Ano: use 4 dígitos, de 1950 até o ano que vem.');
  elsif v_out ->> 'origem' = 'oficial_publica' then
    v_err := v_err || jsonb_build_object('campo', 'ano', 'erro', 'Ano: obrigatório para questão de prova oficial.');
  end if;
  v_out := v_out || jsonb_build_object('ano', v_ano);

  -- figuras
  v := coalesce(nullif(p -> 'img', 'null'::jsonb), '[]'::jsonb);
  if jsonb_typeof(v) <> 'array' or jsonb_array_length(v) > 10
     or exists (select 1 from jsonb_array_elements(case when jsonb_typeof(v) = 'array' then v else '[]'::jsonb end) e where jsonb_typeof(e) <> 'string') then
    v_err := v_err || jsonb_build_object('campo', 'img', 'erro', 'Figuras: envie uma lista com até 10 códigos.');
  else
    select coalesce(array_agg(x.id order by x.n), '{}') into v_img
      from (select btrim(e) as id, min(n) as n from jsonb_array_elements_text(v) with ordinality t(e, n) where btrim(e) <> '' group by 1) x;
    select string_agg(left(i, 60), ', ') into v_t from unnest(v_img) i where not exists (select 1 from public.imagens m where m.id = i);
    if v_t is not null then
      v_err := v_err || jsonb_build_object('campo', 'img', 'erro', 'Figura que não existe no banco: ' || v_t || '.');
    end if;
  end if;
  v_out := v_out || jsonb_build_object('img', to_jsonb(v_img));

  -- tipo, alternativas e gabarito
  v := coalesce(nullif(p -> 'alts', 'null'::jsonb), '{}'::jsonb);
  if jsonb_typeof(v) <> 'object' or exists (select 1 from jsonb_each(case when jsonb_typeof(v) = 'object' then v else '{}'::jsonb end) e
                                              where jsonb_typeof(e.value) not in ('string', 'number') or upper(btrim(e.key)) !~ '^[A-E]$') then
    v_err := v_err || jsonb_build_object('campo', 'alts', 'erro', 'Alternativas: use as letras A a E, cada uma com um texto.');
  elsif (select count(*) <> count(distinct upper(btrim(x))) from jsonb_object_keys(v) x) then
    v_err := v_err || jsonb_build_object('campo', 'alts', 'erro', 'Alternativas: há letra repetida.');
  else
    select jsonb_object_agg(upper(btrim(e.key)), btrim(replace(e.value, E'\r\n', E'\n'), E' \t\n')) into v_alts from jsonb_each_text(v) e;
    if v_out ->> 'tipo' = 'CE' then
      if v_alts is not null then
        v_err := v_err || jsonb_build_object('campo', 'alts', 'erro', 'Alternativas: questão de certo ou errado não tem alternativas.');
      end if;
    elsif v_out ->> 'tipo' = 'ME' then
      select string_agg(x, '' order by x) into v_let from jsonb_object_keys(coalesce(v_alts, '{}'::jsonb)) x;
      if coalesce(v_let, '') not in ('AB', 'ABC', 'ABCD', 'ABCDE') then
        v_err := v_err || jsonb_build_object('campo', 'alts', 'erro', 'Alternativas: de 2 a 5, em sequência a partir da A (sem pular letra).');
      -- sem texto só quando estão todas na figura
      elsif exists (select 1 from jsonb_each_text(v_alts) e where e.value = '')
            and (cardinality(v_img) = 0 or exists (select 1 from jsonb_each_text(v_alts) e where e.value <> '')) then
        v_err := v_err || jsonb_build_object('campo', 'alts', 'erro', 'Alternativas: há alternativa sem texto (só pode quando todas estão na figura).');
      elsif exists (select 1 from jsonb_each_text(v_alts) e where char_length(e.value) > 5000) then
        v_err := v_err || jsonb_build_object('campo', 'alts', 'erro', 'Alternativas: no máximo 5000 caracteres em cada uma.');
      elsif v_out ->> 'gab' is not null and not v_alts ? (v_out ->> 'gab') then
        v_err := v_err || jsonb_build_object('campo', 'gab', 'erro', 'Gabarito: a letra não está entre as alternativas.');
      end if;
    end if;
  end if;
  v_out := v_out || jsonb_build_object('alts', v_alts);
  if v_out ->> 'tipo' not in ('ME', 'CE') then
    v_err := v_err || jsonb_build_object('campo', 'tipo', 'erro', 'Tipo: use ME (múltipla escolha) ou CE (certo ou errado).');
  elsif v_out ->> 'tipo' = 'CE' and v_out ->> 'gab' not in ('C', 'E') then
    v_err := v_err || jsonb_build_object('campo', 'gab', 'erro', 'Gabarito: use C (certo) ou E (errado).');
  end if;
  if octet_length(v_out::text) > 122880 then
    v_err := v_err || jsonb_build_object('campo', '', 'erro', 'A questão é grande demais.');
  end if;

  -- avisos (não impedem)
  if v_out ->> 'area' is not null and v_out ->> 'materia' is not null and public.taxo_disciplina(v_out ->> 'area', v_out ->> 'materia') is null then
    v_avi := v_avi || jsonb_build_object('campo', 'materia', 'erro', 'Matéria nova: "' || (v_out ->> 'materia') || '" será criada em ' || (v_out ->> 'area') || '.');
  end if;
  if v_out ->> 'banca' is not null and not exists (select 1 from public.bancas b where b.nome_norm = public.taxo_norm(v_out ->> 'banca')) then
    v_avi := v_avi || jsonb_build_object('campo', 'banca', 'erro', 'Banca nova: "' || (v_out ->> 'banca') || '" será criada.');
  end if;
  if v_out ->> 'orgao' is not null and not exists (select 1 from public.orgaos o where o.nome_norm = public.taxo_norm(v_out ->> 'orgao')) then
    v_avi := v_avi || jsonb_build_object('campo', 'orgao', 'erro', 'Órgão novo: "' || (v_out ->> 'orgao') || '" será criado.');
  end if;
  if v_out ->> 'licenca' = 'a_validar' then
    v_avi := v_avi || jsonb_build_object('campo', 'licenca', 'erro', 'Licença ainda a validar.');
  end if;
  return jsonb_build_object('dados', v_out, 'erros', v_err, 'avisos', v_avi);
end $$;
revoke all on function public.questao_preparar(jsonb) from public, anon, authenticated;

-- mensagem única com os erros
create or replace function public.questao_erros_txt(p_erros jsonb)
returns text language sql immutable set search_path = '' as $$
  select string_agg(e.value ->> 'erro', ' ' order by e.ordinality) from jsonb_array_elements(p_erros) with ordinality e
$$;
revoke all on function public.questao_erros_txt(jsonb) from public, anon, authenticated;

-- quanto a questão já foi usada
create or replace function public.questao_uso(p_id text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'respostas',  (select count(*) from public.respostas x where x.questao_id = p_id),
    'tentativas', (select count(*) from public.tentativas x where x.questao_id = p_id),
    'favoritos',  (select count(*) from public.favoritos x where x.questao_id = p_id),
    'cadernos',   (select count(*) from public.caderno_questoes x where x.questao_id = p_id),
    'simulados',  (select count(*) from public.simulado_questoes x where x.questao_id = p_id),
    'simulados_em_andamento', (select count(*) from public.simulado_questoes x join public.simulados s on s.id = x.simulado_id
                                where x.questao_id = p_id and s.status = 'em_andamento'),
    'anotacoes',  (select count(*) from public.anotacoes x where x.questao_id = p_id),
    'denuncias',  (select count(*) from public.denuncias x where x.questao_id = p_id),
    'denuncias_abertas', (select count(*) from public.denuncias x where x.questao_id = p_id and x.status in ('aberta', 'em_analise')))
$$;
revoke all on function public.questao_uso(text) from public, anon, authenticated;

-- alguma linha de alguma tabela aponta para a questão? (assuntos não contam)
-- Lê as chaves estrangeiras, então tabelas de migrações futuras já entram.
create or replace function public.questao_usada(p_id text)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare v_fk record; v_tem boolean;
begin
  for v_fk in
    select c.conrelid::regclass as tabela, a.attname as coluna
      from pg_catalog.pg_constraint c
      join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
     where c.contype = 'f' and c.confrelid = 'public.questoes'::regclass and array_length(c.conkey, 1) = 1
       and c.conrelid <> 'public.questao_assuntos'::regclass
  loop
    execute format('select exists (select 1 from %s where %I = $1)', v_fk.tabela, v_fk.coluna) into v_tem using p_id;
    if v_tem then return true; end if;
  end loop;
  return false;
end $$;
revoke all on function public.questao_usada(text) from public, anon, authenticated;

create or replace function public.questao_transicoes(p_situacao text)
returns text[] language sql immutable set search_path = '' as $$
  select case p_situacao
    when 'rascunho'      then array['em_revisao']
    when 'em_revisao'    then array['ativa', 'rascunho', 'anulada', 'desatualizada']
    when 'ativa'         then array['em_revisao', 'anulada', 'desatualizada']
    when 'anulada'       then array['ativa', 'em_revisao', 'desatualizada']
    when 'desatualizada' then array['ativa', 'em_revisao', 'anulada']
    else '{}'::text[] end
$$;
revoke all on function public.questao_transicoes(text) from public, anon, authenticated;

-- outras oficiais com o mesmo enunciado (sem acento, pontuação nem maiúsculas)
create or replace function public.questao_iguais(p_enun text, p_menos text default null)
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(q.id order by q.id), '[]'::jsonb) from public.questoes q
   where q.dono is null and q.id is distinct from p_menos
     and public.taxo_slug(p_enun) <> '' and public.taxo_slug(q.enun) = public.taxo_slug(p_enun)
$$;
revoke all on function public.questao_iguais(text, text) from public, anon, authenticated;

-- oficial travada para gravar, já conferida a versão
create or replace function public.questao_travar(p_id text, p_versao text)
returns public.questoes language plpgsql security definer set search_path = '' as $$
declare q public.questoes%rowtype;
begin
  perform public.taxo_travar();   -- mesma ordem das RPCs da taxonomia: trava geral, depois a linha
  select * into q from public.questoes where id = p_id and dono is null for update;
  if not found then raise exception 'Questão não encontrada.' using errcode = 'P0002'; end if;
  if p_versao is distinct from public.questao_versao(q) then
    raise exception 'conflito: a questão foi alterada por outra pessoa depois que você a abriu. Nada foi gravado; recarregue para ver a versão atual.'
      using errcode = 'P0001';
  end if;
  return q;
end $$;
revoke all on function public.questao_travar(text, text) from public, anon, authenticated;

-- questão completa para o painel (supõe papel já conferido). E-mails só para admin.
create or replace function public.questao_painel(p_id text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  q       public.questoes%rowtype;
  e       public.questoes_edicao%rowtype;
  v_admin boolean := public.admin_papel_atual() = 'admin';
  v_prep  jsonb;
begin
  select * into q from public.questoes where id = p_id and dono is null;
  if not found then raise exception 'Questão não encontrada.' using errcode = 'P0002'; end if;
  select * into e from public.questoes_edicao where questao_id = p_id;
  v_prep := public.questao_preparar(public.questao_dados(q));
  return jsonb_build_object(
    'id', q.id, 'situacao', q.situacao, 'versao', public.questao_versao(q), 'disciplina_id', q.disciplina_id,
    'dados', public.questao_dados(q),
    'pendencias', v_prep -> 'erros', 'avisos', v_prep -> 'avisos',
    'transicoes', to_jsonb(public.questao_transicoes(q.situacao)),
    'uso', public.questao_uso(p_id),
    'pode_excluir', q.situacao = 'rascunho' and not public.questao_usada(p_id),
    'iguais', case when q.situacao in ('rascunho', 'em_revisao') then public.questao_iguais(q.enun, q.id) else '[]'::jsonb end,
    'assuntos', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'nome', a.nome) order by a.nome)
                            from public.questao_assuntos qa join public.assuntos a on a.id = qa.assunto_id where qa.questao_id = p_id), '[]'::jsonb),
    'edicao', jsonb_build_object(
      'no_painel', e.criada_em is not null, 'criada_em', coalesce(e.criada_em, q.criada_em), 'editada_em', e.editada_em, 'revisada_em', e.revisada_em, 'nota', e.nota,
      'criada_por',   case when v_admin then (select u.email from auth.users u where u.id = e.criada_por) end,
      'editada_por',  case when v_admin then (select u.email from auth.users u where u.id = e.editada_por) end,
      'revisada_por', case when v_admin then (select u.email from auth.users u where u.id = e.revisada_por) end),
    'historico', coalesce((select jsonb_agg(jsonb_build_object('ocorrido_em', l.ocorrido_em, 'acao', l.acao, 'voce', l.ator = auth.uid(),
          'ator_email', case when v_admin then (select u.email from auth.users u where u.id = l.ator) end,
          'campos', l.detalhes -> 'campos', 'situacao_anterior', l.detalhes -> 'situacao_anterior', 'situacao', l.detalhes -> 'situacao',
          'nota', l.detalhes -> 'nota', 'gab_antes', l.detalhes #> '{antes,gab}', 'gab_depois', l.detalhes #> '{depois,gab}') order by l.id desc)
        from (select * from public.logs_auditoria l0 where l0.alvo = 'questao:' || p_id order by l0.id desc limit 20) l), '[]'::jsonb));
end $$;
revoke all on function public.questao_painel(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 3) RPCs do painel (admin e editor)
-- ---------------------------------------------------------------------
-- Lista. p_filtros (todos opcionais): situacao, disciplina (id), area, banca,
-- ano, tipo, texto (busca ou id exato), id. Cursor "ordem:id". "contagem" usa os
-- mesmos filtros, menos a situação.
create or replace function public.admin_questoes(p_filtros jsonb default '{}', p_cursor text default null, p_limite int default 20)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  f       jsonb := coalesce(p_filtros, '{}'::jsonb);
  v_lim   int := public.admin_limite(p_limite);
  v_sit   text; v_disc int; v_area text; v_banca text; v_ano int; v_tipo text; v_txt text; v_id text;
  v_tsq   tsquery;
  v_tem_c boolean := nullif(p_cursor, '') is not null;
  v_co    int;
  v_ci    text;
  v_itens jsonb;
  v_n     int;
  v_cont  jsonb;
begin
  perform public.admin_exigir(array['admin','editor']);
  if jsonb_typeof(f) <> 'object' then raise exception 'Filtros inválidos.' using errcode = '22023'; end if;
  v_sit := public.filtro_questoes_txt(f, 'situacao');
  v_tipo := public.filtro_questoes_txt(f, 'tipo');
  if coalesce(public.filtro_questoes_txt(f, 'disciplina'), '0') !~ '^\d{1,9}$'
     or coalesce(public.filtro_questoes_txt(f, 'ano'), '2000') !~ '^\d{4}$'
     or coalesce(v_tipo, 'ME') not in ('ME', 'CE')
     or coalesce(v_sit, 'ativa') not in ('ativa', 'anulada', 'desatualizada', 'rascunho', 'em_revisao') then
    raise exception 'Filtro inválido.' using errcode = '22023';
  end if;
  v_disc := public.filtro_questoes_txt(f, 'disciplina')::int;
  v_ano := public.filtro_questoes_txt(f, 'ano')::int;
  v_area := public.filtro_questoes_txt(f, 'area');
  v_banca := public.filtro_questoes_txt(f, 'banca');
  v_txt := public.filtro_questoes_txt(f, 'texto');
  v_id := public.filtro_questoes_txt(f, 'id');
  v_tsq := public.questao_tsquery(v_txt);
  if v_tem_c then
    if position(':' in p_cursor) = 0 or split_part(p_cursor, ':', 1) !~ '^-?\d{0,9}$' then
      raise exception 'Cursor inválido.' using errcode = '22023';
    end if;
    v_co := nullif(split_part(p_cursor, ':', 1), '')::int;
    v_ci := substr(p_cursor, position(':' in p_cursor) + 1);
  end if;
  with base as materialized (
    select q.id, q.ordem, q.situacao from public.questoes q
     where q.dono is null
       and (v_disc is null or q.disciplina_id = v_disc)
       and (v_area is null or q.area = v_area)
       and (v_banca is null or q.banca = v_banca)
       and (v_ano is null or q.ano = v_ano)
       and (v_tipo is null or q.tipo = v_tipo)
       and (v_id is null or q.id = v_id)
       -- texto só com sinais não gera consulta: aí vale apenas o id exato
       and (v_txt is null or q.id = v_txt or (v_tsq is not null and public.questao_tsv(q.ctx, q.enun, q.alts) @@ v_tsq))
  ), pagina as (
    select b.id, b.ordem from base b
     where (v_sit is null or b.situacao = v_sit)
       and (not v_tem_c
            or (v_co is not null and (b.ordem > v_co or (b.ordem = v_co and b.id > v_ci) or b.ordem is null))
            or (v_co is null and b.ordem is null and b.id > v_ci))
     order by b.ordem asc nulls last, b.id limit v_lim
  )
  select (select coalesce(jsonb_object_agg(s.situacao, s.n), '{}'::jsonb) from (select b.situacao, count(*) n from base b group by 1) s),
         (select count(*) from pagina),
         coalesce((select jsonb_agg(jsonb_build_object(
           'id', q.id, 'situacao', q.situacao, 'area', q.area, 'materia', q.materia, 'banca', q.banca, 'orgao', q.orgao, 'ano', q.ano,
           'prova', q.prova, 'num', q.num, 'tipo', q.tipo, 'enun', left(q.enun, 300),
           'respostas', (select count(*) from public.respostas r where r.questao_id = q.id),
           'denuncias_abertas', (select count(*) from public.denuncias d where d.questao_id = q.id and d.status in ('aberta', 'em_analise')),
           'pendencias', jsonb_array_length(public.questao_preparar(public.questao_dados(q)) -> 'erros'),
           'nota', (select e.nota from public.questoes_edicao e where e.questao_id = q.id),
           'cursor', coalesce(q.ordem::text, '') || ':' || q.id) order by q.ordem asc nulls last, q.id)
           from pagina p join public.questoes q on q.id = p.id), '[]'::jsonb)
    into v_cont, v_n, v_itens;
  return jsonb_build_object('itens', v_itens, 'contagem', v_cont,
    'total', coalesce((select sum(x.value::int) from jsonb_each_text(v_cont) x where v_sit is null or x.key = v_sit), 0),
    'proximo', case when v_n = v_lim then v_itens -> (v_n - 1) ->> 'cursor' end);
end $$;
revoke all on function public.admin_questoes(jsonb, text, int) from public, anon;
grant execute on function public.admin_questoes(jsonb, text, int) to authenticated;

create or replace function public.admin_questao(p_id text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.admin_exigir(array['admin','editor']);
  return public.questao_painel(p_id);
end $$;
revoke all on function public.admin_questao(text) from public, anon;
grant execute on function public.admin_questao(text) to authenticated;

-- grava uma questão nova em rascunho (interna; dados já preparados e sem erro)
create or replace function public.questao_inserir(d jsonb, p_ordem int)
returns text language plpgsql security definer set search_path = '' as $$
declare v_id text;
begin
  loop
    v_id := 'q-' || left(replace(gen_random_uuid()::text, '-', ''), 20);
    exit when not exists (select 1 from public.questoes where id = v_id) and not exists (select 1 from public.questoes_edicao where questao_id = v_id);
  end loop;
  insert into public.questoes (id, src, situacao, ordem, area, materia, banca, orgao, ano, cargo, prova, num, tipo, ctx, enun, alts, gab, img, fonte, obs, origem, licenca)
  values (v_id, 'oficial', 'rascunho', p_ordem, d ->> 'area', d ->> 'materia', d ->> 'banca', d ->> 'orgao', (d ->> 'ano')::int, d ->> 'cargo', d ->> 'prova',
          d ->> 'num', d ->> 'tipo', d ->> 'ctx', d ->> 'enun', nullif(d -> 'alts', 'null'::jsonb), d ->> 'gab',
          array(select jsonb_array_elements_text(d -> 'img')), d ->> 'fonte', d ->> 'obs', d ->> 'origem', d ->> 'licenca');
  insert into public.questoes_edicao (questao_id, criada_por, criada_em, editada_por, editada_em) values (v_id, auth.uid(), now(), auth.uid(), now());
  return v_id;
end $$;
revoke all on function public.questao_inserir(jsonb, int) from public, anon, authenticated;

-- Criar (p_id nulo) ou editar. Na edição p_dados pode trazer só os campos que
-- mudam e p_versao é obrigatória. Devolve o mesmo que admin_questao, mais
-- {criada, campos (alterados), saiu_do_ar}.
create or replace function public.admin_salvar_questao(
  p_id text default null, p_dados jsonb default '{}', p_versao text default null, p_ciente boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  q        public.questoes%rowtype;
  v_prep   jsonb;
  d        jsonb;
  a        jsonb;
  v_campos text[];
  v_cont   boolean;
  v_sit    text;
  v_id     text;
  v_uso    jsonb;
  v_res    int;
begin
  perform public.admin_exigir(array['admin','editor']);
  if jsonb_typeof(coalesce(p_dados, 'null'::jsonb)) <> 'object' then
    raise exception 'Dados da questão inválidos.' using errcode = '22023';
  end if;
  if octet_length(p_dados::text) > 400000 then raise exception 'A questão é grande demais.' using errcode = '22023'; end if;

  if p_id is null then
    perform public.taxo_travar();
    v_prep := public.questao_preparar('{"origem":"oficial_publica","licenca":"a_validar"}'::jsonb || p_dados);
    if jsonb_array_length(v_prep -> 'erros') > 0 then
      raise exception '%', public.questao_erros_txt(v_prep -> 'erros') using errcode = '22023', hint = (v_prep -> 'erros')::text;
    end if;
    d := v_prep -> 'dados';
    v_id := public.questao_inserir(d, (select coalesce(max(x.ordem), 0) + 1 from public.questoes x where x.dono is null));
    perform public.registrar_auditoria('questao_criada', 'questao:' || v_id,
      jsonb_build_object('situacao', 'rascunho', 'materia', d ->> 'materia', 'enun', left(d ->> 'enun', 200)), auth.uid());
    return public.questao_painel(v_id) || jsonb_build_object('criada', true, 'campos', '[]'::jsonb, 'saiu_do_ar', false);
  end if;

  q := public.questao_travar(p_id, p_versao);
  a := public.questao_preparar(public.questao_dados(q)) -> 'dados';   -- como está hoje, na mesma forma limpa
  v_prep := public.questao_preparar(public.questao_dados(q) || p_dados);
  if jsonb_array_length(v_prep -> 'erros') > 0 then
    raise exception '%', public.questao_erros_txt(v_prep -> 'erros') using errcode = '22023', hint = (v_prep -> 'erros')::text;
  end if;
  d := v_prep -> 'dados';
  select coalesce(array_agg(k order by k), '{}') into v_campos from jsonb_object_keys(d) k where d -> k is distinct from a -> k;
  if cardinality(v_campos) = 0 then
    return public.questao_painel(p_id) || jsonb_build_object('criada', false, 'campos', '[]'::jsonb, 'saiu_do_ar', false);
  end if;
  v_cont := v_campos && array['tipo', 'ctx', 'enun', 'alts', 'gab', 'img'];

  v_uso := public.questao_uso(p_id);
  if (v_uso ->> 'tentativas')::int + (v_uso ->> 'respostas')::int + (v_uso ->> 'simulados')::int > 0 then
    if 'tipo' = any (v_campos) then
      raise exception 'Esta questão já foi respondida ou está em simulados: o tipo não pode mudar. Crie outra questão e marque esta como desatualizada.' using errcode = '22023';
    end if;
    if exists (select 1 from jsonb_object_keys(coalesce(nullif(a -> 'alts', 'null'::jsonb), '{}'::jsonb)) k where not coalesce(d -> 'alts' ? k, false)) then
      raise exception 'Esta questão já foi respondida ou está em simulados: dá para corrigir o texto das alternativas, mas não retirar uma letra.' using errcode = '22023';
    end if;
  end if;
  v_res := (v_uso ->> 'respostas')::int + (v_uso ->> 'simulados_em_andamento')::int;
  if 'gab' = any (v_campos) and v_res > 0 and not coalesce(p_ciente, false) then
    raise exception 'ciente: % pessoa(s) já responderam esta questão e % simulado(s) em andamento a usam. Os resultados antigos não serão recalculados. Confirme para mudar o gabarito.',
      v_uso ->> 'respostas', v_uso ->> 'simulados_em_andamento' using errcode = 'P0001', hint = v_uso::text;
  end if;

  v_sit := case when v_cont and q.situacao in ('ativa', 'anulada', 'desatualizada') then 'em_revisao' else q.situacao end;
  update public.questoes set
    area = d ->> 'area', materia = d ->> 'materia', banca = d ->> 'banca', orgao = d ->> 'orgao', ano = (d ->> 'ano')::int,
    cargo = d ->> 'cargo', prova = d ->> 'prova', num = d ->> 'num', tipo = d ->> 'tipo', ctx = d ->> 'ctx', enun = d ->> 'enun',
    alts = nullif(d -> 'alts', 'null'::jsonb), gab = d ->> 'gab', img = array(select jsonb_array_elements_text(d -> 'img')),
    fonte = d ->> 'fonte', obs = d ->> 'obs', origem = d ->> 'origem', licenca = d ->> 'licenca', situacao = v_sit
   where id = p_id;
  insert into public.questoes_edicao as e (questao_id, editada_por, editada_em) values (p_id, auth.uid(), now())
  on conflict (questao_id) do update set editada_por = excluded.editada_por, editada_em = excluded.editada_em;
  -- os valores antigos vão para a auditoria (textos longos, só o começo)
  perform public.registrar_auditoria('questao_editada', 'questao:' || p_id, jsonb_build_object(
    'campos', to_jsonb(v_campos),
    'antes',  (select jsonb_object_agg(k, case when octet_length((a -> k)::text) > 2000 then to_jsonb(left(a ->> k, 2000) || '…') else a -> k end) from unnest(v_campos) k),
    'depois', (select jsonb_object_agg(k, case when octet_length((d -> k)::text) > 2000 then to_jsonb(left(d ->> k, 2000) || '…') else d -> k end) from unnest(v_campos) k),
    'respostas', v_uso -> 'respostas')
    || case when v_sit <> q.situacao then jsonb_build_object('situacao_anterior', q.situacao, 'situacao', v_sit) else '{}'::jsonb end, auth.uid());
  return public.questao_painel(p_id) || jsonb_build_object('criada', false, 'campos', to_jsonb(v_campos), 'saiu_do_ar', v_sit <> q.situacao);
end $$;
revoke all on function public.admin_salvar_questao(text, jsonb, text, boolean) from public, anon;
grant execute on function public.admin_salvar_questao(text, jsonb, text, boolean) to authenticated;

-- Muda a situação (ver as transições no cabeçalho). Devolver ao rascunho exige nota.
create or replace function public.admin_situacao_questao(p_id text, p_situacao text, p_versao text, p_nota text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  q      public.questoes%rowtype;
  v_nota text := nullif(btrim(coalesce(p_nota, '')), '');
  v_err  jsonb;
begin
  perform public.admin_exigir(array['admin','editor']);
  if char_length(v_nota) > 1000 then raise exception 'A nota pode ter no máximo 1.000 caracteres.' using errcode = '22001'; end if;
  q := public.questao_travar(p_id, p_versao);
  if p_situacao is null or not p_situacao = any (public.questao_transicoes(q.situacao)) then
    raise exception 'Não dá para passar de "%" para "%". Uma questão só é publicada depois da revisão.', q.situacao, coalesce(p_situacao, '') using errcode = '22023';
  end if;
  if p_situacao = 'rascunho' and v_nota is null then
    raise exception 'Para devolver, escreva uma nota dizendo o que precisa ser corrigido.' using errcode = '22023';
  end if;
  if p_situacao = 'ativa' or (q.situacao = 'em_revisao' and p_situacao <> 'rascunho') then
    v_err := public.questao_preparar(public.questao_dados(q)) -> 'erros';
    if jsonb_array_length(v_err) > 0 then
      raise exception 'A questão ainda tem pendências: %', public.questao_erros_txt(v_err) using errcode = '22023', hint = v_err::text;
    end if;
  end if;
  update public.questoes set situacao = p_situacao where id = p_id;
  insert into public.questoes_edicao as e (questao_id, nota, revisada_por, revisada_em)
  values (p_id, v_nota, case when q.situacao = 'em_revisao' then auth.uid() end, case when q.situacao = 'em_revisao' then now() end)
  on conflict (questao_id) do update set nota = excluded.nota,
    revisada_por = coalesce(excluded.revisada_por, e.revisada_por), revisada_em = coalesce(excluded.revisada_em, e.revisada_em);
  perform public.registrar_auditoria('questao_situacao', 'questao:' || p_id, jsonb_strip_nulls(jsonb_build_object(
    'situacao_anterior', q.situacao, 'situacao', p_situacao, 'nota', v_nota,
    'respostas', (select count(*) from public.respostas r where r.questao_id = p_id))), auth.uid());
  return public.questao_painel(p_id);
end $$;
revoke all on function public.admin_situacao_questao(text, text, text, text) from public, anon;
grant execute on function public.admin_situacao_questao(text, text, text, text) to authenticated;

create or replace function public.admin_excluir_questao(p_id text, p_versao text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare q public.questoes%rowtype;
begin
  perform public.admin_exigir(array['admin','editor']);
  q := public.questao_travar(p_id, p_versao);   -- com a linha travada ninguém passa a usá-la agora
  if q.situacao <> 'rascunho' then
    raise exception 'Só rascunho pode ser excluído. Para tirar do ar, marque como anulada, desatualizada ou em revisão.' using errcode = '22023';
  end if;
  if public.questao_usada(p_id) then
    raise exception 'Esta questão já foi usada por alunos (respostas, favoritos, cadernos, simulados, anotações ou denúncias) e não pode ser excluída. Deixe-a em rascunho: ela não aparece para ninguém.' using errcode = '22023';
  end if;
  delete from public.questoes where id = p_id;
  insert into public.questoes_edicao as e (questao_id, excluida_em) values (p_id, now())
  on conflict (questao_id) do update set excluida_em = excluded.excluida_em;
  perform public.registrar_auditoria('questao_excluida', 'questao:' || p_id,
    jsonb_build_object('materia', q.materia, 'tipo', q.tipo, 'gab', q.gab, 'enun', left(q.enun, 2000)), auth.uid());
  return jsonb_build_object('id', p_id, 'excluida', true);
end $$;
revoke all on function public.admin_excluir_questao(text, text) from public, anon;
grant execute on function public.admin_excluir_questao(text, text) to authenticated;

-- Importação em lote (até 200 questões e 3 MB). p_simular = true só confere;
-- false grava TUDO como rascunho ou nada. Possíveis repetidas (mesmo enunciado
-- no banco ou no próprio lote) só são gravadas com p_repetidas = true.
create or replace function public.admin_importar_questoes(p_itens jsonb, p_simular boolean default true, p_repetidas boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_n      int;
  v_linhas jsonb;
  v_ruins  int;
  v_rep    int;
  v_ordem  int;
  v_ids    text[] := '{}';
  v_l      jsonb;
begin
  perform public.admin_exigir(array['admin','editor']);
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'Envie uma lista de questões.' using errcode = '22023';
  end if;
  v_n := jsonb_array_length(p_itens);
  if v_n > 200 then raise exception 'Envie no máximo 200 questões por vez.' using errcode = '22023'; end if;
  if octet_length(p_itens::text) > 3000000 then raise exception 'O lote passa de 3 MB. Divida em partes menores.' using errcode = '22023'; end if;
  if not coalesce(p_simular, true) then perform public.taxo_travar(); end if;   -- dois envios iguais não gravam repetidas

  with itens as materialized (
    select t.n, public.questao_preparar(case when jsonb_typeof(t.e) = 'object'
             then '{"origem":"oficial_publica","licenca":"a_validar"}'::jsonb || t.e else t.e end) as prep
      from jsonb_array_elements(p_itens) with ordinality t(e, n)
  ), chaves as materialized (
    select i.n, i.prep, public.taxo_slug(i.prep #>> '{dados,enun}') as chave from itens i
  ), banco as materialized (
    select q.id, public.taxo_slug(q.enun) as chave from public.questoes q where q.dono is null
  )
  select jsonb_agg(jsonb_build_object('linha', c.n, 'erros', c.prep -> 'erros', 'avisos', c.prep -> 'avisos', 'dados', c.prep -> 'dados',
           'iguais', case when c.chave = '' then '[]'::jsonb else coalesce((select jsonb_agg(b.id order by b.id) from banco b where b.chave = c.chave), '[]'::jsonb) end,
           'iguais_linhas', case when c.chave = '' then '[]'::jsonb else coalesce((select jsonb_agg(o.n order by o.n) from chaves o where o.chave = c.chave and o.n < c.n), '[]'::jsonb) end)
           order by c.n)
    into v_linhas from chaves c;
  select count(*) filter (where jsonb_array_length(l -> 'erros') > 0),
         count(*) filter (where jsonb_array_length(l -> 'iguais') + jsonb_array_length(l -> 'iguais_linhas') > 0)
    into v_ruins, v_rep from jsonb_array_elements(v_linhas) l;

  if not coalesce(p_simular, true) then
    if v_ruins > 0 then
      raise exception '% questão(ões) com erro. Nada foi gravado.', v_ruins using errcode = '22023';
    end if;
    if v_rep > 0 and not coalesce(p_repetidas, false) then
      raise exception 'repetidas: % questão(ões) têm o mesmo enunciado de outra. Nada foi gravado.', v_rep using errcode = 'P0001';
    end if;
    select coalesce(max(x.ordem), 0) into v_ordem from public.questoes x where x.dono is null;
    for v_l in select l.value from jsonb_array_elements(v_linhas) with ordinality l order by l.ordinality loop
      v_ordem := v_ordem + 1;
      v_ids := v_ids || public.questao_inserir(v_l -> 'dados', v_ordem);
    end loop;
    perform public.registrar_auditoria('questoes_importadas', 'questoes:lote',
      jsonb_build_object('quantidade', v_n, 'repetidas', v_rep, 'questoes', to_jsonb(v_ids)), auth.uid());
  end if;
  return jsonb_build_object('total', v_n, 'com_erro', v_ruins, 'repetidas', v_rep, 'gravadas', cardinality(v_ids), 'ids', to_jsonb(v_ids),
    'linhas', (select jsonb_agg(l.value - 'dados' order by l.ordinality) from jsonb_array_elements(v_linhas) with ordinality l));
end $$;
revoke all on function public.admin_importar_questoes(jsonb, boolean, boolean) from public, anon;
grant execute on function public.admin_importar_questoes(jsonb, boolean, boolean) to authenticated;

-- ---------------------------------------------------------------------
-- 4) O aluno e as oficiais fora do ar
-- ---------------------------------------------------------------------
-- Vale para anotações, favoritos, denúncias, respostas e os assuntos da questão:
-- própria, oficial publicada, ou oficial fora do ar que a pessoa já respondeu.
create or replace function public.questao_visivel(p_questao text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.questoes q
                  where q.id = p_questao
                    and (q.dono = auth.uid()
                         or (q.dono is null
                             and (q.situacao not in ('rascunho', 'em_revisao')
                                  or exists (select 1 from public.respostas r  where r.user_id = auth.uid() and r.questao_id = q.id)
                                  or exists (select 1 from public.tentativas t where t.user_id = auth.uid() and t.questao_id = q.id)))))
$$;
revoke all on function public.questao_visivel(text) from public, anon;
grant execute on function public.questao_visivel(text) to authenticated;

drop policy if exists "meus favoritos" on public.favoritos;
create policy "meus favoritos" on public.favoritos for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()) and public.questao_visivel(questao_id));

-- responder: corpo da 0009; muda só quem pode responder.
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
   where id = p_questao_id and public.questao_visivel(id);   -- 0019: oficial fora do ar só para quem já respondeu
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

-- sincronizar_respostas_v2: corpo da 0009. Oficial fora do ar que a pessoa nunca
-- respondeu é ignorada, como já acontece com id inexistente. (sincronizar_respostas
-- chama esta.)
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
      join public.questoes q on q.id = x.questao_id and q.dono is null and public.questao_visivel(q.id)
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
  join public.questoes q on q.id = x.questao_id and public.questao_visivel(q.id)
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

-- denunciar: corpo da 0005, com a mesma regra.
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
  if not public.questao_visivel(p_questao) then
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

-- ---------------------------------------------------------------------
-- 5) admin_moderar_denuncia: corpo da 0008, sem publicar por fora da revisão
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
  v_err   jsonb;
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
      -- 0019: a denúncia não serve de atalho para publicar sem revisão
      if v_q.situacao = 'rascunho' then
        raise exception 'Esta questão está em rascunho. Mude a situação dela na aba Questões.' using errcode = '22023';
      end if;
      if v_q.situacao = 'em_revisao' then
        perform public.admin_exigir(array['admin','editor']);
        select public.questao_preparar(public.questao_dados(q)) -> 'erros' into v_err from public.questoes q where q.id = v_q.id;
        if jsonb_array_length(v_err) > 0 then
          raise exception 'A questão ainda tem pendências: %', public.questao_erros_txt(v_err) using errcode = '22023';
        end if;
        insert into public.questoes_edicao as e (questao_id, revisada_por, revisada_em) values (v_q.id, v_uid, now())
        on conflict (questao_id) do update set revisada_por = excluded.revisada_por, revisada_em = excluded.revisada_em;
      end if;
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
-- 6) carregar_oficiais: corpo da 0002; pula as questões do painel e devolve
-- também "puladas" (quantas deste envio foram puladas)
-- ---------------------------------------------------------------------
create or replace function public.carregar_oficiais(p_questoes jsonb default '[]', p_imagens jsonb default '[]')
returns json language plpgsql security definer set search_path = '' as $$
declare v_pul int;
begin
  if not public.tem_papel('admin') then
    raise exception 'Só administradores podem carregar as questões oficiais.' using errcode = '42501';
  end if;
  if exists (select 1 from jsonb_to_recordset(p_questoes) as x(id text)
              join public.questoes q on q.id = x.id where q.dono is not null) then
    raise exception 'Há questões de usuários usando IDs desta carga. Nada foi gravado.' using errcode = '23505';
  end if;
  -- 0019: o que foi editado ou excluído no painel não é sobrescrito
  perform public.taxo_travar();   -- espera uma edição do painel que esteja em andamento
  select count(distinct x.id) into v_pul from jsonb_to_recordset(p_questoes) as x(id text)
    join public.questoes_edicao e on e.questao_id = x.id and (e.editada_em is not null or e.excluida_em is not null);
  insert into public.questoes (id, src, area, banca, orgao, ano, cargo, prova, num, materia, tipo, ctx, enun, alts, gab, img, fonte, ordem, origem, licenca)
  select id, 'oficial', area, banca, orgao, ano, cargo, prova, num, materia, tipo, ctx, enun, alts, gab, coalesce(img, '{}'), fonte, ordem,
         'oficial_publica', 'a_validar'
  from jsonb_populate_recordset(null::public.questoes, p_questoes) n
  where not exists (select 1 from public.questoes_edicao e where e.questao_id = n.id and (e.editada_em is not null or e.excluida_em is not null))
  on conflict (id) do update set
    area = excluded.area, banca = excluded.banca, orgao = excluded.orgao, ano = excluded.ano, cargo = excluded.cargo,
    prova = excluded.prova, num = excluded.num, materia = excluded.materia, tipo = excluded.tipo, ctx = excluded.ctx,
    enun = excluded.enun, alts = excluded.alts, gab = excluded.gab, img = excluded.img, fonte = excluded.fonte, ordem = excluded.ordem;
  insert into public.imagens (id, dados)
  select id, dados from jsonb_populate_recordset(null::public.imagens, p_imagens)
  on conflict (id) do update set dados = excluded.dados;
  return json_build_object('questoes', (select count(*) from public.questoes where src = 'oficial'),
                           'imagens',  (select count(*) from public.imagens),
                           'puladas',  v_pul);
end $$;
revoke all on function public.carregar_oficiais(jsonb, jsonb) from public, anon;
grant execute on function public.carregar_oficiais(jsonb, jsonb) to authenticated;
