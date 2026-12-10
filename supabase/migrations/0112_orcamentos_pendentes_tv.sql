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
