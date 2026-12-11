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
