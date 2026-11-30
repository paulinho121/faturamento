import { createClient } from '@supabase/supabase-js'

const url = import.meta.env.VITE_SUPABASE_URL
const anonKey = import.meta.env.VITE_SUPABASE_ANON_KEY

export const isSupabaseConfigured = Boolean(url && anonKey)

if (!isSupabaseConfigured) {
  // eslint-disable-next-line no-console
  console.warn(
    'Supabase não configurado: copie .env.example para .env e preencha VITE_SUPABASE_URL / VITE_SUPABASE_ANON_KEY.'
  )
}

// Endereço com que o app abriu, guardado antes de o Supabase ler e limpar o hash dos links de e-mail
// (convite / recuperação de senha). Serve para mostrar o motivo quando o link vem vencido ou já usado.
export const urlInicial = typeof window !== 'undefined' ? window.location.href : ''

export const supabase = createClient(
  url || 'https://placeholder.supabase.co',
  anonKey || 'placeholder-anon-key'
)
