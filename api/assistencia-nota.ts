// Ponte Assistência Técnica -> Faturamento. Guia: docs/INTEGRACAO_ASSISTENCIA_TECNICA.md.
//
//   POST  tipo "nfe_pecas"    XML procNFe autorizado (filial SP) entra em invoices
//         tipo "nfse_servico" NFS-e entra no bloco "Observações do mês" (fora do KPI)
//         tipo "orcamento"    orçamento aprovado da OS vai para assistencia_orcamentos (pendente de faturar)
//   GET   teste de conexão: confere segredo e configuração
//         GET ?id_externo=... devolve o XML da NF anexado ao orçamento (xml_base64)
//
// Roda com a service role key (ignora RLS de propósito: quem chama não é usuário do sistema).
import type { VercelRequest, VercelResponse } from '@vercel/node'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'
import { createHash, timingSafeEqual } from 'node:crypto'

const CNPJ_SP = '05502390000383'
const TIPO_SAIDA = 'Saída'
const MEIO_PAGAMENTO = 'Não informado'
const CODIGO_UNICIDADE = '23505'
const LIMITE_CLIENTE = 200
const LIMITE_OBSERVACAO = 1000
const LIMITE_ID_EXTERNO = 100
const LIMITE_TEXTO = 200
const LIMITE_PECAS = 200
const LIMITE_PDF_BYTES = 4 * 1024 * 1024

function segredoConfere(recebido: string | string[] | undefined, esperado: string): boolean {
  if (typeof recebido !== 'string') return false
  // Compara os hashes (tamanho fixo) pra timingSafeEqual não estourar com segredos de tamanhos diferentes.
  const a = new Uint8Array(createHash('sha256').update(recebido).digest())
  const b = new Uint8Array(createHash('sha256').update(esperado).digest())
  return timingSafeEqual(a, b)
}

function lerBody(req: VercelRequest): Record<string, unknown> {
  const bruto: unknown = req.body
  if (typeof bruto === 'string') {
    try {
      const parsed: unknown = JSON.parse(bruto)
      return parsed && typeof parsed === 'object' ? (parsed as Record<string, unknown>) : {}
    } catch {
      return {}
    }
  }
  return bruto && typeof bruto === 'object' ? (bruto as Record<string, unknown>) : {}
}

function texto(valor: unknown): string {
  return typeof valor === 'string' ? valor.trim() : ''
}

// Conteúdo da primeira tag (com ou sem prefixo de namespace).
function tag(xml: string, nome: string): string {
  const m = new RegExp(`<(?:\\w+:)?${nome}>([^<]*)</(?:\\w+:)?${nome}>`).exec(xml)
  return m ? m[1].trim() : ''
}

// Bloco XML inteiro de uma tag.
function bloco(xml: string, nome: string): string {
  const m = new RegExp(`<(?:\\w+:)?${nome}[\\s>][\\s\\S]*?</(?:\\w+:)?${nome}>`).exec(xml)
  return m ? m[0] : ''
}

function escaparLike(valor: string): string {
  return valor.replace(/[\\%_]/g, (c) => `\\${c}`)
}

type Resposta = { status: number; corpo: Record<string, unknown> }

async function criarNfePecas(
  supabase: SupabaseClient,
  servicoProfileId: string,
  body: Record<string, unknown>,
  idExterno: string
): Promise<Resposta> {
  const b64 = texto(body.xml_base64).replace(/^data:[^,]*,/, '')
  if (!b64) return { status: 400, corpo: { error: 'Campo "xml_base64" é obrigatório.' } }
  const xml = Buffer.from(b64, 'base64').toString('utf8')

  if (!/<(?:\w+:)?infNFe[\s>]/.test(xml)) return { status: 400, corpo: { error: 'O conteúdo não é uma NF-e (XML).' } }
  const protocolo = bloco(xml, 'protNFe')
  if (!protocolo) return { status: 400, corpo: { error: 'Falta o protocolo de autorização: envie o XML procNFe.' } }
  const cStat = tag(protocolo, 'cStat')
  if (cStat !== '100') return { status: 400, corpo: { error: `Nota não autorizada (cStat ${cStat || 'vazio'}).` } }

  const chave = /Id="NFe(\d{44})"/.exec(xml)?.[1] ?? ''
  if (!chave) return { status: 400, corpo: { error: 'Chave de acesso (44 dígitos) não encontrada no XML.' } }

  const ide = bloco(xml, 'ide')
  if (tag(ide, 'tpNF') !== '1') return { status: 400, corpo: { error: 'Só aceitamos NF-e de saída (tpNF 1).' } }
  const numeroNf = tag(ide, 'nNF')
  if (!numeroNf) return { status: 400, corpo: { error: 'nNF não encontrado no XML.' } }
  const data = tag(ide, 'dhEmi').slice(0, 10)
  if (!/^\d{4}-\d{2}-\d{2}$/.test(data)) return { status: 400, corpo: { error: 'Data de emissão inválida no XML.' } }

  const emit = bloco(xml, 'emit')
  if (tag(emit, 'CNPJ') !== CNPJ_SP) {
    return { status: 404, corpo: { error: 'CNPJ do emissor não é o da filial SP.' } }
  }

  const dest = bloco(xml, 'dest')
  const cliente = tag(dest, 'xNome').slice(0, LIMITE_CLIENTE)
  const uf = tag(dest, 'UF')
  if (!cliente) return { status: 400, corpo: { error: 'Nome do destinatário não encontrado no XML.' } }
  if (!/^[A-Z]{2}$/.test(uf)) return { status: 400, corpo: { error: 'UF do destinatário inválida no XML.' } }

  const tot = bloco(xml, 'ICMSTot')
  const valores = { vNF: tag(tot, 'vNF'), vICMS: tag(tot, 'vICMS'), vIPI: tag(tot, 'vIPI'), vFrete: tag(tot, 'vFrete'), vDifal: tag(tot, 'vICMSUFDest'), vFcp: tag(tot, 'vFCPUFDest') }
  const numeros = Object.fromEntries(Object.entries(valores).map(([k, v]) => [k, v === '' ? 0 : Number(v)])) as Record<keyof typeof valores, number>
  if (!Number.isFinite(numeros.vNF)) return { status: 400, corpo: { error: 'Valor total (vNF) inválido no XML.' } }

  // Já existe essa NF (pela chave de acesso): não duplica.
  const { data: existente, error: erroBusca } = await supabase
    .from('invoices')
    .select('numero_nf')
    .eq('xml_chave_acesso', chave)
    .maybeSingle()
  if (erroBusca) return { status: 500, corpo: { error: `Erro ao consultar o banco: ${erroBusca.message}` } }
  if (existente) {
    return { status: 409, corpo: { error: 'Essa NF-e já consta no sistema.', duplicado: true, numero: existente.numero_nf } }
  }

  const { data: filial, error: erroFilial } = await supabase.from('filiais').select('id').eq('cnpj', CNPJ_SP).maybeSingle()
  if (erroFilial || !filial) return { status: 500, corpo: { error: 'Filial SP não cadastrada no sistema.' } }

  const { data: criada, error } = await supabase
    .from('invoices')
    .insert({
      filial_id: filial.id,
      filial_destino_id: null,
      estado: uf,
      numero_nf: numeroNf,
      data_emissao: data,
      tipo_operacao: TIPO_SAIDA,
      modalidade_pagamento: 'Simples',
      meio_pagamento: MEIO_PAGAMENTO,
      parcelas: 1,
      cliente,
      valor: numeros.vNF,
      valor_transferencia: 0,
      valor_a_faturar: 0,
      frete: numeros.vFrete,
      valor_difal: numeros.vDifal,
      valor_fcp: numeros.vFcp,
      valor_icms: numeros.vICMS,
      valor_ipi: numeros.vIPI,
      afeta_faturamento: true,
      excluida: false,
      xml_raw: xml,
      xml_chave_acesso: chave,
      created_by: servicoProfileId,
    })
    .select('id')
    .single()
  if (error) {
    if (error.code === CODIGO_UNICIDADE) {
      return { status: 409, corpo: { error: `Já existe uma nota com o número ${numeroNf} nesta filial.`, duplicado: true, numero: numeroNf } }
    }
    return { status: 500, corpo: { error: `Erro ao gravar a nota: ${error.message}` } }
  }

  return {
    status: 201,
    corpo: { ok: true, tipo: 'nfe_pecas', numero: numeroNf, id: criada.id, id_externo: idExterno || null },
  }
}

async function criarNfse(
  supabase: SupabaseClient,
  servicoProfileId: string,
  body: Record<string, unknown>,
  idExterno: string
): Promise<Resposta> {
  const numero = texto(body.numero)
  if (!/^\d{1,12}$/.test(numero)) return { status: 400, corpo: { error: 'Campo "numero" deve ter só dígitos (até 12).' } }

  const dataEmissao = texto(body.data_emissao)
  if (!/^\d{4}-\d{2}-\d{2}$/.test(dataEmissao) || Number.isNaN(Date.parse(`${dataEmissao}T00:00:00Z`))) {
    return { status: 400, corpo: { error: 'Campo "data_emissao" deve estar no formato AAAA-MM-DD.' } }
  }

  const cliente = texto(body.cliente)
  if (!cliente || cliente.length > LIMITE_CLIENTE) {
    return { status: 400, corpo: { error: `Campo "cliente" é obrigatório (até ${LIMITE_CLIENTE} caracteres).` } }
  }

  const valorBruto = body.valor
  const valor = typeof valorBruto === 'number' ? valorBruto : Number(texto(valorBruto))
  if (!Number.isFinite(valor) || valor < 0) {
    return { status: 400, corpo: { error: 'Campo "valor" deve ser um número não negativo (ex.: 1250.00).' } }
  }

  const observacao = texto(body.observacao)
  if (observacao.length > LIMITE_OBSERVACAO) {
    return { status: 400, corpo: { error: `Campo "observacao" passou de ${LIMITE_OBSERVACAO} caracteres.` } }
  }

  const ano = Number(dataEmissao.slice(0, 4))
  const mes = Number(dataEmissao.slice(5, 7))

  // Mesmo número no mesmo mês, ou mesmo id_externo (guardado no início da observação): já consta.
  const { data: porNumero, error: erroNumero } = await supabase
    .from('faturamento_observacoes')
    .select('id')
    .eq('ano', ano)
    .eq('mes', mes)
    .eq('tipo', 'nfse')
    .eq('numero', numero)
    .maybeSingle()
  if (erroNumero) return { status: 500, corpo: { error: `Erro ao consultar o banco: ${erroNumero.message}` } }
  if (porNumero) return { status: 409, corpo: { error: 'Essa NFS-e já consta no sistema.', duplicado: true, numero } }

  if (idExterno) {
    const { data: porId, error: erroId } = await supabase
      .from('faturamento_observacoes')
      .select('numero')
      .eq('tipo', 'nfse')
      .like('observacao', `[AT ${escaparLike(idExterno)}]%`)
      .maybeSingle()
    if (erroId) return { status: 500, corpo: { error: `Erro ao consultar o banco: ${erroId.message}` } }
    if (porId) return { status: 409, corpo: { error: 'Essa NFS-e já consta no sistema.', duplicado: true, numero: porId.numero } }
  }

  const marca = idExterno ? `[AT ${idExterno}]` : ''
  const textoObservacao = [marca, observacao].filter(Boolean).join(' ') || null

  const { error } = await supabase.from('faturamento_observacoes').insert({
    ano,
    mes,
    tipo: 'nfse',
    numero,
    cliente,
    data_emissao: dataEmissao,
    valor: Math.round(valor * 100) / 100,
    observacao: textoObservacao,
    created_by: servicoProfileId,
  })
  if (error) {
    if (error.code === CODIGO_UNICIDADE) {
      return { status: 409, corpo: { error: 'Essa NFS-e já consta no sistema.', duplicado: true, numero } }
    }
    return { status: 500, corpo: { error: `Erro ao gravar a NFS-e: ${error.message}` } }
  }

  return { status: 201, corpo: { ok: true, tipo: 'nfse_servico', numero, id_externo: idExterno || null } }
}

// Mesma lógica de src/lib/storage.ts (o Storage recusa acentos e espaços na chave do arquivo).
function nomeArquivoSeguro(nome: string): string {
  const semAcento = nome.normalize('NFD').replace(/[̀-ͯ]/g, '')
  const partes = semAcento.split('.')
  const extensao = partes.length > 1 ? `.${partes.pop()!.replace(/[^A-Za-z0-9]/g, '').toLowerCase()}` : ''
  const base = partes.join('.').replace(/[^A-Za-z0-9._-]+/g, '_').replace(/^_+|_+$/g, '') || 'arquivo'
  return `${base}${extensao}`
}

function objeto(valor: unknown): Record<string, unknown> {
  return valor && typeof valor === 'object' && !Array.isArray(valor) ? (valor as Record<string, unknown>) : {}
}

function numeroDe(valor: unknown): number | null {
  if (typeof valor === 'number') return Number.isFinite(valor) ? valor : null
  const t = texto(valor)
  if (!t) return null
  const n = Number(t)
  return Number.isFinite(n) ? n : null
}

function dataValida(valor: string): boolean {
  return /^\d{4}-\d{2}-\d{2}$/.test(valor) && !Number.isNaN(Date.parse(`${valor}T00:00:00Z`))
}

// Orçamento aprovado da OS. Pendente até faturar; reenvio com o mesmo id_externo substitui o anterior só enquanto estiver pendente.
async function criarOrcamento(
  supabase: SupabaseClient,
  servicoProfileId: string,
  body: Record<string, unknown>,
  idExterno: string
): Promise<Resposta> {
  const invalido = (error: string): Resposta => ({ status: 400, corpo: { error } })

  if (!idExterno) return invalido('Campo "id_externo" é obrigatório no orçamento.')

  const numeroOs = texto(body.numero_os)
  if (!numeroOs || numeroOs.length > LIMITE_TEXTO) {
    return invalido(`Campo "numero_os" é obrigatório (até ${LIMITE_TEXTO} caracteres).`)
  }

  const cliente = objeto(body.cliente)
  const clienteNome = texto(cliente.nome)
  if (!clienteNome || clienteNome.length > LIMITE_CLIENTE) {
    return invalido(`Campo "cliente.nome" é obrigatório (até ${LIMITE_CLIENTE} caracteres).`)
  }

  const dataAprovacao = texto(body.data_aprovacao)
  if (dataAprovacao && !dataValida(dataAprovacao)) {
    return invalido('Campo "data_aprovacao" deve estar no formato AAAA-MM-DD.')
  }

  const equipamento = objeto(body.equipamento)
  const frete = objeto(body.frete)
  const maoObra = objeto(body.mao_de_obra)
  const temMaoDeObra = Object.keys(maoObra).length > 0

  const pecasBrutas = body.pecas ?? []
  if (!Array.isArray(pecasBrutas)) return invalido('Campo "pecas" deve ser uma lista.')
  if (pecasBrutas.length > LIMITE_PECAS) return invalido(`Campo "pecas" passou de ${LIMITE_PECAS} itens.`)

  const pecas: { codigo: string | null; descricao: string; ncm: string | null; quantidade: number; valor_unitario: number }[] = []
  for (const [i, item] of pecasBrutas.entries()) {
    const p = objeto(item)
    const descricao = texto(p.descricao)
    if (!descricao) return invalido(`Peça ${i + 1}: campo "descricao" é obrigatório.`)
    const ncm = texto(p.ncm)
    if (ncm && !/^\d{8}$/.test(ncm)) return invalido(`Peça ${i + 1}: "ncm" deve ter 8 dígitos.`)
    const quantidade = numeroDe(p.quantidade)
    if (quantidade === null || quantidade <= 0) return invalido(`Peça ${i + 1}: "quantidade" deve ser maior que zero.`)
    const valorUnitario = numeroDe(p.valor_unitario)
    if (valorUnitario === null || valorUnitario < 0) return invalido(`Peça ${i + 1}: "valor_unitario" deve ser não negativo.`)
    pecas.push({ codigo: texto(p.codigo) || null, descricao, ncm: ncm || null, quantidade, valor_unitario: valorUnitario })
  }

  if (pecas.length === 0 && !temMaoDeObra) return invalido('Informe ao menos uma peça ou a mão de obra.')

  const desconto = numeroDe(body.desconto_pecas_percentual) ?? 0
  if (desconto < 0 || desconto > 100) return invalido('Campo "desconto_pecas_percentual" deve estar entre 0 e 100.')

  const maoValor = numeroDe(maoObra.valor) ?? 0
  if (maoValor < 0) return invalido('Campo "mao_de_obra.valor" não pode ser negativo.')

  const freteValor = numeroDe(frete.valor) ?? 0
  if (freteValor < 0) return invalido('Campo "frete.valor" não pode ser negativo.')

  const total = numeroDe(body.total)
  if (total === null || total < 0) return invalido('Campo "total" é obrigatório (número não negativo).')

  // Confere o total com a soma dos itens, em centavos (evita erro de ponto flutuante).
  const centavos = (v: number) => Math.round(v * 100)
  const subtotalPecas = pecas.reduce((soma, p) => soma + centavos(p.quantidade * p.valor_unitario), 0)
  const pecasComDesconto = Math.round(subtotalPecas * (1 - desconto / 100))
  const totalCalculado = pecasComDesconto + centavos(maoValor) + centavos(freteValor)
  if (Math.abs(centavos(total) - totalCalculado) > 1) {
    return invalido(`Total não confere com os itens: a soma dá ${(totalCalculado / 100).toFixed(2)}.`)
  }

  const observacao = texto(body.observacao)
  if (observacao.length > LIMITE_OBSERVACAO) {
    return invalido(`Campo "observacao" passou de ${LIMITE_OBSERVACAO} caracteres.`)
  }

  // PDF do orçamento: o faturista baixa para emitir a NF. Mesmo formato do CRM (arquivo_nome + arquivo_base64).
  const arquivoNome = texto(body.arquivo_nome)
  if (!arquivoNome || arquivoNome.length > LIMITE_TEXTO) {
    return invalido(`Campo "arquivo_nome" é obrigatório (até ${LIMITE_TEXTO} caracteres), ex.: "orcamento-OS-2026-0261.pdf".`)
  }
  const base64Bruto = typeof body.arquivo_base64 === 'string' ? body.arquivo_base64 : ''
  const base64Puro = base64Bruto.replace(/^data:application\/pdf;base64,/, '').replace(/\s+/g, '')
  if (!base64Puro) return invalido('Campo "arquivo_base64" é obrigatório: envie o PDF do orçamento.')
  const pdf = Buffer.from(base64Puro, 'base64')
  if (pdf.length === 0 || pdf.subarray(0, 4).toString('latin1') !== '%PDF') {
    return invalido('O arquivo enviado não é um PDF válido.')
  }
  if (pdf.length > LIMITE_PDF_BYTES) return invalido('O PDF passa de 4 MB.')
  const caminho = `orcamentos-at/${nomeArquivoSeguro(idExterno)}/${Date.now()}-${nomeArquivoSeguro(arquivoNome)}`

  const linha = {
    id_externo: idExterno,
    arquivo_nome: arquivoNome,
    arquivo_path: caminho,
    numero_os: numeroOs,
    data_aprovacao: dataAprovacao || null,
    tipo_servico: texto(body.tipo_servico) || null,
    cliente_nome: clienteNome,
    cliente_documento: texto(cliente.documento) || null,
    cliente_telefone: texto(cliente.telefone) || null,
    cliente_email: texto(cliente.email) || null,
    equipamento_modelo: texto(equipamento.modelo) || null,
    equipamento_serie: texto(equipamento.numero_serie) || null,
    pecas,
    desconto_pecas_percentual: desconto,
    mao_de_obra_descricao: texto(maoObra.descricao) || null,
    mao_de_obra_valor: maoValor,
    frete_metodo: texto(frete.metodo) || null,
    frete_valor: freteValor,
    total: centavos(total) / 100,
    observacao: observacao || null,
    // O PDF fica no Storage; o JSON guardado não repete o base64.
    payload: { ...body, arquivo_base64: '[PDF guardado no Storage]' },
  }

  const { data: existente, error: erroBusca } = await supabase
    .from('assistencia_orcamentos')
    .select('id, status, etapa, arquivo_path')
    .eq('id_externo', idExterno)
    .maybeSingle()
  if (erroBusca) return { status: 500, corpo: { error: `Erro ao consultar o banco: ${erroBusca.message}` } }

  // Faturado ou cancelado: não muda. Devolvido: o técnico corrigiu e reenvia (aceito). Pendente: substitui,
  // exceto quando já está em processo na nossa equipe (aí só depois de uma devolução).
  if (existente && existente.status !== 'pendente' && existente.status !== 'devolvido') {
    return {
      status: 409,
      corpo: { error: `Este orçamento já está ${existente.status}: não aceita alteração.`, duplicado: true, status: existente.status },
    }
  }
  if (existente && existente.status === 'pendente' && existente.etapa === 'em_processo') {
    return {
      status: 409,
      corpo: {
        error: 'Este orçamento já está em processo na nossa equipe: peça a devolução para poder editar.',
        duplicado: true,
        status: 'em_processo',
      },
    }
  }

  // Só agora o PDF vai para o Storage: se o orçamento for recusado antes, nada fica para trás.
  const { error: erroUpload } = await supabase.storage.from('pedidos').upload(caminho, pdf, { contentType: 'application/pdf' })
  if (erroUpload) return { status: 500, corpo: { error: `Erro ao enviar o PDF: ${erroUpload.message}` } }

  if (existente) {
    const { error } = await supabase
      .from('assistencia_orcamentos')
      .update({
        ...linha,
        status: 'pendente',
        etapa: 'enviado',
        devolvido_motivo: null,
        devolvido_em: null,
        updated_at: new Date().toISOString(),
      })
      .eq('id', existente.id)
    if (error) {
      await supabase.storage.from('pedidos').remove([caminho])
      return { status: 500, corpo: { error: `Erro ao atualizar o orçamento: ${error.message}` } }
    }
    // Revisão com PDF novo: apaga o PDF anterior.
    if (existente.arquivo_path && existente.arquivo_path !== caminho) {
      await supabase.storage.from('pedidos').remove([existente.arquivo_path])
    }
    return {
      status: 200,
      corpo: { ok: true, tipo: 'orcamento', id_externo: idExterno, total: linha.total, atualizado: true, reenviado: existente.status === 'devolvido' },
    }
  }

  const { error } = await supabase
    .from('assistencia_orcamentos')
    .insert({ ...linha, status: 'pendente', created_by: servicoProfileId })
  if (error) {
    await supabase.storage.from('pedidos').remove([caminho])
    if (error.code === CODIGO_UNICIDADE) {
      return { status: 409, corpo: { error: 'Este orçamento já consta no sistema.', duplicado: true } }
    }
    return { status: 500, corpo: { error: `Erro ao gravar o orçamento: ${error.message}` } }
  }

  return { status: 201, corpo: { ok: true, tipo: 'orcamento', id_externo: idExterno, total: linha.total, atualizado: false } }
}

// Consulta do XML da NF anexado pelo faturista (a AT busca do lado dela).
async function buscarXmlOrcamento(supabase: SupabaseClient, idExterno: string): Promise<Resposta> {
  const { data: orc, error } = await supabase
    .from('assistencia_orcamentos')
    .select('id_externo, numero_os, status, nf_numero, xml_path, xml_nome, devolvido_motivo, devolvido_em')
    .eq('id_externo', idExterno)
    .maybeSingle()
  if (error) return { status: 500, corpo: { error: `Erro ao consultar o banco: ${error.message}` } }
  if (!orc) return { status: 404, corpo: { error: 'Orçamento não encontrado.' } }
  // Devolvido ao técnico para edição: a AT lê status e motivo nesta consulta.
  if (orc.status === 'devolvido') {
    return {
      status: 200,
      corpo: {
        ok: true,
        id_externo: orc.id_externo,
        numero_os: orc.numero_os,
        status: 'devolvido',
        motivo: orc.devolvido_motivo,
        devolvido_em: orc.devolvido_em,
      },
    }
  }
  if (!orc.xml_path) {
    return { status: 404, corpo: { error: 'XML ainda não anexado a este orçamento.', anexado: false, status: orc.status } }
  }

  const { data: arquivo, error: erroArquivo } = await supabase.storage.from('pedidos').download(orc.xml_path)
  if (erroArquivo || !arquivo) {
    return { status: 500, corpo: { error: `Erro ao ler o XML: ${erroArquivo?.message ?? 'arquivo não encontrado'}` } }
  }
  const xmlBase64 = Buffer.from(await arquivo.arrayBuffer()).toString('base64')
  return {
    status: 200,
    corpo: {
      ok: true,
      id_externo: orc.id_externo,
      numero_os: orc.numero_os,
      status: orc.status,
      nf_numero: orc.nf_numero,
      xml_nome: orc.xml_nome,
      xml_base64: xmlBase64,
    },
  }
}

export default async function handler(req: VercelRequest, res: VercelResponse) {
  if (req.method !== 'POST' && req.method !== 'GET') {
    res.setHeader('Allow', 'GET, POST')
    res.status(405).json({ error: 'Use POST (enviar nota) ou GET (testar a conexão).' })
    return
  }

  const secretEsperado = process.env.AT_WEBHOOK_SECRET
  if (!secretEsperado || !segredoConfere(req.headers['x-webhook-secret'], secretEsperado)) {
    res.status(401).json({ error: 'Segredo do webhook ausente ou inválido (header x-webhook-secret).' })
    return
  }

  const supabaseUrl = process.env.VITE_SUPABASE_URL
  const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY
  // Usuário que aparece como criador das notas. Reaproveita o da integração do CRM se não houver um próprio.
  const servicoProfileId = process.env.AT_SERVICE_PROFILE_ID || process.env.CRM_SERVICE_PROFILE_ID
  if (!supabaseUrl || !serviceRoleKey || !servicoProfileId) {
    res.status(500).json({ error: 'Integração não configurada no servidor (variáveis de ambiente ausentes).' })
    return
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey)

  if (req.method === 'GET') {
    // GET ...?id_externo=OS-... devolve o XML anexado do orçamento. Sem id_externo, é só o teste de conexão.
    const consulta = typeof req.query.id_externo === 'string' ? req.query.id_externo.trim() : ''
    if (consulta) {
      try {
        const r = await buscarXmlOrcamento(supabase, consulta)
        res.status(r.status).json(r.corpo)
      } catch (e) {
        console.log(`[assistencia-nota] erro na consulta: ${e instanceof Error ? e.message : 'desconhecido'}`)
        res.status(500).json({ error: 'Erro inesperado ao consultar o orçamento.' })
      }
      return
    }
    const { data: servico, error } = await supabase.from('profiles').select('id').eq('id', servicoProfileId).maybeSingle()
    if (error || !servico) {
      res.status(500).json({ error: 'O usuário de serviço configurado não existe no sistema.' })
      return
    }
    res.status(200).json({ ok: true })
    return
  }

  const body = lerBody(req)
  const tipo = texto(body.tipo)
  const idExterno = texto(body.id_externo)
  if (idExterno.length > LIMITE_ID_EXTERNO) {
    res.status(400).json({ error: `Campo "id_externo" passou de ${LIMITE_ID_EXTERNO} caracteres.` })
    return
  }

  let resultado: Resposta
  try {
    if (tipo === 'nfe_pecas') resultado = await criarNfePecas(supabase, servicoProfileId, body, idExterno)
    else if (tipo === 'nfse_servico') resultado = await criarNfse(supabase, servicoProfileId, body, idExterno)
    else if (tipo === 'orcamento') resultado = await criarOrcamento(supabase, servicoProfileId, body, idExterno)
    else resultado = { status: 400, corpo: { error: 'Campo "tipo" deve ser "nfe_pecas", "nfse_servico" ou "orcamento".' } }
  } catch (e) {
    console.log(`[assistencia-nota] erro: ${e instanceof Error ? e.message : 'desconhecido'}`)
    resultado = { status: 500, corpo: { error: 'Erro inesperado ao processar a nota.' } }
  }
  res.status(resultado.status).json(resultado.corpo)
}
