import { createClient } from '@supabase/supabase-js';
import { env } from './env';

// Cliente con la clave pública. Toda la protección de datos depende de RLS en la BD.
export const supabase = createClient(env.supabaseUrl, env.supabasePublishableKey, {
  auth: {
    persistSession: true,
    autoRefreshToken: true,
    detectSessionInUrl: true, // necesario para los enlaces de invitación
  },
});
