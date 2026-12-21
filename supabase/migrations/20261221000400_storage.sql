-- =====================================================================
-- Paso 2 · Migración 4/4 · Storage
-- Bucket privado para los archivos originales.
-- Los clientes NUNCA tienen acceso. Los admins (con MFA) suben, leen y borran.
-- El servicio de imágenes usa la secret key (salta estas políticas).
-- =====================================================================

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'originals',
  'originals',
  false,
  52428800, -- 50 MB
  array[
    'application/pdf',
    'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    'application/vnd.ms-powerpoint'
  ]
)
on conflict (id) do update
  set public             = false,
      file_size_limit    = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

create policy "originals: admin sube"
  on storage.objects for insert to authenticated
  with check (bucket_id = 'originals' and (select public.is_admin()));

create policy "originals: admin lee"
  on storage.objects for select to authenticated
  using (bucket_id = 'originals' and (select public.is_admin()));

create policy "originals: admin borra"
  on storage.objects for delete to authenticated
  using (bucket_id = 'originals' and (select public.is_admin()));
