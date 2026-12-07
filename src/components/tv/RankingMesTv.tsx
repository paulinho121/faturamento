import { useMemo } from 'react'
import type { PainelVendedor } from '../../hooks/usePainelTv'
import { useFotosVendedores } from '../../hooks/useFotosVendedores'
import { formatCurrency } from '../../lib/format'

const MEDALHAS = ['🥇', '🥈', '🥉']
// Quantos vendedores cabem na faixa (4 colunas × 2 linhas, mesma altura da corrida).
const MAX_VENDEDORES = 8

function iniciais(nome: string): string {
  const partes = nome.trim().split(/\s+/)
  return ((partes[0]?.[0] ?? '') + (partes.length > 1 ? partes[partes.length - 1][0] : '')).toUpperCase()
}

// Ranking do mês: quem mais faturou no mês, do maior para o menor.
export function RankingMesTv({ vendedores }: { vendedores: PainelVendedor[] }) {
  const ranking = useMemo(
    () => [...vendedores].sort((a, b) => b.faturado_mes - a.faturado_mes || a.nome.localeCompare(b.nome)).slice(0, MAX_VENDEDORES),
    [vendedores]
  )
  const fotos = useFotosVendedores(ranking.map((v) => v.foto_path).filter((p): p is string => !!p))

  return (
    <section className="relative mb-3 shrink-0 rounded-xl border border-white/10 bg-white/[0.04] px-5 py-2">
      <div className="mb-1 flex items-center justify-between">
        <h2 className="text-[15px] font-semibold uppercase tracking-[0.18em] text-white/50">🏆 Ranking do mês</h2>
        <span className="text-sm text-white/40">faturado e pedidos no mês</span>
      </div>
      {ranking.length === 0 ? (
        <p className="py-3 text-center text-xl text-white/50">Nenhum vendedor ativo no momento.</p>
      ) : (
        <div className="grid grid-cols-4 gap-x-5 gap-y-1">
          {ranking.map((v, i) => {
            const url = v.foto_path ? fotos[v.foto_path] : undefined
            return (
            <div key={v.id} className="flex h-[56px] items-center gap-3">
              <span className="w-8 shrink-0 text-center text-xl">{MEDALHAS[i] ?? `${i + 1}º`}</span>
              {url ? (
                <img src={url} alt={v.nome} className="h-[44px] w-[44px] shrink-0 rounded-full border-2 border-white/85 object-cover shadow-md shadow-black/40" />
              ) : (
                <span className="flex h-[44px] w-[44px] shrink-0 items-center justify-center rounded-full border-2 border-white/85 bg-slate-600 text-sm font-bold shadow-md shadow-black/40">
                  {iniciais(v.nome)}
                </span>
              )}
              <span className="min-w-0 flex-1 truncate text-lg font-semibold">{v.nome}</span>
              <span className="shrink-0 text-lg font-bold tabular-nums text-[#a8e063]">{formatCurrency(v.faturado_mes)}</span>
              <span className="w-16 shrink-0 text-right text-base tabular-nums text-white/60">{v.pedidos_mes} ped.</span>
            </div>
            )
          })}
        </div>
      )}
    </section>
  )
}
