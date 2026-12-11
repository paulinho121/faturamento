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
