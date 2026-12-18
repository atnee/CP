-- Migração 0005 (resolução v2): anotações, denúncias com anti-spam e moderação,
-- tempo por questão em responder(). Tudo dentro de uma transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000005a1','e1@x'),   -- aluno 1
  ('00000000-0000-0000-0000-0000000005a2','e2@x'),   -- aluno 2
  ('00000000-0000-0000-0000-0000000005a3','mod@x')   -- moderador
  on conflict do nothing;
insert into public.perfis (user_id) values
  ('00000000-0000-0000-0000-0000000005a1'),('00000000-0000-0000-0000-0000000005a2'),('00000000-0000-0000-0000-0000000005a3')
  on conflict do nothing;
update public.perfis set papel = 'moderador' where user_id = '00000000-0000-0000-0000-0000000005a3';
insert into public.questoes (id, src, area, tipo, enun, alts, gab)
  select 'est-q' || g, 'oficial', 'Direito', 'ME', 'Enunciado ' || g, '{"A":"a","B":"b"}', 'B' from generate_series(1, 25) g
  on conflict do nothing;
insert into public.questoes (id, dono, src, area, tipo, enun, gab)
  values ('u-est-privada', '00000000-0000-0000-0000-0000000005a2', 'minha', 'Direito', 'CE', 'x', 'C') on conflict do nothing;

set local role authenticated;

-- ---------------------------------------------------------------- anotações
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000005a1';
insert into public.anotacoes (questao_id, texto) values ('est-q1', 'minha nota');
-- upsert (como o site faz com Prefer: resolution=merge-duplicates)
insert into public.anotacoes (user_id, questao_id, texto) values ('00000000-0000-0000-0000-0000000005a1', 'est-q1', 'nota editada')
  on conflict (user_id, questao_id) do update set texto = excluded.texto;
do $$ begin
  if (select texto from public.anotacoes where questao_id = 'est-q1') <> 'nota editada' then raise exception 'FALHA: upsert da anotação'; end if;
  begin
    insert into public.anotacoes (user_id, questao_id, texto) values ('00000000-0000-0000-0000-0000000005a2', 'est-q2', 'x');
    raise exception 'FALHA: gravou anotação em nome de outro usuário';
  exception when insufficient_privilege then null; end;
  begin
    insert into public.anotacoes (questao_id, texto) values ('est-q3', repeat('x', 5001));
    raise exception 'FALHA: anotação acima de 5.000 caracteres aceita';
  exception when check_violation then null; end;
  begin
    insert into public.anotacoes (questao_id, texto) values ('u-est-privada', 'bisbilhotando');
    raise exception 'FALHA: anotação em questão privada de outro usuário';
  exception when insufficient_privilege then null; end;
  raise notice 'ok  anotações: upsert, limite de tamanho, só em nome próprio e em questões visíveis';
end $$;

set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000005a2';
do $$ declare n int; begin
  if (select count(*) from public.anotacoes) <> 0 then raise exception 'FALHA: aluno 2 vê anotação do aluno 1'; end if;
  update public.anotacoes set texto = 'hack';
  get diagnostics n = row_count;
  delete from public.anotacoes;
  if n <> 0 then raise exception 'FALHA: aluno 2 alterou anotação alheia'; end if;
  raise notice 'ok  anotações isoladas por usuário (ler, alterar, apagar)';
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000005a1';
do $$ begin
  if (select count(*) from public.anotacoes) <> 1 then raise exception 'FALHA: anotação do aluno 1 sumiu'; end if;
  delete from public.anotacoes where questao_id = 'est-q1';
  if (select count(*) from public.anotacoes) <> 0 then raise exception 'FALHA: dono não apagou a própria anotação'; end if;
  raise notice 'ok  dono apaga a própria anotação';
end $$;

-- ---------------------------------------------------------------- denúncias
do $$ declare r json; begin
  begin
    insert into public.denuncias (user_id, questao_id, motivo) values ('00000000-0000-0000-0000-0000000005a1', 'est-q1', 'outro');
    raise exception 'FALHA: insert direto em denuncias aceito';
  exception when insufficient_privilege then null; end;
  r := public.denunciar('est-q1', 'gabarito_errado', 'O gabarito oficial é A.');
  if r->>'status' <> 'aberta' then raise exception 'FALHA: denunciar() não devolveu status %', r; end if;
  begin
    perform public.denunciar('est-q1', 'enunciado_errado', '');
    raise exception 'FALHA: segunda denúncia aberta na mesma questão aceita';
  exception when unique_violation then null; end;
  begin perform public.denunciar('est-q2', 'inventado', ''); raise exception 'FALHA: motivo fora da lista aceito';
  exception when invalid_parameter_value then null; end;
  begin perform public.denunciar('est-q2', 'outro', '   '); raise exception 'FALHA: motivo "outro" sem detalhe aceito';
  exception when invalid_parameter_value then null; end;
  begin perform public.denunciar('est-q2', 'outro', repeat('x', 1001)); raise exception 'FALHA: detalhe longo demais aceito';
  exception when string_data_right_truncation then null; end;
  begin perform public.denunciar('u-est-privada', 'outro', 'x'); raise exception 'FALHA: denunciou questão privada alheia';
  exception when no_data_found then null; end;
  raise notice 'ok  denunciar(): sem insert direto, 1 aberta por questão, motivo/detalhe validados';
end $$;

-- aluno comum não muda o status (nem da própria denúncia)
do $$ declare n int; begin
  update public.denuncias set status = 'resolvida' where questao_id = 'est-q1';
  get diagnostics n = row_count;
  if n <> 0 or (select status from public.denuncias where questao_id = 'est-q1') <> 'aberta' then
    raise exception 'FALHA: aluno alterou o status da denúncia'; end if;
  begin
    update public.denuncias set motivo = 'outro';
    raise exception 'FALHA: coluna motivo alterável';
  exception when insufficient_privilege then null; end;
  raise notice 'ok  aluno não altera status nem campos da denúncia';
end $$;

-- limite diário: 20 denúncias por usuário em 24 h (já tem 1)
do $$ begin
  for g in 2..20 loop perform public.denunciar('est-q' || g, 'desatualizada', ''); end loop;
  begin
    perform public.denunciar('est-q21', 'anulada', '');
    raise exception 'FALHA: 21ª denúncia do dia aceita';
  exception when raise_exception then
    if sqlerrm not like 'limite_diario%' then raise exception 'FALHA: mensagem inesperada %', sqlerrm; end if;
  end;
  raise notice 'ok  limite de 20 denúncias por dia';
end $$;

-- aluno 2 não vê as denúncias do aluno 1
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000005a2';
do $$ begin
  if (select count(*) from public.denuncias) <> 0 then raise exception 'FALHA: aluno vê denúncia alheia'; end if;
  perform public.denunciar('est-q1', 'gabarito_errado', '');   -- outro usuário pode denunciar a mesma questão
  if (select count(*) from public.denuncias) <> 1 then raise exception 'FALHA: aluno não vê a própria denúncia'; end if;
  raise notice 'ok  denúncias isoladas por usuário';
end $$;

-- moderador vê todas e resolve; quem/quando é carimbado pelo servidor
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000005a3';
do $$ declare d record; begin
  if (select count(*) from public.denuncias) <> 21 then raise exception 'FALHA: moderador não vê todas (%)', (select count(*) from public.denuncias); end if;
  update public.denuncias set status = 'resolvida', resposta = 'Gabarito corrigido.'
   where questao_id = 'est-q1' and user_id = '00000000-0000-0000-0000-0000000005a1';
  select * into d from public.denuncias where questao_id = 'est-q1' and user_id = '00000000-0000-0000-0000-0000000005a1';
  if d.status <> 'resolvida' or d.resolvido_por <> '00000000-0000-0000-0000-0000000005a3' or d.resolvido_em is null then
    raise exception 'FALHA: moderação não registrou status/quem/quando'; end if;
  begin
    update public.denuncias set resolvido_por = '00000000-0000-0000-0000-0000000005a1';
    raise exception 'FALHA: resolvido_por alterável diretamente';
  exception when insufficient_privilege then null; end;
  raise notice 'ok  moderador vê todas, resolve e o servidor carimba quem/quando';
end $$;

-- depois de resolvida, o aluno pode denunciar de novo a mesma questão (mas segue o limite diário)
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000005a2';
do $$ begin
  perform public.denunciar('est-q2', 'outro', 'Outro problema');
  raise notice 'ok  denúncia resolvida libera nova denúncia na questão';
end $$;

-- papel editor e admin também moderam; estudante, professor e suporte não
reset role;
update public.perfis set papel = 'editor' where user_id = '00000000-0000-0000-0000-0000000005a3';
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000005a3';
do $$ begin
  if not public.pode_moderar() then raise exception 'FALHA: editor não modera'; end if;
  raise notice 'ok  editor modera';
end $$;
reset role;
update public.perfis set papel = 'professor' where user_id = '00000000-0000-0000-0000-0000000005a3';
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000005a3';
do $$ begin
  if public.pode_moderar() or (select count(*) from public.denuncias) <> 0 then raise exception 'FALHA: professor modera'; end if;
  raise notice 'ok  professor não modera';
end $$;

-- ---------------------------------------------------------------- tempo por questão
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000005a1';
do $$ declare r json; begin
  -- chamada antiga (site já publicado): só questão e resposta, por nome como o PostgREST faz
  r := public.responder(p_questao_id => 'est-q22', p_resposta => 'B');
  if not (r->>'correta')::boolean then raise exception 'FALHA: chamada antiga de responder()'; end if;
  if (select tempo_ms from public.tentativas where questao_id = 'est-q22') is not null then raise exception 'FALHA: tempo inventado'; end if;
  -- chamada nova: com o tempo gasto
  r := public.responder(p_questao_id => 'est-q23', p_resposta => 'A', p_tempo_ms => 42000);
  if (select tempo_ms from public.tentativas where questao_id = 'est-q23') <> 42000 then raise exception 'FALHA: tempo não gravado'; end if;
  begin
    perform public.responder(p_questao_id => 'est-q24', p_resposta => 'B', p_tempo_ms => -5);
    raise exception 'FALHA: tempo negativo aceito';
  exception when check_violation then null; end;
  if (select count(*) from pg_proc where proname = 'responder' and pronamespace = 'public'::regnamespace) <> 1 then
    raise exception 'FALHA: há mais de uma versão de responder() (chamadas ambíguas)'; end if;
  raise notice 'ok  responder(): chamada antiga funciona e o tempo (ms) é gravado quando enviado';
end $$;

-- anônimo não usa nada disso
reset role;
set local role anon;
do $$ begin
  begin perform public.denunciar('est-q1', 'outro', 'x'); raise exception 'FALHA: anônimo denunciou';
  exception when insufficient_privilege then null; end;
  begin perform count(*) from public.anotacoes; raise exception 'FALHA: anônimo leu anotações';
  exception when insufficient_privilege then null; end;
  raise notice 'ok  anônimo sem acesso a anotações e denúncias';
end $$;
rollback;
