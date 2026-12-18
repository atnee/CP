-- Fase 0: evidências reproduzíveis dos achados de segurança.
-- Histórico: roteiro da Fase 0 que mostrava as falhas ANTES da migração 0002.
-- A suíte atual é supabase/tests/run.sh (arquivos *_test.sql).
-- Rodar num Postgres local DEPOIS de 00_stub_supabase_local.sql e ../01_estrutura.sql.
-- Cada bloco imprime o resultado observado; "ACHADO" indica comportamento indesejado.
\set ON_ERROR_STOP 0
insert into auth.users(id, email, created_at) values
 ('00000000-0000-0000-0000-00000000000a','admin@x', now() - interval '1 day'),
 ('00000000-0000-0000-0000-00000000000b','gratis@x', now()),
 ('00000000-0000-0000-0000-00000000000c','outro@x', now());
insert into public.questoes(id, src, area, tipo, enun, alts, gab, banca)
 values ('fgv-oab-2026-dir-1','oficial','Direito','ME','Enunciado pago','{"A":"a","B":"b"}','B','FGV');

-- T1: conta gratuita lê gabarito de questão oficial (D-02)
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000b',false);
select 'T1 ACHADO: conta comum lê gabarito' as teste, id, gab from public.questoes where src='oficial';

-- T2: correção no cliente: grava acerto em questão que errou (D-07)
insert into public.respostas(questao_id, marcada, acertou, acertos, erros)
 values ('fgv-oab-2026-dir-1','A', true, 999, 0);
select 'T2 ACHADO: acerto forjado aceito' as teste, marcada, acertou, acertos from public.respostas;

-- T3: IDOR: usuário C não deve ver respostas de B
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000c',false);
select 'T3 (esperado 0 linhas)' as teste, count(*) from public.respostas;

-- T4: sequestro de ID futuro de questão oficial (D-08)
insert into public.questoes(id, dono, src, area, tipo, enun, gab)
 values ('fgv-oab-2027-dir-1','00000000-0000-0000-0000-00000000000c','minha','Direito','CE','lixo','C');
reset role;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false);
set role authenticated;
select public.carregar_oficiais('[{"id":"fgv-oab-2027-dir-1","area":"Direito","tipo":"ME","enun":"Questão oficial nova","alts":{"A":"x","B":"y"},"gab":"A"}]'::jsonb, '[]'::jsonb);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000b',false);
select 'T4 ACHADO se 0: outra conta não vê a nova oficial' as teste, count(*) from public.questoes where id='fgv-oab-2027-dir-1';
reset role;
select 'T4 estado da linha' as teste, id, src, dono, enun from public.questoes where id='fgv-oab-2027-dir-1';

-- T5: estado_usuario sem limite de tamanho (D-12): ~5 MB de texto aleatório aceitos
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000b',false);
set role authenticated;
insert into public.estado_usuario(dados) values ((select jsonb_build_object('lixo', string_agg(md5(random()::text), '')) from generate_series(1, 160000)));
select 'T5 ACHADO: bytes aceitos em estado_usuario' as teste, pg_column_size(dados) from public.estado_usuario;

-- T6: anon sem acesso (esperado: permission denied)
reset role; set role anon;
select 'T6' as teste, count(*) from public.questoes;
reset role;
