export function formatCurrency(value: number): string {
  // Intl insere um espaço NAO-quebravel (U+00A0) entre "R$" e o numero, o que
  // impede o navegador de quebrar linha ali - em cards estreitos no mobile,
  // isso forcava a quebra no meio do numero (ex.: "R$ 17.700," / "00").
  // Trocando por um espaco normal, a quebra (quando necessaria) acontece
  // sempre entre "R$" e o valor, nunca dentro do numero.
  const formatted = value.toLocaleString('pt-BR', { style: 'currency', currency: 'BRL' })
  return formatted.replace(/ /g, ' ')
}

export function formatDate(iso: string): string {
  if (!iso) return ''
  const [y, m, d] = iso.split('-')
  return `${d}/${m}/${y}`
}

export function formatDateTime(iso: string): string {
  return new Date(iso).toLocaleString('pt-BR', {
    day: '2-digit',
    month: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
  })
}

export function formatCompactCurrency(value: number): string {
  if (value >= 1_000_000) {
    return `${(value / 1_000_000).toLocaleString('pt-BR', { maximumFractionDigits: 1 })} mi`
  }
  if (value >= 1000) {
    return `${Math.round(value / 1000)} mil`
  }
  return formatCurrency(value)
}

export function formatTime(iso: string): string {
  return new Date(iso).toLocaleTimeString('pt-BR', { hour: '2-digit', minute: '2-digit' })
}

export function isCanceladaTipo(tipoOperacao: string | null | undefined): boolean {
  return (tipoOperacao?.toUpperCase() ?? '') === 'CANCELADA'
}

// Cor do badge de "Tipo de Operação" — usado no feed do diretor e no
// extrato de vendas do vendedor, pra manter a mesma linguagem visual.
export function tipoBadgeClass(tipoOperacao: string | null | undefined): string {
  const upper = tipoOperacao?.toUpperCase() ?? ''
  if (upper === 'SAÍDA' || upper === 'SAIDA') return 'bg-primary/10 text-primary'
  if (upper === 'TRANSFERÊNCIA' || upper === 'TRANSFERENCIA') return 'bg-tertiary/10 text-tertiary'
  if (upper === 'LOCAÇÃO' || upper === 'LOCACAO') return 'bg-amber-100 text-amber-700'
  if (upper === 'CANCELADA') return 'bg-error/10 text-error'
  return 'bg-surface-container-high text-on-surface-variant'
}

// Tipos de operação que, por padrão, não representam venda/receita real —
// o faturista pode sempre reverter marcando "Contar no faturamento" manualmente.
const NAO_CONTA_FATURAMENTO_PADRAO = new Set([
  'TRANSFERÊNCIA', 'TRANSFERENCIA',
  'COMODATO',
  'CANCELADA',
  'RETORNO LOCAÇÃO', 'RETORNO LOCACAO',
  'DEVOLUÇÃO', 'DEVOLUCAO',
  'DEVOLUÇÃO DE VENDA', 'DEVOLUCAO DE VENDA',
  'DEVOLUÇÃO DE COMPRA', 'DEVOLUCAO DE COMPRA',
  'GARANTIA',
  'BRINDE',
  'DEMO',
  'DEMONSTRAÇÃO', 'DEMONSTRACAO',
  'ENTRADA PARA CONSERTO',
  'INUTILIZADA',
  'IMPORTAÇÃO', 'IMPORTACAO',
  'ARMAZÉM', 'ARMAZEM',
])

export function defaultAfetaFaturamento(tipoOperacao: string | null | undefined): boolean {
  return !NAO_CONTA_FATURAMENTO_PADRAO.has(tipoOperacao?.toUpperCase() ?? '')
}
