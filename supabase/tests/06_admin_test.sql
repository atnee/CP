-- Migração 0008 (painel administrativo): papéis, fila de denúncias, troca de
-- papel, auditoria e indicadores. Tudo numa transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;

-- F1 = admin (o único, dentro desta transação), F2 = moderador, F3 = estudante,
-- F4 = suporte. As demais contas entram depois da "linha de base" dos indicadores.
insert into auth.users (id, email, created_at) values
  ('00000000-0000-0000-0000-0000000008f1','adm-f1@x', now() - interval '90 days'),
  ('00000000-0000-0000-0000-0000000008f2','adm-f2-mod@x', now() - interval '90 days'),
  ('00000000-0000-0000-0000-0000000008f3','adm-f3-aluno@x', now() - interval '90 days'),
  ('00000000-0000-0000-0000-0000000008f4','adm-f4-suporte@x', now() - interval '90 days');
insert into public.perfis (user_id) select id from auth.users on conflict do nothing;
update public.perfis set papel = 'estudante' where papel = 'admin';
update public.perfis set papel = 'admin'     where user_id = '00000000-0000-0000-0000-0000000008f1';
update public.perfis set papel = 'moderador' where user_id = '00000000-0000-0000-0000-0000000008f2';
update public.perfis set papel = 'suporte'   where user_id = '00000000-0000-0000-0000-0000000008f4';
insert into public.questoes (id, src, area, tipo, enun, alts, gab, banca, origem, licenca) values
  ('adm-of-1','oficial','Direito','ME','Enunciado admin 1','{"A":"a","B":"b"}','B','FGV','oficial_publica','a_validar'),
  ('adm-of-2','oficial','Direito','CE','Item admin 2',null,'C','Cebraspe','oficial_publica','a_validar');
insert into public.questoes (id, dono, src, area, tipo, enun, gab)
  values ('u-adm-f3', '00000000-0000-0000-0000-0000000008f3', 'minha', 'Direito', 'CE', 'minha', 'C');

-- linha de base dos indicadores (o banco de testes já tem dados de outros arquivos)
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000008f1', true);
select set_config('t.base', public.admin_indicadores()::text, true);
reset role;

-- contas novas: F5 (hoje), F6 (há 3 dias), F7 (há 20 dias), F8 (há 60 dias)
insert into auth.users (id, email, created_at) values
  ('00000000-0000-0000-0000-0000000008f5','adm-f5-alvo@x', now()),
  ('00000000-0000-0000-0000-0000000008f6','adm-f6@x', now() - interval '3 days'),
  ('00000000-0000-0000-0000-0000000008f7','adm-f7@x', now() - interval '20 days'),
  ('00000000-0000-0000-0000-0000000008f8','adm-f8@x', now() - interval '60 days');
insert into public.perfis (user_id) select id from auth.users on conflict do nothing;
-- respostas: F5 3 hoje; F6 2 há 10 dias (meio-dia em Brasília); F7 1 há 40 dias
insert into public.tentativas (user_id, questao_id, resposta, correta, criada_em) values
  ('00000000-0000-0000-0000-0000000008f5','adm-of-1','B',true, now()),
  ('00000000-0000-0000-0000-0000000008f5','adm-of-1','A',false, now()),
  ('00000000-0000-0000-0000-0000000008f5','adm-of-2','C',true, now()),
  ('00000000-0000-0000-0000-0000000008f6','adm-of-1','B',true, ((((now() at time zone 'America/Sao_Paulo')::date - 10) + time '12:00') at time zone 'America/Sao_Paulo')),
  ('00000000-0000-0000-0000-0000000008f6','adm-of-2','E',false, ((((now() at time zone 'America/Sao_Paulo')::date - 10) + time '12:00') at time zone 'America/Sao_Paulo')),
  ('00000000-0000-0000-0000-0000000008f7','adm-of-1','B',true, now() - interval '40 days');
insert into public.respostas (user_id, questao_id, marcada, acertou, acertos, erros, respondida_em) values
  ('00000000-0000-0000-0000-0000000008f5','adm-of-1','A',false,1,1, now() - interval '1 hour'),
  ('00000000-0000-0000-0000-0000000008f5','adm-of-2','C',true,1,0, now());
-- denúncias: F3 (gabarito, oficial 1), F5 (enunciado, oficial 1), F6 (outro, oficial 2)
insert into public.denuncias (user_id, questao_id, motivo, detalhe) values
  ('00000000-0000-0000-0000-0000000008f3','adm-of-1','gabarito_errado','o gabarito é A'),
  ('00000000-0000-0000-0000-0000000008f5','adm-of-1','enunciado_errado','falta uma palavra'),
  ('00000000-0000-0000-0000-0000000008f6','adm-of-2','outro','questão repetida');
select set_config('t.d1', (select id::text from public.denuncias where user_id = '00000000-0000-0000-0000-0000000008f3' and questao_id = 'adm-of-1'), true);

set local role authenticated;

-- ------------------------------------------------------------ estudante: 42501 em tudo
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000008f3', true);
do $$ declare s text; n int := 0; begin
  foreach s in array array[
    'select public.admin_denuncias()',
    'select public.admin_moderar_denuncia(' || current_setting('t.d1') || ', ''resolvida'', ''ok'')',
    'select public.admin_usuarios()',
    'select public.admin_definir_papel(''00000000-0000-0000-0000-0000000008f3'', ''admin'')',
    'select public.admin_auditoria()',
    'select public.admin_indicadores()'] loop
    begin execute s; raise exception 'FALHA: estudante executou %', s;
    exception when insufficient_privilege then n := n + 1; end;
  end loop;
  if (select papel from public.perfis where user_id = auth.uid()) <> 'estudante' then raise exception 'FALHA: estudante virou outro papel'; end if;
  raise notice 'ok  estudante recebe 42501 nas % RPCs administrativas', n;
end $$;

-- funções auxiliares internas não são chamáveis pelo navegador
do $$ begin
  begin perform public.admin_exigir(array['estudante']); raise exception 'FALHA: admin_exigir exposto';
  exception when insufficient_privilege then null; end;
  begin perform public.admin_papel_atual(); raise exception 'FALHA: admin_papel_atual exposto';
  exception when insufficient_privilege then null; end;
  raise notice 'ok  auxiliares internos sem execute para authenticated';
end $$;

-- ------------------------------------------------------------ suporte: só auditoria
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000008f4', true);
do $$ declare s text; begin
  foreach s in array array['select public.admin_denuncias()', 'select public.admin_usuarios()',
    'select public.admin_definir_papel(''00000000-0000-0000-0000-0000000008f4'', ''admin'')', 'select public.admin_indicadores()'] loop
    begin execute s; raise exception 'FALHA: suporte executou %', s;
    exception when insufficient_privilege then null; end;
  end loop;
  perform public.admin_auditoria();
  raise notice 'ok  suporte lê a auditoria e recebe 42501 no resto';
end $$;

-- ------------------------------------------------------------ moderador
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000008f2', true);
do $$ declare r jsonb; it jsonb; r2 jsonb; ids bigint[]; begin
  r := public.admin_denuncias('{"status":"aberta","motivo":"gabarito_errado"}');
  select jsonb_path_query_first(r->'itens', '$[*] ? (@.id == $id)', jsonb_build_object('id', current_setting('t.d1')::bigint)) into it;
  if it is null then raise exception 'FALHA: denúncia não aparece na fila %', r; end if;
  if it->'questao'->>'gab' <> 'B' or it->'questao'->>'enun' <> 'Enunciado admin 1' or (it->'questao'->'alts'->>'A') <> 'a' then
    raise exception 'FALHA: questão incompleta na fila %', it; end if;
  if it->>'autor_email' is not null or (r->>'pode_ver_email')::boolean then raise exception 'FALHA: moderador viu e-mail do autor'; end if;
  if (it->>'outras_denuncias')::int <> 1 then raise exception 'FALHA: outras_denuncias %', it->>'outras_denuncias'; end if;
  if exists (select 1 from jsonb_array_elements(r->'itens') e where e->>'motivo' <> 'gabarito_errado' or e->>'status' <> 'aberta') then
    raise exception 'FALHA: filtro de status/motivo ignorado'; end if;
  -- paginação por chave: limite 1, segue o cursor sem repetir
  r  := public.admin_denuncias('{"status":"aberta"}', null, 1);
  r2 := public.admin_denuncias('{"status":"aberta"}', r->>'proximo', 1);
  if jsonb_array_length(r->'itens') <> 1 or r->>'proximo' is null or (r2->'itens'->0->>'id')::bigint <= (r->'itens'->0->>'id')::bigint then
    raise exception 'FALHA: paginação da fila % / %', r, r2; end if;
  r2 := public.admin_denuncias('{"status":"aberta","ordem":"recentes"}', null, 100);
  select array_agg((e->>'id')::bigint) into ids from jsonb_array_elements(r2->'itens') e;
  if ids[1] < ids[array_length(ids, 1)] then raise exception 'FALHA: ordem recentes'; end if;
  begin perform public.admin_denuncias('{"status":"xyz"}'); raise exception 'FALHA: status inválido aceito';
  exception when invalid_parameter_value then null; end;
  raise notice 'ok  moderador vê a fila com filtros, paginação e gabarito, sem e-mails';
end $$;

do $$ declare d bigint := current_setting('t.d1')::bigint; r jsonb; begin
  r := public.admin_moderar_denuncia(d, 'em_analise', null);
  if r->>'status' <> 'em_analise' then raise exception 'FALHA: em análise %', r; end if;
  begin perform public.admin_moderar_denuncia(d, 'rejeitada', '  '); raise exception 'FALHA: rejeitou sem nota';
  exception when invalid_parameter_value then null; end;
  begin perform public.admin_moderar_denuncia(d, 'aberta', 'x'); raise exception 'FALHA: status aberta aceito';
  exception when invalid_parameter_value then null; end;
  begin perform public.admin_moderar_denuncia(d, 'resolvida', 'x', 'rascunho'); raise exception 'FALHA: situação rascunho aceita';
  exception when invalid_parameter_value then null; end;
  r := public.admin_moderar_denuncia(d, 'resolvida', 'Gabarito corrigido; questão anulada.', 'anulada');
  if r->>'status' <> 'resolvida' or r->>'situacao_questao' <> 'anulada' or r->>'resolvido_em' is null then
    raise exception 'FALHA: resolver %', r; end if;
  if (select resolvido_por from public.denuncias where id = d) <> '00000000-0000-0000-0000-0000000008f2' then
    raise exception 'FALHA: resolvido_por não registrado'; end if;
  -- histórico aparece na fila
  r := public.admin_denuncias(jsonb_build_object('questao_id', 'adm-of-1', 'status', 'resolvida'));
  if jsonb_array_length(r->'itens'->0->'historico') <> 3 then raise exception 'FALHA: histórico %', r->'itens'->0->'historico'; end if;
  raise notice 'ok  moderador põe em análise, resolve e marca a questão como anulada';
end $$;

do $$ declare s text; begin
  foreach s in array array['select public.admin_usuarios()', 'select public.admin_indicadores()', 'select public.admin_auditoria()',
    'select public.admin_definir_papel(''00000000-0000-0000-0000-0000000008f2'', ''admin'')',
    'select public.admin_definir_papel(''00000000-0000-0000-0000-0000000008f3'', ''moderador'')'] loop
    begin execute s; raise exception 'FALHA: moderador executou %', s;
    exception when insufficient_privilege then null; end;
  end loop;
  raise notice 'ok  moderador não troca papéis nem vê usuários, auditoria ou indicadores';
end $$;

-- rejeitar com nota; questão de usuário não tem situação alterada
do $$ declare d bigint; r jsonb; begin
  select id into d from public.denuncias where user_id = '00000000-0000-0000-0000-0000000008f6' and questao_id = 'adm-of-2';
  r := public.admin_moderar_denuncia(d, 'rejeitada', 'Não é repetida.');
  if r->>'status' <> 'rejeitada' or r->>'resposta' <> 'Não é repetida.' then raise exception 'FALHA: rejeitar %', r; end if;
  raise notice 'ok  rejeitar com nota';
end $$;

-- ------------------------------------------------------------ administrador
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000008f1', true);
do $$ declare r jsonb; r2 jsonb; u jsonb; begin
  r := public.admin_usuarios('adm-f5');
  if jsonb_array_length(r->'itens') <> 1 then raise exception 'FALHA: busca por e-mail %', r; end if;
  u := r->'itens'->0;
  if u->>'email' <> 'adm-f5-alvo@x' or u->>'papel' <> 'estudante' or (u->>'tentativas')::int <> 3
     or (u->>'questoes_respondidas')::int <> 2 or u->>'ultima_atividade' is null or u->>'criado_em' is null then
    raise exception 'FALHA: dados do usuário %', u; end if;
  -- curinga do LIKE é literal
  if jsonb_array_length(public.admin_usuarios('adm_f5')->'itens') <> 0 then raise exception 'FALHA: _ tratado como curinga'; end if;
  -- paginação por chave sem repetir
  r  := public.admin_usuarios('adm-f', null, 3);
  r2 := public.admin_usuarios('adm-f', r->>'proximo', 100);
  if jsonb_array_length(r->'itens') <> 3 or jsonb_array_length(r2->'itens') <> 5
     or exists (select 1 from jsonb_array_elements(r->'itens') a join jsonb_array_elements(r2->'itens') b on a->>'user_id' = b->>'user_id') then
    raise exception 'FALHA: paginação de usuários % / %', r, r2; end if;
  -- admin vê e-mail do autor da denúncia
  r := public.admin_denuncias('{"status":"aberta","motivo":"enunciado_errado"}');
  if not exists (select 1 from jsonb_array_elements(r->'itens') e where e->>'autor_email' = 'adm-f5-alvo@x') then
    raise exception 'FALHA: admin não vê o e-mail do autor'; end if;
  raise notice 'ok  admin lista e busca usuários (e-mail, papel, atividade, respostas) com paginação';
end $$;

do $$ declare r jsonb; begin
  r := public.admin_definir_papel('00000000-0000-0000-0000-0000000008f5', 'moderador');
  if not (r->>'alterado')::boolean or r->>'anterior' <> 'estudante' then raise exception 'FALHA: definir papel %', r; end if;
  r := public.admin_definir_papel('00000000-0000-0000-0000-0000000008f5', 'moderador');
  if (r->>'alterado')::boolean then raise exception 'FALHA: papel igual contou como alteração'; end if;
  begin perform public.admin_definir_papel('00000000-0000-0000-0000-0000000008f5', 'dono'); raise exception 'FALHA: papel inválido';
  exception when invalid_parameter_value then null; end;
  begin perform public.admin_definir_papel('00000000-0000-0000-0000-00000000ffff', 'editor'); raise exception 'FALHA: usuário inexistente';
  exception when no_data_found then null; end;
  -- último admin não pode ser rebaixado (nem por ele mesmo)
  begin perform public.admin_definir_papel('00000000-0000-0000-0000-0000000008f1', 'estudante'); raise exception 'FALHA: rebaixou o último admin';
  exception when raise_exception then
    if sqlerrm not like '%última conta de administrador%' then raise; end if;
  end;
  if (select papel from public.perfis where user_id = '00000000-0000-0000-0000-0000000008f1') <> 'admin' then raise exception 'FALHA: último admin perdeu o papel'; end if;
  -- com dois admins, um pode sair
  perform public.admin_definir_papel('00000000-0000-0000-0000-0000000008f6', 'admin');
  r := public.admin_definir_papel('00000000-0000-0000-0000-0000000008f6', 'editor');
  if r->>'papel' <> 'editor' then raise exception 'FALHA: rebaixar com outro admin %', r; end if;
  -- trocas registradas na auditoria (3 alterações: f5→moderador, f6→admin, f6→editor)
  if (select count(*) from public.logs_auditoria where acao = 'papel_alterado' and ator = auth.uid()
        and alvo in ('usuario:00000000-0000-0000-0000-0000000008f5','usuario:00000000-0000-0000-0000-0000000008f6')) <> 3 then
    raise exception 'FALHA: auditoria de papéis'; end if;
  if (select detalhes from public.logs_auditoria where acao = 'papel_alterado' and alvo = 'usuario:00000000-0000-0000-0000-0000000008f5')
       <> '{"papel":"moderador","papel_anterior":"estudante"}'::jsonb then raise exception 'FALHA: detalhes da auditoria'; end if;
  raise notice 'ok  admin troca papéis, não rebaixa o último admin e tudo fica auditado';
end $$;

-- o novo moderador já modera
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000008f5', true);
do $$ begin perform public.admin_denuncias(); raise notice 'ok  papel novo vale na hora (F5 moderador lê a fila)'; end $$;

-- ------------------------------------------------------------ auditoria (suporte)
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000008f4', true);
do $$ declare r jsonb; r2 jsonb; begin
  r := public.admin_auditoria('{"acao":"denuncia_moderada","ator_email":"adm-f2"}');
  if jsonb_array_length(r->'itens') <> 3 or exists (select 1 from jsonb_array_elements(r->'itens') e where e->>'ator_email' <> 'adm-f2-mod@x') then
    raise exception 'FALHA: filtro por ação e e-mail do ator %', r; end if;
  if not (r->'acoes') ? 'papel_alterado' then raise exception 'FALHA: lista de ações %', r->'acoes'; end if;
  if (select count(*) from public.logs_auditoria where acao = 'questao_situacao' and alvo = 'questao:adm-of-1'
        and detalhes->>'situacao' = 'anulada' and detalhes->>'situacao_anterior' = 'ativa') <> 1 then
    raise exception 'FALHA: auditoria da situação da questão'; end if;
  r  := public.admin_auditoria('{"ator_email":"adm-f"}', null, 2);
  r2 := public.admin_auditoria('{"ator_email":"adm-f"}', r->>'proximo', 100);
  if jsonb_array_length(r->'itens') <> 2 or (r2->'itens'->0->>'id')::bigint >= (r->'itens'->1->>'id')::bigint then
    raise exception 'FALHA: paginação da auditoria'; end if;
  r := public.admin_auditoria(jsonb_build_object('ator_email', 'adm-f', 'de', to_char(now() + interval '2 days', 'YYYY-MM-DD')));
  if jsonb_array_length(r->'itens') <> 0 then raise exception 'FALHA: filtro de período (de)'; end if;
  r := public.admin_auditoria(jsonb_build_object('ator_email', 'adm-f', 'ate', to_char(now(), 'YYYY-MM-DD')));
  if jsonb_array_length(r->'itens') = 0 then raise exception 'FALHA: filtro de período (até inclui o dia)'; end if;
  raise notice 'ok  auditoria filtra por ação, e-mail do ator e período, com paginação';
end $$;

-- ------------------------------------------------------------ indicadores
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000008f1', true);
do $$ declare b jsonb := current_setting('t.base')::jsonb; r jsonb; hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  d jsonb; dif text := ''; k text; esperado int;
begin
  r := public.admin_indicadores();
  foreach k in array array['usuarios_total:4','novos_7d:2','novos_30d:3','ativos_7d:1','ativos_30d:2',
                           'denuncias_abertas:1','denuncias_em_analise:0'] loop
    esperado := split_part(k, ':', 2)::int;
    if (r->>split_part(k, ':', 1))::int - (b->>split_part(k, ':', 1))::int <> esperado then
      dif := dif || format(' %s: %s → %s (esperado +%s)', split_part(k, ':', 1), b->>split_part(k, ':', 1), r->>split_part(k, ':', 1), esperado);
    end if;
  end loop;
  if dif <> '' then raise exception 'FALHA: indicadores%', dif; end if;
  if jsonb_array_length(r->'respostas_por_dia') <> 30 then raise exception 'FALHA: 30 dias'; end if;
  if (r->'respostas_por_dia'->29->>'dia')::date <> hoje then raise exception 'FALHA: último dia não é hoje'; end if;
  if (r->'respostas_por_dia'->29->>'respostas')::int - (b->'respostas_por_dia'->29->>'respostas')::int <> 3 then
    raise exception 'FALHA: respostas de hoje %', r->'respostas_por_dia'->29; end if;
  if (r->'respostas_por_dia'->19->>'dia')::date <> hoje - 10
     or (r->'respostas_por_dia'->19->>'respostas')::int - (b->'respostas_por_dia'->19->>'respostas')::int <> 2 then
    raise exception 'FALHA: respostas de 10 dias atrás %', r->'respostas_por_dia'->19; end if;
  raise notice 'ok  indicadores contam usuários, novos, ativos, respostas por dia e denúncias abertas';
end $$;

-- ------------------------------------------------------------ anônimo
reset role;
set local role anon;
do $$ begin
  begin perform public.admin_indicadores(); raise exception 'FALHA: anônimo executou admin_indicadores';
  exception when insufficient_privilege then null; end;
  begin perform public.admin_usuarios(); raise exception 'FALHA: anônimo executou admin_usuarios';
  exception when insufficient_privilege then null; end;
  raise notice 'ok  anônimo sem execute nas RPCs administrativas';
end $$;
reset role;

-- grants: nenhuma RPC admin para public/anon
do $$ declare f text; begin
  foreach f in array array['admin_denuncias(jsonb,text,int)','admin_moderar_denuncia(bigint,text,text,text)',
    'admin_usuarios(text,text,int)','admin_definir_papel(uuid,text)','admin_auditoria(jsonb,text,int)','admin_indicadores()'] loop
    if has_function_privilege('anon', 'public.' || f, 'execute') then raise exception 'FALHA: anon executa %', f; end if;
    if not has_function_privilege('authenticated', 'public.' || f, 'execute') then raise exception 'FALHA: authenticated sem execute em %', f; end if;
  end loop;
  raise notice 'ok  grants: só authenticated (checagem de papel dentro)';
end $$;


-- trava compartilhada: troca de papel e exclusão de conta de admin usam a mesma chave
do $$ begin
  if (select prosrc from pg_proc where proname = 'admin_definir_papel') not like '%hashtext(''excluir_admin'')%'
     or (select prosrc from pg_proc where proname = 'excluir_minha_conta') not like '%hashtext(''excluir_admin'')%' then
    raise exception 'FALHA: admin_definir_papel e excluir_minha_conta devem usar a mesma trava';
  end if;
  raise notice 'ok  troca de papel e exclusão de admin compartilham a trava excluir_admin';
end $$;
rollback;
