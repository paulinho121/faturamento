-- ============================================================
-- FATURAMENTO DASHBOARD — setup completo (schema + RLS + RPCs + seed)
-- ============================================================
-- Rode este arquivo INTEIRO, de uma vez, no SQL Editor de um
-- projeto Supabase NOVO ou recém-zerado (schema public vazio).
-- Se as tabelas já existirem, este script falha (não usa
-- "if not exists" nas tabelas) — rode só em banco limpo.
-- ============================================================

-- ------------------------------------------------------------
-- 0) Extensões e tipos
-- ------------------------------------------------------------
create extension if not exists "pgcrypto";

create type user_role as enum ('faturista', 'diretor', 'vendedor', 'logistica', 'cliente', 'financeiro', 'tv', 'contabilidade');
create type modalidade_pagamento as enum ('Simples', 'Misto');

-- ------------------------------------------------------------
-- 1) Perfis (vincula auth.users a um papel)
-- ------------------------------------------------------------
create table profiles (
  id uuid primary key references auth.users on delete cascade,
  full_name text,
  role user_role not null,
  -- papéis adicionais que esse perfil também pode acessar (ex.: um
  -- faturista com acesso extra ao módulo financeiro), além do seu `role`
  -- padrão (login/roleHome).
  modulos_extra user_role[] not null default '{}',
  -- Único (hoje) selo de permissão fora do sistema de papéis: quem pode
  -- orientar o faturista num pedido em dúvida (locação/venda, comodato,
  -- autorização do diretor) — ver pedido_orientacoes mais abaixo.
  pode_orientar_pedidos boolean not null default false,
  created_at timestamptz not null default now()
);

-- ------------------------------------------------------------
-- 2) Tabelas de apoio (lookups)
-- ------------------------------------------------------------
create table vendedores (
  id uuid primary key default gen_random_uuid(),
  nome text unique not null,
  ativo boolean not null default true,
  percentual_comissao numeric(5, 2) not null default 0,
  profile_id uuid unique references profiles(id), -- login do próprio vendedor, opcional
  foto_path text, -- foto no bucket vendedores-fotos (corrida dos cavalinhos na TV)
  na_corrida boolean not null default false, -- aparece na corrida dos cavalinhos da TV
  email_crm text -- e-mail no CRM (aviso de devolução); vazio = usa o e-mail do login
);

create table filiais (
  id uuid primary key default gen_random_uuid(),
  nome text unique not null, -- ex: 'Matriz', 'Filial SP', 'Filial SC'
  cnpj text unique, -- só dígitos; usado para auto-detectar a filial pelo emit/CNPJ do XML da NF-e
  ativo boolean not null default true
);

-- Tipo de Operação e Meio de Pagamento ficam como texto livre (não enum):
-- a planilha real tem dezenas de variações (Saída, Comodato, Armazém,
-- Transferência, Retorno Locação, Devolução de Compra, Garantia, Brinde...)
-- que mudam com frequência. Estas tabelas só guardam sugestões para o
-- formulário; a coluna em invoices aceita qualquer texto.
create table tipos_operacao (
  id serial primary key,
  nome text unique not null
);

create table meios_pagamento (
  id serial primary key,
  nome text unique not null
);

-- Clientes: cadastrados automaticamente a cada nota lançada, para permitir
-- busca/filtro por cliente no dashboard. cnpj_cpf identifica o cliente de
-- forma única quando presente na NF-e (permite reconhecer o mesmo cliente
-- em notas futuras mesmo que o nome venha escrito diferente).
create table clientes (
  id uuid primary key default gen_random_uuid(),
  nome text not null,
  cnpj_cpf text unique,
  estado char(2),
  cidade text,
  profile_id uuid unique references profiles(id), -- login do próprio cliente, opcional
  created_at timestamptz not null default now()
);
create index clientes_nome_idx on clientes (nome);

-- ------------------------------------------------------------
-- 3) Lançamentos de faturamento (equivalente à aba BASE_DASH da planilha)
-- ------------------------------------------------------------
create table invoices (
  id uuid primary key default gen_random_uuid(),
  filial_id uuid not null references filiais(id),
  filial_destino_id uuid references filiais(id), -- preenchido quando a nota é uma transferência p/ outra filial/matriz (destinatário == CNPJ de uma filial)
  cliente_id uuid references clientes(id),
  estado char(2) not null,
  numero_nf text not null,
  data_emissao date not null,
  tipo_operacao text not null,
  modalidade_pagamento modalidade_pagamento not null default 'Simples',
  meio_pagamento text not null,
  parcelas smallint not null default 1,
  cliente text not null,
  valor numeric(14, 2) not null default 0,
  vendedor_id uuid references vendedores(id), -- opcional: transferências entre filiais não têm vendedor
  valor_transferencia numeric(14, 2) not null default 0,
  valor_a_faturar numeric(14, 2) not null default 0,
  frete numeric(14, 2) not null default 0,
  valor_difal numeric(14, 2) not null default 0, -- ICMS de partilha p/ UF do destinatário (vICMSUFDest)
  valor_fcp numeric(14, 2) not null default 0, -- Fundo de Combate à Pobreza da UF de destino (vFCPUFDest)
  valor_icms numeric(14, 2) not null default 0,
  valor_ipi numeric(14, 2) not null default 0,
  afeta_faturamento boolean not null default true, -- false para notas que não são receita real (comodato, brinde, retorno de locação, etc)
  excluida boolean not null default false, -- soft-delete: faturista excluiu uma nota Cancelada; some da UI mas fica no banco
  transportadora text, -- só preenchido em transferências (ex: 'Jamef', 'Correios') — visto pelo papel logística
  xml_raw text,
  xml_chave_acesso text unique,
  created_by uuid not null references profiles(id),
  created_at timestamptz not null default now(),
  unique (numero_nf, filial_id)
);

create index invoices_data_emissao_idx on invoices (data_emissao);
create index invoices_vendedor_idx on invoices (vendedor_id);
create index invoices_filial_idx on invoices (filial_id);
create index invoices_filial_destino_idx on invoices (filial_destino_id);
create index invoices_cliente_idx on invoices (cliente_id);
create index invoices_created_at_idx on invoices (created_at desc);

-- Metas mensais por filial, usadas no KPI "Meta do Mês"
create table metas (
  id serial primary key,
  filial_id uuid references filiais(id),
  mes smallint not null check (mes between 1 and 12),
  ano smallint not null,
  valor_meta numeric(14, 2) not null,
  unique (filial_id, mes, ano)
);

-- Meta PESSOAL de cada vendedor (diferente de "metas", que é da empresa e
-- definida pelo diretor) — só o próprio vendedor lê/cria/edita a sua.
create table metas_pessoais (
  id serial primary key,
  vendedor_id uuid not null references vendedores(id) on delete cascade,
  mes smallint not null check (mes between 1 and 12),
  ano smallint not null,
  valor_meta numeric(14, 2) not null,
  created_at timestamptz not null default now(),
  unique (vendedor_id, mes, ano)
);

-- Parceria de comissão: um vendedor "combo" (ex: "JJ") cuja comissão é
-- dividida entre 2+ vendedores reais, cada um com seu próprio percentual.
-- Genérica — não é específica de nenhuma dupla, só a configuração muda.
create table comissao_parcerias (
  id serial primary key,
  vendedor_id uuid not null references vendedores(id) on delete cascade,
  beneficiario_id uuid not null references vendedores(id) on delete cascade,
  percentual numeric(5, 2) not null,
  created_at timestamptz not null default now(),
  unique (vendedor_id, beneficiario_id)
);

-- Boletos: 1 ou mais por nota (parcelas). Vêm de duas fontes — anexação
-- manual de PDF pelo financeiro, ou importação em massa de um XML de
-- títulos (sistema de contas a receber da empresa). invoice_id fica
-- opcional: um título importado que não bateu com nenhuma nota ainda
-- aparece pro financeiro conciliar manualmente depois. numero_titulo é o
-- identificador do sistema de origem — único, pra reimportar sem duplicar
-- (upsert). "Vencido" não é um status gravado — é calculado na tela
-- (pendente + vencimento no passado) pra não depender de um job.
create table boletos (
  id uuid primary key default gen_random_uuid(),
  invoice_id uuid references invoices(id) on delete set null,
  tipo text not null default 'boleto' check (tipo in ('boleto', 'comprovante')),
  numero_titulo text unique,
  numero_parcela smallint not null default 1,
  cliente_nome_importado text,
  carteira text,
  -- Nosso Número do banco — vem da lista de títulos em aberto (.txt) que o
  -- banco manda; usado pra casar o retorno CNAB 400 (.RET) automaticamente.
  nosso_numero text,
  valor numeric(14, 2) not null,
  valor_pago numeric(14, 2) not null default 0,
  juros numeric(14, 2) not null default 0,
  data_pagamento date,
  data_compensacao date, -- dia útil seguinte ao pagamento do .RET (quando cai na conta); vazio = vale data_pagamento
  vencimento date not null,
  status text not null default 'pendente' check (status in ('pendente', 'pago', 'parcial')),
  arquivo_path text, -- caminho no Storage (bucket "boletos") — opcional
  arquivo_nome text,
  excluido boolean not null default false,
  excluido_em timestamptz,
  excluido_por uuid references profiles(id),
  created_by uuid not null references profiles(id),
  created_at timestamptz not null default now()
);

create index boletos_nosso_numero_idx on boletos (nosso_numero) where nosso_numero is not null;

-- Pedidos: vendedor anexa o PDF do pedido assim que fecha a venda; aparece
-- pro faturista como fila de "pendentes" até ele lançar a NF-e de verdade e
-- marcar como faturado (sem casamento automático com a nota).
create table pedidos (
  id uuid primary key default gen_random_uuid(),
  vendedor_id uuid not null references vendedores(id),
  cliente text not null,
  valor_estimado numeric(14, 2),
  observacao text,
  arquivo_path text not null,
  arquivo_nome text not null,
  numero bigint generated always as identity,
  -- pendente -> (devolvido -> pendente)* -> faturado; cancelado só a partir de devolvido.
  status text not null default 'pendente' check (status in ('pendente', 'devolvido', 'faturado', 'cancelado')),
  -- SHA-256 do PDF: trava de duplicidade (único entre pedidos não cancelados).
  arquivo_hash text,
  revisao integer not null default 0,
  -- separação: SC pela Sanco; SP/CE pela própria MCI.
  origem text check (origem is null or origem in ('SC', 'SP', 'CE')),
  etapa text not null default 'enviado'
    check (etapa in ('enviado', 'em_processo', 'enviado_sanco', 'em_separacao', 'preparando_embarque', 'faturado')),
  devolvido_motivo text,
  devolvido_em timestamptz,
  devolvido_por uuid references profiles(id),
  faturado_em timestamptz,
  faturado_por uuid references profiles(id),
  -- Financeiro revisa o PDF e aprova antes do faturista faturar — só um
  -- selo informativo na fila do faturista, não bloqueia faturar.
  aprovado_financeiro boolean not null default false,
  aprovado_em timestamptz,
  aprovado_por uuid references profiles(id),
  -- Item sem estoque: sai da fila normal do faturista até alguém desmarcar.
  pre_venda boolean not null default false,
  -- id do pedido no CRM (api/crm-pedido): reenviar o mesmo não duplica.
  id_externo text,
  -- número do pedido no ERP/CD (origem SC), digitado pelo faturista ao iniciar o processo.
  numero_pedido_cd text,
  -- número da NF, informado pelo faturista ao marcar como faturado (aparece no Modo TV).
  numero_nf text check (numero_nf is null or numero_nf ~ '^[0-9]{1,12}$'),
  -- volumes informados pela Sanco (sincronização), mostrados no Modo TV.
  volumes integer check (volumes is null or volumes > 0),
  created_by uuid not null references profiles(id),
  created_at timestamptz not null default now()
);

create index pedidos_status_idx on pedidos (status);
create index pedidos_vendedor_idx on pedidos (vendedor_id);
create unique index pedidos_numero_uniq on pedidos (numero);
create unique index pedidos_arquivo_hash_uniq on pedidos (arquivo_hash)
  where arquivo_hash is not null and status <> 'cancelado';
create unique index pedidos_id_externo_uniq on pedidos (id_externo)
  where id_externo is not null and status <> 'cancelado';
create unique index pedidos_numero_pedido_cd_uniq on pedidos (numero_pedido_cd)
  where numero_pedido_cd is not null and status <> 'cancelado';
alter table pedidos add constraint pedidos_devolucao_motivo_check
  check (status <> 'devolvido' or length(trim(coalesce(devolvido_motivo, ''))) > 0);

-- Garante no máximo uma meta "global" (todas as filiais, filial_id NULL) por
-- mês/ano — o unique acima não cobre isso porque NULLs são distintos.
create unique index metas_global_unico on metas (mes, ano) where filial_id is null;

-- ============================================================
-- 4) Row Level Security
-- ============================================================
alter table profiles enable row level security;
alter table vendedores enable row level security;
alter table filiais enable row level security;
alter table tipos_operacao enable row level security;
alter table meios_pagamento enable row level security;
alter table invoices enable row level security;
alter table metas enable row level security;
alter table metas_pessoais enable row level security;
alter table comissao_parcerias enable row level security;
alter table boletos enable row level security;
alter table clientes enable row level security;
alter table pedidos enable row level security;

create function current_user_role() returns user_role
language sql stable security definer
set search_path = public
as $$
  select role from profiles where id = auth.uid()
$$;

-- Como current_user_role(), mas também retorna true se o papel pedido está
-- em modulos_extra — usado nas policies de módulos que um perfil pode
-- acessar além do seu papel principal (ex.: faturista com Financeiro extra).
create function current_user_has_role(r user_role) returns boolean
language sql stable security definer
set search_path = public
as $$
  select exists (
    select 1 from profiles
    where id = auth.uid()
    and (role = r or r = any(modulos_extra))
  )
$$;

-- profiles: cada um lê o próprio perfil; diretor lê todos (para listas/admin)
create policy "profile_self" on profiles for select
  using (id = auth.uid());
create policy "profile_diretor_all" on profiles for select
  using (current_user_role() = 'diretor');

-- lookups: leitura para qualquer usuário autenticado
create policy "vendedores_read" on vendedores for select
  using (auth.role() = 'authenticated');
create policy "diretor_update_vendedores" on vendedores for update
  using (current_user_role() = 'diretor')
  with check (current_user_role() = 'diretor');
create policy "filiais_read" on filiais for select
  using (auth.role() = 'authenticated');
create policy "tipos_operacao_read" on tipos_operacao for select
  using (auth.role() = 'authenticated');

-- clientes: qualquer usuário autenticado pesquisa/filtra; só faturista
-- cadastra/atualiza (acontece automaticamente a cada nota lançada).
create policy "clientes_read" on clientes for select
  using (auth.role() = 'authenticated' and current_user_role() <> 'cliente');
create policy "cliente_select_own_cadastro" on clientes for select
  using (current_user_role() = 'cliente' and profile_id = auth.uid());
create policy "faturista_insert_clientes" on clientes for insert
  with check (current_user_role() = 'faturista');
create policy "faturista_update_clientes" on clientes for update
  using (current_user_role() = 'faturista')
  with check (current_user_role() = 'faturista');
create policy "meios_pagamento_read" on meios_pagamento for select
  using (auth.role() = 'authenticated');
create policy "metas_read" on metas for select
  using (auth.role() = 'authenticated');

-- metas_pessoais: só o próprio vendedor lê/cria/edita a sua; diretor só lê.
create policy "vendedor_select_own_meta_pessoal" on metas_pessoais for select
  using (
    current_user_role() = 'vendedor'
    and vendedor_id in (select id from vendedores where profile_id = auth.uid())
  );
create policy "vendedor_insert_own_meta_pessoal" on metas_pessoais for insert
  with check (
    current_user_role() = 'vendedor'
    and vendedor_id in (select id from vendedores where profile_id = auth.uid())
  );
create policy "vendedor_update_own_meta_pessoal" on metas_pessoais for update
  using (
    current_user_role() = 'vendedor'
    and vendedor_id in (select id from vendedores where profile_id = auth.uid())
  )
  with check (
    current_user_role() = 'vendedor'
    and vendedor_id in (select id from vendedores where profile_id = auth.uid())
  );
create policy "diretor_select_metas_pessoais" on metas_pessoais for select
  using (current_user_role() = 'diretor');

-- comissao_parcerias: só o diretor configura/lê (cada vendedor já vê sua
-- fatia através do dashboard_comissoes, não precisa ler esta tabela direto).
create policy "diretor_all_comissao_parcerias" on comissao_parcerias for all
  using (current_user_role() = 'diretor')
  with check (current_user_role() = 'diretor');

-- metas: só o diretor cadastra/edita/remove (pela UI do dashboard).
create policy "diretor_insert_metas" on metas for insert
  with check (current_user_role() = 'diretor');
create policy "diretor_update_metas" on metas for update
  using (current_user_role() = 'diretor')
  with check (current_user_role() = 'diretor');
create policy "diretor_delete_metas" on metas for delete
  using (current_user_role() = 'diretor');

-- invoices: faturista insere e vê só o que criou; diretor vê tudo.
-- Ambos podem corrigir lançamentos existentes (faturista só os próprios,
-- diretor qualquer um) — ex: trocar vendedor, tipo de operação, etc.
create policy "faturista_insert" on invoices for insert
  with check (current_user_role() = 'faturista' and created_by = auth.uid());
create policy "faturista_select_own" on invoices for select
  using (current_user_role() = 'faturista' and created_by = auth.uid());
create policy "diretor_select_all" on invoices for select
  using (current_user_role() = 'diretor');
create policy "vendedor_select_own" on invoices for select
  using (
    current_user_role() = 'vendedor'
    and vendedor_id in (select id from vendedores where profile_id = auth.uid())
  );
create policy "logistica_select_transferencias" on invoices for select
  using (
    current_user_role() = 'logistica'
    and (upper(tipo_operacao) = 'TRANSFERÊNCIA' or upper(tipo_operacao) = 'TRANSFERENCIA')
  );
create policy "cliente_select_own" on invoices for select
  using (
    current_user_role() = 'cliente'
    and cliente_id in (select id from clientes where profile_id = auth.uid())
  );
create policy "financeiro_select_invoices" on invoices for select
  using (current_user_has_role('financeiro'));
create policy "faturista_update_own" on invoices for update
  using (current_user_role() = 'faturista' and created_by = auth.uid())
  with check (current_user_role() = 'faturista' and created_by = auth.uid());
-- Conta faturista que também tem o módulo financeiro (ex.: administrativo)
-- gerencia as notas de qualquer faturista, não só as próprias.
create policy "faturista_financeiro_update_all" on invoices for update
  using (current_user_has_role('faturista') and current_user_has_role('financeiro'))
  with check (current_user_has_role('faturista') and current_user_has_role('financeiro'));
create policy "diretor_update_all" on invoices for update
  using (current_user_role() = 'diretor')
  with check (current_user_role() = 'diretor');
-- Qualquer conta com o módulo financeiro (role principal ou extra) corrige
-- a forma de pagamento quando o cliente muda de Boleto pra PIX/Cartão —
-- RLS não restringe a uma coluna só, mas a única tela que usa isso só
-- manda meio_pagamento.
create policy "financeiro_update_meio_pagamento" on invoices for update
  using (current_user_has_role('financeiro'))
  with check (current_user_has_role('financeiro'));

-- boletos: financeiro gerencia todos; diretor só lê; cliente só lê os das
-- próprias notas.
create policy "financeiro_all_boletos" on boletos for all
  using (current_user_has_role('financeiro'))
  with check (current_user_has_role('financeiro'));
create policy "diretor_select_boletos" on boletos for select
  using (current_user_role() = 'diretor');
create policy "cliente_select_own_boletos" on boletos for select
  using (
    current_user_role() = 'cliente'
    and exists (
      select 1 from invoices i
      join clientes c on c.id = i.cliente_id
      where i.id = boletos.invoice_id and c.profile_id = auth.uid()
    )
  );

-- Cadastro Manual de Título: notas EXTRAS vinculadas a um título (ex: NF de
-- compra + NFS de serviço da assistência técnica num boleto só, parcelado) —
-- a nota "principal" continua em boletos.invoice_id.
create table boleto_notas_adicionais (
  boleto_id uuid not null references boletos(id) on delete cascade,
  invoice_id uuid not null references invoices(id) on delete cascade,
  primary key (boleto_id, invoice_id)
);
create index boleto_notas_adicionais_invoice_idx on boleto_notas_adicionais (invoice_id);
alter table boleto_notas_adicionais enable row level security;
create policy "financeiro_all_boleto_notas_adicionais" on boleto_notas_adicionais for all
  using (current_user_has_role('financeiro'))
  with check (current_user_has_role('financeiro'));
create policy "diretor_select_boleto_notas_adicionais" on boleto_notas_adicionais for select
  using (current_user_role() = 'diretor');

-- Storage: bucket privado "boletos", arquivos guardados como
-- "{invoice_id}/{arquivo}". RLS no bucket espelha a mesma regra da tabela.
insert into storage.buckets (id, name, public)
values ('boletos', 'boletos', false)
on conflict (id) do nothing;

create policy "financeiro_all_boletos_storage" on storage.objects for all
  using (bucket_id = 'boletos' and current_user_has_role('financeiro'))
  with check (bucket_id = 'boletos' and current_user_has_role('financeiro'));
create policy "diretor_select_boletos_storage" on storage.objects for select
  using (bucket_id = 'boletos' and current_user_role() = 'diretor');
create policy "cliente_select_own_boletos_storage" on storage.objects for select
  using (
    bucket_id = 'boletos'
    and current_user_role() = 'cliente'
    and exists (
      select 1 from invoices i
      join clientes c on c.id = i.cliente_id
      where i.id::text = (storage.foldername(name))[1] and c.profile_id = auth.uid()
    )
  );

-- ------------------------------------------------------------
-- Pedidos: vendedor manda o PDF do pedido, só vê/mexe nos próprios;
-- faturista gerencia todos (fila de faturamento); diretor só lê.
-- ------------------------------------------------------------
-- Pedido do vendedor logado: criado por ele, ou de um vendedor ligado ao login dele
-- (pedidos vindos do CRM são criados por uma conta de serviço).
create or replace function pedido_do_usuario(p_vendedor_id uuid, p_created_by uuid)
returns boolean
language sql stable security definer
set search_path = public
as $$
  select p_created_by = auth.uid()
    or exists (select 1 from vendedores v where v.id = p_vendedor_id and v.profile_id = auth.uid());
$$;

create policy "vendedor_insert_own_pedidos" on pedidos for insert
  with check (current_user_has_role('vendedor') and created_by = auth.uid());
create policy "vendedor_select_own_pedidos" on pedidos for select
  using (current_user_has_role('vendedor') and pedido_do_usuario(vendedor_id, created_by));
create policy "faturista_all_pedidos" on pedidos for all
  using (current_user_role() = 'faturista')
  with check (current_user_role() = 'faturista');
create policy "diretor_select_pedidos" on pedidos for select
  using (current_user_role() = 'diretor');
-- Financeiro revisa (baixa o PDF) e aprova o pedido — só um selo
-- informativo pro faturista, não trava o fluxo de faturar.
create policy "financeiro_select_pedidos" on pedidos for select
  using (current_user_has_role('financeiro'));
create policy "financeiro_update_pedidos_aprovacao" on pedidos for update
  using (current_user_has_role('financeiro'))
  with check (current_user_has_role('financeiro'));

-- Vendedor só mexe num pedido que foi devolvido pra ele (reenviar/cancelar).
drop policy if exists "vendedor_update_own_pedidos_devolvidos" on pedidos;
create policy "vendedor_update_own_pedidos_devolvidos" on pedidos for update
  using (current_user_has_role('vendedor') and pedido_do_usuario(vendedor_id, created_by) and status = 'devolvido')
  with check (current_user_has_role('vendedor') and pedido_do_usuario(vendedor_id, created_by));

-- ------------------------------------------------------------
-- Máquina de estados (BEFORE UPDATE): a regra vale no banco, não só na tela.
-- ------------------------------------------------------------
create or replace function pedidos_guard() returns trigger
language plpgsql security definer
set search_path = public
as $$
declare
  faturista boolean := current_user_has_role('faturista');
  -- Sincronização com o CD (escala_avancar_etapa): só o backend, sem usuário logado.
  sync_cd boolean := coalesce(current_setting('app.escala_sync', true), '') = 'on' and auth.uid() is null;
  escritorio boolean := current_user_has_role('faturista') or current_user_has_role('financeiro') or sync_cd;
begin
  if old.status in ('faturado', 'cancelado') then
    raise exception 'Pedido % já está % e não pode mais ser alterado.', old.numero, old.status;
  end if;

  if new.vendedor_id <> old.vendedor_id or new.created_by <> old.created_by
     or new.created_at <> old.created_at or new.numero <> old.numero then
    raise exception 'Campos de origem do pedido não podem ser alterados.';
  end if;

  if not escritorio then
    -- vendedor: só reenvia (devolvido -> pendente) ou cancela (devolvido -> cancelado)
    if old.status <> 'devolvido' or new.status not in ('pendente', 'cancelado') then
      raise exception 'Este pedido só pode ser alterado pelo vendedor depois de devolvido.';
    end if;
    if new.faturado_em is distinct from old.faturado_em or new.faturado_por is distinct from old.faturado_por then
      raise exception 'Vendedor não pode marcar pedido como faturado.';
    end if;
    new.etapa := 'enviado';
    new.aprovado_financeiro := false;
    new.aprovado_em := null;
    new.aprovado_por := null;
    if new.status = 'pendente' then
      if new.origem is null then
        raise exception 'Informe a origem do pedido (SC, SP ou CE) para reenviar.';
      end if;
      new.revisao := old.revisao + 1;
      new.devolvido_motivo := null;
      new.devolvido_em := null;
      new.devolvido_por := null;
    end if;
  else
    if old.status = 'devolvido' then
      raise exception 'Pedido devolvido: aguardando o vendedor corrigir e reenviar.';
    end if;
    if new.status not in ('pendente', 'devolvido', 'faturado') then
      raise exception 'Transição de status inválida.';
    end if;
    if new.origem is distinct from old.origem and old.etapa not in ('enviado', 'em_processo') then
      raise exception 'A origem não pode mais ser alterada: o pedido já foi encaminhado para separação.';
    end if;

    if new.status = 'faturado' then
      if not faturista then
        raise exception 'Só o faturista pode marcar o pedido como faturado.';
      end if;
      new.etapa := 'faturado';
    elsif new.status = 'devolvido' then
      if old.etapa not in ('enviado', 'em_processo') then
        raise exception 'O pedido já foi encaminhado para separação e não pode mais ser devolvido.';
      end if;
      new.etapa := 'enviado';
      new.devolvido_em := now();
      new.devolvido_por := auth.uid();
      new.aprovado_financeiro := false;
      new.aprovado_em := null;
      new.aprovado_por := null;
    elsif new.etapa is distinct from old.etapa then
      if not (faturista or sync_cd) then
        raise exception 'Só o faturista pode avançar as etapas do pedido.';
      end if;
      if new.origem is null then
        raise exception 'Informe a origem do pedido (SC, SP ou CE) antes de avançar.';
      end if;
      if not (
        (old.etapa = 'enviado' and new.etapa = 'em_processo')
        or (old.etapa = 'em_processo' and new.origem = 'SC' and new.etapa = 'enviado_sanco')
        or (old.etapa = 'em_processo' and new.origem in ('SP', 'CE') and new.etapa = 'em_separacao')
        or (old.etapa = 'enviado_sanco' and new.origem = 'SC' and new.etapa = 'em_separacao')
        or (old.etapa = 'em_separacao' and new.origem = 'SC' and new.etapa = 'preparando_embarque')
      ) then
        raise exception 'Etapa inválida para este pedido (de % para %, origem %).', old.etapa, new.etapa, new.origem;
      end if;
    end if;
  end if;

  return new;
end;
$$;

create or replace function escala_avancar_etapa(p_pedido_id uuid, p_etapa text)
returns void
language plpgsql security definer
set search_path = public
as $$
begin
  if p_etapa not in ('enviado_sanco', 'em_separacao', 'preparando_embarque') then
    raise exception 'Etapa inválida para a sincronização: %', p_etapa;
  end if;
  perform set_config('app.escala_sync', 'on', true);
  update pedidos set etapa = p_etapa where id = p_pedido_id and status = 'pendente';
end;
$$;

revoke all on function escala_avancar_etapa(uuid, text) from public, anon, authenticated;
grant execute on function escala_avancar_etapa(uuid, text) to service_role;

create or replace function escala_definir_volumes(p_pedido_id uuid, p_volumes integer)
returns void
language plpgsql security definer
set search_path = public
as $$
begin
  perform set_config('app.escala_sync', 'on', true);
  update pedidos set volumes = p_volumes
    where id = p_pedido_id and status = 'pendente' and volumes is distinct from p_volumes;
end;
$$;

revoke all on function escala_definir_volumes(uuid, integer) from public, anon, authenticated;
grant execute on function escala_definir_volumes(uuid, integer) to service_role;

drop trigger if exists pedidos_guard_trg on pedidos;
create trigger pedidos_guard_trg before update on pedidos
  for each row execute function pedidos_guard();

-- ------------------------------------------------------------
-- Histórico
-- ------------------------------------------------------------
create table if not exists pedido_eventos (
  id uuid primary key default gen_random_uuid(),
  pedido_id uuid not null references pedidos(id) on delete cascade,
  tipo text not null check (tipo in ('enviado', 'aprovado', 'devolvido', 'reenviado', 'faturado', 'cancelado',
                  'processo_iniciado', 'enviado_sanco', 'separacao_iniciada', 'preparando_embarque',
                  'pre_venda_marcada', 'pre_venda_desmarcada')),
  motivo text,
  por uuid references profiles(id),
  revisao integer not null default 0,
  created_at timestamptz not null default now()
);

create index if not exists pedido_eventos_pedido_idx on pedido_eventos (pedido_id, created_at);

alter table pedido_eventos enable row level security;

drop policy if exists "vendedor_select_own_pedido_eventos" on pedido_eventos;
create policy "vendedor_select_own_pedido_eventos" on pedido_eventos for select
  using (
    current_user_role() = 'vendedor'
    and exists (
      select 1 from pedidos p
      where p.id = pedido_id and pedido_do_usuario(p.vendedor_id, p.created_by)
    )
  );

drop policy if exists "escritorio_select_pedido_eventos" on pedido_eventos;
create policy "escritorio_select_pedido_eventos" on pedido_eventos for select
  using (
    current_user_has_role('faturista')
    or current_user_has_role('financeiro')
    or current_user_role() = 'diretor'
  );

create or replace function pedidos_log() returns trigger
language plpgsql security definer
set search_path = public
as $$
begin
  if tg_op = 'INSERT' then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'enviado', new.created_by, new.revisao);
    return new;
  end if;

  if new.status = 'devolvido' and old.status <> 'devolvido' then
    insert into pedido_eventos (pedido_id, tipo, motivo, por, revisao)
      values (new.id, 'devolvido', new.devolvido_motivo, new.devolvido_por, new.revisao);
  elsif old.status = 'devolvido' and new.status = 'pendente' then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'reenviado', auth.uid(), new.revisao);
  elsif new.status = 'cancelado' and old.status <> 'cancelado' then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'cancelado', auth.uid(), new.revisao);
  elsif new.status = 'faturado' and old.status <> 'faturado' then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'faturado', new.faturado_por, new.revisao);
  end if;

  if new.status = 'pendente' and new.etapa is distinct from old.etapa then
    insert into pedido_eventos (pedido_id, tipo, por, revisao)
      values (
        new.id,
        case new.etapa
          when 'em_processo' then 'processo_iniciado'
          when 'enviado_sanco' then 'enviado_sanco'
          when 'preparando_embarque' then 'preparando_embarque'
          else 'separacao_iniciada'
        end,
        auth.uid(),
        new.revisao
      );
  end if;

  if new.aprovado_financeiro and not old.aprovado_financeiro then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'aprovado', new.aprovado_por, new.revisao);
  end if;

  if new.pre_venda and not old.pre_venda then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'pre_venda_marcada', auth.uid(), new.revisao);
  elsif old.pre_venda and not new.pre_venda then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'pre_venda_desmarcada', auth.uid(), new.revisao);
  end if;

  return new;
end;
$$;

drop trigger if exists pedidos_log_trg on pedidos;
create trigger pedidos_log_trg after insert or update on pedidos
  for each row execute function pedidos_log();

-- Storage: bucket privado "pedidos", arquivo em "{vendedor_id}/{arquivo}".
insert into storage.buckets (id, name, public)
values ('pedidos', 'pedidos', false)
on conflict (id) do nothing;

create policy "vendedor_insert_pedidos_storage" on storage.objects for insert
  with check (bucket_id = 'pedidos' and current_user_has_role('vendedor'));
create policy "vendedor_select_own_pedidos_storage" on storage.objects for select
  using (bucket_id = 'pedidos' and current_user_has_role('vendedor') and owner = auth.uid());
create policy "faturista_select_pedidos_storage" on storage.objects for select
  using (bucket_id = 'pedidos' and current_user_role() = 'faturista');
create policy "financeiro_select_pedidos_storage" on storage.objects for select
  using (bucket_id = 'pedidos' and current_user_has_role('financeiro'));
create policy "diretor_select_pedidos_storage" on storage.objects for select
  using (bucket_id = 'pedidos' and current_user_role() = 'diretor');

-- ------------------------------------------------------------
-- Consulta ao diretor: faturista manda um pedido pra orientação quando tem
-- dúvida (é locação ou venda? comodato? precisa autorização do diretor?), e
-- quem pode orientar (hoje só a Bianca, via a flag pode_orientar_pedidos)
-- anexa um PDF ou JPEG explicando como proceder. Local exclusivo dela — nem
-- os outros diretores veem, só quem tem a flag e qualquer faturista (a fila
-- de pedidos já é compartilhada entre eles).
-- ------------------------------------------------------------
create table pedido_orientacoes (
  id uuid primary key default gen_random_uuid(),
  pedido_id uuid not null references pedidos(id) on delete cascade,
  pergunta text not null,
  solicitado_por uuid not null references profiles(id),
  solicitado_em timestamptz not null default now(),
  arquivo_path text,
  arquivo_nome text,
  resposta_texto text,
  respondido_por uuid references profiles(id),
  respondido_em timestamptz
);

create index pedido_orientacoes_pedido_idx on pedido_orientacoes (pedido_id);

alter table pedido_orientacoes enable row level security;

create function current_user_pode_orientar() returns boolean
language sql stable security definer
set search_path = public
as $$
  select coalesce((select pode_orientar_pedidos from profiles where id = auth.uid()), false)
$$;

create policy "faturista_le_orientacoes" on pedido_orientacoes for select
  using (current_user_has_role('faturista') or current_user_pode_orientar());
create policy "faturista_cria_orientacao" on pedido_orientacoes for insert
  with check (current_user_has_role('faturista') and solicitado_por = auth.uid());
create policy "orientador_responde" on pedido_orientacoes for update
  using (current_user_pode_orientar())
  with check (current_user_pode_orientar());

-- Storage: bucket privado "orientacoes", arquivos guardados como
-- "{pedido_orientacoes.id}/{arquivo}". Acesso não é por dono (como em
-- "pedidos"), é por papel: qualquer faturista lê, só quem tem a flag escreve.
insert into storage.buckets (id, name, public)
values ('orientacoes', 'orientacoes', false)
on conflict (id) do nothing;

create policy "orientacoes_storage_select" on storage.objects for select
  using (bucket_id = 'orientacoes' and (current_user_has_role('faturista') or current_user_pode_orientar()));
create policy "orientacoes_storage_write" on storage.objects for insert
  with check (bucket_id = 'orientacoes' and current_user_pode_orientar());
create policy "orientacoes_storage_update" on storage.objects for update
  using (bucket_id = 'orientacoes' and current_user_pode_orientar());

-- Bianca pode excluir de vez um pedido solicitado por engano — nunca um já
-- faturado, que já virou nota fiscal de verdade.
create policy "orientador_delete_pedidos" on pedidos for delete
  using (current_user_pode_orientar() and status <> 'faturado');

-- ------------------------------------------------------------
-- Conciliação bancária: o financeiro importa o extrato OFX do banco; cada
-- crédito vira uma linha aqui (ofx_id único = nunca importa duas vezes) e,
-- quando CNPJ/CPF do pagador e valor batem com um título/nota em aberto, o
-- pagamento é baixado automaticamente. `snapshot` guarda o estado anterior
-- dos títulos e os comprovantes criados, pra dar pra desfazer uma baixa errada.
-- ------------------------------------------------------------
create table conciliacoes_bancarias (
  id uuid primary key default gen_random_uuid(),
  ofx_id text not null unique,
  data date not null,
  valor numeric(14, 2) not null,
  memo text not null,
  documento text,
  categoria text not null check (categoria in ('identificavel', 'cartao', 'boletos_lote', 'outro')),
  status text not null default 'pendente' check (status in ('pendente', 'conciliado', 'ignorado')),
  detalhe text,
  snapshot jsonb,
  conciliado_em timestamptz,
  created_by uuid not null references profiles(id),
  created_at timestamptz not null default now()
);

alter table boletos add column if not exists conciliacao_id uuid references conciliacoes_bancarias(id) on delete set null;

alter table conciliacoes_bancarias enable row level security;

create policy "financeiro_all_conciliacoes" on conciliacoes_bancarias for all
  using (current_user_has_role('financeiro'))
  with check (current_user_has_role('financeiro'));
create policy "diretor_select_conciliacoes" on conciliacoes_bancarias for select
  using (current_user_role() = 'diretor');


-- ------------------------------------------------------------
-- Captura automática de NF-e: um watcher rodando no PC do faturista observa
-- a pasta onde o emissor salva o XML e manda pra um endpoint (api/nfe-
-- watcher.ts, service role) assim que o arquivo aparece. Cada capturado cai
-- aqui como "pendente" — vira uma nota de verdade só quando o faturista abre
-- na Caixa de Entrada e confirma vendedor/tipo/filial, igual ao upload manual.
-- ------------------------------------------------------------

create table nfe_capturas (
  id uuid primary key default gen_random_uuid(),
  chave_acesso text,
  arquivo_nome text not null,
  xml_raw text not null,
  status text not null default 'pendente' check (status in ('pendente', 'lancada', 'descartada')),
  invoice_id uuid references invoices(id) on delete set null,
  created_by uuid not null references profiles(id),
  created_at timestamptz not null default now()
);

create unique index nfe_capturas_chave_uniq on nfe_capturas (chave_acesso) where chave_acesso is not null;
create index nfe_capturas_status_idx on nfe_capturas (status);

alter table nfe_capturas enable row level security;

create policy "faturista_all_nfe_capturas" on nfe_capturas for all
  using (current_user_has_role('faturista'))
  with check (current_user_has_role('faturista'));


-- ------------------------------------------------------------
-- Configuração do watcher de XML: em vez de editar um arquivo local no PC do
-- faturista pra trocar a pasta observada, ele configura aqui pelo app, e o
-- script (watcher/watch-nfe.js) busca esse valor periodicamente no
-- endpoint api/nfe-watcher.ts (GET). Linha única (singleton) — só existe
-- uma pasta configurada por vez.
-- ------------------------------------------------------------

create table nfe_watcher_config (
  id smallint primary key default 1 check (id = 1),
  pasta text,
  -- Só entra na Caixa de Entrada nota emitida a partir desta data — evita
  -- trazer o histórico inteiro da pasta quando o watcher roda pela 1ª vez.
  data_corte date not null default current_date,
  atualizado_em timestamptz,
  atualizado_por uuid references profiles(id)
);

insert into nfe_watcher_config (id) values (1);

alter table nfe_watcher_config enable row level security;

create policy "faturista_all_nfe_watcher_config" on nfe_watcher_config for all
  using (current_user_has_role('faturista'))
  with check (current_user_has_role('faturista'));

-- ============================================================
-- 5) Funções RPC para o dashboard (agregações no banco, não no cliente)
-- ============================================================
create or replace function dashboard_kpis(
  p_mes smallint default null,
  p_ano smallint default null,
  p_filial_id uuid default null,
  p_estado char(2) default null,
  p_tipo_operacao text default null,
  p_vendedor_id uuid default null,
  p_meio_pagamento text default null,
  p_cliente text default null
) returns table (
  faturamento numeric,
  nf_count bigint,
  clientes bigint,
  ticket_medio numeric,
  a_faturar numeric
)
language sql stable security definer
set search_path = public
as $$
  select
    coalesce(sum(valor), 0) as faturamento,
    count(*) as nf_count,
    count(distinct cliente) as clientes,
    case when count(*) > 0 then coalesce(sum(valor), 0) / count(*) else 0 end as ticket_medio,
    coalesce(sum(valor_a_faturar), 0) as a_faturar
  from invoices
  where current_user_role() = 'diretor'
    and afeta_faturamento = true
    and excluida = false
    and (p_mes is null or extract(month from data_emissao) = p_mes)
    and (p_ano is null or extract(year from data_emissao) = p_ano)
    and (p_filial_id is null or filial_id = p_filial_id)
    and (p_estado is null or estado = p_estado)
    and (p_tipo_operacao is null or tipo_operacao = p_tipo_operacao)
    and (p_vendedor_id is null or vendedor_id = p_vendedor_id)
    and (p_meio_pagamento is null or meio_pagamento = p_meio_pagamento)
    and (p_cliente is null or cliente ilike '%' || p_cliente || '%')
    and tipo_operacao <> 'Cancelada'
    and upper(tipo_operacao) <> 'TRANSFERÊNCIA'
    and upper(tipo_operacao) <> 'TRANSFERENCIA';
$$;

create or replace function dashboard_ranking_vendedores(
  p_mes smallint default null,
  p_ano smallint default null
) returns table (
  vendedor_id uuid,
  vendedor_nome text,
  faturamento numeric,
  qtd_vendas bigint
)
language sql stable security definer
set search_path = public
as $$
  select v.id, v.nome, coalesce(sum(i.valor), 0), count(i.id)
  from vendedores v
  left join invoices i on i.vendedor_id = v.id
    and (p_mes is null or extract(month from i.data_emissao) = p_mes)
    and (p_ano is null or extract(year from i.data_emissao) = p_ano)
    and i.afeta_faturamento = true
    and i.excluida = false
    and i.tipo_operacao <> 'Cancelada'
    and upper(i.tipo_operacao) <> 'TRANSFERÊNCIA'
    and upper(i.tipo_operacao) <> 'TRANSFERENCIA'
  where current_user_role() = 'diretor'
  group by v.id, v.nome
  order by coalesce(sum(i.valor), 0) desc;
$$;

create or replace function dashboard_participacao_filiais(
  p_mes smallint default null,
  p_ano smallint default null
) returns table (
  filial_id uuid,
  filial_nome text,
  faturamento numeric
)
language sql stable security definer
set search_path = public
as $$
  select f.id, f.nome, coalesce(sum(i.valor), 0)
  from filiais f
  left join invoices i on i.filial_id = f.id
    and (p_mes is null or extract(month from i.data_emissao) = p_mes)
    and (p_ano is null or extract(year from i.data_emissao) = p_ano)
    and i.afeta_faturamento = true
    and i.excluida = false
    and i.tipo_operacao <> 'Cancelada'
    and upper(i.tipo_operacao) <> 'TRANSFERÊNCIA'
    and upper(i.tipo_operacao) <> 'TRANSFERENCIA'
  where current_user_role() = 'diretor'
  group by f.id, f.nome
  order by coalesce(sum(i.valor), 0) desc;
$$;

create or replace function dashboard_faturamento_por_hora(
  p_data date default current_date
) returns table (
  hora smallint,
  faturamento numeric,
  nf_count bigint
)
language sql stable security definer
set search_path = public
as $$
  select extract(hour from created_at)::smallint as hora, coalesce(sum(valor), 0), count(*)
  from invoices
  where current_user_role() = 'diretor'
    and data_emissao = p_data
    and afeta_faturamento = true
    and excluida = false
    and tipo_operacao <> 'Cancelada'
    and upper(tipo_operacao) <> 'TRANSFERÊNCIA'
    and upper(tipo_operacao) <> 'TRANSFERENCIA'
  group by 1
  order by 1;
$$;

-- Comissão de vendedores: p_mes/p_ano identificam o MÊS DE FECHAMENTO do
-- período de apuração (o mês em que cai o dia 20). Ex: p_mes=7, p_ano=2026
-- -> período de 21/06/2026 a 20/07/2026 (não é o mês calendário normal).
-- dashboard_comissoes retorna 2 tipos de linha:
--  1. comissão individual normal (a maioria dos vendedores);
--  2. comissão via parceria (ex: JJ) — uma linha por beneficiário, marcada
--     em origem_parceria, com o percentual daquela fatia específica.
create function dashboard_comissoes(
  p_data_inicio date,
  p_data_fim date
) returns table (
  vendedor_id uuid,
  vendedor_nome text,
  percentual_comissao numeric,
  faturamento_periodo numeric,
  valor_comissao numeric,
  origem_parceria text
)
language sql stable security definer
set search_path = public
as $$
  with faturamento_por_vendedor as (
    select
      v.id as vendedor_id,
      v.nome as vendedor_nome,
      v.percentual_comissao,
      v.profile_id,
      coalesce(sum(i.valor), 0) as faturamento_periodo
    from vendedores v
    left join invoices i on i.vendedor_id = v.id
      and i.data_emissao between coalesce(p_data_inicio, (current_date - interval '1 month')::date)
                             and coalesce(p_data_fim, current_date)
      and i.afeta_faturamento = true
      and i.excluida = false
      and i.tipo_operacao <> 'Cancelada'
      and upper(i.tipo_operacao) <> 'TRANSFERÊNCIA'
      and upper(i.tipo_operacao) <> 'TRANSFERENCIA'
    group by v.id, v.nome, v.percentual_comissao, v.profile_id
  )
  select
    f.vendedor_id,
    f.vendedor_nome,
    f.percentual_comissao,
    f.faturamento_periodo,
    round(f.faturamento_periodo * f.percentual_comissao / 100, 2) as valor_comissao,
    null::text as origem_parceria
  from faturamento_por_vendedor f
  where not exists (select 1 from comissao_parcerias cp where cp.vendedor_id = f.vendedor_id)
    and (
      current_user_role() = 'diretor'
      or (current_user_role() = 'vendedor' and f.profile_id = auth.uid())
    )

  union all

  select
    f.vendedor_id,
    b.nome as vendedor_nome,
    cp.percentual as percentual_comissao,
    f.faturamento_periodo,
    round(f.faturamento_periodo * cp.percentual / 100, 2) as valor_comissao,
    f.vendedor_nome as origem_parceria
  from comissao_parcerias cp
  join faturamento_por_vendedor f on f.vendedor_id = cp.vendedor_id
  join vendedores b on b.id = cp.beneficiario_id
  where current_user_role() = 'diretor'
     or (current_user_role() = 'vendedor' and b.profile_id = auth.uid())

  order by valor_comissao desc;
$$;

-- Colocação do vendedor no ranking (gamificação): devolve só a posição, o
-- total de vendedores e o próprio faturamento de quem chamou a função —
-- nunca os valores dos outros vendedores.
create or replace function dashboard_minha_colocacao(
  p_mes smallint default null,
  p_ano smallint default null
) returns table (
  colocacao bigint,
  total_vendedores bigint,
  faturamento numeric
)
language sql stable security definer
set search_path = public
as $$
  with ranking as (
    select
      v.id,
      coalesce(sum(i.valor), 0) as faturamento,
      row_number() over (order by coalesce(sum(i.valor), 0) desc) as colocacao,
      count(*) over () as total_vendedores
    from vendedores v
    left join invoices i on i.vendedor_id = v.id
      and (p_mes is null or extract(month from i.data_emissao) = p_mes)
      and (p_ano is null or extract(year from i.data_emissao) = p_ano)
      and i.afeta_faturamento = true
      and i.excluida = false
      and i.tipo_operacao <> 'Cancelada'
      and upper(i.tipo_operacao) <> 'TRANSFERÊNCIA'
      and upper(i.tipo_operacao) <> 'TRANSFERENCIA'
    where v.ativo = true
    group by v.id
  )
  select r.colocacao, r.total_vendedores, r.faturamento
  from ranking r
  join vendedores v on v.id = r.id
  where current_user_role() = 'vendedor' and v.profile_id = auth.uid();
$$;


-- ------------------------------------------------------------
-- BI Estratégico: funções de agregação pro diretor analisar o negócio além
-- do mês corrente (evolução no tempo, faturamento por estado, maiores
-- clientes, mix por tipo de operação). Mesmo padrão das funções de
-- dashboard_* já existentes (security definer, só diretor, mesmos filtros
-- de exclusão: cancelada/transferência/não afeta faturamento/excluída).
-- ------------------------------------------------------------
create index if not exists invoices_estado_idx on invoices (estado);

-- Últimos N meses (incluindo o atual), com zero explícito pros meses sem
-- nenhuma nota — alimenta o gráfico de evolução.
create or replace function bi_evolucao_mensal(
  p_meses smallint default 12,
  p_estado char(2) default null,
  p_filial_id uuid default null,
  p_vendedor_id uuid default null,
  p_tipo_operacao text default null
) returns table (
  ano smallint,
  mes smallint,
  faturamento numeric,
  nf_count bigint
)
language sql stable security definer
set search_path = public
as $$
  select
    extract(year from m)::smallint as ano,
    extract(month from m)::smallint as mes,
    coalesce(sum(i.valor), 0) as faturamento,
    count(i.id) as nf_count
  from generate_series(
    date_trunc('month', current_date) - (greatest(coalesce(p_meses, 12), 1) - 1) * interval '1 month',
    date_trunc('month', current_date),
    interval '1 month'
  ) as m
  left join invoices i on date_trunc('month', i.data_emissao) = m
    and (p_estado is null or i.estado = p_estado)
    and (p_filial_id is null or i.filial_id = p_filial_id)
    and (p_vendedor_id is null or i.vendedor_id = p_vendedor_id)
    and (p_tipo_operacao is null or i.tipo_operacao = p_tipo_operacao)
    and i.afeta_faturamento = true
    and i.excluida = false
    and i.tipo_operacao <> 'Cancelada'
    and upper(i.tipo_operacao) <> 'TRANSFERÊNCIA'
    and upper(i.tipo_operacao) <> 'TRANSFERENCIA'
  where current_user_role() = 'diretor'
  group by m
  order by m;
$$;

-- Faturamento agrupado por estado no período — alimenta o ranking geográfico
-- e serve de filtro pra "maiores clientes".
create or replace function bi_faturamento_por_estado(
  p_data_inicio date default null,
  p_data_fim date default null,
  p_filial_id uuid default null,
  p_vendedor_id uuid default null,
  p_tipo_operacao text default null
) returns table (
  estado char(2),
  faturamento numeric,
  nf_count bigint,
  clientes bigint
)
language sql stable security definer
set search_path = public
as $$
  select i.estado, coalesce(sum(i.valor), 0), count(i.id), count(distinct i.cliente)
  from invoices i
  where current_user_role() = 'diretor'
    and (p_data_inicio is null or i.data_emissao >= p_data_inicio)
    and (p_data_fim is null or i.data_emissao <= p_data_fim)
    and (p_filial_id is null or i.filial_id = p_filial_id)
    and (p_vendedor_id is null or i.vendedor_id = p_vendedor_id)
    and (p_tipo_operacao is null or i.tipo_operacao = p_tipo_operacao)
    and i.afeta_faturamento = true
    and i.excluida = false
    and i.tipo_operacao <> 'Cancelada'
    and upper(i.tipo_operacao) <> 'TRANSFERÊNCIA'
    and upper(i.tipo_operacao) <> 'TRANSFERENCIA'
  group by i.estado
  order by coalesce(sum(i.valor), 0) desc;
$$;

-- Maiores clientes no período, opcionalmente filtrado por estado (clique no
-- gráfico de estados) — "estado" aqui é o mais frequente pras notas desse
-- cliente, útil quando o mesmo cliente compra de filiais em UFs diferentes.
create or replace function bi_top_clientes(
  p_data_inicio date default null,
  p_data_fim date default null,
  p_estado char(2) default null,
  p_filial_id uuid default null,
  p_vendedor_id uuid default null,
  p_tipo_operacao text default null,
  p_limit int default 15
) returns table (
  cliente text,
  estado char(2),
  faturamento numeric,
  nf_count bigint,
  ticket_medio numeric
)
language sql stable security definer
set search_path = public
as $$
  select
    i.cliente,
    mode() within group (order by i.estado),
    coalesce(sum(i.valor), 0),
    count(i.id),
    coalesce(sum(i.valor), 0) / nullif(count(i.id), 0)
  from invoices i
  where current_user_role() = 'diretor'
    and (p_data_inicio is null or i.data_emissao >= p_data_inicio)
    and (p_data_fim is null or i.data_emissao <= p_data_fim)
    and (p_estado is null or i.estado = p_estado)
    and (p_filial_id is null or i.filial_id = p_filial_id)
    and (p_vendedor_id is null or i.vendedor_id = p_vendedor_id)
    and (p_tipo_operacao is null or i.tipo_operacao = p_tipo_operacao)
    and i.afeta_faturamento = true
    and i.excluida = false
    and i.tipo_operacao <> 'Cancelada'
    and upper(i.tipo_operacao) <> 'TRANSFERÊNCIA'
    and upper(i.tipo_operacao) <> 'TRANSFERENCIA'
  group by i.cliente
  order by coalesce(sum(i.valor), 0) desc
  limit p_limit;
$$;

-- Mix de faturamento por tipo de operação (Venda, Locação, Comodato...) —
-- ajuda a enxergar a composição do negócio além do número bruto.
create or replace function bi_faturamento_por_tipo(
  p_data_inicio date default null,
  p_data_fim date default null,
  p_estado char(2) default null,
  p_filial_id uuid default null,
  p_vendedor_id uuid default null
) returns table (
  tipo_operacao text,
  faturamento numeric,
  nf_count bigint
)
language sql stable security definer
set search_path = public
as $$
  select i.tipo_operacao, coalesce(sum(i.valor), 0), count(i.id)
  from invoices i
  where current_user_role() = 'diretor'
    and (p_data_inicio is null or i.data_emissao >= p_data_inicio)
    and (p_data_fim is null or i.data_emissao <= p_data_fim)
    and (p_estado is null or i.estado = p_estado)
    and (p_filial_id is null or i.filial_id = p_filial_id)
    and (p_vendedor_id is null or i.vendedor_id = p_vendedor_id)
    and i.afeta_faturamento = true
    and i.excluida = false
    and i.tipo_operacao <> 'Cancelada'
    and upper(i.tipo_operacao) <> 'TRANSFERÊNCIA'
    and upper(i.tipo_operacao) <> 'TRANSFERENCIA'
  group by i.tipo_operacao
  order by coalesce(sum(i.valor), 0) desc;
$$;

-- BI Estratégico: drill-down geográfico (mapa do Brasil por estado) — clique
-- num estado abre as cidades daquele estado e a lista de operações (notas)
-- por trás do número.
create index if not exists clientes_cidade_idx on clientes (cidade);

create or replace function bi_faturamento_por_cidade(
  p_data_inicio date default null,
  p_data_fim date default null,
  p_estado char(2) default null,
  p_filial_id uuid default null,
  p_vendedor_id uuid default null,
  p_tipo_operacao text default null
) returns table (
  cidade text,
  estado char(2),
  faturamento numeric,
  nf_count bigint
)
language sql stable security definer
set search_path = public
as $$
  select
    coalesce(c.cidade, 'Não informado'),
    i.estado,
    coalesce(sum(i.valor), 0),
    count(i.id)
  from invoices i
  left join clientes c on c.id = i.cliente_id
  where current_user_role() = 'diretor'
    and (p_data_inicio is null or i.data_emissao >= p_data_inicio)
    and (p_data_fim is null or i.data_emissao <= p_data_fim)
    and (p_estado is null or i.estado = p_estado)
    and (p_filial_id is null or i.filial_id = p_filial_id)
    and (p_vendedor_id is null or i.vendedor_id = p_vendedor_id)
    and (p_tipo_operacao is null or i.tipo_operacao = p_tipo_operacao)
    and i.afeta_faturamento = true
    and i.excluida = false
    and i.tipo_operacao <> 'Cancelada'
    and upper(i.tipo_operacao) <> 'TRANSFERÊNCIA'
    and upper(i.tipo_operacao) <> 'TRANSFERENCIA'
  group by coalesce(c.cidade, 'Não informado'), i.estado
  order by coalesce(sum(i.valor), 0) desc;
$$;

create or replace function bi_operacoes(
  p_data_inicio date default null,
  p_data_fim date default null,
  p_estado char(2) default null,
  p_cidade text default null,
  p_filial_id uuid default null,
  p_vendedor_id uuid default null,
  p_tipo_operacao text default null,
  p_limit int default 300
) returns table (
  id uuid,
  numero_nf text,
  data_emissao date,
  cliente text,
  cidade text,
  estado char(2),
  tipo_operacao text,
  valor numeric
)
language sql stable security definer
set search_path = public
as $$
  select
    i.id,
    i.numero_nf,
    i.data_emissao,
    i.cliente,
    coalesce(c.cidade, 'Não informado'),
    i.estado,
    i.tipo_operacao,
    i.valor
  from invoices i
  left join clientes c on c.id = i.cliente_id
  where current_user_role() = 'diretor'
    and (p_data_inicio is null or i.data_emissao >= p_data_inicio)
    and (p_data_fim is null or i.data_emissao <= p_data_fim)
    and (p_estado is null or i.estado = p_estado)
    and (p_cidade is null or coalesce(c.cidade, 'Não informado') = p_cidade)
    and (p_filial_id is null or i.filial_id = p_filial_id)
    and (p_vendedor_id is null or i.vendedor_id = p_vendedor_id)
    and (p_tipo_operacao is null or i.tipo_operacao = p_tipo_operacao)
    and i.afeta_faturamento = true
    and i.excluida = false
    and i.tipo_operacao <> 'Cancelada'
    and upper(i.tipo_operacao) <> 'TRANSFERÊNCIA'
    and upper(i.tipo_operacao) <> 'TRANSFERENCIA'
  order by i.data_emissao desc, i.created_at desc
  limit greatest(coalesce(p_limit, 300), 1);
$$;

-- BI Estratégico: faturamento por filial e por vendedor no período
-- selecionado.
create or replace function bi_faturamento_por_filial(
  p_data_inicio date default null,
  p_data_fim date default null,
  p_estado char(2) default null,
  p_vendedor_id uuid default null,
  p_tipo_operacao text default null
) returns table (
  filial_id uuid,
  filial_nome text,
  faturamento numeric,
  nf_count bigint
)
language sql stable security definer
set search_path = public
as $$
  select f.id, f.nome, coalesce(sum(i.valor), 0), count(i.id)
  from filiais f
  left join invoices i on i.filial_id = f.id
    and (p_data_inicio is null or i.data_emissao >= p_data_inicio)
    and (p_data_fim is null or i.data_emissao <= p_data_fim)
    and (p_estado is null or i.estado = p_estado)
    and (p_vendedor_id is null or i.vendedor_id = p_vendedor_id)
    and (p_tipo_operacao is null or i.tipo_operacao = p_tipo_operacao)
    and i.afeta_faturamento = true
    and i.excluida = false
    and i.tipo_operacao <> 'Cancelada'
    and upper(i.tipo_operacao) <> 'TRANSFERÊNCIA'
    and upper(i.tipo_operacao) <> 'TRANSFERENCIA'
  where current_user_role() = 'diretor'
  group by f.id, f.nome
  order by coalesce(sum(i.valor), 0) desc;
$$;

create or replace function bi_faturamento_por_vendedor(
  p_data_inicio date default null,
  p_data_fim date default null,
  p_estado char(2) default null,
  p_filial_id uuid default null,
  p_tipo_operacao text default null,
  p_limit int default 15
) returns table (
  vendedor_id uuid,
  vendedor_nome text,
  faturamento numeric,
  nf_count bigint,
  ticket_medio numeric
)
language sql stable security definer
set search_path = public
as $$
  select
    v.id,
    v.nome,
    coalesce(sum(i.valor), 0),
    count(i.id),
    coalesce(sum(i.valor), 0) / nullif(count(i.id), 0)
  from vendedores v
  join invoices i on i.vendedor_id = v.id
    and (p_data_inicio is null or i.data_emissao >= p_data_inicio)
    and (p_data_fim is null or i.data_emissao <= p_data_fim)
    and (p_estado is null or i.estado = p_estado)
    and (p_filial_id is null or i.filial_id = p_filial_id)
    and (p_tipo_operacao is null or i.tipo_operacao = p_tipo_operacao)
    and i.afeta_faturamento = true
    and i.excluida = false
    and i.tipo_operacao <> 'Cancelada'
    and upper(i.tipo_operacao) <> 'TRANSFERÊNCIA'
    and upper(i.tipo_operacao) <> 'TRANSFERENCIA'
  where current_user_role() = 'diretor'
  group by v.id, v.nome
  order by coalesce(sum(i.valor), 0) desc
  limit greatest(coalesce(p_limit, 15), 1);
$$;

-- ============================================================
-- Totais do dia (notas + faturamento) da empresa inteira pra qualquer
-- faturista/financeiro/diretor. Antes, o faturista comum só via as notas que
-- ele mesmo lançou (política faturista_select_own), então as notas lançadas
-- pelo financeiro/administrativo não entravam no "Notas hoje / Faturamento
-- hoje" dele e as telas ficavam fora de sincronia. Função em vez de abrir a
-- leitura de invoices: devolve só os totais, nunca as notas dos outros.
-- Mesma regra do cálculo que a tela já fazia: conta toda nota não excluída
-- emitida no dia; o valor ignora Cancelada e notas que não afetam faturamento.
-- ============================================================
create or replace function faturamento_do_dia(
  p_data date default current_date
) returns table (
  nf_count bigint,
  faturamento numeric
)
language sql stable security definer
set search_path = public
as $$
  select
    count(*),
    coalesce(sum(valor) filter (where upper(tipo_operacao) <> 'CANCELADA' and afeta_faturamento), 0)
  from invoices
  where (
      current_user_has_role('faturista')
      or current_user_has_role('financeiro')
      or current_user_role() = 'diretor'
    )
    and excluida = false
    and data_emissao = p_data;
$$;

-- ============================================================
-- Painel de TV (rota /tv): quadro de acompanhamento dos pedidos, metas do
-- dia/mês e ranking de pedidos enviados, atualizado ao vivo no monitor da
-- empresa. Abre pela conta do financeiro (botão "Modo TV"), numa janela que
-- ele leva pro segundo monitor — não precisa de conta separada. O diretor
-- também pode abrir.
-- ============================================================

-- Pedidos no Realtime: a TV recebe o evento na hora em que o pedido é criado
-- ou muda de etapa. Ignora se já estiver na publicação.
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (
       select 1 from pg_publication_tables
       where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'pedidos'
     ) then
    alter publication supabase_realtime add table pedidos;
  end if;
end
$$;

insert into storage.buckets (id, name, public)
values ('vendedores-fotos', 'vendedores-fotos', false)
on conflict (id) do nothing;

drop policy if exists "escritorio_all_vendedores_fotos" on storage.objects;
create policy "escritorio_all_vendedores_fotos" on storage.objects for all
  using (
    bucket_id = 'vendedores-fotos'
    and (current_user_has_role('financeiro') or current_user_role() = 'diretor')
  )
  with check (
    bucket_id = 'vendedores-fotos'
    and (current_user_has_role('financeiro') or current_user_role() = 'diretor')
  );

-- Conta só do Modo TV (papel "tv"): lê as fotos, não sobe nem apaga.
drop policy if exists "tv_select_vendedores_fotos" on storage.objects;
create policy "tv_select_vendedores_fotos" on storage.objects for select
  using (bucket_id = 'vendedores-fotos' and current_user_role()::text = 'tv');

-- Guarda (ou remove, com null) a foto do vendedor. Função em vez de abrir o
-- update da tabela: o financeiro só pode mexer nesse campo.
create or replace function definir_foto_vendedor(p_vendedor_id uuid, p_foto_path text)
returns void
language sql security definer
set search_path = public
as $$
  update vendedores set foto_path = p_foto_path
  where id = p_vendedor_id
    and (current_user_has_role('financeiro') or current_user_role() = 'diretor');
$$;

-- Liga/desliga o vendedor na Corrida dos Cavalinhos da TV. Função (e não update
-- direto na tabela) pra o financeiro só poder mexer nesse campo.
create or replace function definir_na_corrida(p_vendedor_id uuid, p_na_corrida boolean)
returns void
language sql security definer
set search_path = public
as $$
  update vendedores set na_corrida = p_na_corrida
  where id = p_vendedor_id
    and (current_user_has_role('financeiro') or current_user_role() = 'diretor');
$$;

-- Pedidos que só existem na Sanco (ex.: foram direto pelo ERP e não têm PDF/vendedor
-- no faturamento): o financeiro cadastra o número e a rotina api/escala-sync
-- acompanha a situação no CD pra eles aparecerem na TV. Encerrada = sai da TV.
create table if not exists pedidos_sanco (
  id uuid primary key default gen_random_uuid(),
  numero_pedido_cd text not null unique check (numero_pedido_cd ~ '^[0-9]{1,15}$'),
  vendedor text,
  cliente text,
  situacao text, -- texto do CD (ex.: "Ag embarque")
  etapa text not null default 'enviado_sanco'
    check (etapa in ('enviado_sanco', 'em_separacao', 'preparando_embarque', 'devolucao', 'encerrada')),
  desde timestamptz not null default now(), -- desde quando está nesta etapa
  volumes integer check (volumes is null or volumes > 0),
  atualizado_em timestamptz,
  created_at timestamptz not null default now()
);

alter table pedidos_sanco enable row level security;

drop policy if exists "escritorio_all_pedidos_sanco" on pedidos_sanco;
create policy "escritorio_all_pedidos_sanco" on pedidos_sanco for all
  using (current_user_has_role('faturista') or current_user_has_role('financeiro') or current_user_role() = 'diretor')
  with check (current_user_has_role('faturista') or current_user_has_role('financeiro') or current_user_role() = 'diretor');

-- Iniciais do cliente ("Mário Silva Comércio Ltda" -> "M. S. C."): ignora
-- ltda/me/epp/eireli/sa e ligações (de, da, do, e), no máximo 4 palavras.
create or replace function iniciais_cliente(p_nome text)
returns text
language sql immutable
as $$
  select coalesce(nullif(string_agg(upper(left(w, 1)) || '.', ' ' order by n), ''), '—')
  from (
    select w, n
    from regexp_split_to_table(trim(coalesce(p_nome, '')), '\s+') with ordinality as t(w, n)
    where w ~ '[[:alnum:]]'
      and lower(w) !~ '^(ltda\.?|me|epp|eireli|s/?a|s\.a\.?|de|da|do|das|dos|e)$'
    order by n
    limit 4
  ) x
$$;

create or replace function painel_tv()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  with
  ref as (
    select
      (now() at time zone 'America/Sao_Paulo')::date as hoje,
      date_trunc('month', now() at time zone 'America/Sao_Paulo')::date as inicio
  ),
  validas as (
    select i.vendedor_id, i.valor, i.data_emissao
    from invoices i, ref
    where i.excluida = false
      and i.afeta_faturamento = true
      and i.tipo_operacao <> 'Cancelada'
      and upper(i.tipo_operacao) not in ('TRANSFERÊNCIA', 'TRANSFERENCIA')
      and i.data_emissao between ref.inicio and ref.hoje
  ),
  meta as (
    select coalesce(
      (select m.valor_meta from metas m, ref
        where m.filial_id is null
          and m.mes = extract(month from ref.hoje) and m.ano = extract(year from ref.hoje)
        limit 1),
      (select sum(m.valor_meta) from metas m, ref
        where m.filial_id is not null
          and m.mes = extract(month from ref.hoje) and m.ano = extract(year from ref.hoje)),
      0
    ) as valor
  ),
  vend as (
    select
      v.id,
      v.nome,
      v.foto_path,
      v.na_corrida,
      mp.valor_meta as meta_pessoal,
      coalesce(sum(n.valor) filter (where n.data_emissao = ref.hoje), 0) as faturado_hoje,
      coalesce(sum(n.valor), 0) as faturado_mes,
      (select count(*) from pedidos pd
        where pd.vendedor_id = v.id and pd.status <> 'cancelado'
          and (pd.created_at at time zone 'America/Sao_Paulo')::date = ref.hoje) as pedidos_hoje,
      (select count(*) from pedidos pd
        where pd.vendedor_id = v.id and pd.status <> 'cancelado'
          and (pd.created_at at time zone 'America/Sao_Paulo')::date >= ref.inicio) as pedidos_mes
    from vendedores v
    cross join ref
    left join validas n on n.vendedor_id = v.id
    left join metas_pessoais mp on mp.vendedor_id = v.id
      and mp.mes = extract(month from ref.hoje) and mp.ano = extract(year from ref.hoje)
    where v.ativo
    group by v.id, v.nome, v.foto_path, v.na_corrida, mp.valor_meta, ref.hoje, ref.inicio
  ),
  etapas as (
    select coalesce(jsonb_object_agg(t.etapa, t.qtd), '{}'::jsonb) as j
    from (select etapa, count(*) as qtd from pedidos where status = 'pendente' group by etapa) t
  ),
  quadro as (
    select coalesce(jsonb_agg(
      to_jsonb(r) || (case when current_user_role()::text = 'tv' then
        jsonb_build_object(
          'cliente', case when r.sanco and r.cliente = 'Pedido da Sanco' then r.cliente else iniciais_cliente(r.cliente) end,
          'motivo', null)
        else '{}'::jsonb end)
      order by r.desde), '[]'::jsonb) as j
    from (
      (select
        pd.numero, pd.cliente, v.nome as vendedor, pd.status, pd.etapa, pd.pre_venda,
        pd.devolvido_motivo as motivo,
        pd.created_at as criado_em,
        -- desde quando está nesta etapa/situação: último evento que mexeu nisso
        -- (aprovação do financeiro e pré-venda não mudam a etapa)
        coalesce(
          (select max(pe.created_at) from pedido_eventos pe
            where pe.pedido_id = pd.id
              and pe.tipo in ('enviado', 'reenviado', 'devolvido', 'faturado',
                              'processo_iniciado', 'enviado_sanco', 'separacao_iniciada', 'preparando_embarque')),
          pd.created_at
        ) as desde,
        false as sanco,
        pd.numero_nf as nf,
        pd.volumes
      from pedidos pd
      join vendedores v on v.id = pd.vendedor_id
      cross join ref
      where pd.status in ('pendente', 'devolvido')
         or (pd.status = 'faturado'
             and (pd.faturado_em at time zone 'America/Sao_Paulo')::date = ref.hoje)
      order by pd.created_at
      limit 300)
      union all
      select
        ps.numero_pedido_cd::bigint,
        coalesce(nullif(trim(ps.cliente), ''), 'Pedido da Sanco'),
        coalesce(nullif(trim(ps.vendedor), ''), 'Sanco'),
        case when ps.etapa = 'devolucao' then 'devolvido' else 'pendente' end,
        case when ps.etapa = 'devolucao' then 'enviado_sanco' else ps.etapa end,
        false,
        case when ps.etapa = 'devolucao' then 'Devolução na Sanco' end,
        ps.created_at,
        ps.desde,
        true,
        null::text,
        ps.volumes
      from pedidos_sanco ps
      where ps.etapa <> 'encerrada'
        and not exists (
          select 1 from pedidos p
          where p.numero_pedido_cd = ps.numero_pedido_cd and p.status <> 'cancelado'
        )
    ) r
  )
  select case
    when current_user_has_role('financeiro') or current_user_role() = 'diretor' or current_user_role()::text = 'tv' then
      jsonb_build_object(
        'hoje', (select hoje from ref),
        'meta_mes', (select valor from meta),
        'faturado_hoje', (select coalesce(sum(valor), 0) from validas, ref where data_emissao = ref.hoje),
        'faturado_mes', (select coalesce(sum(valor), 0) from validas),
        'vendedores', (
          select coalesce(
            jsonb_agg(to_jsonb(x) order by x.pedidos_hoje desc, x.faturado_hoje desc, x.nome),
            '[]'::jsonb)
          from vend x
        ),
        'etapas', (select j from etapas),
        'devolvidos', (select count(*) from pedidos where status = 'devolvido'),
        'faturados_hoje', (
          select count(*) from pedidos, ref
          where status = 'faturado'
            and (faturado_em at time zone 'America/Sao_Paulo')::date = ref.hoje
        ),
        'pedidos', (select j from quadro)
      )
    else null
  end;
$$;

-- ============================================================
-- 6) Dados iniciais (seed) — extraídos da planilha "novo modelo
--    faturamento 2026.xlsx"
-- ============================================================
insert into vendedores (nome) values
  ('Paulo'), ('Vinicius'), ('João Sousa'), ('João Gomes'), ('Wendel'),
  ('Sarah'), ('Jhon'), ('Felipe'), ('Jonathan'), ('Bianca')
on conflict (nome) do nothing;

-- Vendedor "combo": João Sousa + João Gomes vendendo juntos. percentual_comissao
-- próprio fica 0 — a comissão dele é 100% redistribuída pela tabela
-- comissao_parcerias (dashboard_comissoes cuida da divisão automaticamente).
insert into vendedores (nome, percentual_comissao) values ('JJ', 0)
on conflict (nome) do nothing;

-- Quem aparece na Corrida dos Cavalinhos da TV (ajustável em "Fotos da TV").
update vendedores set na_corrida = true
where nome in ('Felipe', 'Vinicius', 'João Sousa', 'João Gomes', 'Wendel', 'Jhon', 'Jonathan', 'Luiz');

insert into comissao_parcerias (vendedor_id, beneficiario_id, percentual)
select jj.id, gomes.id, 0.6
from vendedores jj, vendedores gomes
where jj.nome = 'JJ' and gomes.nome = 'João Gomes'
on conflict (vendedor_id, beneficiario_id) do update set percentual = excluded.percentual;

insert into comissao_parcerias (vendedor_id, beneficiario_id, percentual)
select jj.id, sousa.id, 1.0
from vendedores jj, vendedores sousa
where jj.nome = 'JJ' and sousa.nome = 'João Sousa'
on conflict (vendedor_id, beneficiario_id) do update set percentual = excluded.percentual;

-- Filiais reais da empresa (nome + CNPJ). O CNPJ é usado para auto-detectar
-- a filial a partir do emit/CNPJ do XML da NF-e. Adicione mais pelo Table
-- Editor do Supabase se abrir uma filial nova.
insert into filiais (nome, cnpj) values
  ('Matriz', '05502390000111'),
  ('Filial SP', '05502390000383'),
  ('Filial SC', '05502390000200')
on conflict (nome) do nothing;

insert into tipos_operacao (nome) values
  ('Saída'), ('Comodato'), ('Armazém'), ('Transferência'), ('Cancelada'),
  ('Locação'), ('Retorno Locação'), ('Importação'), ('Devolução'),
  ('Devolução de Compra'), ('Garantia'), ('Brinde'), ('Demo'),
  ('Demonstração'), ('Complementar'), ('Serviço'), ('Entrada para Conserto'),
  ('Inutilizada')
on conflict (nome) do nothing;

insert into meios_pagamento (nome) values
  ('PIX'), ('PIX Parcelado'), ('Cartão Rede'), ('Boleto'), ('Pagarme')
on conflict (nome) do nothing;

-- ============================================================
-- Pronto. Próximos passos (fora do SQL Editor):
--   1. Authentication → Users → criar 1 usuário Faturista e 1 Diretor.
--   2. Rodar o INSERT abaixo (troque os e-mails) para vincular o papel:
--
--   insert into profiles (id, full_name, role)
--   select id, 'Nome do Faturista', 'faturista' from auth.users where email = 'faturista@empresa.com';
--
--   insert into profiles (id, full_name, role)
--   select id, 'Nome do Diretor', 'diretor' from auth.users where email = 'diretor@empresa.com';
--
--   3. Database → Replication → habilitar Realtime na tabela invoices.
--   4. Project Settings → API → copiar URL e anon key para o .env local.
-- ============================================================

-- ============================================================
-- Logística: acompanhamento da entrega do pedido faturado até o cliente.
-- Um registro em `entregas` por pedido faturado (criado quando o pedido é
-- faturado); a logística preenche transportadora/rastreio, anota dia a dia a
-- previsão de chegada e os problemas da carga (`entrega_registros`) e, no fim,
-- marca entregue e finaliza o ciclo.
-- Tudo passa por funções (security definer) com checagem de papel: logística
-- e diretor. As tabelas ficam fechadas (RLS ligada, sem policy).
-- ============================================================

create table if not exists entregas (
  id uuid primary key default gen_random_uuid(),
  pedido_id uuid not null unique references pedidos(id) on delete cascade,
  status text not null default 'aguardando_despacho'
    check (status in ('aguardando_despacho', 'em_transito', 'entregue', 'finalizado')),
  transportadora text,
  codigo_rastreio text,
  previsao_chegada date, -- sempre a última informada no diário
  ocorrencia boolean not null default false, -- problema com a carga em aberto
  despachado_em timestamptz,
  entregue_em timestamptz,
  recebido_por text,
  finalizado_em timestamptz,
  finalizado_por uuid references profiles(id),
  created_at timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

create index if not exists entregas_status_idx on entregas (status);

create table if not exists entrega_registros (
  id uuid primary key default gen_random_uuid(),
  entrega_id uuid not null references entregas(id) on delete cascade,
  tipo text not null
    check (tipo in ('despacho', 'previsao', 'ocorrencia', 'ocorrencia_resolvida', 'observacao', 'entrega', 'finalizacao')),
  texto text,
  previsao date,
  por uuid references profiles(id),
  created_at timestamptz not null default now()
);

create index if not exists entrega_registros_entrega_idx on entrega_registros (entrega_id, created_at);

alter table entregas enable row level security;
alter table entrega_registros enable row level security;

-- Pedido faturado -> nasce a entrega (aguardando despacho).
create or replace function pedidos_cria_entrega() returns trigger
language plpgsql security definer
set search_path = public
as $$
begin
  insert into entregas (pedido_id) values (new.id) on conflict (pedido_id) do nothing;
  return new;
end;
$$;

drop trigger if exists pedidos_cria_entrega_trg on pedidos;
create trigger pedidos_cria_entrega_trg
  after update of status on pedidos
  for each row
  when (new.status = 'faturado' and old.status is distinct from 'faturado')
  execute function pedidos_cria_entrega();

create or replace function logistica_autorizada() returns boolean
language sql stable security definer
set search_path = public
as $$
  select current_user_has_role('logistica') or current_user_role() = 'diretor'
$$;

-- Lista das entregas com tudo que a logística precisa ver: pedido (CRM),
-- vendedor, volumes, NF (número digitado no faturamento e, se a nota já foi
-- anexada, valor/emissão/UF dela) e o último aviso do diário. Finalizadas só dos
-- últimos 30 dias.
create or replace function logistica_entregas()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select case when logistica_autorizada() then
    coalesce((
      select jsonb_agg(to_jsonb(x) order by x.faturado_em desc nulls last)
      from (
        select
          e.id, e.status, e.transportadora, e.codigo_rastreio, e.previsao_chegada, e.ocorrencia,
          e.despachado_em, e.entregue_em, e.recebido_por, e.finalizado_em, e.created_at,
          p.id as pedido_id, p.numero as pedido_numero, p.cliente, v.nome as vendedor,
          p.origem, p.volumes, p.numero_nf, p.faturado_em, p.id_externo, p.observacao,
          inv.valor as nf_valor, inv.data_emissao as nf_emissao, inv.estado as nf_estado,
          (select r.texto from entrega_registros r
            where r.entrega_id = e.id and r.tipo = 'ocorrencia'
            order by r.created_at desc limit 1) as ultima_ocorrencia,
          (select r.created_at from entrega_registros r
            where r.entrega_id = e.id order by r.created_at desc limit 1) as ultimo_registro_em
        from entregas e
        join pedidos p on p.id = e.pedido_id
        join vendedores v on v.id = p.vendedor_id
        left join lateral (
          select i.valor, i.data_emissao, i.estado
          from invoices i
          where i.numero_nf = p.numero_nf and i.excluida = false
          order by i.data_emissao desc
          limit 1
        ) inv on true
        where e.status <> 'finalizado' or e.finalizado_em > now() - interval '30 days'
      ) x
    ), '[]'::jsonb)
  else null end;
$$;

-- Linha do tempo da entrega: eventos do pedido (CRM -> faturamento -> Sanco ->
-- faturado) e o diário da logística, em ordem.
create or replace function logistica_historico(p_entrega_id uuid)
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select case when logistica_autorizada() then
    coalesce((
      select jsonb_agg(to_jsonb(h) order by h.quando)
      from (
        select pe.created_at as quando, 'pedido'::text as origem, pe.tipo, pe.motivo as texto,
               null::date as previsao, pr.full_name as por
        from entregas e
        join pedido_eventos pe on pe.pedido_id = e.pedido_id
        left join profiles pr on pr.id = pe.por
        where e.id = p_entrega_id
        union all
        select r.created_at, 'entrega', r.tipo, r.texto, r.previsao, pr.full_name
        from entrega_registros r
        left join profiles pr on pr.id = r.por
        where r.entrega_id = p_entrega_id
      ) h
    ), '[]'::jsonb)
  else null end;
$$;

-- Despacho: define/atualiza transportadora, rastreio e previsão; passa a "em trânsito".
create or replace function entrega_despachar(
  p_entrega_id uuid, p_transportadora text, p_rastreio text, p_previsao date
) returns void
language plpgsql security definer
set search_path = public
as $$
declare
  atual entregas%rowtype;
begin
  if not logistica_autorizada() then raise exception 'Sem permissão.'; end if;
  if coalesce(trim(p_transportadora), '') = '' then raise exception 'Informe a transportadora.'; end if;
  select * into atual from entregas where id = p_entrega_id for update;
  if not found then raise exception 'Entrega não encontrada.'; end if;
  if atual.status not in ('aguardando_despacho', 'em_transito') then
    raise exception 'Essa entrega já foi entregue.';
  end if;
  update entregas set
    transportadora = trim(p_transportadora),
    codigo_rastreio = nullif(trim(coalesce(p_rastreio, '')), ''),
    previsao_chegada = coalesce(p_previsao, previsao_chegada),
    status = 'em_transito',
    despachado_em = coalesce(despachado_em, now()),
    atualizado_em = now()
  where id = p_entrega_id;
  insert into entrega_registros (entrega_id, tipo, texto, previsao, por)
    values (p_entrega_id,
            case when atual.status = 'aguardando_despacho' then 'despacho' else 'observacao' end,
            case when atual.status = 'aguardando_despacho' then 'Despachado com ' else 'Dados do transporte atualizados: ' end
              || trim(p_transportadora)
              || coalesce(' · rastreio ' || nullif(trim(coalesce(p_rastreio, '')), ''), ''),
            p_previsao, auth.uid());
end;
$$;

-- Diário: previsão de chegada, problema na carga (e sua resolução) ou observação.
create or replace function entrega_registrar(
  p_entrega_id uuid, p_tipo text, p_texto text, p_previsao date
) returns void
language plpgsql security definer
set search_path = public
as $$
declare
  atual entregas%rowtype;
begin
  if not logistica_autorizada() then raise exception 'Sem permissão.'; end if;
  if p_tipo not in ('previsao', 'ocorrencia', 'ocorrencia_resolvida', 'observacao') then
    raise exception 'Tipo de registro inválido.';
  end if;
  if p_tipo = 'previsao' and p_previsao is null then raise exception 'Informe a nova previsão de chegada.'; end if;
  if p_tipo in ('ocorrencia', 'observacao') and coalesce(trim(p_texto), '') = '' then
    raise exception 'Descreva o que aconteceu.';
  end if;
  select * into atual from entregas where id = p_entrega_id for update;
  if not found then raise exception 'Entrega não encontrada.'; end if;
  if atual.status = 'finalizado' then raise exception 'Ciclo já finalizado.'; end if;
  update entregas set
    previsao_chegada = coalesce(p_previsao, previsao_chegada),
    ocorrencia = case p_tipo when 'ocorrencia' then true when 'ocorrencia_resolvida' then false else ocorrencia end,
    atualizado_em = now()
  where id = p_entrega_id;
  insert into entrega_registros (entrega_id, tipo, texto, previsao, por)
    values (p_entrega_id, p_tipo, nullif(trim(coalesce(p_texto, '')), ''), p_previsao, auth.uid());
end;
$$;

-- Chegada no cliente.
create or replace function entrega_entregar(
  p_entrega_id uuid, p_entregue_em timestamptz, p_recebido_por text, p_texto text
) returns void
language plpgsql security definer
set search_path = public
as $$
declare
  atual entregas%rowtype;
begin
  if not logistica_autorizada() then raise exception 'Sem permissão.'; end if;
  select * into atual from entregas where id = p_entrega_id for update;
  if not found then raise exception 'Entrega não encontrada.'; end if;
  if atual.status <> 'em_transito' then
    raise exception 'Só dá pra marcar como entregue o que já foi despachado.';
  end if;
  update entregas set
    status = 'entregue',
    entregue_em = coalesce(p_entregue_em, now()),
    recebido_por = nullif(trim(coalesce(p_recebido_por, '')), ''),
    ocorrencia = false,
    atualizado_em = now()
  where id = p_entrega_id;
  insert into entrega_registros (entrega_id, tipo, texto, por)
    values (p_entrega_id, 'entrega',
            nullif(trim(coalesce(p_texto, '')), ''), auth.uid());
end;
$$;

-- Fecha o ciclo.
create or replace function entrega_finalizar(p_entrega_id uuid)
returns void
language plpgsql security definer
set search_path = public
as $$
declare
  atual entregas%rowtype;
begin
  if not logistica_autorizada() then raise exception 'Sem permissão.'; end if;
  select * into atual from entregas where id = p_entrega_id for update;
  if not found then raise exception 'Entrega não encontrada.'; end if;
  if atual.status <> 'entregue' then
    raise exception 'Marque como entregue antes de finalizar o ciclo.';
  end if;
  update entregas set status = 'finalizado', finalizado_em = now(), finalizado_por = auth.uid(), atualizado_em = now()
  where id = p_entrega_id;
  insert into entrega_registros (entrega_id, tipo, por) values (p_entrega_id, 'finalizacao', auth.uid());
end;
$$;

revoke all on function logistica_autorizada() from public, anon;
revoke all on function logistica_entregas() from public, anon;
revoke all on function logistica_historico(uuid) from public, anon;
revoke all on function entrega_despachar(uuid, text, text, date) from public, anon;
revoke all on function entrega_registrar(uuid, text, text, date) from public, anon;
revoke all on function entrega_entregar(uuid, timestamptz, text, text) from public, anon;
revoke all on function entrega_finalizar(uuid) from public, anon;
grant execute on function logistica_entregas() to authenticated;
grant execute on function logistica_historico(uuid) to authenticated;
grant execute on function entrega_despachar(uuid, text, text, date) to authenticated;
grant execute on function entrega_registrar(uuid, text, text, date) to authenticated;
grant execute on function entrega_entregar(uuid, timestamptz, text, text) to authenticated;
grant execute on function entrega_finalizar(uuid) to authenticated;

-- ============================================================
-- Logística: a NF-e (XML) do pedido faturado, pra logística ver a chave de
-- acesso, baixar o XML e aproveitar a transportadora e os volumes que a nota
-- já traz. Casa o pedido com a nota pelo número da NF digitado no faturamento.
-- ============================================================

create or replace function logistica_nfe(p_entrega_id uuid)
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select case when logistica_autorizada() then (
    select to_jsonb(n)
    from (
      select i.numero_nf, i.valor, i.data_emissao, i.estado, i.cliente,
             i.xml_chave_acesso as chave, i.xml_raw
      from entregas e
      join pedidos p on p.id = e.pedido_id
      join invoices i on i.numero_nf = p.numero_nf and i.excluida = false
      where e.id = p_entrega_id
      order by i.data_emissao desc
      limit 1
    ) n
  ) else null end;
$$;

revoke all on function logistica_nfe(uuid) from public, anon;
grant execute on function logistica_nfe(uuid) to authenticated;

-- ============================================================
-- Logística: anexos (foto/PDF do comprovante de entrega ou da carga com problema,
-- opcionais) e download do orçamento do vendedor (o PDF do pedido).
-- Os anexos ficam no bucket privado "entregas", em "{entrega_id}/{arquivo}"; a
-- logística lê o PDF do pedido (bucket "pedidos") só das entregas dela.
-- ============================================================

alter table entrega_registros add column if not exists arquivo_path text;
alter table entrega_registros add column if not exists arquivo_nome text;

insert into storage.buckets (id, name, public)
values ('entregas', 'entregas', false)
on conflict (id) do nothing;

drop policy if exists "logistica_all_entregas_anexos" on storage.objects;
create policy "logistica_all_entregas_anexos" on storage.objects for all
  using (
    bucket_id = 'entregas'
    and (current_user_has_role('logistica') or current_user_role() = 'diretor')
  )
  with check (
    bucket_id = 'entregas'
    and (current_user_has_role('logistica') or current_user_role() = 'diretor')
  );

create or replace function logistica_le_pedido_arquivo(p_path text)
returns boolean
language sql stable security definer
set search_path = public
as $$
  select (current_user_has_role('logistica') or current_user_role() = 'diretor')
    and exists (
      select 1 from pedidos p join entregas e on e.pedido_id = p.id
      where p.arquivo_path = p_path
    )
$$;

revoke all on function logistica_le_pedido_arquivo(text) from public, anon;
grant execute on function logistica_le_pedido_arquivo(text) to authenticated;

drop policy if exists "logistica_select_pedidos_arquivos" on storage.objects;
create policy "logistica_select_pedidos_arquivos" on storage.objects for select
  using (bucket_id = 'pedidos' and logistica_le_pedido_arquivo(name));

-- Assinaturas novas (com anexo opcional): as antigas saem.
drop function if exists entrega_registrar(uuid, text, text, date);
drop function if exists entrega_entregar(uuid, timestamptz, text, text);

create or replace function logistica_entregas()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select case when logistica_autorizada() then
    coalesce((
      select jsonb_agg(to_jsonb(x) order by x.faturado_em desc nulls last)
      from (
        select
          e.id, e.status, e.transportadora, e.codigo_rastreio, e.previsao_chegada, e.ocorrencia,
          e.despachado_em, e.entregue_em, e.recebido_por, e.finalizado_em, e.created_at,
          p.id as pedido_id, p.numero as pedido_numero, p.cliente, v.nome as vendedor,
          p.origem, p.volumes, p.numero_nf, p.faturado_em, p.id_externo, p.observacao,
          p.arquivo_path, p.arquivo_nome,
          inv.valor as nf_valor, inv.data_emissao as nf_emissao, inv.estado as nf_estado,
          (select r.texto from entrega_registros r
            where r.entrega_id = e.id and r.tipo = 'ocorrencia'
            order by r.created_at desc limit 1) as ultima_ocorrencia,
          (select r.created_at from entrega_registros r
            where r.entrega_id = e.id order by r.created_at desc limit 1) as ultimo_registro_em
        from entregas e
        join pedidos p on p.id = e.pedido_id
        join vendedores v on v.id = p.vendedor_id
        left join lateral (
          select i.valor, i.data_emissao, i.estado
          from invoices i
          where i.numero_nf = p.numero_nf and i.excluida = false
          order by i.data_emissao desc
          limit 1
        ) inv on true
        where e.status <> 'finalizado' or e.finalizado_em > now() - interval '30 days'
      ) x
    ), '[]'::jsonb)
  else null end;
$$;

create or replace function logistica_historico(p_entrega_id uuid)
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select case when logistica_autorizada() then
    coalesce((
      select jsonb_agg(to_jsonb(h) order by h.quando)
      from (
        select pe.created_at as quando, 'pedido'::text as origem, pe.tipo, pe.motivo as texto,
               null::date as previsao, pr.full_name as por,
               null::text as arquivo_path, null::text as arquivo_nome
        from entregas e
        join pedido_eventos pe on pe.pedido_id = e.pedido_id
        left join profiles pr on pr.id = pe.por
        where e.id = p_entrega_id
        union all
        select r.created_at, 'entrega', r.tipo, r.texto, r.previsao, pr.full_name, r.arquivo_path, r.arquivo_nome
        from entrega_registros r
        left join profiles pr on pr.id = r.por
        where r.entrega_id = p_entrega_id
      ) h
    ), '[]'::jsonb)
  else null end;
$$;

create or replace function entrega_registrar(
  p_entrega_id uuid, p_tipo text, p_texto text, p_previsao date,
  p_arquivo_path text default null, p_arquivo_nome text default null
) returns void
language plpgsql security definer
set search_path = public
as $$
declare
  atual entregas%rowtype;
begin
  if not logistica_autorizada() then raise exception 'Sem permissão.'; end if;
  if p_tipo not in ('previsao', 'ocorrencia', 'ocorrencia_resolvida', 'observacao') then
    raise exception 'Tipo de registro inválido.';
  end if;
  if p_tipo = 'previsao' and p_previsao is null then raise exception 'Informe a nova previsão de chegada.'; end if;
  if p_tipo in ('ocorrencia', 'observacao') and coalesce(trim(p_texto), '') = '' and p_arquivo_path is null then
    raise exception 'Descreva o que aconteceu.';
  end if;
  select * into atual from entregas where id = p_entrega_id for update;
  if not found then raise exception 'Entrega não encontrada.'; end if;
  if atual.status = 'finalizado' then raise exception 'Ciclo já finalizado.'; end if;
  update entregas set
    previsao_chegada = coalesce(p_previsao, previsao_chegada),
    ocorrencia = case p_tipo when 'ocorrencia' then true when 'ocorrencia_resolvida' then false else ocorrencia end,
    atualizado_em = now()
  where id = p_entrega_id;
  insert into entrega_registros (entrega_id, tipo, texto, previsao, por, arquivo_path, arquivo_nome)
    values (p_entrega_id, p_tipo, nullif(trim(coalesce(p_texto, '')), ''), p_previsao, auth.uid(), p_arquivo_path, p_arquivo_nome);
end;
$$;

create or replace function entrega_entregar(
  p_entrega_id uuid, p_entregue_em timestamptz, p_recebido_por text, p_texto text,
  p_arquivo_path text default null, p_arquivo_nome text default null
) returns void
language plpgsql security definer
set search_path = public
as $$
declare
  atual entregas%rowtype;
begin
  if not logistica_autorizada() then raise exception 'Sem permissão.'; end if;
  select * into atual from entregas where id = p_entrega_id for update;
  if not found then raise exception 'Entrega não encontrada.'; end if;
  if atual.status <> 'em_transito' then
    raise exception 'Só dá pra marcar como entregue o que já foi despachado.';
  end if;
  update entregas set
    status = 'entregue',
    entregue_em = coalesce(p_entregue_em, now()),
    recebido_por = nullif(trim(coalesce(p_recebido_por, '')), ''),
    ocorrencia = false,
    atualizado_em = now()
  where id = p_entrega_id;
  insert into entrega_registros (entrega_id, tipo, texto, por, arquivo_path, arquivo_nome)
    values (p_entrega_id, 'entrega',
            nullif(trim(coalesce(p_texto, '')), ''), auth.uid(), p_arquivo_path, p_arquivo_nome);
end;
$$;


revoke all on function entrega_registrar(uuid, text, text, date, text, text) from public, anon;
revoke all on function entrega_entregar(uuid, timestamptz, text, text, text, text) from public, anon;
grant execute on function entrega_registrar(uuid, text, text, date, text, text) to authenticated;
grant execute on function entrega_entregar(uuid, timestamptz, text, text, text, text) to authenticated;

-- ============================================================
-- Logística: carta de correção (CC-e) da NF-e. A carta é emitida no ERP/Sefaz; aqui a
-- logística registra o que foi corrigido e anexa o arquivo (PDF ou XML) à entrega,
-- quantas vezes precisar. Entra no diário como tipo "carta_correcao".
-- ============================================================

alter table entrega_registros drop constraint if exists entrega_registros_tipo_check;
alter table entrega_registros add constraint entrega_registros_tipo_check
  check (tipo in ('despacho', 'previsao', 'ocorrencia', 'ocorrencia_resolvida', 'observacao', 'entrega', 'finalizacao', 'carta_correcao'));

create or replace function logistica_entregas()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select case when logistica_autorizada() then
    coalesce((
      select jsonb_agg(to_jsonb(x) order by x.faturado_em desc nulls last)
      from (
        select
          e.id, e.status, e.transportadora, e.codigo_rastreio, e.previsao_chegada, e.ocorrencia,
          e.despachado_em, e.entregue_em, e.recebido_por, e.finalizado_em, e.created_at,
          p.id as pedido_id, p.numero as pedido_numero, p.cliente, v.nome as vendedor,
          p.origem, p.volumes, p.numero_nf, p.faturado_em, p.id_externo, p.observacao,
          p.arquivo_path, p.arquivo_nome,
          inv.valor as nf_valor, inv.data_emissao as nf_emissao, inv.estado as nf_estado,
          (select r.texto from entrega_registros r
            where r.entrega_id = e.id and r.tipo = 'ocorrencia'
            order by r.created_at desc limit 1) as ultima_ocorrencia,
          (select r.created_at from entrega_registros r
            where r.entrega_id = e.id order by r.created_at desc limit 1) as ultimo_registro_em,
          (select count(*) from entrega_registros r
            where r.entrega_id = e.id and r.tipo = 'carta_correcao')::int as cartas_correcao
        from entregas e
        join pedidos p on p.id = e.pedido_id
        join vendedores v on v.id = p.vendedor_id
        left join lateral (
          select i.valor, i.data_emissao, i.estado
          from invoices i
          where i.numero_nf = p.numero_nf and i.excluida = false
          order by i.data_emissao desc
          limit 1
        ) inv on true
        where e.status <> 'finalizado' or e.finalizado_em > now() - interval '30 days'
      ) x
    ), '[]'::jsonb)
  else null end;
$$;

create or replace function entrega_registrar(
  p_entrega_id uuid, p_tipo text, p_texto text, p_previsao date,
  p_arquivo_path text default null, p_arquivo_nome text default null
) returns void
language plpgsql security definer
set search_path = public
as $$
declare
  atual entregas%rowtype;
begin
  if not logistica_autorizada() then raise exception 'Sem permissão.'; end if;
  if p_tipo not in ('previsao', 'ocorrencia', 'ocorrencia_resolvida', 'observacao', 'carta_correcao') then
    raise exception 'Tipo de registro inválido.';
  end if;
  if p_tipo = 'previsao' and p_previsao is null then raise exception 'Informe a nova previsão de chegada.'; end if;
  if p_tipo in ('ocorrencia', 'observacao') and coalesce(trim(p_texto), '') = '' and p_arquivo_path is null then
    raise exception 'Descreva o que aconteceu.';
  end if;
  if p_tipo = 'carta_correcao' and coalesce(trim(p_texto), '') = '' and p_arquivo_path is null then
    raise exception 'Descreva o que foi corrigido ou anexe a carta de correção.';
  end if;
  select * into atual from entregas where id = p_entrega_id for update;
  if not found then raise exception 'Entrega não encontrada.'; end if;
  if atual.status = 'finalizado' then raise exception 'Ciclo já finalizado.'; end if;
  update entregas set
    previsao_chegada = coalesce(p_previsao, previsao_chegada),
    ocorrencia = case p_tipo when 'ocorrencia' then true when 'ocorrencia_resolvida' then false else ocorrencia end,
    atualizado_em = now()
  where id = p_entrega_id;
  insert into entrega_registros (entrega_id, tipo, texto, previsao, por, arquivo_path, arquivo_nome)
    values (p_entrega_id, p_tipo, nullif(trim(coalesce(p_texto, '')), ''), p_previsao, auth.uid(), p_arquivo_path, p_arquivo_nome);
end;
$$;


-- ============================================================
-- Logística: retirada pelo cliente na MCI. Em vez de despachar com transportadora, a
-- logística registra quem retirou, quando e (opcional) a foto ou o comprovante. A
-- entrega vai direto para "entregue"; falta só finalizar o ciclo.
-- ============================================================

alter table entregas add column if not exists tipo_entrega text not null default 'transportadora'
  check (tipo_entrega in ('transportadora', 'retirada'));

alter table entrega_registros drop constraint if exists entrega_registros_tipo_check;
alter table entrega_registros add constraint entrega_registros_tipo_check
  check (tipo in ('despacho', 'previsao', 'ocorrencia', 'ocorrencia_resolvida', 'observacao', 'entrega', 'finalizacao', 'carta_correcao', 'retirada'));

create or replace function logistica_entregas()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select case when logistica_autorizada() then
    coalesce((
      select jsonb_agg(to_jsonb(x) order by x.faturado_em desc nulls last)
      from (
        select
          e.id, e.status, e.tipo_entrega, e.transportadora, e.codigo_rastreio, e.previsao_chegada, e.ocorrencia,
          e.despachado_em, e.entregue_em, e.recebido_por, e.finalizado_em, e.created_at,
          p.id as pedido_id, p.numero as pedido_numero, p.cliente, v.nome as vendedor,
          p.origem, p.volumes, p.numero_nf, p.faturado_em, p.id_externo, p.observacao,
          p.arquivo_path, p.arquivo_nome,
          inv.valor as nf_valor, inv.data_emissao as nf_emissao, inv.estado as nf_estado,
          (select r.texto from entrega_registros r
            where r.entrega_id = e.id and r.tipo = 'ocorrencia'
            order by r.created_at desc limit 1) as ultima_ocorrencia,
          (select r.created_at from entrega_registros r
            where r.entrega_id = e.id order by r.created_at desc limit 1) as ultimo_registro_em,
          (select count(*) from entrega_registros r
            where r.entrega_id = e.id and r.tipo = 'carta_correcao')::int as cartas_correcao
        from entregas e
        join pedidos p on p.id = e.pedido_id
        join vendedores v on v.id = p.vendedor_id
        left join lateral (
          select i.valor, i.data_emissao, i.estado
          from invoices i
          where i.numero_nf = p.numero_nf and i.excluida = false
          order by i.data_emissao desc
          limit 1
        ) inv on true
        where e.status <> 'finalizado' or e.finalizado_em > now() - interval '30 days'
      ) x
    ), '[]'::jsonb)
  else null end;
$$;

create or replace function entrega_retirada(
  p_entrega_id uuid, p_retirado_em timestamptz, p_retirado_por text, p_texto text,
  p_arquivo_path text default null, p_arquivo_nome text default null
) returns void
language plpgsql security definer
set search_path = public
as $$
declare
  atual entregas%rowtype;
begin
  if not logistica_autorizada() then raise exception 'Sem permissão.'; end if;
  if coalesce(trim(p_retirado_por), '') = '' then raise exception 'Informe quem retirou.'; end if;
  select * into atual from entregas where id = p_entrega_id for update;
  if not found then raise exception 'Entrega não encontrada.'; end if;
  if atual.status not in ('aguardando_despacho', 'em_transito') then
    raise exception 'Essa entrega já foi entregue.';
  end if;
  update entregas set
    tipo_entrega = 'retirada',
    status = 'entregue',
    entregue_em = coalesce(p_retirado_em, now()),
    recebido_por = trim(p_retirado_por),
    ocorrencia = false,
    atualizado_em = now()
  where id = p_entrega_id;
  insert into entrega_registros (entrega_id, tipo, texto, por, arquivo_path, arquivo_nome)
    values (p_entrega_id, 'retirada',
            'Retirado por ' || trim(p_retirado_por) || coalesce(' · ' || nullif(trim(coalesce(p_texto, '')), ''), ''),
            auth.uid(), p_arquivo_path, p_arquivo_nome);
end;
$$;

revoke all on function entrega_retirada(uuid, timestamptz, text, text, text, text) from public, anon;
grant execute on function entrega_retirada(uuid, timestamptz, text, text, text, text) to authenticated;

-- ============================================================
-- Logística: acompanha o pedido desde o envio para o faturamento. A entrega passa a
-- nascer quando o pedido é enviado (status 'aguardando_faturamento') e, ao faturar,
-- vai para 'aguardando_despacho'. Pedidos cancelados saem da lista. Pedidos que já
-- estão na fila do faturamento ganham a entrega agora.
-- ============================================================

alter table entregas drop constraint if exists entregas_status_check;
alter table entregas add constraint entregas_status_check
  check (status in ('aguardando_faturamento', 'aguardando_despacho', 'em_transito', 'entregue', 'finalizado'));

-- Pedido enviado -> nasce a entrega (aguardando faturamento).
create or replace function pedidos_cria_entrega() returns trigger
language plpgsql security definer
set search_path = public
as $$
begin
  insert into entregas (pedido_id, status)
    values (new.id, case when new.status = 'faturado' then 'aguardando_despacho' else 'aguardando_faturamento' end)
    on conflict (pedido_id) do nothing;
  return new;
end;
$$;

drop trigger if exists pedidos_cria_entrega_trg on pedidos;
create trigger pedidos_cria_entrega_trg
  after insert on pedidos
  for each row
  execute function pedidos_cria_entrega();

-- Pedido faturado -> a entrega segue para "aguardando despacho" (cria se não existir).
create or replace function pedidos_fatura_entrega() returns trigger
language plpgsql security definer
set search_path = public
as $$
begin
  insert into entregas (pedido_id, status) values (new.id, 'aguardando_despacho')
    on conflict (pedido_id) do update
      set status = 'aguardando_despacho', atualizado_em = now()
      where entregas.status = 'aguardando_faturamento';
  return new;
end;
$$;

drop trigger if exists pedidos_fatura_entrega_trg on pedidos;
create trigger pedidos_fatura_entrega_trg
  after update of status on pedidos
  for each row
  when (new.status = 'faturado' and old.status is distinct from 'faturado')
  execute function pedidos_fatura_entrega();

create or replace function logistica_entregas()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select case when logistica_autorizada() then
    coalesce((
      select jsonb_agg(to_jsonb(x) order by coalesce(x.faturado_em, x.pedido_criado_em) desc nulls last)
      from (
        select
          e.id, e.status, e.tipo_entrega, e.transportadora, e.codigo_rastreio, e.previsao_chegada, e.ocorrencia,
          e.despachado_em, e.entregue_em, e.recebido_por, e.finalizado_em, e.created_at,
          p.id as pedido_id, p.numero as pedido_numero, p.cliente, v.nome as vendedor,
          p.origem, p.volumes, p.numero_nf, p.faturado_em, p.id_externo, p.observacao,
          p.arquivo_path, p.arquivo_nome,
          p.status as pedido_status, p.etapa as pedido_etapa, p.created_at as pedido_criado_em,
          inv.valor as nf_valor, inv.data_emissao as nf_emissao, inv.estado as nf_estado,
          (select r.texto from entrega_registros r
            where r.entrega_id = e.id and r.tipo = 'ocorrencia'
            order by r.created_at desc limit 1) as ultima_ocorrencia,
          (select r.created_at from entrega_registros r
            where r.entrega_id = e.id order by r.created_at desc limit 1) as ultimo_registro_em,
          (select count(*) from entrega_registros r
            where r.entrega_id = e.id and r.tipo = 'carta_correcao')::int as cartas_correcao
        from entregas e
        join pedidos p on p.id = e.pedido_id
        join vendedores v on v.id = p.vendedor_id
        left join lateral (
          select i.valor, i.data_emissao, i.estado
          from invoices i
          where i.numero_nf = p.numero_nf and i.excluida = false
          order by i.data_emissao desc
          limit 1
        ) inv on true
        where p.status <> 'cancelado'
          and (e.status <> 'finalizado' or e.finalizado_em > now() - interval '30 days')
      ) x
    ), '[]'::jsonb)
  else null end;
$$;

-- Despachar e registrar retirada só depois do faturamento.
create or replace function entrega_despachar(
  p_entrega_id uuid, p_transportadora text, p_rastreio text, p_previsao date
) returns void
language plpgsql security definer
set search_path = public
as $$
declare
  atual entregas%rowtype;
begin
  if not logistica_autorizada() then raise exception 'Sem permissão.'; end if;
  if coalesce(trim(p_transportadora), '') = '' then raise exception 'Informe a transportadora.'; end if;
  select * into atual from entregas where id = p_entrega_id for update;
  if not found then raise exception 'Entrega não encontrada.'; end if;
  if atual.status = 'aguardando_faturamento' then
    raise exception 'O pedido ainda não foi faturado.';
  end if;
  if atual.status not in ('aguardando_despacho', 'em_transito') then
    raise exception 'Essa entrega já foi entregue.';
  end if;
  update entregas set
    transportadora = trim(p_transportadora),
    codigo_rastreio = nullif(trim(coalesce(p_rastreio, '')), ''),
    previsao_chegada = coalesce(p_previsao, previsao_chegada),
    status = 'em_transito',
    despachado_em = coalesce(despachado_em, now()),
    atualizado_em = now()
  where id = p_entrega_id;
  insert into entrega_registros (entrega_id, tipo, texto, previsao, por)
    values (p_entrega_id,
            case when atual.status = 'aguardando_despacho' then 'despacho' else 'observacao' end,
            case when atual.status = 'aguardando_despacho' then 'Despachado com ' else 'Dados do transporte atualizados: ' end
              || trim(p_transportadora)
              || coalesce(' · rastreio ' || nullif(trim(coalesce(p_rastreio, '')), ''), ''),
            p_previsao, auth.uid());
end;
$$;

create or replace function entrega_retirada(
  p_entrega_id uuid, p_retirado_em timestamptz, p_retirado_por text, p_texto text,
  p_arquivo_path text default null, p_arquivo_nome text default null
) returns void
language plpgsql security definer
set search_path = public
as $$
declare
  atual entregas%rowtype;
begin
  if not logistica_autorizada() then raise exception 'Sem permissão.'; end if;
  if coalesce(trim(p_retirado_por), '') = '' then raise exception 'Informe quem retirou.'; end if;
  select * into atual from entregas where id = p_entrega_id for update;
  if not found then raise exception 'Entrega não encontrada.'; end if;
  if atual.status = 'aguardando_faturamento' then
    raise exception 'O pedido ainda não foi faturado.';
  end if;
  if atual.status not in ('aguardando_despacho', 'em_transito') then
    raise exception 'Essa entrega já foi entregue.';
  end if;
  update entregas set
    tipo_entrega = 'retirada',
    status = 'entregue',
    entregue_em = coalesce(p_retirado_em, now()),
    recebido_por = trim(p_retirado_por),
    ocorrencia = false,
    atualizado_em = now()
  where id = p_entrega_id;
  insert into entrega_registros (entrega_id, tipo, texto, por, arquivo_path, arquivo_nome)
    values (p_entrega_id, 'retirada',
            'Retirado por ' || trim(p_retirado_por) || coalesce(' · ' || nullif(trim(coalesce(p_texto, '')), ''), ''),
            auth.uid(), p_arquivo_path, p_arquivo_nome);
end;
$$;

-- Pedidos que já estão na fila do faturamento (e ainda não têm entrega) passam a aparecer.
insert into entregas (pedido_id, status, created_at)
select id, 'aguardando_faturamento', created_at
from pedidos
where status in ('pendente', 'devolvido')
on conflict (pedido_id) do nothing;

-- ============================================================
-- Logística: cada pessoa pode fixar os pedidos que quer acompanhar de perto e esconder
-- os que não interessam. A marca é pessoal (por usuário), então uma pessoa esconder um
-- pedido não o tira da tela dos colegas.
-- ============================================================

create table if not exists entrega_marcas (
  user_id uuid not null references profiles(id) on delete cascade,
  entrega_id uuid not null references entregas(id) on delete cascade,
  marca text not null check (marca in ('fixada', 'oculta')),
  created_at timestamptz not null default now(),
  primary key (user_id, entrega_id)
);

alter table entrega_marcas enable row level security;

-- p_marca = 'fixada' | 'oculta'; null limpa a marca.
create or replace function entrega_marcar(p_entrega_id uuid, p_marca text)
returns void
language plpgsql security definer
set search_path = public
as $$
begin
  if not logistica_autorizada() then raise exception 'Sem permissão.'; end if;
  if p_marca is null then
    delete from entrega_marcas where user_id = auth.uid() and entrega_id = p_entrega_id;
    return;
  end if;
  if p_marca not in ('fixada', 'oculta') then raise exception 'Marca inválida.'; end if;
  if not exists (select 1 from entregas where id = p_entrega_id) then raise exception 'Entrega não encontrada.'; end if;
  insert into entrega_marcas (user_id, entrega_id, marca) values (auth.uid(), p_entrega_id, p_marca)
    on conflict (user_id, entrega_id) do update set marca = excluded.marca, created_at = now();
end;
$$;

create or replace function logistica_entregas()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select case when logistica_autorizada() then
    coalesce((
      select jsonb_agg(to_jsonb(x) order by coalesce(x.faturado_em, x.pedido_criado_em) desc nulls last)
      from (
        select
          e.id, e.status, e.tipo_entrega, e.transportadora, e.codigo_rastreio, e.previsao_chegada, e.ocorrencia,
          e.despachado_em, e.entregue_em, e.recebido_por, e.finalizado_em, e.created_at,
          p.id as pedido_id, p.numero as pedido_numero, p.cliente, v.nome as vendedor,
          p.origem, p.volumes, p.numero_nf, p.faturado_em, p.id_externo, p.observacao,
          p.arquivo_path, p.arquivo_nome,
          p.status as pedido_status, p.etapa as pedido_etapa, p.created_at as pedido_criado_em,
          inv.valor as nf_valor, inv.data_emissao as nf_emissao, inv.estado as nf_estado,
          (select r.texto from entrega_registros r
            where r.entrega_id = e.id and r.tipo = 'ocorrencia'
            order by r.created_at desc limit 1) as ultima_ocorrencia,
          (select r.created_at from entrega_registros r
            where r.entrega_id = e.id order by r.created_at desc limit 1) as ultimo_registro_em,
          (select count(*) from entrega_registros r
            where r.entrega_id = e.id and r.tipo = 'carta_correcao')::int as cartas_correcao,
          (select m.marca from entrega_marcas m
            where m.entrega_id = e.id and m.user_id = auth.uid()) as marca
        from entregas e
        join pedidos p on p.id = e.pedido_id
        join vendedores v on v.id = p.vendedor_id
        left join lateral (
          select i.valor, i.data_emissao, i.estado
          from invoices i
          where i.numero_nf = p.numero_nf and i.excluida = false
          order by i.data_emissao desc
          limit 1
        ) inv on true
        where p.status <> 'cancelado'
          and (e.status <> 'finalizado' or e.finalizado_em > now() - interval '30 days')
      ) x
    ), '[]'::jsonb)
  else null end;
$$;

revoke all on function entrega_marcar(uuid, text) from public, anon;
grant execute on function entrega_marcar(uuid, text) to authenticated;

-- ============================================================
-- Separação pela logística (pedidos de SP e CE)
-- ============================================================
-- Fora de SC quem separa é a própria MCI. Quando o faturista inicia a separação
-- (etapa 'em_separacao'), o pedido cai para a logística, que informa os números de série
-- (opcional, um por linha) e a quantidade de volumes. Só depois disso o faturista consegue
-- marcar o pedido como faturado. SC não muda (a Sanco separa).
-- ============================================================

alter table pedidos add column if not exists numeros_serie text;
alter table pedidos add column if not exists separacao_concluida_em timestamptz;
alter table pedidos add column if not exists separacao_concluida_por uuid references profiles(id);

alter table pedido_eventos drop constraint if exists pedido_eventos_tipo_check;
alter table pedido_eventos add constraint pedido_eventos_tipo_check
  check (tipo in ('enviado', 'aprovado', 'devolvido', 'reenviado', 'faturado', 'cancelado',
                  'processo_iniciado', 'enviado_sanco', 'separacao_iniciada', 'preparando_embarque',
                  'pre_venda_marcada', 'pre_venda_desmarcada', 'separacao_concluida'));

-- pedidos_guard: (1) a gravação da separação pela logística passa direto (só a função
-- separacao_concluir liga o app.separacao_logistica); (2) SP/CE só fatura com a separação concluída.
create or replace function pedidos_guard() returns trigger
language plpgsql security definer
set search_path = public
as $$
declare
  faturista boolean := current_user_has_role('faturista');
  -- Sincronização com o CD (escala_avancar_etapa): só o backend, sem usuário logado.
  sync_cd boolean := coalesce(current_setting('app.escala_sync', true), '') = 'on' and auth.uid() is null;
  escritorio boolean := current_user_has_role('faturista') or current_user_has_role('financeiro') or sync_cd;
  separacao boolean := coalesce(current_setting('app.separacao_logistica', true), '') = 'on' and auth.uid() is not null;
begin
  if old.status in ('faturado', 'cancelado') then
    raise exception 'Pedido % já está % e não pode mais ser alterado.', old.numero, old.status;
  end if;

  if separacao then
    return new;
  end if;

  if new.vendedor_id <> old.vendedor_id or new.created_by <> old.created_by
     or new.created_at <> old.created_at or new.numero <> old.numero then
    raise exception 'Campos de origem do pedido não podem ser alterados.';
  end if;

  if not escritorio then
    -- vendedor: só reenvia (devolvido -> pendente) ou cancela (devolvido -> cancelado)
    if old.status <> 'devolvido' or new.status not in ('pendente', 'cancelado') then
      raise exception 'Este pedido só pode ser alterado pelo vendedor depois de devolvido.';
    end if;
    if new.faturado_em is distinct from old.faturado_em or new.faturado_por is distinct from old.faturado_por then
      raise exception 'Vendedor não pode marcar pedido como faturado.';
    end if;
    new.etapa := 'enviado';
    new.aprovado_financeiro := false;
    new.aprovado_em := null;
    new.aprovado_por := null;
    if new.status = 'pendente' then
      if new.origem is null then
        raise exception 'Informe a origem do pedido (SC, SP ou CE) para reenviar.';
      end if;
      new.revisao := old.revisao + 1;
      new.devolvido_motivo := null;
      new.devolvido_em := null;
      new.devolvido_por := null;
    end if;
  else
    if old.status = 'devolvido' then
      raise exception 'Pedido devolvido: aguardando o vendedor corrigir e reenviar.';
    end if;
    if new.status not in ('pendente', 'devolvido', 'faturado') then
      raise exception 'Transição de status inválida.';
    end if;
    if new.origem is distinct from old.origem and old.etapa not in ('enviado', 'em_processo') then
      raise exception 'A origem não pode mais ser alterada: o pedido já foi encaminhado para separação.';
    end if;

    if new.status = 'faturado' then
      if not faturista then
        raise exception 'Só o faturista pode marcar o pedido como faturado.';
      end if;
      if new.origem in ('SP', 'CE') and new.separacao_concluida_em is null then
        raise exception 'A logística ainda não concluiu a separação deste pedido (número de série e volumes).';
      end if;
      new.etapa := 'faturado';
    elsif new.status = 'devolvido' then
      if old.etapa not in ('enviado', 'em_processo') then
        raise exception 'O pedido já foi encaminhado para separação e não pode mais ser devolvido.';
      end if;
      new.etapa := 'enviado';
      new.devolvido_em := now();
      new.devolvido_por := auth.uid();
      new.aprovado_financeiro := false;
      new.aprovado_em := null;
      new.aprovado_por := null;
    elsif new.etapa is distinct from old.etapa then
      if not (faturista or sync_cd) then
        raise exception 'Só o faturista pode avançar as etapas do pedido.';
      end if;
      if new.origem is null then
        raise exception 'Informe a origem do pedido (SC, SP ou CE) antes de avançar.';
      end if;
      if not (
        (old.etapa = 'enviado' and new.etapa = 'em_processo')
        or (old.etapa = 'em_processo' and new.origem = 'SC' and new.etapa = 'enviado_sanco')
        or (old.etapa = 'em_processo' and new.origem in ('SP', 'CE') and new.etapa = 'em_separacao')
        or (old.etapa = 'enviado_sanco' and new.origem = 'SC' and new.etapa = 'em_separacao')
        or (old.etapa = 'em_separacao' and new.origem = 'SC' and new.etapa = 'preparando_embarque')
      ) then
        raise exception 'Etapa inválida para este pedido (de % para %, origem %).', old.etapa, new.etapa, new.origem;
      end if;
    end if;
  end if;

  return new;
end;
$$;

-- pedidos_log: registra no histórico quando a logística conclui a separação.
create or replace function pedidos_log() returns trigger
language plpgsql security definer
set search_path = public
as $$
begin
  if tg_op = 'INSERT' then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'enviado', new.created_by, new.revisao);
    return new;
  end if;

  if new.status = 'devolvido' and old.status <> 'devolvido' then
    insert into pedido_eventos (pedido_id, tipo, motivo, por, revisao)
      values (new.id, 'devolvido', new.devolvido_motivo, new.devolvido_por, new.revisao);
  elsif old.status = 'devolvido' and new.status = 'pendente' then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'reenviado', auth.uid(), new.revisao);
  elsif new.status = 'cancelado' and old.status <> 'cancelado' then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'cancelado', auth.uid(), new.revisao);
  elsif new.status = 'faturado' and old.status <> 'faturado' then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'faturado', new.faturado_por, new.revisao);
  end if;

  if new.status = 'pendente' and new.etapa is distinct from old.etapa then
    insert into pedido_eventos (pedido_id, tipo, por, revisao)
      values (
        new.id,
        case new.etapa
          when 'em_processo' then 'processo_iniciado'
          when 'enviado_sanco' then 'enviado_sanco'
          when 'preparando_embarque' then 'preparando_embarque'
          else 'separacao_iniciada'
        end,
        auth.uid(),
        new.revisao
      );
  end if;

  if new.aprovado_financeiro and not old.aprovado_financeiro then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'aprovado', new.aprovado_por, new.revisao);
  end if;

  if new.pre_venda and not old.pre_venda then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'pre_venda_marcada', auth.uid(), new.revisao);
  elsif old.pre_venda and not new.pre_venda then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'pre_venda_desmarcada', auth.uid(), new.revisao);
  end if;

  if new.separacao_concluida_em is not null and old.separacao_concluida_em is null then
    insert into pedido_eventos (pedido_id, tipo, por, revisao)
      values (new.id, 'separacao_concluida', new.separacao_concluida_por, new.revisao);
  end if;

  return new;
end;
$$;

-- A logística informa números de série (opcional, um por linha) e volumes. Pode corrigir os
-- valores enquanto o pedido não for faturado.
create or replace function separacao_concluir(p_pedido_id uuid, p_numeros_serie text, p_volumes integer)
returns void
language plpgsql security definer
set search_path = public
as $$
declare
  ped pedidos%rowtype;
begin
  if not logistica_autorizada() then raise exception 'Sem permissão.'; end if;

  select * into ped from pedidos where id = p_pedido_id for update;
  if not found then raise exception 'Pedido não encontrado.'; end if;
  if ped.status <> 'pendente' then raise exception 'O pedido não está mais em andamento.'; end if;
  if ped.origem is null or ped.origem not in ('SP', 'CE') then
    raise exception 'Só pedidos de SP e CE passam pela separação da logística.';
  end if;
  if ped.etapa <> 'em_separacao' then
    raise exception 'O faturamento ainda não liberou este pedido para separação.';
  end if;
  if p_volumes is null or p_volumes < 1 then raise exception 'Informe a quantidade de volumes.'; end if;

  perform set_config('app.separacao_logistica', 'on', true);
  update pedidos set
    numeros_serie = nullif(btrim(coalesce(p_numeros_serie, '')), ''),
    volumes = p_volumes,
    separacao_concluida_em = coalesce(separacao_concluida_em, now()),
    separacao_concluida_por = coalesce(separacao_concluida_por, auth.uid())
  where id = p_pedido_id;
end;
$$;

revoke all on function separacao_concluir(uuid, text, integer) from public, anon;
grant execute on function separacao_concluir(uuid, text, integer) to authenticated;

-- logistica_entregas: cada linha também leva os números de série e a data da separação.
create or replace function logistica_entregas()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select case when logistica_autorizada() then
    coalesce((
      select jsonb_agg(to_jsonb(x) order by coalesce(x.faturado_em, x.pedido_criado_em) desc nulls last)
      from (
        select
          e.id, e.status, e.tipo_entrega, e.transportadora, e.codigo_rastreio, e.previsao_chegada, e.ocorrencia,
          e.despachado_em, e.entregue_em, e.recebido_por, e.finalizado_em, e.created_at,
          p.id as pedido_id, p.numero as pedido_numero, p.cliente, v.nome as vendedor,
          p.origem, p.volumes, p.numero_nf, p.faturado_em, p.id_externo, p.observacao,
          p.arquivo_path, p.arquivo_nome,
          p.status as pedido_status, p.etapa as pedido_etapa, p.created_at as pedido_criado_em,
          p.numeros_serie, p.separacao_concluida_em,
          inv.valor as nf_valor, inv.data_emissao as nf_emissao, inv.estado as nf_estado,
          (select r.texto from entrega_registros r
            where r.entrega_id = e.id and r.tipo = 'ocorrencia'
            order by r.created_at desc limit 1) as ultima_ocorrencia,
          (select r.created_at from entrega_registros r
            where r.entrega_id = e.id order by r.created_at desc limit 1) as ultimo_registro_em,
          (select count(*) from entrega_registros r
            where r.entrega_id = e.id and r.tipo = 'carta_correcao')::int as cartas_correcao,
          (select m.marca from entrega_marcas m
            where m.entrega_id = e.id and m.user_id = auth.uid()) as marca
        from entregas e
        join pedidos p on p.id = e.pedido_id
        join vendedores v on v.id = p.vendedor_id
        left join lateral (
          select i.valor, i.data_emissao, i.estado
          from invoices i
          where i.numero_nf = p.numero_nf and i.excluida = false
          order by i.data_emissao desc
          limit 1
        ) inv on true
        where p.status <> 'cancelado'
          and (e.status <> 'finalizado' or e.finalizado_em > now() - interval '30 days')
      ) x
    ), '[]'::jsonb)
  else null end;
$$;

-- ============================================================
-- NF de serviço
-- ============================================================
-- O faturista marca o pedido como "NF de serviço": ele vai direto para São Paulo
-- (origem SP, sem Sanco), dispensa a separação da logística (número de série e volumes)
-- e fica fora da lista de entregas, porque não há mercadoria a despachar. Só dá para marcar
-- antes de o pedido ir para separação. Requer a migração 0079.
-- ============================================================

alter table pedidos add column if not exists nf_servico boolean not null default false;

alter table pedido_eventos drop constraint if exists pedido_eventos_tipo_check;
alter table pedido_eventos add constraint pedido_eventos_tipo_check
  check (tipo in ('enviado', 'aprovado', 'devolvido', 'reenviado', 'faturado', 'cancelado',
                  'processo_iniciado', 'enviado_sanco', 'separacao_iniciada', 'preparando_embarque',
                  'pre_venda_marcada', 'pre_venda_desmarcada', 'separacao_concluida',
                  'nf_servico_marcada', 'nf_servico_desmarcada'));

create or replace function pedidos_guard() returns trigger
language plpgsql security definer
set search_path = public
as $$
declare
  faturista boolean := current_user_has_role('faturista');
  -- Sincronização com o CD (escala_avancar_etapa): só o backend, sem usuário logado.
  sync_cd boolean := coalesce(current_setting('app.escala_sync', true), '') = 'on' and auth.uid() is null;
  escritorio boolean := current_user_has_role('faturista') or current_user_has_role('financeiro') or sync_cd;
  separacao boolean := coalesce(current_setting('app.separacao_logistica', true), '') = 'on' and auth.uid() is not null;
begin
  if old.status in ('faturado', 'cancelado') then
    raise exception 'Pedido % já está % e não pode mais ser alterado.', old.numero, old.status;
  end if;

  if separacao then
    return new;
  end if;

  -- NF de serviço: só o faturista marca/desmarca, antes de o pedido ir para separação.
  -- Marcar leva o pedido para SP (origem) e dispensa a separação da logística.
  if new.nf_servico is distinct from old.nf_servico then
    if not faturista then
      raise exception 'Só o faturista pode marcar o pedido como NF de serviço.';
    end if;
    if old.etapa not in ('enviado', 'em_processo') then
      raise exception 'A NF de serviço só pode ser marcada antes de o pedido ir para separação.';
    end if;
    if new.nf_servico then
      new.origem := 'SP';
    end if;
  end if;

  if new.vendedor_id <> old.vendedor_id or new.created_by <> old.created_by
     or new.created_at <> old.created_at or new.numero <> old.numero then
    raise exception 'Campos de origem do pedido não podem ser alterados.';
  end if;

  if not escritorio then
    -- vendedor: só reenvia (devolvido -> pendente) ou cancela (devolvido -> cancelado)
    if old.status <> 'devolvido' or new.status not in ('pendente', 'cancelado') then
      raise exception 'Este pedido só pode ser alterado pelo vendedor depois de devolvido.';
    end if;
    if new.faturado_em is distinct from old.faturado_em or new.faturado_por is distinct from old.faturado_por then
      raise exception 'Vendedor não pode marcar pedido como faturado.';
    end if;
    new.etapa := 'enviado';
    new.aprovado_financeiro := false;
    new.aprovado_em := null;
    new.aprovado_por := null;
    if new.status = 'pendente' then
      if new.origem is null then
        raise exception 'Informe a origem do pedido (SC, SP ou CE) para reenviar.';
      end if;
      new.revisao := old.revisao + 1;
      new.devolvido_motivo := null;
      new.devolvido_em := null;
      new.devolvido_por := null;
    end if;
  else
    if old.status = 'devolvido' then
      raise exception 'Pedido devolvido: aguardando o vendedor corrigir e reenviar.';
    end if;
    if new.status not in ('pendente', 'devolvido', 'faturado') then
      raise exception 'Transição de status inválida.';
    end if;
    if new.origem is distinct from old.origem and old.etapa not in ('enviado', 'em_processo') then
      raise exception 'A origem não pode mais ser alterada: o pedido já foi encaminhado para separação.';
    end if;

    if new.status = 'faturado' then
      if not faturista then
        raise exception 'Só o faturista pode marcar o pedido como faturado.';
      end if;
      if new.origem in ('SP', 'CE') and new.separacao_concluida_em is null and not new.nf_servico then
        raise exception 'A logística ainda não concluiu a separação deste pedido (número de série e volumes).';
      end if;
      new.etapa := 'faturado';
    elsif new.status = 'devolvido' then
      if old.etapa not in ('enviado', 'em_processo') then
        raise exception 'O pedido já foi encaminhado para separação e não pode mais ser devolvido.';
      end if;
      new.etapa := 'enviado';
      new.devolvido_em := now();
      new.devolvido_por := auth.uid();
      new.aprovado_financeiro := false;
      new.aprovado_em := null;
      new.aprovado_por := null;
    elsif new.etapa is distinct from old.etapa then
      if not (faturista or sync_cd) then
        raise exception 'Só o faturista pode avançar as etapas do pedido.';
      end if;
      if new.nf_servico then
        raise exception 'Pedido de NF de serviço não passa pela separação: fature direto.';
      end if;
      if new.origem is null then
        raise exception 'Informe a origem do pedido (SC, SP ou CE) antes de avançar.';
      end if;
      if not (
        (old.etapa = 'enviado' and new.etapa = 'em_processo')
        or (old.etapa = 'em_processo' and new.origem = 'SC' and new.etapa = 'enviado_sanco')
        or (old.etapa = 'em_processo' and new.origem in ('SP', 'CE') and new.etapa = 'em_separacao')
        or (old.etapa = 'enviado_sanco' and new.origem = 'SC' and new.etapa = 'em_separacao')
        or (old.etapa = 'em_separacao' and new.origem = 'SC' and new.etapa = 'preparando_embarque')
      ) then
        raise exception 'Etapa inválida para este pedido (de % para %, origem %).', old.etapa, new.etapa, new.origem;
      end if;
    end if;
  end if;

  return new;
end;
$$;

create or replace function pedidos_log() returns trigger
language plpgsql security definer
set search_path = public
as $$
begin
  if tg_op = 'INSERT' then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'enviado', new.created_by, new.revisao);
    return new;
  end if;

  if new.status = 'devolvido' and old.status <> 'devolvido' then
    insert into pedido_eventos (pedido_id, tipo, motivo, por, revisao)
      values (new.id, 'devolvido', new.devolvido_motivo, new.devolvido_por, new.revisao);
  elsif old.status = 'devolvido' and new.status = 'pendente' then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'reenviado', auth.uid(), new.revisao);
  elsif new.status = 'cancelado' and old.status <> 'cancelado' then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'cancelado', auth.uid(), new.revisao);
  elsif new.status = 'faturado' and old.status <> 'faturado' then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'faturado', new.faturado_por, new.revisao);
  end if;

  if new.status = 'pendente' and new.etapa is distinct from old.etapa then
    insert into pedido_eventos (pedido_id, tipo, por, revisao)
      values (
        new.id,
        case new.etapa
          when 'em_processo' then 'processo_iniciado'
          when 'enviado_sanco' then 'enviado_sanco'
          when 'preparando_embarque' then 'preparando_embarque'
          else 'separacao_iniciada'
        end,
        auth.uid(),
        new.revisao
      );
  end if;

  if new.aprovado_financeiro and not old.aprovado_financeiro then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'aprovado', new.aprovado_por, new.revisao);
  end if;

  if new.pre_venda and not old.pre_venda then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'pre_venda_marcada', auth.uid(), new.revisao);
  elsif old.pre_venda and not new.pre_venda then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'pre_venda_desmarcada', auth.uid(), new.revisao);
  end if;

  if new.nf_servico and not old.nf_servico then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'nf_servico_marcada', auth.uid(), new.revisao);
  elsif old.nf_servico and not new.nf_servico then
    insert into pedido_eventos (pedido_id, tipo, por, revisao) values (new.id, 'nf_servico_desmarcada', auth.uid(), new.revisao);
  end if;

  if new.separacao_concluida_em is not null and old.separacao_concluida_em is null then
    insert into pedido_eventos (pedido_id, tipo, por, revisao)
      values (new.id, 'separacao_concluida', new.separacao_concluida_por, new.revisao);
  end if;

  return new;
end;
$$;

create or replace function logistica_entregas()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select case when logistica_autorizada() then
    coalesce((
      select jsonb_agg(to_jsonb(x) order by coalesce(x.faturado_em, x.pedido_criado_em) desc nulls last)
      from (
        select
          e.id, e.status, e.tipo_entrega, e.transportadora, e.codigo_rastreio, e.previsao_chegada, e.ocorrencia,
          e.despachado_em, e.entregue_em, e.recebido_por, e.finalizado_em, e.created_at,
          p.id as pedido_id, p.numero as pedido_numero, p.cliente, v.nome as vendedor,
          p.origem, p.volumes, p.numero_nf, p.faturado_em, p.id_externo, p.observacao,
          p.arquivo_path, p.arquivo_nome,
          p.status as pedido_status, p.etapa as pedido_etapa, p.created_at as pedido_criado_em,
          p.numeros_serie, p.separacao_concluida_em,
          inv.valor as nf_valor, inv.data_emissao as nf_emissao, inv.estado as nf_estado,
          (select r.texto from entrega_registros r
            where r.entrega_id = e.id and r.tipo = 'ocorrencia'
            order by r.created_at desc limit 1) as ultima_ocorrencia,
          (select r.created_at from entrega_registros r
            where r.entrega_id = e.id order by r.created_at desc limit 1) as ultimo_registro_em,
          (select count(*) from entrega_registros r
            where r.entrega_id = e.id and r.tipo = 'carta_correcao')::int as cartas_correcao,
          (select m.marca from entrega_marcas m
            where m.entrega_id = e.id and m.user_id = auth.uid()) as marca
        from entregas e
        join pedidos p on p.id = e.pedido_id
        join vendedores v on v.id = p.vendedor_id
        left join lateral (
          select i.valor, i.data_emissao, i.estado
          from invoices i
          where i.numero_nf = p.numero_nf and i.excluida = false
          order by i.data_emissao desc
          limit 1
        ) inv on true
        where p.status <> 'cancelado'
          and not p.nf_servico
          and (e.status <> 'finalizado' or e.finalizado_em > now() - interval '30 days')
      ) x
    ), '[]'::jsonb)
  else null end;
$$;

-- ============================================================
-- Separação de CE feita pelo próprio faturista
-- ============================================================
-- Em SP a logística informa números de série e volumes (migração 0079). Em CE quem faz essa
-- parte é o faturista, então a função separacao_concluir passa a aceitar o faturista nos
-- pedidos de CE. Pedido de SP continua só com a logística; NF de serviço não passa por aqui.
-- Requer as migrações 0079 e 0080.
-- ============================================================

create or replace function separacao_concluir(p_pedido_id uuid, p_numeros_serie text, p_volumes integer)
returns void
language plpgsql security definer
set search_path = public
as $$
declare
  ped pedidos%rowtype;
begin
  if not (logistica_autorizada() or current_user_has_role('faturista')) then
    raise exception 'Sem permissão.';
  end if;

  select * into ped from pedidos where id = p_pedido_id for update;
  if not found then raise exception 'Pedido não encontrado.'; end if;
  if ped.status <> 'pendente' then raise exception 'O pedido não está mais em andamento.'; end if;
  if ped.nf_servico then
    raise exception 'Pedido de NF de serviço não passa pela separação.';
  end if;
  if ped.origem is null or ped.origem not in ('SP', 'CE') then
    raise exception 'Só pedidos de SP e CE passam pela separação.';
  end if;
  -- SP: a logística separa. CE: o faturista (a logística também pode, se precisar ajudar).
  if ped.origem = 'SP' and not logistica_autorizada() then
    raise exception 'Pedido de SP: o número de série e os volumes são informados pela logística.';
  end if;
  if ped.etapa <> 'em_separacao' then
    raise exception 'O pedido ainda não foi liberado para separação.';
  end if;
  if p_volumes is null or p_volumes < 1 then raise exception 'Informe a quantidade de volumes.'; end if;

  perform set_config('app.separacao_logistica', 'on', true);
  update pedidos set
    numeros_serie = nullif(btrim(coalesce(p_numeros_serie, '')), ''),
    volumes = p_volumes,
    separacao_concluida_em = coalesce(separacao_concluida_em, now()),
    separacao_concluida_por = coalesce(separacao_concluida_por, auth.uid())
  where id = p_pedido_id;
end;
$$;

revoke all on function separacao_concluir(uuid, text, integer) from public, anon;
grant execute on function separacao_concluir(uuid, text, integer) to authenticated;

-- ============================================================
-- Modo TV: de onde o pedido saiu e o status da série/volumes
-- ============================================================
-- Cada cartão do painel passa a levar a origem (SC/SP/CE), se é NF de serviço e, para SP, se a
-- logística ainda precisa informar número de série e volumetria (serie_pendente) ou já informou
-- (serie_ok). Requer as migrações 0079 e 0080.
-- ============================================================

create or replace function painel_tv()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  with
  ref as (
    select
      (now() at time zone 'America/Sao_Paulo')::date as hoje,
      date_trunc('month', now() at time zone 'America/Sao_Paulo')::date as inicio
  ),
  validas as (
    select i.vendedor_id, i.valor, i.data_emissao
    from invoices i, ref
    where i.excluida = false
      and i.afeta_faturamento = true
      and i.tipo_operacao <> 'Cancelada'
      and upper(i.tipo_operacao) not in ('TRANSFERÊNCIA', 'TRANSFERENCIA')
      and i.data_emissao between ref.inicio and ref.hoje
  ),
  meta as (
    select coalesce(
      (select m.valor_meta from metas m, ref
        where m.filial_id is null
          and m.mes = extract(month from ref.hoje) and m.ano = extract(year from ref.hoje)
        limit 1),
      (select sum(m.valor_meta) from metas m, ref
        where m.filial_id is not null
          and m.mes = extract(month from ref.hoje) and m.ano = extract(year from ref.hoje)),
      0
    ) as valor
  ),
  vend as (
    select
      v.id,
      v.nome,
      v.foto_path,
      v.na_corrida,
      mp.valor_meta as meta_pessoal,
      coalesce(sum(n.valor) filter (where n.data_emissao = ref.hoje), 0) as faturado_hoje,
      coalesce(sum(n.valor), 0) as faturado_mes,
      (select count(*) from pedidos pd
        where pd.vendedor_id = v.id and pd.status <> 'cancelado'
          and (pd.created_at at time zone 'America/Sao_Paulo')::date = ref.hoje) as pedidos_hoje,
      (select count(*) from pedidos pd
        where pd.vendedor_id = v.id and pd.status <> 'cancelado'
          and (pd.created_at at time zone 'America/Sao_Paulo')::date >= ref.inicio) as pedidos_mes
    from vendedores v
    cross join ref
    left join validas n on n.vendedor_id = v.id
    left join metas_pessoais mp on mp.vendedor_id = v.id
      and mp.mes = extract(month from ref.hoje) and mp.ano = extract(year from ref.hoje)
    where v.ativo
    group by v.id, v.nome, v.foto_path, v.na_corrida, mp.valor_meta, ref.hoje, ref.inicio
  ),
  etapas as (
    select coalesce(jsonb_object_agg(t.etapa, t.qtd), '{}'::jsonb) as j
    from (select etapa, count(*) as qtd from pedidos where status = 'pendente' group by etapa) t
  ),
  quadro as (
    select coalesce(jsonb_agg(
      to_jsonb(r) || (case when current_user_role()::text = 'tv' then
        jsonb_build_object(
          'cliente', case when r.sanco and r.cliente = 'Pedido da Sanco' then r.cliente else iniciais_cliente(r.cliente) end,
          'motivo', null)
        else '{}'::jsonb end)
      order by r.desde), '[]'::jsonb) as j
    from (
      (select
        pd.numero, pd.cliente, v.nome as vendedor, pd.status, pd.etapa, pd.pre_venda,
        pd.devolvido_motivo as motivo,
        pd.created_at as criado_em,
        -- desde quando está nesta etapa/situação: último evento que mexeu nisso
        -- (aprovação do financeiro e pré-venda não mudam a etapa)
        coalesce(
          (select max(pe.created_at) from pedido_eventos pe
            where pe.pedido_id = pd.id
              and pe.tipo in ('enviado', 'reenviado', 'devolvido', 'faturado',
                              'processo_iniciado', 'enviado_sanco', 'separacao_iniciada', 'preparando_embarque')),
          pd.created_at
        ) as desde,
        false as sanco,
        pd.numero_nf as nf,
        pd.volumes,
        pd.origem,
        pd.nf_servico,
        -- SP em separação sem série/volumes: a logística ainda precisa informar
        (pd.origem = 'SP' and not pd.nf_servico and pd.status = 'pendente' and pd.etapa = 'em_separacao'
          and pd.separacao_concluida_em is null) as serie_pendente,
        (pd.origem in ('SP', 'CE') and pd.separacao_concluida_em is not null) as serie_ok
      from pedidos pd
      join vendedores v on v.id = pd.vendedor_id
      cross join ref
      where pd.status in ('pendente', 'devolvido')
         or (pd.status = 'faturado'
             and (pd.faturado_em at time zone 'America/Sao_Paulo')::date = ref.hoje)
      order by pd.created_at
      limit 300)
      union all
      select
        ps.numero_pedido_cd::bigint,
        coalesce(nullif(trim(ps.cliente), ''), 'Pedido da Sanco'),
        coalesce(nullif(trim(ps.vendedor), ''), 'Sanco'),
        case when ps.etapa = 'devolucao' then 'devolvido' else 'pendente' end,
        case when ps.etapa = 'devolucao' then 'enviado_sanco' else ps.etapa end,
        false,
        case when ps.etapa = 'devolucao' then 'Devolução na Sanco' end,
        ps.created_at,
        ps.desde,
        true,
        null::text,
        ps.volumes,
        'SC'::text,
        false,
        false,
        false
      from pedidos_sanco ps
      where ps.etapa <> 'encerrada'
        and not exists (
          select 1 from pedidos p
          where p.numero_pedido_cd = ps.numero_pedido_cd and p.status <> 'cancelado'
        )
    ) r
  )
  select case
    when current_user_has_role('financeiro') or current_user_role() = 'diretor' or current_user_role()::text = 'tv' then
      jsonb_build_object(
        'hoje', (select hoje from ref),
        'meta_mes', (select valor from meta),
        'faturado_hoje', (select coalesce(sum(valor), 0) from validas, ref where data_emissao = ref.hoje),
        'faturado_mes', (select coalesce(sum(valor), 0) from validas),
        'vendedores', (
          select coalesce(
            jsonb_agg(to_jsonb(x) order by x.pedidos_hoje desc, x.faturado_hoje desc, x.nome),
            '[]'::jsonb)
          from vend x
        ),
        'etapas', (select j from etapas),
        'devolvidos', (select count(*) from pedidos where status = 'devolvido'),
        'faturados_hoje', (
          select count(*) from pedidos, ref
          where status = 'faturado'
            and (faturado_em at time zone 'America/Sao_Paulo')::date = ref.hoje
        ),
        'pedidos', (select j from quadro)
      )
    else null
  end;
$$;

-- ============================================================
-- Pedido parcial (SP): itens que faltam faturar e NFs parciais
-- ============================================================
-- A logística de SP marca o pedido como parcial e anota quais itens faltam faturar
-- (pedido_parcial). O faturista fatura a parte pronta com uma NF parcial (faturar_parcial): o
-- pedido continua em andamento, aparece na coluna "Faturados pendentes" (quadro da logística e
-- Modo TV) com as NFs já emitidas, e a parte faturada segue para despacho. Quando o restante é
-- faturado pelo fluxo normal (Marcar como Faturado), o pedido se conclui e sai da coluna.
-- Requer as migrações 0079, 0080 e 0082.
-- ============================================================

alter table pedidos add column if not exists parcial boolean not null default false;
alter table pedidos add column if not exists parcial_obs text;
alter table pedidos add column if not exists parcial_nfs text[] not null default '{}';
alter table pedidos add column if not exists parcial_faturada_em timestamptz;

alter table pedido_eventos drop constraint if exists pedido_eventos_tipo_check;
alter table pedido_eventos add constraint pedido_eventos_tipo_check
  check (tipo in ('enviado', 'aprovado', 'devolvido', 'reenviado', 'faturado', 'cancelado',
                  'processo_iniciado', 'enviado_sanco', 'separacao_iniciada', 'preparando_embarque',
                  'pre_venda_marcada', 'pre_venda_desmarcada', 'separacao_concluida',
                  'nf_servico_marcada', 'nf_servico_desmarcada',
                  'parcial_marcada', 'parcial_atualizada', 'parcial_desmarcada', 'faturado_parcial'));

-- Marca/atualiza/desmarca o pedido como parcial, com a observação dos itens que faltam faturar.
-- SP: a logística. CE: o faturista (a logística também pode). Só enquanto o pedido está em separação.
create or replace function pedido_parcial(p_pedido_id uuid, p_parcial boolean, p_obs text)
returns void
language plpgsql security definer
set search_path = public
as $$
declare
  ped pedidos%rowtype;
  obs text := nullif(btrim(coalesce(p_obs, '')), '');
begin
  if not (logistica_autorizada() or current_user_has_role('faturista')) then
    raise exception 'Sem permissão.';
  end if;

  select * into ped from pedidos where id = p_pedido_id for update;
  if not found then raise exception 'Pedido não encontrado.'; end if;
  if ped.status <> 'pendente' then raise exception 'O pedido não está mais em andamento.'; end if;
  if ped.nf_servico then raise exception 'Pedido de NF de serviço não tem faturamento parcial.'; end if;
  if ped.origem is null or ped.origem not in ('SP', 'CE') then
    raise exception 'Só pedidos de SP e CE têm faturamento parcial.';
  end if;
  if ped.origem = 'SP' and not logistica_autorizada() then
    raise exception 'Pedido de SP: o parcial é marcado pela logística.';
  end if;
  if ped.etapa <> 'em_separacao' then
    raise exception 'O pedido ainda não foi liberado para separação.';
  end if;

  perform set_config('app.separacao_logistica', 'on', true);

  if p_parcial then
    if obs is null then raise exception 'Informe quais itens faltam faturar.'; end if;
    update pedidos set parcial = true, parcial_obs = obs where id = p_pedido_id;
    insert into pedido_eventos (pedido_id, tipo, motivo, por, revisao)
      values (p_pedido_id, case when ped.parcial then 'parcial_atualizada' else 'parcial_marcada' end, obs, auth.uid(), ped.revisao);
  else
    if ped.parcial_faturada_em is not null then
      raise exception 'Este pedido já teve faturamento parcial (NF %): não dá mais para desmarcar.',
        array_to_string(ped.parcial_nfs, ', ');
    end if;
    update pedidos set parcial = false, parcial_obs = null where id = p_pedido_id;
    if ped.parcial then
      insert into pedido_eventos (pedido_id, tipo, por, revisao)
        values (p_pedido_id, 'parcial_desmarcada', auth.uid(), ped.revisao);
    end if;
  end if;
end;
$$;

revoke all on function pedido_parcial(uuid, boolean, text) from public, anon;
grant execute on function pedido_parcial(uuid, boolean, text) to authenticated;

-- Fatura a parte pronta de um pedido parcial: guarda a NF parcial, mantém o pedido em andamento
-- (coluna "Faturados pendentes") e libera a parte faturada para despacho. Pode ser repetido.
create or replace function faturar_parcial(p_pedido_id uuid, p_numero_nf text)
returns void
language plpgsql security definer
set search_path = public
as $$
declare
  ped pedidos%rowtype;
  nf text := btrim(coalesce(p_numero_nf, ''));
begin
  if not current_user_has_role('faturista') then
    raise exception 'Só o faturista pode faturar parcialmente.';
  end if;
  if nf !~ '^[0-9]{1,12}$' then raise exception 'Informe o número da NF (só números).'; end if;

  select * into ped from pedidos where id = p_pedido_id for update;
  if not found then raise exception 'Pedido não encontrado.'; end if;
  if ped.status <> 'pendente' then raise exception 'O pedido não está mais em andamento.'; end if;
  if not ped.parcial then raise exception 'O pedido não está marcado como parcial.'; end if;
  if ped.separacao_concluida_em is null then
    raise exception 'Faltam o número de série e os volumes da parte que vai ser faturada.';
  end if;
  if nf = any (ped.parcial_nfs) then raise exception 'A NF % já foi lançada neste pedido.', nf; end if;

  perform set_config('app.separacao_logistica', 'on', true);
  update pedidos set
    parcial_nfs = array_append(parcial_nfs, nf),
    parcial_faturada_em = coalesce(parcial_faturada_em, now())
  where id = p_pedido_id;

  update entregas set status = 'aguardando_despacho', atualizado_em = now()
    where pedido_id = p_pedido_id and status = 'aguardando_faturamento';

  insert into pedido_eventos (pedido_id, tipo, motivo, por, revisao)
    values (p_pedido_id, 'faturado_parcial', 'NF ' || nf, auth.uid(), ped.revisao);
end;
$$;

revoke all on function faturar_parcial(uuid, text) from public, anon;
grant execute on function faturar_parcial(uuid, text) to authenticated;

create or replace function logistica_entregas()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select case when logistica_autorizada() then
    coalesce((
      select jsonb_agg(to_jsonb(x) order by coalesce(x.faturado_em, x.pedido_criado_em) desc nulls last)
      from (
        select
          e.id, e.status, e.tipo_entrega, e.transportadora, e.codigo_rastreio, e.previsao_chegada, e.ocorrencia,
          e.despachado_em, e.entregue_em, e.recebido_por, e.finalizado_em, e.created_at,
          p.id as pedido_id, p.numero as pedido_numero, p.cliente, v.nome as vendedor,
          p.origem, p.volumes, p.numero_nf, p.faturado_em, p.id_externo, p.observacao,
          p.arquivo_path, p.arquivo_nome,
          p.status as pedido_status, p.etapa as pedido_etapa, p.created_at as pedido_criado_em,
          p.numeros_serie, p.separacao_concluida_em,
          p.parcial, p.parcial_obs, p.parcial_nfs, p.parcial_faturada_em,
          (p.status = 'pendente' and p.parcial_faturada_em is not null) as parcial_pendente,
          inv.valor as nf_valor, inv.data_emissao as nf_emissao, inv.estado as nf_estado,
          (select r.texto from entrega_registros r
            where r.entrega_id = e.id and r.tipo = 'ocorrencia'
            order by r.created_at desc limit 1) as ultima_ocorrencia,
          (select r.created_at from entrega_registros r
            where r.entrega_id = e.id order by r.created_at desc limit 1) as ultimo_registro_em,
          (select count(*) from entrega_registros r
            where r.entrega_id = e.id and r.tipo = 'carta_correcao')::int as cartas_correcao,
          (select m.marca from entrega_marcas m
            where m.entrega_id = e.id and m.user_id = auth.uid()) as marca
        from entregas e
        join pedidos p on p.id = e.pedido_id
        join vendedores v on v.id = p.vendedor_id
        left join lateral (
          select i.valor, i.data_emissao, i.estado
          from invoices i
          where i.numero_nf = p.numero_nf and i.excluida = false
          order by i.data_emissao desc
          limit 1
        ) inv on true
        where p.status <> 'cancelado'
          and not p.nf_servico
          and (e.status <> 'finalizado' or e.finalizado_em > now() - interval '30 days'
               or (p.status = 'pendente' and p.parcial_faturada_em is not null))
      ) x
    ), '[]'::jsonb)
  else null end;
$$;

create or replace function painel_tv()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  with
  ref as (
    select
      (now() at time zone 'America/Sao_Paulo')::date as hoje,
      date_trunc('month', now() at time zone 'America/Sao_Paulo')::date as inicio
  ),
  validas as (
    select i.vendedor_id, i.valor, i.data_emissao
    from invoices i, ref
    where i.excluida = false
      and i.afeta_faturamento = true
      and i.tipo_operacao <> 'Cancelada'
      and upper(i.tipo_operacao) not in ('TRANSFERÊNCIA', 'TRANSFERENCIA')
      and i.data_emissao between ref.inicio and ref.hoje
  ),
  meta as (
    select coalesce(
      (select m.valor_meta from metas m, ref
        where m.filial_id is null
          and m.mes = extract(month from ref.hoje) and m.ano = extract(year from ref.hoje)
        limit 1),
      (select sum(m.valor_meta) from metas m, ref
        where m.filial_id is not null
          and m.mes = extract(month from ref.hoje) and m.ano = extract(year from ref.hoje)),
      0
    ) as valor
  ),
  vend as (
    select
      v.id,
      v.nome,
      v.foto_path,
      v.na_corrida,
      mp.valor_meta as meta_pessoal,
      coalesce(sum(n.valor) filter (where n.data_emissao = ref.hoje), 0) as faturado_hoje,
      coalesce(sum(n.valor), 0) as faturado_mes,
      (select count(*) from pedidos pd
        where pd.vendedor_id = v.id and pd.status <> 'cancelado'
          and (pd.created_at at time zone 'America/Sao_Paulo')::date = ref.hoje) as pedidos_hoje,
      (select count(*) from pedidos pd
        where pd.vendedor_id = v.id and pd.status <> 'cancelado'
          and (pd.created_at at time zone 'America/Sao_Paulo')::date >= ref.inicio) as pedidos_mes
    from vendedores v
    cross join ref
    left join validas n on n.vendedor_id = v.id
    left join metas_pessoais mp on mp.vendedor_id = v.id
      and mp.mes = extract(month from ref.hoje) and mp.ano = extract(year from ref.hoje)
    where v.ativo
    group by v.id, v.nome, v.foto_path, v.na_corrida, mp.valor_meta, ref.hoje, ref.inicio
  ),
  etapas as (
    select coalesce(jsonb_object_agg(t.etapa, t.qtd), '{}'::jsonb) as j
    from (select etapa, count(*) as qtd from pedidos where status = 'pendente' group by etapa) t
  ),
  quadro as (
    select coalesce(jsonb_agg(
      to_jsonb(r) || (case when current_user_role()::text = 'tv' then
        jsonb_build_object(
          'cliente', case when r.sanco and r.cliente = 'Pedido da Sanco' then r.cliente else iniciais_cliente(r.cliente) end,
          'motivo', null)
        else '{}'::jsonb end)
      order by r.desde), '[]'::jsonb) as j
    from (
      (select
        pd.numero, pd.cliente, v.nome as vendedor, pd.status, pd.etapa, pd.pre_venda,
        pd.devolvido_motivo as motivo,
        pd.created_at as criado_em,
        -- desde quando está nesta etapa/situação: último evento que mexeu nisso
        -- (aprovação do financeiro e pré-venda não mudam a etapa)
        coalesce(
          (select max(pe.created_at) from pedido_eventos pe
            where pe.pedido_id = pd.id
              and pe.tipo in ('enviado', 'reenviado', 'devolvido', 'faturado',
                              'processo_iniciado', 'enviado_sanco', 'separacao_iniciada', 'preparando_embarque')),
          pd.created_at
        ) as desde,
        false as sanco,
        pd.numero_nf as nf,
        pd.volumes,
        pd.origem,
        pd.nf_servico,
        -- SP em separação sem série/volumes: a logística ainda precisa informar
        (pd.origem = 'SP' and not pd.nf_servico and pd.status = 'pendente' and pd.etapa = 'em_separacao'
          and pd.separacao_concluida_em is null) as serie_pendente,
        (pd.origem in ('SP', 'CE') and pd.separacao_concluida_em is not null) as serie_ok,
        pd.parcial,
        (pd.status = 'pendente' and pd.parcial_faturada_em is not null) as faturado_pendente,
        nullif(array_to_string(pd.parcial_nfs, ', '), '') as nfs_parciais
      from pedidos pd
      join vendedores v on v.id = pd.vendedor_id
      cross join ref
      where pd.status in ('pendente', 'devolvido')
         or (pd.status = 'faturado'
             and (pd.faturado_em at time zone 'America/Sao_Paulo')::date = ref.hoje)
      order by pd.created_at
      limit 300)
      union all
      select
        ps.numero_pedido_cd::bigint,
        coalesce(nullif(trim(ps.cliente), ''), 'Pedido da Sanco'),
        coalesce(nullif(trim(ps.vendedor), ''), 'Sanco'),
        case when ps.etapa = 'devolucao' then 'devolvido' else 'pendente' end,
        case when ps.etapa = 'devolucao' then 'enviado_sanco' else ps.etapa end,
        false,
        case when ps.etapa = 'devolucao' then 'Devolução na Sanco' end,
        ps.created_at,
        ps.desde,
        true,
        null::text,
        ps.volumes,
        'SC'::text,
        false,
        false,
        false,
        false,
        false,
        null::text
      from pedidos_sanco ps
      where ps.etapa <> 'encerrada'
        and not exists (
          select 1 from pedidos p
          where p.numero_pedido_cd = ps.numero_pedido_cd and p.status <> 'cancelado'
        )
    ) r
  )
  select case
    when current_user_has_role('financeiro') or current_user_role() = 'diretor' or current_user_role()::text = 'tv' then
      jsonb_build_object(
        'hoje', (select hoje from ref),
        'meta_mes', (select valor from meta),
        'faturado_hoje', (select coalesce(sum(valor), 0) from validas, ref where data_emissao = ref.hoje),
        'faturado_mes', (select coalesce(sum(valor), 0) from validas),
        'vendedores', (
          select coalesce(
            jsonb_agg(to_jsonb(x) order by x.pedidos_hoje desc, x.faturado_hoje desc, x.nome),
            '[]'::jsonb)
          from vend x
        ),
        'etapas', (select j from etapas),
        'devolvidos', (select count(*) from pedidos where status = 'devolvido'),
        'faturados_hoje', (
          select count(*) from pedidos, ref
          where status = 'faturado'
            and (faturado_em at time zone 'America/Sao_Paulo')::date = ref.hoje
        ),
        'pedidos', (select j from quadro)
      )
    else null
  end;
$$;

-- ============================================================
-- Reenvio de pedido devolvido pelo CRM sem origem
-- ============================================================
-- O CRM não sabe se o pedido sai de SC, SP ou CE (quem decide é o faturista, ao iniciar o
-- processo). O reenvio de um pedido devolvido pelo vendedor continua exigindo a origem, mas o
-- reenvio automático do CRM (feito sem usuário logado) passa sem ela.
-- ============================================================

create or replace function pedidos_guard() returns trigger
language plpgsql security definer
set search_path = public
as $$
declare
  faturista boolean := current_user_has_role('faturista');
  -- Sincronização com o CD (escala_avancar_etapa): só o backend, sem usuário logado.
  sync_cd boolean := coalesce(current_setting('app.escala_sync', true), '') = 'on' and auth.uid() is null;
  escritorio boolean := current_user_has_role('faturista') or current_user_has_role('financeiro') or sync_cd;
  separacao boolean := coalesce(current_setting('app.separacao_logistica', true), '') = 'on' and auth.uid() is not null;
begin
  if old.status in ('faturado', 'cancelado') then
    raise exception 'Pedido % já está % e não pode mais ser alterado.', old.numero, old.status;
  end if;

  if separacao then
    return new;
  end if;

  -- NF de serviço: só o faturista marca/desmarca, antes de o pedido ir para separação.
  -- Marcar leva o pedido para SP (origem) e dispensa a separação da logística.
  if new.nf_servico is distinct from old.nf_servico then
    if not faturista then
      raise exception 'Só o faturista pode marcar o pedido como NF de serviço.';
    end if;
    if old.etapa not in ('enviado', 'em_processo') then
      raise exception 'A NF de serviço só pode ser marcada antes de o pedido ir para separação.';
    end if;
    if new.nf_servico then
      new.origem := 'SP';
    end if;
  end if;

  if new.vendedor_id <> old.vendedor_id or new.created_by <> old.created_by
     or new.created_at <> old.created_at or new.numero <> old.numero then
    raise exception 'Campos de origem do pedido não podem ser alterados.';
  end if;

  if not escritorio then
    -- vendedor: só reenvia (devolvido -> pendente) ou cancela (devolvido -> cancelado)
    if old.status <> 'devolvido' or new.status not in ('pendente', 'cancelado') then
      raise exception 'Este pedido só pode ser alterado pelo vendedor depois de devolvido.';
    end if;
    if new.faturado_em is distinct from old.faturado_em or new.faturado_por is distinct from old.faturado_por then
      raise exception 'Vendedor não pode marcar pedido como faturado.';
    end if;
    new.etapa := 'enviado';
    new.aprovado_financeiro := false;
    new.aprovado_em := null;
    new.aprovado_por := null;
    if new.status = 'pendente' then
      -- Reenvio pelo vendedor exige a origem; o reenvio automático do CRM (sem usuário logado) não:
      -- quem define SC/SP/CE é o faturista, ao iniciar o processo.
      if new.origem is null and auth.uid() is not null then
        raise exception 'Informe a origem do pedido (SC, SP ou CE) para reenviar.';
      end if;
      new.revisao := old.revisao + 1;
      new.devolvido_motivo := null;
      new.devolvido_em := null;
      new.devolvido_por := null;
    end if;
  else
    if old.status = 'devolvido' then
      raise exception 'Pedido devolvido: aguardando o vendedor corrigir e reenviar.';
    end if;
    if new.status not in ('pendente', 'devolvido', 'faturado') then
      raise exception 'Transição de status inválida.';
    end if;
    if new.origem is distinct from old.origem and old.etapa not in ('enviado', 'em_processo') then
      raise exception 'A origem não pode mais ser alterada: o pedido já foi encaminhado para separação.';
    end if;

    if new.status = 'faturado' then
      if not faturista then
        raise exception 'Só o faturista pode marcar o pedido como faturado.';
      end if;
      if new.origem in ('SP', 'CE') and new.separacao_concluida_em is null and not new.nf_servico then
        raise exception 'A logística ainda não concluiu a separação deste pedido (número de série e volumes).';
      end if;
      new.etapa := 'faturado';
    elsif new.status = 'devolvido' then
      if old.etapa not in ('enviado', 'em_processo') then
        raise exception 'O pedido já foi encaminhado para separação e não pode mais ser devolvido.';
      end if;
      new.etapa := 'enviado';
      new.devolvido_em := now();
      new.devolvido_por := auth.uid();
      new.aprovado_financeiro := false;
      new.aprovado_em := null;
      new.aprovado_por := null;
    elsif new.etapa is distinct from old.etapa then
      if not (faturista or sync_cd) then
        raise exception 'Só o faturista pode avançar as etapas do pedido.';
      end if;
      if new.nf_servico then
        raise exception 'Pedido de NF de serviço não passa pela separação: fature direto.';
      end if;
      if new.origem is null then
        raise exception 'Informe a origem do pedido (SC, SP ou CE) antes de avançar.';
      end if;
      if not (
        (old.etapa = 'enviado' and new.etapa = 'em_processo')
        or (old.etapa = 'em_processo' and new.origem = 'SC' and new.etapa = 'enviado_sanco')
        or (old.etapa = 'em_processo' and new.origem in ('SP', 'CE') and new.etapa = 'em_separacao')
        or (old.etapa = 'enviado_sanco' and new.origem = 'SC' and new.etapa = 'em_separacao')
        or (old.etapa = 'em_separacao' and new.origem = 'SC' and new.etapa = 'preparando_embarque')
      ) then
        raise exception 'Etapa inválida para este pedido (de % para %, origem %).', old.etapa, new.etapa, new.origem;
      end if;
    end if;
  end if;

  return new;
end;
$$;

-- ============================================================
-- Devolver pedido de SP/CE que já está em separação
-- ============================================================
-- Até agora só dava para devolver o pedido antes da separação. Pedidos de SP e CE (separados pela
-- própria MCI) agora também podem ser devolvidos ao vendedor enquanto estão em separação, desde
-- que não tenham NF parcial. A série, os volumes e o parcial informados são zerados: a separação
-- recomeça depois da correção. SC continua sem devolução nessa etapa (a Sanco já está com o pedido).
-- Requer a migração 0083.
-- ============================================================

create or replace function pedidos_guard() returns trigger
language plpgsql security definer
set search_path = public
as $$
declare
  faturista boolean := current_user_has_role('faturista');
  -- Sincronização com o CD (escala_avancar_etapa): só o backend, sem usuário logado.
  sync_cd boolean := coalesce(current_setting('app.escala_sync', true), '') = 'on' and auth.uid() is null;
  escritorio boolean := current_user_has_role('faturista') or current_user_has_role('financeiro') or sync_cd;
  separacao boolean := coalesce(current_setting('app.separacao_logistica', true), '') = 'on' and auth.uid() is not null;
begin
  if old.status in ('faturado', 'cancelado') then
    raise exception 'Pedido % já está % e não pode mais ser alterado.', old.numero, old.status;
  end if;

  if separacao then
    return new;
  end if;

  -- NF de serviço: só o faturista marca/desmarca, antes de o pedido ir para separação.
  -- Marcar leva o pedido para SP (origem) e dispensa a separação da logística.
  if new.nf_servico is distinct from old.nf_servico then
    if not faturista then
      raise exception 'Só o faturista pode marcar o pedido como NF de serviço.';
    end if;
    if old.etapa not in ('enviado', 'em_processo') then
      raise exception 'A NF de serviço só pode ser marcada antes de o pedido ir para separação.';
    end if;
    if new.nf_servico then
      new.origem := 'SP';
    end if;
  end if;

  if new.vendedor_id <> old.vendedor_id or new.created_by <> old.created_by
     or new.created_at <> old.created_at or new.numero <> old.numero then
    raise exception 'Campos de origem do pedido não podem ser alterados.';
  end if;

  if not escritorio then
    -- vendedor: só reenvia (devolvido -> pendente) ou cancela (devolvido -> cancelado)
    if old.status <> 'devolvido' or new.status not in ('pendente', 'cancelado') then
      raise exception 'Este pedido só pode ser alterado pelo vendedor depois de devolvido.';
    end if;
    if new.faturado_em is distinct from old.faturado_em or new.faturado_por is distinct from old.faturado_por then
      raise exception 'Vendedor não pode marcar pedido como faturado.';
    end if;
    new.etapa := 'enviado';
    new.aprovado_financeiro := false;
    new.aprovado_em := null;
    new.aprovado_por := null;
    if new.status = 'pendente' then
      -- Reenvio pelo vendedor exige a origem; o reenvio automático do CRM (sem usuário logado) não:
      -- quem define SC/SP/CE é o faturista, ao iniciar o processo.
      if new.origem is null and auth.uid() is not null then
        raise exception 'Informe a origem do pedido (SC, SP ou CE) para reenviar.';
      end if;
      new.revisao := old.revisao + 1;
      new.devolvido_motivo := null;
      new.devolvido_em := null;
      new.devolvido_por := null;
    end if;
  else
    if old.status = 'devolvido' then
      raise exception 'Pedido devolvido: aguardando o vendedor corrigir e reenviar.';
    end if;
    if new.status not in ('pendente', 'devolvido', 'faturado') then
      raise exception 'Transição de status inválida.';
    end if;
    if new.origem is distinct from old.origem and old.etapa not in ('enviado', 'em_processo') then
      raise exception 'A origem não pode mais ser alterada: o pedido já foi encaminhado para separação.';
    end if;

    if new.status = 'faturado' then
      if not faturista then
        raise exception 'Só o faturista pode marcar o pedido como faturado.';
      end if;
      if new.origem in ('SP', 'CE') and new.separacao_concluida_em is null and not new.nf_servico then
        raise exception 'A logística ainda não concluiu a separação deste pedido (número de série e volumes).';
      end if;
      new.etapa := 'faturado';
    elsif new.status = 'devolvido' then
      -- SP e CE (separação feita pela MCI) ainda podem ser devolvidos em separação, desde que não haja
      -- NF parcial. SC não: o pedido já está com a Sanco.
      if old.etapa not in ('enviado', 'em_processo')
         and not (old.etapa = 'em_separacao' and old.origem in ('SP', 'CE') and old.parcial_faturada_em is null) then
        raise exception 'O pedido já foi encaminhado para separação e não pode mais ser devolvido.';
      end if;
      if old.etapa = 'em_separacao' then
        -- A separação recomeça depois da correção: zera série, volumes e parcial informados.
        new.numeros_serie := null;
        new.volumes := null;
        new.separacao_concluida_em := null;
        new.separacao_concluida_por := null;
        new.parcial := false;
        new.parcial_obs := null;
      end if;
      new.etapa := 'enviado';
      new.devolvido_em := now();
      new.devolvido_por := auth.uid();
      new.aprovado_financeiro := false;
      new.aprovado_em := null;
      new.aprovado_por := null;
    elsif new.etapa is distinct from old.etapa then
      if not (faturista or sync_cd) then
        raise exception 'Só o faturista pode avançar as etapas do pedido.';
      end if;
      if new.nf_servico then
        raise exception 'Pedido de NF de serviço não passa pela separação: fature direto.';
      end if;
      if new.origem is null then
        raise exception 'Informe a origem do pedido (SC, SP ou CE) antes de avançar.';
      end if;
      if not (
        (old.etapa = 'enviado' and new.etapa = 'em_processo')
        or (old.etapa = 'em_processo' and new.origem = 'SC' and new.etapa = 'enviado_sanco')
        or (old.etapa = 'em_processo' and new.origem in ('SP', 'CE') and new.etapa = 'em_separacao')
        or (old.etapa = 'enviado_sanco' and new.origem = 'SC' and new.etapa = 'em_separacao')
        or (old.etapa = 'em_separacao' and new.origem = 'SC' and new.etapa = 'preparando_embarque')
      ) then
        raise exception 'Etapa inválida para este pedido (de % para %, origem %).', old.etapa, new.etapa, new.origem;
      end if;
    end if;
  end if;

  return new;
end;
$$;

-- ============================================================
-- Patch: acompanhamento de notas de demonstração (prazo de 45 dias para retornar)
-- Rode no SQL Editor do projeto, depois da 0085.
-- ============================================================
-- Nota de demo = nota com tipo de operação "Demo"/"Demonstração". O prazo (45 dias da emissão) é
-- calculado na tela; aqui só fica o registro do retorno: o financeiro informa o número da NF de
-- retorno quando a mercadoria volta. Sem linha nesta tabela = demo ainda fora (contando o prazo).
-- ============================================================

create table if not exists demo_retornos (
  invoice_id uuid primary key references invoices(id) on delete cascade,
  numero_nf_retorno text not null check (length(btrim(numero_nf_retorno)) between 1 and 30),
  data_retorno date not null default current_date,
  observacao text,
  registrado_por uuid references profiles(id),
  created_at timestamptz not null default now()
);

alter table demo_retornos enable row level security;

-- Financeiro (papel principal ou módulo extra) e diretor enxergam; só o financeiro registra/desfaz.
drop policy if exists "demo_retornos_select" on demo_retornos;
create policy "demo_retornos_select" on demo_retornos for select
  using (current_user_has_role('financeiro') or current_user_role() = 'diretor');

drop policy if exists "demo_retornos_insert" on demo_retornos;
create policy "demo_retornos_insert" on demo_retornos for insert
  with check (current_user_has_role('financeiro'));

drop policy if exists "demo_retornos_update" on demo_retornos;
create policy "demo_retornos_update" on demo_retornos for update
  using (current_user_has_role('financeiro'))
  with check (current_user_has_role('financeiro'));

drop policy if exists "demo_retornos_delete" on demo_retornos;
create policy "demo_retornos_delete" on demo_retornos for delete
  using (current_user_has_role('financeiro'));

-- ============================================================
-- Patch: vincular sozinho os títulos importados antes da nota existir
-- Rode no SQL Editor do projeto, depois da 0086.
-- ============================================================
-- O XML de títulos do ERP às vezes chega antes de a nota ser lançada no sistema: os títulos entram
-- sem nota (invoice_id nulo, "Sem Nota") e continuam assim mesmo depois que a nota é lançada.
-- Daqui pra frente, ao lançar uma nota, os títulos soltos dela (mesmo número de NF no número do
-- título: "000562285-1/6" ou "NE000562285-6/9") são vinculados automaticamente. O mesmo vínculo é
-- aplicado agora aos títulos soltos que já existem.
-- ============================================================

create or replace function invoices_vincular_titulos() returns trigger
language plpgsql security definer
set search_path = public
as $$
begin
  if new.numero_nf ~ '^[0-9]+$' then
    update boletos
    set invoice_id = new.id
    where invoice_id is null
      and excluido = false
      and numero_titulo ~ '^(NE)?0*[0-9]+-[0-9]+/[0-9]+$'
      and regexp_replace(numero_titulo, '^(NE)?0*([0-9]+)-.*$', '\2') = regexp_replace(new.numero_nf, '^0+', '');
  end if;
  return new;
end;
$$;

drop trigger if exists invoices_vincular_titulos_trg on invoices;
create trigger invoices_vincular_titulos_trg
  after insert on invoices
  for each row execute function invoices_vincular_titulos();

-- Títulos soltos que já existem: vincula à nota de mesmo número (a mais antiga, se houver mais de uma).
update boletos b
set invoice_id = i.id
from (
  select distinct on (regexp_replace(numero_nf, '^0+', ''))
         id, regexp_replace(numero_nf, '^0+', '') as nf
  from invoices
  where excluida = false and numero_nf ~ '^[0-9]+$'
  order by regexp_replace(numero_nf, '^0+', ''), created_at
) i
where b.invoice_id is null
  and b.excluido = false
  and b.numero_titulo ~ '^(NE)?0*[0-9]+-[0-9]+/[0-9]+$'
  and regexp_replace(b.numero_titulo, '^(NE)?0*([0-9]+)-.*$', '\2') = i.nf;

-- ============================================================
-- Patch: logística marca a transferência como finalizada
-- Rode no SQL Editor do projeto, depois da 0087.
-- ============================================================
-- Na aba Transferências a logística só enxergava as notas. Agora ela sinaliza quando a transferência
-- já foi concluída (e pode reabrir, se marcou por engano). A logística não tem permissão de update
-- em invoices; a marcação passa por esta função, que só mexe nestas duas colunas e só em notas de
-- Transferência.
-- ============================================================

alter table invoices add column if not exists transferencia_finalizada_em timestamptz;
alter table invoices add column if not exists transferencia_finalizada_por uuid references profiles(id);

create or replace function transferencia_finalizar(p_invoice_id uuid, p_finalizada boolean) returns void
language plpgsql security definer
set search_path = public
as $$
declare
  nota invoices%rowtype;
begin
  if not logistica_autorizada() then raise exception 'Sem permissão.'; end if;
  select * into nota from invoices where id = p_invoice_id;
  if not found or nota.excluida then raise exception 'Nota não encontrada.'; end if;
  if upper(nota.tipo_operacao) not in ('TRANSFERÊNCIA', 'TRANSFERENCIA') then
    raise exception 'Só notas de transferência podem ser finalizadas por aqui.';
  end if;
  update invoices set
    transferencia_finalizada_em = case when p_finalizada then now() else null end,
    transferencia_finalizada_por = case when p_finalizada then auth.uid() else null end
  where id = p_invoice_id;
end;
$$;

revoke all on function transferencia_finalizar(uuid, boolean) from public, anon;
grant execute on function transferencia_finalizar(uuid, boolean) to authenticated;

-- ============================================================
-- Patch: controle dos envios ao JARVIS (integração com o assistente executivo do diretor)
-- Rode no SQL Editor do projeto, depois da 0088.
-- ============================================================
-- A rotina api/jarvis-sync.ts manda ao JARVIS as NF-e (XML), comissões, títulos a receber e indicadores.
-- Esta tabela guarda uma "impressão digital" (hash) do que já foi enviado com sucesso, para reenviar só o que
-- mudou. Os envios são idempotentes no JARVIS, então apagar esta tabela só faz tudo ser reenviado.
-- Só a service role (backend) acessa: RLS ligada e nenhuma política.
-- ============================================================

create table if not exists jarvis_envios (
  tipo text not null check (tipo in ('nota', 'comissao', 'titulo', 'indicadores')),
  chave text not null,
  hash text not null,
  enviado_em timestamptz not null default now(),
  primary key (tipo, chave)
);

alter table jarvis_envios enable row level security;

-- ============================================================
-- Patch: registro (auditoria) das consultas do JARVIS à API de leitura
-- Rode no SQL Editor do projeto, depois da 0089.
-- ============================================================
-- A API /api/jarvis/... (somente leitura) grava aqui cada consulta: quando, qual rota, com quais filtros, a
-- resposta e quanto demorou. Também serve para o limite de requisições por minuto. Não guarda o token.
-- Só a service role (backend) acessa: RLS ligada e nenhuma política.
-- ============================================================

create table if not exists jarvis_consultas (
  id uuid primary key default gen_random_uuid(),
  em timestamptz not null default now(),
  endpoint text not null,
  parametros jsonb,
  status integer not null,
  itens integer,
  ms integer,
  ip text
);

create index if not exists jarvis_consultas_em_idx on jarvis_consultas (em desc);

alter table jarvis_consultas enable row level security;

-- ============================================================
-- Notas fiscais emitidas CONTRA a empresa (NF-e de entrada) — captura automática pela SEFAZ
-- Rode no SQL Editor do projeto, depois da 0090.
-- ============================================================
-- A rotina api/dfe-sync.ts consulta o serviço Distribuição DF-e da SEFAZ (com o certificado A1 da empresa) e
-- grava aqui as notas em que o CNPJ da empresa é o destinatário. Base do módulo da contabilidade.
-- Só o backend (service role) escreve. Leitura: diretor e financeiro (o perfil da contabilidade será liberado
-- quando o módulo for criado).
-- ============================================================

-- Controle da consulta por CNPJ: até onde já lemos (NSU) e quando pode consultar de novo (a SEFAZ bloqueia
-- por cerca de 1 hora quem consulta demais sem novidade).
create table if not exists dfe_controle (
  cnpj text primary key,
  ult_nsu text not null default '000000000000000',
  max_nsu text,
  ultima_consulta timestamptz,
  proxima_consulta timestamptz,
  ultimo_status text,
  ultima_mensagem text,
  erros_seguidos integer not null default 0
);

create table if not exists nfe_entrada (
  chave text primary key check (chave ~ '^[0-9]{44}$'),
  cnpj_destinatario text not null,
  nsu text,
  emitente_cnpj text,
  emitente_nome text,
  emitente_ie text,
  numero text,
  serie text,
  data_emissao timestamptz,
  valor numeric(14, 2),
  tipo_operacao smallint, -- 0 = entrada, 1 = saída (tpNF do emitente)
  natureza_operacao text,
  situacao text not null default 'autorizada' check (situacao in ('autorizada', 'cancelada', 'denegada')),
  xml text, -- XML completo (procNFe); nulo enquanto só temos o resumo
  completa boolean not null default false,
  manifestacao text check (manifestacao in ('ciencia', 'confirmada', 'desconhecida', 'nao_realizada')),
  manifestada_em timestamptz,
  capturado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

create index if not exists nfe_entrada_emissao_idx on nfe_entrada (data_emissao desc);
create index if not exists nfe_entrada_emitente_idx on nfe_entrada (emitente_cnpj);
create index if not exists nfe_entrada_cnpj_idx on nfe_entrada (cnpj_destinatario, data_emissao desc);

-- Eventos da nota (cancelamento, carta de correção, manifestações...).
create table if not exists nfe_entrada_eventos (
  id uuid primary key default gen_random_uuid(),
  chave text not null,
  nsu text,
  tipo_evento text not null,
  sequencia integer not null default 1,
  descricao text,
  data_evento timestamptz,
  xml text,
  capturado_em timestamptz not null default now(),
  unique (chave, tipo_evento, sequencia)
);

create index if not exists nfe_entrada_eventos_chave_idx on nfe_entrada_eventos (chave);

alter table dfe_controle enable row level security;
alter table nfe_entrada enable row level security;
alter table nfe_entrada_eventos enable row level security;

drop policy if exists "nfe_entrada_select" on nfe_entrada;
create policy "nfe_entrada_select" on nfe_entrada for select
  using (current_user_role() = 'diretor' or current_user_has_role('financeiro'));

drop policy if exists "nfe_entrada_eventos_select" on nfe_entrada_eventos;
create policy "nfe_entrada_eventos_select" on nfe_entrada_eventos for select
  using (current_user_role() = 'diretor' or current_user_has_role('financeiro'));
-- dfe_controle: só a service role (sem política).

-- ============================================================
-- Certificado digital A1 da empresa, enviado pela tela (em vez de ficar numa variável da Vercel)
-- Rode no SQL Editor do projeto, depois da 0091.
-- ============================================================
-- Guarda o certificado e a senha CRIPTOGRAFADOS (AES-256-GCM, feita pelo servidor). A chave de criptografia
-- não está no banco: é derivada de um segredo do servidor, então quem só tem acesso ao banco não consegue abrir o
-- certificado. Os campos abertos (CNPJ, titular, validade) servem para a tela mostrar a situação.
-- Só a service role (backend) acessa: RLS ligada e nenhuma política. A tela fala com /api/dfe-certificado.
-- ============================================================

create table if not exists dfe_certificado (
  id smallint primary key default 1 check (id = 1), -- um certificado por empresa
  cifrado text not null,
  cnpj text,
  titular text,
  valido_ate timestamptz,
  enviado_em timestamptz not null default now(),
  enviado_por uuid references profiles(id)
);

alter table dfe_certificado enable row level security;

-- ============================================================
-- Período (janela de datas) da captura de NF-e de entrada
-- Rode no SQL Editor do projeto, depois da 0092.
-- ============================================================
-- A SEFAZ não filtra por data: ela entrega tudo em ordem de NSU. Com este período, a captura lê normalmente, mas
-- só GRAVA as notas cuja data de emissão está entre data_inicio e data_fim (qualquer uma das duas pode ficar vazia
-- = sem limite). Notas já gravadas antes de definir o período não são apagadas.
-- Só a service role (backend) acessa: RLS ligada e nenhuma política. A tela fala com /api/dfe-certificado.
-- ============================================================

create table if not exists dfe_config (
  id smallint primary key default 1 check (id = 1),
  data_inicio date,
  data_fim date,
  atualizado_em timestamptz not null default now(),
  atualizado_por uuid references profiles(id),
  check (data_inicio is null or data_fim is null or data_inicio <= data_fim)
);

alter table dfe_config enable row level security;

-- ============================================================
-- Impostômetro: créditos e débitos de impostos lidos dos XMLs das notas (Lucro Presumido)
-- Rode no SQL Editor do projeto, depois da 0093.
-- ============================================================
-- A rotina api/impostometro.ts lê o XML de cada nota (as que a empresa EMITE, em invoices.xml_raw, e as emitidas
-- CONTRA a empresa, em nfe_entrada.xml) e guarda os impostos de cada item. A tela soma por mês e por imposto:
-- débito (saídas) menos crédito (entradas). É uma ESTIMATIVA para acompanhamento: a apuração oficial é da
-- contabilidade. As regras (qual CFOP gera crédito ou débito) ficam em impostometro_regras e podem ser ajustadas.
-- Só a service role (backend) escreve; leitura para diretor e financeiro.
-- ============================================================

create table if not exists impostometro_notas (
  origem text not null check (origem in ('saida', 'entrada')),
  chave text not null,
  data_emissao date not null,
  cancelada boolean not null default false,
  itens integer not null default 0,
  processado_em timestamptz not null default now(),
  primary key (origem, chave)
);

create index if not exists impostometro_notas_emissao_idx on impostometro_notas (data_emissao);

create table if not exists impostometro_itens (
  origem text not null,
  chave text not null,
  n_item integer not null,
  cfop text,
  ncm text,
  v_prod numeric(14, 2) not null default 0,
  v_bc_icms numeric(14, 2) not null default 0,
  v_icms numeric(14, 2) not null default 0,
  v_ipi numeric(14, 2) not null default 0,
  v_pis numeric(14, 2) not null default 0,
  v_cofins numeric(14, 2) not null default 0,
  v_cbs numeric(14, 2) not null default 0,
  v_ibs numeric(14, 2) not null default 0,
  primary key (origem, chave, n_item),
  foreign key (origem, chave) references impostometro_notas (origem, chave) on delete cascade
);

create index if not exists impostometro_itens_cfop_idx on impostometro_itens (cfop);

-- Como cada CFOP entra na conta de ICMS e de IPI:
--   debito          = soma no débito (imposto a pagar)
--   credito         = soma no crédito (imposto a abater)
--   estorno_debito  = reduz o débito (ex.: devolução de venda que voltou para nós)
--   estorno_credito = reduz o crédito (ex.: devolução de compra que fizemos)
--   nenhum          = fora da conta (ex.: uso e consumo, ativo imobilizado, remessas sem ICMS)
create table if not exists impostometro_regras (
  cfop text primary key check (cfop ~ '^[0-9]{4}$'),
  efeito_icms text not null default 'nenhum' check (efeito_icms in ('debito', 'credito', 'estorno_debito', 'estorno_credito', 'nenhum')),
  efeito_ipi text not null default 'nenhum' check (efeito_ipi in ('debito', 'credito', 'estorno_debito', 'estorno_credito', 'nenhum')),
  descricao text,
  atualizado_em timestamptz not null default now(),
  atualizado_por uuid references profiles(id)
);

alter table impostometro_notas enable row level security;
alter table impostometro_itens enable row level security;
alter table impostometro_regras enable row level security;

drop policy if exists "impostometro_notas_select" on impostometro_notas;
create policy "impostometro_notas_select" on impostometro_notas for select
  using (current_user_role() = 'diretor' or current_user_has_role('financeiro'));
drop policy if exists "impostometro_itens_select" on impostometro_itens;
create policy "impostometro_itens_select" on impostometro_itens for select
  using (current_user_role() = 'diretor' or current_user_has_role('financeiro'));
drop policy if exists "impostometro_regras_select" on impostometro_regras;
create policy "impostometro_regras_select" on impostometro_regras for select
  using (current_user_role() = 'diretor' or current_user_has_role('financeiro'));

-- Regras iniciais (a contabilidade deve revisar). CFOPs não listados: saída = débito; entrada = fora da conta
-- até alguém definir (a tela lista os CFOPs sem regra para revisão).
insert into impostometro_regras (cfop, efeito_icms, efeito_ipi, descricao)
select cfop, efeito, efeito, descricao from (values
  -- entradas que geram crédito (compra para revenda/industrialização e importação)
  ('1101', 'credito', 'Compra para industrialização'), ('1102', 'credito', 'Compra para comercialização'),
  ('1111', 'credito', 'Compra para industrialização de mercadoria recebida anteriormente em consignação'),
  ('1113', 'credito', 'Compra para comercialização de mercadoria recebida anteriormente em consignação'),
  ('1116', 'credito', 'Compra para industrialização, originada de encomenda para recebimento futuro'),
  ('1117', 'credito', 'Compra para comercialização, originada de encomenda para recebimento futuro'),
  ('1118', 'credito', 'Compra de mercadoria para comercialização pelo adquirente originário'),
  ('1120', 'credito', 'Compra para industrialização, em venda à ordem'),
  ('1121', 'credito', 'Compra para comercialização, em venda à ordem'),
  ('1122', 'credito', 'Compra para industrialização (cadeia de comercialização)'),
  ('1401', 'credito', 'Compra para industrialização em operação com ST'),
  ('1403', 'credito', 'Compra para comercialização em operação com ST'),
  ('2101', 'credito', 'Compra para industrialização (interestadual)'), ('2102', 'credito', 'Compra para comercialização (interestadual)'),
  ('2111', 'credito', 'Compra para industrialização, consignação (interestadual)'),
  ('2113', 'credito', 'Compra para comercialização, consignação (interestadual)'),
  ('2116', 'credito', 'Compra para industrialização, encomenda futura (interestadual)'),
  ('2117', 'credito', 'Compra para comercialização, encomenda futura (interestadual)'),
  ('2118', 'credito', 'Compra de mercadoria para comercialização pelo adquirente originário (interestadual)'),
  ('2120', 'credito', 'Compra para industrialização, venda à ordem (interestadual)'),
  ('2121', 'credito', 'Compra para comercialização, venda à ordem (interestadual)'),
  ('2122', 'credito', 'Compra para industrialização (interestadual, cadeia)'),
  ('2401', 'credito', 'Compra para industrialização com ST (interestadual)'),
  ('2403', 'credito', 'Compra para comercialização com ST (interestadual)'),
  ('3101', 'credito', 'Compra para industrialização (importação)'), ('3102', 'credito', 'Compra para comercialização (importação)'),
  ('3126', 'credito', 'Compra para utilização na prestação de serviço sujeita ao ICMS (importação)'),
  -- entradas que desfazem débito (devolução de venda)
  ('1201', 'estorno_debito', 'Devolução de venda de produção do estabelecimento'), ('1202', 'estorno_debito', 'Devolução de venda de mercadoria adquirida ou recebida de terceiros'),
  ('1203', 'estorno_debito', 'Devolução de venda de produção do estabelecimento (ZFM/ALC)'), ('1204', 'estorno_debito', 'Devolução de venda de mercadoria de terceiros (ZFM/ALC)'),
  ('1208', 'estorno_debito', 'Devolução de produção do estabelecimento remetida em transferência'), ('1209', 'estorno_debito', 'Devolução de mercadoria de terceiros remetida em transferência'),
  ('1410', 'estorno_debito', 'Devolução de venda de produção com ST'), ('1411', 'estorno_debito', 'Devolução de venda de mercadoria de terceiros com ST'),
  ('2201', 'estorno_debito', 'Devolução de venda de produção do estabelecimento (interestadual)'), ('2202', 'estorno_debito', 'Devolução de venda de mercadoria de terceiros (interestadual)'),
  ('2203', 'estorno_debito', 'Devolução de venda de produção (ZFM/ALC, interestadual)'), ('2204', 'estorno_debito', 'Devolução de venda de mercadoria de terceiros (ZFM/ALC, interestadual)'),
  ('2208', 'estorno_debito', 'Devolução de produção remetida em transferência (interestadual)'), ('2209', 'estorno_debito', 'Devolução de mercadoria de terceiros remetida em transferência (interestadual)'),
  ('2410', 'estorno_debito', 'Devolução de venda de produção com ST (interestadual)'), ('2411', 'estorno_debito', 'Devolução de venda de mercadoria de terceiros com ST (interestadual)'),
  -- saídas que desfazem crédito (devolução de compra)
  ('5201', 'estorno_credito', 'Devolução de compra para industrialização'), ('5202', 'estorno_credito', 'Devolução de compra para comercialização'),
  ('5208', 'estorno_credito', 'Devolução de mercadoria recebida em transferência (produção)'), ('5209', 'estorno_credito', 'Devolução de mercadoria recebida em transferência (terceiros)'),
  ('5210', 'estorno_credito', 'Devolução de compra para utilização na prestação de serviço'),
  ('5410', 'estorno_credito', 'Devolução de compra para industrialização com ST'), ('5411', 'estorno_credito', 'Devolução de compra para comercialização com ST'),
  ('6201', 'estorno_credito', 'Devolução de compra para industrialização (interestadual)'), ('6202', 'estorno_credito', 'Devolução de compra para comercialização (interestadual)'),
  ('6208', 'estorno_credito', 'Devolução de mercadoria recebida em transferência (interestadual, produção)'), ('6209', 'estorno_credito', 'Devolução de mercadoria recebida em transferência (interestadual, terceiros)'),
  ('6210', 'estorno_credito', 'Devolução de compra para utilização na prestação de serviço (interestadual)'),
  ('6410', 'estorno_credito', 'Devolução de compra para industrialização com ST (interestadual)'), ('6411', 'estorno_credito', 'Devolução de compra para comercialização com ST (interestadual)'),
  -- sem efeito (uso e consumo, ativo imobilizado)
  ('1556', 'nenhum', 'Compra de material para uso ou consumo'), ('2556', 'nenhum', 'Compra de material para uso ou consumo (interestadual)'),
  ('1551', 'nenhum', 'Compra de bem para o ativo imobilizado'), ('2551', 'nenhum', 'Compra de bem para o ativo imobilizado (interestadual)'),
  ('3556', 'nenhum', 'Compra de material para uso ou consumo (importação)'), ('3551', 'nenhum', 'Compra de bem para o ativo imobilizado (importação)')
) as r(cfop, efeito, descricao)
on conflict (cfop) do nothing;

-- ============================================================
-- Impostômetro: dados de cada nota para filtros e totais (número, cliente/fornecedor, valor)
-- Rode no SQL Editor do projeto, depois da 0094.
-- ============================================================
-- A tela do impostômetro passa a filtrar por período, venda/compra, CFOP e busca de nota (número, nome, CNPJ ou
-- chave) e a mostrar uma lista de notas com totais. Para isso cada nota guarda agora quem é a outra parte e o valor.
-- As notas já lidas pela versão anterior (versao = 1) são relidas automaticamente pela tela, uma única vez.
-- ============================================================

alter table impostometro_notas add column if not exists numero text;
alter table impostometro_notas add column if not exists serie text;
alter table impostometro_notas add column if not exists participante text;       -- cliente (venda) ou emitente (compra)
alter table impostometro_notas add column if not exists participante_cnpj text;
alter table impostometro_notas add column if not exists valor_nf numeric(14, 2) not null default 0;
alter table impostometro_notas add column if not exists versao smallint not null default 1;

create index if not exists impostometro_notas_numero_idx on impostometro_notas (numero);

-- ============================================================
-- Contabilidade: apuração trimestral de IRPJ e CSLL (Lucro Presumido)
-- Rode no SQL Editor do projeto, depois da 0095.
-- ============================================================
-- Base: a planilha "IRPJ e CSLL" da contabilidade. A tela monta cada trimestre com o que o sistema já sabe (receita das
-- notas, devoluções, IPI, juros recebidos) e deixa a contabilidade digitar ou corrigir o resto (serviços, receitas
-- financeiras, IRRF...). Estas tabelas guardam:
--   contab_parametros    limite do trimestre, percentuais de presunção e alíquotas, por ano (a regra pode mudar)
--   contab_lancamentos   valores digitados à mão (por ano, mês e linha); sobrepõem o valor do sistema
--   contab_fechamentos   "fotos" do trimestre fechado (valores e resultado), para histórico
-- Só a service role (backend) escreve; leitura para diretor e financeiro (o perfil da contabilidade entra depois).
-- ============================================================

create table if not exists contab_parametros (
  ano smallint primary key,
  limite_trimestre numeric(14, 2) not null default 1250000,
  perc_merc_irpj numeric(6, 3) not null default 8,
  perc_merc_irpj_excedente numeric(6, 3) not null default 8.8,
  perc_serv numeric(6, 3) not null default 32,
  perc_serv_excedente numeric(6, 3) not null default 35.2,
  perc_merc_csll numeric(6, 3) not null default 12,
  perc_merc_csll_excedente numeric(6, 3) not null default 13.2,
  aliquota_irpj numeric(6, 3) not null default 15,
  adicional_aliquota numeric(6, 3) not null default 10,
  adicional_limite numeric(14, 2) not null default 60000,
  aliquota_csll numeric(6, 3) not null default 9,
  cotas smallint not null default 3 check (cotas between 1 and 3),
  cota_minima numeric(14, 2) not null default 1000,
  atualizado_em timestamptz not null default now(),
  atualizado_por uuid references profiles(id)
);

insert into contab_parametros (ano) values (2026) on conflict (ano) do nothing;

create table if not exists contab_lancamentos (
  ano smallint not null,
  mes smallint not null check (mes between 1 and 12),
  linha text not null,
  valor numeric(14, 2) not null,
  observacao text,
  atualizado_em timestamptz not null default now(),
  atualizado_por uuid references profiles(id),
  primary key (ano, mes, linha)
);

create table if not exists contab_fechamentos (
  id uuid primary key default gen_random_uuid(),
  ano smallint not null,
  trimestre smallint not null check (trimestre between 1 and 4),
  dados jsonb not null,
  irpj_devido numeric(14, 2),
  csll_devido numeric(14, 2),
  fechado_em timestamptz not null default now(),
  fechado_por uuid references profiles(id),
  observacao text
);

create index if not exists contab_fechamentos_periodo_idx on contab_fechamentos (ano, trimestre, fechado_em desc);

alter table contab_parametros enable row level security;
alter table contab_lancamentos enable row level security;
alter table contab_fechamentos enable row level security;

drop policy if exists "contab_parametros_select" on contab_parametros;
create policy "contab_parametros_select" on contab_parametros for select
  using (current_user_role() = 'diretor' or current_user_has_role('financeiro'));
drop policy if exists "contab_lancamentos_select" on contab_lancamentos;
create policy "contab_lancamentos_select" on contab_lancamentos for select
  using (current_user_role() = 'diretor' or current_user_has_role('financeiro'));
drop policy if exists "contab_fechamentos_select" on contab_fechamentos;
create policy "contab_fechamentos_select" on contab_fechamentos for select
  using (current_user_role() = 'diretor' or current_user_has_role('financeiro'));

-- ============================================================
-- Papel "contabilidade" — passo 2 de 2
-- Rode DEPOIS do 0097, em execução SEPARADA no SQL Editor.
-- ============================================================
-- A conta da contabilidade (contabilidade@mcistore.com.br) enxerga só as telas fiscais: apuração de IRPJ e CSLL,
-- Impostômetro e Notas de entrada (consulta e download de XML). Não vê faturamento, comissões, financeiro nem o
-- certificado digital. As telas leem por /api (service role, que confere o perfil); aqui ficam as policies de leitura
-- das tabelas da apuração, para o caso de consulta direta.
-- ============================================================

drop policy if exists "contab_parametros_select" on contab_parametros;
create policy "contab_parametros_select" on contab_parametros for select
  using (current_user_role() = 'diretor' or current_user_has_role('financeiro') or current_user_role()::text = 'contabilidade');
drop policy if exists "contab_lancamentos_select" on contab_lancamentos;
create policy "contab_lancamentos_select" on contab_lancamentos for select
  using (current_user_role() = 'diretor' or current_user_has_role('financeiro') or current_user_role()::text = 'contabilidade');
drop policy if exists "contab_fechamentos_select" on contab_fechamentos;
create policy "contab_fechamentos_select" on contab_fechamentos for select
  using (current_user_role() = 'diretor' or current_user_has_role('financeiro') or current_user_role()::text = 'contabilidade');

-- Vincula a conta ao papel. Crie antes o usuário no painel do Supabase (Authentication → Users → Add user) com o e-mail
-- contabilidade@mcistore.com.br; se ele ainda não existir, este bloco só avisa e não faz nada (rode de novo depois).
do $$
declare
  v_id uuid;
begin
  select id into v_id from auth.users where lower(email) = 'contabilidade@mcistore.com.br' limit 1;
  if v_id is null then
    raise notice 'Usuário contabilidade@mcistore.com.br ainda não existe em Authentication → Users. Crie e rode este arquivo de novo.';
  else
    insert into profiles (id, full_name, role)
    values (v_id, 'Contabilidade', 'contabilidade')
    on conflict (id) do update set role = 'contabilidade', full_name = coalesce(profiles.full_name, excluded.full_name);
    raise notice 'Conta contabilidade@mcistore.com.br vinculada ao papel contabilidade.';
  end if;
end $$;

-- ============================================================
-- Apuração de IRPJ e CSLL: receita de mercadorias pelo CFOP
-- Rode no SQL Editor depois da 0098.
-- ============================================================
-- A receita de mercadorias passa a ser decidida pelo CFOP dos itens do XML da nota (e não pelo tipo ou pelo
-- "afeta faturamento" marcados na entrada). Esta coluna guarda, por ano, a lista de CFOPs de venda que contam como
-- receita de mercadorias (separados por vírgula). A tela de IRPJ e CSLL permite editar a lista.
-- ============================================================

alter table contab_parametros add column if not exists cfops_mercadoria text not null default '5102,6102,5108,6108,5403,5405';

-- ============================================================
-- Apuração de IRPJ e CSLL: simples faturamento (CFOP 5922 e 6922) entra na receita de mercadorias
-- Rode no SQL Editor depois da 0099.
-- ============================================================
-- Na venda para entrega futura, a receita nasce na nota de simples faturamento (5922/6922). A nota de remessa que vem
-- depois (5117/6117) repete o valor e fica de fora da lista, para não contar duas vezes.
-- ============================================================

alter table contab_parametros alter column cfops_mercadoria set default '5102,6102,5108,6108,5403,5405,5922,6922';

update contab_parametros
set cfops_mercadoria = cfops_mercadoria || ',5922,6922'
where cfops_mercadoria not like '%5922%'
  and cfops_mercadoria not like '%6922%';

-- ============================================================
-- Pedido em transferência entre filiais (SC <-> CE, SC <-> SP)
-- Rode no SQL Editor depois da 0100.
-- ============================================================
-- Quando o pedido do vendedor depende de mercadoria que está em outra filial, o faturista marca o pedido como
-- "em transferência" e informa de onde para onde (SC, SP ou CE), o número do pedido no ERP e o número da
-- transferência. O pedido continua na etapa em que estava; enquanto a marca estiver ligada, a TV o mostra na coluna
-- "Em transferência". Ao concluir, o faturista desmarca e o pedido volta para a coluna da etapa dele.
-- Só o faturista marca, edita ou conclui (função pedido_transferencia). Cada ação vira um evento no histórico.
-- ============================================================

alter table pedidos add column if not exists em_transferencia boolean not null default false;
alter table pedidos add column if not exists transferencia_de text;
alter table pedidos add column if not exists transferencia_para text;
alter table pedidos add column if not exists transferencia_pedido_erp text;
alter table pedidos add column if not exists transferencia_numero text;
alter table pedidos add column if not exists transferencia_em timestamptz;
alter table pedidos add column if not exists transferencia_por uuid references profiles(id);

alter table pedidos drop constraint if exists pedidos_transferencia_check;
alter table pedidos add constraint pedidos_transferencia_check check (
  (transferencia_de is null or transferencia_de in ('SC', 'SP', 'CE'))
  and (transferencia_para is null or transferencia_para in ('SC', 'SP', 'CE'))
  and (
    not em_transferencia
    or (transferencia_de is not null and transferencia_para is not null and transferencia_de <> transferencia_para
        and nullif(trim(transferencia_pedido_erp), '') is not null)
  )
);

alter table pedido_eventos drop constraint if exists pedido_eventos_tipo_check;
alter table pedido_eventos add constraint pedido_eventos_tipo_check
  check (tipo in ('enviado', 'aprovado', 'devolvido', 'reenviado', 'faturado', 'cancelado',
                  'processo_iniciado', 'enviado_sanco', 'separacao_iniciada', 'preparando_embarque',
                  'pre_venda_marcada', 'pre_venda_desmarcada', 'separacao_concluida',
                  'nf_servico_marcada', 'nf_servico_desmarcada',
                  'parcial_marcada', 'parcial_atualizada', 'parcial_desmarcada', 'faturado_parcial',
                  'transferencia_iniciada', 'transferencia_atualizada', 'transferencia_concluida'));

-- Marca (ou atualiza) e conclui a transferência do pedido. p_em_transferencia = false conclui: o pedido volta para a
-- coluna da etapa dele na TV; os números informados continuam guardados no pedido e no histórico.
create or replace function pedido_transferencia(
  p_pedido_id uuid,
  p_em_transferencia boolean,
  p_de text,
  p_para text,
  p_pedido_erp text,
  p_numero text
) returns void
language plpgsql security definer
set search_path = public
as $$
declare
  v pedidos%rowtype;
  v_de text := upper(trim(coalesce(p_de, '')));
  v_para text := upper(trim(coalesce(p_para, '')));
  v_pedido_erp text := left(trim(coalesce(p_pedido_erp, '')), 40);
  v_numero text := nullif(left(trim(coalesce(p_numero, '')), 40), '');
  v_tipo text;
  v_detalhe text;
begin
  if not current_user_has_role('faturista') then
    raise exception 'Só o faturista pode marcar o pedido em transferência.';
  end if;
  select * into v from pedidos where id = p_pedido_id for update;
  if not found then
    raise exception 'Pedido não encontrado.';
  end if;
  if v.status <> 'pendente' then
    raise exception 'Só pedidos em andamento podem ficar em transferência.';
  end if;

  if p_em_transferencia then
    if v_de not in ('SC', 'SP', 'CE') or v_para not in ('SC', 'SP', 'CE') or v_de = v_para then
      raise exception 'Escolha a filial de saída e a de chegada da transferência (SC, SP ou CE), diferentes entre si.';
    end if;
    if v_pedido_erp = '' then
      raise exception 'Informe o número do pedido no ERP.';
    end if;
    v_tipo := case when v.em_transferencia then 'transferencia_atualizada' else 'transferencia_iniciada' end;
    update pedidos
    set em_transferencia = true,
        transferencia_de = v_de,
        transferencia_para = v_para,
        transferencia_pedido_erp = v_pedido_erp,
        transferencia_numero = v_numero,
        transferencia_em = case when v.em_transferencia then coalesce(v.transferencia_em, now()) else now() end,
        transferencia_por = auth.uid()
    where id = p_pedido_id;
    v_detalhe := v_de || ' → ' || v_para || ' · Pedido ERP ' || v_pedido_erp || coalesce(' · Transferência ' || v_numero, '');
  else
    if not v.em_transferencia then
      return;
    end if;
    v_tipo := 'transferencia_concluida';
    update pedidos set em_transferencia = false where id = p_pedido_id;
    v_detalhe := coalesce(v.transferencia_de, '?') || ' → ' || coalesce(v.transferencia_para, '?')
      || coalesce(' · Pedido ERP ' || v.transferencia_pedido_erp, '') || coalesce(' · Transferência ' || v.transferencia_numero, '');
  end if;

  insert into pedido_eventos (pedido_id, tipo, motivo, por, revisao)
    values (p_pedido_id, v_tipo, v_detalhe, auth.uid(), v.revisao);
end;
$$;

grant execute on function pedido_transferencia(uuid, boolean, text, text, text, text) to authenticated;

-- Painel da TV: mesmos dados de antes + a transferência de cada pedido (coluna "Em transferência").
create or replace function painel_tv()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  with
  ref as (
    select
      (now() at time zone 'America/Sao_Paulo')::date as hoje,
      date_trunc('month', now() at time zone 'America/Sao_Paulo')::date as inicio
  ),
  validas as (
    select i.vendedor_id, i.valor, i.data_emissao
    from invoices i, ref
    where i.excluida = false
      and i.afeta_faturamento = true
      and i.tipo_operacao <> 'Cancelada'
      and upper(i.tipo_operacao) not in ('TRANSFERÊNCIA', 'TRANSFERENCIA')
      and i.data_emissao between ref.inicio and ref.hoje
  ),
  meta as (
    select coalesce(
      (select m.valor_meta from metas m, ref
        where m.filial_id is null
          and m.mes = extract(month from ref.hoje) and m.ano = extract(year from ref.hoje)
        limit 1),
      (select sum(m.valor_meta) from metas m, ref
        where m.filial_id is not null
          and m.mes = extract(month from ref.hoje) and m.ano = extract(year from ref.hoje)),
      0
    ) as valor
  ),
  vend as (
    select
      v.id,
      v.nome,
      v.foto_path,
      v.na_corrida,
      mp.valor_meta as meta_pessoal,
      coalesce(sum(n.valor) filter (where n.data_emissao = ref.hoje), 0) as faturado_hoje,
      coalesce(sum(n.valor), 0) as faturado_mes,
      (select count(*) from pedidos pd
        where pd.vendedor_id = v.id and pd.status <> 'cancelado'
          and (pd.created_at at time zone 'America/Sao_Paulo')::date = ref.hoje) as pedidos_hoje,
      (select count(*) from pedidos pd
        where pd.vendedor_id = v.id and pd.status <> 'cancelado'
          and (pd.created_at at time zone 'America/Sao_Paulo')::date >= ref.inicio) as pedidos_mes
    from vendedores v
    cross join ref
    left join validas n on n.vendedor_id = v.id
    left join metas_pessoais mp on mp.vendedor_id = v.id
      and mp.mes = extract(month from ref.hoje) and mp.ano = extract(year from ref.hoje)
    where v.ativo
    group by v.id, v.nome, v.foto_path, v.na_corrida, mp.valor_meta, ref.hoje, ref.inicio
  ),
  etapas as (
    select coalesce(jsonb_object_agg(t.etapa, t.qtd), '{}'::jsonb) as j
    from (select etapa, count(*) as qtd from pedidos where status = 'pendente' group by etapa) t
  ),
  quadro as (
    select coalesce(jsonb_agg(
      to_jsonb(r) || (case when current_user_role()::text = 'tv' then
        jsonb_build_object(
          'cliente', case when r.sanco and r.cliente = 'Pedido da Sanco' then r.cliente else iniciais_cliente(r.cliente) end,
          'motivo', null)
        else '{}'::jsonb end)
      order by r.desde), '[]'::jsonb) as j
    from (
      (select
        pd.numero, pd.cliente, v.nome as vendedor, pd.status, pd.etapa, pd.pre_venda,
        pd.devolvido_motivo as motivo,
        pd.created_at as criado_em,
        -- desde quando está nesta etapa/situação: último evento que mexeu nisso
        -- (aprovação do financeiro e pré-venda não mudam a etapa)
        coalesce(
          (select max(pe.created_at) from pedido_eventos pe
            where pe.pedido_id = pd.id
              and pe.tipo in ('enviado', 'reenviado', 'devolvido', 'faturado',
                              'processo_iniciado', 'enviado_sanco', 'separacao_iniciada', 'preparando_embarque',
                              'transferencia_iniciada', 'transferencia_concluida')),
          pd.created_at
        ) as desde,
        false as sanco,
        pd.numero_nf as nf,
        pd.volumes,
        pd.origem,
        pd.nf_servico,
        -- SP em separação sem série/volumes: a logística ainda precisa informar
        (pd.origem = 'SP' and not pd.nf_servico and pd.status = 'pendente' and pd.etapa = 'em_separacao'
          and pd.separacao_concluida_em is null) as serie_pendente,
        (pd.origem in ('SP', 'CE') and pd.separacao_concluida_em is not null) as serie_ok,
        pd.parcial,
        (pd.status = 'pendente' and pd.parcial_faturada_em is not null) as faturado_pendente,
        nullif(array_to_string(pd.parcial_nfs, ', '), '') as nfs_parciais,
        (pd.status = 'pendente' and pd.em_transferencia) as em_transferencia,
        pd.transferencia_de,
        pd.transferencia_para,
        pd.transferencia_pedido_erp,
        pd.transferencia_numero
      from pedidos pd
      join vendedores v on v.id = pd.vendedor_id
      cross join ref
      where pd.status in ('pendente', 'devolvido')
         or (pd.status = 'faturado'
             and (pd.faturado_em at time zone 'America/Sao_Paulo')::date = ref.hoje)
      order by pd.created_at
      limit 300)
      union all
      select
        ps.numero_pedido_cd::bigint,
        coalesce(nullif(trim(ps.cliente), ''), 'Pedido da Sanco'),
        coalesce(nullif(trim(ps.vendedor), ''), 'Sanco'),
        case when ps.etapa = 'devolucao' then 'devolvido' else 'pendente' end,
        case when ps.etapa = 'devolucao' then 'enviado_sanco' else ps.etapa end,
        false,
        case when ps.etapa = 'devolucao' then 'Devolução na Sanco' end,
        ps.created_at,
        ps.desde,
        true,
        null::text,
        ps.volumes,
        'SC'::text,
        false,
        false,
        false,
        false,
        false,
        null::text,
        false,
        null::text,
        null::text,
        null::text,
        null::text
      from pedidos_sanco ps
      where ps.etapa <> 'encerrada'
        and not exists (
          select 1 from pedidos p
          where p.numero_pedido_cd = ps.numero_pedido_cd and p.status <> 'cancelado'
        )
    ) r
  )
  select case
    when current_user_has_role('financeiro') or current_user_role() = 'diretor' or current_user_role()::text = 'tv' then
      jsonb_build_object(
        'hoje', (select hoje from ref),
        'meta_mes', (select valor from meta),
        'faturado_hoje', (select coalesce(sum(valor), 0) from validas, ref where data_emissao = ref.hoje),
        'faturado_mes', (select coalesce(sum(valor), 0) from validas),
        'vendedores', (
          select coalesce(
            jsonb_agg(to_jsonb(x) order by x.pedidos_hoje desc, x.faturado_hoje desc, x.nome),
            '[]'::jsonb)
          from vend x
        ),
        'etapas', (select j from etapas),
        'devolvidos', (select count(*) from pedidos where status = 'devolvido'),
        'faturados_hoje', (
          select count(*) from pedidos, ref
          where status = 'faturado'
            and (faturado_em at time zone 'America/Sao_Paulo')::date = ref.hoje
        ),
        'pedidos', (select j from quadro)
      )
    else null
  end;
$$;

-- ============================================================
-- Apuração de IRPJ e CSLL: devoluções de venda pelo CFOP
-- Rode no SQL Editor depois da 0101.
-- ============================================================
-- A linha "Devoluções de vendas" (e o IPI sobre elas) passa a vir do CFOP dos itens do XML:
--   notas emitidas pela empresa (nota de entrada própria da devolução): 1201, 1202, 1410, 1411, 2201, 2202, 2410, 2411
--   notas emitidas pelo cliente contra a empresa (captura da SEFAZ):    5201, 5202, 5410, 5411, 6201, 6202, 6410, 6411
-- Nas notas emitidas pela empresa só contam os CFOPs 1xxx/2xxx e nas recebidas só os 5xxx/6xxx, para uma devolução de
-- compra feita pela empresa ao fornecedor nunca entrar como devolução de venda. A lista é editável na tela, por ano.
-- ============================================================

alter table contab_parametros add column if not exists cfops_devolucao text not null
  default '1201,1202,1410,1411,2201,2202,2410,2411,5201,5202,5410,5411,6201,6202,6410,6411';

-- ============================================================
-- Vários certificados A1 (um por CNPJ) e captura das NFS-e do Sistema Nacional (ADN)
-- Rode no SQL Editor depois da 0102.
-- ============================================================
-- 1) dfe_certificados: um certificado por CNPJ (antes só cabia um, na tabela dfe_certificado). Cada consulta usa o
--    certificado do próprio CNPJ; sem ele, um da mesma raiz (8 primeiros dígitos). O certificado que já estava
--    guardado é copiado para cá. Arquivo e senha continuam CRIPTOGRAFADOS pelo servidor; só a service role acessa.
-- 2) nfse_controle / nfse_documentos / nfse_eventos: NFS-e lidas do Ambiente de Dados Nacional (adn.nfse.gov.br) com o
--    certificado, em sequência pelo NSU de cada CNPJ (como na captura da SEFAZ). Guardam as emitidas e as recebidas;
--    eventos de cancelamento marcam a nota como cancelada. Leitura: diretor e contabilidade.
-- ============================================================

create table if not exists dfe_certificados (
  cnpj text primary key check (cnpj ~ '^[0-9]{14}$'),
  cifrado text not null,
  titular text,
  valido_ate timestamptz,
  enviado_em timestamptz not null default now(),
  enviado_por uuid references profiles(id)
);

alter table dfe_certificados enable row level security;

insert into dfe_certificados (cnpj, cifrado, titular, valido_ate, enviado_em, enviado_por)
select cnpj, cifrado, titular, valido_ate, enviado_em, enviado_por
from dfe_certificado
where cnpj ~ '^[0-9]{14}$'
on conflict (cnpj) do nothing;

create table if not exists nfse_controle (
  cnpj text primary key check (cnpj ~ '^[0-9]{14}$'),
  ult_nsu bigint not null default 0,
  ultima_consulta timestamptz,
  proxima_consulta timestamptz,
  ultimo_status text,
  ultima_mensagem text,
  erros_seguidos integer not null default 0
);

create table if not exists nfse_documentos (
  chave text primary key,
  cnpj_consulta text not null,
  nsu bigint,
  papel text not null default 'outra' check (papel in ('emitida', 'recebida', 'outra')),
  numero text,
  data_emissao timestamptz,
  competencia date,
  prestador_cnpj text,
  prestador_nome text,
  tomador_doc text,
  tomador_nome text,
  valor_servico numeric(14, 2),
  valor_liquido numeric(14, 2),
  situacao text not null default 'autorizada' check (situacao in ('autorizada', 'cancelada', 'substituida')),
  xml text,
  capturado_em timestamptz not null default now()
);

create index if not exists nfse_documentos_data_idx on nfse_documentos (data_emissao desc);
create index if not exists nfse_documentos_papel_idx on nfse_documentos (cnpj_consulta, papel, data_emissao);

create table if not exists nfse_eventos (
  id text primary key, -- chave do documento + NSU
  chave_nfse text,
  cnpj_consulta text not null,
  nsu bigint,
  tipo_evento text,
  xml text,
  capturado_em timestamptz not null default now()
);

create index if not exists nfse_eventos_chave_idx on nfse_eventos (chave_nfse);

alter table nfse_controle enable row level security;
alter table nfse_documentos enable row level security;
alter table nfse_eventos enable row level security;

drop policy if exists "nfse_documentos_select" on nfse_documentos;
create policy "nfse_documentos_select" on nfse_documentos for select
  using (current_user_role() = 'diretor' or current_user_role()::text = 'contabilidade');
drop policy if exists "nfse_controle_select" on nfse_controle;
create policy "nfse_controle_select" on nfse_controle for select
  using (current_user_role() = 'diretor' or current_user_role()::text = 'contabilidade');

-- ============================================================
-- Recuperação de notas de entrada antigas (até 90 dias) pela consulta de NSU específico da SEFAZ (consNSU)
-- Rode no SQL Editor depois da 0103.
-- ============================================================
-- A leitura em sequência (distNSU) só anda para a frente: a SEFAZ recusa (656) quem pede um trecho que ela já
-- entregou ao CNPJ. Para buscar notas que ficaram para trás, a SEFAZ oferece a consulta de UM NSU específico,
-- feita para recuperar notas pontuais de até 90 dias, com limite de 20 consultas por hora por CNPJ.
-- Esta tabela guarda, por CNPJ, o andamento da recuperação: começa no ponto atual da leitura e volta NSU por NSU
-- até passar da data limite, pulando os NSUs que já temos, no máximo 12 consultas por hora (abaixo do limite).
-- Só a service role (backend) acessa.
-- ============================================================

create table if not exists dfe_recuperacao (
  cnpj text primary key check (cnpj ~ '^[0-9]{14}$'),
  ativa boolean not null default false,
  nsu_atual bigint not null default 0,      -- próximo NSU a consultar (vai diminuindo)
  nsu_inicial bigint,                       -- de onde a recuperação começou
  data_limite date,                         -- para quando as notas ficam mais antigas que esta data
  recuperadas integer not null default 0,   -- notas/eventos gravados
  puladas integer not null default 0,       -- NSUs que já tínhamos (sem consultar a SEFAZ)
  consultas integer not null default 0,
  antigas_seguidas integer not null default 0,
  hora_inicio timestamptz,                  -- início da janela de 1 hora do limite de consultas
  consultas_na_hora integer not null default 0,
  proxima timestamptz,                      -- não consulta antes disso (limite, 656, erro)
  ultimo_status text,
  ultima_mensagem text,
  erros_seguidos integer not null default 0,
  iniciada_em timestamptz,
  concluida_em timestamptz
);

alter table dfe_recuperacao enable row level security;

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

-- ============================================================
-- Observações do faturamento do mês: NFS-e e contratos de locação (fora dos XMLs)
-- Rode no SQL Editor depois da 0106.
-- ============================================================
-- Estas receitas não vêm em NF-e (são NFS-e de serviço e contratos de locação/renovação). Ficam numa lista
-- separada do mês, somadas abaixo do faturamento das notas no dashboard, sem entrar no KPI de faturamento.
-- Seed: faturamento de janeiro/2026 conforme a planilha "Faturamento JAN_2026".
-- ============================================================

create table if not exists faturamento_observacoes (
  id uuid primary key default gen_random_uuid(),
  ano smallint not null,
  mes smallint not null check (mes between 1 and 12),
  tipo text not null check (tipo in ('nfse', 'contrato_locacao')),
  numero text not null,
  cliente text not null,
  data_emissao date,
  valor numeric(14, 2) not null check (valor >= 0),
  observacao text,
  created_by uuid references profiles(id),
  created_at timestamptz not null default now(),
  unique (ano, mes, tipo, numero)
);

alter table faturamento_observacoes enable row level security;

drop policy if exists "faturamento_observacoes_select" on faturamento_observacoes;
create policy "faturamento_observacoes_select" on faturamento_observacoes for select
  using (current_user_role()::text = 'diretor');

drop policy if exists "faturamento_observacoes_insert" on faturamento_observacoes;
create policy "faturamento_observacoes_insert" on faturamento_observacoes for insert
  with check (current_user_role()::text = 'diretor');

drop policy if exists "faturamento_observacoes_delete" on faturamento_observacoes;
create policy "faturamento_observacoes_delete" on faturamento_observacoes for delete
  using (current_user_role()::text = 'diretor');

insert into faturamento_observacoes (ano, mes, tipo, numero, cliente, data_emissao, valor, observacao) values
  (2026, 1, 'nfse', '318', 'JONATHAN FERREIRA', '2026-01-06', 75.00, null),
  (2026, 1, 'nfse', '319', 'WGM LOCAÇOES', '2026-01-08', 1440.00, null),
  (2026, 1, 'nfse', '322', 'SPECLIGHT', '2026-01-08', 800.00, null),
  (2026, 1, 'nfse', '323', 'IGOR PALANO', '2026-01-19', 300.00, null),
  (2026, 1, 'nfse', '324', 'TRUPE DO FILME', '2026-01-19', 400.00, null),
  (2026, 1, 'nfse', '325', 'ARIEL', '2026-01-22', 400.00, null),
  (2026, 1, 'nfse', '326', 'UNIAO CENTRAL', '2026-01-22', 400.00, null),
  (2026, 1, 'nfse', '327', 'ALESSANDRA MASSAINI', '2026-01-27', 100.00, null),
  (2026, 1, 'nfse', '328', 'KAGB FILMES', '2026-01-28', 100.00, null),
  (2026, 1, 'nfse', '329', 'FORTES TECNOLOGIA', '2026-01-29', 150.00, 'Lançada como SAIDA na planilha; confirmar se é NFS-e.'),
  (2026, 1, 'contrato_locacao', '2026010705', 'DMP FILMES', '2026-01-07', 18797.00, 'Renovação CT'),
  (2026, 1, 'contrato_locacao', '2026010706', 'DMP FILMES', '2026-01-07', 19068.42, 'Renovação CT'),
  (2026, 1, 'contrato_locacao', '2026010707', 'THE BEST', '2026-01-07', 11629.20, 'Renovação CT'),
  (2026, 1, 'contrato_locacao', '2026010708', 'THE BEST', '2026-01-07', 8276.68, 'Renovação CT'),
  (2026, 1, 'contrato_locacao', '2026010709', 'THE BEST', '2026-01-07', 14591.02, 'Renovação CT'),
  (2026, 1, 'contrato_locacao', '2026010801', 'MARCO ANTONIO BARNETE', '2026-01-08', 6922.22, 'Renovação CT'),
  (2026, 1, 'contrato_locacao', '2026012901', 'MOVING TRACK', '2026-01-29', 18744.60, 'Renovação CT'),
  (2026, 1, 'contrato_locacao', '2026011503', 'CAIO AMARAL', '2026-01-15', 139.70, 'CT locação'),
  (2026, 1, 'contrato_locacao', '2026011504', 'WN EQUIPAMENTOS', '2026-01-15', 4106.05, 'CT locação'),
  (2026, 1, 'contrato_locacao', '2026011505', 'MARCEL GALLO', '2026-01-15', 2500.00, 'CT locação'),
  (2026, 1, 'contrato_locacao', '2026012001', '22 LOCAÇÕES', '2026-01-20', 349.50, 'CT locação'),
  (2026, 1, 'contrato_locacao', '2026012002', '23 LOCAÇÕES', '2026-01-20', 36.00, 'CT locação'),
  (2026, 1, 'contrato_locacao', '2026013001', 'SPACE ILUMINAÇÃO', '2026-01-30', 21602.34, 'CT locação')
on conflict (ano, mes, tipo, numero) do nothing;

-- ============================================================
-- Teste da celebração na TV: última NF lançada (qualquer origem, inclusive upload de XML).
-- Rode no SQL Editor depois da 0107. Pode ser removida depois do teste.
-- ============================================================
-- A TV não enxerga a tabela invoices, então esta função devolve só a NF mais recente
-- (id, número e valor) para quem tem acesso ao painel da TV.
-- Atenção: qualquer NF nova inserida em invoices conta, inclusive lotes de importação.

create or replace function ultima_nf_tv()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select case
    when current_user_has_role('financeiro') or current_user_role() = 'diretor' or current_user_role()::text = 'tv' then
      (select jsonb_build_object('id', i.id, 'numero_nf', i.numero_nf, 'valor', i.valor)
         from invoices i
        where i.excluida = false
        order by i.created_at desc
        limit 1)
    else null
  end;
$$;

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

-- ============================================================
-- Orçamentos da Assistência Técnica: o faturista passa a ver os pendentes
-- Rode no SQL Editor depois da 0109.
-- ============================================================

drop policy if exists "assistencia_orcamentos_select" on assistencia_orcamentos;
create policy "assistencia_orcamentos_select" on assistencia_orcamentos for select
  using (current_user_role()::text in ('diretor', 'financeiro', 'faturista'));

-- ============================================================
-- Orçamentos da Assistência Técnica: leitura também para quem tem o módulo como extra
-- Rode no SQL Editor depois da 0110.
-- ============================================================
-- A 0110 só olhava o papel principal (current_user_role). Um usuário com Faturista ou Financeiro
-- como módulo extra (modulos_extra) não via os orçamentos. Agora usa o mesmo critério das demais tabelas.

drop policy if exists "assistencia_orcamentos_select" on assistencia_orcamentos;
create policy "assistencia_orcamentos_select" on assistencia_orcamentos for select
  using (
    current_user_role()::text = 'diretor'
    or current_user_has_role('faturista')
    or current_user_has_role('financeiro')
  );

-- ============================================================
-- Painel da TV: orçamentos da Assistência Técnica aguardando faturamento
-- Rode no SQL Editor depois da 0111.
-- ============================================================
-- A TV não lê a tabela assistencia_orcamentos diretamente. Esta função devolve a lista dos pendentes
-- (número da OS, cliente, total e quando chegou) para quem tem acesso ao painel da TV.
-- Mesmos papéis da painel_tv: financeiro, diretor e tv.

create or replace function orcamentos_pendentes_tv()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select case
    when current_user_has_role('financeiro') or current_user_role()::text in ('diretor', 'tv') then
      coalesce(
        (select jsonb_agg(
                  jsonb_build_object(
                    'numero_os', o.numero_os,
                    'cliente_nome', o.cliente_nome,
                    'total', o.total,
                    'created_at', o.created_at
                  )
                  order by o.created_at desc
                )
           from assistencia_orcamentos o
          where o.status = 'pendente'),
        '[]'::jsonb
      )
    else null
  end;
$$;

-- ============================================================
-- Orçamentos da Assistência Técnica: PDF do orçamento (para o faturista emitir a NF)
-- Rode no SQL Editor depois da 0112.
-- ============================================================
-- O PDF fica no bucket "pedidos", em orcamentos-at/<id_externo>/. O faturista baixa e emite a NF.
-- Orçamentos enviados antes desta migration não têm PDF (arquivo_path fica vazio).

alter table assistencia_orcamentos add column if not exists arquivo_path text;
alter table assistencia_orcamentos add column if not exists arquivo_nome text;

-- ============================================================
-- Orçamentos da Assistência Técnica: ações do faturista (como nos pedidos do CRM)
-- Rode no SQL Editor depois da 0113.
-- ============================================================
-- Status: pendente -> faturado (com número da NF), ou pendente -> devolvido (o técnico corrige e reenvia).
-- Etapa (só com status pendente): enviado -> em_processo (início da operação).
-- A devolução é a única forma de o técnico editar um orçamento já recebido.

alter table assistencia_orcamentos drop constraint if exists assistencia_orcamentos_status_check;
alter table assistencia_orcamentos add constraint assistencia_orcamentos_status_check
  check (status in ('pendente', 'devolvido', 'faturado', 'cancelado'));

alter table assistencia_orcamentos add column if not exists etapa text not null default 'enviado';
alter table assistencia_orcamentos drop constraint if exists assistencia_orcamentos_etapa_check;
alter table assistencia_orcamentos add constraint assistencia_orcamentos_etapa_check
  check (etapa in ('enviado', 'em_processo'));

alter table assistencia_orcamentos add column if not exists devolvido_motivo text;
alter table assistencia_orcamentos add column if not exists devolvido_em timestamptz;
alter table assistencia_orcamentos add column if not exists nf_numero text;
alter table assistencia_orcamentos add column if not exists faturado_em timestamptz;

create or replace function orcamento_at_acao(p_id uuid, p_acao text, p_valor text default null)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  o assistencia_orcamentos%rowtype;
begin
  if not (current_user_has_role('faturista') or current_user_has_role('financeiro')) then
    raise exception 'Sem permissão para agir sobre orçamentos da Assistência Técnica.';
  end if;

  select * into o from assistencia_orcamentos where id = p_id for update;
  if not found then
    raise exception 'Orçamento não encontrado.';
  end if;

  if p_acao = 'iniciar' then
    if o.status <> 'pendente' or o.etapa <> 'enviado' then
      raise exception 'Este orçamento não pode iniciar o processo agora.';
    end if;
    update assistencia_orcamentos set etapa = 'em_processo', updated_at = now() where id = p_id;

  elsif p_acao = 'devolver' then
    if o.status <> 'pendente' then
      raise exception 'Só dá para devolver um orçamento pendente.';
    end if;
    if coalesce(trim(p_valor), '') = '' then
      raise exception 'Informe o motivo da devolução.';
    end if;
    update assistencia_orcamentos
       set status = 'devolvido', devolvido_motivo = trim(p_valor), devolvido_em = now(),
           etapa = 'enviado', updated_at = now()
     where id = p_id;

  elsif p_acao = 'faturar' then
    if o.status <> 'pendente' then
      raise exception 'Só dá para faturar um orçamento pendente.';
    end if;
    if coalesce(trim(p_valor), '') = '' then
      raise exception 'Informe o número da NF.';
    end if;
    update assistencia_orcamentos
       set status = 'faturado', nf_numero = trim(p_valor), faturado_em = now(), updated_at = now()
     where id = p_id;

  else
    raise exception 'Ação desconhecida.';
  end if;

  return jsonb_build_object('ok', true);
end;
$$;

-- ============================================================
-- Orçamentos da Assistência Técnica: XML da NF anexado (para a AT buscar do lado deles)
-- Rode no SQL Editor depois da 0114.
-- ============================================================
-- Depois de faturar, o faturista anexa o XML da NF emitida. O arquivo fica no bucket "pedidos",
-- em orcamentos-at/<id_externo>/. A AT consulta o XML pela API (GET com id_externo).

alter table assistencia_orcamentos add column if not exists xml_path text;
alter table assistencia_orcamentos add column if not exists xml_nome text;
alter table assistencia_orcamentos add column if not exists xml_anexado_em timestamptz;

-- O faturista envia o XML direto pelo navegador, só dentro da pasta de orçamentos da AT.
drop policy if exists "orcamentos_at_xml_insert" on storage.objects;
create policy "orcamentos_at_xml_insert" on storage.objects for insert
  with check (
    bucket_id = 'pedidos'
    and name like 'orcamentos-at/%'
    and (current_user_has_role('faturista') or current_user_has_role('financeiro'))
  );

create or replace function orcamento_at_anexar_xml(p_id uuid, p_path text, p_nome text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  o assistencia_orcamentos%rowtype;
begin
  if not (current_user_has_role('faturista') or current_user_has_role('financeiro')) then
    raise exception 'Sem permissão para anexar XML em orçamentos da Assistência Técnica.';
  end if;

  select * into o from assistencia_orcamentos where id = p_id for update;
  if not found then
    raise exception 'Orçamento não encontrado.';
  end if;
  if o.status <> 'faturado' then
    raise exception 'Só dá para anexar o XML depois de faturar o orçamento.';
  end if;
  if p_path is null or left(p_path, 13) <> 'orcamentos-at/' then
    raise exception 'Arquivo inválido para este orçamento.';
  end if;

  update assistencia_orcamentos
     set xml_path = p_path, xml_nome = p_nome, xml_anexado_em = now(), updated_at = now()
   where id = p_id;

  return jsonb_build_object('ok', true);
end;
$$;

-- ============================================================
-- Painel da TV: orçamentos da AT faturados hoje aparecem em "Faturados hoje"
-- Rode no SQL Editor depois da 0115.
-- ============================================================
-- Antes, orcamentos_pendentes_tv devolvia só os orçamentos pendentes. Quando o faturista faturava
-- um orçamento da AT, ele sumia da coluna "Recebido" e nunca entrava em "Faturados hoje".
-- Agora a função também devolve os orçamentos faturados hoje (com o número da NF).
-- O campo status separa os dois: 'pendente' (Recebido) e 'faturado' (Faturados hoje).

create or replace function orcamentos_pendentes_tv()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select case
    when current_user_has_role('financeiro') or current_user_role()::text in ('diretor', 'tv') then
      coalesce(
        (select jsonb_agg(
                  jsonb_build_object(
                    'numero_os', o.numero_os,
                    'cliente_nome', o.cliente_nome,
                    'total', o.total,
                    'created_at', o.created_at,
                    'status', o.status,
                    'nf_numero', o.nf_numero,
                    'faturado_em', o.faturado_em
                  )
                  order by o.created_at desc
                )
           from assistencia_orcamentos o
          where o.status = 'pendente'
             or (o.status = 'faturado'
                 and (o.faturado_em at time zone 'America/Sao_Paulo')::date
                     = (now() at time zone 'America/Sao_Paulo')::date)),
        '[]'::jsonb
      )
    else null
  end;
$$;

-- ============================================================
-- Painel da TV: notas fiscais emitidas hoje aparecem em "Faturados hoje"
-- Rode no SQL Editor depois da 0116.
-- ============================================================
-- As notas importadas por XML (tabela invoices) não estavam ligadas a um pedido, então a coluna
-- "Faturados hoje" não as mostrava. Esta função devolve as notas com data de emissão de hoje.
-- Ficam de fora: notas excluídas, canceladas, transferências entre filiais e notas de pedidos
-- que já aparecem como faturados (para não contar duas vezes).
-- Mesmos papéis da painel_tv: financeiro, diretor e tv. Para a TV, o cliente vem só com as iniciais.

create or replace function notas_faturadas_hoje_tv()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select case
    when current_user_has_role('financeiro') or current_user_role()::text in ('diretor', 'tv') then
      coalesce(
        (select jsonb_agg(
                  jsonb_build_object(
                    'id', n.id,
                    'numero_nf', n.numero_nf,
                    'tipo_operacao', n.tipo_operacao,
                    'cliente', case when current_user_role()::text = 'tv' then iniciais_cliente(n.cliente) else n.cliente end,
                    'vendedor', coalesce(v.nome, 'Sem vendedor'),
                    'valor', n.valor,
                    'afeta_faturamento', n.afeta_faturamento,
                    'created_at', n.created_at
                  )
                  order by n.created_at desc
                )
           from invoices n
           left join vendedores v on v.id = n.vendedor_id
          where n.excluida = false
            and n.tipo_operacao <> 'Cancelada'
            and upper(n.tipo_operacao) not in ('TRANSFERÊNCIA', 'TRANSFERENCIA')
            and n.data_emissao = (now() at time zone 'America/Sao_Paulo')::date
            and not exists (
              select 1 from pedidos p
               where p.numero_nf = n.numero_nf and p.status = 'faturado'
            )),
        '[]'::jsonb
      )
    else null
  end;
$$;

-- ============================================================
-- Consulta à Bianca: PDF do pedido vai junto, e a resposta pode ser só texto
-- Rode no SQL Editor depois da 0117.
-- ============================================================
-- 1) A consulta guarda o PDF do pedido no momento do envio (snapshot): se o pedido for
--    editado depois, a Bianca continua vendo o PDF que foi perguntado.
alter table pedido_orientacoes add column if not exists pedido_arquivo_path text;
alter table pedido_orientacoes add column if not exists pedido_arquivo_nome text;

-- Consultas ainda sem resposta recebem o PDF atual do pedido.
update pedido_orientacoes o
   set pedido_arquivo_path = p.arquivo_path,
       pedido_arquivo_nome = p.arquivo_nome
  from pedidos p
 where p.id = o.pedido_id
   and o.respondido_em is null
   and o.pedido_arquivo_path is null;

-- 2) A consulta fica "respondida" quando tem data de resposta, com ou sem anexo.
--    (Nada a mudar no banco para isso: o app passa a usar respondido_em.)
