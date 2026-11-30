-- ============================================================
-- Devoluções de venda: tipo "Devolução de Venda" pelo CFOP e vínculo com a nossa nota de venda
-- Rode no SQL Editor depois da 0104.
-- ============================================================
-- 1) Tipo de operação "Devolução de Venda" (não conta no faturamento). Ao subir o XML, a nota de entrada que a
--    empresa emite na devolução (CFOP 1201, 1202, 1410, 1411, 2201, 2202, 2410, 2411) já vem com esse tipo.
--    As notas antigas desses CFOPs (por exemplo, lançadas como "Retorno de demo") são reclassificadas aqui.
-- 2) devolucoes_venda: cada devolução, vinculada à nossa nota de venda (invoice_id).
--      origem 'empresa' = nota de entrada emitida pela empresa (está em invoices: devolucao_invoice_id)
--      origem 'cliente' = nota de devolução emitida pelo cliente contra a empresa (XML anexado na tela Devoluções)
--    O vínculo é automático quando o XML referencia a nossa nota (refNFe); senão, escolhido na tela.
--    As devoluções emitidas pelo cliente também entram no Impostômetro e na linha de devoluções do IRPJ.
-- ============================================================

insert into tipos_operacao (nome) values ('Devolução de Venda') on conflict (nome) do nothing;

create table if not exists devolucoes_venda (
  id uuid primary key default gen_random_uuid(),
  chave text unique check (chave is null or chave ~ '^[0-9]{44}$'),
  origem text not null check (origem in ('empresa', 'cliente')),
  numero text,
  serie text,
  data_emissao timestamptz,
  cliente_doc text,
  cliente_nome text,
  valor numeric(14, 2),
  ipi numeric(14, 2),
  cfops text,
  referencias text[] not null default '{}',       -- chaves das notas referenciadas no XML (refNFe)
  invoice_id uuid references invoices(id) on delete set null,             -- a nossa nota de venda devolvida
  devolucao_invoice_id uuid unique references invoices(id) on delete cascade, -- origem 'empresa': a nota de entrada
  xml text,
  observacao text,
  vinculado_em timestamptz,
  vinculado_por uuid references profiles(id),
  created_by uuid references profiles(id),
  created_at timestamptz not null default now()
);

create index if not exists devolucoes_venda_data_idx on devolucoes_venda (data_emissao desc);
create index if not exists devolucoes_venda_invoice_idx on devolucoes_venda (invoice_id);

alter table devolucoes_venda enable row level security;

drop policy if exists "devolucoes_venda_select" on devolucoes_venda;
create policy "devolucoes_venda_select" on devolucoes_venda for select
  using (current_user_role()::text in ('diretor', 'contabilidade') or current_user_has_role('faturista') or current_user_has_role('financeiro'));
drop policy if exists "devolucoes_venda_insert" on devolucoes_venda;
create policy "devolucoes_venda_insert" on devolucoes_venda for insert
  with check (current_user_role()::text in ('diretor', 'contabilidade') or current_user_has_role('faturista') or current_user_has_role('financeiro'));
drop policy if exists "devolucoes_venda_update" on devolucoes_venda;
create policy "devolucoes_venda_update" on devolucoes_venda for update
  using (current_user_role()::text in ('diretor', 'contabilidade') or current_user_has_role('faturista') or current_user_has_role('financeiro'));
drop policy if exists "devolucoes_venda_delete" on devolucoes_venda;
create policy "devolucoes_venda_delete" on devolucoes_venda for delete
  using (origem = 'cliente' and (current_user_role()::text in ('diretor', 'contabilidade') or current_user_has_role('faturista') or current_user_has_role('financeiro')));

-- Reclassifica as notas antigas que são devolução de venda pelo CFOP: todas as linhas do XML (já lido pelo
-- Impostômetro) com CFOP de devolução de venda. Não mexe em nota excluída nem cancelada.
with devolucoes as (
  select i.id
  from invoices i
  join impostometro_itens it on it.origem = 'saida' and it.chave = coalesce(i.xml_chave_acesso, 'inv-' || i.id)
  where i.excluida = false
    and upper(i.tipo_operacao) <> 'CANCELADA'
  group by i.id
  having bool_and(it.cfop in ('1201', '1202', '1410', '1411', '2201', '2202', '2410', '2411'))
)
update invoices i
set tipo_operacao = 'Devolução de Venda', afeta_faturamento = false
from devolucoes d
where i.id = d.id
  and i.tipo_operacao <> 'Devolução de Venda';

-- Cria a devolução (origem 'empresa') de cada nota "Devolução de Venda" e vincula pela referência do XML.
insert into devolucoes_venda (chave, origem, numero, data_emissao, cliente_nome, valor, ipi, referencias, invoice_id, devolucao_invoice_id, vinculado_em)
select
  case when i.xml_chave_acesso ~ '^[0-9]{44}$' then i.xml_chave_acesso end,
  'empresa',
  i.numero_nf,
  i.data_emissao,
  i.cliente,
  i.valor,
  i.valor_ipi,
  coalesce(refs.lista, '{}'),
  venda.id,
  i.id,
  case when venda.id is not null then now() end
from invoices i
left join lateral (
  select array_agg(distinct m[1]) as lista
  from regexp_matches(coalesce(i.xml_raw, ''), '<refNFe>([0-9]{44})</refNFe>', 'g') as m
) refs on true
left join lateral (
  select v.id from invoices v
  where v.xml_chave_acesso = any (coalesce(refs.lista, '{}')) and v.excluida = false
  order by v.data_emissao desc
  limit 1
) venda on true
where i.tipo_operacao = 'Devolução de Venda'
  and i.excluida = false
on conflict do nothing;
