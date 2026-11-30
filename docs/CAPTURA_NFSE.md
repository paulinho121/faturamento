# Captura das NFS-e do Sistema Nacional (ADN)

O sistema lê do **Ambiente de Dados Nacional** da NFS-e (`adn.nfse.gov.br`) as notas fiscais de serviço **emitidas** e **recebidas** por cada CNPJ da empresa, usando o certificado A1 do próprio CNPJ. É o mesmo princípio da captura das notas de entrada da SEFAZ: leitura em sequência pelo **NSU** de cada CNPJ, sem repetir nota.

Só aparecem as NFS-e do **emissor nacional** (o portal `nfse.gov.br`). Filial que emite pelo sistema próprio da prefeitura não tem as notas no ADN.

## Antes de usar

1. Rode no SQL Editor do Supabase a migration `0103_certificados_e_nfse.sql` (depois da `0102`). Ela:
   - passa a aceitar **um certificado por CNPJ** (`dfe_certificados`) e copia o certificado que já estava guardado;
   - cria `nfse_controle` (NSU e horários por CNPJ), `nfse_documentos` (as notas, com o XML) e `nfse_eventos` (cancelamentos e outros eventos).
2. Em **Certificado digital**, envie o certificado A1 da filial que emite as NFS-e (o de SP, por exemplo). Ele **soma** aos certificados existentes. Enviar de novo o mesmo CNPJ substitui o anterior.

## Como funciona

- Chamada: `GET https://adn.nfse.gov.br/contribuintes/DFe/{NSU}?cnpjConsulta={CNPJ}`, autenticada só pelo certificado (mTLS).
- Cada resposta traz até 50 documentos (`LoteDFe`): NFS-e (`TipoDocumento` = `NFSE`) e eventos. O XML vem compactado (gzip + base64) e é guardado aberto.
- A nota fica como **emitida** quando o prestador é o CNPJ consultado, e como **recebida** quando o tomador é o CNPJ. O evento de cancelamento (`e101101`) marca a nota como **cancelada**; o de substituição (`e105102`), como **substituída**.
- Cada consulta usa o certificado do próprio CNPJ. Sem ele, usa um da **mesma raiz** (8 primeiros dígitos). Sem nenhum da mesma raiz, o CNPJ não é consultado.

### Cautela (o manual oficial exige login e o Swagger só abre com certificado)

O contrato foi montado pela lista oficial de endereços do gov.br e por implementações de código aberto já usadas em produção. Por isso a rotina é defensiva:

- no máximo **10 páginas** por rodada;
- depois de chegar ao fim, **1 hora** de espera para o CNPJ;
- na primeira resposta fora do esperado, **para**, guarda o começo da resposta em "última mensagem" e espera 2h (4h, 8h… até 24h se o erro se repetir);
- nunca grava a mesma nota duas vezes (a chave de acesso é única);
- "nenhum documento" (HTTP 404 com `E2230`, ou lote vazio) é tratado como **em dia**, não como erro.

## Onde ver

- **Certificado digital → Captura de NFS-e (Sistema Nacional):** totais, situação por CNPJ, NSU e o botão **Buscar NFS-e agora** (só o diretor). A contabilidade também abre esta tela: vê os certificados e a situação das capturas e pode **enviar certificados**; remover e buscar continuam com o diretor.
- **NFS-e** (menu do diretor e da contabilidade): lista com filtros (período, emitidas/recebidas, situação, busca), total autorizado do filtro e download do XML (individual e .zip).
- **IRPJ e CSLL:** abaixo da tabela, o total de NFS-e emitidas por mês, para comparar com a linha de serviços. Por enquanto **não substitui** a linha (o sistema já tem algumas NFS-e lançadas à mão e locações em NF-e; trocar direto poderia contar em dobro).

## Agendador (depois do primeiro teste)

Faça primeiro uma busca manual pelo botão e confira o resultado. Só então crie o agendamento, separado do da SEFAZ:

```sql
select cron.schedule('nfse-sync', '7 * * * *', $$
  select net.http_get(
    url := 'https://faturamentomcit.vercel.app/api/dfe-sync?fonte=nfse',
    headers := '{"x-sync-secret": "SEU_SEGREDO"}'::jsonb,
    timeout_milliseconds := 55000) $$);
```

Uma vez por hora basta: a rotina não consulta antes do horário liberado de cada CNPJ.

## Variáveis opcionais (Vercel)

- `NFSE_AMBIENTE=homologacao` usa `adn.producaorestrita.nfse.gov.br` (testes).
- `NFSE_ADN_URL` troca a base da API (ex.: se o gov.br mudar o endereço).
- `DFE_ACEITAR_CADEIA_ICP=1` só se a conexão falhar pela cadeia de certificados do governo (vale também para a SEFAZ).
