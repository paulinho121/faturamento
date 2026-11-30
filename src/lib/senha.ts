// Regras e mensagens de senha usadas na criação (convite/recuperação) e na troca de senha.

export const SENHA_MINIMA = 8

export function validarNovaSenha(senha: string, confirmacao: string): string | null {
  if (senha.length < SENHA_MINIMA) return `A senha precisa ter pelo menos ${SENHA_MINIMA} caracteres.`
  if (senha !== confirmacao) return 'As senhas não coincidem.'
  return null
}

// Traduz as mensagens mais comuns do Supabase Auth (que vêm em inglês).
export function traduzirErroSenha(mensagem: string): string {
  const m = mensagem.toLowerCase()
  if (m.includes('different from the old password') || m.includes('same password'))
    return 'A nova senha precisa ser diferente da senha atual.'
  if (m.includes('password should be at least') || m.includes('password is too short'))
    return `A senha é curta demais. Use pelo menos ${SENHA_MINIMA} caracteres.`
  if (m.includes('weak') || m.includes('pwned') || m.includes('known to be'))
    return 'Essa senha é fraca ou já apareceu em vazamentos. Escolha outra, misturando letras, números e símbolos.'
  if (m.includes('for security purposes') || m.includes('rate limit') || m.includes('too many'))
    return 'Muitas tentativas seguidas. Aguarde um minuto e tente de novo.'
  if (m.includes('reauthentication') || m.includes('nonce'))
    return 'Por segurança, saia e entre de novo no sistema antes de trocar a senha.'
  if (m.includes('session') && (m.includes('missing') || m.includes('expired')))
    return 'Sua sessão expirou. Entre de novo e tente outra vez.'
  if (m.includes('invalid login credentials')) return 'Senha atual incorreta.'
  if (m.includes('email not confirmed')) return 'Este e-mail ainda não foi confirmado.'
  if (m.includes('failed to fetch') || m.includes('network')) return 'Sem conexão com o servidor. Verifique a internet e tente de novo.'
  return mensagem
}

// Erro devolvido pelo Supabase no próprio link (ex.: link de recuperação vencido ou já usado).
// Vem no hash (#error=...&error_description=...) ou na query (?error=...).
export function erroDoLink(urlCompleta: string): string | null {
  try {
    const url = new URL(urlCompleta)
    const params = new URLSearchParams(url.hash.replace(/^#/, ''))
    for (const [k, v] of url.searchParams) if (!params.has(k)) params.set(k, v)
    const codigo = params.get('error_code') ?? ''
    const erro = params.get('error') ?? ''
    if (!codigo && !erro) return null
    if (codigo === 'otp_expired' || /expired|invalid/i.test(params.get('error_description') ?? ''))
      return 'Este link expirou ou já foi usado. Os links de senha valem por pouco tempo e só uma vez.'
    return params.get('error_description')?.replace(/\+/g, ' ') || 'Não foi possível validar o link.'
  } catch {
    return null
  }
}
