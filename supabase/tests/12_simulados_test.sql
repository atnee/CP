-- Migração 0014 (simulados v1): regras de banca (só admin grava), criação com
-- contagem e distribuição proporcional por matéria, nenhum gabarito antes de
-- finalizar, validação do autosave, prazo no servidor, conta da penalidade
-- Cebraspe, tentativas/respostas/revisão gravadas na finalização, cota do
-- plano (finaliza mesmo assim) e isolamento entre contas (IDOR).
-- Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000014a1','sim1@x'),   -- aluno principal
  ('00000000-0000-0000-0000-0000000014a2','sim2@x'),   -- outra conta (IDOR)
  ('00000000-0000-0000-0000-0000000014a3','sim3@x'),   -- aluno Grátis com cobrança ligada
  ('00000000-0000-0000-0000-0000000014a9','simadm@x')  -- admin
  on conflict do nothing;
insert into public.perfis (user_id) values
  ('00000000-0000-0000-0000-0000000014a1'),('00000000-0000-0000-0000-0000000014a2'),
  ('00000000-0000-0000-0000-0000000014a3'),('00000000-0000-0000-0000-0000000014a9')
  on conflict do nothing;
update public.perfis set papel = 'admin' where user_id = '00000000-0000-0000-0000-0000000014a9';
-- 10 Constitucional (CE, gab C), 3 Administrativo (CE, gab E), 6 Penal (ME A–D, gab A)
insert into public.questoes (id, src, area, banca, materia, tipo, enun, gab, obs)
  select 'sm-c-' || g, 'oficial', 'SimTeste', 'Cebraspe', 'Constitucional', 'CE', 'Item C' || g, 'C', 'coment C' || g
  from generate_series(1, 10) g on conflict do nothing;
insert into public.questoes (id, src, area, banca, materia, tipo, enun, gab, obs)
  select 'sm-a-' || g, 'oficial', 'SimTeste', 'Cebraspe', 'Administrativo', 'CE', 'Item A' || g, 'E', null
  from generate_series(1, 3) g on conflict do nothing;
insert into public.questoes (id, src, area, banca, materia, tipo, enun, alts, gab, obs)
  select 'sm-p-' || g, 'oficial', 'SimTeste', 'FGV', 'Penal', 'ME', 'Questão P' || g,
         '{"A":"a","B":"b","C":"c","D":"d"}'::jsonb, 'A', 'coment P' || g
  from generate_series(1, 6) g on conflict do nothing;
-- não podem aparecer: rascunho, anulada, questão própria de outra conta
insert into public.questoes (id, src, area, banca, materia, tipo, enun, gab, situacao) values
  ('sm-x-rasc', 'oficial', 'SimTeste', 'Cebraspe', 'Constitucional', 'CE', 'rascunho', 'C', 'rascunho'),
  ('sm-x-anul', 'oficial', 'SimTeste', 'Cebraspe', 'Constitucional', 'CE', 'anulada', 'C', 'anulada')
  on conflict do nothing;
insert into public.questoes (id, dono, src, area, banca, materia, tipo, enun, gab) values
  ('u-sm-own-2', '00000000-0000-0000-0000-0000000014a2', 'minha', 'SimTeste', 'Cebraspe', 'Constitucional', 'CE', 'minha de outro', 'C'),
  ('u-sm-own-1', '00000000-0000-0000-0000-0000000014a1', 'minha', 'SimTeste', 'Própria', 'Minhas', 'CE', 'minha', 'C')
  on conflict do nothing;
create temporary table ids (nome text primary key, id uuid);
grant all on ids to authenticated;
-- cópia para conferir matéria/banca sem depender do select em questoes (fechado para oficiais)
create temporary table qv as select id, materia, banca from public.questoes where area = 'SimTeste';
grant select on qv to authenticated;

-- ------------------------------------------------------------ 1) regras de banca
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000014a1';
do $$ begin
  if (select penalidade from public.regras_banca where codigo = 'padrao') <> 0
     or (select penalidade from public.regras_banca where codigo = 'cebraspe') <> 1 then
    raise exception 'FALHA: regras semeadas (padrao 0, cebraspe 1)'; end if;
  begin perform public.admin_salvar_regra_banca('fcc_teste', 'FCC', 0.25, false); raise exception 'FALHA: aluno gravou regra';
  exception when insufficient_privilege then null; end;
  begin insert into public.regras_banca (codigo, nome) values ('hack', 'x'); raise exception 'FALHA: insert direto em regras_banca';
  exception when insufficient_privilege then null; end;
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000014a9';
do $$ declare j jsonb; begin
  begin perform public.admin_salvar_regra_banca('fcc_teste', 'FCC', 11, true); raise exception 'FALHA: penalidade 11 aceita';
  exception when invalid_parameter_value then null; end;
  j := public.admin_salvar_regra_banca('fcc_teste', 'FCC (¼ por erro, branco conta como erro)', 0.25, false);
  if (j->>'penalidade')::numeric <> 0.25 or (j->>'em_branco_permitido')::boolean then raise exception 'FALHA: regra salva %', j; end if;
  raise notice 'ok  regras: padrao 0 e cebraspe 1 semeadas; só admin grava (validado e auditado)';
end $$;
reset role;
do $$ begin
  if not exists (select 1 from public.logs_auditoria where acao = 'regra_banca_salva' and alvo = 'regra_banca:fcc_teste') then
    raise exception 'FALHA: regra salva sem auditoria'; end if;
end $$;

-- ------------------------------------------------------------ 2) criação: validação e contagem
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000014a1';
do $$ declare v uuid; n int; begin
  begin perform public.criar_simulado('x', '{"area":"SimTeste"}', 4); raise exception 'FALHA: 4 questões aceitas';
  exception when invalid_parameter_value then null; end;
  begin perform public.criar_simulado('x', '{"area":"SimTeste"}', 121); raise exception 'FALHA: 121 questões aceitas';
  exception when invalid_parameter_value then null; end;
  begin perform public.criar_simulado('x', '{"area":"SimTeste"}', 5, 'padrao', 4); raise exception 'FALHA: 4 minutos aceitos';
  exception when invalid_parameter_value then null; end;
  begin perform public.criar_simulado('x', '{"area":"SimTeste"}', 5, 'nao_existe'); raise exception 'FALHA: regra inexistente aceita';
  exception when invalid_parameter_value then null; end;
  begin perform public.criar_simulado('', '{"area":"SimTeste"}', 5); raise exception 'FALHA: título vazio aceito';
  exception when invalid_parameter_value then null; end;
  begin perform public.criar_simulado('x', '{"tipo":"XX"}', 5); raise exception 'FALHA: filtro inválido aceito';
  exception when invalid_parameter_value then null; end;
  begin perform public.criar_simulado('x', '{"area":"SimTeste"}', 5, 'padrao', null, false, '{"Penal":"alto"}'); raise exception 'FALHA: peso não numérico aceito';
  exception when invalid_parameter_value then null; end;
  -- elegíveis em SimTeste para sim1: 10 + 3 + 6 oficiais ativas + 1 própria = 20
  begin perform public.criar_simulado('x', '{"area":"SimTeste"}', 21); raise exception 'FALHA: mais questões que as disponíveis';
  exception when raise_exception then
    if sqlerrm not like 'Só há 20 questões%' then raise exception 'FALHA: mensagem de falta de questões: %', sqlerrm; end if;
  end;
  v := public.criar_simulado('Geral', '{"area":"SimTeste"}', 20);
  insert into ids values ('geral', v);
  if (select count(*) from public.simulado_questoes where simulado_id = v) <> 20 then raise exception 'FALHA: deveria ter 20 questões'; end if;
  if exists (select 1 from public.simulado_questoes where simulado_id = v and questao_id in ('sm-x-rasc', 'sm-x-anul', 'u-sm-own-2')) then
    raise exception 'FALHA: entrou rascunho, anulada ou questão de outra conta'; end if;
  if not exists (select 1 from public.simulado_questoes where simulado_id = v and questao_id = 'u-sm-own-1') then
    raise exception 'FALHA: questão própria deveria ser elegível'; end if;
  if (select array_agg(ordem order by ordem) from public.simulado_questoes where simulado_id = v) <> (select array_agg(g) from generate_series(1, 20) g) then
    raise exception 'FALHA: ordem deveria ser 1..20'; end if;
  v := public.criar_simulado('Aleatório', '{"area":"SimTeste","banca":"Cebraspe"}', 7);
  if (select count(*) from public.simulado_questoes sq join qv q on q.id = sq.questao_id
       where sq.simulado_id = v and q.banca = 'Cebraspe') <> 7 then raise exception 'FALHA: filtro de banca / quantidade'; end if;
  perform public.abandonar_simulado(v);
  raise notice 'ok  criação: limites validados, conta exata, sem rascunho/anulada/alheia, própria incluída, ordem 1..N';
end $$;

-- ------------------------------------------------------------ 3) distribuição proporcional por matéria
do $$ declare v uuid; d jsonb; begin
  -- pesos iguais: 9 questões em 3 matérias → 3/3/3
  v := public.criar_simulado('P1', '{"area":"SimTeste","materias":["Constitucional","Administrativo","Penal"]}', 9, 'padrao', null, true);
  select jsonb_object_agg(materia, n) into d from (select q.materia, count(*) n from public.simulado_questoes sq
    join qv q on q.id = sq.questao_id where sq.simulado_id = v group by q.materia) x;
  if d <> '{"Constitucional":3,"Administrativo":3,"Penal":3}'::jsonb then raise exception 'FALHA: proporcional igual: %', d; end if;
  -- agrupadas por matéria (ordem alfabética da matéria)
  if (select bool_or(q.materia <> 'Administrativo') from public.simulado_questoes sq join qv q on q.id = sq.questao_id
       where sq.simulado_id = v and sq.ordem <= 3) then raise exception 'FALHA: questões não agrupadas por matéria'; end if;
  perform public.abandonar_simulado(v);
  -- pesos 2:1:1 em 12 → 6/3/3
  v := public.criar_simulado('P2', '{"area":"SimTeste","materias":["Constitucional","Administrativo","Penal"]}', 12, 'padrao', null, true,
                             '{"Constitucional":2}');
  select jsonb_object_agg(materia, n) into d from (select q.materia, count(*) n from public.simulado_questoes sq
    join qv q on q.id = sq.questao_id where sq.simulado_id = v group by q.materia) x;
  if d <> '{"Constitucional":6,"Administrativo":3,"Penal":3}'::jsonb then raise exception 'FALHA: proporcional 2:1:1: %', d; end if;
  perform public.abandonar_simulado(v);
  -- matéria com poucas questões recebe o que tem; sobra vai para as outras
  v := public.criar_simulado('P3', '{"area":"SimTeste","materias":["Constitucional","Administrativo","Penal"]}', 9, 'padrao', null, true,
                             '{"Administrativo":10}');
  select jsonb_object_agg(materia, n) into d from (select q.materia, count(*) n from public.simulado_questoes sq
    join qv q on q.id = sq.questao_id where sq.simulado_id = v group by q.materia) x;
  if d <> '{"Constitucional":3,"Administrativo":3,"Penal":3}'::jsonb then raise exception 'FALHA: teto por matéria: %', d; end if;
  perform public.abandonar_simulado(v);
  -- peso 0 exclui a matéria
  v := public.criar_simulado('P4', '{"area":"SimTeste","materias":["Constitucional","Administrativo","Penal"]}', 13, 'padrao', null, true,
                             '{"Penal":0}');
  if exists (select 1 from public.simulado_questoes sq join qv q on q.id = sq.questao_id
              where sq.simulado_id = v and q.materia = 'Penal') then raise exception 'FALHA: peso 0 deveria excluir Penal'; end if;
  perform public.abandonar_simulado(v);
  begin perform public.criar_simulado('P5', '{"area":"SimTeste","materias":["Constitucional","Administrativo","Penal"]}', 14, 'padrao', null, true, '{"Penal":0}');
    raise exception 'FALHA: peso 0 contou as questões excluídas';
  exception when raise_exception then if sqlerrm not like 'Só há 13%' then raise; end if; end;
  raise notice 'ok  proporcional: pesos iguais 3/3/3, pesos 2:1:1 6/3/3, teto da matéria redistribuído, peso 0 exclui; agrupado por matéria';
end $$;

-- ------------------------------------------------------------ 4) sem gabarito antes de finalizar + autosave
do $$ declare v uuid := (select id from ids where nome = 'geral'); j jsonb; q jsonb; begin
  j := public.simulado_questoes_lista(v);
  if j->'simulado'->>'status' <> 'em_andamento' or jsonb_array_length(j->'questoes') <> 20 then raise exception 'FALHA: lista %', j->'simulado'; end if;
  for q in select * from jsonb_array_elements(j->'questoes') loop
    if q->>'gab' is not null or q->>'obs' is not null then raise exception 'FALHA: gabarito/comentário vazou em andamento: %', q; end if;
  end loop;
  begin perform public.resultado_simulado(v); raise exception 'FALHA: resultado em andamento';
  exception when object_not_in_prerequisite_state then null; end;
  -- o select direto nas oficiais continua fechado (0004)
  if exists (select 1 from public.questoes where id like 'sm-c-%') then raise exception 'FALHA: select direto viu oficiais'; end if;
  -- validação por tipo
  begin perform public.responder_simulado(v, 'sm-c-1', 'A'); raise exception 'FALHA: CE aceitou A';
  exception when invalid_parameter_value then null; end;
  begin perform public.responder_simulado(v, 'sm-p-1', 'E'); raise exception 'FALHA: ME aceitou alternativa inexistente';
  exception when invalid_parameter_value then null; end;
  begin perform public.responder_simulado(v, 'sm-x-rasc', 'C'); raise exception 'FALHA: questão fora do simulado aceita';
  exception when no_data_found then null; end;
  j := public.responder_simulado(v, 'sm-c-1', 'e');
  if j ? 'correta' or j ? 'gabarito' or (j->>'respondidas')::int <> 1 then raise exception 'FALHA: autosave revelou correção ou contou errado: %', j; end if;
  perform public.responder_simulado(v, 'sm-c-1', null, true);     -- só marca: mantém a resposta
  if (select resposta || marcada_revisao::text from public.simulado_questoes where simulado_id = v and questao_id = 'sm-c-1') <> 'Etrue' then
    raise exception 'FALHA: marcar para revisão apagou a resposta'; end if;
  perform public.responder_simulado(v, 'sm-c-1', '', false);       -- '' = deixar em branco
  if (select resposta is null and respondida_em is null and not marcada_revisao from public.simulado_questoes where simulado_id = v and questao_id = 'sm-c-1') is not true then
    raise exception 'FALHA: limpar resposta'; end if;
  perform public.responder_simulado(v, 'sm-p-2', 'b');
  if (select resposta from public.simulado_questoes where simulado_id = v and questao_id = 'sm-p-2') <> 'B' then raise exception 'FALHA: resposta ME'; end if;
  raise notice 'ok  em andamento: sem gab/obs na lista, resultado recusado; autosave valida por tipo, não revela correção, marca e limpa';
end $$;

-- ------------------------------------------------------------ 5) isolamento entre contas (IDOR)
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000014a2';
do $$ declare v uuid := (select id from ids where nome = 'geral'); begin
  begin perform public.simulado_questoes_lista(v); raise exception 'FALHA: outra conta leu a lista'; exception when no_data_found then null; end;
  begin perform public.responder_simulado(v, 'sm-c-2', 'C'); raise exception 'FALHA: outra conta respondeu'; exception when no_data_found then null; end;
  begin perform public.finalizar_simulado(v); raise exception 'FALHA: outra conta finalizou'; exception when no_data_found then null; end;
  begin perform public.resultado_simulado(v); raise exception 'FALHA: outra conta viu o resultado'; exception when no_data_found then null; end;
  begin perform public.abandonar_simulado(v); raise exception 'FALHA: outra conta abandonou'; exception when no_data_found then null; end;
  if exists (select 1 from public.simulados) or exists (select 1 from public.simulado_questoes) then
    raise exception 'FALHA: select direto viu simulado de outra conta'; end if;
  if jsonb_array_length(public.meus_simulados()) <> 0 then raise exception 'FALHA: histórico com simulado alheio'; end if;
  begin update public.simulado_questoes set resposta = 'C'; raise exception 'FALHA: update direto permitido';
  exception when insufficient_privilege then null; end;
  begin insert into public.simulados (user_id, titulo, regra, quantidade) values (auth.uid(), 'x', 'padrao', 5); raise exception 'FALHA: insert direto permitido';
  exception when insufficient_privilege then null; end;
end $$;
set local role anon;
do $$ begin
  begin perform public.meus_simulados(); raise exception 'FALHA: anon chamou meus_simulados'; exception when insufficient_privilege then null; end;
  begin perform public.criar_simulado('x', '{}', 5); raise exception 'FALHA: anon criou simulado'; exception when insufficient_privilege then null; end;
  begin perform 1 from public.regras_banca; raise exception 'FALHA: anon leu regras'; exception when insufficient_privilege then null; end;
  raise notice 'ok  isolamento: outra conta recebe "não encontrado" em lista/responder/finalizar/resultado/abandonar; sem select/escrita direta; anon barrado';
end $$;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000014a1';

-- ------------------------------------------------------------ 6) prazo no servidor
do $$ declare v uuid; w uuid; s record; begin
  v := public.criar_simulado('Cronometrado', '{"area":"SimTeste","materia":"Penal"}', 5, 'padrao', 30);
  select * into s from public.simulados where id = v;
  if s.prazo_em is null or abs(extract(epoch from (s.prazo_em - s.iniciado_em)) - 1800) > 1 then raise exception 'FALHA: prazo_em calculado no servidor'; end if;
  insert into ids values ('prazo', v);
  perform public.responder_simulado(v, (select questao_id from public.simulado_questoes where simulado_id = v and ordem = 1), 'A');
  w := public.criar_simulado('Vence sozinho', '{"area":"SimTeste","materia":"Penal"}', 5, 'padrao', 10);
  insert into ids values ('prazo2', w);
end $$;
reset role;
update public.simulados set iniciado_em = now() - interval '31 minutes', prazo_em = now() - interval '1 minute'
 where id in (select id from ids where nome in ('prazo', 'prazo2'));
set local role authenticated;
do $$ declare v uuid := (select id from ids where nome = 'prazo'); j jsonb; begin
  begin perform public.responder_simulado(v, (select questao_id from public.simulado_questoes where simulado_id = v and ordem = 2), 'A');
    raise exception 'FALHA: resposta aceita depois do prazo';
  exception when object_not_in_prerequisite_state then if sqlerrm not like 'Tempo esgotado%' then raise; end if; end;
  j := public.finalizar_simulado(v);
  if j->>'encerrado_por' <> 'prazo' or (j->>'acertos')::int + (j->>'erros')::int <> 1 or (j->>'brancos')::int <> 4
     or (j->>'tempo_s')::int <> 1800 then raise exception 'FALHA: finalização por prazo: %', j; end if;
  -- o outro vencido é finalizado ao abrir o histórico
  perform public.meus_simulados();
  if (select status from public.simulados where id = (select id from ids where nome = 'prazo2')) <> 'finalizado' then
    raise exception 'FALHA: histórico deveria finalizar o simulado vencido'; end if;
  begin perform public.responder_simulado(v, (select questao_id from public.simulado_questoes where simulado_id = v and ordem = 2), 'A');
    raise exception 'FALHA: resposta aceita depois de finalizado';
  exception when object_not_in_prerequisite_state then null; end;
  -- depois de finalizado, a lista traz o gabarito
  if exists (select 1 from jsonb_array_elements(public.simulado_questoes_lista(v)->'questoes') q where q->>'gab' is null) then
    raise exception 'FALHA: lista finalizada sem gabarito'; end if;
  raise notice 'ok  prazo: calculado no servidor, resposta recusada após o prazo, finalizar/histórico encerram com o que foi gravado (tempo limitado ao prazo)';
end $$;

-- ------------------------------------------------------------ 7) penalidade Cebraspe + tentativas
do $$ declare v uuid; j jsonb; r jsonb; i int; t0 int; begin
  select count(*) into t0 from public.tentativas where user_id = auth.uid();
  v := public.criar_simulado('Cebraspe', '{"area":"SimTeste","materia":"Constitucional"}', 10, 'cebraspe', 60, false, '{"Constitucional":2}');
  insert into ids values ('ceb', v);
  -- 6 certas (C), 3 erradas (E), 1 em branco
  for i in 1..9 loop
    perform public.responder_simulado(v, (select questao_id from public.simulado_questoes where simulado_id = v and ordem = i),
                                      case when i <= 6 then 'C' else 'E' end);
  end loop;
  j := public.finalizar_simulado(v);
  if (j->>'acertos')::int <> 6 or (j->>'erros')::int <> 3 or (j->>'brancos')::int <> 1 or (j->>'nota_bruta')::numeric <> 6
     or (j->>'nota_liquida')::numeric <> 3 or (j->>'percentual_liquido')::numeric <> 0.3
     or (j->>'nota_ponderada')::numeric <> 6 or (j->>'nota_ponderada_maxima')::numeric <> 20
     or (j->'regra'->>'penalidade')::numeric <> 1 or j->>'encerrado_por' <> 'usuario' then
    raise exception 'FALHA: conta Cebraspe (6 − 1×3 = 3): %', j; end if;
  if jsonb_array_length(j->'por_materia') <> 1 or (j->'por_materia'->0->>'nota_liquida')::numeric <> 3
     or (j->'por_materia'->0->>'peso')::numeric <> 2 then raise exception 'FALHA: por matéria: %', j->'por_materia'; end if;
  -- tentativas: 9 respondidas viram tentativas com origem simulado; branco não
  if (select count(*) from public.tentativas where user_id = auth.uid()) - t0 <> 9
     or (select count(*) from public.tentativas where user_id = auth.uid() and origem = 'simulado' and questao_id like 'sm-c-%') <> 9 then
    raise exception 'FALHA: tentativas da finalização'; end if;
  if (select count(*) from public.respostas where user_id = auth.uid() and questao_id like 'sm-c-%') <> 9
     or (select count(*) from public.respostas where user_id = auth.uid() and questao_id like 'sm-c-%' and not acertou) <> 3 then
    raise exception 'FALHA: respostas atualizadas na finalização'; end if;
  if to_regclass('public.revisoes') is not null and
     (select count(*) from public.revisoes where user_id = auth.uid() and questao_id like 'sm-c-%') <> 3 then
    raise exception 'FALHA: gatilho de revisão deveria criar 3 cartões (erros)'; end if;
  -- finalizar de novo não duplica
  perform public.finalizar_simulado(v);
  if (select count(*) from public.tentativas where user_id = auth.uid()) - t0 <> 9 then raise exception 'FALHA: finalizar duas vezes duplicou tentativas'; end if;
  -- resultado revela gabarito, resposta e situação
  r := public.resultado_simulado(v);
  if jsonb_array_length(r->'questoes') <> 10
     or exists (select 1 from jsonb_array_elements(r->'questoes') q where q->>'gab' is null)
     or (select count(*) from jsonb_array_elements(r->'questoes') q where q->>'situacao' = 'branco') <> 1
     or (select count(*) from jsonb_array_elements(r->'questoes') q where q->>'situacao' = 'errada' and q->>'resposta' = 'E' and q->>'gab' = 'C') <> 3
     or (r->'resultado'->>'nota_liquida')::numeric <> 3 or r->'questoes'->0->>'obs' is null then
    raise exception 'FALHA: resultado_simulado'; end if;
  raise notice 'ok  Cebraspe: 6 certas, 3 erradas, 1 branco → bruta 6, líquida 3 (30%%), ponderada 6/20; 9 tentativas (origem simulado), respostas e 3 cartões de revisão; idempotente';
end $$;

-- mesma folha nas regras padrão e "¼ por erro, branco conta como erro"
do $$ declare v uuid; w uuid; j jsonb; i int; begin
  v := public.criar_simulado('Padrão', '{"area":"SimTeste","materia":"Constitucional"}', 10, 'padrao');
  w := public.criar_simulado('FCC', '{"area":"SimTeste","materia":"Constitucional"}', 10, 'fcc_teste');
  for i in 1..9 loop
    perform public.responder_simulado(v, (select questao_id from public.simulado_questoes where simulado_id = v and ordem = i), case when i <= 6 then 'C' else 'E' end);
    perform public.responder_simulado(w, (select questao_id from public.simulado_questoes where simulado_id = w and ordem = i), case when i <= 6 then 'C' else 'E' end);
  end loop;
  j := public.finalizar_simulado(v);
  if (j->>'nota_liquida')::numeric <> 6 then raise exception 'FALHA: regra padrão sem desconto: %', j; end if;
  j := public.finalizar_simulado(w);
  if (j->>'nota_liquida')::numeric <> 5 then raise exception 'FALHA: 6 − 0,25 × (3 + 1 branco) = 5: %', j; end if;
  raise notice 'ok  mesma folha: padrão = 6; penalidade 0,25 com branco proibido = 5';
end $$;

-- abandonar: não grava tentativas nem revela gabarito
do $$ declare v uuid; t0 int; begin
  select count(*) into t0 from public.tentativas where user_id = auth.uid();
  v := public.criar_simulado('Desisto', '{"area":"SimTeste","materia":"Penal"}', 5);
  perform public.responder_simulado(v, (select questao_id from public.simulado_questoes where simulado_id = v and ordem = 1), 'A');
  if public.abandonar_simulado(v)->>'status' <> 'abandonado' then raise exception 'FALHA: abandonar'; end if;
  if (select count(*) from public.tentativas where user_id = auth.uid()) <> t0 then raise exception 'FALHA: abandonar gravou tentativa'; end if;
  begin perform public.resultado_simulado(v); raise exception 'FALHA: resultado de abandonado'; exception when object_not_in_prerequisite_state then null; end;
  begin perform public.finalizar_simulado(v); raise exception 'FALHA: finalizou abandonado'; exception when object_not_in_prerequisite_state then null; end;
  if exists (select 1 from jsonb_array_elements(public.simulado_questoes_lista(v)->'questoes') q where q->>'gab' is not null) then
    raise exception 'FALHA: abandonado revelou gabarito'; end if;
  if (select count(*) from jsonb_array_elements(public.meus_simulados()) s where s->>'status' = 'abandonado') < 1
     or (select (s->'resumo'->>'nota_liquida')::numeric from jsonb_array_elements(public.meus_simulados()) s where s->>'id' = (select id::text from ids where nome = 'ceb')) <> 3 then
    raise exception 'FALHA: histórico'; end if;
  raise notice 'ok  abandonar: sem tentativas, sem resultado, sem gabarito; histórico traz status e nota';
end $$;
reset role;

-- ------------------------------------------------------------ 8) cota do plano (cobrança ligada, Grátis)
update public.configuracoes set valor = 'true'::jsonb where chave = 'cobranca_ativa';
insert into public.uso_diario (user_id, dia, recurso, quantidade)
  values ('00000000-0000-0000-0000-0000000014a3', public.dia_cota(), 'questoes_por_dia', 29);
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000014a3';
do $$ declare v uuid; j jsonb; i int; begin
  v := public.criar_simulado('Grátis', '{"area":"SimTeste","materia":"Penal"}', 5);
  begin perform public.criar_simulado('Segundo', '{"area":"SimTeste","materia":"Penal"}', 5); raise exception 'FALHA: Grátis criou 2 simulados no mês';
  exception when raise_exception then if sqlerrm not like 'limite_plano:%' then raise; end if; end;
  for i in 1..3 loop
    perform public.responder_simulado(v, (select questao_id from public.simulado_questoes where simulado_id = v and ordem = i), 'A');
  end loop;
  j := public.finalizar_simulado(v);
  if (j->>'contabilizadas')::int <> 1 or (j->>'nao_contabilizadas')::int <> 2 or (j->>'acertos')::int <> 3 then
    raise exception 'FALHA: cota na finalização: %', j; end if;
  if (select count(*) from public.tentativas where user_id = auth.uid()) <> 1 then raise exception 'FALHA: só 1 tentativa cabia na cota'; end if;
  if (select status from public.simulados where id = v) <> 'finalizado'
     or (select count(*) from public.simulado_questoes where simulado_id = v and contabilizada = false) <> 2 then
    raise exception 'FALHA: simulado deveria finalizar marcando as não contabilizadas'; end if;
  raise notice 'ok  cota: Grátis cria 1 simulado/mês; acima da cota diária finaliza mesmo assim, nota completa, 2 questões marcadas como não contabilizadas';
end $$;
reset role;
rollback;
