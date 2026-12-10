-- ============================================================
-- Orçamentos da Assistência Técnica (OS aprovadas) aguardando faturamento
-- Rode no SQL Editor depois da 0108.
-- ============================================================
-- A AT envia o orçamento aprovado pelo endpoint /api/assistencia-nota (tipo "orcamento").
-- Fica como "pendente" até ser faturado no sistema. Não entra no KPI de faturamento enquanto estiver pendente.
-- A gravação é feita pelo servidor (service role), então não há políticas de insert/update para usuários.
-- ============================================================

create table if not exists assistencia_orcamentos (
  id uuid primary key default gen_random_uuid(),
  id_externo text not null unique,
  numero_os text not null,
  status text not null default 'pendente' check (status in ('pendente', 'faturado', 'cancelado')),
  data_aprovacao date,
  tipo_servico text,
  cliente_nome text not null,
  cliente_documento text,
  cliente_telefone text,
  cliente_email text,
  equipamento_modelo text,
  equipamento_serie text,
  pecas jsonb not null default '[]'::jsonb,
  desconto_pecas_percentual numeric(5, 2) not null default 0,
  mao_de_obra_descricao text,
  mao_de_obra_valor numeric(14, 2) not null default 0,
  frete_metodo text,
  frete_valor numeric(14, 2) not null default 0,
  total numeric(14, 2) not null check (total >= 0),
  observacao text,
  payload jsonb,
  created_by uuid references profiles(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table assistencia_orcamentos enable row level security;

drop policy if exists "assistencia_orcamentos_select" on assistencia_orcamentos;
create policy "assistencia_orcamentos_select" on assistencia_orcamentos for select
  using (current_user_role()::text in ('diretor', 'financeiro'));
