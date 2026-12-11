import { Skeleton } from '../ui/Skeleton'
import { EmptyState } from '../ui/EmptyState'
import { formatCurrency, formatDateTime } from '../../lib/format'

// Orçamento enviado pela Assistência Técnica (tabela assistencia_orcamentos).
export interface OrcamentoAt {
  id: string
  id_externo: string
  numero_os: string
  status: 'pendente' | 'devolvido' | 'faturado' | 'cancelado'
  etapa: 'enviado' | 'em_processo'
  cliente_nome: string
  equipamento_modelo: string | null
  equipamento_serie: string | null
  total: number
  arquivo_path: string | null
  arquivo_nome: string | null
  nf_numero: string | null
  xml_path: string | null
  devolvido_motivo: string | null
  created_at: string
  updated_at: string
}

const ROTULO_STATUS: Record<OrcamentoAt['status'], string> = {
  pendente: 'Aguardando faturamento',
  devolvido: 'Devolvido ao técnico',
  faturado: 'Faturado',
  cancelado: 'Cancelado',
}

const ESTILO_STATUS: Record<OrcamentoAt['status'], string> = {
  pendente: 'bg-amber-100 text-amber-800',
  devolvido: 'bg-rose-100 text-rose-800',
  faturado: 'bg-emerald-100 text-emerald-800',
  cancelado: 'bg-surface-container-high text-on-surface-variant',
}

export function OrcamentosAtLista({
  orcamentos,
  loading,
  busca,
  onAbrirPdf,
}: {
  orcamentos: OrcamentoAt[]
  loading: boolean
  busca: string
  onAbrirPdf: (path: string) => void
}) {
  if (loading) {
    return (
      <div className="space-y-sm p-lg">
        <Skeleton className="h-10 w-full" />
        <Skeleton className="h-10 w-full" />
      </div>
    )
  }

  const termo = busca.trim().toLowerCase()
  const exibidos = orcamentos.filter((o) =>
    [o.numero_os, o.cliente_nome, o.equipamento_modelo, o.equipamento_serie].some((c) => c?.toLowerCase().includes(termo))
  )

  if (exibidos.length === 0) {
    return (
      <div className="p-lg">
        <EmptyState icon="task_alt" title={busca ? 'Nenhum orçamento encontrado' : 'Nenhum orçamento da Assistência Técnica'} />
      </div>
    )
  }

  return (
    <div className="max-h-[70vh] divide-y divide-outline-variant overflow-y-auto">
      {exibidos.map((o) => (
        <div key={o.id} className="p-lg">
          <div className="flex flex-wrap items-center justify-between gap-sm">
            <div className="min-w-0">
              <p className="font-body-md text-body-md text-on-surface">
                <span className="font-label-md text-label-md text-on-surface-variant">{o.numero_os}</span> {o.cliente_nome}
              </p>
              <p className="font-label-md text-label-md font-medium text-on-surface-variant">
                Recebido em {formatDateTime(o.created_at)}
                {o.equipamento_modelo ? ` · ${[o.equipamento_modelo, o.equipamento_serie].filter(Boolean).join(' · ')}` : ''}
              </p>
            </div>
            <div className="flex flex-wrap items-center justify-end gap-sm">
              <span className="font-body-md text-body-md tabular-nums text-on-surface">{formatCurrency(Number(o.total))}</span>
              <span className={`rounded-full px-2.5 py-0.5 font-label-md text-label-md ${ESTILO_STATUS[o.status]}`}>
                {o.status === 'pendente' && o.etapa === 'em_processo' ? 'Em processo' : ROTULO_STATUS[o.status]}
                {o.status === 'faturado' && o.nf_numero ? ` · NF ${o.nf_numero}` : ''}
                {o.status === 'faturado' ? (o.xml_path ? ' · XML anexado' : ' · XML pendente') : ''}
              </span>
              {o.arquivo_path ? (
                <button
                  type="button"
                  onClick={() => onAbrirPdf(o.arquivo_path!)}
                  className="flex items-center gap-xs rounded-full border border-outline-variant px-md py-xs font-label-md text-label-md text-on-surface-variant transition-colors hover:bg-surface-container-high"
                >
                  <span className="material-symbols-outlined text-[16px]">download</span>
                  Abrir PDF
                </button>
              ) : (
                <span className="font-label-md text-label-md text-on-surface-variant">sem PDF</span>
              )}
            </div>
          </div>
        </div>
      ))}
    </div>
  )
}
