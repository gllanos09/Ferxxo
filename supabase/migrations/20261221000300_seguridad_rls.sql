-- =====================================================================
-- Paso 2 · Migración 3/4 · Permisos (GRANT) y Row Level Security
--
-- Modelo:
--   anon            -> sin acceso a nada.
--   authenticated   -> solo lo que permiten las políticas, y solo las
--                      COLUMNAS concedidas (las rutas de archivos nunca).
--   service_role    -> acceso total (solo lo usa el servicio de imágenes).
--
-- IMPORTANTE para el frontend: como hay permisos por columna, NO usar
-- select('*') en documents, slides ni devices; listar las columnas.
-- =====================================================================

-- ---------- Punto de partida: nadie tiene nada ----------
revoke all on all tables    in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;
revoke execute on all functions in schema public from public, anon, authenticated;

grant all   on all tables    in schema public to service_role;
grant usage, select on all sequences in schema public to service_role;
grant execute on all functions in schema public to service_role;

-- Funciones que pueden usar los usuarios autenticados
grant execute on function public.is_admin()               to authenticated;
grant execute on function public.is_active_user()         to authenticated;
grant execute on function public.has_module_access(uuid)  to authenticated;
grant execute on function public.accept_terms(text)       to authenticated;

-- ---------- RLS en todas las tablas ----------
alter table public.profiles         enable row level security;
alter table public.modules          enable row level security;
alter table public.documents        enable row level security;
alter table public.slides           enable row level security;
alter table public.module_access    enable row level security;
alter table public.devices          enable row level security;
alter table public.device_swaps     enable row level security;
alter table public.terms_acceptance enable row level security;
alter table public.view_events      enable row level security;
alter table public.security_events  enable row level security;
alter table public.alerts           enable row level security;
alter table public.audit_log        enable row level security;

-- =====================================================================
-- profiles
-- =====================================================================
grant select on public.profiles to authenticated;
-- El rol (admin/client) NO es editable desde la API: solo por SQL (ver supabase/scripts).
grant update (full_name, phone, status, extra_device_slots) on public.profiles to authenticated;

create policy "profiles: ver el propio o admin"
  on public.profiles for select to authenticated
  using (id = (select auth.uid()) or (select public.is_admin()));

create policy "profiles: solo admin edita"
  on public.profiles for update to authenticated
  using ((select public.is_admin()))
  with check ((select public.is_admin()));

-- =====================================================================
-- modules
-- =====================================================================
grant select, insert, update, delete on public.modules to authenticated;

create policy "modules: admin o cliente con acceso"
  on public.modules for select to authenticated
  using ((select public.is_admin()) or public.has_module_access(id));

create policy "modules: admin crea"
  on public.modules for insert to authenticated
  with check ((select public.is_admin()));

create policy "modules: admin edita"
  on public.modules for update to authenticated
  using ((select public.is_admin()))
  with check ((select public.is_admin()));

create policy "modules: admin elimina"
  on public.modules for delete to authenticated
  using ((select public.is_admin()));

-- =====================================================================
-- documents  (original_path NUNCA se puede leer desde la API)
-- =====================================================================
grant select (id, module_id, title, file_type, status, page_count, error_message,
              sort_order, created_by, created_at, updated_at)
  on public.documents to authenticated;
grant insert (module_id, title, file_type, original_path, sort_order, created_by)
  on public.documents to authenticated;
grant update (module_id, title, sort_order) on public.documents to authenticated;
grant delete on public.documents to authenticated;

create policy "documents: admin o cliente con acceso a documento listo"
  on public.documents for select to authenticated
  using (
    (select public.is_admin())
    or (status = 'ready' and public.has_module_access(module_id))
  );

create policy "documents: admin crea"
  on public.documents for insert to authenticated
  with check ((select public.is_admin()) and created_by = (select auth.uid()));

create policy "documents: admin edita"
  on public.documents for update to authenticated
  using ((select public.is_admin()))
  with check ((select public.is_admin()));

create policy "documents: admin elimina"
  on public.documents for delete to authenticated
  using ((select public.is_admin()));

-- =====================================================================
-- slides  (base_image_path NUNCA se puede leer; solo escribe el servicio)
-- =====================================================================
grant select (id, document_id, page_number, width, height) on public.slides to authenticated;

create policy "slides: admin o cliente con acceso"
  on public.slides for select to authenticated
  using (
    (select public.is_admin())
    or exists (
      select 1 from public.documents d
      where d.id = document_id
        and d.status = 'ready'
        and public.has_module_access(d.module_id)
    )
  );

-- =====================================================================
-- module_access
-- =====================================================================
grant select on public.module_access to authenticated;
grant insert (user_id, module_id, granted_by) on public.module_access to authenticated;
grant update (revoked_at, revoked_by) on public.module_access to authenticated;

create policy "module_access: ver los propios o admin"
  on public.module_access for select to authenticated
  using (user_id = (select auth.uid()) or (select public.is_admin()));

create policy "module_access: admin otorga"
  on public.module_access for insert to authenticated
  with check ((select public.is_admin()) and granted_by = (select auth.uid()));

create policy "module_access: admin revoca"
  on public.module_access for update to authenticated
  using ((select public.is_admin()))
  with check ((select public.is_admin()) and revoked_by = (select auth.uid()));

-- =====================================================================
-- devices  (device_key_hash NUNCA se puede leer; alta/cambio vía servicio)
-- =====================================================================
grant select (id, user_id, label, user_agent, first_seen, last_seen, revoked_at)
  on public.devices to authenticated;
grant update (revoked_at, revoked_by) on public.devices to authenticated;

create policy "devices: ver los propios o admin"
  on public.devices for select to authenticated
  using (user_id = (select auth.uid()) or (select public.is_admin()));

create policy "devices: admin revoca"
  on public.devices for update to authenticated
  using ((select public.is_admin()))
  with check ((select public.is_admin()) and revoked_by = (select auth.uid()));

-- =====================================================================
-- device_swaps / terms_acceptance  (solo lectura; escriben servicio o RPC)
-- =====================================================================
grant select on public.device_swaps to authenticated;
create policy "device_swaps: ver los propios o admin"
  on public.device_swaps for select to authenticated
  using (user_id = (select auth.uid()) or (select public.is_admin()));

grant select on public.terms_acceptance to authenticated;
create policy "terms_acceptance: ver los propios o admin"
  on public.terms_acceptance for select to authenticated
  using (user_id = (select auth.uid()) or (select public.is_admin()));

-- =====================================================================
-- Monitoreo: solo admins leen; escribe el servicio de imágenes
-- =====================================================================
grant select on public.view_events to authenticated;
create policy "view_events: solo admin"
  on public.view_events for select to authenticated
  using ((select public.is_admin()));

grant select on public.security_events to authenticated;
create policy "security_events: solo admin"
  on public.security_events for select to authenticated
  using ((select public.is_admin()));

grant select on public.alerts to authenticated;
grant update (status, reviewed_by, reviewed_at) on public.alerts to authenticated;
create policy "alerts: admin ve"
  on public.alerts for select to authenticated
  using ((select public.is_admin()));
create policy "alerts: admin revisa"
  on public.alerts for update to authenticated
  using ((select public.is_admin()))
  with check ((select public.is_admin()) and reviewed_by = (select auth.uid()));

grant select on public.audit_log to authenticated;
create policy "audit_log: solo admin"
  on public.audit_log for select to authenticated
  using ((select public.is_admin()));
-- audit_log no tiene grants de insert/update/delete: es de solo anexado vía triggers.
