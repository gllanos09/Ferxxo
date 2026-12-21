-- =====================================================================
-- Promover las cuentas de administración.
-- NO es una migración: se ejecuta UNA vez, a mano, en el SQL Editor de
-- Supabase, después de aplicar las migraciones del paso 2.
-- Reemplaza los correos por los reales.
-- =====================================================================

update public.profiles
   set role = 'admin',
       status = 'active'
 where email in (
   'CORREO_GABRIEL@ejemplo.com',
   'CORREO_ADMIN_2@ejemplo.com'
 );

-- Verificación: deben aparecer exactamente 2 filas
select id, email, role, status, client_code
  from public.profiles
 where role = 'admin';
