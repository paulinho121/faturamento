import { useEffect, useMemo, useState } from 'react'
import { AppShell } from '../../components/layout/AppShell'
import { KpiCard } from '../../components/kpi/KpiCard'
import { useAuth } from '../../auth/AuthContext'
import { supabase } from '../../lib/supabaseClient'
import { useToast } from '../../ui/ToastContext'
import { diretorNavItems } from './nav'

// Refinamento comercial: escolhe um produto, cadastra os acessórios dele e vê
// quais clientes compraram o produto e ainda não levaram cada acessório.

interface ItemProduto {
  codigo: string
  nome: string
}

interface ProdutoCatalogo {
  codigo: string
  nome: string
  clientes: number
  vendas: number
}

interface Comprador {
  cliente_id: string
  cliente: string
  cidade: string | null
  estado: string | null
  ultima_compra: string
  quantidade: number
  tem: ItemProduto[]
  falta: ItemProduto[]
}

interface Analise {
  produto: ItemProduto
  acessorios: ItemProduto[]
  compradores: Comprador[]
}

function dataBr(iso: string): string {
  const [ano, mes, dia] = iso.split('-')
  return ano && mes && dia ? `${dia}/${mes}/${ano}` : iso
}

function normalizar(texto: string): string {
  return texto.normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase()
}

function baixarCsv(nomeArquivo: string, linhas: string[][]) {
  const escapar = (valor: string) => `"${valor.replace(/"/g, '""')}"`
  const conteudo = linhas.map((linha) => linha.map(escapar).join(';')).join('\r\n')
  const blob = new Blob(['﻿' + conteudo], { type: 'text/csv;charset=utf-8' })
  const url = URL.createObjectURL(blob)
  const a = document.createElement('a')
  a.href = url
  a.download = nomeArquivo
  a.click()
  URL.revokeObjectURL(url)
}

function Chips({ itens, tom }: { itens: ItemProduto[]; tom: 'ok' | 'falta' }) {
  if (itens.length === 0) {
    return <span className="font-label-md text-label-md text-on-surface-variant">—</span>
  }
  const cor = tom === 'ok' ? 'bg-tertiary-container text-on-tertiary-container' : 'bg-error-container text-on-error-container'
  return (
    <div className="flex flex-wrap gap-xs">
      {itens.map((item) => (
        <span key={item.codigo} className={`rounded-full px-sm py-[2px] font-label-md text-label-md ${cor}`} title={item.codigo}>
          {item.nome}
        </span>
      ))}
    </div>
  )
}

export function ProdutosPage() {
  const { profile } = useAuth()
  const { push } = useToast()
  const [catalogo, setCatalogo] = useState<ProdutoCatalogo[]>([])
  const [carregandoCatalogo, setCarregandoCatalogo] = useState(true)
  const [buscaProduto, setBuscaProduto] = useState('')
  const [codigoSelecionado, setCodigoSelecionado] = useState<string | null>(null)
  const [analise, setAnalise] = useState<Analise | null>(null)
  const [carregandoAnalise, setCarregandoAnalise] = useState(false)
  const [apenasFaltando, setApenasFaltando] = useState(true)
  const [buscaAcessorio, setBuscaAcessorio] = useState('')
  const [salvando, setSalvando] = useState(false)

  async function carregarCatalogo() {
    setCarregandoCatalogo(true)
    const { data, error } = await supabase.rpc('produtos_catalogo')
    setCarregandoCatalogo(false)
    if (error) {
      push('error', 'Não foi possível carregar os produtos: ' + error.message)
      return
    }
    setCatalogo((data ?? []) as ProdutoCatalogo[])
  }

  async function carregarAnalise(codigo: string) {
    setCarregandoAnalise(true)
    const { data, error } = await supabase.rpc('produto_analise', { p_codigo: codigo })
    setCarregandoAnalise(false)
    if (error) {
      push('error', 'Não foi possível carregar a análise: ' + error.message)
      return
    }
    setAnalise(data as Analise)
  }

  useEffect(() => {
    carregarCatalogo()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  useEffect(() => {
    if (!codigoSelecionado) {
      setAnalise(null)
      return
    }
    carregarAnalise(codigoSelecionado)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [codigoSelecionado])

  const produtosFiltrados = useMemo(() => {
    const termo = normalizar(buscaProduto.trim())
    const lista = termo
      ? catalogo.filter((p) => normalizar(p.nome).includes(termo) || normalizar(p.codigo).includes(termo))
      : catalogo
    return lista.slice(0, 200)
  }, [catalogo, buscaProduto])

  const acessoriosCadastrados = useMemo(() => new Set((analise?.acessorios ?? []).map((a) => a.codigo)), [analise])

  const candidatosAcessorio = useMemo(() => {
    if (!codigoSelecionado) return []
    const termo = normalizar(buscaAcessorio.trim())
    if (!termo) return []
    return catalogo
      .filter(
        (p) =>
          p.codigo !== codigoSelecionado &&
          !acessoriosCadastrados.has(p.codigo) &&
          (normalizar(p.nome).includes(termo) || normalizar(p.codigo).includes(termo))
      )
      .slice(0, 8)
  }, [catalogo, buscaAcessorio, codigoSelecionado, acessoriosCadastrados])

  async function adicionarAcessorio(acessorio: ProdutoCatalogo) {
    if (!codigoSelecionado) return
    setSalvando(true)
    const { error } = await supabase.from('produto_acessorios').insert({
      produto_cod: codigoSelecionado,
      acessorio_cod: acessorio.codigo,
      criado_por: profile?.id ?? null,
    })
    setSalvando(false)
    if (error) {
      push('error', 'Não foi possível adicionar o acessório: ' + error.message)
      return
    }
    setBuscaAcessorio('')
    push('success', `Acessório "${acessorio.nome}" adicionado`)
    carregarAnalise(codigoSelecionado)
  }

  async function removerAcessorio(acessorio: ItemProduto) {
    if (!codigoSelecionado) return
    setSalvando(true)
    const { error } = await supabase
      .from('produto_acessorios')
      .delete()
      .eq('produto_cod', codigoSelecionado)
      .eq('acessorio_cod', acessorio.codigo)
    setSalvando(false)
    if (error) {
      push('error', 'Não foi possível remover o acessório: ' + error.message)
      return
    }
    push('info', `Acessório "${acessorio.nome}" removido`)
    carregarAnalise(codigoSelecionado)
  }

  const compradoresExibidos = useMemo(() => {
    if (!analise) return []
    return apenasFaltando ? analise.compradores.filter((c) => c.falta.length > 0) : analise.compradores
  }, [analise, apenasFaltando])

  const totalCompradores = analise?.compradores.length ?? 0
  const comFaltando = analise?.compradores.filter((c) => c.falta.length > 0).length ?? 0
  const semFaltando = totalCompradores - comFaltando
  const temAcessorios = (analise?.acessorios.length ?? 0) > 0

  function exportarCsv() {
    if (!analise) return
    const linhas: string[][] = [
      ['Cliente', 'Cidade', 'UF', 'Última compra', 'Quantidade do produto', 'Acessórios que tem', 'Acessórios que faltam'],
      ...compradoresExibidos.map((c) => [
        c.cliente,
        c.cidade ?? '',
        c.estado ?? '',
        dataBr(c.ultima_compra),
        String(c.quantidade),
        c.tem.map((i) => i.nome).join(', '),
        c.falta.map((i) => i.nome).join(', '),
      ]),
    ]
    baixarCsv(`produto-${analise.produto.codigo}-clientes.csv`, linhas)
  }

  return (
    <AppShell title="Refinamento comercial" navItems={diretorNavItems(profile)}>
      <div className="grid grid-cols-1 gap-lg lg:grid-cols-[320px_1fr]">
        <aside className="rounded-xl border border-outline-variant bg-surface-container-lowest p-md shadow-level2">
          <h2 className="mb-sm font-title-md text-title-md text-on-surface">Produtos vendidos</h2>
          <input
            type="search"
            value={buscaProduto}
            onChange={(e) => setBuscaProduto(e.target.value)}
            placeholder="Buscar por nome ou código"
            className="mb-sm w-full rounded border border-outline-variant bg-surface-container-low px-md py-sm font-body-md text-body-md text-on-surface outline-none focus:border-primary"
          />
          {carregandoCatalogo ? (
            <p className="py-md text-center font-body-md text-body-md text-on-surface-variant">Carregando produtos…</p>
          ) : produtosFiltrados.length === 0 ? (
            <p className="py-md text-center font-body-md text-body-md text-on-surface-variant">Nenhum produto encontrado.</p>
          ) : (
            <ul className="max-h-[70vh] space-y-xs overflow-y-auto pr-xs">
              {produtosFiltrados.map((p) => (
                <li key={p.codigo}>
                  <button
                    type="button"
                    onClick={() => setCodigoSelecionado(p.codigo)}
                    className={`w-full rounded-lg px-sm py-xs text-left transition-colors ${
                      codigoSelecionado === p.codigo
                        ? 'bg-primary text-on-primary'
                        : 'text-on-surface hover:bg-surface-container-high'
                    }`}
                  >
                    <span className="block truncate font-label-md text-label-md">{p.nome}</span>
                    <span
                      className={`block font-label-md text-label-md ${
                        codigoSelecionado === p.codigo ? 'text-on-primary/80' : 'text-on-surface-variant'
                      }`}
                    >
                      {p.codigo} · {p.clientes} clientes
                    </span>
                  </button>
                </li>
              ))}
            </ul>
          )}
        </aside>

        <section className="min-w-0 space-y-lg">
          {!codigoSelecionado || !analise ? (
            <div className="rounded-xl border border-dashed border-outline-variant p-xl text-center font-body-md text-body-md text-on-surface-variant">
              {carregandoAnalise ? 'Carregando…' : 'Escolha um produto na lista para cadastrar os acessórios e ver quem ainda não comprou.'}
            </div>
          ) : (
            <>
              <div>
                <h2 className="font-headline-lg text-headline-lg text-on-surface">{analise.produto.nome}</h2>
                <p className="font-label-md text-label-md text-on-surface-variant">Código {analise.produto.codigo}</p>
              </div>

              <div className="rounded-xl border border-outline-variant bg-surface-container-lowest p-md shadow-level2">
                <h3 className="mb-xs font-title-md text-title-md text-on-surface">Acessórios deste produto</h3>
                <Chips itens={analise.acessorios} tom="ok" />
                {analise.acessorios.length > 0 && (
                  <ul className="mt-sm flex flex-wrap gap-xs">
                    {analise.acessorios.map((a) => (
                      <li key={a.codigo}>
                        <button
                          type="button"
                          disabled={salvando}
                          onClick={() => removerAcessorio(a)}
                          className="font-label-md text-label-md text-error hover:underline disabled:opacity-50"
                        >
                          remover {a.nome}
                        </button>
                      </li>
                    ))}
                  </ul>
                )}
                <div className="relative mt-md">
                  <input
                    type="search"
                    value={buscaAcessorio}
                    onChange={(e) => setBuscaAcessorio(e.target.value)}
                    placeholder="Adicionar acessório: busque pelo nome ou código"
                    disabled={salvando}
                    className="w-full rounded border border-outline-variant bg-surface-container-low px-md py-sm font-body-md text-body-md text-on-surface outline-none focus:border-primary disabled:opacity-50"
                  />
                  {candidatosAcessorio.length > 0 && (
                    <ul className="absolute z-10 mt-xs max-h-64 w-full overflow-y-auto rounded border border-outline-variant bg-surface-container-lowest shadow-level2">
                      {candidatosAcessorio.map((p) => (
                        <li key={p.codigo}>
                          <button
                            type="button"
                            onClick={() => adicionarAcessorio(p)}
                            className="block w-full px-md py-xs text-left hover:bg-surface-container-high"
                          >
                            <span className="block font-label-md text-label-md text-on-surface">{p.nome}</span>
                            <span className="block font-label-md text-label-md text-on-surface-variant">{p.codigo}</span>
                          </button>
                        </li>
                      ))}
                    </ul>
                  )}
                </div>
              </div>

              <div className="grid grid-cols-1 gap-md sm:grid-cols-3">
                <KpiCard label="Clientes que compraram" value={String(totalCompradores)} icon="groups" loading={carregandoAnalise} />
                <KpiCard
                  label="Ainda não têm algum acessório"
                  value={String(comFaltando)}
                  icon="priority_high"
                  trendTone="negative"
                  loading={carregandoAnalise}
                />
                <KpiCard label="Já têm todos os acessórios" value={String(semFaltando)} icon="done_all" trendTone="positive" loading={carregandoAnalise} />
              </div>

              <div className="rounded-xl border border-outline-variant bg-surface-container-lowest shadow-level2">
                <div className="flex flex-wrap items-center justify-between gap-sm border-b border-outline-variant p-md">
                  <label className="flex items-center gap-xs font-label-md text-label-md text-on-surface-variant">
                    <input type="checkbox" checked={apenasFaltando} onChange={(e) => setApenasFaltando(e.target.checked)} />
                    Mostrar só quem ainda não tem algum acessório
                  </label>
                  <button
                    type="button"
                    onClick={exportarCsv}
                    disabled={compradoresExibidos.length === 0}
                    className="rounded-full border border-outline-variant px-md py-xs font-label-md text-label-md text-on-surface transition-colors hover:bg-surface-container-high disabled:opacity-50"
                  >
                    Exportar CSV
                  </button>
                </div>

                {!temAcessorios ? (
                  <p className="p-lg text-center font-body-md text-body-md text-on-surface-variant">
                    Cadastre os acessórios deste produto acima para ver quem ainda não comprou cada um.
                  </p>
                ) : compradoresExibidos.length === 0 ? (
                  <p className="p-lg text-center font-body-md text-body-md text-on-surface-variant">
                    {totalCompradores === 0
                      ? 'Nenhum cliente comprou este produto ainda.'
                      : 'Todos os clientes que compraram este produto já têm os acessórios.'}
                  </p>
                ) : (
                  <div className="overflow-x-auto">
                    <table className="w-full text-left">
                      <thead className="border-b border-outline-variant font-label-md text-label-md text-on-surface-variant">
                        <tr>
                          <th className="px-md py-sm">Cliente</th>
                          <th className="px-md py-sm">Cidade / UF</th>
                          <th className="px-md py-sm">Última compra</th>
                          <th className="px-md py-sm">Já tem</th>
                          <th className="px-md py-sm">Ainda não tem</th>
                        </tr>
                      </thead>
                      <tbody>
                        {compradoresExibidos.map((c) => (
                          <tr key={c.cliente_id} className="border-b border-outline-variant/50 align-top last:border-0">
                            <td className="px-md py-sm font-body-md text-body-md text-on-surface">{c.cliente}</td>
                            <td className="whitespace-nowrap px-md py-sm font-body-md text-body-md text-on-surface-variant">
                              {[c.cidade, c.estado].filter(Boolean).join(' / ') || '—'}
                            </td>
                            <td className="whitespace-nowrap px-md py-sm font-body-md text-body-md text-on-surface-variant">
                              {dataBr(c.ultima_compra)}
                            </td>
                            <td className="px-md py-sm">
                              <Chips itens={c.tem} tom="ok" />
                            </td>
                            <td className="px-md py-sm">
                              <Chips itens={c.falta} tom="falta" />
                            </td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}
              </div>
              <p className="font-label-md text-label-md text-on-surface-variant">
                Considera todas as compras registradas no sistema (sem devoluções e transferências). Vendas sem cliente vinculado não aparecem.
              </p>
            </>
          )}
        </section>
      </div>
    </AppShell>
  )
}
