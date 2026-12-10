# Integração Assistência Técnica → Faturamento

> **RASCUNHO.** Falta confirmar um ponto, marcado com **[CONFIRMAR]**: se a NFS-e entra no KPI de faturamento ou só no bloco de observações.

Guia para o programador do sistema da assistência técnica (AT). Objetivo: quando a AT emitir uma **NF-e de peças** ou uma **NFS-e de serviço**, o sistema dela envia a nota para o nosso sistema de faturamento, que a registra sem digitação manual.

## Como funciona (resumo)

```
Sistema da AT ──POST /api/assistencia-nota (JSON)──▶ Sistema de Faturamento
              ◀── 201 { "ok": true, ... } ─────────────
```

- A chamada é **de servidor para servidor** (back-end da AT → nosso endereço). **Nunca** chame direto do navegador: o segredo de acesso vazaria.
- Um único endereço recebe os dois tipos de nota. O campo `tipo` diz qual é.

## O que combinar com a gente antes de começar

| Item | Quem fornece |
|---|---|
| **Endereço (URL)**: `https://faturamentomcit.vercel.app/api/assistencia-nota` | Nós |
| **Segredo** (`x-webhook-secret`), exclusivo da AT | Nós, por canal seguro |
| **CNPJ emissor** das NF-es de peças: **05.502.390/0003-83** (filial SP) | Nós |

## Passo a passo

### 1. Guardar a URL e o segredo no servidor da AT
```
FATURAMENTO_AT_URL=https://faturamentomcit.vercel.app/api/assistencia-nota
FATURAMENTO_AT_SECRET=<o segredo que enviamos>
```
Nada disso pode ir para o código do front-end.

### 2. Teste de conexão (não cria nada)
Um `GET` no mesmo endereço, com o header do segredo:
```bash
curl "$FATURAMENTO_AT_URL" -H "x-webhook-secret: $FATURAMENTO_AT_SECRET"
# esperado: {"ok":true}
```
`401` = segredo errado. `500` = configuração do nosso lado (avise a gente).

### 3. Enviar uma NF-e de peças (`tipo: "nfe_pecas"`)
Enviamos o **XML completo da NF-e autorizada** (o arquivo `procNFe`, que contém a tag `<protNFe>` com `cStat` 100). **Não basta o DANFE em PDF**: o XML traz os itens, e são os itens que alimentam o refinamento comercial.

| Campo | Obrigatório | Descrição |
|---|---|---|
| `tipo` | sim | `"nfe_pecas"` |
| `id_externo` | **recomendado** | Identificador da nota no sistema da AT (até 100 caracteres). Trava contra duplicidade: reenviar o mesmo `id_externo` não cria outra nota |
| `xml_base64` | sim | Conteúdo do XML `procNFe` em base64 (sem o prefixo `data:`) |
| `observacao` | não | Texto livre (até 1000 caracteres) |

Exemplo:
```json
{
  "tipo": "nfe_pecas",
  "id_externo": "AT-PEÇAS-000123",
  "observacao": "Peças da OS 000123",
  "xml_base64": "PD94bWwgdmVyc2lvbj0iMS4wIj8+..."
}
```

Regras:
- A nota precisa estar **autorizada** (`cStat` 100). Notas canceladas, denegadas ou só com DANFE são recusadas (400).
- O **CNPJ do emissor** (tag `emit/CNPJ`) precisa ser o da filial SP (05502390000383), senão a resposta é 404.
- Se a AT **cancelar** a nota depois de enviada, avise a gente (ainda não há evento de cancelamento automático nesta versão).

### 4. Enviar uma NFS-e de serviço (`tipo: "nfse_servico"`)
A NFS-e não tem itens, então basta enviar os dados da nota (sem XML).

| Campo | Obrigatório | Descrição |
|---|---|---|
| `tipo` | sim | `"nfse_servico"` |
| `id_externo` | **recomendado** | Identificador no sistema da AT (até 100 caracteres) |
| `numero` | sim | Número da NFS-e (somente dígitos, até 12) |
| `data_emissao` | sim | Data da emissão, no formato `AAAA-MM-DD` |
| `cliente` | sim | Nome do tomador (até 200 caracteres) |
| `valor` | sim | Valor do serviço em reais, número com ponto decimal (ex.: `1250.00`). Não pode ser negativo |
| `observacao` | não | Texto livre (até 1000 caracteres) |

Exemplo:
```json
{
  "tipo": "nfse_servico",
  "id_externo": "AT-OS-000123-NFSE",
  "numero": "345",
  "data_emissao": "2026-12-08",
  "cliente": "CINEMA EXEMPLO LTDA",
  "valor": 1250.00,
  "observacao": "Manutenção do projetor, OS 000123"
}
```

Como isso entra no faturamento: a NFS-e aparece no bloco **"Observações do mês"** do dashboard, somada ao total com observações. **Ela não entra no KPI de faturamento** **[CONFIRMAR]**.

### 5. Tratar a resposta
| Código | Significado | O que a AT deve fazer |
|---|---|---|
| **201** | Nota registrada. Corpo: `{ "ok": true, "tipo": "...", "numero": "..." }` | Marcar a nota como enviada e guardar o `numero` |
| **409** | Essa nota já foi enviada (mesmo `id_externo` ou, no caso da NF-e, mesma chave). Corpo: `{ "error": "...", "duplicado": true }` | Tratar como **sucesso** ("já enviada"). Não é erro e não duplica nada |
| **400** | Campo faltando ou inválido, nota não autorizada, XML que não é NF-e, ou data/valor fora do formato. A mensagem vem em `error` | Corrigir o dado e reenviar |
| **404** | CNPJ do emissor não é o da filial SP | Avisar a nossa equipe |
| **401** | Segredo ausente ou errado | Conferir `FATURAMENTO_AT_SECRET` |
| **405** | Não foi usado `POST` (exceto o `GET` de teste) | Corrigir o método |
| **500 / timeout** | Falha nossa ou de rede | Pode **tentar de novo com segurança** (ver abaixo) |

Qualquer erro vem como `{ "error": "mensagem em português" }`.

## Regras importantes

- **Duplicidade:** o sistema trava pelo `id_externo` e, no caso da NF-e, pela chave de acesso (44 dígitos). Repetir a mesma chamada responde `409` e não cria nada.
- **Reenvio seguro:** se a chamada falhar por timeout ou `500`, pode repetir. Se a primeira tinha chegado, a repetição volta `409`.
- **Tamanho do XML:** o envio em base64 aumenta o tamanho em cerca de 33%. A hospedagem aceita até 4,5 MB por requisição. Notas acima disso, avise a gente.
- **Valores:** o valor da NF-e é o `vNF` do XML. A NFS-e é o valor informado no campo `valor`.
- **Segredo:** sempre no header `x-webhook-secret`, só por HTTPS. Se vazar, avise a gente para trocarmos.

## Para a nossa equipe (não envie à AT)

- Criar o endpoint `api/assistencia-nota.ts` com o segredo `AT_WEBHOOK_SECRET` (variável nova na Vercel).
- NF-e de peças: parsear o XML e inserir em `invoices` com o mesmo tratamento do upload do faturista (filial pelo CNPJ emissor, `tipo_operacao` pela natureza da operação, `afeta_faturamento` pela regra padrão). Se a regra não bater, a nota entra como "Saída" e a equipe revisa.
- NFS-e de serviço: inserir em `faturamento_observacoes` (tipo `nfse`, ano e mês pela data de emissão). É tabela de diretor, então o endpoint usa a chave de serviço.
- CNPJ emissor confirmado: filial SP (05502390000383). Falta confirmar se as NF-es de peças contam como venda.
