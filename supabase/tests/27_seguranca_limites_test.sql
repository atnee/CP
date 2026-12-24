-- Migração 0028: permissões mínimas, teto diário e tamanhos. Transação desfeita no fim.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
begin;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000027a1','s1@x'), ('00000000-0000-0000-0000-0000000027a2','s2@x');
insert into public.questoes (id, src, area, tipo, enun, gab) select 's27-' || g, 'oficial', 'Direito', 'CE', 'Item ' || g, 'C' from generate_series(1, 2100) g;

do $$ declare v text; begin
  select string_agg(c.relname || ':' || r || ':' || p, ' ') into v
    from pg_class c, unnest(array['anon','authenticated']) r, unnest(array['TRUNCATE','REFERENCES','TRIGGER']) p
   where c.relnamespace = 'public'::regnamespace and c.relkind in ('r','v','m','p') and has_table_privilege(r, c.oid, p);
  if v is not null then raise exception 'FALHA: permissão sobrando: %', v; end if;
  select string_agg(c.relname, ' ') into v from pg_class c
   where c.relnamespace = 'public'::regnamespace and c.relkind in ('r','v','m','p') and has_table_privilege('anon', c.oid, 'SELECT,INSERT,UPDATE,DELETE');
  if v is not null then raise exception 'FALHA: anon alcança tabela: %', v; end if;
  select string_agg(c.relname, ' ') into v from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and not c.relrowsecurity;
  if v is not null then raise exception 'FALHA: tabela sem RLS: %', v; end if;
  select string_agg(p.proname, ' ' order by p.proname) into v from pg_proc p where p.pronamespace = 'public'::regnamespace and has_function_privilege('anon', p.oid, 'EXECUTE')
     and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e');   -- funções de extensão não são nossas
  if v is distinct from 'configuracoes_publicas planos_publicos' then raise exception 'FALHA: funções abertas sem login: %', v; end if;
  select string_agg(p.proname, ' ') into v from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prosecdef and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
     and not coalesce(p.proconfig::text like '%search_path=%', false);
  if v is not null then raise exception 'FALHA: security definer sem search_path: %', v; end if;
  create table public.s27_nova (id int);
  create function public.s27_fn() returns int language sql as 'select 1';
  revoke all on function public.s27_fn() from public;
  if has_table_privilege('authenticated', 'public.s27_nova', 'SELECT') or has_function_privilege('anon', 'public.s27_fn()', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.s27_fn()', 'EXECUTE') then raise exception 'FALHA: objeto novo nasce aberto'; end if;
  raise notice 'ok  permissões mínimas em tabelas e funções, inclusive nas novas';
end $$;

set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000027a1';
do $$ declare r jsonb; i int; v_total int := 0; v_pend int; begin
  for i in 0..2 loop
    r := public.sincronizar_respostas_v2((select jsonb_agg(jsonb_build_object('questao_id', 's27-' || g, 'marcada', 'C')) from generate_series(i * 700 + 1, i * 700 + 700) g));
    v_total := v_total + (r->>'gravadas')::int; v_pend := jsonb_array_length(r->'pendentes');
  end loop;
  if v_total <> 2000 or v_pend <> 100 then raise exception 'FALHA: teto da sincronização: % gravadas, % pendentes', v_total, v_pend; end if;
  begin perform public.responder('s27-' || (select min(g) from generate_series(1, 2100) g where not exists (select 1 from public.respostas x where x.questao_id = 's27-' || g)), 'C');
    raise exception 'FALHA: responder passou do teto';
  exception when sqlstate 'P0001' then if sqlerrm not like 'limite_plano:%' then raise; end if; end;
  perform public.responder((select questao_id from public.respostas limit 1), 'C');   -- refazer continua livre
  raise notice 'ok  teto de 2.000 questões novas por dia; refazer continua livre';
end $$;

do $$ begin
  begin insert into public.questoes (id, dono, src, area, tipo, enun, gab, fonte) values ('u-s27-a', auth.uid(), 'minha', 'x', 'CE', 'e', 'C', repeat('x', 20000));
    raise exception 'FALHA: fonte enorme aceita'; exception when check_violation then null; end;
  begin insert into public.questoes (id, dono, src, area, tipo, enun, gab, img) values ('u-s27-b', auth.uid(), 'minha', 'x', 'CE', 'e', 'C', array[repeat('x', 20000)]);
    raise exception 'FALHA: img enorme aceita'; exception when check_violation then null; end;
  insert into public.questoes (id, dono, src, area, tipo, enun, gab, fonte) values ('u-s27-c', auth.uid(), 'minha', 'Direito', 'CE', 'e', 'C', 'https://x') on conflict (id) do update set enun = excluded.enun;
  -- texto que não comprime, para o total contar de verdade
  begin
    insert into public.questoes (id, dono, src, area, tipo, enun, gab)
    select 'u-s27-g' || g, auth.uid(), 'minha', 'x', 'CE', (select string_agg(md5(g || '-' || k), '') from generate_series(1, 1500) k), 'C' from generate_series(1, 900) g;
    raise exception 'FALHA: total de questões sem limite';
  exception when sqlstate 'P0001' then if sqlerrm not like '%20 MB%' then raise; end if; end;
  begin   -- campo curto também conta: 2.500 x 15 KB em "num"
    insert into public.questoes (id, dono, src, area, tipo, enun, gab, num)
    select 'u-s27-n' || g, auth.uid(), 'minha', 'x', 'CE', 'e', 'C', (select string_agg(md5(g || '-' || k), '') from generate_series(1, 480) k) from generate_series(1, 2500) g;
    raise exception 'FALHA: total ignora campos curtos';
  exception when sqlstate 'P0001' then if sqlerrm not like '%20 MB%' then raise; end if; end;
  begin
    insert into public.anotacoes (questao_id, texto) select 's27-' || g, left((select string_agg(md5(g || '-' || k), '') from generate_series(1, 160) k), 5000) from generate_series(1, 2100) g;
    insert into public.anotacoes (questao_id, texto) select id, left((select string_agg(md5(id || '-' || k), '') from generate_series(1, 160) k), 5000) from public.questoes;
    raise exception 'FALHA: total de anotações sem limite';
  exception when sqlstate 'P0001' then if sqlerrm not like '%10 MB%' then raise; end if; end;
  raise notice 'ok  tamanho por campo e total por conta';
end $$;

set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000027a2';
do $$ declare a json; b json; begin
  a := public.aceitar_termos('v1'); b := public.aceitar_termos('v1');
  if a->>'versao_termos' <> 'v1' or b->>'aceitou_termos_em' is null then raise exception 'FALHA: aceite repetido'; end if;
  begin for i in 2..30 loop perform public.aceitar_termos('v' || i); end loop; raise exception 'FALHA: aceites sem limite';
  exception when sqlstate 'P0001' then if sqlerrm not like 'Muitos aceites%' then raise; end if; end;
end $$;
reset role;
-- conta que já passava dos totais antes da migração: consegue diminuir, não consegue crescer
alter table public.questoes disable trigger questoes_total_ins;
alter table public.anotacoes disable trigger anotacoes_total_ins;
insert into public.questoes (id, dono, src, area, tipo, enun, gab)
  select 'u-s27-v' || g, '00000000-0000-0000-0000-0000000027a2', 'minha', 'x', 'CE', (select string_agg(md5(g || '-' || k), '') from generate_series(1, 1500) k), 'C' from generate_series(1, 700) g;
insert into public.anotacoes (user_id, questao_id, texto)
  select '00000000-0000-0000-0000-0000000027a2', id, (select string_agg(md5(id || '-' || k), '') from generate_series(1, 150) k) from public.questoes where id like 's27-%' or id like 'u-s27-v%';
alter table public.questoes enable trigger questoes_total_ins;
alter table public.anotacoes enable trigger anotacoes_total_ins;
do $$ begin
  if (select sum(pg_column_size(texto)) from public.anotacoes where user_id = '00000000-0000-0000-0000-0000000027a2') <= 10485760
     or (select sum(pg_column_size(enun)) from public.questoes where dono = '00000000-0000-0000-0000-0000000027a2') <= 20971520 then raise exception 'FALHA: cenário não passa dos totais'; end if;
end $$;
set local role authenticated;
do $$ begin
  update public.questoes set enun = 'curto' where id = 'u-s27-v1';
  update public.questoes set obs = null where id = 'u-s27-v2';
  update public.anotacoes set texto = 'curto' where questao_id = 's27-1';
  begin update public.questoes set obs = repeat(md5('x'), 200) where id = 'u-s27-v2'; raise exception 'FALHA: cresceu acima do total';
  exception when sqlstate 'P0001' then if sqlerrm not like '%20 MB%' then raise; end if; end;
  begin update public.anotacoes set texto = texto || md5('x') where questao_id = 's27-2'; raise exception 'FALHA: anotação cresceu acima do total';
  exception when sqlstate 'P0001' then if sqlerrm not like '%10 MB%' then raise; end if; end;
  delete from public.questoes where id = 'u-s27-v3';
  raise notice 'ok  conta acima do total consegue diminuir e não consegue crescer';
end $$;
reset role;
do $$ begin
  if (select count(*) from public.logs_auditoria where ator = '00000000-0000-0000-0000-0000000027a2') <> 1 then raise exception 'FALHA: log de aceite repetido'; end if;
  raise notice 'ok  aceite dos termos não enche a auditoria';
end $$;
rollback;
