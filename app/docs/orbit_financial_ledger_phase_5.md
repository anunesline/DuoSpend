# Orbit — Fase 5: faturas reabertas

Este documento registra a implementação técnica. As regras de produto continuam
definidas exclusivamente em `orbit_financial_contract.md`.

## Protocolo

- `reopenCreditCardInvoice`: somente o titular, com confirmação, motivo,
  `commandId` e `expectedRevision`. Uma fatura histórica só é convertida para o
  ledger individualizado quando existe a operação de pagamento original.
- `amendReopenedCreditCardPurchase`: corrige uma charge vinculada sem excluir o
  documento original, atualiza a projeção da compra e registra antes/depois em
  `financialOperations`.
- `closeCreditCardInvoice`: calcula em centavos
  `obrigação - pagamentos aplicados`. Residual positivo permanece a pagar;
  residual zero encerra sem débito; residual negativo cria crédito rastreável no
  cartão.
- `payCreditCardInvoice`: cada pagamento possui documento imutável próprio e
  debita somente o valor solicitado até o residual. Pagamentos parciais e
  complementares não reutilizam `invoice-payment:v1`.
- `getCreditCardInvoiceHistory`: leitura autorizada dos pagamentos e eventos da
  fatura para a interface Flutter.

Todos os comandos persistem fingerprint do payload. Retry idêntico retorna o
resultado original; payload divergente com o mesmo identificador é conflito.
As projeções usam `invoiceRevision` para controle otimista.

## Compatibilidade

Documentos antigos continuam legíveis. Ao reabrir uma fatura antiga paga, o
backend exige `financialOperations/{cardId}:{invoiceId}:invoice-payment:v1` em
estado aplicado e cria, no mesmo commit da reabertura, um pagamento imutável
ligado a essa evidência. Na ausência dela, a operação é bloqueada; nenhum
pagamento é reconstruído por inferência de `paidAt`, `paymentWalletId`, limite
ou saldo de carteira.

## Limites desta fase

A aplicação FIFO de créditos em faturas futuras, recuperação de créditos já
consumidos e compensações restritas permanecem fora da Fase 5. Para impedir uma
alteração insegura sem esse protocolo, nova reabertura de fatura que já gerou
crédito é bloqueada até a fase correspondente.
