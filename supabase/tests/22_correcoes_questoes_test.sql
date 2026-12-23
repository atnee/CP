-- Migração 0023 (correções nas questões oficiais) com as 611 questões reais.
-- Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
delete from public.questoes where dono is null;
delete from public.questoes_edicao;
delete from public.configuracoes where chave = 'assuntos_oficiais';
\ir ../02_questoes_parte1.sql
\ir ../03_questoes_parte2.sql
select public.aplicar_assuntos_oficiais() \g /dev/null
-- a equipe já mexeu em duas: não pode ser desfeito
update public.questoes set enun = 'Texto da equipe' where id = 'ceb-justia-2024-eng-116';
update public.questoes set obs = 'Comentário da equipe' where id = 'fgv-tjmt-2024-eng-69';
create temporary table antes as select id, gab, tipo, situacao, enun, alts, materia, img from public.questoes where dono is null;

do $$ declare r jsonb; n int; begin
  if has_function_privilege('authenticated', 'public.aplicar_correcoes_oficiais()', 'execute') or has_function_privilege('anon', 'public.correcoes_oficiais_dados()', 'execute') then raise exception 'FALHA: função interna exposta'; end if;
  r := public.aplicar_correcoes_oficiais();
  -- 44 na lista; as 2 mexidas pela equipe ficam (cada uma só tinha aquela correção)
  if (r ->> 'na_lista')::int <> 44 or (r ->> 'corrigidas_agora')::int <> 42 or (r ->> 'fora_do_banco')::int <> 0 then raise exception 'FALHA: resumo %', r; end if;
  if (select enun from public.questoes where id = 'ceb-justia-2024-eng-116') <> 'Texto da equipe' or (select obs from public.questoes where id = 'fgv-tjmt-2024-eng-69') <> 'Comentário da equipe' then raise exception 'FALHA: desfez trabalho da equipe'; end if;
  if exists (select 1 from antes a join public.questoes q using (id) where a.gab <> q.gab or a.tipo <> q.tipo or a.img <> q.img) then raise exception 'FALHA: mudou gabarito, tipo ou figura'; end if;
  select count(*) into n from antes a join public.questoes q using (id)
   where (a.enun, a.alts, a.materia, a.situacao) is distinct from (q.enun, q.alts, q.materia, q.situacao) and not exists (select 1 from public.correcoes_oficiais_dados() c where c.id = a.id);
  if n > 0 then raise exception 'FALHA: % fora da lista', n; end if;
  if exists (select 1 from public.questoes q where q.dono is null and (q.enun || coalesce(q.alts::text, '')) ~ '[\uE000-\uF8FF]') then raise exception 'FALHA: sobrou símbolo trocado'; end if;
  if (select enun from public.questoes where id = 'ceb-justia-2024-eng-115') not like '%associa-se ao processo psicológico%identidades coletivas.' then raise exception 'FALHA: 115'; end if;
  if (select (select string_agg(k, '' order by k) from jsonb_object_keys(alts) k) || (alts ->> 'B' like '%de ofício.') || (alts ->> 'C' like 'O juiz não tem%') from public.questoes where id = 'fgv-tjmt-2024-dir-63') <> 'ABCDEtruetrue' then raise exception 'FALHA: alternativa C'; end if;
  if (select situacao from public.questoes where id = 'fgv-tjmt-2024-dir-52') <> 'anulada' then raise exception 'FALHA: anulada'; end if;
  if exists (select 1 from public.correcoes_oficiais_dados() c join public.questoes q on q.id = c.id where c.campo = 'materia' and q.materia <> c.para)
     or exists (select 1 from public.correcoes_oficiais_dados() c where c.campo = 'assunto' and (select array_agg(a.nome) from public.questao_assuntos qa join public.assuntos a on a.id = qa.assunto_id where qa.questao_id = c.id) is distinct from array[c.para]) then raise exception 'FALHA: matéria ou assunto'; end if;
  -- origem, licença e figuras não vêm nos arquivos 02 e 03
  if exists (select 1 from public.questoes q where q.dono is null and exists (select 1 from jsonb_array_elements(public.questao_preparar(public.questao_dados(q)) -> 'erros') e where e ->> 'campo' not in ('origem', 'licenca', 'img')) and q.id in (select c.id from public.correcoes_oficiais_dados() c)) then raise exception 'FALHA: questão com pendência'; end if;
  if (select count(distinct alvo) from public.logs_auditoria where detalhes ->> 'origem' = 'migracao:0023') <> 42 then raise exception 'FALHA: auditoria'; end if;
  raise notice 'ok  42 corrigidas, gabaritos intactos, trabalho da equipe preservado, auditoria registrada';
  r := public.aplicar_correcoes_oficiais();
  if (r ->> 'corrigidas_agora')::int <> 0 then raise exception 'FALHA: segunda vez %', r; end if;
  -- o que a equipe desfizer depois não volta
  update public.questoes set situacao = 'ativa' where id = 'fgv-tjmt-2024-dir-52';
  perform public.aplicar_correcoes_oficiais();
  if (select situacao from public.questoes where id = 'fgv-tjmt-2024-dir-52') <> 'ativa' then raise exception 'FALHA: anulou de novo'; end if;
  raise notice 'ok  rodar de novo não muda nada';
end $$;
rollback;
