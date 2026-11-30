import { useState, type FormEvent } from 'react'
import { Modal } from '../ui/Modal'
import { supabase } from '../../lib/supabaseClient'
import { useToast } from '../../ui/ToastContext'
import { SENHA_MINIMA, traduzirErroSenha, validarNovaSenha } from '../../lib/senha'

const CAMPO =
  'w-full rounded border border-outline-variant bg-surface-container-low px-md py-sm font-body-md text-body-md text-on-surface outline-none focus:border-primary transition-colors'

// Troca de senha com o usuário logado. Confere a senha atual antes (assim ninguém troca a senha de quem deixou o
// computador aberto) e só então grava a nova.
export function AlterarSenhaModal({ email, onClose }: { email: string; onClose: () => void }) {
  const { push } = useToast()
  const [atual, setAtual] = useState('')
  const [nova, setNova] = useState('')
  const [confirmacao, setConfirmacao] = useState('')
  const [mostrar, setMostrar] = useState(false)
  const [erro, setErro] = useState<string | null>(null)
  const [salvando, setSalvando] = useState(false)

  async function handleSubmit(e: FormEvent) {
    e.preventDefault()
    setErro(null)
    if (!atual) {
      setErro('Informe a senha atual.')
      return
    }
    const invalida = validarNovaSenha(nova, confirmacao)
    if (invalida) {
      setErro(invalida)
      return
    }
    if (nova === atual) {
      setErro('A nova senha precisa ser diferente da senha atual.')
      return
    }
    setSalvando(true)
    const { error: erroAtual } = await supabase.auth.signInWithPassword({ email, password: atual })
    if (erroAtual) {
      setSalvando(false)
      setErro(traduzirErroSenha(erroAtual.message))
      return
    }
    const { error } = await supabase.auth.updateUser({ password: nova })
    setSalvando(false)
    if (error) {
      setErro(traduzirErroSenha(error.message))
      return
    }
    push('success', 'Senha alterada. Use a nova senha no próximo acesso.')
    onClose()
  }

  const tipo = mostrar ? 'text' : 'password'

  return (
    <Modal onClose={() => !salvando && onClose()} maxWidthClassName="max-w-sm">
      <form onSubmit={handleSubmit} className="space-y-md p-lg">
        <div>
          <h3 className="font-title-md text-title-md text-on-surface">Trocar senha</h3>
          <p className="font-label-md text-label-md text-on-surface-variant">{email}</p>
        </div>
        <label className="block">
          <span className="mb-xs block font-label-md text-label-md text-on-surface-variant">Senha atual</span>
          <input type={tipo} autoComplete="current-password" value={atual} onChange={(e) => setAtual(e.target.value)} autoFocus className={CAMPO} />
        </label>
        <label className="block">
          <span className="mb-xs block font-label-md text-label-md text-on-surface-variant">Nova senha</span>
          <input
            type={tipo}
            autoComplete="new-password"
            value={nova}
            onChange={(e) => setNova(e.target.value)}
            placeholder={`mínimo ${SENHA_MINIMA} caracteres`}
            className={CAMPO}
          />
        </label>
        <label className="block">
          <span className="mb-xs block font-label-md text-label-md text-on-surface-variant">Confirme a nova senha</span>
          <input type={tipo} autoComplete="new-password" value={confirmacao} onChange={(e) => setConfirmacao(e.target.value)} className={CAMPO} />
        </label>
        <label className="flex items-center gap-xs font-label-md text-label-md text-on-surface-variant">
          <input type="checkbox" checked={mostrar} onChange={(e) => setMostrar(e.target.checked)} />
          Mostrar senhas
        </label>

        {erro && (
          <p className="rounded bg-error-container px-md py-sm font-label-md text-label-md text-on-error-container">{erro}</p>
        )}

        <div className="flex justify-end gap-sm">
          <button
            type="button"
            onClick={onClose}
            disabled={salvando}
            className="rounded-full px-md py-xs font-label-md text-label-md text-on-surface-variant hover:bg-surface-container-high"
          >
            Cancelar
          </button>
          <button
            type="submit"
            disabled={salvando}
            className="rounded-full bg-primary px-md py-xs font-label-md text-label-md text-on-primary hover:opacity-90 disabled:opacity-50"
          >
            {salvando ? 'Salvando…' : 'Salvar nova senha'}
          </button>
        </div>
      </form>
    </Modal>
  )
}
