import type { FaturamentoObservacao } from '../../hooks/useDashboardData'
import { formatCurrency } from '../../lib/format'
import { Skeleton } from '../ui/Skeleton'

const ROTULO_TIPO: Record<FaturamentoObservacao['tipo'], string> = {
  nfse: 'NFS-e',
  contrato_locacao: 'Contrato de locação',
}

function formatarData(iso: string | null): string {
  if (!iso) return '—'
  const [ano, mes, dia] = iso.slice(0, 10).split('-')
  return `${dia}/${mes}/${ano}`
}

// Bloco separado do faturamento do mês: NFS-e e contratos de locação, que não vêm em XML.
// Não entra no KPI de faturamento; o total com observações é mostrado logo abaixo.
export function ObservacoesMesCard({
  observacoes,
  faturamentoNotas,
  loading,
}: {
  observacoes: FaturamentoObservacao[]
  faturamentoNotas: number
  loading?: boolean
}) {
  if (loading) {
    return <Skeleton className="h-40 w-full rounded-xl" />
  }
  if (observacoes.length === 0) return null

  const totalObservacoes = observacoes.reduce((acc, o) => acc + o.valor, 0)
  const totalMes = faturamentoNotas + totalObservacoes

  return (
    <section className="rounded-xl border border-outline-variant bg-surface-container-lowest p-lg shadow-level2">
      <header className="mb-md flex flex-wrap items-center justify-between gap-sm">
        <div>
          <h2 className="font-title-md text-title-md text-on-surface">Observações do mês</h2>
          <p className="font-label-md text-label-md text-on-surface-variant">
            NFS-e e contratos de locação, fora dos XMLs. Não entram no KPI de faturamento.
          </p>
        </div>
        <div className="text-right">
          <p className="font-label-md text-label-md text-on-surface-variant">Total com observações</p>
          <p className="font-title-md text-title-md tabular-nums text-on-surface">{formatCurrency(totalMes)}</p>
          <p className="font-label-md text-label-md text-on-surface-variant">
            notas {formatCurrency(faturamentoNotas)} + observações {formatCurrency(totalObservacoes)}
          </p>
        </div>
      </header>

      <div className="overflow-x-auto">
        <table className="w-full min-w-[560px] border-collapse text-left">
          <thead>
            <tr className="border-b border-outline-variant">
              <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">Tipo</th>
              <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">Número</th>
              <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">Cliente</th>
              <th className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">Data</th>
              <th className="py-xs pr-md text-right font-label-md text-label-md text-on-surface-variant">Valor</th>
            </tr>
          </thead>
          <tbody>
            {observacoes.map((o) => (
              <tr key={o.id} className="border-b border-outline-variant/50 align-top">
                <td className="py-xs pr-md font-label-md text-label-md text-on-surface">{ROTULO_TIPO[o.tipo]}</td>
                <td className="py-xs pr-md font-label-md text-label-md text-on-surface">{o.numero}</td>
                <td className="py-xs pr-md font-label-md text-label-md text-on-surface">
                  {o.cliente}
                  {o.observacao && <span className="block text-[11px] text-on-surface-variant">{o.observacao}</span>}
                </td>
                <td className="py-xs pr-md font-label-md text-label-md text-on-surface-variant">{formatarData(o.data_emissao)}</td>
                <td className="py-xs pr-md text-right font-label-md text-label-md tabular-nums text-on-surface">
                  {formatCurrency(o.valor)}
                </td>
              </tr>
            ))}
          </tbody>
          <tfoot>
            <tr>
              <td colSpan={4} className="pt-sm font-label-md text-label-md text-on-surface-variant">
                Subtotal das observações ({observacoes.length})
              </td>
              <td className="pt-sm text-right font-title-md text-title-md tabular-nums text-on-surface">
                {formatCurrency(totalObservacoes)}
              </td>
            </tr>
          </tfoot>
        </table>
      </div>
    </section>
  )
}
