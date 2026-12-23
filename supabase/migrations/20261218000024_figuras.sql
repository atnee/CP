-- =====================================================================
-- Fase 2 · Sprint 8 · Migração 0024 — figura nova pelo painel e leitura restrita
-- Rodar DEPOIS da 0017 e da 0019. Pode rodar de novo sem perder dados.
--
-- O que faz:
--  1. admin_nova_figura(dados): admin ou editor guarda uma figura (png, jpeg ou
--     webp, até 1 MB) e recebe o código para pôr na questão. A mesma imagem
--     enviada duas vezes devolve o mesmo código. Vai para a auditoria. A cópia
--     no Storage continua sendo feita pelo admin (painel > Figuras).
--  2. Figuras de questão fora do ar deixam de ser legíveis por qualquer conta.
--     Vê a figura: a equipe (admin, editor, moderador) e quem pode ver alguma
--     questão oficial que a usa: publicada, já respondida pela pessoa ou de um
--     simulado dela. Vale para a tabela imagens e para o bucket "figuras".
--
-- Atenção: rodar de novo o 01_estrutura.sql ou a 0017 recria as políticas
-- abertas. Depois deles, rode esta de novo.
-- =====================================================================

create index if not exists questoes_img_idx on public.questoes using gin (img) where dono is null;
create index if not exists imagens_caminho_idx on public.imagens (caminho) where caminho is not null;

create or replace function public.figura_visivel(p_id text) returns boolean
language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null and (
    coalesce(public.admin_papel_atual() in ('admin', 'editor', 'moderador'), false)
    or exists (
      select 1 from public.questoes q
       where q.dono is null and q.img @> array[p_id]
         and (public.questao_visivel(q.id)
              or exists (select 1 from public.simulado_questoes sq join public.simulados s on s.id = sq.simulado_id
                          where sq.questao_id = q.id and s.user_id = auth.uid()))))
$$;
revoke all on function public.figura_visivel(text) from public, anon;
grant execute on function public.figura_visivel(text) to authenticated;   -- usada pela política

-- o mesmo, pelo nome do arquivo no Storage
create or replace function public.figura_arquivo_visivel(p_caminho text) returns boolean
language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null and (
    coalesce(public.admin_papel_atual() in ('admin', 'editor', 'moderador'), false)
    or exists (select 1 from public.imagens i where i.caminho = p_caminho and public.figura_visivel(i.id)))
$$;
revoke all on function public.figura_arquivo_visivel(text) from public, anon;
grant execute on function public.figura_arquivo_visivel(text) to authenticated;

drop policy if exists "ler imagens" on public.imagens;
create policy "ler imagens" on public.imagens for select to authenticated using (public.figura_visivel(id));

drop policy if exists "figuras: ler com login" on storage.objects;
create policy "figuras: ler com login" on storage.objects for select to authenticated
  using (bucket_id = 'figuras' and public.figura_arquivo_visivel(name));

create or replace function public.admin_nova_figura(p_dados text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_tipo text; v_bin bytea; v_id text; v_n int;
begin
  perform public.admin_exigir(array['admin', 'editor']);
  if octet_length(p_dados) > 1400000 then raise exception 'A figura passa de 1 MB.' using errcode = '22023'; end if;
  v_tipo := substring(p_dados from '^data:(image/(?:png|jpeg|webp));base64,');
  if v_tipo is null then raise exception 'Envie uma imagem PNG, JPEG ou WebP.' using errcode = '22023'; end if;
  begin
    v_bin := decode(substr(p_dados, char_length('data:' || v_tipo || ';base64,') + 1), 'base64');
  exception when others then
    raise exception 'O conteúdo da imagem está corrompido.' using errcode = '22023';
  end;
  if octet_length(v_bin) > 1048576 then raise exception 'A figura passa de 1 MB.' using errcode = '22023'; end if;
  if not (case v_tipo
       when 'image/png'  then substr(v_bin, 1, 8) = '\x89504e470d0a1a0a'::bytea
       when 'image/jpeg' then substr(v_bin, 1, 3) = '\xffd8ff'::bytea
       else substr(v_bin, 1, 4) = '\x52494646'::bytea and substr(v_bin, 9, 4) = '\x57454250'::bytea end) then
    raise exception 'O conteúdo não corresponde ao tipo da imagem.' using errcode = '22023';
  end if;
  v_id := 'f' || left(encode(sha256(v_bin), 'hex'), 20);
  -- regravado a partir dos bytes: nada além da imagem fica no texto
  insert into public.imagens (id, dados)
  values (v_id, 'data:' || v_tipo || ';base64,' || translate(encode(v_bin, 'base64'), E'\n', ''))
  on conflict (id) do nothing;
  get diagnostics v_n = row_count;
  if v_n > 0 then
    perform public.registrar_auditoria('figura_criada', 'imagem:' || v_id,
      jsonb_build_object('tipo', v_tipo, 'bytes', octet_length(v_bin)), auth.uid());
  end if;
  return jsonb_build_object('id', v_id, 'nova', v_n > 0);
end $$;
revoke all on function public.admin_nova_figura(text) from public, anon;
grant execute on function public.admin_nova_figura(text) to authenticated;
