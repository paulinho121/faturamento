// Devolução de venda pelo CFOP do XML.
//   - a empresa emite a própria nota de entrada da devolução: CFOPs 1201, 1202, 1410, 1411, 2201, 2202, 2410, 2411
//   - o cliente (contribuinte) emite a nota de devolução contra a empresa: CFOPs 5201, 5202, 5410, 5411, 6201, 6202,
//     6410, 6411 (para ele é devolução de compra; para nós, devolução de venda)

export const TIPO_DEVOLUCAO_VENDA = 'Devolução de Venda'
export const CFOPS_DEVOLUCAO_PROPRIA = new Set(['1201', '1202', '1410', '1411', '2201', '2202', '2410', '2411'])
export const CFOPS_DEVOLUCAO_CLIENTE = new Set(['5201', '5202', '5410', '5411', '6201', '6202', '6410', '6411'])

const soDigitos = (v: string | null | undefined) => (v ?? '').replace(/\D/g, '')

export function cfopsDoXml(xml: string): string[] {
  return Array.from(new Set(Array.from(xml.matchAll(/<CFOP>(\d{4})<\/CFOP>/g), (m) => m[1])))
}

// Notas referenciadas no XML (refNFe): a devolução costuma apontar a nota de venda original.
export function referenciasDoXml(xml: string): string[] {
  return Array.from(new Set(Array.from(xml.matchAll(/<refNFe>(\d{44})<\/refNFe>/g), (m) => m[1])))
}

// Nota de entrada emitida pela empresa em que todas as linhas são devolução de venda.
export function ehDevolucaoPropria(cfops: string[]): boolean {
  return cfops.length > 0 && cfops.every((c) => CFOPS_DEVOLUCAO_PROPRIA.has(c))
}

export function ehDevolucaoDoCliente(cfops: string[]): boolean {
  return cfops.length > 0 && cfops.some((c) => CFOPS_DEVOLUCAO_CLIENTE.has(c))
}

// O nome exato do tipo na lista de tipos de operação (o cadastro pode ter outra grafia).
export function nomeTipoDevolucao(tipos: string[]): string {
  const norm = (t: string) => t.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toUpperCase().trim()
  return tipos.find((t) => norm(t) === 'DEVOLUCAO DE VENDA') ?? TIPO_DEVOLUCAO_VENDA
}

export interface DevolucaoLida {
  chave: string | null
  numero: string | null
  serie: string | null
  dataEmissao: string | null
  emitenteDoc: string | null
  emitenteNome: string | null
  destinatarioDoc: string | null
  valor: number
  ipi: number
  cfops: string[]
  referencias: string[]
}

function filho(raiz: Element | Document, nome: string): Element | null {
  const todos = raiz.getElementsByTagName('*')
  for (let i = 0; i < todos.length; i++) if (todos[i].localName === nome) return todos[i]
  return null
}
const texto = (raiz: Element | Document | null, nome: string) => (raiz ? (filho(raiz, nome)?.textContent?.trim() ?? null) : null)

// Lê o XML da NF-e (nfeProc ou NFe) de uma devolução. Lança erro se não for uma NF-e.
export function lerDevolucao(xml: string): DevolucaoLida {
  const doc = new DOMParser().parseFromString(xml, 'application/xml')
  if (doc.getElementsByTagName('parsererror').length > 0) throw new Error('Arquivo não é um XML válido.')
  const inf = filho(doc, 'infNFe')
  if (!inf) throw new Error('Este XML não é de uma NF-e (não encontrei infNFe).')
  const ide = filho(inf, 'ide')
  const emit = filho(inf, 'emit')
  const dest = filho(inf, 'dest')
  const total = filho(inf, 'ICMSTot')
  const chave = (inf.getAttribute('Id') ?? '').replace(/\D/g, '') || soDigitos(texto(doc, 'chNFe'))
  return {
    chave: chave.length === 44 ? chave : null,
    numero: texto(ide, 'nNF'),
    serie: texto(ide, 'serie'),
    dataEmissao: texto(ide, 'dhEmi') ?? texto(ide, 'dEmi'),
    emitenteDoc: soDigitos(texto(emit, 'CNPJ') ?? texto(emit, 'CPF')) || null,
    emitenteNome: texto(emit, 'xNome'),
    destinatarioDoc: soDigitos(texto(dest, 'CNPJ') ?? texto(dest, 'CPF')) || null,
    valor: Number(texto(total, 'vNF') ?? 0) || 0,
    ipi: Number(texto(total, 'vIPI') ?? 0) || 0,
    cfops: cfopsDoXml(xml),
    referencias: referenciasDoXml(xml),
  }
}
