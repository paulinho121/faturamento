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
