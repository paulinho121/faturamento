# Devoluções de venda

Tela **Devoluções** (`/devolucoes`), para faturista, financeiro, diretor e contabilidade.

## Antes de usar

Rode no SQL Editor a migration `0105_devolucoes_venda.sql` (depois da `0104`). Ela:

- cria o tipo de operação **Devolução de Venda** (não conta no faturamento);
- **reclassifica** as notas já lançadas cujas linhas do XML são todas de devolução de venda (CFOP 1201, 1202, 1410, 1411, 2201, 2202, 2410, 2411) — por exemplo, as que entraram como "Retorno de demo" — para **Devolução de Venda**;
- cria `devolucoes_venda` e já registra essas notas, vinculando à nota de venda quando o XML traz a referência (`refNFe`).

## Os dois tipos de devolução

| Quem emite | CFOP | Como entra |
| --- | --- | --- |
| **A empresa** (nota de entrada própria da devolução) | 1202, 2202… | Lançada normalmente em Operações (upload do XML). O tipo já vem como **Devolução de Venda** pelo CFOP e a devolução aparece sozinha na tela. |
| **O cliente** (contribuinte que emite a nota de devolução contra a empresa) | 5202, 6202… | Na tela Devoluções, botão **Anexar XML de devolução do cliente** (aceita vários arquivos). |

Em ambos, a devolução é **vinculada à nossa nota de venda**: automaticamente quando o XML referencia a nota (refNFe); senão, pelo botão **Vincular venda** (busca por número da NF ou nome do cliente). A tela mostra se a devolução é total ou parcial em relação à venda.

## Onde a devolução conta

- **IRPJ e CSLL:** linha "Devoluções de vendas" e "IPI s/ devolução", pelo CFOP (emitidas pela empresa) e pelo XML anexado (emitidas pelo cliente).
- **Impostômetro:** a nota do cliente anexada é lida como nota de entrada (reduz o débito pelo CFOP).
- **Faturamento:** a nota "Devolução de Venda" não conta no faturamento (como os demais retornos).

## Cuidados

- O XML anexado precisa ter a empresa como **destinatário**; nota emitida pela própria empresa deve ser lançada em Operações.
- Se a mesma nota do cliente também chegar pela captura automática da SEFAZ, ela não é contada duas vezes (a chave de acesso é a mesma).
- Só as devoluções anexadas pelo cliente podem ser removidas na tela; a da empresa sai junto quando a nota de entrada é excluída.
