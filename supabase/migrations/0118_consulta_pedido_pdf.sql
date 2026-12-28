-- ============================================================
-- Consulta à Bianca: PDF do pedido vai junto, e a resposta pode ser só texto
-- Rode no SQL Editor depois da 0117.
-- ============================================================
-- 1) A consulta guarda o PDF do pedido no momento do envio (snapshot): se o pedido for
--    editado depois, a Bianca continua vendo o PDF que foi perguntado.
alter table pedido_orientacoes add column if not exists pedido_arquivo_path text;
alter table pedido_orientacoes add column if not exists pedido_arquivo_nome text;

-- Consultas ainda sem resposta recebem o PDF atual do pedido.
update pedido_orientacoes o
   set pedido_arquivo_path = p.arquivo_path,
       pedido_arquivo_nome = p.arquivo_nome
  from pedidos p
 where p.id = o.pedido_id
   and o.respondido_em is null
   and o.pedido_arquivo_path is null;

-- 2) A consulta fica "respondida" quando tem data de resposta, com ou sem anexo.
--    (Nada a mudar no banco para isso: o app passa a usar respondido_em.)
