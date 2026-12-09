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
