import { createContext, useContext, useEffect, useState, type ReactNode } from 'react'
import { useNavigate } from 'react-router-dom'
import type { Session } from '@supabase/supabase-js'
import { supabase } from '../lib/supabaseClient'
import type { Profile } from '../types/domain'

interface AuthState {
  session: Session | null
  profile: Profile | null
  loading: boolean
  signIn: (email: string, password: string) => Promise<{ error: string | null }>
  signOut: () => Promise<void>
}

const AuthContext = createContext<AuthState | undefined>(undefined)

export function AuthProvider({ children }: { children: ReactNode }) {
  const [session, setSession] = useState<Session | null>(null)
  const [profile, setProfile] = useState<Profile | null>(null)
  const [loading, setLoading] = useState(true)
  const navigate = useNavigate()

  useEffect(() => {
    let mounted = true

    supabase.auth.getSession().then(({ data }) => {
      if (!mounted) return
      setSession(data.session)
      if (!data.session) setLoading(false)
    })

    const { data: sub } = supabase.auth.onAuthStateChange((event, newSession) => {
      // Link de "Esqueci minha senha": mesmo que o Supabase devolva a pessoa para outra página (ex.: a inicial,
      // quando o endereço de retorno não está liberado no painel), ela vai direto criar a senha nova.
      if (event === 'PASSWORD_RECOVERY' && window.location.pathname !== '/definir-senha') {
        navigate('/definir-senha?recuperacao=1', { replace: true })
      }
      setSession(newSession)
      if (!newSession) {
        setProfile(null)
        setLoading(false)
      }
    })

    return () => {
      mounted = false
      sub.subscription.unsubscribe()
    }
  }, [])

  useEffect(() => {
    if (!session) return
    let mounted = true
    setLoading(true)
    supabase
      .from('profiles')
      .select('id, full_name, role, modulos_extra, pode_orientar_pedidos')
      .eq('id', session.user.id)
      .single()
      .then(({ data, error }) => {
        if (!mounted) return
        if (error) {
          console.error('Falha ao carregar perfil:', error.message)
          setProfile(null)
        } else {
          setProfile(data as Profile)
        }
        setLoading(false)
      })
    return () => {
      mounted = false
    }
    // Depende só do id do usuário, não do objeto `session` inteiro — o
    // Supabase troca esse objeto (nova referência) a cada renovação de
    // token, o que acontece sempre que a aba volta a ficar visível depois
    // de minimizada. Se esse efeito rodasse a cada renovação, `loading`
    // voltaria a `true`, a tela inteira desmontaria (RequireRole mostra só
    // um spinner enquanto loading=true) e qualquer formulário em andamento
    // era perdido — era exatamente o bug de "perde tudo ao minimizar".
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [session?.user.id])

  async function signIn(email: string, password: string) {
    const { error } = await supabase.auth.signInWithPassword({ email, password })
    return { error: error?.message ?? null }
  }

  async function signOut() {
    await supabase.auth.signOut()
  }

  return (
    <AuthContext.Provider value={{ session, profile, loading, signIn, signOut }}>
      {children}
    </AuthContext.Provider>
  )
}

export function useAuth() {
  const ctx = useContext(AuthContext)
  if (!ctx) throw new Error('useAuth deve ser usado dentro de <AuthProvider>')
  return ctx
}
