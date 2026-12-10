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
}

export function OrcamentosPage() {
  const { profile } = useAuth()
  const { push } = useToast()
  const [orcamentos, setOrcamentos] = useState<OrcamentoPendente[]>([])
  const [loading, setLoading] = useState(true)

  const carregar = useCallback(async () => {
    setLoading(true)
    const { data, error } = await supabase
      .from('assistencia_orcamentos')
      .select('id, id_externo, numero_os, cliente_nome, equipamento_modelo, equipamento_serie, data_aprovacao, total, created_at')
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
