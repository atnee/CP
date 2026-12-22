-- Migração 0019 (cadastro e revisão de questões oficiais): permissões, validação,
-- criação em rascunho, fluxo de situação, edição concorrente, edição de questão
-- publicada, gabarito com respostas, exclusão, importação em lote, acesso do aluno
-- a oficiais fora do ar, simulado em andamento, denúncia e carga das oficiais.
-- Rodar a partir da raiz do repositório para conferir também as questões reais.
-- Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000019a1','aq1@x'), ('00000000-0000-0000-0000-0000000019a2','aq2@x'),
  ('00000000-0000-0000-0000-0000000019a7','aqmod@x'), ('00000000-0000-0000-0000-0000000019a8','aqed@x'),
  ('00000000-0000-0000-0000-0000000019a9','aqadm@x') on conflict do nothing;
insert into public.perfis (user_id) select id from auth.users where email like 'aq%@x' on conflict do nothing;
update public.perfis set papel = 'admin'     where user_id = '00000000-0000-0000-0000-0000000019a9';
update public.perfis set papel = 'editor'    where user_id = '00000000-0000-0000-0000-0000000019a8';
update public.perfis set papel = 'moderador' where user_id = '00000000-0000-0000-0000-0000000019a7';
insert into public.imagens (id, dados) values ('aq-fig', 'data:image/png;base64,AAAA');
create temporary table v (k text primary key, t text, j jsonb);
grant all on v to authenticated;
-- leitura direta para as asserções (o select em questoes é fechado pela RLS)
create function pg_temp.sit(p text) returns text language sql security definer as $$ select situacao from public.questoes where id = p $$;
create function pg_temp.lin(p text) returns jsonb language sql security definer as $$ select to_jsonb(q) from public.questoes q where id = p $$;
create function pg_temp.pai(p text) returns void language sql as $$ select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000019' || p, true) $$;
create function pg_temp.base(p jsonb default '{}') returns jsonb language sql as $$
  select '{"area":"AqÁrea","materia":"Aq Matéria","banca":"Aq Banca","ano":2024,"tipo":"ME","enun":"Enunciado base","alts":{"A":"um","B":"dois","C":"três"},"gab":"B"}'::jsonb || p $$;
-- espera um erro com o código e o trecho informados
create function pg_temp.falha(p_sql text, p_cod text, p_trecho text default '') returns void language plpgsql as $$
begin
  begin execute p_sql;
  exception when others then
    if sqlstate <> p_cod or position(p_trecho in sqlerrm) = 0 then raise exception 'FALHA: esperava % "%", veio % "%" em %', p_cod, p_trecho, sqlstate, sqlerrm, p_sql; end if;
    return;
  end;
  raise exception 'FALHA: deveria ter recusado: %', p_sql;
end $$;

-- ------------------------------------------------------------ 1) permissões
do $$ declare f text; begin
  foreach f in array array['admin_questoes(jsonb,text,int)', 'admin_questao(text)', 'admin_salvar_questao(text,jsonb,text,boolean)',
      'admin_situacao_questao(text,text,text,text)', 'admin_excluir_questao(text,text)', 'admin_importar_questoes(jsonb,boolean,boolean)'] loop
    if has_function_privilege('anon', 'public.' || f, 'execute') then raise exception 'FALHA: anon executa %', f; end if;
    if not has_function_privilege('authenticated', 'public.' || f, 'execute') then raise exception 'FALHA: sem grant %', f; end if;
  end loop;
  foreach f in array array['questao_painel(text)', 'questao_preparar(jsonb)', 'questao_travar(text,text)', 'questao_inserir(jsonb,int)', 'questao_uso(text)', 'questao_usada(text)', 'questao_iguais(text,text)'] loop
    if has_function_privilege('authenticated', 'public.' || f, 'execute') then raise exception 'FALHA: auxiliar exposta %', f; end if;
  end loop;
end $$;
set local role authenticated;
do $$ declare p text; c text; begin
  foreach p in array array['a1', 'a7'] loop
    perform pg_temp.pai(p);
    foreach c in array array['select public.admin_questoes()', $q$select public.admin_questao('x')$q$, $q$select public.admin_salvar_questao(null, '{}')$q$,
      $q$select public.admin_situacao_questao('x', 'ativa', 'v')$q$, $q$select public.admin_excluir_questao('x', 'v')$q$, $q$select public.admin_importar_questoes('[{}]')$q$] loop
      perform pg_temp.falha(c, '42501');
    end loop;
    perform pg_temp.falha('select * from public.questoes_edicao', '42501');
  end loop;
  raise notice 'ok  permissões: estudante e moderador recusados em todas; auxiliares e tabela de edição fechadas';
end $$;

-- ------------------------------------------------------------ 2) validação e criação
select pg_temp.pai('a8');
do $$ declare c record; j jsonb; id1 text; begin
  for c in select * from (values
    ('{"area":""}'::jsonb, 'Área: obrigatório'), ('{"materia":null}', 'Matéria: obrigatório'), ('{"enun":"  \n "}', 'Enunciado: obrigatório'),
    ('{"tipo":"XX"}', 'Tipo: use ME'), ('{"tipo":null}', 'Tipo: obrigatório'), ('{"gab":"D"}', 'não está entre as alternativas'), ('{"gab":""}', 'Gabarito: obrigatório'),
    ('{"alts":{"A":"x"}}', 'de 2 a 5'), ('{"alts":{"A":"x","B":"y","D":"z"}}', 'sem pular letra'), ('{"alts":{"B":"x","C":"y"}}', 'de 2 a 5'),
    ('{"alts":{"A":"x","B":" "}}', 'sem texto'), ('{"alts":{"A":"x","F":"y"}}', 'letras A a E'), ('{"alts":{"A":"x","a":"y","B":"z"}}', 'letra repetida'),
    ('{"alts":["x","y"]}', 'letras A a E'), ('{"alts":{"A":{"x":1},"B":"y"}}', 'letras A a E'), ('{"alts":null}', 'de 2 a 5'),
    ('{"tipo":"CE","gab":"C"}', 'não tem alternativas'), ('{"tipo":"CE","gab":"A","alts":null}', 'C (certo)'),
    ('{"ano":"24"}', 'Ano: use 4'), ('{"ano":1800}', 'Ano: use 4'), ('{"ano":2999}', 'Ano: use 4'), ('{"ano":null}', 'Ano: obrigatório'), ('{"banca":""}', 'Banca: obrigatória'),
    ('{"origem":"usuario"}', 'Origem inválida'), ('{"licenca":"qualquer"}', 'Licença inválida'), ('{"img":["nao-existe"]}', 'não existe no banco'), ('{"img":"aq-fig"}', 'lista com até 10'),
    ('{"num":["1"]}', 'deve ser um texto'), ('{"situacao":"ativa"}', 'Campo desconhecido'), ('{"id":"u-x"}', 'Campo desconhecido'),
    (jsonb_build_object('enun', repeat('x', 20001)), 'no máximo 20000'), (jsonb_build_object('alts', jsonb_build_object('A', repeat('x', 5001), 'B', 'y')), 'no máximo 5000')
  ) t(p, m) loop
    perform pg_temp.falha(format('select public.admin_salvar_questao(null, pg_temp.base(%L::jsonb))', c.p), '22023', c.m);
  end loop;
  perform pg_temp.falha($q$select public.admin_salvar_questao(null, '[]')$q$, '22023');
  perform pg_temp.falha($q$select public.admin_salvar_questao(null, null)$q$, '22023');

  j := public.admin_salvar_questao(null, pg_temp.base('{"enun":"  Linha 1\r\nLinha 2 ","materia":" aq   matéria ","alts":{"a":" um ","B":"dois","C":"três"},"gab":"b","num":7,"ctx":""}'));
  id1 := j ->> 'id'; insert into v values ('q1', id1);
  if id1 !~ '^q-[0-9a-f]{20}$' or j ->> 'situacao' <> 'rascunho' or not (j ->> 'criada')::boolean or j #>> '{dados,enun}' <> E'Linha 1\nLinha 2'
     or j #>> '{dados,alts,A}' <> 'um' or j #>> '{dados,gab}' <> 'B' or j #>> '{dados,num}' <> '7' or j #> '{dados,ctx}' <> 'null'
     or j -> 'transicoes' <> '["em_revisao"]' or not (j ->> 'pode_excluir')::boolean or not (j #>> '{edicao,no_painel}')::boolean then raise exception 'FALHA: criação %', j; end if;
  if j ->> 'disciplina_id' is null or j #>> '{dados,materia}' <> 'aq matéria' then raise exception 'FALHA: taxonomia na criação %', j; end if;
  if (pg_temp.lin(id1) ->> 'dono') is not null or (pg_temp.lin(id1) ->> 'src') <> 'oficial' then raise exception 'FALHA: oficial'; end if;
  -- editor não vê e-mail; admin vê
  if j #> '{edicao,criada_por}' <> 'null' then raise exception 'FALHA: editor viu e-mail'; end if;
  perform pg_temp.pai('a9');
  if public.admin_questao(id1) #>> '{edicao,criada_por}' <> 'aqed@x' then raise exception 'FALHA: quem criou'; end if;
  perform pg_temp.pai('a8');
  -- alternativas só na figura; CE; autoral sem banca nem ano
  j := public.admin_salvar_questao(null, pg_temp.base('{"enun":"Na figura","alts":{"A":"","B":"","C":""},"img":["aq-fig","aq-fig"]}'));
  if j #> '{dados,img}' <> '["aq-fig"]' then raise exception 'FALHA: figuras %', j; end if;
  perform pg_temp.falha($q$select public.admin_salvar_questao(null, pg_temp.base('{"alts":{"A":"","B":"tem"},"img":["aq-fig"]}'))$q$, '22023', 'sem texto');
  j := public.admin_salvar_questao(null, pg_temp.base('{"enun":"Item CE","tipo":"CE","alts":{},"gab":"E","origem":"autoral","licenca":"propria","banca":"","ano":""}'));
  if j #> '{dados,alts}' <> 'null' or (pg_temp.lin(j ->> 'id') -> 'alts') <> 'null' then raise exception 'FALHA: CE sem alternativas %', j; end if;
  perform pg_temp.falha($q$select public.admin_questao('nao-existe')$q$, 'P0002');
  raise notice 'ok  salvar: % recusas de validação, id do servidor, rascunho, textos limpos, figura e CE', 32;
end $$;

-- ------------------------------------------------------------ 3) fluxo, versão e exclusão
do $$ declare q text := (select t from v where k = 'q1'); j jsonb; v1 text; v2 text; n int; begin
  j := public.admin_questao(q); v1 := j ->> 'versao';
  perform pg_temp.falha(format('select public.admin_situacao_questao(%L, %L, %L)', q, 'ativa', v1), '22023', 'depois da revisão');
  perform pg_temp.falha(format('select public.admin_situacao_questao(%L, null, %L)', q, v1), '22023');
  perform pg_temp.falha(format('select public.admin_situacao_questao(%L, %L, null)', q, 'em_revisao'), 'P0001', 'conflito:');
  j := public.admin_salvar_questao(q, '{"cargo":"Analista"}', v1); v2 := j ->> 'versao';
  if v2 = v1 or j -> 'campos' <> '["cargo"]' or (j ->> 'saiu_do_ar')::boolean then raise exception 'FALHA: edição parcial %', j; end if;
  perform pg_temp.falha(format('select public.admin_salvar_questao(%L, %L, %L)', q, '{"cargo":"Outro"}', v1), 'P0001', 'conflito:');
  perform pg_temp.falha(format('select public.admin_salvar_questao(%L, %L)', q, '{"cargo":"Outro"}'), 'P0001', 'conflito:');
  n := jsonb_array_length(public.admin_questao(q) -> 'historico');
  j := public.admin_salvar_questao(q, '{"cargo":"Analista"}', v2);   -- nada mudou: nada gravado
  if j ->> 'versao' <> v2 or j -> 'campos' <> '[]' or jsonb_array_length(j -> 'historico') <> n then raise exception 'FALHA: gravação sem mudança %', j; end if;
  j := public.admin_situacao_questao(q, 'em_revisao', v2);
  perform pg_temp.falha(format('select public.admin_situacao_questao(%L, %L, %L, %L)', q, 'rascunho', j ->> 'versao', '  '), '22023', 'nota');
  perform pg_temp.falha(format('select public.admin_situacao_questao(%L, %L, %L, %L)', q, 'rascunho', j ->> 'versao', repeat('x', 1001)), '22001');
  perform pg_temp.falha(format('select public.admin_excluir_questao(%L, %L)', q, j ->> 'versao'), '22023', 'Só rascunho');
  j := public.admin_situacao_questao(q, 'rascunho', j ->> 'versao', 'Falta a fonte');
  if j ->> 'situacao' <> 'rascunho' or j #>> '{edicao,nota}' <> 'Falta a fonte' or j #>> '{historico,0,nota}' <> 'Falta a fonte' then raise exception 'FALHA: devolver %', j; end if;
  j := public.admin_situacao_questao(q, 'em_revisao', j ->> 'versao');
  j := public.admin_situacao_questao(q, 'ativa', j ->> 'versao');
  if j ->> 'situacao' <> 'ativa' or j #>> '{edicao,revisada_em}' is null or (j ->> 'pode_excluir')::boolean then raise exception 'FALHA: publicar %', j; end if;
  -- excluir rascunho nunca usado
  j := public.admin_salvar_questao(null, pg_temp.base('{"enun":"Para excluir"}'));
  perform pg_temp.falha(format('select public.admin_excluir_questao(%L, %L)', j ->> 'id', 'velha'), 'P0001', 'conflito:');
  insert into v values ('exc', j ->> 'id');
  j := public.admin_excluir_questao(j ->> 'id', j ->> 'versao');
  if pg_temp.sit(j ->> 'id') is not null then raise exception 'FALHA: não excluiu'; end if;
  raise notice 'ok  fluxo: só publica depois da revisão, devolver exige nota, versão antiga recusada, exclusão só de rascunho';
end $$;

-- pendência impede publicar, mas não impede tirar do ar
reset role;
insert into public.questoes (id, src, area, materia, banca, ano, tipo, enun, alts, gab, origem, licenca, ordem) values
  ('aq-ruim', 'oficial', 'AqÁrea', 'Aq Matéria', 'Aq Banca', 2024, 'ME', 'Pulou a C', '{"A":"a","B":"b","D":"d"}', 'B', 'oficial_publica', 'a_validar', 990001),
  ('aq-a',    'oficial', 'AqÁrea', 'Aq Matéria', 'Aq Banca', 2024, 'ME', 'Questão respondida', '{"A":"a","B":"b","C":"c","D":"d"}', 'A', 'oficial_publica', 'a_validar', 990002),
  ('aq-b',    'oficial', 'AqÁrea', 'Aq Matéria', 'Aq Banca', 2023, 'CE', 'Item do simulado', null, 'C', 'oficial_publica', 'a_validar', 990003),
  ('aq-c',    'oficial', 'AqÁrea', 'Aq Sim',     'Aq Banca', 2023, 'CE', 'Sim 1', null, 'C', 'oficial_publica', 'a_validar', 990004),
  ('aq-d',    'oficial', 'AqÁrea', 'Aq Sim',     'Aq Banca', 2023, 'CE', 'Sim 2', null, 'C', 'oficial_publica', 'a_validar', 990005),
  ('aq-e',    'oficial', 'AqÁrea', 'Aq Sim',     'Aq Banca', 2023, 'CE', 'Sim 3', null, 'C', 'oficial_publica', 'a_validar', 990006),
  ('aq-f',    'oficial', 'AqÁrea', 'Aq Sim',     'Aq Banca', 2023, 'CE', 'Sim 4', null, 'C', 'oficial_publica', 'a_validar', 990007),
  ('aq-g',    'oficial', 'AqÁrea', 'Aq Sim',     'Aq Banca', 2023, 'CE', 'Sim 5', null, 'C', 'oficial_publica', 'a_validar', 990008);
set local role authenticated;
do $$ declare j jsonb; begin
  j := public.admin_questao('aq-ruim');
  if jsonb_array_length(j -> 'pendencias') <> 1 then raise exception 'FALHA: pendência %', j; end if;
  j := public.admin_situacao_questao('aq-ruim', 'em_revisao', j ->> 'versao');
  perform pg_temp.falha(format('select public.admin_situacao_questao(%L, %L, %L)', 'aq-ruim', 'ativa', j ->> 'versao'), '22023', 'pendências');
  perform pg_temp.falha(format('select public.admin_situacao_questao(%L, %L, %L)', 'aq-ruim', 'anulada', j ->> 'versao'), '22023', 'pendências');
  j := public.admin_salvar_questao('aq-ruim', '{"alts":{"A":"a","B":"b","C":"c","D":"d"}}', j ->> 'versao');
  j := public.admin_situacao_questao('aq-ruim', 'ativa', j ->> 'versao');
  raise notice 'ok  questão com pendência não é publicada; corrigida, é';
end $$;

-- ------------------------------------------------------------ 4) questão em uso
select pg_temp.pai('a1');
do $$ declare s uuid; begin
  perform public.responder('aq-a', 'A');
  insert into public.favoritos (user_id, questao_id) values ('00000000-0000-0000-0000-0000000019a1', 'aq-a');
  s := public.criar_simulado('Aq', '{"area":"AqÁrea","materia":"Aq Sim"}', 5);
  insert into v values ('sim', s::text);
  perform public.responder_simulado(s, 'aq-c', 'C'); perform public.responder_simulado(s, 'aq-d', 'C');
end $$;
select pg_temp.pai('a8');
do $$ declare j jsonb; w text; begin
  j := public.admin_questao('aq-a'); w := j ->> 'versao';
  if (j #>> '{uso,respostas}')::int <> 1 or (j #>> '{uso,favoritos}')::int <> 1 then raise exception 'FALHA: uso %', j -> 'uso'; end if;
  -- catálogo e comentário não tiram do ar
  j := public.admin_salvar_questao('aq-a', '{"prova":"Prova X","obs":"Comentário"}', w); w := j ->> 'versao';
  if j ->> 'situacao' <> 'ativa' or (j ->> 'saiu_do_ar')::boolean then raise exception 'FALHA: catálogo tirou do ar'; end if;
  perform pg_temp.falha(format('select public.admin_salvar_questao(%L, %L, %L)', 'aq-a', '{"tipo":"CE","gab":"C","alts":null}', w), '22023', 'tipo não pode mudar');
  perform pg_temp.falha(format('select public.admin_salvar_questao(%L, %L, %L)', 'aq-a', '{"alts":{"A":"a","B":"b","C":"c"}}', w), '22023', 'não retirar uma letra');
  perform pg_temp.falha(format('select public.admin_salvar_questao(%L, %L, %L)', 'aq-a', '{"gab":"B"}', w), 'P0001', 'ciente: 1 pessoa');
  if pg_temp.lin('aq-a') ->> 'gab' <> 'A' then raise exception 'FALHA: gabarito mudou sem confirmação'; end if;
  j := public.admin_salvar_questao('aq-a', '{"gab":"B"}', w, true);
  if j ->> 'situacao' <> 'em_revisao' or not (j ->> 'saiu_do_ar')::boolean or j #>> '{historico,0,gab_antes}' <> 'A' or j #>> '{historico,0,gab_depois}' <> 'B' then raise exception 'FALHA: gabarito %', j; end if;
  -- anulada também volta para revisão quando o conteúdo muda
  j := public.admin_questao('aq-b');
  j := public.admin_situacao_questao('aq-b', 'anulada', j ->> 'versao', 'Banca anulou');
  j := public.admin_salvar_questao('aq-b', '{"enun":"Item corrigido"}', j ->> 'versao');
  if j ->> 'situacao' <> 'em_revisao' then raise exception 'FALHA: anulada editada continuou no ar'; end if;
  -- simulado em andamento: tira do ar uma respondida e uma em branco, e muda gabarito
  j := public.admin_questao('aq-c'); perform public.admin_situacao_questao('aq-c', 'em_revisao', j ->> 'versao');
  j := public.admin_questao('aq-e'); perform public.admin_situacao_questao('aq-e', 'em_revisao', j ->> 'versao');
  j := public.admin_questao('aq-d');
  perform pg_temp.falha(format('select public.admin_salvar_questao(%L, %L, %L)', 'aq-d', '{"gab":"E"}', j ->> 'versao'), 'P0001', '1 simulado(s) em andamento');
  perform public.admin_salvar_questao('aq-d', '{"gab":"E"}', j ->> 'versao', true);
  raise notice 'ok  questão em uso: tipo e letras travados, gabarito pede confirmação e volta para revisão, catálogo não sai do ar';
end $$;
reset role;
do $$ begin
  if not (select acertou from public.respostas where questao_id = 'aq-a') or not (select correta from public.tentativas where questao_id = 'aq-a') then
    raise exception 'FALHA: histórico do aluno foi reescrito'; end if;
end $$;

-- ------------------------------------------------------------ 5) o aluno e as questões fora do ar
insert into public.questoes (id, src, area, materia, tipo, enun, gab, obs, situacao) values
  ('aq-rasc', 'oficial', 'AqÁrea', 'Aq Matéria', 'CE', 'Rascunho secreto aqsegredo', 'C', 'x', 'rascunho'),
  ('aq-rev',  'oficial', 'AqÁrea', 'Aq Matéria', 'CE', 'Revisão secreta aqsegredo', 'C', 'x', 'em_revisao'),
  ('aq-anu',  'oficial', 'AqÁrea', 'Aq Matéria', 'CE', 'Anulada visível', 'C', 'x', 'anulada');
set local role authenticated;
select pg_temp.pai('a2');
do $$ declare q text; j jsonb; begin
  foreach q in array array['aq-rasc', 'aq-rev'] loop
    perform pg_temp.falha(format('select public.responder(%L, %L)', q, 'C'), 'P0002');
    perform pg_temp.falha(format('select public.denunciar(%L, %L)', q, 'anulada'), 'P0002');
    perform pg_temp.falha(format('insert into public.favoritos (user_id, questao_id) values (auth.uid(), %L)', q), '42501');
    perform pg_temp.falha(format('insert into public.anotacoes (user_id, questao_id, texto) values (auth.uid(), %L, %L)', q, 'x'), '42501');
    if exists (select 1 from public.detalhes_questao(q)) or public.questao_visivel(q) then raise exception 'FALHA: % visível', q; end if;
    j := public.sincronizar_respostas_v2(jsonb_build_array(jsonb_build_object('questao_id', q, 'marcada', 'C', 'acertos', 1, 'erros', 0)));
    if j <> '{"gravadas": 0, "pendentes": []}' or public.sincronizar_respostas(jsonb_build_array(jsonb_build_object('questao_id', q, 'marcada', 'C', 'acertos', 1))) <> 0
       or exists (select 1 from public.respostas where questao_id = q) or exists (select 1 from public.uso_questoes_dia where questao_id = q) then raise exception 'FALHA: sincronizar % %', q, j; end if;
    j := public.salvar_caderno(null, 'aq ' || q); 
    if (public.adicionar_ao_caderno((j ->> 'id')::uuid, array[q]) ->> 'adicionadas')::int <> 0 then raise exception 'FALHA: caderno aceitou %', q; end if;
  end loop;
  if exists (select 1 from public.buscar_questoes('{"texto":"aqsegredo"}')) or public.contar_questoes('{"texto":"aqsegredo"}') <> 0 then raise exception 'FALHA: busca'; end if;
  perform pg_temp.falha($q$select public.criar_simulado('x', '{"texto":"aqsegredo"}', 5)$q$, 'P0001', 'Só há 0');
  if exists (select 1 from public.questoes where dono is null) then raise exception 'FALHA: select direto'; end if;
  -- publicada (mesmo anulada) continua respondível; a própria também
  perform public.responder('aq-anu', 'C');
  insert into public.questoes (id, dono, src, area, tipo, enun, gab, situacao) values ('u-aq-1', auth.uid(), 'minha', 'x', 'CE', 'minha', 'C', 'rascunho');
  perform public.responder('u-aq-1', 'C');
  j := public.sincronizar_respostas_v2('[{"questao_id":"aq-g","marcada":"C","acertos":1,"erros":0}]');
  if j ->> 'gravadas' <> '1' then raise exception 'FALHA: sincronizar publicada'; end if;
  -- questão própria de outra pessoa continua fechada
  perform pg_temp.pai('a1');
  perform pg_temp.falha($q$select public.responder('u-aq-1', 'C')$q$, 'P0002');
  raise notice 'ok  aluno: rascunho/em revisão fechados em responder, sincronizar, denunciar, favoritos, anotações, cadernos, busca e simulados';
end $$;
-- quem já tinha respondido continua podendo (aq-a está em revisão, com gabarito novo)
do $$ declare j json; begin
  perform pg_temp.pai('a1');
  if pg_temp.sit('aq-a') <> 'em_revisao' then raise exception 'FALHA: cenário'; end if;
  j := public.responder('aq-a', 'B');
  if not (j ->> 'correta')::boolean then raise exception 'FALHA: refazer pelo gabarito novo %', j; end if;
  insert into public.anotacoes (user_id, questao_id, texto) values (auth.uid(), 'aq-a', 'nota');
  delete from public.favoritos where questao_id = 'aq-a';
  insert into public.favoritos (user_id, questao_id) values (auth.uid(), 'aq-a');
  perform public.denunciar('aq-a', 'gabarito_errado');
  perform pg_temp.pai('a2');
  perform pg_temp.falha($q$select public.responder('aq-a', 'B')$q$, 'P0002');
  raise notice 'ok  quem já respondeu continua podendo refazer, anotar, favoritar e denunciar a questão fora do ar';
end $$;
-- simulado em andamento com questões fora do ar
do $$ declare s uuid := (select t::uuid from v where k = 'sim'); j jsonb; begin
  perform pg_temp.pai('a1');
  j := public.simulado_questoes_lista(s);
  if jsonb_array_length(j -> 'questoes') <> 5 or exists (select 1 from jsonb_array_elements(j -> 'questoes') q where q -> 'gab' <> 'null') then raise exception 'FALHA: lista do simulado %', j; end if;
  perform public.responder_simulado(s, 'aq-e', 'C');
  j := public.finalizar_simulado(s);
  -- aq-c e aq-e certas; aq-d corrigida pelo gabarito novo (E)
  if j ->> 'acertos' <> '2' or j ->> 'erros' <> '1' or j ->> 'brancos' <> '2' then raise exception 'FALHA: correção do simulado %', j; end if;
  if (select count(*) from public.tentativas where origem = 'simulado' and questao_id in ('aq-c', 'aq-d', 'aq-e')) <> 3 then raise exception 'FALHA: tentativas do simulado'; end if;
  raise notice 'ok  simulado em andamento: responde e finaliza com questões fora do ar';
end $$;

-- questão usada não é excluída, nem em rascunho
select pg_temp.pai('a8');
do $$ declare j jsonb; begin
  j := public.admin_questao('aq-a');
  j := public.admin_situacao_questao('aq-a', 'rascunho', j ->> 'versao', 'rever');
  if (j ->> 'pode_excluir')::boolean then raise exception 'FALHA: pode_excluir'; end if;
  perform pg_temp.falha(format('select public.admin_excluir_questao(%L, %L)', 'aq-a', j ->> 'versao'), '22023', 'já foi usada');
end $$;

-- ------------------------------------------------------------ 6) denúncia não publica por fora
do $$ declare d1 bigint; j jsonb; begin
  select id into d1 from public.denuncias where questao_id = 'aq-a';
  perform pg_temp.falha(format('select public.admin_moderar_denuncia(%s, %L, %L, %L)', d1, 'resolvida', 'ok', 'ativa'), '22023', 'em rascunho');
  j := public.admin_questao('aq-a'); perform public.admin_situacao_questao('aq-a', 'em_revisao', j ->> 'versao');
  perform pg_temp.pai('a7');
  perform pg_temp.falha(format('select public.admin_moderar_denuncia(%s, %L, %L, %L)', d1, 'resolvida', 'ok', 'ativa'), '42501');
  perform public.admin_moderar_denuncia(d1, 'em_analise');   -- sem mexer na situação, segue igual
  perform pg_temp.pai('a8');
  perform public.admin_moderar_denuncia(d1, 'resolvida', 'ok', 'ativa');
  if pg_temp.sit('aq-a') <> 'ativa' then raise exception 'FALHA: moderação do editor'; end if;
  raise notice 'ok  denúncia: rascunho não é publicado por ela; em revisão, só admin/editor';
end $$;

-- ------------------------------------------------------------ 7) lista e filtros
do $$ declare j jsonb; k jsonb; ids text[] := '{}'; begin
  j := public.admin_questoes('{"area":"AqÁrea","situacao":"rascunho"}');
  if (j ->> 'total')::int <> jsonb_array_length(j -> 'itens') or (j #>> '{contagem,ativa}')::int < 1 or exists (select 1 from jsonb_array_elements(j -> 'itens') i where i ->> 'situacao' <> 'rascunho') then raise exception 'FALHA: lista %', j; end if;
  k := public.admin_questoes('{"area":"AqÁrea"}', null, 3);
  loop
    ids := ids || array(select i ->> 'id' from jsonb_array_elements(k -> 'itens') i);
    exit when k ->> 'proximo' is null;
    k := public.admin_questoes('{"area":"AqÁrea"}', k ->> 'proximo', 3);
  end loop;
  if cardinality(ids) <> (k ->> 'total')::int or (select count(distinct x) from unnest(ids) x) <> cardinality(ids) then raise exception 'FALHA: paginação % de %', cardinality(ids), k ->> 'total'; end if;
  if public.admin_questoes('{"texto":"aq-rev"}') #>> '{itens,0,id}' <> 'aq-rev' or (public.admin_questoes('{"id":"aq-rev"}') ->> 'total') <> '1'
     or (public.admin_questoes('{"texto":"aqsegredo"}') ->> 'total') <> '2' or (public.admin_questoes('{"area":"AqÁrea","ano":2023,"tipo":"CE"}') ->> 'total') <> '6'
     or (public.admin_questoes('{"texto":"???"}') ->> 'total') <> '0' or (public.admin_questoes('{"id":"u-aq-1"}') ->> 'total') <> '0' then raise exception 'FALHA: filtros'; end if;
  perform pg_temp.falha($q$select public.admin_questao('u-aq-1')$q$, 'P0002');
  perform pg_temp.falha($q$select public.admin_questoes('{"situacao":"x"}')$q$, '22023');
  perform pg_temp.falha($q$select public.admin_questoes('{}', 'abc')$q$, '22023');
  raise notice 'ok  lista: contagem por situação, paginação sem repetir, busca por texto e id, questão de usuário fora';
end $$;

-- ------------------------------------------------------------ 8) importação
do $$ declare l jsonb; j jsonb; begin
  l := jsonb_build_array(pg_temp.base('{"enun":"Lote um?"}'), pg_temp.base('{"enun":"LOTE  UM"}'), pg_temp.base('{"enun":"questao respondida!"}'),
                         pg_temp.base('{"enun":"Lote ruim","gab":"E"}'), '"texto"'::jsonb, pg_temp.base('{"enun":"Matéria nova","materia":"Aq Inédita"}'));
  j := public.admin_importar_questoes(l);
  if j ->> 'total' <> '6' or j ->> 'com_erro' <> '2' or j ->> 'repetidas' <> '2' or j ->> 'gravadas' <> '0'
     or j #> '{linhas,1,iguais_linhas}' <> '[1]' or j #> '{linhas,2,iguais}' <> '["aq-a"]' or j #>> '{linhas,3,erros,0,campo}' <> 'gab'
     or not (j #> '{linhas,5,avisos}')::text like '%Aq Inédita%' then raise exception 'FALHA: conferência %', j; end if;
  if exists (select 1 from public.disciplinas where nome = 'Aq Inédita') or (public.admin_questoes('{"texto":"lote"}') ->> 'total') <> '0' then raise exception 'FALHA: a conferência gravou'; end if;
  perform pg_temp.falha(format('select public.admin_importar_questoes(%L, false)', l), '22023', 'Nada foi gravado');
  l := l - 4 - 3;
  perform pg_temp.falha(format('select public.admin_importar_questoes(%L, false)', l), 'P0001', 'repetidas: 2');
  if (public.admin_questoes('{"texto":"lote"}') ->> 'total') <> '0' then raise exception 'FALHA: gravação parcial'; end if;
  j := public.admin_importar_questoes(l, false, true);
  if j ->> 'gravadas' <> '4' or (select count(*) from jsonb_array_elements_text(j -> 'ids') i where pg_temp.sit(i) <> 'rascunho') <> 0 then raise exception 'FALHA: importação %', j; end if;
  if (select array_agg((pg_temp.lin(i) ->> 'ordem')::int - o::int) from jsonb_array_elements_text(j -> 'ids') with ordinality x(i, o)) <> array_fill((pg_temp.lin(j #>> '{ids,0}') ->> 'ordem')::int - 1, array[4]) then raise exception 'FALHA: ordem do lote'; end if;
  -- repetir o mesmo envio é recusado
  perform pg_temp.falha(format('select public.admin_importar_questoes(%L, false)', jsonb_build_array(l -> 0)), 'P0001', 'repetidas');
  perform pg_temp.falha('select public.admin_importar_questoes((select jsonb_agg(pg_temp.base()) from generate_series(1, 201)))', '22023', '200');
  perform pg_temp.falha($q$select public.admin_importar_questoes('{}')$q$, '22023'); perform pg_temp.falha($q$select public.admin_importar_questoes('[]')$q$, '22023');
  perform pg_temp.falha($q$select public.admin_importar_questoes(jsonb_build_array(jsonb_build_object('enun', repeat('x', 3000001))))$q$, '22023', '3 MB');
  raise notice 'ok  importação: confere sem gravar, erro por linha, repetidas no banco e no lote, tudo ou nada';
end $$;

-- ------------------------------------------------------------ 9) carga das oficiais
select pg_temp.pai('a9');
do $$ declare r json; q text := (select t from v where k = 'q1'); x text := (select t from v where k = 'exc'); begin
  r := public.carregar_oficiais(jsonb_build_array(
    '{"id":"aq-a","area":"AqÁrea","materia":"Aq Matéria","tipo":"ME","enun":"do arquivo","alts":{"A":"a","B":"b"},"gab":"A"}'::jsonb,       -- editada no painel
    '{"id":"aq-f","area":"AqÁrea","materia":"Aq Sim","tipo":"CE","enun":"do arquivo f","gab":"C"}'::jsonb,                                   -- não editada
    '{"id":"aq-c","area":"AqÁrea","materia":"Aq Sim","tipo":"CE","enun":"do arquivo c","gab":"C"}'::jsonb,                                   -- só mudou de situação
    '{"id":"aq-nova","area":"AqÁrea","materia":"Aq Sim","tipo":"CE","enun":"nova do arquivo","gab":"C"}'::jsonb,
    jsonb_build_object('id', q, 'area', 'z', 'tipo', 'CE', 'enun', 'z', 'gab', 'C'), jsonb_build_object('id', x, 'area', 'z', 'tipo', 'CE', 'enun', 'z', 'gab', 'C')));
  if (r ->> 'puladas')::int <> 3 or r ->> 'questoes' is null or r ->> 'imagens' is null then raise exception 'FALHA: retorno %', r; end if;
  if pg_temp.lin('aq-a') ->> 'gab' <> 'B' or pg_temp.lin('aq-f') ->> 'enun' <> 'do arquivo f' or pg_temp.lin('aq-c') ->> 'enun' <> 'do arquivo c' or pg_temp.sit('aq-c') <> 'em_revisao'
     or pg_temp.sit('aq-nova') <> 'ativa' or pg_temp.sit(x) is not null then raise exception 'FALHA: carga'; end if;
  if (public.carregar_oficiais('[]', '[]') ->> 'puladas') <> '0' then raise exception 'FALHA: carga vazia'; end if;
  raise notice 'ok  carregar_oficiais: pula e conta as editadas/excluídas no painel, mantém a situação das outras';
end $$;

-- ------------------------------------------------------------ 10) auditoria e conta excluída
reset role;
do $$ declare a text; begin
  foreach a in array array['questao_criada', 'questao_editada', 'questao_situacao', 'questao_excluida', 'questoes_importadas'] loop
    if not exists (select 1 from public.logs_auditoria where acao = a and ator = '00000000-0000-0000-0000-0000000019a8') then raise exception 'FALHA: auditoria sem %', a; end if;
  end loop;
  if (select detalhes #>> '{antes,gab}' from public.logs_auditoria where acao = 'questao_editada' and alvo = 'questao:aq-a' order by id desc limit 1) <> 'A' then raise exception 'FALHA: auditoria sem o gabarito antigo'; end if;
end $$;
set local role authenticated;
select pg_temp.pai('a8');
do $$ begin perform public.excluir_minha_conta('EXCLUIR'); end $$;
reset role;
do $$ begin
  if not exists (select 1 from public.questoes_edicao where questao_id = 'aq-a' and editada_em is not null and editada_por is null) then raise exception 'FALHA: excluir a conta do editor'; end if;
  raise notice 'ok  auditoria de todas as gravações; excluir a conta do editor mantém as questões';
end $$;

-- ------------------------------------------------------------ 11) questões reais do site passam na validação
\set reais `cat dados/questoes.json 2>/dev/null || echo '{"q":[],"img":{}}'`
insert into public.imagens (id, dados) select key, 'data:,' from jsonb_object_keys(:'reais'::jsonb -> 'img') key on conflict do nothing;
create temporary table reais as
  select x ->> 'id' as id, public.questao_preparar((x - 'id' - 'src') || '{"origem":"oficial_publica","licenca":"a_validar"}') -> 'erros' as erros from jsonb_array_elements(:'reais'::jsonb -> 'q') x;
do $$ begin
  if exists (select 1 from reais where jsonb_array_length(erros) > 0 and id <> 'fgv-tjmt-2024-dir-63') then
    raise exception 'FALHA: questões reais com pendência: %', (select string_agg(id || ' ' || erros::text, '; ') from reais where jsonb_array_length(erros) > 0); end if;
  raise notice 'ok  % questões reais conferidas (só fgv-tjmt-2024-dir-63 tem pendência: falta a alternativa C)', (select count(*) from reais);
end $$;
rollback;
