import { useEffect, useState, type FormEvent } from 'react'
import { useNavigate } from 'react-router-dom'
import { useAuth } from '../auth/AuthContext'
import { supabase, urlInicial } from '../lib/supabaseClient'
import { SENHA_MINIMA, erroDoLink, traduzirErroSenha, validarNovaSenha } from '../lib/senha'

// Página de destino dos links do Supabase: convite (primeiro acesso) e "Esqueci minha senha".
// O SDK lê o token do link e cria a sessão antes desta tela montar — a pessoa já está autenticada aqui,
// só precisa escolher a senha. Se o link veio vencido ou já usado, a tela explica e oferece pedir outro.
export function SetPasswordPage() {
  const { session, loading } = useAuth()
  const navigate = useNavigate()
  const [password, setPassword] = useState('')
  const [confirm, setConfirm] = useState('')
  const [mostrar, setMostrar] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [submitting, setSubmitting] = useState(false)
  const [done, setDone] = useState(false)
  const [erroLink] = useState(() => erroDoLink(urlInicial) ?? erroDoLink(window.location.href))
  const recuperacao = new URLSearchParams(window.location.search).has('recuperacao') || /type=recovery/.test(urlInicial)

  useEffect(() => {
    if (done) {
      const t = setTimeout(() => navigate('/', { replace: true }), 1200)
      return () => clearTimeout(t)
    }
  }, [done, navigate])

  async function handleSubmit(e: FormEvent) {
    e.preventDefault()
    setError(null)
    const invalida = validarNovaSenha(password, confirm)
    if (invalida) {
      setError(invalida)
      return
    }
    setSubmitting(true)
    const { error } = await supabase.auth.updateUser({ password })
    setSubmitting(false)
    if (error) {
      setError(traduzirErroSenha(error.message))
      return
    }
    setDone(true)
  }

  if (loading) {
    return (
      <div className="flex min-h-screen items-center justify-center bg-background">
        <span className="material-symbols-outlined animate-spin text-primary text-[32px]">progress_activity</span>
      </div>
    )
  }

  if (!session) {
    return (
      <div className="flex min-h-screen items-center justify-center bg-background px-margin-mobile">
        <div className="w-full max-w-sm text-center">
          <span className="material-symbols-outlined text-error text-[40px]">link_off</span>
          <h1 className="mt-sm font-title-md text-title-md text-on-surface">Link inválido ou expirado</h1>
          <p className="mt-xs font-body-md text-body-md text-on-surface-variant">
            {erroLink ?? 'Este link não é mais válido.'} Peça um novo link e use o mais recente que chegar no seu e-mail.
          </p>
          <button
            type="button"
            onClick={() => navigate('/login?esqueci=1', { replace: true })}
            className="mt-lg w-full rounded-full bg-primary py-sm font-title-md text-title-md text-on-primary transition-opacity hover:opacity-90"
          >
            Pedir um novo link
          </button>
          <button
            type="button"
            onClick={() => navigate('/login', { replace: true })}
            className="mt-sm w-full text-center font-label-md text-label-md text-on-surface-variant hover:underline"
          >
            Voltar para o login
          </button>
        </div>
      </div>
    )
  }

  const tipo = mostrar ? 'text' : 'password'
  const campo =
    'w-full rounded border border-outline-variant bg-surface-container-low px-md py-sm font-body-md text-body-md text-on-surface outline-none focus:border-primary transition-colors'

  return (
    <div className="flex min-h-screen items-center justify-center bg-background px-margin-mobile">
      <div className="w-full max-w-sm">
        <div className="mb-xl text-center">
          <div className="mx-auto mb-md flex h-14 w-14 items-center justify-center rounded-full bg-primary-container">
            <span className="material-symbols-outlined text-on-primary-container text-[28px]">lock</span>
          </div>
          <h1 className="font-headline-lg text-headline-lg text-on-surface">{recuperacao ? 'Crie uma nova senha' : 'Crie sua senha'}</h1>
          <p className="mt-xs font-body-md text-body-md text-on-surface-variant">{session.user.email}</p>
        </div>

        {done ? (
          <div className="bg-surface-container-lowest border border-outline-variant rounded-xl shadow-level2 p-lg text-center">
            <span className="material-symbols-outlined text-tertiary text-[32px]">check_circle</span>
            <p className="mt-sm font-body-md text-body-md text-on-surface">Senha salva! Entrando…</p>
          </div>
        ) : (
          <form
            onSubmit={handleSubmit}
            className="bg-surface-container-lowest border border-outline-variant rounded-xl shadow-level2 p-lg space-y-md"
          >
            <div>
              <label htmlFor="password" className="mb-xs block font-label-md text-label-md text-on-surface-variant">
                Nova senha
              </label>
              <input
                id="password"
                type={tipo}
                required
                autoComplete="new-password"
                value={password}
                onChange={(e) => setPassword(e.target.value)}
                className={campo}
                placeholder={`mínimo ${SENHA_MINIMA} caracteres`}
              />
            </div>
            <div>
              <label htmlFor="confirm" className="mb-xs block font-label-md text-label-md text-on-surface-variant">
                Confirme a senha
              </label>
              <input
                id="confirm"
                type={tipo}
                required
                autoComplete="new-password"
                value={confirm}
                onChange={(e) => setConfirm(e.target.value)}
                className={campo}
                placeholder="repita a senha"
              />
            </div>
            <label className="flex items-center gap-xs font-label-md text-label-md text-on-surface-variant">
              <input type="checkbox" checked={mostrar} onChange={(e) => setMostrar(e.target.checked)} />
              Mostrar senhas
            </label>

            {error && (
              <p className="rounded bg-error-container px-md py-sm font-label-md text-label-md text-on-error-container">
                {error}
              </p>
            )}

            <button
              type="submit"
              disabled={submitting}
              className="w-full rounded-full bg-primary py-sm font-title-md text-title-md text-on-primary transition-opacity hover:opacity-90 disabled:opacity-50"
            >
              {submitting ? 'Salvando…' : 'Salvar senha e entrar'}
            </button>
          </form>
        )}
      </div>
    </div>
  )
}
