-- ============================================================
-- Orçamentos da Assistência Técnica: PDF do orçamento (para o faturista emitir a NF)
-- Rode no SQL Editor depois da 0112.
-- ============================================================
-- O PDF fica no bucket "pedidos", em orcamentos-at/<id_externo>/. O faturista baixa e emite a NF.
-- Orçamentos enviados antes desta migration não têm PDF (arquivo_path fica vazio).

alter table assistencia_orcamentos add column if not exists arquivo_path text;
alter table assistencia_orcamentos add column if not exists arquivo_nome text;
