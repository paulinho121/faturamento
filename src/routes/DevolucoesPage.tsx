import { useEffect, useRef, useState } from 'react'
import { AppShell } from '../components/layout/AppShell'
import { Skeleton } from '../components/ui/Skeleton'
import { EmptyState } from '../components/ui/EmptyState'
import { Modal } from '../components/ui/Modal'
import { useAuth } from '../auth/AuthContext'
import { supabase } from '../lib/supabaseClient'
import { useToast } from '../ui/ToastContext'
import { formatCurrency } from '../lib/format'
import { useLookups } from '../hooks/useLookups'
import { ehDevolucaoDoCliente, ehDevolucaoPropria, lerDevolucao } from '../lib/devolucao'
import { navPorPapel } from '../lib/navPorPapel'

interface VendaResumo {
  id: string
  numero_nf: string
  cliente: string | null
  valor: number
  data_emissao: string
  filiais?: { nome: string } | null
}

interface Devolucao {
  id: string
  chave: string | null
  origem: 'empresa' | 'cliente'
  numero: string | null
  serie: string | null
  data_emissao: string | null
  cliente_doc: string | null
  cliente_nome: string | null
  valor: number | null
  ipi: number | null
  cfops: string | null
  referencias: string[]
  invoice_id: string | null
  vinculado_em: string | null
  venda?: VendaResumo | null
}

const CAMPO =
  'rounded-xl border border-outline-variant bg-surface px-md py-xs font-body-md text-body-md text-on-surface focus:border-primary focus:outline-none'
const soDigitos = (v: string | null | undefined) => (v ?? '').replace(/\D/g, '')
const dataCurta = (iso: string | null) => (iso ? new Date(iso).toLocaleDateString('pt-BR') : '—')

function inicioDoMes(): string {
  const d = new Date(Date.now() - 3 * 3600 * 1000)
  return `${d.toISOString().slice(0, 7)}-01`
}

// Escolhe a nossa nota de venda a que a devolução se refere.
function VincularModal({ devolucao, onClose, onDone }: { devolucao: Devolucao; onClose: () => void; onDone: () => void }) {
  const { session } = useAuth()
  const { push } = useToast()
  const [busca, setBusca] = useState(devolucao.cliente_nome ?? '')
  const [resultados, setResultados] = useState<VendaResumo[]>([])
  const [buscando, setBuscando] = useState(false)
  const [salvando, setSalvando] = useState<string | null>(null)

  async function pesquisar() {
    const termo = busca.trim()
    if (!termo) return
    setBuscando(true)
    const digitos = soDigitos(termo)
    let q = supabase
      .from('invoices')
      .select('id, numero_nf, cliente, valor, data_emissao, filiais!filial_id(nome)')
      .eq('excluida', false)
      .neq('tipo_operacao', 'Devolução de Venda')
      .order('data_emissao', { ascending: false })
      .limit(25)
    q = digitos && digitos === termo ? q.eq('numero_nf', digitos.replace(/^0+/, '') || '0') : q.ilike('cliente', `%${termo.replace(/[%,()]/g, ' ')}%`)
    const { data, error } = await q
    setBuscando(false)
    if (error) {
      push('error', `Erro na busca: ${error.message}`)
      return
    }
    setResultados((data as unknown as VendaResumo[]) ?? [])
  }

  useEffect(() => {
    pesquisar()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  async function vincular(venda: VendaResumo) {
    setSalvando(venda.id)
    const { error } = await supabase
      .from('devolucoes_venda')
      .update({ invoice_id: venda.id, vinculado_em: new Date().toISOString(), vinculado_por: session?.user.id ?? null })
      .eq('id', devolucao.id)
    setSalvando(null)
    if (error) {
      push('error', `Erro ao vincular: ${error.message}`)
      return
    }
    push('success', `Devolução vinculada à NF ${venda.numero_nf}.`)
    onDone()
  }

  return (
    <Modal onClose={onClose} maxWidthClassName="max-w-2xl">
      <div className="space-y-md p-lg">
        <div>
          <h3 className="font-title-md text-title-md text-on-surface">Vincular à nossa nota de venda</h3>
          <p className="font-body-md text-body-md text-on-surface-variant">
            Devolução NF {devolucao.numero ?? '—'} · {devolucao.cliente_nome ?? 'cliente'} · {formatCurrency(Number(devolucao.valor ?? 0))}
          </p>
        </div>
        <div className="flex flex-wrap items-end gap-sm">
          <label className="block min-w-[240px] flex-1">
            <span className="mb-xs block font-label-md text-label-md text-on-surface-variant">Número da NF de venda ou nome do cliente</span>
            <input
              value={busca}
              onChange={(e) => setBusca(e.target.value)}
              onKeyDown={(e) => e.key === 'Enter' && pesquisar()}
              className={`${CAMPO} w-full`}
              autoFocus
            />
          </label>
          <button
            type="button"
            onClick={pesquisar}
            disabled={buscando}
            className="rounded-full bg-primary px-md py-xs font-label-md text-label-md text-on-primary hover:opacity-90 disabled:opacity-50"
          >
            {buscando ? 'Buscando…' : 'Buscar'}
          </button>
        </div>
        <div className="max-h-80 divide-y divide-outline-variant overflow-y-auto rounded-xl border border-outline-variant">
          {resultados.length === 0 ? (
            <p className="p-md font-body-md text-body-md text-on-surface-variant">{buscando ? 'Buscando…' : 'Nenhuma nota encontrada.'}</p>
          ) : (
            resultados.map((v) => (
              <div key={v.id} className="flex flex-wrap items-center justify-between gap-sm p-md">
                <div className="min-w-0">
                  <p className="font-body-md font-semibold text-body-md text-on-surface">
                    NF {v.numero_nf} · {v.cliente ?? '—'}
                  </p>
                  <p className="font-label-md text-label-md text-on-surface-variant">
                    {dataCurta(v.data_emissao)} · {v.filiais?.nome ?? '—'} · {formatCurrency(Number(v.valor))}
                  </p>
                </div>
                <button
                  type="button"
                  onClick={() => vincular(v)}
                  disabled={salvando !== null}
                  className="rounded-full border border-outline-variant px-md py-xs font-label-md text-label-md text-on-surface hover:bg-surface-container-high disabled:opacity-50"
                >
                  {salvando === v.id ? 'Vinculando…' : 'Vincular'}
                </button>
              </div>
            ))
          )}
        </div>
        <div className="flex justify-end">
          <button type="button" onClick={onClose} className="rounded-full px-md py-xs font-label-md text-label-md text-on-surface-variant hover:bg-surface-container-high">
            Fechar
          </button>
        </div>
      </div>
    </Modal>
  )
}

// Devoluções de venda: as notas de entrada emitidas pela empresa (CFOP 1202, 2202…) e as notas de devolução emitidas pelo
// cliente contra a empresa (XML anexado aqui), cada uma vinculada à nossa nota de venda.
export function DevolucoesPage() {
  const { profile, session } = useAuth()
  const { push } = useToast()
  const { filiais } = useLookups()
  const [de, setDe] = useState(inicioDoMes())
  const [ate, setAte] = useState('')
  const [situacao, setSituacao] = useState<'' | 'pendentes' | 'vinculadas'>('')
  const [itens, setItens] = useState<Devolucao[]>([])
  const [carregando, setCarregando] = useState(true)
  const [erro, setErro] = useState<string | null>(null)
  const [enviando, setEnviando] = useState(false)
  const [vinculando, setVinculando] = useState<Devolucao | null>(null)
  const [confirmandoRemocao, setConfirmandoRemocao] = useState<string | null>(null)
  const inputArquivos = useRef<HTMLInputElement>(null)

  async function carregar() {
    setCarregando(true)
    setErro(null)
    let q = supabase
      .from('devolucoes_venda')
      .select(
        'id, chave, origem, numero, serie, data_emissao, cliente_doc, cliente_nome, valor, ipi, cfops, referencias, invoice_id, vinculado_em, venda:invoices!invoice_id(id, numero_nf, cliente, valor, data_emissao, filiais!filial_id(nome))'
      )
      .order('data_emissao', { ascending: false, nullsFirst: false })
      .limit(500)
    if (de) q = q.gte('data_emissao', `${de}T00:00:00-03:00`)
    if (ate) q = q.lte('data_emissao', `${ate}T23:59:59-03:00`)
    if (situacao === 'pendentes') q = q.is('invoice_id', null)
    if (situacao === 'vinculadas') q = q.not('invoice_id', 'is', null)
    const { data, error } = await q
    if (error) setErro(/devolucoes_venda/.test(error.message) ? 'Rode a migration 0105 no Supabase para ativar as devoluções.' : error.message)
    else setItens((data as unknown as Devolucao[]) ?? [])
    setCarregando(false)
  }

  useEffect(() => {
    carregar()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [de, ate, situacao])

  // Anexa XMLs de notas de devolução emitidas por clientes; vincula sozinho quando o XML referencia a nossa nota.
  async function anexar(arquivos: FileList | null) {
    if (!arquivos || arquivos.length === 0 || !session) return
    setEnviando(true)
    const nossos = new Set(filiais.map((f) => soDigitos(f.cnpj)).filter((c) => c.length === 14))
    let gravadas = 0
    let vinculadas = 0
    const avisos: string[] = []
    for (const arquivo of Array.from(arquivos)) {
      try {
        const xml = await arquivo.text()
        const lida = lerDevolucao(xml)
        if (!lida.chave) throw new Error('sem chave de acesso')
        if (lida.emitenteDoc && nossos.has(lida.emitenteDoc)) {
          avisos.push(`${arquivo.name}: foi emitida pela própria empresa — lance pela tela de Operações (entra como Devolução de Venda).`)
          continue
        }
        if (lida.destinatarioDoc && nossos.size > 0 && !nossos.has(lida.destinatarioDoc)) {
          avisos.push(`${arquivo.name}: o destinatário não é um CNPJ da empresa.`)
          continue
        }
        if (!ehDevolucaoDoCliente(lida.cfops)) {
          avisos.push(
            `${arquivo.name}: CFOP ${lida.cfops.join(', ') || '—'} não é de devolução${ehDevolucaoPropria(lida.cfops) ? ' emitida pelo cliente' : ''}; anexada mesmo assim.`
          )
        }
        let vendaId: string | null = null
        if (lida.referencias.length > 0) {
          const { data: venda } = await supabase.from('invoices').select('id').in('xml_chave_acesso', lida.referencias).eq('excluida', false).limit(1)
          vendaId = (venda as { id: string }[] | null)?.[0]?.id ?? null
        }
        const { error } = await supabase.from('devolucoes_venda').insert({
          chave: lida.chave,
          origem: 'cliente',
          numero: lida.numero,
          serie: lida.serie,
          data_emissao: lida.dataEmissao,
          cliente_doc: lida.emitenteDoc,
          cliente_nome: lida.emitenteNome,
          valor: lida.valor,
          ipi: lida.ipi,
          cfops: lida.cfops.join(','),
          referencias: lida.referencias,
          invoice_id: vendaId,
          vinculado_em: vendaId ? new Date().toISOString() : null,
          xml,
          created_by: session.user.id,
        })
        if (error) {
          avisos.push(`${arquivo.name}: ${error.code === '23505' ? 'esta nota já foi anexada.' : error.message}`)
          continue
        }
        gravadas++
        if (vendaId) vinculadas++
      } catch (e) {
        avisos.push(`${arquivo.name}: ${e instanceof Error ? e.message : 'não foi possível ler'}`)
      }
    }
    setEnviando(false)
    if (inputArquivos.current) inputArquivos.current.value = ''
    if (gravadas > 0) push('success', `${gravadas} devolução(ões) anexada(s)${vinculadas ? `, ${vinculadas} vinculada(s) automaticamente` : ''}.`)
    for (const a of avisos.slice(0, 5)) push('error', a)
    carregar()
  }

  async function desvincular(d: Devolucao) {
    const { error } = await supabase.from('devolucoes_venda').update({ invoice_id: null, vinculado_em: null, vinculado_por: null }).eq('id', d.id)
    if (error) push('error', `Erro: ${error.message}`)
    else carregar()
  }

  async function remover(d: Devolucao) {
    setConfirmandoRemocao(null)
    const { error } = await supabase.from('devolucoes_venda').delete().eq('id', d.id)
    if (error) push('error', `Erro ao remover: ${error.message}`)
    else {
      push('success', 'Devolução removida.')
      carregar()
    }
  }

  async function baixarXml(d: Devolucao) {
    const { data, error } = await supabase.from('devolucoes_venda').select('xml').eq('id', d.id).maybeSingle()
    if (error || !data?.xml) {
      push('error', 'XML não disponível.')
      return
    }
    const url = URL.createObjectURL(new Blob([data.xml as string], { type: 'application/xml' }))
    const a = document.createElement('a')
    a.href = url
    a.download = `devolucao-${d.numero ?? d.chave ?? d.id}.xml`
    document.body.appendChild(a)
    a.click()
    document.body.removeChild(a)
    URL.revokeObjectURL(url)
  }

  const total = itens.reduce((acc, d) => acc + Number(d.valor ?? 0), 0)
  const pendentes = itens.filter((d) => !d.invoice_id).length

  return (
    <AppShell title="Devoluções" navItems={navPorPapel(profile)} onRefresh={carregar}>
      <div className="mb-lg overflow-hidden rounded-xl border border-outline-variant bg-surface-container-lowest shadow-level2">
        <div className="flex flex-wrap items-start justify-between gap-sm border-b border-outline-variant p-lg">
          <div className="max-w-2xl">
            <h3 className="font-title-md text-title-md text-on-surface">Devoluções de venda</h3>
            <p className="font-label-md text-label-md text-on-surface-variant">
              As notas de entrada que a empresa emite na devolução (CFOP 1202, 2202…) aparecem aqui sozinhas ao serem lançadas. As notas de
              devolução emitidas por clientes contra a empresa (CFOP 5202, 6202…) são anexadas aqui pelo XML. Cada devolução fica vinculada à
              nossa nota de venda — automaticamente quando o XML traz a referência — e entra na apuração de IRPJ/CSLL e no Impostômetro.
            </p>
          </div>
          <div>
            <input ref={inputArquivos} type="file" accept=".xml,text/xml,application/xml" multiple className="hidden" onChange={(e) => anexar(e.target.files)} />
            <button
              type="button"
              onClick={() => inputArquivos.current?.click()}
              disabled={enviando}
              className="flex items-center gap-xs rounded-full bg-primary px-lg py-sm font-label-md text-label-md text-on-primary hover:opacity-90 disabled:opacity-50"
            >
              <span className="material-symbols-outlined text-[18px]">upload_file</span>
              {enviando ? 'Anexando…' : 'Anexar XML de devolução do cliente'}
            </button>
          </div>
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
            <span className="mb-xs block font-label-md text-label-md text-on-surface-variant">Vínculo</span>
            <select value={situacao} onChange={(e) => setSituacao(e.target.value as '' | 'pendentes' | 'vinculadas')} className={CAMPO}>
              <option value="">Todas</option>
              <option value="pendentes">Sem nota de venda vinculada</option>
              <option value="vinculadas">Vinculadas</option>
            </select>
          </label>
        </div>

        {!carregando && !erro && (
          <div className="flex flex-wrap items-center justify-between gap-sm border-b border-outline-variant bg-surface-container-low px-lg py-sm">
            <p className="font-label-md text-label-md text-on-surface-variant">
              {itens.length} devolução(ões) · {pendentes} sem vínculo
            </p>
            <p className="font-body-md font-semibold text-body-md text-on-surface">Total: {formatCurrency(total)}</p>
          </div>
        )}

        {carregando ? (
          <div className="space-y-sm p-lg">
            <Skeleton className="h-12 w-full" />
            <Skeleton className="h-12 w-full" />
          </div>
        ) : erro ? (
          <p className="p-lg font-body-md text-body-md text-error">{erro}</p>
        ) : itens.length === 0 ? (
          <EmptyState icon="assignment_return" title="Nenhuma devolução no período" description="Lance a nota de entrada da devolução ou anexe o XML do cliente." />
        ) : (
          <div className="divide-y divide-outline-variant">
            {itens.map((d) => (
              <div key={d.id} className="flex flex-wrap items-center justify-between gap-sm p-lg">
                <div className="min-w-0 flex-1" style={{ minWidth: 260 }}>
                  <p className="font-body-md font-semibold text-body-md text-on-surface">
                    {d.cliente_nome ?? 'Cliente não identificado'} · NF {d.numero ?? '—'}
                    <span
                      className={`ml-xs rounded-full px-sm py-0.5 font-label-md text-[11px] ${d.origem === 'empresa' ? 'bg-primary/10 text-primary' : 'bg-indigo-100 text-indigo-800'}`}
                    >
                      {d.origem === 'empresa' ? 'emitida pela empresa' : 'emitida pelo cliente'}
                    </span>
                  </p>
                  <p className="font-label-md text-label-md text-on-surface-variant">
                    {dataCurta(d.data_emissao)}
                    {d.cfops ? ` · CFOP ${d.cfops.replace(/,/g, ', ')}` : ''}
                    {d.ipi ? ` · IPI ${formatCurrency(Number(d.ipi))}` : ''}
                  </p>
                  {d.venda ? (
                    <p className="mt-xs flex items-center gap-xs font-label-md text-label-md text-tertiary">
                      <span className="material-symbols-outlined text-[16px]">link</span>
                      Venda NF {d.venda.numero_nf} de {dataCurta(d.venda.data_emissao)} · {d.venda.filiais?.nome ?? '—'} · {formatCurrency(Number(d.venda.valor))}
                      {Number(d.valor ?? 0) < Number(d.venda.valor) - 0.005 ? ' · devolução parcial' : ' · devolução total'}
                    </p>
                  ) : (
                    <p className="mt-xs flex items-center gap-xs font-label-md text-label-md text-amber-800">
                      <span className="material-symbols-outlined text-[16px]">link_off</span>
                      Sem nota de venda vinculada
                    </p>
                  )}
                </div>
                <div className="flex flex-wrap items-center gap-xs">
                  <span className="mr-sm font-body-md font-semibold text-body-md text-on-surface">{formatCurrency(Number(d.valor ?? 0))}</span>
                  <button
                    type="button"
                    onClick={() => setVinculando(d)}
                    className="rounded-full border border-outline-variant px-md py-xs font-label-md text-label-md text-on-surface hover:bg-surface-container-high"
                  >
                    {d.invoice_id ? 'Trocar venda' : 'Vincular venda'}
                  </button>
                  {d.invoice_id && (
                    <button type="button" onClick={() => desvincular(d)} className="rounded-full px-md py-xs font-label-md text-label-md text-on-surface-variant hover:bg-surface-container-high">
                      Desvincular
                    </button>
                  )}
                  {d.origem === 'cliente' && (
                    <>
                      <button type="button" onClick={() => baixarXml(d)} className="rounded-full px-md py-xs font-label-md text-label-md text-on-surface-variant hover:bg-surface-container-high">
                        XML
                      </button>
                      {confirmandoRemocao === d.id ? (
                        <>
                          <button type="button" onClick={() => remover(d)} className="rounded-full bg-error px-md py-xs font-label-md text-label-md text-on-error hover:opacity-90">
                            Remover
                          </button>
                          <button type="button" onClick={() => setConfirmandoRemocao(null)} className="rounded-full px-md py-xs font-label-md text-label-md text-on-surface-variant hover:bg-surface-container-high">
                            Cancelar
                          </button>
                        </>
                      ) : (
                        <button type="button" onClick={() => setConfirmandoRemocao(d.id)} className="rounded-full px-md py-xs font-label-md text-label-md text-error hover:bg-error/5">
                          Remover
                        </button>
                      )}
                    </>
                  )}
                </div>
              </div>
            ))}
          </div>
        )}
      </div>

      {vinculando && (
        <VincularModal
          devolucao={vinculando}
          onClose={() => setVinculando(null)}
          onDone={() => {
            setVinculando(null)
            carregar()
          }}
        />
      )}
    </AppShell>
  )
}
