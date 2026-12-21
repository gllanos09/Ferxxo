-- =====================================================================
-- Paso 2 · Migración 1/4 · Esquema base
-- Tablas del dominio. La seguridad (grants + RLS) está en la migración 3.
-- =====================================================================

-- Código de cliente aleatorio y no secuencial (ej. C-7KQ2XM).
-- Se usa en la marca de agua invisible; no permite adivinar otros clientes.
create or replace function public.generate_client_code()
returns text
language plpgsql
volatile
set search_path = ''
as $$
declare
  alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'; -- sin 0/O/1/I/L
  raw bytea;
  code text;
  i int;
begin
  loop
    raw := uuid_send(gen_random_uuid());
    code := 'C-';
    for i in 0..5 loop
      code := code || substr(alphabet, (get_byte(raw, i) % length(alphabet)) + 1, 1);
    end loop;
    exit when not exists (select 1 from public.profiles p where p.client_code = code);
  end loop;
  return code;
end;
$$;

create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- ---------------------------------------------------------------------
-- Perfiles (1 a 1 con auth.users)
-- ---------------------------------------------------------------------
create table public.profiles (
  id                 uuid primary key references auth.users (id) on delete cascade,
  role               text not null default 'client' check (role in ('admin', 'client')),
  email              text,
  full_name          text check (char_length(full_name) <= 150),
  phone              text check (char_length(phone) <= 30),
  client_code        text not null unique,
  status             text not null default 'invited' check (status in ('invited', 'active', 'suspended')),
  active_session_id  uuid,
  extra_device_slots smallint not null default 0 check (extra_device_slots between 0 and 5),
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);
-- El default va después de crear la tabla porque la función la consulta.
alter table public.profiles alter column client_code set default public.generate_client_code();

-- ---------------------------------------------------------------------
-- Contenido
-- ---------------------------------------------------------------------
create table public.modules (
  id           uuid primary key default gen_random_uuid(),
  title        text not null check (char_length(title) between 1 and 200),
  description  text check (char_length(description) <= 2000),
  is_published boolean not null default false,
  sort_order   int not null default 0,
  created_by   uuid references public.profiles (id) on delete set null,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

create table public.documents (
  id            uuid primary key default gen_random_uuid(),
  module_id     uuid not null references public.modules (id) on delete cascade,
  title         text not null check (char_length(title) between 1 and 200),
  file_type     text not null check (file_type in ('pdf', 'ppt', 'pptx')),
  original_path text not null unique,          -- ruta en el bucket privado; NUNCA visible para clientes
  status        text not null default 'processing' check (status in ('processing', 'ready', 'error')),
  page_count    int check (page_count >= 0),
  error_message text,
  sort_order    int not null default 0,
  created_by    uuid references public.profiles (id) on delete set null,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create index documents_module_id_idx on public.documents (module_id);

create table public.slides (
  id              uuid primary key default gen_random_uuid(),
  document_id     uuid not null references public.documents (id) on delete cascade,
  page_number     int not null check (page_number > 0),
  base_image_path text not null,               -- imagen sin marca; NUNCA visible para clientes
  width           int check (width > 0),
  height          int check (height > 0),
  created_at      timestamptz not null default now(),
  unique (document_id, page_number)
);

-- ---------------------------------------------------------------------
-- Accesos
-- ---------------------------------------------------------------------
create table public.module_access (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references public.profiles (id) on delete cascade,
  module_id  uuid not null references public.modules (id) on delete cascade,
  granted_by uuid references public.profiles (id) on delete set null,
  granted_at timestamptz not null default now(),
  revoked_at timestamptz,
  revoked_by uuid references public.profiles (id) on delete set null,
  check (revoked_at is null or revoked_at >= granted_at)
);
-- Un solo acceso vigente por cliente y módulo
create unique index module_access_active_uidx on public.module_access (user_id, module_id) where revoked_at is null;
create index module_access_module_id_idx on public.module_access (module_id);

-- ---------------------------------------------------------------------
-- Dispositivos y sesiones
-- ---------------------------------------------------------------------
create table public.devices (
  id              uuid primary key default gen_random_uuid(),
  user_id         uuid not null references public.profiles (id) on delete cascade,
  device_key_hash text not null,               -- hash SHA-256 del device_key; el valor real nunca se guarda
  label           text check (char_length(label) <= 100),
  user_agent      text,
  first_seen      timestamptz not null default now(),
  last_seen       timestamptz not null default now(),
  revoked_at      timestamptz,
  revoked_by      uuid references public.profiles (id) on delete set null
);
create unique index devices_active_uidx on public.devices (user_id, device_key_hash) where revoked_at is null;

create table public.device_swaps (
  id                uuid primary key default gen_random_uuid(),
  user_id           uuid not null references public.profiles (id) on delete cascade,
  removed_device_id uuid references public.devices (id) on delete set null,
  created_at        timestamptz not null default now()
);
create index device_swaps_user_created_idx on public.device_swaps (user_id, created_at desc);

create table public.terms_acceptance (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null references public.profiles (id) on delete cascade,
  terms_version text not null check (char_length(terms_version) between 1 and 20),
  accepted_at   timestamptz not null default now(),
  ip            text,
  user_agent    text,
  unique (user_id, terms_version)
);

-- ---------------------------------------------------------------------
-- Monitoreo
-- ---------------------------------------------------------------------
create table public.view_events (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references public.profiles (id) on delete cascade,
  slide_id   uuid references public.slides (id) on delete set null,
  device_id  uuid references public.devices (id) on delete set null,
  ip         text,
  country    text,
  city       text,
  created_at timestamptz not null default now()
);
create index view_events_user_created_idx on public.view_events (user_id, created_at desc);

create table public.security_events (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references public.profiles (id) on delete cascade,
  device_id  uuid references public.devices (id) on delete set null,
  type       text not null check (type in (
               'screenshot_key', 'print_attempt', 'focus_lost', 'context_menu',
               'session_kicked', 'device_limit', 'other')),
  detail     jsonb not null default '{}'::jsonb,
  ip         text,
  created_at timestamptz not null default now()
);
create index security_events_user_created_idx on public.security_events (user_id, created_at desc);

create table public.alerts (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references public.profiles (id) on delete cascade,
  rule        text not null check (rule in (
                'multi_location', 'mass_viewing', 'device_attempts',
                'capture_attempts', 'session_conflicts')),
  evidence    jsonb not null default '{}'::jsonb,
  status      text not null default 'open' check (status in ('open', 'reviewed', 'dismissed')),
  notified_at timestamptz,
  reviewed_by uuid references public.profiles (id) on delete set null,
  reviewed_at timestamptz,
  created_at  timestamptz not null default now()
);
create index alerts_status_created_idx on public.alerts (status, created_at desc);
create index alerts_user_rule_created_idx on public.alerts (user_id, rule, created_at desc);

-- Registro de auditoría: solo se escribe mediante triggers (migración 2).
create table public.audit_log (
  id         bigint generated always as identity primary key,
  actor_id   uuid,
  action     text not null,
  table_name text not null,
  record_id  text,
  old_data   jsonb,
  new_data   jsonb,
  created_at timestamptz not null default now()
);
create index audit_log_created_idx on public.audit_log (created_at desc);

-- ---------------------------------------------------------------------
-- updated_at automático
-- ---------------------------------------------------------------------
create trigger profiles_set_updated_at  before update on public.profiles  for each row execute function public.set_updated_at();
create trigger modules_set_updated_at   before update on public.modules   for each row execute function public.set_updated_at();
create trigger documents_set_updated_at before update on public.documents for each row execute function public.set_updated_at();
