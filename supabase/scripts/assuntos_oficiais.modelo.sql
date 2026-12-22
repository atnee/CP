-- =====================================================================
-- Migração 0022 — assuntos das questões oficiais (conteúdo da 0018)
-- ARQUIVO GERADO: edite dados/assuntos.json (dados) ou
-- supabase/scripts/assuntos_oficiais.modelo.sql (lógica) e rode
-- python3 supabase/scripts/gerar_assuntos.py
--
-- Cria os assuntos e classifica as questões oficiais que ainda não têm nenhum.
--   * A matéria é achada pelo nome, com os apelidos: vale também se já foi
--     renomeada ou mesclada. Assunto de mesmo nome no mesmo lugar é aproveitado.
--   * Questão que já tem assunto, que mudou de matéria ou que não está no banco
--     é pulada, sem erro.
--   * Só classifica uma vez: o marcador "assuntos_oficiais" em configuracoes (não
--     pública) impede que rodar de novo traga de volta o que a equipe retirou.
--     Ele guarda as questões que faltavam no banco; só essas entram depois.
--   * Banco sem as questões (ou nada para classificar): nada é feito nem marcado.
-- Depois de carregar mais questões:  select public.aplicar_assuntos_oficiais();
-- Para forçar (classifica de novo as que estão SEM nenhum assunto, inclusive as
-- que a equipe esvaziou):            select public.aplicar_assuntos_oficiais(true);
-- =====================================================================

-- caminho = "Pai > Filho"; ids separados por espaço. Interna.
create or replace function public.assuntos_oficiais_dados()
returns table (area text, materia text, caminho text, ids text)
language sql immutable set search_path = '' as $dados$ values
{{DADOS}}
$dados$;
revoke all on function public.assuntos_oficiais_dados() from public, anon, authenticated;

-- Interna: só o dono do banco (SQL Editor) executa.
create or replace function public.aplicar_assuntos_oficiais(p_forcar boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_marca jsonb; v_livres text[]; v_ausentes text[]; v_r record; v_nome text; v_meus text[];
  v_disc int; v_pai int; v_id int; v_n int; v_criados int := 0; v_vinc int := 0; v_res jsonb;
begin
  perform public.taxo_travar();
  select c.valor into v_marca from public.configuracoes c where c.chave = 'assuntos_oficiais';

  -- as que faltam no banco
  select coalesce(array_agg(distinct i.id order by i.id), '{}') into v_ausentes
    from public.assuntos_oficiais_dados() d cross join lateral pg_catalog.string_to_table(d.ids, ' ') i(id)
   where not exists (select 1 from public.questoes q where q.id = i.id and q.dono is null);
  -- as que podem receber assunto: lista fechada ANTES de gravar, senão o 1º assunto impediria o 2º
  select coalesce(array_agg(distinct q.id), '{}') into v_livres
    from public.assuntos_oficiais_dados() d cross join lateral pg_catalog.string_to_table(d.ids, ' ') i(id)
    join public.questoes q on q.id = i.id and q.dono is null
   where q.disciplina_id = public.taxo_disciplina(d.area, d.materia)
     and not exists (select 1 from public.questao_assuntos qa where qa.questao_id = q.id)
     and (v_marca is null or coalesce(p_forcar, false) or coalesce(v_marca -> 'pendentes', '[]'::jsonb) ? q.id);

  for v_r in select d.* from public.assuntos_oficiais_dados() d loop
    select array_agg(i.id) into v_meus from pg_catalog.string_to_table(v_r.ids, ' ') i(id) where i.id = any (v_livres);
    continue when v_meus is null;   -- não cria assunto que ficaria sem questão
    v_disc := public.taxo_disciplina(v_r.area, v_r.materia);
    v_pai := null;
    foreach v_nome in array pg_catalog.string_to_array(v_r.caminho, ' > ') loop
      select a.id into v_id from public.assuntos a
       where a.disciplina_id = v_disc and a.pai_id is not distinct from v_pai and a.nome_norm = public.taxo_norm(v_nome);
      if not found then
        insert into public.assuntos (disciplina_id, pai_id, nome) values (v_disc, v_pai, v_nome) returning id into v_id;
        v_criados := v_criados + 1;
      end if;
      v_pai := v_id;
    end loop;
    insert into public.questao_assuntos (questao_id, assunto_id) select m.id, v_id from unnest(v_meus) m(id) on conflict do nothing;
    get diagnostics v_n = row_count;
    v_vinc := v_vinc + v_n;
  end loop;

  select jsonb_build_object(
    'classificadas_agora', cardinality(v_livres), 'assuntos_criados', v_criados, 'vinculos_criados', v_vinc,
    'fora_do_banco', cardinality(v_ausentes),
    'com_assunto', count(*) filter (where x.tem), 'sem_assunto', count(*) filter (where not x.tem),
    'situacao', case when count(*) = 0 then 'Nenhuma questão oficial no banco: carregue as questões e rode de novo.'
                     when cardinality(v_livres) > 0 then 'Aplicada.'
                     when v_marca is not null then 'Já tinha sido aplicada: nada mudou.'
                     else 'Nenhuma questão para classificar.' end)
    into v_res
    from (select distinct q.id, exists (select 1 from public.questao_assuntos qa where qa.questao_id = q.id) as tem
            from public.assuntos_oficiais_dados() d cross join lateral pg_catalog.string_to_table(d.ids, ' ') i(id)
            join public.questoes q on q.id = i.id and q.dono is null) x;

  -- sem marcador e sem nada classificado, não marca: dá para rodar de novo depois
  if v_marca is not null or cardinality(v_livres) > 0 then
    -- pendente que entrou no banco sai da lista; questão já tratada nunca volta para ela
    insert into public.configuracoes (chave, valor, publica, descricao)
    values ('assuntos_oficiais', jsonb_build_object('aplicada_em', now(), 'pendentes', to_jsonb(v_ausentes)), false,
            'Classificação das questões oficiais por assunto já aplicada (migração 0022). "pendentes" = questões que faltavam no banco.')
    on conflict (chave) do update set atualizado_em = now(),
      valor = configuracoes.valor || jsonb_build_object('pendentes', coalesce(
        (select jsonb_agg(p.id order by p.id) from pg_catalog.jsonb_array_elements_text(coalesce(configuracoes.valor -> 'pendentes', '[]'::jsonb)) p(id)
          where p.id = any (v_ausentes)), '[]'::jsonb));
  end if;
  if cardinality(v_livres) > 0 then
    perform public.registrar_auditoria('assuntos_oficiais_aplicados', 'migracao:0022', v_res || jsonb_build_object('forcado', coalesce(p_forcar, false)));
  end if;
  return v_res;
end $$;
revoke all on function public.aplicar_assuntos_oficiais(boolean) from public, anon, authenticated;

-- aplica e mostra o resumo ("com_assunto" = total classificado)
select r.* from public.aplicar_assuntos_oficiais() a(j)
  cross join lateral jsonb_to_record(a.j) as r(situacao text, com_assunto int, sem_assunto int, fora_do_banco int,
                                               classificadas_agora int, assuntos_criados int, vinculos_criados int);
