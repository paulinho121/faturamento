-- ============================================================
-- Orçamentos da Assistência Técnica: o faturista passa a ver os pendentes
-- Rode no SQL Editor depois da 0109.
-- ============================================================

drop policy if exists "assistencia_orcamentos_select" on assistencia_orcamentos;
create policy "assistencia_orcamentos_select" on assistencia_orcamentos for select
  using (current_user_role()::text in ('diretor', 'financeiro', 'faturista'));
