-- 0018: oficiais que JÁ existiam com grafias diferentes. Ao unificar o texto, os
-- cadernos e os pesos dos simulados em andamento acompanham. Transação desfeita no fim.
\set ON_ERROR_STOP 1
begin;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000017a1','gr1@x');
insert into public.perfis (user_id) values ('00000000-0000-0000-0000-0000000017a1') on conflict do nothing;
-- estado de antes da 0018: sem o gatilho que unifica a grafia
alter table public.questoes disable trigger user;
insert into public.questoes (id, src, area, materia, tipo, enun, gab, ordem) values
  ('gr-1', 'oficial', 'GrÁrea', 'Direito Gr', 'CE', 'a', 'C', 910001),
  ('gr-2', 'oficial', 'GrÁrea', 'Direito Gr', 'CE', 'b', 'C', 910002),
  ('gr-3', 'oficial', 'GRAREA', 'DIREITO GR', 'CE', 'c', 'C', 910003);
alter table public.questoes enable trigger user;
insert into public.cadernos (id, user_id, nome, filtros) values
  ('00000000-0000-0000-0000-0000000017c1', '00000000-0000-0000-0000-0000000017a1', 'velha', '{"area":"GRAREA","materia":"DIREITO GR"}'),
  ('00000000-0000-0000-0000-0000000017c2', '00000000-0000-0000-0000-0000000017a1', 'boa',   '{"area":"GrÁrea","materia":"Direito Gr"}'),
  ('00000000-0000-0000-0000-0000000017c3', '00000000-0000-0000-0000-0000000017a1', 'minhas','{"area":"GRAREA","src":"minha"}'),
  ('00000000-0000-0000-0000-0000000017c4', '00000000-0000-0000-0000-0000000017a1', 'area',  '{"area":"GRAREA"}');
insert into public.simulados (id, user_id, titulo, regra, quantidade, pesos)
  values ('00000000-0000-0000-0000-0000000017d1', '00000000-0000-0000-0000-0000000017a1', 's', 'padrao', 3, '{"DIREITO GR": 4, "Direito Gr": 1}');
insert into public.simulado_questoes (simulado_id, ordem, questao_id) values
  ('00000000-0000-0000-0000-0000000017d1', 1, 'gr-1'), ('00000000-0000-0000-0000-0000000017d1', 2, 'gr-2'), ('00000000-0000-0000-0000-0000000017d1', 3, 'gr-3');
\ir ../migrations/20261218000018_taxonomia.sql
set client_min_messages = notice;
do $$ declare a text; m text; f jsonb; p jsonb; begin
  if (select count(distinct (area, materia, disciplina_id)) from public.questoes where id like 'gr-%') <> 1 then raise exception 'FALHA: grafias não unificadas'; end if;
  select area, materia into a, m from public.questoes where id = 'gr-3';
  if (select count(*) from public.cadernos where nome in ('velha', 'boa') and user_id = '00000000-0000-0000-0000-0000000017a1'
       and filtros = jsonb_build_object('area', a, 'materia', m)) <> 2 then raise exception 'FALHA: caderno ficou com a grafia antiga'; end if;
  if (select count(*) from public.caderno_ids('00000000-0000-0000-0000-0000000017a1', '00000000-0000-0000-0000-0000000017c1')) <> 3 then raise exception 'FALHA: caderno perdeu questões'; end if;
  if (select filtros->>'area' from public.cadernos where nome = 'area' and user_id = '00000000-0000-0000-0000-0000000017a1') <> a then raise exception 'FALHA: caderno só com área'; end if;
  if (select filtros->>'area' from public.cadernos where nome = 'minhas' and user_id = '00000000-0000-0000-0000-0000000017a1') <> 'GRAREA' then raise exception 'FALHA: caderno só de questões próprias mudou'; end if;
  select pesos into p from public.simulados where id = '00000000-0000-0000-0000-0000000017d1';
  if p <> jsonb_build_object(m, 2) then raise exception 'FALHA: pesos do simulado em andamento: %', p; end if;   -- (1+1+4)/3
  raise notice 'ok  grafias antigas unificadas levando cadernos e pesos';
end $$;
rollback;
