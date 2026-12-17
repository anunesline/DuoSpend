# Orbit — ledger financeiro — Fase 7

## Recuperação por causa

Correções que reduzem entitlement materializam `creditInvalidations` por crédito
e revisão. A parcela invalidada ainda disponível deixa de participar do FIFO. A
parcela correspondente a aplicações ativas gera `creditRecoveries`, uma por
aplicação e causa, com `recoveryId` determinístico.

Créditos complementares mais recentes são invalidados antes das camadas mais
antigas. Dentro do crédito, o disponível é invalidado antes de gerar obrigação
de recuperação. Essa ordenação não altera o FIFO de consumo.

As projeções seguem o contrato em centavos:

```text
E = G - I
available = max(0, E - A_active)
recoveryRequired = max(0, A_active - E)
recoveryPending_r = R_due_r - R_paid_r - R_cancelled_r
```

## Eventos append-only

- `creditInvalidations`: redução de entitlement por correção/revisão.
- `creditRecoveries`: obrigação imutável por crédito, aplicação e causa.
- `creditRecoveryPayments`: parcelas explicitamente recuperadas.
- `creditApplicationReversals`: reversões compensatórias de aplicações.
- `creditRecoveryCancellations`: cancelamento apenas da parcela pendente.
- `restrictedRecoveryCompensations`: compensação somente da parcela paga.

Nenhum desses eventos apaga ou altera crédito, aplicação, pagamento ou evento
anterior. IDs determinísticos, `commandId`, fingerprint e revisão do cartão
protegem retry e concorrência.

## Integração

Fatura beneficiária aberta recebe o residual recuperável no mesmo commit. Para
fatura paga, o valor é registrado como obrigação futura do cartão, sem débito
bancário automático. Compensações restritas não entram no FIFO, não pagam
faturas, não alteram limite, carteira, `memberShares` ou acertos e permanecem
restritas mesmo em cartão inativo ou encerrado.
