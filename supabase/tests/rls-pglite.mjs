// =====================================================================
// Pruebas de seguridad de las migraciones (RLS, permisos, triggers).
// Corre las migraciones en un PostgreSQL embebido (PGlite) con stubs
// mínimos de auth y storage de Supabase, y verifica qué puede hacer cada rol.
//
// Uso (desde la raíz del repo):
//   cd supabase/tests && npm install && npm test
// Debe terminar con "0 FALLAS". Ejecutar tras cada migración nueva.
// =====================================================================
import { PGlite } from '@electric-sql/pglite';
import { readFileSync, readdirSync } from 'node:fs';

const MIG = process.argv[2];
const db = new PGlite();

const stub = `
create role anon nologin; create role authenticated nologin; create role service_role nologin bypassrls;
create schema auth; create schema storage;
grant usage on schema public to anon, authenticated, service_role;
grant usage on schema auth to anon, authenticated, service_role;
grant usage on schema storage to anon, authenticated, service_role;
create table auth.users (id uuid primary key default gen_random_uuid(), email text, raw_user_meta_data jsonb default '{}');
create function auth.jwt() returns jsonb language sql stable as $$ select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb $$;
create function auth.uid() returns uuid language sql stable as $$ select nullif(auth.jwt() ->> 'sub', '')::uuid $$;
grant execute on function auth.jwt(), auth.uid() to anon, authenticated, service_role;
create table storage.buckets (id text primary key, name text, public boolean, file_size_limit bigint, allowed_mime_types text[]);
create table storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text);
alter table storage.objects enable row level security;
grant all on storage.objects to authenticated;
`;
await db.exec(stub);

for (const f of readdirSync(MIG).filter(f => f.endsWith('.sql')).sort()) {
  try { await db.exec(readFileSync(`${MIG}/${f}`, 'utf8')); console.log('APLICADA', f); }
  catch (e) { console.log('ERROR EN', f, '->', e.message); process.exit(1); }
}

let pass = 0, fail = 0;
const ok = (name, cond, extra='') => { cond ? pass++ : fail++; console.log(`${cond ? 'OK  ' : 'FALLA'} ${name} ${extra}`); };

async function as(role, claims, sql, params=[]) {
  await db.exec('reset role');
  await db.query(`select set_config('request.jwt.claims', $1, false)`, [claims ? JSON.stringify(claims) : '']);
  await db.query(`select set_config('request.headers', $1, false)`, [JSON.stringify({'cf-connecting-ip':'190.1.2.3','user-agent':'test'})]);
  if (role) await db.exec(`set role ${role}`);
  try { return { rows: (await db.query(sql, params)).rows }; }
  catch (e) { return { error: e.message }; }
  finally { await db.exec('reset role'); }
}

// Usuarios
const u = async (email) => (await db.query(`insert into auth.users(email, raw_user_meta_data) values ($1, '{"full_name":"Prueba"}') returning id`, [email])).rows[0].id;
const A = await u('admin@x.com'), C1 = await u('c1@x.com'), C2 = await u('c2@x.com');
const prof = (await db.query(`select count(*)::int n, count(distinct client_code)::int codes, bool_and(client_code ~ '^C-[A-Z2-9]{6}$') fmt, bool_and(role='client' and status='invited') def from public.profiles`)).rows[0];
ok('trigger crea perfiles client/invited con código único', prof.n===3 && prof.codes===3 && prof.fmt && prof.def, JSON.stringify(prof));

await db.query(`update public.profiles set role='admin', status='active' where email='admin@x.com'`);
const admin1 = {sub:A, role:'authenticated', aal:'aal1'}, admin2 = {sub:A, role:'authenticated', aal:'aal2'};
const c1 = {sub:C1, role:'authenticated', aal:'aal1'}, c2 = {sub:C2, role:'authenticated', aal:'aal1'};

let r = await as('authenticated', admin1, `insert into public.modules(title, is_published) values ('X', true) returning id`);
ok('admin SIN MFA no puede crear módulos', !!r.error, r.error ?? '');

r = await as('authenticated', admin2, `insert into public.modules(title, is_published, created_by) values ('Farmacología', true, $1) returning id`, [A]);
ok('admin CON MFA crea módulo', !r.error, r.error ?? '');
const MOD = r.rows?.[0]?.id;

r = await as('authenticated', admin2, `insert into public.documents(module_id, title, file_type, original_path, created_by) values ($1,'Tema 1','pptx','mod/tema1.pptx',$2) returning id`, [MOD, A]);
ok('admin crea documento', !r.error, r.error ?? '');
const DOC = r.rows?.[0]?.id;
// el servicio (superusuario aquí) procesa el documento
await db.query(`update public.documents set status='ready', page_count=1 where id=$1`, [DOC]);
await db.query(`insert into public.slides(document_id, page_number, base_image_path, width, height) values ($1,1,'base/x/1.webp',1600,900)`, [DOC]);

r = await as('authenticated', admin2, `insert into public.module_access(user_id, module_id, granted_by) values ($1,$2,$3) returning id`, [C1, MOD, A]);
ok('admin otorga acceso a C1', !r.error, r.error ?? '');
r = await as('authenticated', admin2, `insert into public.module_access(user_id, module_id, granted_by) values ($1,$2,$3)`, [C2, MOD, C1]);
ok('admin no puede falsificar granted_by', !!r.error, r.error ?? '');

r = await as('authenticated', c1, `select id from public.modules`);
ok('C1 invitado (sin aceptar términos) no ve módulos', r.rows?.length===0, JSON.stringify(r));
r = await as('authenticated', c1, `select public.accept_terms('v1')`);
ok('C1 acepta términos', !r.error, r.error ?? '');
const ta = (await db.query(`select ip from public.terms_acceptance where user_id=$1`, [C1])).rows[0];
ok('se guarda IP de aceptación', ta?.ip==='190.1.2.3', JSON.stringify(ta));
r = await as('authenticated', c1, `select id from public.modules`);
ok('C1 activo ve su módulo', r.rows?.length===1);
r = await as('authenticated', c1, `select id, title from public.documents`);
ok('C1 ve el documento listo', r.rows?.length===1, r.error ?? '');
r = await as('authenticated', c1, `select original_path from public.documents`);
ok('C1 NO puede leer original_path', !!r.error, r.error ?? '');
r = await as('authenticated', admin2, `select original_path from public.documents`);
ok('ni el admin lee original_path por la API', !!r.error);
r = await as('authenticated', c1, `select id, page_number from public.slides`);
ok('C1 ve metadatos de la diapositiva', r.rows?.length===1, r.error ?? '');
r = await as('authenticated', c1, `select base_image_path from public.slides`);
ok('C1 NO puede leer base_image_path', !!r.error);

r = await as('authenticated', c2, `select public.accept_terms('v1')`);
r = await as('authenticated', c2, `select id from public.modules`);
ok('C2 sin acceso no ve el módulo', r.rows?.length===0);
r = await as('authenticated', c2, `select id from public.profiles`);
ok('C2 solo ve su propio perfil', r.rows?.length===1);

r = await as('authenticated', c1, `update public.profiles set role='admin' where id=$1`, [C1]);
ok('C1 no puede hacerse admin (sin permiso sobre role)', !!r.error, r.error ?? '');
r = await as('authenticated', c1, `update public.profiles set extra_device_slots=5 where id=$1 returning id`, [C1]);
ok('C1 no puede darse dispositivos extra', !!r.error || r.rows.length===0);
r = await as('authenticated', c1, `insert into public.module_access(user_id, module_id, granted_by) values ($1,$2,$1)`, [C1, MOD]);
ok('C1 no puede otorgarse módulos', !!r.error);
r = await as('authenticated', c1, `insert into public.modules(title) values ('hack')`);
ok('C1 no puede crear módulos', !!r.error);
r = await as('authenticated', c1, `select * from public.audit_log`);
ok('C1 no ve auditoría', r.rows?.length===0 || !!r.error);
r = await as('authenticated', c1, `insert into storage.objects(bucket_id, name) values ('originals','x.pdf')`);
ok('C1 no puede subir a originals', !!r.error, r.error ?? '');
r = await as('authenticated', admin2, `insert into storage.objects(bucket_id, name) values ('originals','y.pdf')`);
ok('admin con MFA sube a originals', !r.error, r.error ?? '');
r = await as('anon', null, `select id from public.modules`);
ok('anon no tiene acceso', !!r.error);

// Suspensión y revocación
await as('authenticated', admin2, `update public.profiles set status='suspended' where id=$1`, [C1]);
r = await as('authenticated', c1, `select id from public.modules`);
ok('C1 suspendido deja de ver módulos', r.rows?.length===0);
await as('authenticated', c1, `select public.accept_terms('v2')`);
const st = (await db.query(`select status from public.profiles where id=$1`, [C1])).rows[0].status;
ok('suspendido no se reactiva aceptando términos', st==='suspended');
await db.query(`update public.profiles set status='active' where id=$1`, [C1]);
r = await as('authenticated', admin2, `update public.module_access set revoked_at=now(), revoked_by=$1 where user_id=$2 returning id`, [A, C1]);
ok('admin revoca acceso', r.rows?.length===1, r.error ?? '');
r = await as('authenticated', c1, `select id from public.modules`);
ok('C1 con acceso revocado deja de ver', r.rows?.length===0);

const aud = (await db.query(`select table_name, action, count(*)::int n from public.audit_log group by 1,2 order by 1,2`)).rows;
ok('auditoría registra acciones admin', aud.length>=3, JSON.stringify(aud));
r = await as('authenticated', admin2, `select count(*)::int n from public.audit_log`);
ok('admin con MFA ve auditoría', r.rows?.[0]?.n > 0);

console.log(`\nResultado: ${pass} OK, ${fail} FALLAS`);
process.exit(fail ? 1 : 0);
