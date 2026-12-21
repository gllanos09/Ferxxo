-- =====================================================================
-- Paso 2 · Migración 2/4 · Funciones de autorización, alta de usuarios
-- y auditoría.
-- Todas usan "security definer" + search_path vacío para evitar
-- secuestro de funciones y recursión de RLS.
-- =====================================================================

-- ¿El usuario actual es admin activo y entró con MFA (aal2)?
-- Sin el segundo factor, un admin NO tiene permisos de admin.
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((auth.jwt() ->> 'aal') = 'aal2', false)
     and exists (
       select 1 from public.profiles p
       where p.id = auth.uid() and p.role = 'admin' and p.status = 'active'
     );
$$;

-- ¿El usuario actual está activo (aceptó términos y no está suspendido)?
create or replace function public.is_active_user()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.status = 'active'
  );
$$;

-- ¿El usuario actual puede ver este módulo? (activo + acceso vigente + módulo publicado)
create or replace function public.has_module_access(p_module_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.is_active_user()
     and exists (
       select 1
       from public.module_access ma
       join public.modules m on m.id = ma.module_id
       where ma.user_id = auth.uid()
         and ma.module_id = p_module_id
         and ma.revoked_at is null
         and m.is_published
     );
$$;

-- ---------------------------------------------------------------------
-- Alta automática del perfil cuando se crea/invita un usuario en Auth.
-- Nace como 'client' + 'invited'. Nunca puede nacer como admin.
-- ---------------------------------------------------------------------
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, email, full_name, phone)
  values (
    new.id,
    new.email,
    nullif(left(new.raw_user_meta_data ->> 'full_name', 150), ''),
    nullif(left(new.raw_user_meta_data ->> 'phone', 30), '')
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Perfiles para usuarios creados antes de esta migración (p. ej. las cuentas admin).
insert into public.profiles (id, email)
select u.id, u.email from auth.users u
on conflict (id) do nothing;

-- ---------------------------------------------------------------------
-- Aceptación de términos: la llama el cliente al activar su cuenta.
-- Registra versión, IP y user agent, y pasa el perfil de 'invited' a 'active'.
-- Un usuario suspendido NO se reactiva aceptando términos.
-- ---------------------------------------------------------------------
create or replace function public.accept_terms(p_terms_version text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_headers json := nullif(current_setting('request.headers', true), '')::json;
  v_ip text;
  v_ua text;
begin
  if v_uid is null then
    raise exception 'No autenticado' using errcode = '42501';
  end if;
  if p_terms_version is null or char_length(p_terms_version) not between 1 and 20 then
    raise exception 'Versión de términos inválida' using errcode = '22023';
  end if;

  v_ip := coalesce(
    v_headers ->> 'cf-connecting-ip',
    split_part(coalesce(v_headers ->> 'x-forwarded-for', ''), ',', 1)
  );
  v_ua := left(v_headers ->> 'user-agent', 500);

  insert into public.terms_acceptance (user_id, terms_version, ip, user_agent)
  values (v_uid, p_terms_version, nullif(trim(v_ip), ''), v_ua)
  on conflict (user_id, terms_version) do nothing;

  update public.profiles
     set status = 'active'
   where id = v_uid and status = 'invited';
end;
$$;

-- ---------------------------------------------------------------------
-- Auditoría genérica
-- ---------------------------------------------------------------------
create or replace function public.audit_trigger()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row jsonb := case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end;
begin
  insert into public.audit_log (actor_id, action, table_name, record_id, old_data, new_data)
  values (
    auth.uid(),
    tg_op,
    tg_table_name,
    v_row ->> 'id',
    case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end,
    case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) end
  );
  return coalesce(new, old);
end;
$$;

create trigger audit_modules
  after insert or update or delete on public.modules
  for each row execute function public.audit_trigger();

create trigger audit_documents
  after insert or update or delete on public.documents
  for each row execute function public.audit_trigger();

create trigger audit_module_access
  after insert or update or delete on public.module_access
  for each row execute function public.audit_trigger();

-- En perfiles solo se audita lo que cambia un admin (no cada inicio de sesión).
create trigger audit_profiles
  after update on public.profiles
  for each row
  when (
       old.role is distinct from new.role
    or old.status is distinct from new.status
    or old.extra_device_slots is distinct from new.extra_device_slots
    or old.full_name is distinct from new.full_name
    or old.phone is distinct from new.phone
  )
  execute function public.audit_trigger();

-- En dispositivos solo se audita la revocación.
create trigger audit_devices
  after update on public.devices
  for each row
  when (old.revoked_at is distinct from new.revoked_at)
  execute function public.audit_trigger();
