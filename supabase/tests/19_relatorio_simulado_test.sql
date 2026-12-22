-- Migração 0020 (relatório de simulado): refazer com as mesmas questões (saem as
-- anuladas/excluídas, pesos acompanham matéria renomeada), limites e cota,
-- recusa de relatório em andamento/abandonado, nada de gabarito, comparação
-- questão a questão, evolução, assuntos, mudanças depois da prova, isolamento
-- entre contas e exportação. Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000019a1','rel1@x'), ('00000000-0000-0000-0000-0000000019a2','rel2@x'),
  ('00000000-0000-0000-0000-0000000019a3','rel3@x'), ('00000000-0000-0000-0000-0000000019a9','reladm@x') on conflict do nothing;
insert into public.perfis (user_id) values
  ('00000000-0000-0000-0000-0000000019a1'), ('00000000-0000-0000-0000-0000000019a2'),
  ('00000000-0000-0000-0000-0000000019a3'), ('00000000-0000-0000-0000-0000000019a9') on conflict do nothing;
update public.perfis set papel = 'admin' where user_id = '00000000-0000-0000-0000-0000000019a9';
insert into public.questoes (id, src, area, banca, materia, tipo, enun, gab, obs)
  select 'rl-c-' || g, 'oficial', 'RelTeste', 'Cebraspe', 'Rel Constitucional', 'CE', 'Item C' || g, 'C', 'segredo C' || g from generate_series(1, 6) g;
insert into public.questoes (id, src, area, banca, materia, tipo, enun, gab)
  select 'rl-p-' || g, 'oficial', 'RelTeste', 'Cebraspe', 'Rel Penal', 'CE', 'Item P' || g, 'E' from generate_series(1, 4) g;
insert into public.questoes (id, dono, src, area, banca, materia, tipo, enun, gab)
  values ('u-rl-1', '00000000-0000-0000-0000-0000000019a1', 'minha', 'RelTeste', 'Própria', 'Minhas', 'CE', 'minha', 'C');
create temporary table ids (nome text primary key, id uuid);
grant all on ids to authenticated;
create temporary table qv as select id, materia from public.questoes where area = 'RelTeste';
grant select on qv to authenticated;
-- responde pelo id da questão (a ordem é sorteada); o que não estiver no mapa fica em branco
create function pg_temp.responde(p uuid, m jsonb) returns void language plpgsql as $$
declare k text; v text; begin
  for k, v in select * from jsonb_each_text(m) loop perform public.responder_simulado(p, k, v); end loop;
end $$;
-- dentro da transação now() não anda: afasta os simulados no tempo
create function pg_temp.recua(p uuid, i interval) returns void language sql security definer as $$
  update public.simulados set iniciado_em = now() - i where id = p $$;

-- ------------------------------------------------------------ 1) refazer
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000019a1';
do $$ declare v uuid; w uuid; r jsonb; a public.simulados; b public.simulados; begin
  v := public.criar_simulado('Prova', '{"area":"RelTeste"}', 11, 'cebraspe', 60, false, '{"Rel Penal":3}');
  insert into ids values ('t1', v);
  begin perform public.refazer_simulado(v); raise exception 'FALHA: refez em andamento'; exception when object_not_in_prerequisite_state then null; end;
  begin perform public.relatorio_simulado(v); raise exception 'FALHA: relatório em andamento'; exception when object_not_in_prerequisite_state then null; end;
  -- 5 certas em C (c6 errada), P: p1 certa, p2 errada, p3 branco, p4 certa; própria em branco
  perform pg_temp.responde(v, '{"rl-c-1":"C","rl-c-2":"C","rl-c-3":"C","rl-c-4":"C","rl-c-5":"C","rl-c-6":"E","rl-p-1":"E","rl-p-2":"C","rl-p-4":"E"}');
  perform public.finalizar_simulado(v);
  perform pg_temp.recua(v, '2 days');
  r := public.relatorio_simulado(v);
  if jsonb_array_length(r->'tentativas') <> 1 or r->'comparacao' <> 'null'::jsonb or jsonb_array_length(r->'evolucao') <> 1
     or (r#>>'{resumo,percentual_bruto}')::numeric <> 0.6364 or (r#>>'{resumo,nota_liquida}')::numeric <> 5
     or (r->>'gabarito_mudou')::boolean or (r->>'questoes_removidas')::int <> 0 then raise exception 'FALHA: relatório avulso %', r; end if;
  if r::text like '%segredo%' or r::text like '%"gab"%' then raise exception 'FALHA: relatório trouxe gabarito/comentário'; end if;

  r := public.refazer_simulado(v); w := (r->>'id')::uuid;
  insert into ids values ('t2', w);
  if (r->>'quantidade')::int <> 11 or (r->>'removidas')::int <> 0 or (r->>'retomada')::boolean then raise exception 'FALHA: retorno de refazer %', r; end if;
  select * into a from public.simulados where id = v; select * into b from public.simulados where id = w;
  if (b.titulo, b.regra, b.pesos, b.duracao_min, b.filtros, b.proporcional) is distinct from (a.titulo, a.regra, a.pesos, a.duracao_min, a.filtros, a.proporcional)
     or b.grupo_id <> v or a.grupo_id is not null or b.status <> 'em_andamento' or b.prazo_em <> b.iniciado_em + interval '60 minutes' then
    raise exception 'FALHA: nova tentativa deveria copiar a configuração e ligar ao grupo'; end if;
  if exists ((select questao_id from public.simulado_questoes where simulado_id = v) except (select questao_id from public.simulado_questoes where simulado_id = w))
     or (select array_agg(ordem order by ordem) from public.simulado_questoes where simulado_id = w) <> (select array_agg(g) from generate_series(1, 11) g)
     or exists (select 1 from public.simulado_questoes where simulado_id = w and (resposta is not null or marcada_revisao)) then
    raise exception 'FALHA: deveria ter as mesmas questões, em branco, ordem 1..11'; end if;
  -- agrupadas por matéria
  if (select count(*) from (select q.materia, lag(q.materia) over (order by sq.ordem) ant from public.simulado_questoes sq join qv q on q.id = sq.questao_id where sq.simulado_id = w) x
       where materia is distinct from ant) <> 3 then raise exception 'FALHA: questões não agrupadas por matéria'; end if;
  -- clique repetido devolve a mesma
  r := public.refazer_simulado(v);
  if r->>'id' <> w::text or not (r->>'retomada')::boolean or (select count(*) from public.simulados) <> 2 then raise exception 'FALHA: clique repetido criou outra tentativa'; end if;
  raise notice 'ok  refazer: mesmas questões/regra/pesos/duração, ligado ao grupo, ordem nova por matéria; clique repetido retoma; em andamento recusado';
end $$;

-- ------------------------------------------------------------ 2) tentativa em andamento não vaza nada
do $$ declare v uuid := (select id from ids where nome = 't1'); w uuid := (select id from ids where nome = 't2'); r jsonb; x uuid; begin
  perform pg_temp.responde(w, '{"rl-c-1":"C"}');
  begin perform public.relatorio_simulado(w); raise exception 'FALHA: relatório da tentativa em andamento'; exception when object_not_in_prerequisite_state then null; end;
  begin perform public.relatorio_simulado(v, w); raise exception 'FALHA: comparou com tentativa em andamento'; exception when object_not_in_prerequisite_state then null; end;
  begin perform public.relatorio_simulado(w, v); raise exception 'FALHA: em andamento comparado com a finalizada'; exception when object_not_in_prerequisite_state then null; end;
  r := public.relatorio_simulado(v);   -- o original já finalizado continua legítimo
  if (r->>'tentativas_em_andamento')::int <> 1 or jsonb_array_length(r->'tentativas') <> 1 or r->'comparacao' <> 'null'::jsonb
     or r::text like '%' || w::text || '%' then raise exception 'FALHA: a tentativa em andamento apareceu além da contagem'; end if;
  if exists (select 1 from jsonb_array_elements(public.simulado_questoes_lista(w)->'questoes') q where q->>'gab' is not null) then raise exception 'FALHA: gabarito na tentativa em andamento'; end if;
  x := public.criar_simulado('Desisto', '{"area":"RelTeste"}', 5);
  perform public.abandonar_simulado(x);
  begin perform public.relatorio_simulado(x); raise exception 'FALHA: relatório de abandonado'; exception when object_not_in_prerequisite_state then null; end;
  begin perform public.refazer_simulado(x); raise exception 'FALHA: refez abandonado'; exception when object_not_in_prerequisite_state then null; end;
  raise notice 'ok  em andamento: relatório e comparação recusados nos dois sentidos, original continua acessível só com a contagem; abandonado recusado';
end $$;

-- ------------------------------------------------------------ 3) comparação
do $$ declare v uuid := (select id from ids where nome = 't1'); w uuid := (select id from ids where nome = 't2'); r jsonb; c jsonb; s jsonb; begin
  -- c1..c4 certas, c5 errada (piorou), c6 certa (melhorou), p1 branco (piorou), p2 errada (manteve), p3 certa (melhorou), p4 certa, própria branco
  perform pg_temp.responde(w, '{"rl-c-2":"C","rl-c-3":"C","rl-c-4":"C","rl-c-5":"E","rl-c-6":"C","rl-p-2":"C","rl-p-3":"E","rl-p-4":"E"}');
  perform public.finalizar_simulado(w);
  perform pg_temp.recua(w, '1 day');
  r := public.relatorio_simulado(w); c := r->'comparacao';
  if c->>'id_antes' <> v::text or c->>'id_depois' <> w::text or not (c->>'mesma_regra')::boolean or (c->>'comuns')::int <> 11
     or c->'contagem' <> '{"melhorou":2,"piorou":2,"manteve_certo":5,"manteve_errado":1,"branco":1}'::jsonb then raise exception 'FALHA: contagem %', c - 'questoes'; end if;
  if (select string_agg(q->>'questao_id', ',' order by q->>'questao_id') from jsonb_array_elements(c->'questoes') q where q->>'mudanca' = 'melhorou') <> 'rl-c-6,rl-p-3'
     or (select string_agg(q->>'questao_id', ',' order by q->>'questao_id') from jsonb_array_elements(c->'questoes') q where q->>'mudanca' = 'piorou') <> 'rl-c-5,rl-p-1' then raise exception 'FALHA: questões que mudaram'; end if;
  if (select (m->'antes'->>'acertos')::int * 10 + (m->'depois'->>'acertos')::int from jsonb_array_elements(c->'por_materia') m where m->>'materia' = 'Rel Penal') <> 22
     then raise exception 'FALHA: por matéria %', c->'por_materia'; end if;
  if (select array_agg((t->>'numero')::int * 10 + (t->>'atual')::boolean::int order by (t->>'numero')::int) from jsonb_array_elements(r->'tentativas') t) <> array[10, 21]
     or r->'evolucao' <> 'null'::jsonb then raise exception 'FALHA: tentativas/evolução %', r->'tentativas'; end if;
  -- aberto pelo original, a direção continua antes → depois; a ordem é a deste simulado
  s := public.relatorio_simulado(v)->'comparacao';
  if s->>'id_antes' <> v::text or s->'contagem' <> c->'contagem'
     or exists (select 1 from jsonb_array_elements(s->'questoes') q join public.simulado_questoes sq on sq.simulado_id = v and sq.questao_id = q->>'questao_id' where sq.ordem <> (q->>'ordem')::int) then
    raise exception 'FALHA: comparação vista pelo original'; end if;
  begin perform public.relatorio_simulado(v, v); raise exception 'FALHA: comparou consigo mesmo'; exception when invalid_parameter_value then null; end;
  raise notice 'ok  comparação: 2 melhoraram, 2 pioraram, 5 certas, 1 errada, 1 branco; por matéria; direção sempre do mais antigo ao mais novo';
end $$;

-- ------------------------------------------------------------ 4) avulso: evolução e grupos que não se misturam
do $$ declare x uuid; r jsonb; begin
  x := public.criar_simulado('Outro', '{"area":"RelTeste","materia":"Rel Constitucional"}', 5, 'padrao');
  insert into ids values ('av', x);
  perform public.finalizar_simulado(x);           -- tudo em branco
  r := public.relatorio_simulado(x);
  if (select array_agg(e->>'id' order by o) from jsonb_array_elements(r->'evolucao') with ordinality z(e, o)) <> array[(select id::text from ids where nome = 't1'), x::text]
     or (r#>>'{evolucao,1,percentual_bruto}')::numeric <> 0 or r#>>'{evolucao,0,regra,codigo}' <> 'cebraspe' or r#>>'{evolucao,1,regra,codigo}' <> 'padrao'
     or jsonb_array_length(r#>'{evolucao,0,ic95}') <> 2 then raise exception 'FALHA: evolução (sem as refeitas) %', r->'evolucao'; end if;
  if jsonb_array_length(public.relatorio_simulado((select id from ids where nome = 't1'))->'evolucao') <> 1 then raise exception 'FALHA: evolução deve olhar só os anteriores'; end if;
  begin perform public.relatorio_simulado(x, (select id from ids where nome = 't1')); raise exception 'FALHA: comparou provas diferentes questão a questão'; exception when invalid_parameter_value then null; end;
  raise notice 'ok  avulso: evolução só com anteriores não refeitos, regra de cada um; provas diferentes não se comparam questão a questão';
end $$;

-- ------------------------------------------------------------ 5) isolamento
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000019a2';
do $$ declare v uuid := (select id from ids where nome = 't1'); mine uuid; begin
  begin perform public.relatorio_simulado(v); raise exception 'FALHA: outra conta leu o relatório'; exception when no_data_found then null; end;
  begin perform public.refazer_simulado(v); raise exception 'FALHA: outra conta refez'; exception when no_data_found then null; end;
  mine := public.criar_simulado('Meu', '{"area":"RelTeste"}', 5); perform public.finalizar_simulado(mine);
  begin perform public.relatorio_simulado(mine, v); raise exception 'FALHA: comparou com simulado alheio'; exception when no_data_found then null; end;
  if public.exportar_meus_dados()::text like '%' || v::text || '%' then raise exception 'FALHA: exportação com simulado alheio'; end if;
  begin update public.simulados set grupo_id = v; raise exception 'FALHA: update direto de grupo_id'; exception when insufficient_privilege then null; end;
end $$;
set local role anon;
do $$ begin
  begin perform public.relatorio_simulado('00000000-0000-0000-0000-000000000001'); raise exception 'FALHA: anon no relatório'; exception when insufficient_privilege then null; end;
  begin perform public.refazer_simulado('00000000-0000-0000-0000-000000000001'); raise exception 'FALHA: anon refez'; exception when insufficient_privilege then null; end;
  raise notice 'ok  isolamento: outra conta e anon barrados, inclusive em p_comparar; grupo_id não é gravável direto';
end $$;
reset role;

-- ------------------------------------------------------------ 6) assuntos, anulada, excluída, renomeada, gabarito trocado
do $$ declare d int; p int; f int; begin
  select disciplina_id into d from public.questoes where id = 'rl-c-1';
  insert into public.assuntos (disciplina_id, nome) values (d, 'Direitos') returning id into p;
  insert into public.assuntos (disciplina_id, pai_id, nome) values (d, p, 'Remédios') returning id into f;
  insert into public.questao_assuntos (questao_id, assunto_id) values ('rl-c-1', p), ('rl-c-1', f), ('rl-c-5', f), ('rl-c-6', f);
end $$;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000019a1';
do $$ declare r jsonb; begin
  r := public.relatorio_simulado((select id from ids where nome = 't2'));
  if (select string_agg(concat_ws(':', a->>'assunto', a->>'acertos', a->>'total'), ';' order by o) from jsonb_array_elements(r->'por_assunto') with ordinality z(a, o))
     <> 'Direitos › Remédios:2:3;Direitos:1:1' or (r->>'sem_assunto')::int <> 8 then raise exception 'FALHA: por assunto % %', r->'por_assunto', r->'sem_assunto'; end if;
  raise notice 'ok  por assunto: caminho completo, questão com 2 assuntos conta nos dois, sem classificação à parte';
end $$;
reset role;
update public.questoes set situacao = 'anulada' where id = 'rl-c-2';
update public.questoes set situacao = 'desatualizada' where id = 'rl-c-3';
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000019a9';
do $$ begin
  perform public.admin_salvar_disciplina((select disciplina_id from public.questoes where id = 'rl-p-1'), 'RelTeste', 'Rel Penal Novo');
end $$;
reset role;
delete from public.questoes where id = 'rl-p-4';
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000019a1';
do $$ declare r jsonb; n jsonb; t1 uuid := (select id from ids where nome = 't1'); begin
  r := public.relatorio_simulado((select id from ids where nome = 't2'));
  if (r->>'questoes_removidas')::int <> 1 or (r->>'questoes_anuladas')::int <> 1 or (r#>>'{resumo,total}')::int <> 11
     or (r#>>'{comparacao,comuns}')::int <> 9 or (r#>>'{comparacao,anuladas}')::int <> 1 or (r->>'gabarito_mudou')::boolean
     or r#>>'{comparacao,contagem,manteve_certo}' <> '3' then raise exception 'FALHA: questão anulada/excluída depois da prova %', r - 'por_assunto'; end if;
  perform public.resultado_simulado((select id from ids where nome = 't2'));
  -- refazer a partir da 2ª tentativa: mesmo grupo, saem anulada, desatualizada e excluída; peso segue o nome novo
  n := public.refazer_simulado((select id from ids where nome = 't2'));
  insert into ids values ('t3', (n->>'id')::uuid);
  if (n->>'quantidade')::int <> 8 or (n->>'removidas')::int <> 3 or n->>'grupo_id' <> t1::text then raise exception 'FALHA: refazer com questões que saíram %', n; end if;
  if (select (pesos->>'Rel Penal Novo')::numeric from public.simulados where id = (n->>'id')::uuid) <> 3
     or (select pesos ? 'Rel Constitucional' from public.simulados where id = (n->>'id')::uuid) then raise exception 'FALHA: peso não acompanhou a matéria renomeada'; end if;
  perform public.finalizar_simulado((n->>'id')::uuid);
  if (select (m->>'peso')::numeric from jsonb_array_elements(public.resultado_simulado((n->>'id')::uuid)#>'{resultado,por_materia}') m where m->>'materia' = 'Rel Penal Novo') <> 3 then raise exception 'FALHA: peso no resultado'; end if;
  r := public.relatorio_simulado((n->>'id')::uuid, t1);
  if jsonb_array_length(r->'tentativas') <> 3 or (r#>>'{comparacao,so_antes}')::int <> 2 or (r#>>'{comparacao,so_depois}')::int <> 0
     or (r#>>'{comparacao,comuns}')::int <> 8 or r#>>'{comparacao,id_antes}' <> t1::text then raise exception 'FALHA: 3ª tentativa × 1ª %', r->'comparacao'; end if;
  -- sem p_comparar: a imediatamente anterior
  if public.relatorio_simulado((n->>'id')::uuid)#>>'{comparacao,id_antes}' <> (select id::text from ids where nome = 't2') then raise exception 'FALHA: padrão deveria ser a tentativa anterior'; end if;
  raise notice 'ok  depois da prova: anulada fora da conta, excluída contada, refazer avisa 3 que saíram, peso segue matéria renomeada, 3ª × 1ª';
end $$;
reset role;
update public.questoes set gab = 'E' where id = 'rl-c-1';
update public.regras_banca set penalidade = 0.5 where codigo = 'cebraspe';
set local role authenticated;
do $$ declare r jsonb; n jsonb; begin
  if not (public.relatorio_simulado((select id from ids where nome = 't3'))#>>'{comparacao,mesma_regra}')::boolean then raise exception 'FALHA: regra gravada é a do dia da prova'; end if;
  perform pg_temp.recua((select id from ids where nome = 't3'), '1 hour');
  n := public.refazer_simulado((select id from ids where nome = 't3'));
  perform public.responder_simulado((n->>'id')::uuid, 'rl-c-1', 'C');
  perform public.finalizar_simulado((n->>'id')::uuid);
  r := public.relatorio_simulado((n->>'id')::uuid);
  if (r#>>'{comparacao,mesma_regra}')::boolean then raise exception 'FALHA: penalidade mudou entre as tentativas'; end if;
end $$;
reset role;
update public.questoes set gab = 'C' where id = 'rl-c-1';
set local role authenticated;
do $$ declare v uuid := (select id from public.simulados where grupo_id = (select id from ids where nome = 't1') order by iniciado_em desc limit 1); j jsonb; begin
  if not (public.relatorio_simulado(v)->>'gabarito_mudou')::boolean then raise exception 'FALHA: não avisou que o gabarito mudou'; end if;
  j := public.exportar_meus_dados();
  if (select count(*) from jsonb_array_elements(j->'simulados') s where s->>'grupo_id' = (select id::text from ids where nome = 't1')) <> 3
     or (select count(*) from jsonb_array_elements(j->'simulados') s where s ? 'grupo_id' and jsonb_typeof(s->'questoes') = 'array') <> jsonb_array_length(j->'simulados') then
    raise exception 'FALHA: exportação sem grupo_id/questões'; end if;
  if not (public.meus_simulados()->0) ? 'grupo_id' then raise exception 'FALHA: histórico sem a chave grupo_id'; end if;
  raise notice 'ok  gabarito e regra alterados são avisados; exportação e histórico trazem grupo_id';
end $$;
reset role;
-- sem o primeiro simulado, as outras tentativas continuam ligadas; e simulado sem questões não quebra
delete from public.simulados where id = (select id from ids where nome = 't1');
delete from public.questoes where area = 'RelTeste';
set local role authenticated;
do $$ declare r jsonb; begin
  r := public.relatorio_simulado((select id from ids where nome = 't3'));
  if jsonb_array_length(r->'tentativas') <> 3 or (r->>'questoes_removidas')::int <> 8 or (r#>>'{comparacao,comuns}')::int <> 0 then raise exception 'FALHA: grupo sem o original %', r; end if;
  begin perform public.refazer_simulado((select id from ids where nome = 't3')); raise exception 'FALHA: refez sem questões';
  exception when raise_exception then if sqlerrm not like 'Nenhuma questão%' then raise; end if; end;
  raise notice 'ok  original apagado: grupo mantido; todas as questões excluídas: relatório abre e refazer explica';
end $$;
reset role;

-- ------------------------------------------------------------ 7) limites, cota e prazo vencido
insert into public.questoes (id, src, area, banca, materia, tipo, enun, gab)
  select 'rl-z-' || g, 'oficial', 'RelTeste2', 'Cebraspe', 'Rel Z', 'CE', 'Item Z' || g, 'C' from generate_series(1, 5) g;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000019a3';
do $$ declare v uuid; n jsonb; begin
  v := public.criar_simulado('Z', '{"area":"RelTeste2"}', 5, 'padrao', 30); perform public.finalizar_simulado(v);
  perform pg_temp.recua(v, '2 hours');
  insert into ids values ('z1', v);
  for i in 1..5 loop perform public.criar_simulado('aberto ' || i, '{"area":"RelTeste2"}', 5); end loop;
  begin perform public.refazer_simulado(v); raise exception 'FALHA: 6º em andamento';
  exception when raise_exception then if sqlerrm not like 'Você já tem 5%' then raise; end if; end;
  for v in select id from public.simulados where status = 'em_andamento' loop perform public.abandonar_simulado(v); end loop;
  n := public.refazer_simulado((select id from ids where nome = 'z1'));
  insert into ids values ('z2', (n->>'id')::uuid);
end $$;
reset role;
update public.simulados set iniciado_em = now() - interval '1 hour', prazo_em = now() - interval '30 minutes' where id = (select id from ids where nome = 'z2');
insert into public.simulados (user_id, titulo, regra, quantidade, status, iniciado_em)
  select '00000000-0000-0000-0000-0000000019a3', 'x', 'padrao', 5, 'abandonado', now() - interval '1 minute' from generate_series(1, 25);
set local role authenticated;
do $$ declare r jsonb; begin
  r := public.relatorio_simulado((select id from ids where nome = 'z1'));   -- a tentativa vencida é finalizada e entra
  if jsonb_array_length(r->'tentativas') <> 2 or r->'comparacao' = 'null'::jsonb then raise exception 'FALHA: tentativa vencida deveria ser finalizada %', r->'tentativas'; end if;
  begin perform public.refazer_simulado((select id from ids where nome = 'z1')); raise exception 'FALHA: 31º simulado na hora';
  exception when raise_exception then if sqlerrm not like 'Muitos simulados%' then raise; end if; end;
end $$;
reset role;
delete from public.simulados where titulo = 'x' and user_id = '00000000-0000-0000-0000-0000000019a3';
update public.configuracoes set valor = 'true'::jsonb where chave = 'cobranca_ativa';
set local role authenticated;
do $$ declare n0 int; begin
  select count(*) into n0 from public.simulados;
  begin perform public.refazer_simulado((select id from ids where nome = 'z1')); raise exception 'FALHA: Grátis refez além da cota do mês';
  exception when raise_exception then if sqlerrm not like 'limite_plano:%' then raise; end if; end;
  if (select count(*) from public.simulados) <> n0 then raise exception 'FALHA: criou apesar da cota'; end if;
  perform public.relatorio_simulado((select id from ids where nome = 'z1'));   -- ver o relatório não gasta cota
  raise notice 'ok  limites: 5 em andamento, 30 por hora e cota do plano também valem para refazer; prazo vencido entra como finalizado';
end $$;
reset role;
rollback;
