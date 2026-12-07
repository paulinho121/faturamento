-- ============================================================
-- Refinamento comercial: produtos, acessórios e clientes que ainda não compraram os acessórios
-- Rode no SQL Editor depois da 0105.
-- ============================================================
-- 1) nfe_itens_do_xml(xml): lê os itens (<det>) de uma NF-e e devolve código, descrição e quantidade.
-- 2) invoice_itens: os itens de cada nota, preenchidos sozinhos quando a nota é gravada (trigger) e
--    preenchidos também para as notas que já existiam (backfill abaixo).
-- 3) produto_acessorios: o cadastro "produto -> acessórios" feito pelo diretor.
-- 4) produtos_catalogo() e produto_analise(codigo): listas para a tela Produtos (diretor).
--    A análise lista os clientes que compraram o produto e, para cada um, os acessórios que já tem e os que faltam.
--    Não conta notas excluídas, notas sem cliente vinculado, devoluções de venda nem transferências.
-- ============================================================

create or replace function nfe_itens_do_xml(p_xml text)
returns table (n_item integer, cod text, descricao text, quantidade numeric)
language sql
immutable
as $$
  select
    (d.m)[1]::integer,
    nullif(btrim((regexp_match((d.m)[2], '<(?:\w+:)?cProd>([^<]*)<'))[1]), ''),
    nullif(btrim(replace((regexp_match((d.m)[2], '<(?:\w+:)?xProd>([^<]*)<'))[1], '&amp;', '&')), ''),
    nullif(btrim((regexp_match((d.m)[2], '<(?:\w+:)?qCom>([^<]*)<'))[1]), '')::numeric
  from regexp_matches(
    coalesce(p_xml, ''),
    '<(?:\w+:)?det\s[^>]*nItem="(\d+)"[^>]*>(.*?)</(?:\w+:)?det>',
    'g'
  ) as d(m)
$$;

create table if not exists invoice_itens (
  invoice_id uuid not null references invoices(id) on delete cascade,
  n_item integer not null,
  cod_produto text not null,
  descricao text,
  quantidade numeric(14, 4),
  primary key (invoice_id, n_item)
);

create index if not exists invoice_itens_cod_idx on invoice_itens (cod_produto);

alter table invoice_itens enable row level security;

drop policy if exists "invoice_itens_select" on invoice_itens;
create policy "invoice_itens_select" on invoice_itens for select
  using (current_user_role()::text = 'diretor');

-- Mantém os itens sincronizados com o XML da nota (grava pelo trigger, com privilégio do dono da função).
create or replace function invoices_sincroniza_itens()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  delete from invoice_itens where invoice_id = new.id;
  insert into invoice_itens (invoice_id, n_item, cod_produto, descricao, quantidade)
  select new.id, n.n_item, n.cod, n.descricao, n.quantidade
  from nfe_itens_do_xml(new.xml_raw) n
  where n.cod is not null
  on conflict do nothing;
  return null;
end;
$$;

drop trigger if exists invoices_itens_sync on invoices;
create trigger invoices_itens_sync
  after insert or update of xml_raw on invoices
  for each row execute function invoices_sincroniza_itens();

-- Backfill: itens das notas que já estavam no sistema.
insert into invoice_itens (invoice_id, n_item, cod_produto, descricao, quantidade)
select i.id, n.n_item, n.cod, n.descricao, n.quantidade
from invoices i
cross join lateral nfe_itens_do_xml(i.xml_raw) n
where i.xml_raw is not null
  and n.cod is not null
on conflict do nothing;

create table if not exists produto_acessorios (
  produto_cod text not null,
  acessorio_cod text not null,
  criado_por uuid references profiles(id),
  criado_em timestamptz not null default now(),
  primary key (produto_cod, acessorio_cod),
  check (produto_cod <> acessorio_cod)
);

alter table produto_acessorios enable row level security;

drop policy if exists "produto_acessorios_select" on produto_acessorios;
create policy "produto_acessorios_select" on produto_acessorios for select
  using (current_user_role()::text = 'diretor');
drop policy if exists "produto_acessorios_insert" on produto_acessorios;
create policy "produto_acessorios_insert" on produto_acessorios for insert
  with check (current_user_role()::text = 'diretor');
drop policy if exists "produto_acessorios_delete" on produto_acessorios;
create policy "produto_acessorios_delete" on produto_acessorios for delete
  using (current_user_role()::text = 'diretor');

-- Catálogo de produtos vendidos (para escolher o produto e o acessório na tela).
create or replace function produtos_catalogo()
returns table (codigo text, nome text, clientes bigint, vendas bigint)
language plpgsql
security definer
set search_path = public
as $$
begin
  if current_user_role()::text <> 'diretor' then
    raise exception 'Sem permissão para o refinamento comercial' using errcode = '42501';
  end if;
  return query
    select ii.cod_produto, max(ii.descricao), count(distinct i.cliente_id), count(*)
    from invoice_itens ii
    join invoices i on i.id = ii.invoice_id
    where i.excluida = false
      and i.cliente_id is not null
      and upper(i.tipo_operacao) not like 'DEVOLU%'
      and upper(i.tipo_operacao) not like 'TRANSFER%'
    group by ii.cod_produto
    order by max(ii.descricao);
end;
$$;

-- Análise de um produto: clientes que compraram e, para cada um, os acessórios que tem e os que faltam.
create or replace function produto_analise(p_codigo text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_resultado jsonb;
begin
  if current_user_role()::text <> 'diretor' then
    raise exception 'Sem permissão para o refinamento comercial' using errcode = '42501';
  end if;

  with vendas as (
    select ii.cod_produto, ii.descricao, ii.quantidade, i.cliente_id, i.data_emissao
    from invoice_itens ii
    join invoices i on i.id = ii.invoice_id
    where i.excluida = false
      and i.cliente_id is not null
      and upper(i.tipo_operacao) not like 'DEVOLU%'
      and upper(i.tipo_operacao) not like 'TRANSFER%'
  ),
  acess as (
    select pa.acessorio_cod as cod,
           coalesce((select max(v.descricao) from vendas v where v.cod_produto = pa.acessorio_cod), pa.acessorio_cod) as descricao
    from produto_acessorios pa
    where pa.produto_cod = p_codigo
  ),
  comp as (
    select v.cliente_id,
           max(v.data_emissao) as ultima_compra,
           sum(v.quantidade) as quantidade
    from vendas v
    where v.cod_produto = p_codigo
    group by v.cliente_id
  )
  select jsonb_build_object(
    'produto', jsonb_build_object(
      'codigo', p_codigo,
      'nome', coalesce((select max(v.descricao) from vendas v where v.cod_produto = p_codigo), p_codigo)
    ),
    'acessorios', coalesce(
      (select jsonb_agg(jsonb_build_object('codigo', a.cod, 'nome', a.descricao) order by a.descricao) from acess a),
      '[]'::jsonb
    ),
    'compradores', coalesce((
      select jsonb_agg(l order by jsonb_array_length(l->'falta') desc, l->>'cliente')
      from (
        select jsonb_build_object(
          'cliente_id', c.id,
          'cliente', c.nome,
          'cidade', c.cidade,
          'estado', c.estado,
          'ultima_compra', comp.ultima_compra,
          'quantidade', comp.quantidade,
          'tem', coalesce((
            select jsonb_agg(jsonb_build_object('codigo', a.cod, 'nome', a.descricao) order by a.descricao)
            from acess a
            where exists (select 1 from vendas v where v.cliente_id = comp.cliente_id and v.cod_produto = a.cod)
          ), '[]'::jsonb),
          'falta', coalesce((
            select jsonb_agg(jsonb_build_object('codigo', a.cod, 'nome', a.descricao) order by a.descricao)
            from acess a
            where not exists (select 1 from vendas v where v.cliente_id = comp.cliente_id and v.cod_produto = a.cod)
          ), '[]'::jsonb)
        ) as l
        from comp
        join clientes c on c.id = comp.cliente_id
      ) q
    ), '[]'::jsonb)
  ) into v_resultado;

  return v_resultado;
end;
$$;
