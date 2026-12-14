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
