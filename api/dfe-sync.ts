// Captura automática das NF-e emitidas CONTRA a empresa (Distribuição DF-e da SEFAZ).
//
//   GET/POST /api/dfe-sync                  consulta a SEFAZ para cada CNPJ da empresa e grava as notas novas
//   ?cnpj=12345678000190                    só esse CNPJ
//   ?ciencia=1|0                            liga/desliga o registro da "Ciência da Operação" nesta chamada
//   ?diagnostico=1                          só valida o certificado e lista os CNPJs (não consulta a SEFAZ)
//   ?fonte=nfse                             em vez da SEFAZ, lê as NFS-e do Sistema Nacional (ADN, adn.nfse.gov.br)
//   (sempre, depois da leitura normal)      avança a recuperação de notas antigas (consNSU), se estiver ligada
//
// Chamada por agendador (pg_cron + pg_net) com o header x-sync-secret. Guia: docs/CAPTURA_NFE_ENTRADA.md.
// Certificados A1 vêm da tela (tabela dfe_certificados, um por CNPJ, criptografados) ou, se não houver, das variáveis
// DFE_CERT_PFX_BASE64 + DFE_CERT_SENHA. Variáveis de ambiente (nunca no código): DFE_SYNC_SECRET,
// VITE_SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY; opcionais: DFE_CNPJS, DFE_UF_AUTOR, DFE_AMBIENTE,
// DFE_CIENCIA_AUTOMATICA, DFE_ACEITAR_CADEIA_ICP, DFE_CHAVE_CRIPTOGRAFIA, DFE_URL_DISTRIBUICAO, DFE_URL_EVENTO,
// NFSE_AMBIENTE (producao|homologacao), NFSE_ADN_URL (base da API de contribuintes do ADN).
import type { VercelRequest, VercelResponse } from '@vercel/node'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'
import { createCipheriv, createDecipheriv, createHash, hkdfSync, randomBytes, timingSafeEqual } from 'node:crypto'
import { gunzipSync } from 'node:zlib'
import https from 'node:https'
import http from 'node:http'
import forge from 'node-forge'
import { SignedXml } from 'xml-crypto'

// ---------- utilidades ----------

function segredoConfere(recebido: string | string[] | undefined, esperado: string): boolean {
  if (typeof recebido !== 'string') return false
  const a = new Uint8Array(createHash('sha256').update(recebido).digest())
  const b = new Uint8Array(createHash('sha256').update(esperado).digest())
  return timingSafeEqual(a, b)
}

function descreverErro(e: unknown): string {
  if (!(e instanceof Error)) return 'erro desconhecido'
  const cause = (e as Error & { cause?: unknown }).cause
  const code = (e as Error & { code?: string }).code
  const base = cause instanceof Error ? `${e.message} (${cause.message})` : e.message
  return code ? `${base} [${code}]` : base
}

const soDigitos = (v: unknown) => String(v ?? '').replace(/\D/g, '')
const tag = (xml: string, nome: string): string | null => xml.match(new RegExp(`<${nome}(?:\\s[^>]*)?>([^<]*)</${nome}>`))?.[1]?.trim() || null
const bloco = (xml: string, nome: string): string | null => xml.match(new RegExp(`<${nome}(?:\\s[^>]*)?>([\\s\\S]*?)</${nome}>`))?.[1] ?? null
const NSU_ZERO = '000000000000000'
const nsuFmt = (n: string | null | undefined) => String(n ?? '0').replace(/\D/g, '').padStart(15, '0')

function dhBrasilia(d = new Date()): string {
  return `${new Date(d.getTime() - 3 * 3600 * 1000).toISOString().slice(0, 19)}-03:00`
}

// ---------- certificado A1 ----------

export interface Certificado {
  chavePem: string
  certPem: string
  certBase64: string // só o corpo, sem as linhas BEGIN/END (vai no XML assinado)
  cnpj: string | null
  validoAte: Date
  titular: string
}

// Lê o .pfx com node-forge (o Node moderno recusa os algoritmos antigos dos A1 brasileiros, como RC2-40).
export function abrirPfx(pfxB64: string, senha: string): Certificado {
  let p12: forge.pkcs12.Pkcs12Pfx
  try {
    const der = forge.util.decode64(pfxB64.replace(/\s+/g, ''))
    p12 = forge.pkcs12.pkcs12FromAsn1(forge.asn1.fromDer(der), false, senha)
  } catch (e) {
    throw new Error(`Não foi possível abrir o certificado (arquivo corrompido ou senha incorreta): ${descreverErro(e)}`)
  }
  const chaves = [
    ...(p12.getBags({ bagType: forge.pki.oids.pkcs8ShroudedKeyBag })[forge.pki.oids.pkcs8ShroudedKeyBag] ?? []),
    ...(p12.getBags({ bagType: forge.pki.oids.keyBag })[forge.pki.oids.keyBag] ?? []),
  ]
  const certs = p12.getBags({ bagType: forge.pki.oids.certBag })[forge.pki.oids.certBag] ?? []
  const chave = chaves[0]?.key as forge.pki.rsa.PrivateKey | undefined
  if (!chave) throw new Error('O arquivo do certificado não tem chave privada.')
  // O certificado da empresa é o que casa com a chave privada (o arquivo também traz a cadeia da autoridade).
  const modulo = (chave as forge.pki.rsa.PrivateKey).n.toString(16)
  const cert = certs.map((c) => c.cert).find((c): c is forge.pki.Certificate => !!c && (c.publicKey as forge.pki.rsa.PublicKey).n.toString(16) === modulo)
  if (!cert) throw new Error('Certificado correspondente à chave privada não encontrado no arquivo.')
  const certPem = forge.pki.certificateToPem(cert)
  const cn = String(cert.subject.getField('CN')?.value ?? '')
  const cnpjNoNome = cn.match(/:(\d{14})\b/)?.[1] ?? null
  return {
    chavePem: forge.pki.privateKeyToPem(chave),
    certPem,
    certBase64: certPem.replace(/-----(BEGIN|END) CERTIFICATE-----/g, '').replace(/\s+/g, ''),
    cnpj: cnpjNoNome,
    validoAte: cert.validity.notAfter,
    titular: cn,
  }
}

// ---------- certificado guardado no banco (criptografado) ----------

// Chave AES-256 derivada de um segredo do servidor: DFE_CHAVE_CRIPTOGRAFIA, se definida, ou a chave de serviço
// do Supabase. O banco sozinho não basta para abrir o certificado. (Se a chave de serviço for trocada e não
// houver DFE_CHAVE_CRIPTOGRAFIA, é preciso enviar o certificado de novo.)
function chaveDeCriptografia(): Uint8Array {
  const base = process.env.DFE_CHAVE_CRIPTOGRAFIA || process.env.SUPABASE_SERVICE_ROLE_KEY
  if (!base) throw new Error('Sem segredo do servidor para criptografar o certificado.')
  return new Uint8Array(hkdfSync('sha256', base, 'mci-dfe-certificado-v1', 'aes-256-gcm', 32))
}

export function cifrarSegredo(texto: string): string {
  const iv = new Uint8Array(randomBytes(12))
  const cifra = createCipheriv('aes-256-gcm', chaveDeCriptografia(), iv)
  const dados = new Uint8Array(Buffer.concat([cifra.update(texto, 'utf8') as unknown as Uint8Array, cifra.final() as unknown as Uint8Array]))
  const tag = new Uint8Array(cifra.getAuthTag())
  return Buffer.concat([iv, tag, dados] as unknown as Uint8Array[]).toString('base64')
}

export function decifrarSegredo(cifrado: string): string {
  const tudo = new Uint8Array(Buffer.from(cifrado, 'base64'))
  const decifra = createDecipheriv('aes-256-gcm', chaveDeCriptografia(), tudo.slice(0, 12))
  decifra.setAuthTag(tudo.slice(12, 28))
  return Buffer.concat([decifra.update(tudo.slice(28)) as unknown as Uint8Array, decifra.final() as unknown as Uint8Array] as unknown as Uint8Array[]).toString('utf8')
}

export interface CertificadoGuardado {
  cnpj: string // CNPJ do certificado (dono)
  cert: Certificado
  origem: 'painel' | 'variavel'
}

function abrirCifrado(cifrado: string, rotulo: string): Certificado {
  let dados: { pfx: string; senha: string }
  try {
    dados = JSON.parse(decifrarSegredo(cifrado)) as { pfx: string; senha: string }
  } catch {
    throw new Error(`Não foi possível abrir o certificado guardado${rotulo} (a chave do servidor mudou?). Envie o certificado de novo pela tela.`)
  }
  return abrirPfx(dados.pfx, dados.senha)
}

const semTabela = (msg: string) => /relation .* does not exist|does not exist|schema cache/i.test(msg)

// Todos os certificados: os enviados pela tela (um por CNPJ); antes da migration 0103, o único da tabela antiga;
// na falta de qualquer um, o das variáveis de ambiente.
export async function carregarCertificados(supabase: SupabaseClient): Promise<CertificadoGuardado[]> {
  const lista: CertificadoGuardado[] = []
  const { data, error } = await supabase.from('dfe_certificados').select('cnpj, cifrado').order('cnpj')
  if (error && !semTabela(error.message)) throw new Error(`Erro ao ler os certificados: ${error.message}`)
  for (const linha of (data ?? []) as { cnpj: string; cifrado: string }[]) {
    lista.push({ cnpj: linha.cnpj, cert: abrirCifrado(linha.cifrado, ` do CNPJ ${linha.cnpj}`), origem: 'painel' })
  }
  if (lista.length === 0) {
    const { data: antigo, error: erroAntigo } = await supabase.from('dfe_certificado').select('cifrado').eq('id', 1).maybeSingle()
    if (erroAntigo && !semTabela(erroAntigo.message)) throw new Error(`Erro ao ler o certificado: ${erroAntigo.message}`)
    if (antigo?.cifrado) {
      const cert = abrirCifrado(antigo.cifrado as string, '')
      lista.push({ cnpj: cert.cnpj ?? '', cert, origem: 'painel' })
    }
  }
  if (lista.length === 0 && process.env.DFE_CERT_PFX_BASE64) {
    const cert = abrirPfx(process.env.DFE_CERT_PFX_BASE64, process.env.DFE_CERT_SENHA ?? '')
    lista.push({ cnpj: cert.cnpj ?? '', cert, origem: 'variavel' })
  }
  return lista
}

// Certificado para consultar um CNPJ: o do próprio CNPJ; senão, um da mesma raiz (8 primeiros dígitos); senão, o
// primeiro (a SEFAZ/ADN recusam se a raiz não bater, e a tela mostra o motivo). Vencidos ficam por último.
export function certificadoPara(lista: CertificadoGuardado[], cnpj: string): CertificadoGuardado | null {
  const validos = [...lista].sort((a, b) => Number(b.cert.validoAte.getTime() > Date.now()) - Number(a.cert.validoAte.getTime() > Date.now()))
  return (
    validos.find((c) => c.cnpj === cnpj) ??
    validos.find((c) => c.cnpj.slice(0, 8) === cnpj.slice(0, 8)) ??
    validos[0] ??
    null
  )
}

// Compatível com o uso antigo: o melhor certificado para o CNPJ informado (ou o primeiro).
export async function carregarCertificadoConfigurado(
  supabase: SupabaseClient,
  cnpj = ''
): Promise<{ cert: Certificado; origem: 'painel' | 'variavel' } | null> {
  const lista = await carregarCertificados(supabase)
  const escolhido = cnpj ? certificadoPara(lista, cnpj) : (lista[0] ?? null)
  return escolhido ? { cert: escolhido.cert, origem: escolhido.origem } : null
}

// ---------- chamadas SOAP à SEFAZ ----------

const URLS = {
  producao: {
    distribuicao: 'https://www1.nfe.fazenda.gov.br/NFeDistribuicaoDFe/NFeDistribuicaoDFe.asmx',
    evento: 'https://www.nfe.fazenda.gov.br/NFeRecepcaoEvento4/NFeRecepcaoEvento4.asmx',
  },
  homologacao: {
    distribuicao: 'https://hom1.nfe.fazenda.gov.br/NFeDistribuicaoDFe/NFeDistribuicaoDFe.asmx',
    evento: 'https://hom.nfe.fazenda.gov.br/NFeRecepcaoEvento4/NFeRecepcaoEvento4.asmx',
  },
}

function ambiente(): { tpAmb: 1 | 2; urls: { distribuicao: string; evento: string } } {
  const homolog = (process.env.DFE_AMBIENTE ?? '').toLowerCase().startsWith('homolog')
  const base = homolog ? URLS.homologacao : URLS.producao
  return {
    tpAmb: homolog ? 2 : 1,
    urls: {
      distribuicao: process.env.DFE_URL_DISTRIBUICAO || base.distribuicao,
      evento: process.env.DFE_URL_EVENTO || base.evento,
    },
  }
}

function postarSoap(url: string, acao: string, envelope: string, cert: Certificado): Promise<string> {
  return new Promise((resolve, reject) => {
    const alvo = new URL(url)
    const usaTls = alvo.protocol === 'https:'
    const opcoes: https.RequestOptions = {
      method: 'POST',
      hostname: alvo.hostname,
      port: alvo.port || (usaTls ? 443 : 80),
      path: alvo.pathname + alvo.search,
      headers: {
        'Content-Type': `application/soap+xml; charset=utf-8; action="${acao}"`,
        'Content-Length': Buffer.byteLength(envelope),
      },
      timeout: 25000,
      ...(usaTls
        ? {
            key: cert.chavePem,
            cert: cert.certPem,
            // A cadeia ICP-Brasil da SEFAZ não vem no repositório de confiança padrão do Node. Só desligue a
            // verificação (DFE_ACEITAR_CADEIA_ICP=1) se a conexão falhar por isso.
            rejectUnauthorized: process.env.DFE_ACEITAR_CADEIA_ICP !== '1',
          }
        : {}),
    }
    const req = (usaTls ? https : http).request(opcoes, (res) => {
      let texto = ''
      res.setEncoding('utf-8')
      res.on('data', (c: string) => (texto += c))
      res.on('end', () => {
        if ((res.statusCode ?? 0) >= 400) reject(new Error(`SEFAZ respondeu HTTP ${res.statusCode}: ${texto.replace(/\s+/g, ' ').slice(0, 300)}`))
        else resolve(texto)
      })
    })
    req.on('timeout', () => req.destroy(new Error('SEFAZ não respondeu a tempo (timeout)')))
    req.on('error', reject)
    req.write(envelope)
    req.end()
  })
}

const NS_SOAP = 'http://www.w3.org/2003/05/soap-envelope'

function envelopeDistribuicao(cnpj: string, ultNsu: string, tpAmb: number, cUF: string): string {
  const msg =
    `<distDFeInt xmlns="http://www.portalfiscal.inf.br/nfe" versao="1.01"><tpAmb>${tpAmb}</tpAmb><cUFAutor>${cUF}</cUFAutor>` +
    `<CNPJ>${cnpj}</CNPJ><distNSU><ultNSU>${ultNsu}</ultNSU></distNSU></distDFeInt>`
  return (
    `<?xml version="1.0" encoding="utf-8"?><soap12:Envelope xmlns:soap12="${NS_SOAP}"><soap12:Body>` +
    `<nfeDistDFeInteresse xmlns="http://www.portalfiscal.inf.br/nfe/wsdl/NFeDistribuicaoDFe"><nfeDadosMsg>${msg}</nfeDadosMsg></nfeDistDFeInteresse>` +
    `</soap12:Body></soap12:Envelope>`
  )
}

// Consulta de UM NSU específico: serve para recuperar notas que ficaram para trás (até 90 dias); limite de 20 por hora.
function envelopeConsNsu(cnpj: string, nsu: string, tpAmb: number, cUF: string): string {
  const msg =
    `<distDFeInt xmlns="http://www.portalfiscal.inf.br/nfe" versao="1.01"><tpAmb>${tpAmb}</tpAmb><cUFAutor>${cUF}</cUFAutor>` +
    `<CNPJ>${cnpj}</CNPJ><consNSU><NSU>${nsu}</NSU></consNSU></distDFeInt>`
  return (
    `<?xml version="1.0" encoding="utf-8"?><soap12:Envelope xmlns:soap12="${NS_SOAP}"><soap12:Body>` +
    `<nfeDistDFeInteresse xmlns="http://www.portalfiscal.inf.br/nfe/wsdl/NFeDistribuicaoDFe"><nfeDadosMsg>${msg}</nfeDadosMsg></nfeDistDFeInteresse>` +
    `</soap12:Body></soap12:Envelope>`
  )
}

interface DocZip {
  nsu: string
  schema: string
  xml: string
}
interface RetornoDistribuicao {
  cStat: string
  motivo: string
  ultNsu: string
  maxNsu: string
  docs: DocZip[]
}

function lerRetornoDistribuicao(resposta: string): RetornoDistribuicao {
  const ret = resposta.match(/<retDistDFeInt[\s\S]*?<\/retDistDFeInt>/)?.[0]
  if (!ret) throw new Error(`Resposta inesperada da SEFAZ: ${resposta.replace(/\s+/g, ' ').slice(0, 300)}`)
  const docs: DocZip[] = []
  for (const m of ret.matchAll(/<docZip\b([^>]*)>([\s\S]*?)<\/docZip>/g)) {
    const nsu = m[1].match(/NSU="(\d+)"/)?.[1] ?? ''
    const schema = m[1].match(/schema="([^"]+)"/)?.[1] ?? ''
    docs.push({ nsu, schema, xml: new TextDecoder('utf-8').decode(gunzipSync(new Uint8Array(Buffer.from(m[2].replace(/\s+/g, ''), 'base64')))) })
  }
  return { cStat: tag(ret, 'cStat') ?? '', motivo: tag(ret, 'xMotivo') ?? '', ultNsu: nsuFmt(tag(ret, 'ultNSU')), maxNsu: nsuFmt(tag(ret, 'maxNSU')), docs }
}

// ---------- gravação das notas ----------

interface Contagem {
  resumos: number
  completas: number
  eventos: number
  ignoradas: number // fora do período configurado
}

// Período de captura (a SEFAZ não filtra por data: a rotina lê tudo e só grava o que cai na janela).
export interface Janela {
  inicio: string | null // AAAA-MM-DD
  fim: string | null
}

export async function carregarJanela(supabase: SupabaseClient): Promise<Janela> {
  const { data, error } = await supabase.from('dfe_config').select('data_inicio, data_fim').eq('id', 1).maybeSingle()
  if (error && !/does not exist/i.test(error.message)) throw new Error(`Erro ao ler o período de captura: ${error.message}`)
  return { inicio: data?.data_inicio ?? null, fim: data?.data_fim ?? null }
}

// `dhEmi` vem como 2026-11-20T10:00:00-03:00: vale o dia que está escrito nele (dia da emissão, no fuso do emitente).
function dentroDaJanela(dhEmi: string | null, janela: Janela): boolean {
  if (!janela.inicio && !janela.fim) return true
  const dia = dhEmi?.slice(0, 10)
  if (!dia || !/^\d{4}-\d{2}-\d{2}$/.test(dia)) return true // sem data legível: não descarta
  if (janela.inicio && dia < janela.inicio) return false
  if (janela.fim && dia > janela.fim) return false
  return true
}

const SITUACAO_RESUMO: Record<string, 'autorizada' | 'denegada' | 'cancelada'> = { '1': 'autorizada', '2': 'denegada', '3': 'cancelada' }

async function gravarDocumento(supabase: SupabaseClient, cnpj: string, doc: DocZip, contagem: Contagem, janela: Janela): Promise<void> {
  const base = doc.schema.toLowerCase()
  if (base.startsWith('resnfe')) {
    const chave = tag(doc.xml, 'chNFe')
    if (!chave) return
    if (!dentroDaJanela(tag(doc.xml, 'dhEmi'), janela)) {
      contagem.ignoradas++
      return
    }
    const { error } = await supabase.from('nfe_entrada').upsert(
      {
        chave,
        cnpj_destinatario: cnpj,
        nsu: doc.nsu,
        emitente_cnpj: tag(doc.xml, 'CNPJ') ?? tag(doc.xml, 'CPF'),
        emitente_nome: tag(doc.xml, 'xNome'),
        emitente_ie: tag(doc.xml, 'IE'),
        data_emissao: tag(doc.xml, 'dhEmi'),
        valor: Number(tag(doc.xml, 'vNF') ?? 0),
        tipo_operacao: Number(tag(doc.xml, 'tpNF') ?? 1),
        situacao: SITUACAO_RESUMO[tag(doc.xml, 'cSitNFe') ?? '1'] ?? 'autorizada',
      },
      // Se já temos a nota (resumo ou completa), o resumo não sobrescreve nada.
      { onConflict: 'chave', ignoreDuplicates: true }
    )
    if (error) throw new Error(`gravar resumo: ${error.message}`)
    contagem.resumos++
    return
  }
  if (base.startsWith('procnfe')) {
    const chave = doc.xml.match(/\bId="NFe(\d{44})"/)?.[1] ?? tag(doc.xml, 'chNFe')
    if (!chave) return
    const emit = bloco(doc.xml, 'emit') ?? ''
    const ide = bloco(doc.xml, 'ide') ?? ''
    if (!dentroDaJanela(tag(ide, 'dhEmi') ?? tag(ide, 'dEmi'), janela)) {
      contagem.ignoradas++
      return
    }
    const cStat = doc.xml.match(/<protNFe[\s\S]*?<cStat>(\d+)<\/cStat>/)?.[1]
    const situacao = cStat === '110' || cStat === '301' || cStat === '302' ? 'denegada' : cStat === '101' ? 'cancelada' : 'autorizada'
    const { error } = await supabase.from('nfe_entrada').upsert(
      {
        chave,
        cnpj_destinatario: cnpj,
        nsu: doc.nsu,
        emitente_cnpj: tag(emit, 'CNPJ') ?? tag(emit, 'CPF'),
        emitente_nome: tag(emit, 'xNome'),
        emitente_ie: tag(emit, 'IE'),
        numero: tag(ide, 'nNF'),
        serie: tag(ide, 'serie'),
        data_emissao: tag(ide, 'dhEmi') ?? tag(ide, 'dEmi'),
        natureza_operacao: tag(ide, 'natOp'),
        tipo_operacao: Number(tag(ide, 'tpNF') ?? 1),
        valor: Number(tag(bloco(doc.xml, 'ICMSTot') ?? '', 'vNF') ?? tag(doc.xml, 'vNF') ?? 0),
        situacao,
        xml: doc.xml,
        completa: true,
        atualizado_em: new Date().toISOString(),
      },
      { onConflict: 'chave' }
    )
    if (error) throw new Error(`gravar nota completa: ${error.message}`)
    // Um cancelamento que chegou antes da nota continua valendo.
    const { data: cancel } = await supabase.from('nfe_entrada_eventos').select('id').eq('chave', chave).eq('tipo_evento', '110111').limit(1)
    if (cancel && cancel.length > 0) await supabase.from('nfe_entrada').update({ situacao: 'cancelada' }).eq('chave', chave)
    contagem.completas++
    return
  }
  if (base.startsWith('resevento') || base.startsWith('proceventonfe')) {
    const chave = tag(doc.xml, 'chNFe')
    const tipo = tag(doc.xml, 'tpEvento')
    if (!chave || !tipo) return
    if (janela.inicio || janela.fim) {
      // Com período definido, só guarda evento de nota que está no banco (as de fora da janela foram descartadas).
      const { data: existe } = await supabase.from('nfe_entrada').select('chave').eq('chave', chave).limit(1)
      if (!existe || existe.length === 0) {
        contagem.ignoradas++
        return
      }
    }
    const { error } = await supabase.from('nfe_entrada_eventos').upsert(
      {
        chave,
        nsu: doc.nsu,
        tipo_evento: tipo,
        sequencia: Number(tag(doc.xml, 'nSeqEvento') ?? 1),
        descricao: tag(doc.xml, 'xEvento') ?? tag(doc.xml, 'descEvento'),
        data_evento: tag(doc.xml, 'dhEvento'),
        xml: base.startsWith('proceventonfe') ? doc.xml : null,
      },
      { onConflict: 'chave,tipo_evento,sequencia', ignoreDuplicates: true }
    )
    if (error) throw new Error(`gravar evento: ${error.message}`)
    if (tipo === '110111') await supabase.from('nfe_entrada').update({ situacao: 'cancelada' }).eq('chave', chave)
    contagem.eventos++
  }
}

// ---------- Ciência da Operação (evento 210210) ----------

function assinarEvento(infEventoXml: string, cert: Certificado): string {
  const xml = `<evento xmlns="http://www.portalfiscal.inf.br/nfe" versao="1.00">${infEventoXml}</evento>`
  const sig = new SignedXml({
    privateKey: cert.chavePem,
    publicCert: cert.certPem,
    signatureAlgorithm: 'http://www.w3.org/2000/09/xmldsig#rsa-sha1',
    canonicalizationAlgorithm: 'http://www.w3.org/TR/2001/REC-xml-c14n-20010315',
  })
  sig.addReference({
    xpath: "//*[local-name(.)='infEvento']",
    transforms: ['http://www.w3.org/2000/09/xmldsig#enveloped-signature', 'http://www.w3.org/TR/2001/REC-xml-c14n-20010315'],
    digestAlgorithm: 'http://www.w3.org/2000/09/xmldsig#sha1',
  })
  sig.computeSignature(xml, { location: { reference: "//*[local-name(.)='infEvento']", action: 'after' } })
  return sig.getSignedXml()
}

export function montarEnvioCiencia(chave: string, cnpj: string, tpAmb: number, cert: Certificado, agora = new Date()): string {
  const id = `ID210210${chave}01`
  const infEvento =
    `<infEvento Id="${id}"><cOrgao>91</cOrgao><tpAmb>${tpAmb}</tpAmb><CNPJ>${cnpj}</CNPJ><chNFe>${chave}</chNFe>` +
    `<dhEvento>${dhBrasilia(agora)}</dhEvento><tpEvento>210210</tpEvento><nSeqEvento>1</nSeqEvento><verEvento>1.00</verEvento>` +
    `<detEvento versao="1.00"><descEvento>Ciencia da Operacao</descEvento></detEvento></infEvento>`
  const evento = assinarEvento(infEvento, cert)
  const env = `<envEvento xmlns="http://www.portalfiscal.inf.br/nfe" versao="1.00"><idLote>1</idLote>${evento.replace(/^<\?xml[^>]*\?>/, '').replace(/ xmlns="http:\/\/www\.portalfiscal\.inf\.br\/nfe"/, '')}</envEvento>`
  return (
    `<?xml version="1.0" encoding="utf-8"?><soap12:Envelope xmlns:soap12="${NS_SOAP}"><soap12:Body>` +
    `<nfeDadosMsg xmlns="http://www.portalfiscal.inf.br/nfe/wsdl/NFeRecepcaoEvento4">${env}</nfeDadosMsg></soap12:Body></soap12:Envelope>`
  )
}

// cStat 135 = evento registrado; 136 = registrado sem vincular; 573 = já havia sido registrado (duplicidade).
const CSTAT_EVENTO_OK = new Set(['135', '136', '573'])

// `chaves` (opcional): só essas notas; sem ela, as mais recentes do CNPJ que ainda não têm ciência.
export async function registrarCiencias(supabase: SupabaseClient, cnpj: string, cert: Certificado, limite: number, chaves?: string[]) {
  const { tpAmb, urls } = ambiente()
  let alvos: { chave: string }[]
  if (chaves) {
    alvos = chaves.slice(0, limite).map((chave) => ({ chave }))
  } else {
    const { data } = await supabase
      .from('nfe_entrada')
      .select('chave')
      .eq('cnpj_destinatario', cnpj)
      .eq('completa', false)
      .is('manifestacao', null)
      .eq('situacao', 'autorizada')
      .order('data_emissao', { ascending: false })
      .limit(limite)
    alvos = (data ?? []) as { chave: string }[]
  }
  const resultado = { tentadas: 0, registradas: 0, erros: [] as string[] }
  for (const { chave } of alvos) {
    resultado.tentadas++
    try {
      const resposta = await postarSoap(urls.evento, 'http://www.portalfiscal.inf.br/nfe/wsdl/NFeRecepcaoEvento4/nfeRecepcaoEvento', montarEnvioCiencia(chave, cnpj, tpAmb, cert), cert)
      const retEvento = resposta.match(/<retEvento[\s\S]*?<\/retEvento>/)?.[0] ?? resposta
      const cStat = tag(retEvento, 'cStat')
      if (cStat && CSTAT_EVENTO_OK.has(cStat)) {
        await supabase.from('nfe_entrada').update({ manifestacao: 'ciencia', manifestada_em: new Date().toISOString() }).eq('chave', chave)
        resultado.registradas++
      } else {
        resultado.erros.push(`${chave}: cStat ${cStat ?? '?'} ${tag(retEvento, 'xMotivo') ?? resposta.slice(0, 120)}`)
      }
    } catch (e) {
      resultado.erros.push(`${chave}: ${descreverErro(e)}`)
      break // falha de conexão: não insiste nas demais
    }
  }
  return resultado
}

// ---------- consulta por CNPJ ----------

export interface ResumoCnpj {
  cnpj: string
  consultas: number
  resumos: number
  completas: number
  eventos: number
  ignoradas: number
  ultNsu?: string
  maxNsu?: string
  situacao: string
  ciencia?: { tentadas: number; registradas: number; erros: string[] }
}

const pausa = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms))

// Trava ATÔMICA antes de consultar: só uma execução por vez consulta um CNPJ (botão e agendador não se atropelam)
// e nunca antes do horário liberado. Consulta repetida é o que a SEFAZ pune com o bloqueio 656.
async function reservarConsulta(supabase: SupabaseClient, cnpj: string): Promise<{ reservou: boolean; controle: Record<string, unknown> | null }> {
  const { error: erroLinha } = await supabase.from('dfe_controle').upsert({ cnpj }, { onConflict: 'cnpj', ignoreDuplicates: true })
  if (erroLinha) throw new Error(`controle da consulta: ${erroLinha.message}`)
  const agora = new Date()
  const { data, error } = await supabase
    .from('dfe_controle')
    .update({ proxima_consulta: new Date(agora.getTime() + 3 * 60_000).toISOString() }) // reserva curta; o fim da consulta grava a definitiva
    .eq('cnpj', cnpj)
    .or(`proxima_consulta.is.null,proxima_consulta.lte.${agora.toISOString()}`)
    .select('cnpj')
  if (error) throw new Error(`reservar consulta: ${error.message}`)
  const { data: controle } = await supabase.from('dfe_controle').select('*').eq('cnpj', cnpj).maybeSingle()
  return { reservou: (data?.length ?? 0) > 0, controle: (controle as Record<string, unknown> | null) ?? null }
}

async function consultarCnpj(supabase: SupabaseClient, alvo: Alvo, cert: Certificado, ciencia: boolean, fim: number, janela: Janela): Promise<ResumoCnpj> {
  const cnpj = alvo.cnpj
  const resumo: ResumoCnpj = { cnpj, consultas: 0, resumos: 0, completas: 0, eventos: 0, ignoradas: 0, situacao: '' }
  const { reservou, controle } = await reservarConsulta(supabase, cnpj)
  if (!reservou) {
    resumo.situacao = `aguardando até ${String(controle?.proxima_consulta ?? '?')} (intervalo exigido pela SEFAZ ou outra consulta em andamento)`
    resumo.ultNsu = controle?.ult_nsu as string | undefined
    return resumo
  }
  // O NSU é o NOSSO ponteiro: só avança depois de gravar os documentos. Nunca adotamos o NSU que a SEFAZ devolve em erro.
  let ultNsu = nsuFmt((controle?.ult_nsu as string | undefined) ?? NSU_ZERO)
  const { tpAmb, urls } = ambiente()
  const contagem: Contagem = { resumos: 0, completas: 0, eventos: 0, ignoradas: 0 }
  let proxima: Date | null = null
  let statusFinal = ''
  let mensagem = ''
  let erro = false
  let maxNsu = (controle?.max_nsu as string | null | undefined) ?? null

  try {
    for (let i = 0; i < 20 && Date.now() < fim - 5000; i++) {
      if (i > 0) await pausa(1000) // continuação (ainda há notas): sem rajada de pedidos
      const resposta = await postarSoap(urls.distribuicao, 'http://www.portalfiscal.inf.br/nfe/wsdl/NFeDistribuicaoDFe/nfeDistDFeInteresse', envelopeDistribuicao(cnpj, ultNsu, tpAmb, alvo.uf), cert)
      const ret = lerRetornoDistribuicao(resposta)
      resumo.consultas++
      statusFinal = ret.cStat
      mensagem = ret.motivo
      if (ret.cStat === '138') {
        for (const doc of ret.docs) await gravarDocumento(supabase, cnpj, doc, contagem, janela)
        const progrediu = ret.ultNsu > ultNsu
        ultNsu = ret.ultNsu
        maxNsu = ret.maxNsu
        if (ret.ultNsu >= ret.maxNsu || !progrediu) {
          // Em dia (ou sem avanço, o que seria repetir o mesmo pedido): espera o intervalo da SEFAZ.
          proxima = new Date(Date.now() + 61 * 60_000)
          break
        }
        continue // ainda há documentos: segue direto, como a SEFAZ permite
      }
      if (ret.cStat === '137') {
        ultNsu = ret.ultNsu > ultNsu ? ret.ultNsu : ultNsu
        maxNsu = ret.maxNsu
        proxima = new Date(Date.now() + 61 * 60_000)
        break
      }
      if (ret.cStat === '656') {
        // Consumo indevido: bloqueio de cerca de 1 hora. A SEFAZ manda usar o ultNSU que ela devolve ("Deve ser
        // utilizado o ultNSU nas solicitações subsequentes"): seguimos esse número, mas SÓ PARA FRENTE, nunca
        // voltando atrás do que já lemos. Espera mais do que o pedido (70 min).
        if (ret.ultNsu > ultNsu) ultNsu = ret.ultNsu
        proxima = new Date(Date.now() + 70 * 60_000)
        erro = true
        break
      }
      erro = true
      proxima = new Date(Date.now() + 15 * 60_000)
      break
    }
  } catch (e) {
    erro = true
    mensagem = descreverErro(e)
    statusFinal = 'erro'
    proxima = new Date(Date.now() + 10 * 60_000)
  }

  if (resumo.consultas === 0 && !erro) {
    // Acabou o tempo antes de consultar: só devolve a reserva, sem registrar uma consulta que não houve.
    await supabase.from('dfe_controle').update({ proxima_consulta: null }).eq('cnpj', cnpj)
    resumo.situacao = 'adiado: sem tempo nesta chamada (tenta na próxima)'
    return resumo
  }

  await supabase.from('dfe_controle').upsert(
    {
      cnpj,
      ult_nsu: ultNsu,
      max_nsu: maxNsu,
      ultima_consulta: new Date().toISOString(),
      proxima_consulta: proxima?.toISOString() ?? null,
      ultimo_status: statusFinal,
      ultima_mensagem: mensagem.slice(0, 300),
      erros_seguidos: erro ? (Number(controle?.erros_seguidos ?? 0) || 0) + 1 : 0,
    },
    { onConflict: 'cnpj' }
  )

  Object.assign(resumo, contagem)
  resumo.ultNsu = ultNsu
  resumo.maxNsu = maxNsu ?? undefined
  resumo.situacao = erro ? `erro: ${statusFinal} ${mensagem}`.trim() : `ok: ${statusFinal} ${mensagem}`.trim()
  if (ciencia && !erro && Date.now() < fim) resumo.ciencia = await registrarCiencias(supabase, cnpj, cert, 20)
  return resumo
}

// ---------- handler ----------

export default async function handler(req: VercelRequest, res: VercelResponse) {
  try {
    await executar(req, res)
  } catch (e) {
    if (!res.headersSent) res.status(500).json({ error: `Falha inesperada na captura de NF-e: ${descreverErro(e)}` })
  }
}

async function executar(req: VercelRequest, res: VercelResponse) {
  if (req.method !== 'GET' && req.method !== 'POST') {
    res.setHeader('Allow', 'GET, POST')
    res.status(405).json({ error: 'Use GET ou POST.' })
    return
  }
  const secretEsperado = process.env.DFE_SYNC_SECRET
  if (!secretEsperado || !segredoConfere(req.headers['x-sync-secret'], secretEsperado)) {
    res.status(401).json({ error: 'Segredo ausente ou inválido (header x-sync-secret).' })
    return
  }
  const supabaseUrl = process.env.VITE_SUPABASE_URL
  const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY
  if (!supabaseUrl || !serviceRoleKey) {
    res.status(500).json({ error: 'Integração não configurada no servidor (variáveis do Supabase ausentes).' })
    return
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey)
  let certificados: CertificadoGuardado[]
  try {
    certificados = await carregarCertificados(supabase)
  } catch (e) {
    res.status(500).json({ error: descreverErro(e) })
    return
  }
  if (certificados.length === 0) {
    // Sem certificado ainda: não é erro (o agendador pode já estar criado antes do envio do certificado).
    res.status(200).json({ ok: true, desligado: true, motivo: 'Nenhum certificado A1 configurado (envie pela tela de Certificado digital).' })
    return
  }
  if (certificados.every((c) => c.cert.validoAte.getTime() < Date.now())) {
    res.status(500).json({ error: 'Todos os certificados A1 estão vencidos. Envie o certificado renovado.' })
    return
  }

  let alvos: Alvo[]
  try {
    alvos = await cnpjsParaConsultar(supabase, typeof req.query.cnpj === 'string' ? soDigitos(req.query.cnpj) : '')
  } catch (e) {
    res.status(500).json({ error: descreverErro(e) })
    return
  }

  if (req.query.fonte === 'nfse') {
    const resultado = await capturarNfse(supabase, certificados, alvos)
    res.status(resultado.ok ? 200 : 502).json(resultado)
    return
  }

  if (req.query.diagnostico === '1') {
    res.status(200).json({
      ok: true,
      diagnostico: true,
      certificados: certificados.map((c) => ({ origem: c.origem, cnpj: c.cnpj, validoAte: c.cert.validoAte.toISOString().slice(0, 10) })),
      ambiente: ambiente().tpAmb === 1 ? 'producao' : 'homologacao',
      cnpjs: alvos,
      cienciaAutomatica: process.env.DFE_CIENCIA_AUTOMATICA === '1',
    })
    return
  }
  const ciencia = req.query.ciencia === '1' ? true : req.query.ciencia === '0' ? false : process.env.DFE_CIENCIA_AUTOMATICA === '1'
  const resultado = await capturarNotas(supabase, certificados, alvos, ciencia)
  let recuperacao: ResumoRecuperacao[] = []
  try {
    recuperacao = await recuperarHistorico(supabase, certificados, alvos, Date.now() + 10_000)
  } catch (e) {
    recuperacao = [{ cnpj: '-', consultas: 0, recuperadas: 0, puladas: 0, situacao: `erro: ${descreverErro(e)}` }]
  }
  res.status(resultado.ok ? 200 : 502).json({ ...resultado, recuperacao })
}

// Código IBGE de cada UF (cUFAutor da consulta: a UF do cadastro do CNPJ).
const CODIGO_UF: Record<string, string> = {
  RO: '11', AC: '12', AM: '13', RR: '14', PA: '15', AP: '16', TO: '17', MA: '21', PI: '22', CE: '23', RN: '24', PB: '25', PE: '26',
  AL: '27', SE: '28', BA: '29', MG: '31', ES: '32', RJ: '33', SP: '35', PR: '41', SC: '42', RS: '43', MS: '50', MT: '51', GO: '52', DF: '53',
}

// A UF vem da sigla no nome da filial ("... SC", "... SP", "... CE"); sem sigla, vale DFE_UF_AUTOR (padrão 42 = SC).
function ufDoNome(nome: string | null): string {
  const padrao = process.env.DFE_UF_AUTOR || '42'
  const siglas = (nome ?? '').toUpperCase().match(/\b[A-Z]{2}\b/g) ?? []
  for (const sigla of siglas.reverse()) if (CODIGO_UF[sigla]) return CODIGO_UF[sigla]
  return padrao
}

export interface Alvo {
  cnpj: string
  nome: string | null
  uf: string
}

// CNPJs a consultar: DFE_CNPJS (se informado) ou o CNPJ de cada filial ativa; `so` restringe a um deles.
export async function cnpjsParaConsultar(supabase: SupabaseClient, so = ''): Promise<Alvo[]> {
  const alvos = new Map<string, Alvo>()
  const doEnv = (process.env.DFE_CNPJS ?? '').split(',').map(soDigitos).filter((c) => c.length === 14)
  const { data, error } = await supabase.from('filiais').select('nome, cnpj').eq('ativo', true)
  if (error) throw new Error(`Erro ao ler as filiais: ${error.message}`)
  const filiais = ((data ?? []) as { nome: string | null; cnpj: string | null }[]).map((f) => ({ nome: f.nome, cnpj: soDigitos(f.cnpj) })).filter((f) => f.cnpj.length === 14)
  const origem = doEnv.length > 0 ? doEnv.map((c) => ({ cnpj: c, nome: filiais.find((f) => f.cnpj === c)?.nome ?? null })) : filiais
  for (const o of origem) if (!alvos.has(o.cnpj)) alvos.set(o.cnpj, { cnpj: o.cnpj, nome: o.nome, uf: ufDoNome(o.nome) })
  const lista = Array.from(alvos.values())
  return so ? lista.filter((a) => a.cnpj === so) : lista
}

// Consulta a SEFAZ para os CNPJs informados (usado pelo agendador e pelo botão "Buscar notas agora" da tela).
export async function capturarNotas(
  supabase: SupabaseClient,
  certificados: CertificadoGuardado[],
  alvos: Alvo[],
  ciencia: boolean
): Promise<{ ok: boolean; aviso?: string; ciencia: boolean; cnpjs: ResumoCnpj[] }> {
  if (alvos.length === 0) {
    return { ok: true, aviso: 'Nenhum CNPJ para consultar (cadastre o CNPJ nas filiais ou defina DFE_CNPJS).', ciencia, cnpjs: [] }
  }
  const fim = Date.now() + 40_000
  const janela = await carregarJanela(supabase)
  const resultados: ResumoCnpj[] = []
  for (const alvo of alvos) {
    if (resultados.length > 0) await pausa(1500) // um CNPJ de cada vez, sem rajada
    const escolhido = certificadoPara(certificados, alvo.cnpj)
    if (!escolhido || escolhido.cert.validoAte.getTime() < Date.now()) {
      resultados.push({ cnpj: alvo.cnpj, consultas: 0, resumos: 0, completas: 0, eventos: 0, ignoradas: 0, situacao: 'erro: sem certificado válido para este CNPJ' })
      continue
    }
    resultados.push(await consultarCnpj(supabase, alvo, escolhido.cert, ciencia, fim, janela))
  }
  return { ok: resultados.every((r) => !r.situacao.startsWith('erro')), ciencia, cnpjs: resultados }
}


// ======================================================================================================
// NFS-e do Sistema Nacional (ADN): distribuição por NSU para o contribuinte, com o certificado A1 (mTLS).
//   GET {base}/DFe/{NSU}?cnpjConsulta={CNPJ}   base = https://adn.nfse.gov.br/contribuintes
// Resposta (JSON): StatusProcessamento (texto), LoteDFe [{ NSU, ChaveAcesso, TipoDocumento, TipoEvento?,
// ArquivoXml (XML em gzip+base64), DataHoraGeracao? }], Erros. Até 50 documentos por chamada.
// O manual oficial exige login e o Swagger só abre com certificado, então o código é defensivo: não supõe o
// sinal de fim nem se o NSU informado volta junto; limita as páginas por rodada; guarda a resposta crua quando
// algo foge do esperado; nunca grava a mesma nota duas vezes (chave de acesso única).
// ======================================================================================================

const NFSE_POR_LOTE = 50
const NFSE_PAGINAS_POR_RODADA = 10
const NFSE_ESPERA_FIM_MS = 60 * 60_000 // depois de chegar ao fim, espera 1 hora para consultar de novo
const NFSE_ESPERA_ERRO_MS = 2 * 60 * 60_000

function baseAdn(): string {
  if (process.env.NFSE_ADN_URL) return process.env.NFSE_ADN_URL.replace(/\/+$/, '')
  const homolog = (process.env.NFSE_AMBIENTE ?? '').toLowerCase().startsWith('homolog')
  return homolog ? 'https://adn.producaorestrita.nfse.gov.br/contribuintes' : 'https://adn.nfse.gov.br/contribuintes'
}

function obterJson(url: string, cert: Certificado): Promise<{ status: number; texto: string }> {
  return new Promise((resolve, reject) => {
    const alvo = new URL(url)
    const req = https.request(
      {
        method: 'GET',
        hostname: alvo.hostname,
        port: alvo.port || 443,
        path: alvo.pathname + alvo.search,
        headers: { Accept: 'application/json' },
        timeout: 25000,
        key: cert.chavePem,
        cert: cert.certPem,
        rejectUnauthorized: process.env.DFE_ACEITAR_CADEIA_ICP !== '1',
      },
      (res) => {
        let texto = ''
        res.setEncoding('utf-8')
        res.on('data', (c: string) => (texto += c))
        res.on('end', () => resolve({ status: res.statusCode ?? 0, texto }))
      }
    )
    req.on('timeout', () => req.destroy(new Error('O ADN não respondeu a tempo (timeout)')))
    req.on('error', reject)
    req.end()
  })
}

// Campo do JSON sem depender da caixa (o ADN usa PascalCase; aceitamos camelCase também).
function campo(obj: Record<string, unknown> | null | undefined, nome: string): unknown {
  if (!obj) return undefined
  if (nome in obj) return obj[nome]
  const alvo = nome.toLowerCase()
  const chave = Object.keys(obj).find((k) => k.toLowerCase() === alvo)
  return chave ? obj[chave] : undefined
}

export function decodificarArquivoXml(valor: string): string {
  const texto = valor.trim()
  if (texto.startsWith('<')) return texto
  const bytes = Buffer.from(texto, 'base64')
  try {
    return gunzipSync(new Uint8Array(bytes)).toString('utf-8')
  } catch {
    return bytes.toString('utf-8')
  }
}

const tagNfse = (xml: string, ...caminho: string[]): string | null => {
  let atual: string | null = xml
  for (const nome of caminho.slice(0, -1)) {
    atual = atual ? bloco(atual, nome) : null
    if (!atual) return null
  }
  return atual ? tag(atual, caminho[caminho.length - 1]) : null
}

export interface NfseLida {
  numero: string | null
  dataEmissao: string | null
  competencia: string | null
  prestadorCnpj: string | null
  prestadorNome: string | null
  tomadorDoc: string | null
  tomadorNome: string | null
  valorServico: number | null
  valorLiquido: number | null
}

// Campos principais do XML da NFS-e do padrão nacional (NFSe > infNFSe > DPS > infDPS).
export function lerNfse(xml: string): NfseLida {
  const inf = bloco(xml, 'infNFSe') ?? xml
  const dps = bloco(inf, 'infDPS') ?? inf
  const num = (v: string | null) => (v === null || v === '' || Number.isNaN(Number(v)) ? null : Number(v))
  const toma = bloco(dps, 'toma')
  const prest = bloco(dps, 'prest')
  const emit = bloco(inf, 'emit')
  return {
    numero: tag(inf, 'nNFSe'),
    dataEmissao: tag(dps, 'dhEmi') ?? tag(inf, 'dhProc'),
    competencia: tag(dps, 'dCompet'),
    prestadorCnpj: soDigitos(tagNfse(inf, 'emit', 'CNPJ') ?? (prest ? tag(prest, 'CNPJ') ?? tag(prest, 'CPF') : null)) || null,
    prestadorNome: (emit ? tag(emit, 'xNome') : null) ?? (prest ? tag(prest, 'xNome') : null),
    tomadorDoc: toma ? soDigitos(tag(toma, 'CNPJ') ?? tag(toma, 'CPF')) || null : null,
    tomadorNome: toma ? tag(toma, 'xNome') : null,
    valorServico: num(tagNfse(dps, 'valores', 'vServPrest', 'vServ') ?? tag(dps, 'vServ')),
    valorLiquido: num(tagNfse(inf, 'valores', 'vLiq') ?? tag(inf, 'vLiq')),
  }
}

export interface ResumoNfse {
  cnpj: string
  consultas: number
  notas: number
  eventos: number
  canceladas: number
  ultNsu: number
  situacao: string
}

async function reservarNfse(supabase: SupabaseClient, cnpj: string): Promise<{ reservou: boolean; controle: Record<string, unknown> | null }> {
  const { error: erroLinha } = await supabase.from('nfse_controle').upsert({ cnpj }, { onConflict: 'cnpj', ignoreDuplicates: true })
  if (erroLinha) throw new Error(`controle da NFS-e: ${erroLinha.message}`)
  const agora = new Date()
  const { data, error } = await supabase
    .from('nfse_controle')
    .update({ proxima_consulta: new Date(agora.getTime() + 3 * 60_000).toISOString() })
    .eq('cnpj', cnpj)
    .or(`proxima_consulta.is.null,proxima_consulta.lte.${agora.toISOString()}`)
    .select('cnpj')
  if (error) throw new Error(`reservar consulta da NFS-e: ${error.message}`)
  const { data: controle } = await supabase.from('nfse_controle').select('*').eq('cnpj', cnpj).maybeSingle()
  return { reservou: (data?.length ?? 0) > 0, controle: (controle as Record<string, unknown> | null) ?? null }
}

async function gravarDocumentoNfse(supabase: SupabaseClient, cnpj: string, doc: Record<string, unknown>, resumo: ResumoNfse): Promise<void> {
  const nsu = Number(campo(doc, 'NSU') ?? 0) || null
  const chave = String(campo(doc, 'ChaveAcesso') ?? '').trim()
  const tipo = String(campo(doc, 'TipoDocumento') ?? '').toUpperCase()
  const bruto = campo(doc, 'ArquivoXml')
  const xml = typeof bruto === 'string' && bruto ? decodificarArquivoXml(bruto) : ''
  if (tipo.includes('EVENTO') || /<(pedRegEvento|evento|infEvento)\b/.test(xml)) {
    const chaveNfse = tag(xml, 'chNFSe') ?? (chave || null)
    const tipoEvento = String(campo(doc, 'TipoEvento') ?? '') || (xml.match(/<(e\d{6})\b/)?.[1] ?? null)
    const { error } = await supabase.from('nfse_eventos').upsert(
      { id: `${chave || chaveNfse}-${nsu ?? 0}`, chave_nfse: chaveNfse, cnpj_consulta: cnpj, nsu, tipo_evento: tipoEvento, xml: xml || null },
      { onConflict: 'id' }
    )
    if (error) throw new Error(`gravar evento da NFS-e: ${error.message}`)
    resumo.eventos++
    // e101101 = cancelamento; e105102 = cancelamento por substituição (a nota deixa de valer).
    const cancela = /101101|105102|cancel/i.test(`${tipoEvento ?? ''} ${xml.slice(0, 4000)}`)
    if (cancela && chaveNfse) {
      const { data: alterada } = await supabase
        .from('nfse_documentos')
        .update({ situacao: /105102|substitui/i.test(`${tipoEvento ?? ''} ${xml.slice(0, 4000)}`) ? 'substituida' : 'cancelada' })
        .eq('chave', chaveNfse)
        .select('chave')
      if ((alterada?.length ?? 0) > 0) resumo.canceladas++
    }
    return
  }
  if (!chave) throw new Error('documento sem ChaveAcesso na resposta do ADN')
  const lida = xml ? lerNfse(xml) : null
  const papel = lida?.prestadorCnpj === cnpj ? 'emitida' : lida?.tomadorDoc === cnpj ? 'recebida' : 'outra'
  const { error } = await supabase.from('nfse_documentos').upsert(
    {
      chave,
      cnpj_consulta: cnpj,
      nsu,
      papel,
      numero: lida?.numero ?? null,
      data_emissao: lida?.dataEmissao ?? null,
      competencia: lida?.competencia ?? null,
      prestador_cnpj: lida?.prestadorCnpj ?? null,
      prestador_nome: lida?.prestadorNome ?? null,
      tomador_doc: lida?.tomadorDoc ?? null,
      tomador_nome: lida?.tomadorNome ?? null,
      valor_servico: lida?.valorServico ?? null,
      valor_liquido: lida?.valorLiquido ?? null,
      xml: xml || null,
    },
    { onConflict: 'chave' }
  )
  if (error) throw new Error(`gravar NFS-e: ${error.message}`)
  resumo.notas++
}

// Lê as NFS-e novas de um CNPJ. Para na primeira resposta fora do esperado e guarda o começo dela em
// ultima_mensagem (para análise), sem insistir: o ADN não publica regra de bloqueio, então a cautela é nossa.
export async function consultarNfseCnpj(supabase: SupabaseClient, cnpj: string, cert: Certificado, fim: number): Promise<ResumoNfse> {
  const resumo: ResumoNfse = { cnpj, consultas: 0, notas: 0, eventos: 0, canceladas: 0, ultNsu: 0, situacao: '' }
  const { reservou, controle } = await reservarNfse(supabase, cnpj)
  if (!reservou) {
    resumo.situacao = `aguardando até ${String(controle?.proxima_consulta ?? '?')} (intervalo entre consultas ou outra busca em andamento)`
    resumo.ultNsu = Number(controle?.ult_nsu ?? 0)
    return resumo
  }
  let nsu = Number(controle?.ult_nsu ?? 0) || 0
  let status = ''
  let erro: string | null = null
  let chegouAoFim = false
  try {
    for (let pagina = 0; pagina < NFSE_PAGINAS_POR_RODADA && Date.now() < fim; pagina++) {
      if (pagina > 0) await pausa(1200)
      const url = `${baseAdn()}/DFe/${nsu}?cnpjConsulta=${cnpj}`
      const { status: http, texto } = await obterJson(url, cert)
      resumo.consultas++
      let json: Record<string, unknown> | null = null
      try {
        json = JSON.parse(texto) as Record<string, unknown>
      } catch {
        throw new Error(`ADN respondeu HTTP ${http} sem JSON: ${texto.replace(/\s+/g, ' ').slice(0, 400)}`)
      }
      status = String(campo(json, 'StatusProcessamento') ?? '')
      const erros = campo(json, 'Erros')
      const listaErros = Array.isArray(erros) ? (erros as Record<string, unknown>[]) : []
      const textoErros = listaErros.map((e) => `${campo(e, 'Codigo') ?? ''} ${campo(e, 'Descricao') ?? ''}`.trim()).join('; ')
      const lote = campo(json, 'LoteDFe')
      const docs = Array.isArray(lote) ? (lote as Record<string, unknown>[]) : []
      // Fim: nenhum documento novo (o ADN pode responder 404 com E2230 ou um status "nenhum documento").
      const semDocumentos = docs.length === 0 && (http === 404 || /NENHUM|NAO_LOCALIZ|NÃO LOCALIZ/i.test(`${status} ${textoErros}`) || /E2230/.test(textoErros) || (http === 200 && listaErros.length === 0))
      if (semDocumentos) {
        chegouAoFim = true
        break
      }
      if (http >= 400 || listaErros.length > 0) {
        throw new Error(`ADN HTTP ${http}${status ? ` (${status})` : ''}: ${textoErros || texto.replace(/\s+/g, ' ').slice(0, 400)}`)
      }
      let maior = nsu
      for (const doc of docs) {
        await gravarDocumentoNfse(supabase, cnpj, doc, resumo)
        maior = Math.max(maior, Number(campo(doc, 'NSU') ?? 0) || 0)
      }
      // Avança pelo maior NSU recebido. Se não avançou (o ADN devolveu só o NSU informado), chegou ao fim.
      if (maior <= nsu) {
        chegouAoFim = true
        break
      }
      nsu = maior
      await supabase.from('nfse_controle').update({ ult_nsu: nsu }).eq('cnpj', cnpj)
      if (docs.length < NFSE_POR_LOTE) {
        chegouAoFim = true
        break
      }
    }
  } catch (e) {
    erro = descreverErro(e)
  }
  const agora = Date.now()
  const errosSeguidos = erro ? (Number(controle?.erros_seguidos ?? 0) || 0) + 1 : 0
  await supabase
    .from('nfse_controle')
    .update({
      ult_nsu: nsu,
      ultima_consulta: new Date(agora).toISOString(),
      // Erro: espera mais a cada erro seguido (2h, 4h, 8h… até 24h). Fim: 1 hora. Parou no meio (limite de páginas): 2 min.
      proxima_consulta: new Date(
        agora + (erro ? Math.min(NFSE_ESPERA_ERRO_MS * 2 ** (errosSeguidos - 1), 24 * 3600_000) : chegouAoFim ? NFSE_ESPERA_FIM_MS : 2 * 60_000)
      ).toISOString(),
      ultimo_status: erro ? 'erro' : status || (chegouAoFim ? 'sem novos documentos' : 'parcial'),
      ultima_mensagem: erro ? erro.slice(0, 900) : `${resumo.notas} nota(s), ${resumo.eventos} evento(s) nesta rodada`,
      erros_seguidos: errosSeguidos,
    })
    .eq('cnpj', cnpj)
  resumo.ultNsu = nsu
  resumo.situacao = erro ? `erro: ${erro}` : chegouAoFim ? 'em dia' : 'parcial (continua na próxima rodada)'
  return resumo
}

// NFS-e de cada CNPJ que tem certificado próprio ou da mesma raiz.
export async function capturarNfse(supabase: SupabaseClient, certificados: CertificadoGuardado[], alvos: Alvo[]): Promise<{ ok: boolean; aviso?: string; cnpjs: ResumoNfse[] }> {
  if (alvos.length === 0) return { ok: true, aviso: 'Nenhum CNPJ para consultar.', cnpjs: [] }
  const fim = Date.now() + 40_000
  const resultados: ResumoNfse[] = []
  for (const alvo of alvos) {
    const escolhido = certificadoPara(certificados, alvo.cnpj)
    if (!escolhido || escolhido.cnpj.slice(0, 8) !== alvo.cnpj.slice(0, 8) || escolhido.cert.validoAte.getTime() < Date.now()) {
      resultados.push({ cnpj: alvo.cnpj, consultas: 0, notas: 0, eventos: 0, canceladas: 0, ultNsu: 0, situacao: 'sem certificado válido da mesma raiz para este CNPJ' })
      continue
    }
    if (resultados.length > 0) await pausa(1500)
    resultados.push(await consultarNfseCnpj(supabase, alvo.cnpj, escolhido.cert, fim))
  }
  return { ok: resultados.every((r) => !r.situacao.startsWith('erro')), cnpjs: resultados }
}


// ======================================================================================================
// Recuperação de notas antigas (consNSU): volta NSU por NSU a partir do ponto atual da leitura, pulando os que já
// temos, até passar da data limite. No máximo RECUPERACAO_POR_HORA consultas por hora por CNPJ (a SEFAZ permite 20)
// e RECUPERACAO_POR_RODADA por chamada (o agendador roda a cada 15 min). 656 = para e espera 70 min.
// ======================================================================================================

const RECUPERACAO_POR_HORA = 12
const RECUPERACAO_POR_RODADA = 3
const RECUPERACAO_ANTIGAS_PARA_PARAR = 15 // notas seguidas mais antigas que a data limite: chegou ao fim

export interface ResumoRecuperacao {
  cnpj: string
  consultas: number
  recuperadas: number
  puladas: number
  nsuAtual?: number
  situacao: string
}

async function nsusQueJaTemos(supabase: SupabaseClient, cnpj: string): Promise<Set<number>> {
  const nsus = new Set<number>()
  for (let de = 0; ; de += 1000) {
    const { data, error } = await supabase.from('nfe_entrada').select('nsu').eq('cnpj_destinatario', cnpj).not('nsu', 'is', null).order('chave').range(de, de + 999)
    if (error) throw new Error(`ler NSUs já gravados: ${error.message}`)
    for (const l of (data ?? []) as { nsu: string | null }[]) if (l.nsu) nsus.add(Number(l.nsu))
    if (!data || data.length < 1000) return nsus
  }
}

async function recuperarCnpj(supabase: SupabaseClient, alvo: Alvo, cert: Certificado, fim: number): Promise<ResumoRecuperacao> {
  const cnpj = alvo.cnpj
  const resumo: ResumoRecuperacao = { cnpj, consultas: 0, recuperadas: 0, puladas: 0, situacao: '' }
  const agora = new Date()
  // Reserva atômica: uma execução por vez e nunca antes da hora liberada.
  const { data: reservada, error: erroReserva } = await supabase
    .from('dfe_recuperacao')
    .update({ proxima: new Date(agora.getTime() + 3 * 60_000).toISOString() })
    .eq('cnpj', cnpj)
    .eq('ativa', true)
    .or(`proxima.is.null,proxima.lte.${agora.toISOString()}`)
    .select('*')
  if (erroReserva) throw new Error(`reservar recuperação: ${erroReserva.message}`)
  const rec = ((reservada ?? []) as Record<string, unknown>[])[0]
  if (!rec) {
    resumo.situacao = 'aguardando (limite por hora, bloqueio ou outra execução)'
    return resumo
  }

  let nsu = Number(rec.nsu_atual ?? 0)
  let horaInicio = rec.hora_inicio ? new Date(String(rec.hora_inicio)).getTime() : 0
  let naHora = Number(rec.consultas_na_hora ?? 0)
  if (!horaInicio || agora.getTime() - horaInicio >= 60 * 60_000) {
    horaInicio = agora.getTime()
    naHora = 0
  }
  let antigas = Number(rec.antigas_seguidas ?? 0)
  const limite = rec.data_limite ? String(rec.data_limite) : null
  const janela: Janela = { inicio: limite, fim: null }
  const contagem: Contagem = { resumos: 0, completas: 0, eventos: 0, ignoradas: 0 }
  const jaTemos = await nsusQueJaTemos(supabase, cnpj)
  const { tpAmb, urls } = ambiente()
  let proxima: Date | null = null
  let status = String(rec.ultimo_status ?? '')
  let mensagem = ''
  let erro = false
  let concluida = false

  try {
    let consultasNestaRodada = 0
    while (nsu >= 1 && Date.now() < fim - 4000) {
      if (jaTemos.has(nsu)) {
        resumo.puladas++
        nsu--
        continue
      }
      if (naHora >= RECUPERACAO_POR_HORA) {
        proxima = new Date(horaInicio + 61 * 60_000)
        break
      }
      if (consultasNestaRodada >= RECUPERACAO_POR_RODADA) break
      if (consultasNestaRodada > 0) await pausa(1500)
      const resposta = await postarSoap(urls.distribuicao, 'http://www.portalfiscal.inf.br/nfe/wsdl/NFeDistribuicaoDFe/nfeDistDFeInteresse', envelopeConsNsu(cnpj, nsuFmt(String(nsu)), tpAmb, alvo.uf), cert)
      const ret = lerRetornoDistribuicao(resposta)
      consultasNestaRodada++
      naHora++
      resumo.consultas++
      status = ret.cStat
      mensagem = ret.motivo
      if (ret.cStat === '138') {
        for (const doc of ret.docs) {
          const antes = contagem.resumos + contagem.completas + contagem.eventos
          await gravarDocumento(supabase, cnpj, doc, contagem, janela)
          if (contagem.resumos + contagem.completas + contagem.eventos > antes) resumo.recuperadas++
          // Só nota (resumo ou completa) diz a data; evento não conta para o fim.
          const dhEmi = /^(resnfe|procnfe)/i.test(doc.schema) ? tag(doc.xml, 'dhEmi') : null
          if (dhEmi && limite) antigas = dhEmi.slice(0, 10) < limite ? antigas + 1 : 0
        }
        nsu--
        if (antigas >= RECUPERACAO_ANTIGAS_PARA_PARAR) {
          concluida = true
          break
        }
        continue
      }
      if (ret.cStat === '137') {
        // NSU sem documento para este CNPJ: segue para o anterior.
        nsu--
        continue
      }
      if (ret.cStat === '656') {
        proxima = new Date(Date.now() + 70 * 60_000)
        erro = true
        break
      }
      // Fora do prazo de 90 dias ou NSU inexistente: não há mais o que recuperar para trás.
      if (/fora de prazo|n[ãa]o est[áa] mais dispon|prazo|inexistente/i.test(ret.motivo) || ret.cStat === '632') {
        concluida = true
        break
      }
      erro = true
      proxima = new Date(Date.now() + 30 * 60_000)
      break
    }
    if (nsu < 1) concluida = true
  } catch (e) {
    erro = true
    status = 'erro'
    mensagem = descreverErro(e)
    proxima = new Date(Date.now() + 30 * 60_000)
  }

  const errosSeguidos = erro ? Number(rec.erros_seguidos ?? 0) + 1 : 0
  const desligar = concluida || errosSeguidos >= 5
  await supabase
    .from('dfe_recuperacao')
    .update({
      ativa: !desligar,
      nsu_atual: Math.max(nsu, 0),
      recuperadas: Number(rec.recuperadas ?? 0) + resumo.recuperadas,
      puladas: Number(rec.puladas ?? 0) + resumo.puladas,
      consultas: Number(rec.consultas ?? 0) + resumo.consultas,
      antigas_seguidas: antigas,
      hora_inicio: new Date(horaInicio).toISOString(),
      consultas_na_hora: naHora,
      proxima: proxima ? proxima.toISOString() : null,
      ultimo_status: status || null,
      ultima_mensagem: (concluida ? 'Recuperação concluída.' : errosSeguidos >= 5 ? `Parada após 5 erros seguidos: ${mensagem}` : mensagem).slice(0, 300) || null,
      erros_seguidos: errosSeguidos,
      concluida_em: concluida ? new Date().toISOString() : null,
    })
    .eq('cnpj', cnpj)
  resumo.nsuAtual = nsu
  resumo.situacao = concluida ? 'concluída' : erro ? `erro: ${status} ${mensagem}`.trim() : `em andamento (NSU ${nsu})`
  return resumo
}

// Avança a recuperação dos CNPJs que estão com ela ligada (chamada pelo agendador depois da leitura normal).
export async function recuperarHistorico(supabase: SupabaseClient, certificados: CertificadoGuardado[], alvos: Alvo[], fim: number): Promise<ResumoRecuperacao[]> {
  const { data, error } = await supabase.from('dfe_recuperacao').select('cnpj').eq('ativa', true)
  if (error) {
    if (/does not exist|schema cache/i.test(error.message)) return [] // migration 0104 ainda não rodou
    throw new Error(`ler recuperação: ${error.message}`)
  }
  const ativos = new Set(((data ?? []) as { cnpj: string }[]).map((r) => r.cnpj))
  const resultados: ResumoRecuperacao[] = []
  for (const alvo of alvos.filter((a) => ativos.has(a.cnpj))) {
    if (Date.now() > fim - 4000) break
    const escolhido = certificadoPara(certificados, alvo.cnpj)
    if (!escolhido || escolhido.cert.validoAte.getTime() < Date.now()) {
      resultados.push({ cnpj: alvo.cnpj, consultas: 0, recuperadas: 0, puladas: 0, situacao: 'sem certificado válido' })
      continue
    }
    resultados.push(await recuperarCnpj(supabase, alvo, escolhido.cert, fim))
  }
  return resultados
}
