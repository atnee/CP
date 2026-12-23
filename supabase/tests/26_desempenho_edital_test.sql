-- Migração 0027: desempenho por edital. Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000026a1','de1@x'), ('00000000-0000-0000-0000-0000000026a2','de2@x');
insert into public.questoes (id, src, area, banca, materia, tipo, enun, gab) values
  ('e26-1','oficial','Area26','FGV','Direito Vinte','CE','x','C'), ('e26-2','oficial','Area26','FGV','Direito Vinte','CE','x','C'),
  ('e26-3','oficial','Area26','FGV','Processo Vinte','CE','x','C'), ('e26-4','oficial','Area26','FGV','Energia e Luz Vinte','CE','x','C'), ('e26-5','oficial','Area26','FGV','Direito Vinte Militar','CE','x','C');
insert into public.disciplinas_apelidos (area_norm, nome_norm, nome, disciplina_id) select 'area26', 'dv antigo', 'DV Antigo', id from public.disciplinas where nome = 'Direito Vinte';
insert into public.tentativas (user_id, questao_id, resposta, correta, tempo_ms, criada_em) values
  ('00000000-0000-0000-0000-0000000026a1','e26-1','C',true,60000,'2026-06-02 10:00-03'), ('00000000-0000-0000-0000-0000000026a1','e26-1','C',true,60000,'2026-06-03 10:00-03'),
  ('00000000-0000-0000-0000-0000000026a1','e26-2','E',false,60000,'2026-06-02 11:00-03'), ('00000000-0000-0000-0000-0000000026a1','e26-3','C',true,60000,'2026-06-04 10:00-03'),
  ('00000000-0000-0000-0000-0000000026a1','e26-4','C',true,60000,'2026-06-05 10:00-03'), ('00000000-0000-0000-0000-0000000026a1','e26-5','E',false,60000,'2026-06-06 10:00-03'),
  ('00000000-0000-0000-0000-0000000026a2','e26-1','E',false,60000,'2026-06-02 10:00-03');
insert into public.respostas (user_id, questao_id, marcada, acertou, acertos, erros) values
  ('00000000-0000-0000-0000-0000000026a1','e26-1','C',true,2,0), ('00000000-0000-0000-0000-0000000026a1','e26-2','E',false,0,1), ('00000000-0000-0000-0000-0000000026a1','e26-3','C',true,1,0);
create function pg_temp.d(n text[]) returns jsonb language sql as $$ select public.meu_desempenho_edital(n, '2026-06-01', '2026-06-10') $$;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000026a1';
do $$ declare r jsonb; g jsonb; begin
  g := public.meu_desempenho('2026-06-01', '2026-06-10');
  if (g #>> '{totais,tentativas}')::int <> 6 or g ? 'edital' then raise exception 'FALHA: geral %', g; end if;
  r := pg_temp.d(array['Noções de DIREITO vinte', 'Português 26']);
  if (r #>> '{totais,tentativas}')::int <> 3 or (r #>> '{totais,primeira,n}')::int <> 2 or (r #>> '{totais,repeticao,n}')::int <> 1 or (r #>> '{estado_atual,questoes_respondidas}')::int <> 2
     or (r #>> '{estado_atual,ultima_errada}')::int <> 1 or jsonb_array_length(r -> 'por_materia') <> 1 or jsonb_array_length(r #> '{calendario,dias}') <> 2 or (r #>> '{sequencia,maior}')::int <> 2 then raise exception 'FALHA: recorte %', r; end if;
  if r -> 'edital' <> '{"materias": ["Direito Vinte"], "sem_correspondencia": ["Português 26"]}' then raise exception 'FALHA: edital %', r -> 'edital'; end if;
  if pg_temp.d(array['Direito Vinte e Processo Vinte']) #> '{edital,materias}' <> '["Direito Vinte", "Processo Vinte"]' then raise exception 'FALHA: A e B'; end if;
  if pg_temp.d(array['Energia e luz vinte']) #> '{edital,materias}' <> '["Energia e Luz Vinte"]' then raise exception 'FALHA: nome com e'; end if;
  if pg_temp.d(array['dv ANTIGO']) #> '{edital,materias}' <> '["Direito Vinte"]' then raise exception 'FALHA: nome antigo'; end if;
  -- parecido não é igual
  if pg_temp.d(array['Direito Vinte Tributário']) #> '{edital,materias}' <> '[]' or pg_temp.d(array['Direito Vinte Militar']) #> '{edital,materias}' <> '["Direito Vinte Militar"]' then raise exception 'FALHA: parecido'; end if;
  r := pg_temp.d(array['Nada', '', null]);
  if (r #>> '{totais,tentativas}')::int <> 0 or r #> '{edital,sem_correspondencia}' <> '["Nada"]' then raise exception 'FALHA: sem matéria %', r; end if;
  begin perform pg_temp.d(null); raise exception 'FALHA: nulo'; exception when invalid_parameter_value then null; end;
  begin perform public.desempenho_calcular(null, null, null); raise exception 'FALHA: interna exposta'; exception when insufficient_privilege then null; end;
  raise notice 'ok  recorte por matérias, nomes, partes, sem correspondência e isolamento';
end $$;
set local role anon;
do $$ begin perform public.meu_desempenho_edital(array['x']); raise exception 'FALHA: anon'; exception when insufficient_privilege then null; end $$;
rollback;
