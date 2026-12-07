import { useMemo } from 'react'
import type { PainelVendedor } from '../../hooks/usePainelTv'
import { useFotosVendedores } from '../../hooks/useFotosVendedores'
import { formatCurrency } from '../../lib/format'

// Quantos vendedores cabem na faixa (4 colunas × 2 linhas, mesma altura da corrida).
const MAX_VENDEDORES = 8

// Anel e selo por posição: ouro, prata e bronze no pódio; o resto fica neutro.
const ANEL_POSICAO = ['ring-amber-400', 'ring-slate-300', 'ring-orange-400']
const SELO_POSICAO = ['bg-amber-400 text-slate-900', 'bg-slate-300 text-slate-900', 'bg-orange-400 text-slate-900']

function iniciais(nome: string): string {
  const partes = nome.trim().split(/\s+/)
  return ((partes[0]?.[0] ?? '') + (partes.length > 1 ? partes[partes.length - 1][0] : '')).toUpperCase()
}

function Avatar({ nome, url, posicao }: { nome: string; url?: string; posicao: number }) {
  const anel = ANEL_POSICAO[posicao] ?? 'ring-white/20'
  const selo = SELO_POSICAO[posicao] ?? 'bg-slate-800 text-white/80 ring-1 ring-white/20'
  return (
    <div className="relative shrink-0">
      {url ? (
        <img src={url} alt={nome} className={`h-[52px] w-[52px] rounded-full object-cover ring-2 ${anel}`} />
      ) : (
        <span className={`flex h-[52px] w-[52px] items-center justify-center rounded-full bg-slate-600 text-base font-bold ring-2 ${anel}`}>
          {iniciais(nome)}
        </span>
      )}
      <span className={`absolute -bottom-1 -right-1 flex h-5 min-w-[20px] items-center justify-center rounded-full px-1 text-[11px] font-bold ${selo}`}>
        {posicao + 1}
      </span>
    </div>
  )
}

// Ranking do mês: quem mais faturou no mês, do maior para o menor.
export function RankingMesTv({ vendedores }: { vendedores: PainelVendedor[] }) {
  const ranking = useMemo(
    () => [...vendedores].sort((a, b) => b.faturado_mes - a.faturado_mes || a.nome.localeCompare(b.nome)).slice(0, MAX_VENDEDORES),
    [vendedores]
  )
  const fotos = useFotosVendedores(ranking.map((v) => v.foto_path).filter((p): p is string => !!p))
  const lider = ranking[0]?.faturado_mes ?? 0

  return (
    <section className="relative mb-3 shrink-0 rounded-xl border border-white/10 bg-white/[0.04] px-5 py-2">
      <div className="mb-1 flex items-center justify-between">
        <h2 className="text-[15px] font-semibold uppercase tracking-[0.18em] text-white/50">🏆 Ranking do mês</h2>
        <span className="text-sm text-white/40">faturado e pedidos no mês · barra = % do 1º lugar</span>
      </div>
      {ranking.length === 0 ? (
        <p className="py-3 text-center text-xl text-white/50">Nenhum vendedor ativo no momento.</p>
      ) : (
        <div className="grid grid-cols-4 gap-x-5 gap-y-1">
          {ranking.map((v, i) => {
            const url = v.foto_path ? fotos[v.foto_path] : undefined
            const pctDoLider = lider > 0 ? Math.min(v.faturado_mes / lider, 1) * 100 : 0
            return (
              <div key={v.id} className="flex h-[60px] items-center gap-3 rounded-lg bg-white/[0.03] px-2">
                <Avatar nome={v.nome} url={url} posicao={i} />
                <div className="min-w-0 flex-1">
                  <div className="flex items-baseline justify-between gap-2">
                    <span className="truncate text-base font-semibold">{v.nome}</span>
                    <span className="shrink-0 text-sm tabular-nums text-white/50">{v.pedidos_mes} ped.</span>
                  </div>
                  <div className="text-lg font-bold leading-tight tabular-nums text-[#a8e063]">{formatCurrency(v.faturado_mes)}</div>
                  <div className="mt-1 h-1 overflow-hidden rounded-full bg-white/10">
                    <div className="h-full rounded-full bg-[#a8e063]/70 transition-all duration-[1500ms] ease-out" style={{ width: `${pctDoLider}%` }} />
                  </div>
                </div>
              </div>
            )
          })}
        </div>
      )}
    </section>
  )
}
