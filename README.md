# Plataforma de material de estudio (PPT/PDF)

Acceso solo por invitación, visualización dentro de la web y protección contra reventa.
Plan completo: [`docs/PLAN_SEGURIDAD.md`](docs/PLAN_SEGURIDAD.md). Reglas para Claude Code: [`CLAUDE.md`](CLAUDE.md).

## Estructura

```
frontend/          React + Vite + TypeScript (Cloudflare Pages)
image-service/     Node + Fastify: conversión, marca de agua y entrega de diapositivas (Docker)
infra/             docker-compose y Caddy para la VM de Oracle Cloud
supabase/          Migraciones de base de datos (tablas + RLS)
docs/              Plan de seguridad
```

## Estado

- [x] Paso 1 — Estructura del repo y esqueletos (este commit)
- [~] Paso 2 — Tablas + RLS + roles (migraciones listas y probadas); falta UI de invitación y MFA
- [ ] Paso 3 — Pipeline de subida y conversión
- [ ] Paso 4 — Servicio de imágenes con marca de agua
- [ ] Paso 5 — Dispositivos y sesión única
- [ ] Paso 6 — Visor endurecido
- [ ] Paso 7 — Alertas por WhatsApp
- [ ] Paso 8 — Panel admin
- [ ] Paso 9 — Pruebas

## Desarrollo local (Windows)

Requisitos: Node 22+, Git.

```powershell
# Frontend
cd frontend
copy .env.example .env.local   # y completa los valores
npm install
npm run dev                    # http://localhost:5173

# Servicio de imágenes (otra terminal)
cd image-service
copy .env.example .env         # y completa los valores
npm install
npm run dev                    # http://localhost:3000/health
```

Para desarrollo local, en `frontend/.env.local` pon `VITE_IMAGE_SERVICE_URL=http://localhost:3000`.

## Tareas manuales (requieren tus cuentas)

1. **Supabase** — crear proyecto en https://supabase.com
   - Copiar `Project URL` y la **publishable key** (`sb_publishable_...`) → `frontend/.env.local`.
   - Copiar la **secret key** (`sb_secret_...`) → solo `image-service/.env`.
   - Authentication → desactivar *Allow new users to sign up* (solo invitaciones).
2. **Oracle Cloud Always Free** — crear VM Ampere A1 (ARM), Ubuntu 24.04.
   - SSH solo con llave; instalar Docker y Docker Compose.
   - Abrir solo el puerto 443 (y restringirlo a los rangos IP de Cloudflare).
3. **Cloudflare**
   - Añadir el dominio; registro `A` de `img.TU-DOMINIO.com` → IP de la VM (proxy activado, nube naranja).
   - SSL/TLS → modo **Full (strict)** y generar un **Origin Certificate** → guardarlo como `infra/certs/origin.pem` y `infra/certs/origin.key` en la VM.
   - Pages → conectar el repo, carpeta raíz `frontend`, comando `npm run build`, salida `dist`, y las variables `VITE_*`.
4. **Generar el secreto de marca de agua** (en la VM):
   ```bash
   node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"
   ```

## Despliegue del servicio de imágenes (VM)

```bash
git clone <tu-repo> && cd <tu-repo>
cp image-service/.env.example image-service/.env   # completar con valores de producción
cd infra && docker compose up -d --build
curl -k https://localhost/health -H "Host: img.TU-DOMINIO.com"
```
