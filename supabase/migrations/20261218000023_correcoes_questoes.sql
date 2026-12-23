-- =====================================================================
-- Fase 2 · Sprint 8 · Migração 0023 — correções nas questões oficiais
-- Rodar DEPOIS da 0019 e da 0022. Pode rodar de novo: o que já foi corrigido fica.
--
-- Cada correção foi conferida com o PDF da prova e com o gabarito definitivo
-- publicado pela banca. O que faz:
--  1. Texto: enunciados cortados, alternativa C que estava dentro da B, hífens
--     perdidos na quebra de linha e símbolos trocados (Ω, π, µ, ° etc.).
--  2. Matéria e assunto de 9 questões que estavam na matéria errada.
--  3. fgv-tjmt-2024-dir-52: anulada pela FGV no segundo gabarito definitivo.
--  4. Comentário em 2 questões cujo gabarito oficial não bate com a conta.
--
-- Nenhum gabarito muda, e respostas e histórico dos alunos não são tocados.
-- Só corrige o que ainda tem o erro original; o que a equipe já alterou no painel
-- é respeitado. Cada questão mexida vai para a auditoria e fica marcada como
-- editada, para uma nova carga das oficiais não trazer o erro de volta.
-- Num banco novo, depois de carregar as oficiais e classificar os assuntos:
--   select public.aplicar_correcoes_oficiais();
-- =====================================================================

-- campo: enun, letra da alternativa (troca do trecho "de" por "para"), +letra
-- (alternativa que faltava), materia, assunto ("de" = a matéria), situacao, obs.
create or replace function public.correcoes_oficiais_dados()
returns table (id text, campo text, de text, para text)
language sql immutable set search_path = '' as $dados$ values
  ('ceb-justia-2024-eng-115', 'enun', 'O autoconhecimento, como competência interpessoal, associa-s inconsciente de sua própria natureza, experimentando a diferen', 'O autoconhecimento, como competência interpessoal, associa-se ao processo psicológico no qual o ego se torna progressivamente inconsciente de sua própria natureza, experimentando a diferenciação de suas identidades coletivas.'),
  ('ceb-justia-2024-eng-116', 'enun', 'O viés de autoconveniência ocorre, por exemplo, quando o co os erros e as falhas do trabalho.', 'O viés de autoconveniência ocorre, por exemplo, quando o colaborador atribui a si mesmo tanto os sucessos e os acertos quanto os erros e as falhas do trabalho.'),
  ('ceb-justia-2024-eng-117', 'enun', 'No campo da inteligência emocional, a autogestão correlacion como com o controle da raiva e de possíveis comportamentos a', 'No campo da inteligência emocional, a autogestão correlaciona-se com o desenvolvimento de maior tolerância à frustração, bem como com o controle da raiva e de possíveis comportamentos agressivos.'),
  ('ceb-justia-2024-eng-118', 'enun', 'No âmbito do gerenciamento de conflitos, o denominado etnoc recorre a seus valores culturais como parâmetros para resolver são diferentes dos seus.', 'No âmbito do gerenciamento de conflitos, o denominado etnocentrismo acontece quando um colaborador de determinada cultura recorre a seus valores culturais como parâmetros para resolver um conflito em um ambiente de trabalho cujos padrões culturais são diferentes dos seus.'),
  ('ceb-justia-2024-eng-119', 'enun', 'O estilo de transigência no gerenciamento de conflitos é apr importantes ou quando os componentes têm igual poder e ambo', 'O estilo de transigência no gerenciamento de conflitos é apropriado quando os objetivos de ambos os lados são igualmente importantes ou quando os componentes têm igual poder e ambos os lados querem reduzir as diferenças.'),
  ('ceb-justia-2024-eng-120', 'enun', 'A abordagem estrutural no gerenciamento de conflitos abarca partes envolvidas.', 'A abordagem estrutural no gerenciamento de conflitos abarca as fases de desativação, confrontação direta e colaboração entre as partes envolvidas.'),
  ('ceb-justia-2024-eng-61', 'enun', 'v = −6 V o', 'vo = −6 V'),
  ('fgv-oab-2026-dir-11', 'enun', 'tornandose', 'tornando-se'),
  ('fgv-oab-2026-dir-49', 'enun', 'implementála', 'implementá-la'),
  ('fgv-amazul-2025-eng-34', 'B', 'encontrase', 'encontra-se'),
  ('fgv-amazul-2025-eng-50', 'B', 'failsafe', 'fail-safe'),
  ('fgv-tjmt-2024-eng-57', 'enun', 'estrelatriângulo', 'estrela-triângulo'),
  ('fgv-tjmt-2024-eng-65', 'enun', 'curtocircuito', 'curto-circuito'),
  ('fgv-tjmt-2024-dir-40', 'enun', 'públicoprivada', 'público-privada'),
  ('fgv-tjmt-2024-dir-42', 'enun', 'excluemse', 'excluem-se'),
  ('fgv-oab46-2026-dir-4', 'enun', 'representálo', 'representá-lo'),
  ('fgv-oab46-2026-dir-35', 'C', 'usuáriopagador', 'usuário-pagador'),
  ('fgv-oab46-2026-dir-37', 'enun', 'casouse', 'casou-se'),
  ('fgv-oab46-2026-dir-42', 'enun', 'tornouse', 'tornou-se'),
  ('fgv-oab44-2025-dir-9', 'A', 'isentarse', 'isentar-se'),
  ('fgv-oab44-2025-dir-15', 'enun', 'jurídicoconstitucional', 'jurídico-constitucional'),
  ('fgv-oab44-2025-dir-19', 'enun', 'viceprefeito', 'vice-prefeito'),
  ('fgv-amazul-2025-eng-34', 'enun', E'\uF074', 'τ'),
  ('fgv-amazul-2025-eng-34', 'A', E'\uF02E', '.'),
  ('fgv-amazul-2025-eng-34', 'A', E'\uF074', 'τ'),
  ('fgv-amazul-2025-eng-34', 'B', E'\uF02C', ','),
  ('fgv-amazul-2025-eng-34', 'B', E'\uF034', '4'),
  ('fgv-amazul-2025-eng-34', 'B', E'\uF074', 'τ'),
  ('fgv-amazul-2025-eng-34', 'C', E'\uF02C', ','),
  ('fgv-amazul-2025-eng-34', 'C', E'\uF074', 'τ'),
  ('fgv-amazul-2025-eng-51', 'enun', E'\uF062', 'β'),
  ('fgv-amazul-2025-eng-51', 'A', E'\uF057', 'Ω'),
  ('fgv-amazul-2025-eng-51', 'B', E'\uF057', 'Ω'),
  ('fgv-amazul-2025-eng-51', 'C', E'\uF057', 'Ω'),
  ('fgv-amazul-2025-eng-51', 'D', E'\uF057', 'Ω'),
  ('fgv-amazul-2025-eng-51', 'E', E'\uF057', 'Ω'),
  ('fgv-tjmt-2024-eng-51', 'enun', E'\uF02C', ','),
  ('fgv-tjmt-2024-eng-51', 'enun', E'\uF057', 'Ω'),
  ('fgv-tjmt-2024-eng-52', 'enun', E'\uF044', 'Δ'),
  ('fgv-tjmt-2024-eng-55', 'enun', E'\uF0B0', '°'),
  ('fgv-tjmt-2024-eng-56', 'enun', E'\uF057', 'Ω'),
  ('fgv-tjmt-2024-eng-64', 'E', E'\uF0B0', '°'),
  ('ceb-cnj-2024-eng-53', 'enun', E'\uF070', 'π'),
  ('ceb-cnj-2024-eng-55', 'enun', E'\uF06D', 'µ'),
  ('ceb-cnj-2024-eng-64', 'enun', E'\uF06D', 'µ'),
  ('ceb-justia-2024-eng-53', 'enun', E'\uF0D7', '×'),
  ('fgv-tjmt-2024-dir-63', 'B', ' C) O juiz não tem de se declarar suspeito quando for mero sócio de pessoa jurídica interessada no processo, desde que não exerça função de administração.', ''),
  ('fgv-tjmt-2024-dir-63', '+C', null, 'O juiz não tem de se declarar suspeito quando for mero sócio de pessoa jurídica interessada no processo, desde que não exerça função de administração.'),
  ('ceb-justia-2024-eng-61', 'materia', 'Circuitos elétricos', 'Eletrônica analógica e de potência'),
  ('ceb-justia-2024-eng-61', 'assunto', 'Eletrônica analógica e de potência', 'Amplificadores operacionais e filtros ativos'),
  ('ceb-justia-2024-eng-64', 'materia', 'Eletromagnetismo e materiais', 'Telecomunicações'),
  ('ceb-justia-2024-eng-64', 'assunto', 'Telecomunicações', 'Modulação e transmissão de sinais'),
  ('ceb-fubunb-2025-eng-80', 'materia', 'Eletrônica digital e microprocessadores', 'Telecomunicações'),
  ('ceb-fubunb-2025-eng-80', 'assunto', 'Telecomunicações', 'Modulação e transmissão de sinais'),
  ('ceb-fubunb-2025-eng-98', 'materia', 'Máquinas elétricas', 'Sistemas de potência e proteção'),
  ('ceb-fubunb-2025-eng-98', 'assunto', 'Sistemas de potência e proteção', 'Equipamentos de manobra e proteção'),
  ('ceb-fubunb-2025-eng-99', 'materia', 'Máquinas elétricas', 'Instalações elétricas e NR-10'),
  ('ceb-fubunb-2025-eng-99', 'assunto', 'Instalações elétricas e NR-10', 'Proteção, comando e SPDA'),
  ('ceb-fubunb-2025-eng-118', 'materia', 'Instalações elétricas e NR-10', 'Legislação e normas do setor'),
  ('ceb-fubunb-2025-eng-118', 'assunto', 'Legislação e normas do setor', 'Fiscalização profissional (Confea/Crea)'),
  ('ceb-fubunb-2025-eng-119', 'materia', 'Instalações elétricas e NR-10', 'Legislação e normas do setor'),
  ('ceb-fubunb-2025-eng-119', 'assunto', 'Legislação e normas do setor', 'Fiscalização profissional (Confea/Crea)'),
  ('ceb-fubunb-2025-eng-120', 'materia', 'Instalações elétricas e NR-10', 'Legislação e normas do setor'),
  ('ceb-fubunb-2025-eng-120', 'assunto', 'Legislação e normas do setor', 'Fiscalização profissional (Confea/Crea)'),
  ('fgv-tjmt-2024-eng-61', 'materia', 'Energias renováveis e eficiência', 'Circuitos elétricos'),
  ('fgv-tjmt-2024-eng-61', 'assunto', 'Circuitos elétricos', 'Análise de circuitos e teoremas de rede'),
  ('fgv-tjmt-2024-dir-52', 'situacao', 'ativa', 'anulada'),
  ('fgv-tjmt-2024-dir-52', 'obs', null, 'Questão anulada pela FGV no gabarito definitivo republicado em fevereiro de 2025.'),
  ('fgv-tjmt-2024-eng-69', 'obs', null, 'O gabarito definitivo da FGV é a letra C. Pela conta direta, porém, a corrente de base no lado de 200 kV é 100 MVA ÷ (√3 × 200 kV) ≈ 288,7 A, e 100 A ÷ 288,7 A ≈ 0,35 pu, que equivale a 0,2√3 (letra A).'),
  ('fgv-tjmt-2024-eng-62', 'obs', null, 'O gabarito definitivo da FGV é a letra B. Pela conta direta, porém, os 2.400 var do motor, divididos por três capacitores em triângulo a 200 V e ω = 400 rad/s, dão 50 µF (0,05 mF) por capacitor, valor que não está entre as alternativas.')
$dados$;
revoke all on function public.correcoes_oficiais_dados() from public, anon, authenticated;

-- Interna: só o dono do banco (SQL Editor) executa.
create or replace function public.aplicar_correcoes_oficiais()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  r         record;
  q         public.questoes%rowtype;
  v_antes   jsonb;   -- id -> campos como estavam
  a         jsonb;
  d         jsonb;
  v_campos  text[];
  v_disc    int;
  v_corr    int := 0;
  v_falta   int;
  v_materia text;
begin
  perform public.taxo_travar();
  perform 1 from public.questoes x
    where x.dono is null and x.id in (select c.id from public.correcoes_oficiais_dados() c) order by x.id for update;
  select coalesce(jsonb_object_agg(x.id, public.questao_dados(x) || jsonb_build_object('situacao', x.situacao)), '{}'::jsonb) into v_antes
    from public.questoes x where x.dono is null and x.id in (select c.id from public.correcoes_oficiais_dados() c);
  select count(distinct c.id) into v_falta from public.correcoes_oficiais_dados() c where not v_antes ? c.id;

  for r in select c.* from public.correcoes_oficiais_dados() c where v_antes ? c.id loop
    select * into q from public.questoes x where x.id = r.id;
    if r.campo = 'enun' then
      update public.questoes x set enun = replace(x.enun, r.de, r.para) where x.id = r.id and position(r.de in x.enun) > 0;
    elsif r.campo ~ '^[A-E]$' then
      update public.questoes x set alts = jsonb_set(x.alts, array[r.campo], to_jsonb(replace(x.alts ->> r.campo, r.de, r.para)))
       where x.id = r.id and position(r.de in x.alts ->> r.campo) > 0;
    elsif r.campo ~ '^[+][A-E]$' then
      update public.questoes x set alts = x.alts || jsonb_build_object(right(r.campo, 1), r.para)
       where x.id = r.id and x.tipo = 'ME' and not x.alts ? right(r.campo, 1);
    elsif r.campo = 'materia' then
      -- pelas matérias da taxonomia, que podem ter sido renomeadas ou mescladas
      v_disc := public.taxo_disciplina(q.area, r.para);
      if q.disciplina_id = public.taxo_disciplina(q.area, r.de) and v_disc is distinct from q.disciplina_id then
        select x.nome into v_materia from public.disciplinas x where x.id = v_disc;
        if found then update public.questoes x set materia = v_materia where x.id = r.id; end if;
      end if;
    elsif r.campo = 'assunto' then
      -- só na questão que acabou de mudar de matéria (o gatilho da 0018 tirou os assuntos antigos)
      if q.materia is distinct from v_antes -> r.id ->> 'materia' then
        insert into public.questao_assuntos (questao_id, assunto_id)
        select r.id, x.id from public.assuntos x
         where x.disciplina_id = q.disciplina_id and x.pai_id is null and x.nome_norm = public.taxo_norm(r.para)
        on conflict do nothing;
      end if;
    elsif r.campo = 'situacao' then
      update public.questoes x set situacao = r.para where x.id = r.id and x.situacao = r.de
        and not exists (select 1 from public.questoes_edicao e where e.questao_id = x.id and (e.editada_em is not null or e.revisada_em is not null));
    elsif r.campo = 'obs' then
      update public.questoes x set obs = r.para where x.id = r.id and nullif(btrim(x.obs), '') is null;
    end if;
  end loop;

  for r in select k.id, k.antes from jsonb_each(v_antes) k(id, antes) order by k.id loop
    select public.questao_dados(x) || jsonb_build_object('situacao', x.situacao) into d from public.questoes x where x.id = r.id;
    a := r.antes;
    select coalesce(array_agg(k order by k), '{}') into v_campos from jsonb_object_keys(d) k where d -> k is distinct from a -> k and k <> 'situacao';
    if d ->> 'situacao' <> a ->> 'situacao' then
      perform public.registrar_auditoria('questao_situacao', 'questao:' || r.id,
        jsonb_build_object('situacao_anterior', a -> 'situacao', 'situacao', d -> 'situacao', 'origem', 'migracao:0023'));
    end if;
    if cardinality(v_campos) > 0 then
      perform public.registrar_auditoria('questao_editada', 'questao:' || r.id, jsonb_build_object('campos', to_jsonb(v_campos), 'origem', 'migracao:0023',
        'antes',  (select jsonb_object_agg(k, a -> k) from unnest(v_campos) k),
        'depois', (select jsonb_object_agg(k, d -> k) from unnest(v_campos) k)));
    end if;
    if d is distinct from a then
      insert into public.questoes_edicao as e (questao_id, editada_em) values (r.id, now())
      on conflict (questao_id) do update set editada_em = excluded.editada_em;
      v_corr := v_corr + 1;
    end if;
  end loop;
  return jsonb_build_object('corrigidas_agora', v_corr, 'na_lista', v_falta + (select count(*) from jsonb_object_keys(v_antes)), 'fora_do_banco', v_falta);
end $$;
revoke all on function public.aplicar_correcoes_oficiais() from public, anon, authenticated;

-- aplica e mostra quantas questões foram corrigidas
select r.* from public.aplicar_correcoes_oficiais() a(j)
  cross join lateral jsonb_to_record(a.j) as r(corrigidas_agora int, na_lista int, fora_do_banco int);
