import { useCallback, useEffect, useRef, useState } from 'react'
import { supabase } from '../lib/supabaseClient'

export interface PainelVendedor {
  id: string
  nome: string
  foto_path: string | null
  na_corrida: boolean // escolhido pra aparecer na corrida dos cavalinhos
  meta_pessoal: number | null // meta pessoal do mês, se o vendedor cadastrou
  faturado_hoje: number
  faturado_mes: number
  pedidos_hoje: number
  pedidos_mes: number
}

// Última NF lançada (função ultima_nf_tv): usada pelo teste da celebração na TV.
export interface UltimaNf {
  id: string
  numero_nf: string
  valor: number
}

// Orçamento da Assistência Técnica (função orcamentos_pendentes_tv): pendente (coluna "Recebido")
// ou faturado hoje (coluna "Faturados hoje", com o número da NF).
export interface OrcamentoPendenteTv {
  numero_os: string
  cliente_nome: string
  total: number
  created_at: string
  status: 'pendente' | 'faturado'
  nf_numero: string | null
  faturado_em: string | null
}

// Nota fiscal emitida hoje (função notas_faturadas_hoje_tv): aparece em "Faturados hoje".
export interface NotaFaturadaTv {
  id: string
  numero_nf: string
  tipo_operacao: string
  cliente: string
  vendedor: string
  valor: number
  afeta_faturamento: boolean
  created_at: string
}

export interface PainelPedido {
  numero: number
  cliente: string
  vendedor: string
  status: 'pendente' | 'devolvido' | 'faturado' | 'cancelado'
  etapa: string
  pre_venda: boolean
  motivo: string | null // motivo da devolução, quando devolvido
  criado_em: string
  desde: string // desde quando está nesta etapa/situação
  sanco?: boolean // pedido acompanhado direto no CD, sem passar pelo faturamento
  nf?: string | null // número da NF, quando faturado
  volumes?: number | null // volumes informados pela Sanco (SC) ou pela logística/faturista (SP/CE)
  origem?: 'SC' | 'SP' | 'CE' | null // de onde o pedido sai
  nf_servico?: boolean // NF de serviço (vai direto para SP, sem separação)
  serie_pendente?: boolean // SP: a logística ainda precisa informar número de série e volumetria
  serie_ok?: boolean // SP/CE: série e volumes já informados
  parcial?: boolean // pedido parcial (só parte dos itens é faturada agora)
  faturado_pendente?: boolean // parte já faturada, restante ainda por faturar
  nfs_parciais?: string | null // NFs das partes já faturadas, separadas por vírgula
  em_transferencia?: boolean // aguardando transferência entre filiais (marcado pelo faturista)
  transferencia_de?: 'SC' | 'SP' | 'CE' | null
  transferencia_para?: 'SC' | 'SP' | 'CE' | null
  transferencia_pedido_erp?: string | null // número do pedido no ERP
  transferencia_numero?: string | null // número da transferência
}

export interface PainelDados {
  hoje: string
  meta_mes: number
  faturado_hoje: number
  faturado_mes: number
  vendedores: PainelVendedor[]
  etapas: Record<string, number>
  devolvidos: number
  faturados_hoje: number
  pedidos: PainelPedido[] // em andamento + faturados hoje, do mais antigo pro mais novo
}

export interface PainelEvento {
  tipo: 'novo' | 'mudou'
  pedido: PainelPedido
  chave: number
}

const POLL_MS = 30_000
const DEBOUNCE_MS = 400
const EVENTO_MS = 9_000

// Dados do painel da TV: uma chamada só (painel_tv) + Realtime nos pedidos
// pra atualizar na hora em que um pedido chega ou muda de etapa, e um polling
// de reserva (as notas fiscais não passam pelo Realtime da conta da TV).
export function usePainelTv() {
  const [dados, setDados] = useState<PainelDados | null>(null)
  const [erro, setErro] = useState<string | null>(null)
  const [atualizadoEm, setAtualizadoEm] = useState<Date | null>(null)
  const [evento, setEvento] = useState<PainelEvento | null>(null)
  // numero do pedido -> o que aconteceu com ele há pouco (destaque na lista)
  const [destaques, setDestaques] = useState<Record<number, 'novo' | 'mudou'>>({})
  const [ultimaNf, setUltimaNf] = useState<UltimaNf | null>(null)
  const [orcamentos, setOrcamentos] = useState<OrcamentoPendenteTv[]>([])
  const [notasHoje, setNotasHoje] = useState<NotaFaturadaTv[]>([])

  const anterior = useRef<PainelDados | null>(null)
  const contador = useRef(0)
  const debounce = useRef<ReturnType<typeof setTimeout>>()

  const carregar = useCallback(async () => {
    const [resposta, respostaNf, respostaOrc, respostaNotas] = await Promise.all([
      supabase.rpc('painel_tv'),
      supabase.rpc('ultima_nf_tv'),
      supabase.rpc('orcamentos_pendentes_tv'),
      supabase.rpc('notas_faturadas_hoje_tv'),
    ])
    const { data, error } = resposta
    if (error) {
      setErro(error.message)
      return
    }
    if (!data) {
      setErro('Esta conta não tem acesso ao painel da TV.')
      return
    }
    const novo = data as PainelDados
    setErro(null)
    setAtualizadoEm(new Date())

    // Só compara depois da primeira carga — senão tudo seria "novo" ao abrir.
    const antes = anterior.current
    if (antes) {
      const porNumero = new Map(antes.pedidos.map((p) => [p.numero, p]))
      const novos: Record<number, 'novo' | 'mudou'> = {}
      let ultimo: PainelEvento | null = null
      for (const p of novo.pedidos) {
        const velho = porNumero.get(p.numero)
        if (!velho) {
          novos[p.numero] = 'novo'
          ultimo = { tipo: 'novo', pedido: p, chave: ++contador.current }
        } else if (velho.etapa !== p.etapa || velho.status !== p.status) {
          novos[p.numero] = 'mudou'
          if (!ultimo || ultimo.tipo !== 'novo') ultimo = { tipo: 'mudou', pedido: p, chave: ++contador.current }
        }
      }
      if (Object.keys(novos).length > 0) {
        setDestaques((d) => ({ ...d, ...novos }))
        setTimeout(() => {
          setDestaques((d) => {
            const resto = { ...d }
            for (const n of Object.keys(novos)) delete resto[Number(n)]
            return resto
          })
        }, EVENTO_MS)
      }
      if (ultimo) {
        const chave = ultimo.chave
        setEvento(ultimo)
        setTimeout(() => setEvento((e) => (e && e.chave === chave ? null : e)), EVENTO_MS)
      }
    }
    anterior.current = novo
    setDados(novo)
    // Última NF lançada (qualquer origem). Se a função ainda não existir no banco, fica null.
    setUltimaNf(respostaNf.error ? null : ((respostaNf.data as UltimaNf | null) ?? null))
    // Orçamentos pendentes de faturamento. Se a função ainda não existir no banco, fica vazio.
    setOrcamentos(respostaOrc.error ? [] : ((respostaOrc.data as OrcamentoPendenteTv[] | null) ?? []))
    // Notas emitidas hoje (XML). Se a função ainda não existir no banco, fica vazio.
    setNotasHoje(respostaNotas.error ? [] : ((respostaNotas.data as NotaFaturadaTv[] | null) ?? []))
  }, [])

  useEffect(() => {
    carregar()

    const agendar = () => {
      clearTimeout(debounce.current)
      debounce.current = setTimeout(carregar, DEBOUNCE_MS)
    }
    const canal = supabase
      .channel('painel-tv-pedidos')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'pedidos' }, agendar)
      .subscribe()
    const poll = setInterval(carregar, POLL_MS)

    return () => {
      clearTimeout(debounce.current)
      clearInterval(poll)
      supabase.removeChannel(canal)
    }
  }, [carregar])

  return { dados, erro, atualizadoEm, evento, destaques, ultimaNf, orcamentos, notasHoje }
}
