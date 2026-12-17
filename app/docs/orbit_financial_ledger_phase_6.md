# Orbit — ledger financeiro — Fase 6

## Escopo implementado

A Fase 6 materializa créditos normais e complementares de cartão de crédito e
aplica esses créditos automaticamente, em ordem FIFO, ao fechamento de faturas
futuras. O backend permanece como autoridade de geração e aplicação.

## Modelo persistido

- `creditCards/{cardId}/credits/{creditId}`: geração imutável e append-only,
  vinculada à fatura, ao pagamento, à correção, à revisão e ao comando de origem.
- `creditCards/{cardId}/creditApplications/{applicationId}`: aplicação imutável,
  vinculada ao crédito de origem, fatura de destino, revisão e comando.
- O saldo é uma projeção derivada: `originalAmountCents - soma(applications)`.
  O documento original do crédito não é atualizado durante o consumo.

Os IDs são determinísticos por origem, revisão e destino. Valores são inteiros
em centavos. Créditos complementares geram novos documentos; nunca alteram o
crédito anterior.

## FIFO e atomicidade

`closeCreditCardInvoice` lê créditos e aplicações dentro da mesma transação que
fecha a fatura. Ordena créditos por `createdAt` e usa `creditId` como desempate.
Cada aplicação é criada antes de materializar o residual final. Retries retornam
o resultado persistido em `financialCommands`; comandos divergentes conflitam.

Crédito não cria pagamento, charge, despesa, acerto ou movimentação bancária.
Cartões inativos ou encerrados preservam integralmente o ledger. Cartões de
saldo não participam do fluxo de faturas e, portanto, não consomem estes créditos.

## Limite desta fase

Redução ou eliminação de entitlement depois que um crédito já foi gerado exige
recuperação/compensação. Esse caminho permanece bloqueado por
`invoice_credit_recovery_not_supported`, pois pertence à Fase 7.
