-- Testes de autorização (RLS e RPCs). Cada bloco aborta com FALHA se o
-- comportamento seguro não se confirmar. Rodar via supabase/tests/run.sh.
\set ON_ERROR_STOP 1
set client_min_messages = notice;

-- Dados: A = admin, B e C = comuns. As contas são criadas DEPOIS da migração
-- (instalação nova), então ninguém vira admin sozinho: conferimos isso e depois
-- fazemos o provisionamento explícito documentado no cabeçalho da migração.
insert into auth.users(id, email, created_at) values
 ('00000000-0000-0000-0000-00000000000a','admin@x', now() - interval '1 day'),
 ('00000000-0000-0000-0000-00000000000b','b@x', now()),
 ('00000000-0000-0000-0000-00000000000c','c@x', now());
do $$ begin
  if exists (select 1 from public.perfis where papel = 'admin') then raise exception 'FALHA: cadastro novo virou admin sozinho'; end if;
  raise notice 'ok  instalação nova: nenhum cadastro vira admin automaticamente';
end $$;
update public.perfis set papel = 'admin' where user_id = (select id from auth.users where email = 'admin@x');
insert into public.questoes(id, src, area, tipo, enun, alts, gab, banca, origem, licenca)
 values ('fgv-oab-2026-dir-1','oficial','Direito','ME','Enunciado','{"A":"a","B":"b"}','B','FGV','oficial_publica','a_validar'),
        ('ceb-x-1','oficial','Direito','CE','Item',null,'C','Cebraspe','oficial_publica','a_validar');

create function pg_temp.como(u text) returns void language sql as
  $$ select set_config('request.jwt.claim.sub', u, false); $$;

-- perfis criados automaticamente pelo gatilho
do $$ begin
  if (select count(*) from public.perfis) <> 3 then raise exception 'FALHA: gatilho não criou perfis'; end if;
  raise notice 'ok  perfis criados pelo gatilho de cadastro';
end $$;

set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000b');

-- S-02: gravar acerto direto em respostas é proibido
do $$ begin
  begin
    insert into public.respostas(questao_id, marcada, acertou, acertos, erros) values ('fgv-oab-2026-dir-1','A', true, 999, 0);
    raise exception 'FALHA: insert direto em respostas foi aceito';
  exception when insufficient_privilege then raise notice 'ok  insert direto em respostas bloqueado';
  end;
end $$;

-- responder() corrige no servidor
do $$ declare r json; begin
  r := public.responder('fgv-oab-2026-dir-1', 'a', 1500);
  if (r->>'correta')::boolean then raise exception 'FALHA: resposta errada marcada como certa'; end if;
  r := public.responder('fgv-oab-2026-dir-1', 'B');
  if not (r->>'correta')::boolean or (r->>'acertos')::int <> 1 or (r->>'erros')::int <> 1 then
    raise exception 'FALHA: contadores errados %', r; end if;
  if (select count(*) from public.tentativas) <> 2 then raise exception 'FALHA: tentativas não registradas'; end if;
  raise notice 'ok  responder() corrige, conta e registra tentativas';
end $$;

do $$ begin
  begin perform public.responder('fgv-oab-2026-dir-1', 'Z'); raise exception 'FALHA: resposta inválida aceita';
  exception when invalid_parameter_value then raise notice 'ok  resposta inválida recusada'; end;
  begin perform public.responder('ceb-x-1', 'A'); raise exception 'FALHA: A aceito em certo/errado';
  exception when invalid_parameter_value then raise notice 'ok  certo/errado só aceita C ou E'; end;
end $$;

-- tentativas: não dá para inserir direto
do $$ begin
  begin
    insert into public.tentativas(user_id, questao_id, resposta, correta) values ('00000000-0000-0000-0000-00000000000b','ceb-x-1','C',true);
    raise exception 'FALHA: insert direto em tentativas aceito';
  exception when insufficient_privilege then raise notice 'ok  insert direto em tentativas bloqueado';
  end;
end $$;

-- sincronizar_respostas recalcula o acerto
do $$ declare n int; begin
  n := public.sincronizar_respostas('[{"questao_id":"ceb-x-1","marcada":"E","acertos":5000,"erros":0,"respondida_em":"2026-01-01T00:00:00Z"}]');
  if n <> 1 then raise exception 'FALHA: sincronização não gravou'; end if;
  if (select acertou from public.respostas where questao_id = 'ceb-x-1') then raise exception 'FALHA: acerto forjado aceito na sincronização'; end if;
  if (select acertos from public.respostas where questao_id = 'ceb-x-1') > 1000 then raise exception 'FALHA: contador sem teto'; end if;
  -- aparelho desatualizado (menos tentativas) não sobrescreve o servidor (2 tentativas)
  n := public.sincronizar_respostas('[{"questao_id":"fgv-oab-2026-dir-1","marcada":"A","acertos":0,"erros":1,"respondida_em":"2030-01-01T00:00:00Z"}]');
  if (select marcada from public.respostas where questao_id = 'fgv-oab-2026-dir-1') <> 'B' then raise exception 'FALHA: aparelho desatualizado sobrescreveu'; end if;
  -- aparelho com mais tentativas (ex.: respondeu sem conexão) vence, mesmo com relógio atrasado
  n := public.sincronizar_respostas('[{"questao_id":"fgv-oab-2026-dir-1","marcada":"B","acertos":3,"erros":1,"respondida_em":"2020-01-01T00:00:00Z"}]');
  if (select acertos from public.respostas where questao_id = 'fgv-oab-2026-dir-1') <> 3 then raise exception 'FALHA: tentativas feitas sem conexão foram perdidas'; end if;
  raise notice 'ok  sincronizar_respostas recalcula acerto, limita contadores e fica com o registro de mais tentativas';
end $$;

-- IDOR: C não vê respostas, tentativas nem perfil de B
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
do $$ begin
  if (select count(*) from public.respostas) <> 0 or (select count(*) from public.tentativas) <> 0
     or (select count(*) from public.perfis) <> 1 then raise exception 'FALHA: C enxerga dados de outro usuário'; end if;
  raise notice 'ok  isolamento entre usuários (respostas, tentativas, perfis)';
end $$;

-- ninguém muda o próprio papel
do $$ begin
  begin update public.perfis set papel = 'admin'; raise exception 'FALHA: usuário alterou o próprio papel';
  exception when insufficient_privilege then raise notice 'ok  usuário não altera o próprio papel'; end;
end $$;

-- S-03: questão de usuário com ID fora do padrão é recusada
do $$ begin
  begin
    insert into public.questoes(id, dono, src, area, tipo, enun, gab) values ('fgv-oab-2027-dir-1','00000000-0000-0000-0000-00000000000c','minha','Direito','CE','x','C');
    raise exception 'FALHA: ID de questão oficial aceito para usuário';
  exception when check_violation then raise notice 'ok  ID fora do padrão u-… recusado';
  end;
  begin
    insert into public.questoes(id, dono, src, area, tipo, enun, gab, origem) values ('u-1','00000000-0000-0000-0000-00000000000c','minha','Direito','CE','x','C','autoral');
    raise exception 'FALHA: usuário marcou a própria questão como autoral';
  exception when check_violation then raise notice 'ok  usuário não escolhe origem/licença';
  end;
end $$;
insert into public.questoes(id, dono, src, area, tipo, enun, gab) values ('u-ok-1','00000000-0000-0000-0000-00000000000c','minha','Direito','CE','x','C');

-- cota de 5.000 questões próprias: upsert de existente passa, nova é recusada
insert into public.questoes(id, dono, src, area, tipo, enun, gab)
  select 'u-cota-' || g, '00000000-0000-0000-0000-00000000000c', 'minha', 'D', 'CE', 'x', 'C' from generate_series(1, 4999) g;
do $$ declare recusou boolean := false; begin
  insert into public.questoes(id, dono, src, area, tipo, enun, gab) values ('u-cota-1','00000000-0000-0000-0000-00000000000c','minha','D','CE','editada','C')
    on conflict (id) do update set enun = excluded.enun;
  begin
    insert into public.questoes(id, dono, src, area, tipo, enun, gab) values ('u-cota-nova','00000000-0000-0000-0000-00000000000c','minha','D','CE','x','C');
  exception when raise_exception then recusou := sqlerrm like 'Limite de 5.000%';
  end;
  if not recusou then raise exception 'FALHA: passou da cota'; end if;
  raise notice 'ok  cota de questões próprias (upsert de existente continua funcionando)';
end $$;

-- carga oficial: só admin
do $$ begin
  begin perform public.carregar_oficiais('[]', '[]'); raise exception 'FALHA: não admin carregou oficiais';
  exception when insufficient_privilege then raise notice 'ok  carregar_oficiais recusado para não admin'; end;
end $$;
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
do $$ begin
  perform public.carregar_oficiais('[{"id":"fgv-oab-2027-dir-1","area":"Direito","tipo":"ME","enun":"Nova","alts":{"A":"x","B":"y"},"gab":"A"}]', '[]');
  begin
    perform public.carregar_oficiais('[{"id":"u-ok-1","area":"Direito","tipo":"CE","enun":"y","gab":"C"}]', '[]');
    raise exception 'FALHA: carga sobrescreveu questão de usuário';
  exception when unique_violation then raise notice 'ok  carga oficial não sobrescreve questão de usuário'; end;
end $$;
do $$ begin
  if (select origem from public.questoes where id = 'fgv-oab-2027-dir-1') is distinct from 'oficial_publica' then raise exception 'FALHA: origem não registrada'; end if;
end $$;
select pg_temp.como('00000000-0000-0000-0000-00000000000b');
do $$ begin
  -- desde a 0004 as oficiais chegam à conta comum só pela RPC de busca
  if not exists (select 1 from public.buscar_questoes('{}', null, 50) where id = 'fgv-oab-2027-dir-1') then raise exception 'FALHA: oficial nova não visível'; end if;
  raise notice 'ok  admin carrega oficiais com origem/licença registradas e visíveis a todos';
end $$;

-- S-04: estado do usuário com mais de 2 MB é recusado
do $$ begin
  begin
    insert into public.estado_usuario(dados) select jsonb_build_object('lixo', string_agg(md5(random()::text), '')) from generate_series(1, 160000);
    raise exception 'FALHA: estado de 5 MB aceito';
  exception when check_violation then raise notice 'ok  estado acima de 2 MB recusado';
  end;
end $$;

-- anon sem acesso
reset role; set role anon;
do $$ begin
  begin perform count(*) from public.questoes; raise exception 'FALHA: anon leu questões';
  exception when insufficient_privilege then raise notice 'ok  anon sem acesso às questões'; end;
  begin perform public.responder('ceb-x-1','C'); raise exception 'FALHA: anon chamou responder';
  exception when insufficient_privilege then raise notice 'ok  anon não chama responder()'; end;
end $$;
reset role;

-- S-01 (fechado na migração 0004): conta comum não lê o gabarito por select direto.
-- Os demais casos (RPC de busca, gabarito após responder) estão em 02_busca_test.sql.
set role authenticated; select pg_temp.como('00000000-0000-0000-0000-00000000000b');
do $$ begin
  if exists (select 1 from public.questoes where gab is not null and src = 'oficial') then
    raise exception 'FALHA: S-01 gabarito das oficiais legível por select';
  end if;
  raise notice 'ok  S-01: gabarito das oficiais não é legível por select';
end $$;
reset role;
