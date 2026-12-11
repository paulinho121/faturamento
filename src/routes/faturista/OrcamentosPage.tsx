import { Fragment, useCallback, useEffect, useState } from 'react'
import { AppShell } from '../../components/layout/AppShell'
import { Skeleton } from '../../components/ui/Skeleton'
import { useAuth } from '../../auth/AuthContext'
import { supabase } from '../../lib/supabaseClient'
import { formatCurrency, formatDate, formatDateTime } from '../../lib/format'
import { useToast } from '../../ui/ToastContext'
import { nomeArquivoSeguro } from '../../lib/storage'
import { faturistaNavItems } from './nav'

// Orçamentos de OS da Assistência Técnica: pendentes, devolvidos, e faturados ainda sem o XML da NF.
interface OrcamentoPendente {
  id: string
  id_externo: string
  numero_os: string
  status: 'pendente' | 'devolvido' | 'faturado'
  etapa: 'enviado' | 'em_processo'
  cliente_nome: string
  equipamento_modelo: string | null
  equipamento_serie: string | null
  data_aprovacao: string | null
  total: number
  created_at: string
  devolvido_motivo: string | null
  nf_numero: string | null
  xml_path: string | null
  arquivo_path: string | null
  arquivo_nome: string | null
}

// Lê o número da NF do XML (nNF) e confirma que é uma NF-e de saída.
function lerNumeroNfDoXml(texto: string): string | null {
  if (!/<(?:\w+:)?infNFe[\s>]/.test(texto)) return null
  const m = /<(?:\w+:)?nNF>\s*([^<]+?)\s*<\/(?:\w+:)?nNF>/.exec(texto)
  return m ? m[1] : null
}

// Ação aberta na linha: pede o motivo (devolver) ou o número da NF (faturar).
type AcaoAberta = { id: string; tipo: 'devolver' | 'faturar' } | null

export function OrcamentosPage() {
  const { profile } = useAuth()
  const { push } = useToast()
  const [orcamentos, setOrcamentos] = useState<OrcamentoPendente[]>([])
  const [loading, setLoading] = useState(true)
  const [acao, setAcao] = useState<AcaoAberta>(null)
  const [valor, setValor] = useState('')
  const [enviando, setEnviando] = useState(false)

  // PDF do orçamento (bucket "pedidos"): link temporário para o faturista emitir a NF.
  const abrirPdf = useCallback(
    async (path: string) => {
      const { data, error } = await supabase.storage.from('pedidos').createSignedUrl(path, 300)
      if (error || !data) {
        push('error', `Não foi possível abrir o PDF${error ? `: ${error.message}` : '.'}`)
        return
      }
      window.open(data.signedUrl, '_blank', 'noopener')
    },
    [push]
  )

  const carregar = useCallback(async () => {
    setLoading(true)
    const { data, error } = await supabase
      .from('assistencia_orcamentos')
      .select(
        'id, id_externo, numero_os, status, etapa, cliente_nome, equipamento_modelo, equipamento_serie, data_aprovacao, total, created_at, devolvido_motivo, nf_numero, xml_path, arquivo_path, arquivo_nome'
      )
      .or('status.in.(pendente,devolvido),and(status.eq.faturado,xml_path.is.null)')
      .order('created_at', { ascending: false })
    if (error) {
      push('error', `Erro ao carregar os orçamentos: ${error.message}`)
      setOrcamentos([])
    } else {
      setOrcamentos((data ?? []).map((o) => ({ ...o, total: Number(o.total) }) as OrcamentoPendente))
    }
    setLoading(false)
  }, [push])

  useEffect(() => {
    void carregar()
  }, [carregar])

  // Mesmas ações do pedido do CRM: iniciar o processo, devolver ao técnico e faturar (com o número da NF).
  async function executarAcao(id: string, tipo: 'iniciar' | 'devolver' | 'faturar', texto?: string) {
    setEnviando(true)
    const { error } = await supabase.rpc('orcamento_at_acao', { p_id: id, p_acao: tipo, p_valor: texto ?? null })
    setEnviando(false)
    if (error) {
      push('error', error.message)
      return
    }
    const mensagens = {
      iniciar: 'Processo iniciado.',
      devolver: 'Orçamento devolvido ao técnico para edição.',
      faturar: 'Orçamento marcado como faturado.',
    }
    push('success', mensagens[tipo])
    setAcao(null)
    setValor('')
    void carregar()
  }

  function confirmarAcao(o: OrcamentoPendente) {
    if (!acao || acao.id !== o.id) return
    void executarAcao(o.id, acao.tipo, valor.trim())
  }

  // Anexa o XML da NF emitida. Confere se o nNF do XML é o número informado no faturamento.
  async function anexarXml(o: OrcamentoPendente, arquivo: File) {
    setEnviando(true)
    try {
      const texto = await arquivo.text()
      const nNF = lerNumeroNfDoXml(texto)
      if (!nNF) {
        push('error', 'Este arquivo não é uma NF-e (XML).')
        return
      }
      if (o.nf_numero && nNF !== o.nf_numero) {
        push('error', `O XML é da NF ${nNF}, mas o orçamento está faturado com a NF ${o.nf_numero}.`)
        return
      }
      const caminho = `orcamentos-at/${nomeArquivoSeguro(o.id_externo)}/${Date.now()}-${nomeArquivoSeguro(arquivo.name)}`
      const { error: erroUpload } = await supabase.storage
        .from('pedidos')
        .upload(caminho, arquivo, { contentType: 'application/xml' })
      if (erroUpload) {
        push('error', `Erro ao enviar o XML: ${erroUpload.message}`)
        return
      }
      const { error } = await supabase.rpc('orcamento_at_anexar_xml', {
        p_id: o.id,
        p_path: caminho,
        p_nome: arquivo.name,
      })
      if (error) {
        await supabase.storage.from('pedidos').remove([caminho])
        push('error', error.message)
        return
      }
      push('success', 'XML anexado ao orçamento.')
      void carregar()
    } finally {
      setEnviando(false)
    }
  }

  return (
    <AppShell title="Orçamentos AT" navItems={faturistaNavItems(profile, 0)} onRefresh={carregar}>
      <section className="rounded-xl border border-outline-variant bg-surface-container-lowest p-lg shadow-level2">
        <header className="mb-md">
          <h2 className="font-title-md text-title-md text-on-surface">Orçamentos da Assistência Técnica</h2>
          <p className="font-label-md text-label-md text-on-surface-variant">
            Orçamentos aprovados pelo cliente, aguardando faturamento. Use as ações para iniciar, devolver ao técnico ou faturar com o número da NF.
          </p>
        </header>

        {loading ? (
          <Skeleton className="h-40 w-full rounded-xl" />
        ) : orcamentos.length === 0 ? (
          <p className="py-lg text-center font-body-md text-body-md text-on-surface-variant">Nenhum orçamento pendente.</p>
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full min-w-[960px] border-collapse text-left">
              <thead>
                <tr className="border-b border-outline-variant">
                  <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">OS</th>
                  <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">Cliente</th>
                  <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">Equipamento</th>
                  <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">Aprovado em</th>
                  <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">Recebido em</th>
                  <th className="py-xs pr-md text-right font-label-md text-label-md text-on-surface-variant">Total</th>
                  <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">Situação</th>
                  <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">PDF</th>
                  <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">Ações</th>
                </tr>
              </thead>
              <tbody>
                {orcamentos.map((o) => (
                  <Fragment key={o.id}>
                    <tr key={o.id} className="border-b border-outline-variant/50">
                      <td className="py-xs pr-md font-body-md text-body-md text-on-surface">{o.numero_os}</td>
                      <td className="py-xs pr-md font-body-md text-body-md text-on-surface">{o.cliente_nome}</td>
                      <td className="py-xs pr-md font-body-md text-body-md text-on-surface-variant">
                        {[o.equipamento_modelo, o.equipamento_serie].filter(Boolean).join(' · ') || '—'}
                      </td>
                      <td className="py-xs pr-md font-body-md text-body-md text-on-surface-variant">
                        {o.data_aprovacao ? formatDate(o.data_aprovacao) : '—'}
                      </td>
                      <td className="py-xs pr-md font-body-md text-body-md text-on-surface-variant">{formatDateTime(o.created_at)}</td>
                      <td className="py-xs pr-md text-right font-body-md text-body-md tabular-nums text-on-surface">
                        {formatCurrency(o.total)}
                      </td>
                      <td className="py-xs pr-md font-body-md text-body-md">
                        {o.status === 'faturado' ? (
                          <span className="rounded-full bg-emerald-100 px-2 py-0.5 text-emerald-800">Faturado · NF {o.nf_numero}</span>
                        ) : o.status === 'devolvido' ? (
                          <span className="rounded-full bg-rose-100 px-2 py-0.5 text-rose-800" title={o.devolvido_motivo ?? ''}>
                            Devolvido ao técnico
                          </span>
                        ) : o.etapa === 'em_processo' ? (
                          <span className="rounded-full bg-sky-100 px-2 py-0.5 text-sky-800">Em processo</span>
                        ) : (
                          <span className="rounded-full bg-amber-100 px-2 py-0.5 text-amber-800">Aguardando faturamento</span>
                        )}
                      </td>
                      <td className="py-xs pr-md font-body-md text-body-md">
                        {o.arquivo_path ? (
                          <button
                            type="button"
                            onClick={() => void abrirPdf(o.arquivo_path!)}
                            className="rounded-md border border-outline-variant px-sm py-xs text-on-surface hover:bg-surface-container"
                            title={o.arquivo_nome ?? 'Abrir PDF'}
                          >
                            Abrir PDF
                          </button>
                        ) : (
                          <span className="text-on-surface-variant" title="Enviado antes do PDF ser obrigatório">
                            sem PDF
                          </span>
                        )}
                      </td>
                      <td className="py-xs pr-md font-body-md text-body-md">
                        {o.status === 'faturado' && (
                          <label className="inline-flex cursor-pointer items-center rounded-md bg-primary px-sm py-xs text-on-primary hover:opacity-90">
                            Anexar XML da NF
                            <input
                              type="file"
                              accept=".xml,text/xml,application/xml"
                              className="hidden"
                              disabled={enviando}
                              onChange={(e) => {
                                const arquivo = e.target.files?.[0]
                                e.target.value = ''
                                if (arquivo) void anexarXml(o, arquivo)
                              }}
                            />
                          </label>
                        )}
                        {o.status === 'pendente' && (
                          <div className="flex flex-wrap gap-xs">
                            {o.etapa === 'enviado' && (
                              <button
                                type="button"
                                disabled={enviando}
                                onClick={() => void executarAcao(o.id, 'iniciar')}
                                className="rounded-md border border-outline-variant px-sm py-xs text-on-surface hover:bg-surface-container disabled:opacity-50"
                              >
                                Iniciar processo
                              </button>
                            )}
                            <button
                              type="button"
                              disabled={enviando}
                              onClick={() => {
                                setAcao({ id: o.id, tipo: 'devolver' })
                                setValor('')
                              }}
                              className="rounded-md border border-outline-variant px-sm py-xs text-on-surface hover:bg-surface-container disabled:opacity-50"
                            >
                              Devolver
                            </button>
                            <button
                              type="button"
                              disabled={enviando}
                              onClick={() => {
                                setAcao({ id: o.id, tipo: 'faturar' })
                                setValor('')
                              }}
                              className="rounded-md bg-primary px-sm py-xs text-on-primary hover:opacity-90 disabled:opacity-50"
                            >
                              Faturar
                            </button>
                          </div>
                        )}
                      </td>
                    </tr>
                    {acao && acao.id === o.id && (
                      <tr key={`${o.id}-acao`} className="border-b border-outline-variant/50 bg-surface-container">
                        <td colSpan={9} className="py-sm pr-md">
                          <div className="flex flex-wrap items-center gap-sm">
                            <label className="font-label-md text-label-md text-on-surface">
                              {acao.tipo === 'devolver' ? 'Motivo da devolução (o técnico vê):' : 'Número da NF emitida:'}
                            </label>
                            <input
                              type="text"
                              value={valor}
                              onChange={(e) => setValor(e.target.value)}
                              className="w-72 rounded-md border border-outline-variant bg-surface-container-lowest px-sm py-xs text-on-surface"
                              autoFocus
                            />
                            <button
                              type="button"
                              disabled={enviando || valor.trim() === ''}
                              onClick={() => confirmarAcao(o)}
                              className="rounded-md bg-primary px-sm py-xs text-on-primary hover:opacity-90 disabled:opacity-50"
                            >
                              {enviando ? 'Salvando…' : 'Confirmar'}
                            </button>
                            <button
                              type="button"
                              onClick={() => {
                                setAcao(null)
                                setValor('')
                              }}
                              className="rounded-md px-sm py-xs text-on-surface-variant hover:bg-surface-container-high"
                            >
                              Cancelar
                            </button>
                          </div>
                        </td>
                      </tr>
                    )}
                  </Fragment>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </AppShell>
  )
}
