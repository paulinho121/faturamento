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
