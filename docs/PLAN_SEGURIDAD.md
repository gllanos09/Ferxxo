# Plan de seguridad — Plataforma de material médico (PPT/PDF)

> Documento de referencia para construir el proyecto con Claude Code.
> Alcance: **solo seguridad y arquitectura**. El diseño visual se define después.

---

## 1. Objetivo

Plataforma web donde la administradora registra clientes y les habilita módulos (cursos) de material médico en PPT/PDF. Los clientes **solo pueden ver** el material dentro de la página. El objetivo principal es **dificultar al máximo la reventa o el reparto del material** y, si aun así se filtra, **poder identificar al cliente que lo filtró**.

Principio de diseño: ningún sistema web impide al 100 % una captura o una foto a la pantalla. La estrategia combina tres capas:

1. **Prevenir:** el archivo original nunca sale del servidor.
2. **Hacer incómodo el reparto:** límite de dispositivos, una sesión activa, freno a capturas.
3. **Rastrear:** marca de agua invisible por cliente y alertas de uso sospechoso.

---

## 2. Usuarios y roles

| Rol | Quién | Puede |
|---|---|---|
| `admin` | Gabriel y su enamorada (2 cuentas) | Subir material, crear módulos, invitar clientes, asignar/quitar módulos, gestionar dispositivos, ver alertas y auditoría, revelar marcas de agua |
| `client` | Compradores | Ver solo los módulos que tiene asignados, gestionar sus propios dispositivos (con límites) |

- Los admins deben tener **MFA obligatorio (TOTP)**.
- No existe registro público: **solo se entra por invitación**.

---

## 3. Stack (todo en planes gratuitos con uso comercial permitido)

| Pieza | Tecnología | Responsabilidad |
|---|---|---|
| Frontend | React + Vite + TypeScript en **Cloudflare Pages** | Visor del cliente y panel admin. Nunca toca archivos originales |
| Auth / BD / archivos | **Supabase** (free) | Auth con invitaciones, PostgreSQL con **RLS**, Storage privado para originales |
| Servicio de imágenes | Node.js + **sharp** + **LibreOffice headless** + poppler (`pdftoppm`) en Docker, sobre **Oracle Cloud Always Free** (VM ARM) | Conversión PPT/PDF → imágenes, validación de acceso, marca de agua, entrega por URL firmada, detección de anomalías |
| Proxy / HTTPS | Cloudflare (DNS + proxy) + Caddy en la VM | TLS, ocultar IP real de la VM |
| Alertas | WhatsApp (ver sección 6.7) | Avisar a las admins |

Descartados: Vercel Hobby (prohíbe uso comercial), Cloudflare Workers (CPU insuficiente para imágenes), Render free (se duerme, arranque de 30-50 s), LibreOffice en serverless (no funciona).

---

## 4. Flujos principales

### 4.1 Subida de material (admin)
1. La admin sube un PPT o PDF desde el panel.
2. El archivo va **directo al Storage privado de Supabase** (bucket `originals`, sin acceso público).
3. El servicio de imágenes lo descarga con la `service_role` key, lo convierte:
   - PPT/PPTX → PDF con LibreOffice headless.
   - PDF → PNG/WebP por página con `pdftoppm` (resolución fija, por ejemplo 1600 px de ancho).
4. Las **imágenes base (sin marca)** se guardan en disco de la VM (fuera del webroot) o en un bucket privado `slides_base`.
5. Se registran las páginas en la tabla `slides`.

### 4.2 Alta de cliente (admin)
1. La admin crea el cliente (nombre, teléfono, correo) y le asigna módulos.
2. El backend genera un **enlace de invitación de un solo uso** (`auth.admin.generateLink({ type: 'invite' })`) con caducidad de 48 h.
3. La admin envía el enlace al cliente **por WhatsApp** (copiar y pegar). Así no hace falta configurar un SMTP al inicio.
4. El cliente abre el enlace, define su contraseña y acepta los **Términos de uso** (registro de fecha, IP y versión aceptada).

### 4.3 Visualización (cliente)
1. El cliente inicia sesión → se registra o valida su dispositivo (sección 6.3) → se marca como **sesión activa única** (sección 6.4).
2. El visor pide cada diapositiva al servicio de imágenes: `GET /slides/:slideId` con el JWT de Supabase y el `device_id`.
3. El servicio valida, en este orden:
   1. JWT válido y no expirado.
   2. `session_id` del JWT = sesión activa del usuario.
   3. `device_id` registrado y no revocado para ese usuario.
   4. El usuario tiene el módulo de esa diapositiva asignado y vigente.
   5. Límite de velocidad no excedido.
4. Si todo es correcto, genera (o toma de caché) la imagen **con la marca invisible del cliente** y responde con una **URL firmada de 5 minutos** ligada a ese usuario.
5. Se registra un `view_event`.

### 4.4 Filtración detectada
1. Llega una captura o foto sospechosa.
2. Un admin la sube a la herramienta interna **"Revelar marca"** del panel (o la abre en un editor y sube contraste/niveles).
3. El sistema lee el código y lo traduce a un cliente.
4. La admin decide: suspender la cuenta, quitar módulos o avisar al cliente.

---

## 5. Modelo de datos (borrador)

```
profiles        (id = auth.users.id, role, full_name, phone, client_code, status[active|suspended],
                 active_session_id, extra_device_slots, created_at)
modules         (id, title, description, created_by, created_at)
documents       (id, module_id, original_path, file_type[ppt|pdf], status[processing|ready|error], created_at)
slides          (id, document_id, page_number, base_image_path, width, height)
module_access   (id, user_id, module_id, granted_by, granted_at, revoked_at)
devices         (id, user_id, device_key_hash, label, user_agent, first_seen, last_seen, revoked_at)
device_swaps    (id, user_id, removed_device_id, created_at)          -- para el límite de 1 cambio / 30 días
terms_acceptance(id, user_id, terms_version, accepted_at, ip)
view_events     (id, user_id, slide_id, device_id, ip, country, city, created_at)
security_events (id, user_id, type, detail jsonb, created_at)          -- intento de captura, impresión, etc.
alerts          (id, user_id, rule, evidence jsonb, status[open|reviewed|dismissed], notified_at, reviewed_by)
audit_log       (id, actor_id, action, target, detail jsonb, created_at) -- toda acción admin
```

**RLS (obligatorio en todas las tablas):**
- `client` solo lee su propio `profile`, sus `devices`, sus `module_access` y los `modules`/`slides` de módulos asignados (metadatos, nunca rutas de archivos).
- Las columnas `original_path` y `base_image_path` **nunca** se exponen al cliente (usar vistas o RPC que las excluyan).
- `client` no puede escribir en `module_access`, `profiles.role`, `profiles.status` ni `extra_device_slots`.
- Escrituras sensibles solo vía servicio de imágenes o funciones `security definer` que verifican `role = 'admin'`.

---

## 6. Controles de seguridad

### 6.1 El original nunca sale
- Buckets `originals` y `slides_base` **privados**. Sin URLs públicas.
- La `service_role` key de Supabase vive **solo en la VM** (variable de entorno). Nunca en el frontend ni en el repo.
- El cliente solo recibe imágenes ya marcadas, mediante URL firmada de corta duración.

### 6.2 Marca de agua invisible (forense)
Se incrusta **en el servidor con sharp**. Nunca como capa CSS.

- **Capa A — mosaico casi transparente:** el `client_code` (por ejemplo `C-0147`) repetido en diagonal sobre toda la imagen con una opacidad de 2-3 %. Invisible a simple vista y legible al subir contraste/niveles. Resiste capturas y la compresión de WhatsApp.
- **Capa B — patrón de puntos:** puntos de 1-2 px con un color casi idéntico al fondo, en posiciones que codifican el `client_code` con corrección de errores, repetidos en varias zonas. Permite identificar al cliente con solo un fragmento de la imagen.
- `client_code` **aleatorio, no secuencial ni adivinable** (ej. `C-7KQ2XM`), generado por la BD al crear el perfil. El `WATERMARK_SECRET` de la VM se usa para cifrar el patrón de puntos.
- Caché de imágenes marcadas por `(user_id, slide_id)` con TTL corto, para no reprocesar en cada vista.
- No usar esteganografía de bits menos significativos: la recompresión la destruye.
- Herramienta admin **"Revelar marca"**: realza el contraste y decodifica el patrón de puntos.

### 6.3 Dispositivos (máximo 2)
- Al primer login en un navegador se genera un `device_key` aleatorio (UUID) que se guarda en localStorage + IndexedDB. En BD se guarda solo su **hash**.
- El 1.º y el 2.º dispositivo se registran **automáticamente**.
- 3.er dispositivo → pantalla "Llegaste al límite": el cliente elige cuál quitar. **Máximo 1 cambio cada 30 días** (`device_swaps`).
- La admin puede: dar ranuras extra (`extra_device_slots`), revocar o reiniciar dispositivos con un clic.
- Si el usuario borra los datos del navegador, cuenta como dispositivo nuevo. Es aceptable y queda sujeto al mismo límite.

### 6.4 Una sesión activa a la vez
- Al iniciar sesión se guarda el `session_id` del JWT en `profiles.active_session_id`.
- El servicio de imágenes rechaza (401) cualquier petición cuyo `session_id` no coincida → el frontend cierra la sesión y muestra "Tu cuenta se abrió en otro dispositivo".
- Al legítimo dueño no le molesta. A quien comparte la cuenta le resulta muy incómodo.

### 6.5 Freno de capturas en el navegador (disuasión, no garantía)
- Renderizar las diapositivas en `<canvas>` (no `<img>`), sin URL visible que se pueda copiar.
- **Difuminar** el visor al perder el foco (`blur`, `visibilitychange`), por ejemplo al abrir la herramienta de recortes o cambiar de ventana.
- Detectar la tecla `PrintScreen` (keyup) → difuminar y registrar un `security_event`.
- `@media print { body { display: none } }` → imprimir sale en blanco. Interceptar Ctrl+P.
- Desactivar clic derecho, selección y arrastrar sobre el visor.
- Registrar estos intentos para el motor de alertas.
- **Limitación conocida:** en celular (botones físicos) y con fotos a la pantalla no se detecta nada. Para eso está la marca de agua.

### 6.6 Límite de velocidad y anomalías
- Rate limit en el servicio de imágenes: por ejemplo, 30 diapositivas por minuto por usuario (ajustable).
- Reglas de alerta (umbrales iniciales, ajustables):
  | Regla | Disparador |
  |---|---|
  | Ubicaciones múltiples | IPs de 2 o más ciudades distintas en 24 h |
  | Recorrido masivo | Más de 150 diapositivas en 10 min |
  | Dispositivos | 3 o más intentos de dispositivo nuevo en 7 días |
  | Capturas | 5 o más `security_events` de captura en 1 h |
  | Sesiones | 5 o más expulsiones por sesión concurrente en 24 h |
- **No bloquean automáticamente.** Crean una `alert` y notifican a las admins, que deciden en el panel (suspender, ignorar, quitar módulos).
- Deduplicar: máximo 1 notificación por regla, por usuario y por día.

### 6.7 Notificaciones por WhatsApp
Opciones, de menor a mayor esfuerzo:
1. **CallMeBot (gratis):** API sencilla para enviarse notificaciones al propio número. Cada admin lo activa una vez desde su WhatsApp. Ideal para empezar.
2. **WhatsApp Cloud API (Meta, oficial):** robusta, pero los mensajes iniciados por el negocio (plantillas) tienen un costo por mensaje y requiere verificación. Para cuando el negocio crezca.
3. **Evitar** las librerías no oficiales (Baileys / Evolution API) sobre un número personal: hay riesgo de que bloqueen el número.

Implementar detrás de una interfaz `Notifier` para poder cambiar de proveedor sin tocar el resto.

Formato del mensaje: `⚠️ Alerta: [cliente] — [regla] — [evidencia breve] — Revisar en el panel: [link]`

### 6.8 Seguridad de las admins y auditoría
- MFA TOTP obligatorio para el rol `admin` (Supabase Auth MFA). Exigir nivel `aal2` en las rutas admin.
- Toda acción admin queda en `audit_log` (quién, qué, cuándo).
- Sesiones admin con expiración más corta.

### 6.9 Infraestructura (VM Oracle)
- SSH solo con llave, sin password ni root login.
- Firewall: puerto 443 abierto **solo a los rangos IP de Cloudflare**; SSH restringido.
- Actualizaciones automáticas de seguridad (`unattended-upgrades`).
- Contenedores sin privilegios. LibreOffice aislado en su propio contenedor con un tiempo máximo de ejecución.
- Validar los archivos subidos: tipo real (magic bytes), tamaño máximo y extensión.
- Backups: Supabase (BD) + copia periódica de `slides_base`.
- Secretos en `.env` fuera del repo. `.gitignore` estricto.

### 6.10 Respaldo legal (disuasión)
- Términos de uso aceptados al activar la cuenta: uso personal, prohibición de reventa o reparto, aviso de que el material está **marcado y es rastreable**, y consecuencias (suspensión sin reembolso).
- Aviso de privacidad: se registran IP, dispositivo y actividad con fines de seguridad (Ley 29733 de Protección de Datos Personales del Perú).
- Validar textos con un abogado si el negocio crece. *Esto no es asesoría legal.*

---

## 7. Casos límite

| Caso | Comportamiento |
|---|---|
| Cliente cambia de celular | Quita el dispositivo antiguo desde su perfil (si no hizo un cambio en los últimos 30 días); si no puede, pide a la admin que lo reinicie |
| Invitación caducada | La admin genera un nuevo enlace desde el panel |
| Cliente olvida su contraseña | Reset estándar de Supabase (requiere SMTP; ver pendientes) o la admin genera un enlace de recuperación y lo envía por WhatsApp |
| Se quita un módulo | Acceso revocado al instante: la siguiente petición de diapositiva da 403 |
| Cuenta suspendida | Todas las peticiones dan 403 y se cierra la sesión |
| Archivo corrupto o conversión fallida | `documents.status = error` y aviso a la admin en el panel |
| Dos clientes comparten una foto recortada | El patrón de puntos permite identificar al cliente con un fragmento |
| Admin pierde su teléfono (MFA) | Códigos de recuperación guardados al activar MFA; la otra admin puede resetear |

---

## 8. Criterios de calidad (checklist de pruebas)

- [ ] Ninguna respuesta del frontend ni de la API contiene rutas o URLs de los originales.
- [ ] Una URL de imagen copiada deja de funcionar a los 5 minutos y no funciona con otra cuenta.
- [ ] Un cliente no puede leer, con la anon key, módulos que no tiene asignados (probar RLS desde la consola del navegador).
- [ ] Un 3.er dispositivo queda bloqueado y el cambio respeta los 30 días.
- [ ] Iniciar sesión en el dispositivo B expulsa al A en su siguiente petición.
- [ ] La marca invisible se revela en: captura de PC, captura de celular, imagen reenviada por WhatsApp y foto a la pantalla (esta última, al menos con el patrón de puntos).
- [ ] La marca no se nota a simple vista en pantallas de brillo alto.
- [ ] Imprimir muestra una hoja en blanco.
- [ ] Cada regla de anomalía dispara una alerta por WhatsApp a ambas admins, sin duplicados.
- [ ] Las rutas admin exigen MFA.
- [ ] La `service_role` key no aparece en el bundle del frontend (buscar en el build).

---

## 9. Riesgos y pendientes

- **Fotos a la pantalla con otro celular:** imposibles de bloquear. Mitigación: marca forense + términos de uso.
- **Proveedor de WhatsApp:** confirmar que CallMeBot sigue disponible y estable; plan B, Cloud API.
- **SMTP:** el correo por defecto de Supabase tiene un límite muy bajo. Para resets por correo, configurar un SMTP gratuito (por ejemplo Resend) o usar siempre enlaces generados por la admin vía WhatsApp.
- **Alta en Oracle Cloud:** a veces no hay capacidad ARM en la región; probar otra región o reintentar.
- **Pausa de Supabase free:** el proyecto se pausa tras 7 días sin actividad (con clientes reales no debería pasar).
- **Umbrales de alerta:** se calibrarán con el uso real.
- **Fase futura:** app Android nativa con `FLAG_SECURE` (bloqueo real de capturas y grabación). En iOS solo es posible detectar.

---

## 10. Plan de construcción (orden recomendado)

1. **Infra base:** repo, proyecto Supabase, VM Oracle con Docker + Caddy + firewall, Cloudflare.
2. **Auth y roles:** invitaciones por enlace, términos de uso, MFA para admins, tablas + RLS.
3. **Pipeline de material:** subida → conversión LibreOffice/pdftoppm → `slides`.
4. **Servicio de imágenes:** validación (JWT, sesión, módulo), marca de agua A + B, caché, URL firmada, rate limit.
5. **Dispositivos y sesión única.**
6. **Visor endurecido:** canvas, difuminado, bloqueo de impresión y registro de `security_events`.
7. **Motor de alertas + Notifier WhatsApp.**
8. **Panel admin:** clientes, módulos, dispositivos, alertas, auditoría, "Revelar marca".
9. **Pruebas** con el checklist de la sección 8.
10. *(Fase 2)* App Android con `FLAG_SECURE`.
