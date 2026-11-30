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
