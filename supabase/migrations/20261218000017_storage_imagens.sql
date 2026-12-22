-- =====================================================================
-- Fase 1 · Sprint 6 · Migração 0017 — figuras das provas no Storage
-- (somente aditiva; pode rodar de novo). Rodar DEPOIS da 0002 e da 0006.
--
-- Por quê: as figuras ficam em public.imagens.dados como data URL (base64) e
-- cada página de questões baixa esse texto do banco. Com esta migração o
-- administrador copia as figuras para o Supabase Storage (painel > Figuras) e
-- o site passa a usar URLs assinadas, com validade de 1 hora.
--
-- O que faz:
--  1. Bucket PRIVADO "figuras" (até 2 MB por arquivo; png, jpeg e webp).
--  2. Políticas em storage.objects, só para esse bucket: ler/assinar = quem
--     fez login; enviar/substituir = só admin. Ninguém apaga pela API.
--  3. imagens ganha caminho, tipo, bytes e migrada_em. A coluna dados NÃO é
--     apagada: continua sendo a reserva (e é o que o site antigo usa).
--  4. Gatilho: se dados mudar (nova carga das oficiais), caminho volta a null
--     e a figura fica pendente de novo; se dados não mudar, nada se perde.
--  5. admin_registrar_imagem(id, caminho, sha256, tipo, bytes): grava o caminho
--     depois do envio, conferindo figura, nome e arquivo. Auditada.
--  6. admin_imagens_situacao(): total, migradas e ids pendentes.
--
-- Nenhum dado é apagado. Antes do envio das figuras o site segue lendo dados.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) Bucket
-- ---------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('figuras', 'figuras', false, 2097152, array['image/png', 'image/jpeg', 'image/webp'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit,
                               allowed_mime_types = excluded.allowed_mime_types;

-- ---------------------------------------------------------------------
-- 2) Políticas (a RLS de storage.objects já vem ligada no Supabase)
-- ---------------------------------------------------------------------
drop policy if exists "figuras: ler com login"   on storage.objects;
drop policy if exists "figuras: admin envia"     on storage.objects;
drop policy if exists "figuras: admin substitui" on storage.objects;
create policy "figuras: ler com login" on storage.objects for select to authenticated
  using (bucket_id = 'figuras');
create policy "figuras: admin envia" on storage.objects for insert to authenticated
  with check (bucket_id = 'figuras' and (select public.tem_papel('admin')));
create policy "figuras: admin substitui" on storage.objects for update to authenticated
  using (bucket_id = 'figuras' and (select public.tem_papel('admin')))
  with check (bucket_id = 'figuras' and (select public.tem_papel('admin')));

-- ---------------------------------------------------------------------
-- 3) Colunas novas (o grant de select da tabela já vale para elas)
-- ---------------------------------------------------------------------
alter table public.imagens add column if not exists caminho    text;         -- nome no bucket "figuras"; null = ainda não enviada
alter table public.imagens add column if not exists tipo       text;         -- image/png, image/jpeg ou image/webp
alter table public.imagens add column if not exists bytes      int;          -- tamanho do arquivo
alter table public.imagens add column if not exists migrada_em timestamptz;

-- ---------------------------------------------------------------------
-- 4) dados mudou => o arquivo no Storage não vale mais
-- ---------------------------------------------------------------------
create or replace function public.imagens_dados_mudou() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.dados is distinct from old.dados then
    new.caminho := null; new.tipo := null; new.bytes := null; new.migrada_em := null;
  end if;
  return new;
end $$;
revoke all on function public.imagens_dados_mudou() from public, anon, authenticated;
drop trigger if exists imagens_dados_mudou on public.imagens;
create trigger imagens_dados_mudou before update on public.imagens
  for each row execute function public.imagens_dados_mudou();

-- ---------------------------------------------------------------------
-- 5) Registrar uma figura enviada
-- p_sha256 = SHA-256 (hex) do texto de dados que o painel leu e enviou: se
-- dados mudou nesse meio-tempo, recusa. Nome: <id>-<16 primeiros hex>.<ext>.
-- ---------------------------------------------------------------------
create or replace function public.admin_registrar_imagem(
  p_id text, p_caminho text, p_sha256 text, p_tipo text, p_bytes int)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_im public.imagens; v_sha text; v_ext text; v_meta jsonb;
begin
  if not public.tem_papel('admin') then
    raise exception 'Só administradores.' using errcode = '42501';
  end if;
  v_ext := case p_tipo when 'image/png' then 'png' when 'image/jpeg' then 'jpg' when 'image/webp' then 'webp' end;
  if v_ext is null then
    raise exception 'Tipo de imagem não aceito (use png, jpeg ou webp).' using errcode = '22023';
  end if;
  if p_bytes is null or p_bytes not between 1 and 2097152 then
    raise exception 'Tamanho de imagem inválido (até 2 MB).' using errcode = '22023';
  end if;
  select * into v_im from public.imagens where id = p_id for update;
  if not found then
    raise exception 'Figura não encontrada.' using errcode = 'P0002';
  end if;
  v_sha := encode(sha256(convert_to(v_im.dados, 'UTF8')), 'hex');
  if p_sha256 is null or lower(p_sha256) <> v_sha then
    raise exception 'A figura mudou no banco depois da leitura. Envie de novo.' using errcode = '22023';
  end if;
  if not starts_with(v_im.dados, 'data:' || p_tipo || ';base64,') then
    raise exception 'O tipo informado não é o da figura.' using errcode = '22023';
  end if;
  if p_caminho is distinct from p_id || '-' || left(v_sha, 16) || '.' || v_ext then
    raise exception 'Nome de arquivo fora do padrão.' using errcode = '22023';
  end if;
  select coalesce(o.metadata, '{}'::jsonb) into v_meta
    from storage.objects o where o.bucket_id = 'figuras' and o.name = p_caminho;
  if not found then
    raise exception 'O arquivo não está no Storage.' using errcode = 'P0002';
  end if;
  if v_meta->>'size' is not null and v_meta->>'size' <> p_bytes::text then
    raise exception 'O arquivo no Storage tem outro tamanho. Envie de novo.' using errcode = '22023';
  end if;
  if v_im.caminho is distinct from p_caminho then   -- repetir o registro não duplica a auditoria
    update public.imagens set caminho = p_caminho, tipo = p_tipo, bytes = p_bytes, migrada_em = now()
     where id = p_id;
    perform public.registrar_auditoria('figura_migrada', 'imagem:' || p_id,
      jsonb_build_object('caminho', p_caminho, 'tipo', p_tipo, 'bytes', p_bytes), auth.uid());
  end if;
  return jsonb_build_object('id', p_id, 'caminho', p_caminho);
end $$;
revoke all on function public.admin_registrar_imagem(text, text, text, text, int) from public, anon;
grant execute on function public.admin_registrar_imagem(text, text, text, text, int) to authenticated;

-- ---------------------------------------------------------------------
-- 6) Situação do envio. Pendente = sem caminho, ou com caminho cujo arquivo
-- sumiu do Storage (assim o painel consegue enviar de novo).
-- ---------------------------------------------------------------------
create or replace function public.admin_imagens_situacao()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_total int; v_pend text[];
begin
  if not public.tem_papel('admin') then
    raise exception 'Só administradores.' using errcode = '42501';
  end if;
  select count(*), coalesce(array_agg(i.id order by i.id) filter (where o.id is null), '{}')
    into v_total, v_pend
    from public.imagens i
    left join storage.objects o on o.bucket_id = 'figuras' and o.name = i.caminho;
  return jsonb_build_object('total', v_total, 'migradas', v_total - cardinality(v_pend),
                            'pendentes', to_jsonb(v_pend));
end $$;
revoke all on function public.admin_imagens_situacao() from public, anon;
grant execute on function public.admin_imagens_situacao() to authenticated;
