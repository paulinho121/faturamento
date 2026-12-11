import { useCallback, useEffect, useState } from 'react'
import { AppShell } from '../../components/layout/AppShell'
import { Skeleton } from '../../components/ui/Skeleton'
import { useAuth } from '../../auth/AuthContext'
import { supabase } from '../../lib/supabaseClient'
import { formatCurrency, formatDate, formatDateTime } from '../../lib/format'
import { useToast } from '../../ui/ToastContext'
import { faturistaNavItems } from './nav'

// Orçamentos de OS aprovadas, enviados pela Assistência Técnica e ainda não faturados.
interface OrcamentoPendente {
  id: string
  id_externo: string
  numero_os: string
  cliente_nome: string
  equipamento_modelo: string | null
  equipamento_serie: string | null
  data_aprovacao: string | null
  total: number
  created_at: string
  arquivo_path: string | null
  arquivo_nome: string | null
}

export function OrcamentosPage() {
  const { profile } = useAuth()
  const { push } = useToast()
  const [orcamentos, setOrcamentos] = useState<OrcamentoPendente[]>([])
  const [loading, setLoading] = useState(true)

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
      .select('id, id_externo, numero_os, cliente_nome, equipamento_modelo, equipamento_serie, data_aprovacao, total, created_at, arquivo_path, arquivo_nome')
      .eq('status', 'pendente')
      .order('created_at', { ascending: false })
    if (error) {
      push('error', `Erro ao carregar os orçamentos: ${error.message}`)
      setOrcamentos([])
    } else {
      setOrcamentos(
        (data ?? []).map((o) => ({ ...o, total: Number(o.total) }) as OrcamentoPendente)
      )
    }
    setLoading(false)
  }, [push])

  useEffect(() => {
    void carregar()
  }, [carregar])

  return (
    <AppShell
      title="Orçamentos AT"
      navItems={faturistaNavItems(profile, 0)}
      onRefresh={carregar}
    >
      <section className="rounded-xl border border-outline-variant bg-surface-container-lowest p-lg shadow-level2">
        <header className="mb-md">
          <h2 className="font-title-md text-title-md text-on-surface">Orçamentos pendentes de faturamento</h2>
          <p className="font-label-md text-label-md text-on-surface-variant">
            Enviados pela Assistência Técnica após a aprovação do cliente. Ainda não entram no faturamento.
          </p>
        </header>

        {loading ? (
          <Skeleton className="h-40 w-full rounded-xl" />
        ) : orcamentos.length === 0 ? (
          <p className="py-lg text-center font-body-md text-body-md text-on-surface-variant">
            Nenhum orçamento pendente.
          </p>
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full min-w-[720px] border-collapse text-left">
              <thead>
                <tr className="border-b border-outline-variant">
                  <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">OS</th>
                  <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">Cliente</th>
                  <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">Equipamento</th>
                  <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">Aprovado em</th>
                  <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">Recebido em</th>
                  <th className="py-xs pr-md text-right font-label-md text-label-md text-on-surface-variant">Total</th>
                  <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">PDF</th>
                </tr>
              </thead>
              <tbody>
                {orcamentos.map((o) => (
                  <tr key={o.id} className="border-b border-outline-variant/50">
                    <td className="py-xs pr-md font-body-md text-body-md text-on-surface">{o.numero_os}</td>
                    <td className="py-xs pr-md font-body-md text-body-md text-on-surface">{o.cliente_nome}</td>
                    <td className="py-xs pr-md font-body-md text-body-md text-on-surface-variant">
                      {[o.equipamento_modelo, o.equipamento_serie].filter(Boolean).join(' · ') || '—'}
                    </td>
                    <td className="py-xs pr-md font-body-md text-body-md text-on-surface-variant">
                      {o.data_aprovacao ? formatDate(o.data_aprovacao) : '—'}
                    </td>
                    <td className="py-xs pr-md font-body-md text-body-md text-on-surface-variant">
                      {formatDateTime(o.created_at)}
                    </td>
                    <td className="py-xs pr-md text-right font-body-md text-body-md tabular-nums text-on-surface">
                      {formatCurrency(o.total)}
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
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </AppShell>
  )
}
