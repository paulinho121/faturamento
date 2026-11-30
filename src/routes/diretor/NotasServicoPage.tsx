import { useEffect, useRef, useState } from 'react'
import { AppShell } from '../../components/layout/AppShell'
import { Skeleton } from '../../components/ui/Skeleton'
import { EmptyState } from '../../components/ui/EmptyState'
import { useAuth } from '../../auth/AuthContext'
import { supabase } from '../../lib/supabaseClient'
import { useToast } from '../../ui/ToastContext'
import { formatCurrency } from '../../lib/format'
import { navFiscal } from './nav'

interface Nfse {
  chave: string
  cnpj_consulta: string
  papel: 'emitida' | 'recebida' | 'outra'
  numero: string | null
  data_emissao: string | null
  competencia: string | null
  prestador_cnpj: string | null
  prestador_nome: string | null
  tomador_doc: string | null
  tomador_nome: string | null
  valor_servico: number | null
  valor_liquido: number | null
  situacao: 'autorizada' | 'cancelada' | 'substituida'
}

const POR_PAGINA = 50
const CAMPO =
  'rounded-xl border border-outline-variant bg-surface px-md py-xs font-body-md text-body-md text-on-surface focus:border-primary focus:outline-none'

function formataDoc(d: string | null): string {
  const v = (d ?? '').replace(/\D/g, '')
  if (v.length === 14) return `${v.slice(0, 2)}.${v.slice(2, 5)}.${v.slice(5, 8)}/${v.slice(8, 12)}-${v.slice(12)}`
  if (v.length === 11) return `${v.slice(0, 3)}.${v.slice(3, 6)}.${v.slice(6, 9)}-${v.slice(9)}`
  return d ?? '—'
}

const dataCurta = (iso: string | null) => (iso ? new Date(iso).toLocaleDateString('pt-BR') : '—')

function inicioDoMes(): string {
  const d = new Date(Date.now() - 3 * 3600 * 1000)
  return `${d.toISOString().slice(0, 7)}-01`
}

async function token(): Promise<string> {
  const { data } = await supabase.auth.getSession()
  return data.session?.access_token ?? ''
}

async function baixar(url: string, nome: string): Promise<{ ok: boolean; erro?: string }> {
  const resposta = await fetch(url, { headers: { Authorization: `Bearer ${await token()}` } })
  if (!resposta.ok) {
    let erro = `Erro ${resposta.status}`
    try {
      erro = String(((await resposta.json()) as { erro?: string }).erro ?? erro)
    } catch {
      /* sem corpo */
    }
    return { ok: false, erro }
  }
  const blob = await resposta.blob()
  const link = document.createElement('a')
  const href = URL.createObjectURL(blob)
  link.href = href
  link.download = nome
  document.body.appendChild(link)
  link.click()
  document.body.removeChild(link)
  URL.revokeObjectURL(href)
  return { ok: true }
}

// NFS-e lidas do Sistema Nacional (ADN) com o certificado de cada CNPJ: emitidas e recebidas, com o XML.
export function NotasServicoPage() {
  const { profile } = useAuth()
  const { push } = useToast()
  const [de, setDe] = useState(inicioDoMes())
  const [ate, setAte] = useState('')
  const [papel, setPapel] = useState<'' | 'emitida' | 'recebida'>('emitida')
  const [situacao, setSituacao] = useState('')
  const [busca, setBusca] = useState('')
  const [pagina, setPagina] = useState(0)
  const [notas, setNotas] = useState<Nfse[]>([])
  const [total, setTotal] = useState(0)
  const [totalValor, setTotalValor] = useState(0)
  const [carregando, setCarregando] = useState(true)
  const [erro, setErro] = useState<string | null>(null)
  const [baixando, setBaixando] = useState<string | null>(null)
  const sequencia = useRef(0)

  function filtros(): string {
    const p = new URLSearchParams()
    if (de) p.set('de', de)
    if (ate) p.set('ate', ate)
    if (papel) p.set('papel', papel)
    if (situacao) p.set('situacao', situacao)
    if (busca.trim()) p.set('q', busca.trim())
    return p.toString()
  }

  async function carregar(paginaAlvo = pagina) {
    const minha = ++sequencia.current
    setCarregando(true)
    setErro(null)
    try {
      const resposta = await fetch(`/api/dfe-certificado?recurso=nfse&limit=${POR_PAGINA}&offset=${paginaAlvo * POR_PAGINA}&${filtros()}`, {
        headers: { Authorization: `Bearer ${await token()}` },
      })
      const json = (await resposta.json()) as { itens?: Nfse[]; total?: number; totalValorAutorizadas?: number; erro?: string }
      if (minha !== sequencia.current) return
      if (resposta.ok) {
        setNotas(json.itens ?? [])
        setTotal(json.total ?? 0)
        setTotalValor(json.totalValorAutorizadas ?? 0)
      } else {
        setErro(
          /nfse_documentos/.test(json.erro ?? '') ? 'Rode a migration 0103 no Supabase para ativar as NFS-e.' : (json.erro ?? `Erro ${resposta.status} ao carregar.`)
        )
      }
    } catch {
      if (minha === sequencia.current) setErro('Não foi possível falar com o servidor.')
    }
    if (minha === sequencia.current) setCarregando(false)
  }

  useEffect(() => {
    const t = setTimeout(() => {
      setPagina(0)
      carregar(0)
    }, 350)
    return () => clearTimeout(t)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [de, ate, papel, situacao, busca])

  async function baixarXml(n: Nfse) {
    setBaixando(n.chave)
    const r = await baixar(`/api/dfe-certificado?recurso=nfse_xml&chave=${encodeURIComponent(n.chave)}`, `nfse-${n.numero ?? n.chave}.xml`)
    setBaixando(null)
    if (!r.ok) push('error', r.erro ?? 'Não foi possível baixar o XML.')
  }

  async function baixarZip() {
    setBaixando('zip')
    const r = await baixar(`/api/dfe-certificado?recurso=nfse_zip&${filtros()}`, `nfse-${new Date().toISOString().slice(0, 10)}.zip`)
    setBaixando(null)
    if (!r.ok) push('error', r.erro ?? 'Não foi possível baixar o arquivo.')
  }

  const totalPaginas = Math.max(Math.ceil(total / POR_PAGINA), 1)

  return (
    <AppShell title="NFS-e" navItems={navFiscal(profile)} onRefresh={() => carregar()}>
      <div className="mb-lg overflow-hidden rounded-xl border border-outline-variant bg-surface-container-lowest shadow-level2">
        <div className="flex flex-wrap items-start justify-between gap-sm border-b border-outline-variant p-lg">
          <div>
            <h3 className="font-title-md text-title-md text-on-surface">Notas fiscais de serviço (Sistema Nacional)</h3>
            <p className="font-label-md text-label-md text-on-surface-variant">
              Capturadas automaticamente do nfse.gov.br com o certificado de cada CNPJ. Baixe o XML de uma nota ou de todas as do filtro.
            </p>
          </div>
          <button
            type="button"
            onClick={baixarZip}
            disabled={baixando === 'zip'}
            className="flex items-center gap-xs rounded-full bg-primary px-lg py-sm font-label-md text-label-md text-on-primary hover:opacity-90 disabled:opacity-50"
          >
            <span className="material-symbols-outlined text-[18px]">folder_zip</span>
            {baixando === 'zip' ? 'Gerando…' : 'Baixar XMLs do filtro (.zip)'}
          </button>
        </div>

        <div className="flex flex-wrap items-end gap-sm border-b border-outline-variant p-md">
          <label className="block">
            <span className="mb-xs block font-label-md text-label-md text-on-surface-variant">Emitidas de</span>
            <input type="date" value={de} onChange={(e) => setDe(e.target.value)} className={CAMPO} />
          </label>
          <label className="block">
            <span className="mb-xs block font-label-md text-label-md text-on-surface-variant">até</span>
            <input type="date" value={ate} onChange={(e) => setAte(e.target.value)} className={CAMPO} />
          </label>
          <label className="block">
            <span className="mb-xs block font-label-md text-label-md text-on-surface-variant">Tipo</span>
            <select value={papel} onChange={(e) => setPapel(e.target.value as '' | 'emitida' | 'recebida')} className={CAMPO}>
              <option value="emitida">Emitidas pela empresa</option>
              <option value="recebida">Recebidas (empresa tomadora)</option>
              <option value="">Todas</option>
            </select>
          </label>
          <label className="block">
            <span className="mb-xs block font-label-md text-label-md text-on-surface-variant">Situação</span>
            <select value={situacao} onChange={(e) => setSituacao(e.target.value)} className={CAMPO}>
              <option value="">Todas</option>
              <option value="autorizada">Autorizadas</option>
              <option value="cancelada">Canceladas</option>
              <option value="substituida">Substituídas</option>
            </select>
          </label>
          <label className="block min-w-[220px] flex-1">
            <span className="mb-xs block font-label-md text-label-md text-on-surface-variant">Buscar</span>
            <input
              type="search"
              value={busca}
              onChange={(e) => setBusca(e.target.value)}
              placeholder="Cliente, prestador, CNPJ/CPF ou nº da nota…"
              className={`${CAMPO} w-full`}
            />
          </label>
        </div>

        {!carregando && !erro && (
          <div className="flex flex-wrap items-center justify-between gap-sm border-b border-outline-variant bg-surface-container-low px-lg py-sm">
            <p className="font-label-md text-label-md text-on-surface-variant">
              {total} nota{total === 1 ? '' : 's'} no filtro
            </p>
            <p className="font-body-md font-semibold text-body-md text-on-surface">Total autorizadas: {formatCurrency(totalValor)}</p>
          </div>
        )}

        {carregando ? (
          <div className="space-y-sm p-lg">
            <Skeleton className="h-12 w-full" />
            <Skeleton className="h-12 w-full" />
            <Skeleton className="h-12 w-full" />
          </div>
        ) : erro ? (
          <p className="p-lg font-body-md text-body-md text-error">{erro}</p>
        ) : notas.length === 0 ? (
          <EmptyState
            icon="receipt_long"
            title="Nenhuma NFS-e encontrada"
            description='Ajuste os filtros ou faça a primeira busca em Certificado digital → "Buscar NFS-e agora".'
          />
        ) : (
          <div className="divide-y divide-outline-variant">
            {notas.map((n) => {
              const outraParte = n.papel === 'emitida' ? { nome: n.tomador_nome, doc: n.tomador_doc, rotulo: 'Tomador' } : { nome: n.prestador_nome, doc: n.prestador_cnpj, rotulo: 'Prestador' }
              return (
                <div key={n.chave} className="flex flex-wrap items-center justify-between gap-sm p-lg">
                  <div className="min-w-0 flex-1" style={{ minWidth: 240 }}>
                    <p className="font-body-md font-semibold text-body-md text-on-surface">
                      {outraParte.nome ?? `${outraParte.rotulo} não identificado`}
                      {n.numero ? ` · NFS-e ${n.numero}` : ''}
                    </p>
                    <p className="font-label-md text-label-md text-on-surface-variant">
                      {outraParte.rotulo} {formataDoc(outraParte.doc)} · emitida em {dataCurta(n.data_emissao)}
                      {n.competencia ? ` · competência ${dataCurta(`${n.competencia}T12:00:00`)}` : ''} · {n.papel === 'emitida' ? 'emitida' : n.papel === 'recebida' ? 'recebida' : 'outra'} pelo CNPJ{' '}
                      {formataDoc(n.cnpj_consulta)}
                    </p>
                  </div>
                  <div className="flex items-center gap-sm">
                    <span className="font-body-md font-semibold text-body-md text-on-surface">{n.valor_servico === null ? '—' : formatCurrency(Number(n.valor_servico))}</span>
                    <span
                      className={`rounded-full px-sm py-0.5 font-label-md text-label-md ${
                        n.situacao === 'autorizada' ? 'bg-tertiary/10 text-tertiary' : 'bg-error/10 text-error'
                      }`}
                    >
                      {n.situacao}
                    </span>
                    <button
                      type="button"
                      onClick={() => baixarXml(n)}
                      disabled={baixando === n.chave}
                      className="flex items-center gap-xs rounded-full border border-outline-variant px-md py-xs font-label-md text-label-md text-on-surface-variant hover:bg-surface-container-high disabled:opacity-50"
                    >
                      <span className="material-symbols-outlined text-[16px]">download</span>
                      {baixando === n.chave ? 'Baixando…' : 'XML'}
                    </button>
                  </div>
                </div>
              )
            })}
          </div>
        )}

        {totalPaginas > 1 && !carregando && (
          <div className="flex items-center justify-center gap-sm border-t border-outline-variant p-md">
            <button
              type="button"
              disabled={pagina === 0}
              onClick={() => {
                setPagina(pagina - 1)
                carregar(pagina - 1)
              }}
              className="rounded-full border border-outline-variant px-md py-xs font-label-md text-label-md disabled:opacity-40"
            >
              Anterior
            </button>
            <span className="font-label-md text-label-md text-on-surface-variant">
              Página {pagina + 1} de {totalPaginas}
            </span>
            <button
              type="button"
              disabled={pagina + 1 >= totalPaginas}
              onClick={() => {
                setPagina(pagina + 1)
                carregar(pagina + 1)
              }}
              className="rounded-full border border-outline-variant px-md py-xs font-label-md text-label-md disabled:opacity-40"
            >
              Próxima
            </button>
          </div>
        )}
      </div>
    </AppShell>
  )
}
