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
