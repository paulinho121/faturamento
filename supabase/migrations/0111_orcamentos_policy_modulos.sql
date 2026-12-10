-- ============================================================
-- Orçamentos da Assistência Técnica: leitura também para quem tem o módulo como extra
-- Rode no SQL Editor depois da 0110.
-- ============================================================
-- A 0110 só olhava o papel principal (current_user_role). Um usuário com Faturista ou Financeiro
-- como módulo extra (modulos_extra) não via os orçamentos. Agora usa o mesmo critério das demais tabelas.

drop policy if exists "assistencia_orcamentos_select" on assistencia_orcamentos;
create policy "assistencia_orcamentos_select" on assistencia_orcamentos for select
  using (
    current_user_role()::text = 'diretor'
    or current_user_has_role('faturista')
    or current_user_has_role('financeiro')
  );
