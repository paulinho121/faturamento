import type { Profile } from '../types/domain'
import { contabilidadeNavItems, diretorNavItems } from '../routes/diretor/nav'
import { faturistaNavItems } from '../routes/faturista/nav'
import { financeiroNavItems } from '../routes/financeiro/nav'

// Menu de rodapé de uma tela compartilhada por vários perfis (ex.: Devoluções): cada um vê o seu menu de sempre.
export function navPorPapel(profile: Profile | null) {
  switch (profile?.role) {
    case 'diretor':
      return diretorNavItems(profile)
    case 'contabilidade':
      return contabilidadeNavItems()
    case 'financeiro':
      return financeiroNavItems(profile)
    default:
      return faturistaNavItems(profile)
  }
}
