-- Migração 0022 (assuntos das questões oficiais), com as 611 questões reais
-- (02_ e 03_questoes_*.sql): banco vazio, carga em partes, tudo classificado,
-- filtros, matéria renomeada/mesclada, trabalho manual preservado, reexecução.
-- Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000021a1','ao1@x'),
  ('00000000-0000-0000-0000-0000000021a9','aoadm@x') on conflict do nothing;
insert into public.perfis (user_id) select id from auth.users where email in ('ao1@x','aoadm@x') on conflict do nothing;
update public.perfis set papel = 'admin' where user_id = '00000000-0000-0000-0000-0000000021a9';
-- começa sem oficiais: outros testes deixam questões de exemplo, uma com id real
delete from public.questoes where dono is null;
create temporary view esperado as
  select d.area, d.materia, d.caminho, i.id from public.assuntos_oficiais_dados() d cross join lateral string_to_table(d.ids, ' ') i(id);
create temporary view caminhos as
  with recursive r(id, disciplina_id, caminho) as (
    select id, disciplina_id, nome from public.assuntos where pai_id is null
    union all select a.id, a.disciplina_id, r.caminho || ' > ' || a.nome from public.assuntos a join r on a.pai_id = r.id)
  select * from r;
create temporary view obtido as
  select c.caminho, qa.questao_id as id, c.disciplina_id from public.questao_assuntos qa join caminhos c on c.id = qa.assunto_id;

-- ------------------------------------------------------------ 1) permissões e banco vazio
do $$ declare r jsonb; begin
  if has_function_privilege('anon', 'public.aplicar_assuntos_oficiais(boolean)', 'execute') or has_function_privilege('authenticated', 'public.aplicar_assuntos_oficiais(boolean)', 'execute')
     or has_function_privilege('anon', 'public.assuntos_oficiais_dados()', 'execute') or has_function_privilege('authenticated', 'public.assuntos_oficiais_dados()', 'execute') then
    raise exception 'FALHA: função interna exposta';
  end if;
  r := public.aplicar_assuntos_oficiais();
  if (r ->> 'fora_do_banco')::int <> 611 or (r ->> 'com_assunto')::int <> 0 then raise exception 'FALHA: banco vazio: %', r; end if;
  if exists (select 1 from public.configuracoes where chave = 'assuntos_oficiais') then raise exception 'FALHA: banco vazio foi marcado'; end if;
  if exists (select 1 from public.assuntos) or exists (select 1 from public.logs_auditoria where acao = 'assuntos_oficiais_aplicados') then raise exception 'FALHA: banco vazio criou algo'; end if;
  raise notice 'ok  funções internas fechadas; banco sem questões não cria nem marca nada';
end $$;

-- ------------------------------------------------------------ 2) carga em partes
savepoint partes;
\ir ../02_questoes_parte1.sql
do $$ declare r jsonb; n int := (select count(*) from public.questoes where dono is null); begin
  r := public.aplicar_assuntos_oficiais();
  if n not between 1 and 610 or (r ->> 'classificadas_agora')::int <> n or (r ->> 'fora_do_banco')::int <> 611 - n then raise exception 'FALHA: parte 1 (% questões): %', n, r; end if;
  if (select jsonb_array_length(valor -> 'pendentes') from public.configuracoes where chave = 'assuntos_oficiais') <> 611 - n then raise exception 'FALHA: pendentes'; end if;
  delete from public.questao_assuntos where questao_id = 'fgv-oab-2026-dir-1';   -- a equipe retirou
end $$;
\ir ../03_questoes_parte2.sql
do $$ declare r jsonb; begin
  r := public.aplicar_assuntos_oficiais();
  if (r ->> 'com_assunto')::int <> 610 or (r ->> 'sem_assunto')::int <> 1 or (r ->> 'fora_do_banco')::int <> 0 then raise exception 'FALHA: parte 2: %', r; end if;
  if exists (select 1 from public.questao_assuntos where questao_id = 'fgv-oab-2026-dir-1') then raise exception 'FALHA: recolocou o que a equipe retirou'; end if;
  if (select valor -> 'pendentes' from public.configuracoes where chave = 'assuntos_oficiais') <> '[]' then raise exception 'FALHA: pendentes não esvaziou'; end if;
  raise notice 'ok  carga em partes: a segunda parte entra depois e o que a equipe retirou não volta';
end $$;
rollback to partes;

-- ------------------------------------------------------------ 3) as 611 e os filtros
\ir ../02_questoes_parte1.sql
\ir ../03_questoes_parte2.sql
savepoint carregadas;
\ir ../migrations/20261218000022_assuntos_oficiais.sql
do $$ begin
  if (select count(*) from public.questoes where dono is null) <> 611 or (select count(distinct questao_id) from public.questao_assuntos) <> 611 then raise exception 'FALHA: nem todas as 611 têm assunto'; end if;
  if exists ((select caminho, id from esperado except select caminho, id from obtido) union all (select caminho, id from obtido except select caminho, id from esperado)) then raise exception 'FALHA: vínculos diferentes da fonte'; end if;
  if exists (select 1 from public.questao_assuntos group by questao_id having count(*) > 2) then raise exception 'FALHA: mais de 2 assuntos'; end if;
  if exists (select 1 from esperado e join public.questoes q using (id) where q.area <> e.area or q.materia <> e.materia) then raise exception 'FALHA: assunto em matéria errada'; end if;
  if (select count(*) from public.logs_auditoria where acao = 'assuntos_oficiais_aplicados' and (detalhes ->> 'classificadas_agora')::int = 611) <> 1 then raise exception 'FALHA: auditoria'; end if;
  if (select publica from public.configuracoes where chave = 'assuntos_oficiais') or public.configuracoes_publicas()::text like '%assuntos_oficiais%' then raise exception 'FALHA: marcador público'; end if;
  raise notice 'ok  611 questões classificadas como na fonte, auditoria registrada, marcador não público';
end $$;
create temporary table achadas (assunto int, id text);
create temporary table filtros (id int, total int, pai_id int, area text, materia text);
grant all on achadas, filtros to authenticated;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000021a1';
insert into filtros select id, total, pai_id, area, materia from public.assuntos_filtros();
do $$ declare a record; c text; r record; n int; begin
  for a in select * from filtros loop
    c := null;
    loop
      n := 0;
      for r in select * from public.buscar_questoes(jsonb_build_object('assunto', a.id::text, 'area', a.area, 'materia', a.materia), c, 50) loop
        if r.gab is not null then raise exception 'FALHA: gabarito de % para quem não respondeu', r.id; end if;
        insert into achadas values (a.id, r.id); c := r.proximo_cursor; n := n + 1;
      end loop;
      exit when n < 50;
    end loop;
    if (select count(*) from achadas where assunto = a.id) <> a.total or public.contar_questoes(jsonb_build_object('assunto', a.id::text)) <> a.total then raise exception 'FALHA: total do assunto %', a.id; end if;
  end loop;
end $$;
reset role;
do $$ begin
  if (select count(*) from filtros) <> (select count(*) from public.assuntos) then raise exception 'FALHA: assunto sem questão no filtro'; end if;
  if (select count(distinct id) from achadas) <> 611 then raise exception 'FALHA: a busca não alcança as 611'; end if;
  -- cada assunto devolve as suas e as dos subassuntos, e só elas
  if exists (select 1 from caminhos c where
       (select array_agg(distinct x.id order by x.id) from achadas x where x.assunto = c.id) is distinct from
       (select array_agg(distinct o.id order by o.id) from obtido o where o.disciplina_id = c.disciplina_id and (o.caminho = c.caminho or starts_with(o.caminho, c.caminho || ' > ')))) then
    raise exception 'FALHA: busca por assunto'; end if;
  raise notice 'ok  assuntos_filtros, buscar_questoes e contar_questoes batem em todos os % assuntos (pai inclui filhos, sem gabarito)', (select count(*) from filtros);
end $$;

-- ------------------------------------------------------------ 4) rodar de novo e forçar
do $$ declare r jsonb; m jsonb; begin
  delete from public.questao_assuntos where questao_id = 'fgv-oab-2026-dir-2';
  delete from public.questao_assuntos where questao_id = 'fgv-oab-2026-dir-15' and assunto_id = (select id from caminhos where caminho = 'Organização do Estado');
  select valor into m from public.configuracoes where chave = 'assuntos_oficiais';
  r := public.aplicar_assuntos_oficiais();
  if (r ->> 'vinculos_criados')::int <> 0 or (r ->> 'sem_assunto')::int <> 1 or r ->> 'situacao' not like 'Já tinha sido aplicada%' then raise exception 'FALHA: reexecução: %', r; end if;
  if (select valor from public.configuracoes where chave = 'assuntos_oficiais') <> m or (select count(*) from public.logs_auditoria where acao = 'assuntos_oficiais_aplicados') <> 1 then raise exception 'FALHA: reexecução gravou algo'; end if;
  r := public.aplicar_assuntos_oficiais(true);
  if (r ->> 'classificadas_agora')::int <> 1 or (r ->> 'com_assunto')::int <> 611 or (r ->> 'assuntos_criados')::int <> 0 then raise exception 'FALHA: forçar: %', r; end if;
  if (select count(*) from public.questao_assuntos where questao_id = 'fgv-oab-2026-dir-15') <> 1 then raise exception 'FALHA: forçar mexeu em questão que já tinha assunto'; end if;
  raise notice 'ok  rodar de novo não muda nada; forçar só preenche as que estão sem nenhum assunto';
end $$;
rollback to carregadas;

-- ------------------------------------------------------------ 5) o que a equipe já tinha feito
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000021a9';
do $$ declare penal int; tele int; circ int; civil int; a int; begin
  select id into penal from public.disciplinas where nome = 'Direito Penal';
  select id into tele from public.disciplinas where nome = 'Telecomunicações';
  select id into circ from public.disciplinas where nome = 'Circuitos elétricos';
  select id into civil from public.disciplinas where nome = 'Direito Civil';
  perform public.admin_salvar_disciplina(penal, null, 'Penal e Execução');
  perform public.admin_mesclar_disciplinas(tele, circ);
  perform public.admin_salvar_assunto(null, civil, null, 'CONTRATOS');                -- mesma pasta, outra grafia
  a := (public.admin_salvar_assunto(null, civil, null, 'Obrigações da equipe') ->> 'id')::int;
  perform public.admin_classificar_questoes(array['fgv-tjmt-2024-dir-54'], a);        -- classificação manual
end $$;
reset role;
update public.questoes set materia = 'Direito Empresarial' where id = 'fgv-oab-2026-dir-39';     -- mudou de matéria
delete from public.questoes where id = 'fgv-oab-2026-dir-38';                                     -- não está no banco
\ir ../migrations/20261218000022_assuntos_oficiais.sql
do $$ declare m jsonb; begin
  if (select count(distinct o.id) from obtido o join public.disciplinas d on d.id = o.disciplina_id where d.nome = 'Penal e Execução') <> 34 then raise exception 'FALHA: matéria renomeada'; end if;
  if (select count(*) from obtido o join public.disciplinas d on d.id = o.disciplina_id where d.nome = 'Circuitos elétricos' and o.id in ('ceb-cnj-2024-eng-65', 'ceb-justia-2024-eng-85')) <> 2 then raise exception 'FALHA: matéria mesclada'; end if;
  if exists (select 1 from public.disciplinas d where d.mesclada_em is not null and exists (select 1 from public.assuntos a where a.disciplina_id = d.id)) then raise exception 'FALHA: assunto na matéria que foi mesclada'; end if;
  if (select array_agg(caminho) from obtido where id = 'fgv-tjmt-2024-dir-54') <> array['Obrigações da equipe'] then raise exception 'FALHA: classificação manual alterada'; end if;
  if (select count(*) from public.assuntos where nome_norm = 'contratos') <> 1 or (select count(*) from obtido where caminho = 'CONTRATOS') <> 4 then raise exception 'FALHA: assunto existente não aproveitado'; end if;
  if exists (select 1 from public.questao_assuntos where questao_id = 'fgv-oab-2026-dir-39') then raise exception 'FALHA: matéria trocada classificada'; end if;
  if (select count(distinct questao_id) from public.questao_assuntos) <> 609 then raise exception 'FALHA: total %', (select count(distinct questao_id) from public.questao_assuntos); end if;
  select valor -> 'pendentes' into m from public.configuracoes where chave = 'assuntos_oficiais';
  if m <> '["fgv-oab-2026-dir-38"]' then raise exception 'FALHA: pendentes %', m; end if;
  raise notice 'ok  matéria renomeada/mesclada, assunto existente aproveitado, manual intacta; ausente e matéria trocada puladas';
end $$;
rollback;
