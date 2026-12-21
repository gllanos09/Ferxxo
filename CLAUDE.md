# CLAUDE.md

Proyecto: plataforma web para ver material médico (PPT/PDF) con acceso por invitación y protección contra reventa.

## Fuente de verdad
- Antes de cualquier tarea, lee `docs/PLAN_SEGURIDAD.md`. Ahí están la arquitectura, el modelo de datos, los controles de seguridad y el orden de construcción.
- Si una tarea contradice ese plan, avisa antes de implementar.

## Stack
- Frontend: React + Vite + TypeScript (Cloudflare Pages)
- Auth/BD/Storage: Supabase (PostgreSQL con RLS)
- Servicio de imágenes: Node.js + sharp + LibreOffice + poppler en Docker (VM Oracle Cloud)

## Reglas no negociables
- Nunca exponer rutas ni URLs de archivos originales o de imágenes base al cliente.
- La marca de agua se aplica en el servidor (sharp), nunca con CSS.
- La secret key de Supabase (`sb_secret_...`) y el secreto HMAC solo existen en la VM (`.env`), nunca en el frontend ni en git.
- Toda tabla nueva lleva RLS activado y políticas explícitas.
- Toda acción admin se registra en `audit_log`.
- Las alertas de anomalías notifican; no bloquean automáticamente.

## Convenciones
- Idioma del código: inglés. Textos de interfaz y comentarios de negocio: español.
- Entregar archivos completos, no fragmentos.
- Migraciones de BD versionadas en `supabase/migrations/`.

## Base de datos (Supabase)
- Permisos por columna: en `documents`, `slides` y `devices` NO usar `select('*')`; listar columnas. `original_path`, `base_image_path` y `device_key_hash` no son legibles desde la API (ni por admins).
- Los permisos de admin exigen MFA (`aal2`) además de `role = 'admin'` (función `public.is_admin()`).
- El rol `admin` solo se asigna por SQL (`supabase/scripts/promover_admins.sql`), nunca desde la API.
- Los clientes nacen `invited`; pasan a `active` al llamar `rpc('accept_terms', { p_terms_version })`.
- Al insertar en `documents` y `module_access`, enviar `created_by` / `granted_by` = id del usuario actual (las políticas lo validan).
- Tras cada migración nueva: `cd supabase/tests && npm test` debe dar 0 FALLAS, y aplicar con `npx supabase db push --remote` (sin `--remote` la CLI apunta a una BD local).
