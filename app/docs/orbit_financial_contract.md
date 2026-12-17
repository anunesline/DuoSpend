# Orbit — contrato financeiro e de cartões compartilhados

**Status:** contrato consolidado com decisões do Product Owner até a Missão 04.  
**Escopo:** transações efetivadas, correções, estornos, cartões, faturas,
responsabilidade compartilhada e acertos entre membros.  
**Não é um registro de implementação.** Pontos marcados como *decisão em
aberto* não autorizam mudança de comportamento.

## 1. Princípios aprovados

1. A transação corrigida continua como um único lançamento normal, mostrando
   o estado atual nas listas e relatórios.
2. Liquidação, correções e estornos continuam acessíveis no detalhe. Nenhuma
   correção apaga ou sobrescreve o histórico financeiro.
3. Corrigir pagador inclui meio e origem financeira; não é trocar somente um
   identificador.
4. Transação efetivada não muda de `walletId`. A migração entre carteiras está
   bloqueada até decisão específica do Product Owner.
5. Crédito e fatura obedecem contrato próprio; nunca são débito comum de conta.
6. Uma compra gera uma única despesa e, quando aplicável, uma única charge e
   uma única fatura. Acertos internos nunca criam nova despesa.

## 2. Papéis independentes no cartão compartilhado

| Papel | Estado atual | Contrato consolidado |
|---|---|---|
| Titular | `CreditCardModel.ownerMemberId` | Proprietário do cartão e titular da fatura. |
| Usuário da compra | Não há campo; `createdByUserId` é autoria do registro | `cardUsedByMemberId`. |
| Pagador efetivo | `paidByMemberId` | Quem responde pelo instrumento: normalmente o titular da fatura ou do saldo. |
| Origem financeira | `paymentMethod` e `paymentSourceId` | Conta, cartão de saldo ou cartão/fatura, coerente com o pagador. |
| Beneficiários | `purchaseFor`, `consumerId` e consumo por item têm semânticas próprias | Continuam independentes de usuário e responsabilidade. |
| Responsáveis financeiros | `memberShares` | Divisão manual, auditável e versionada. |

`consumerId` e o consumo por item não identificam usuário do cartão nem podem
definir automaticamente responsabilidade financeira.

## 3. Regras aprovadas de cartão compartilhado

### 3.1 Uso e titularidade

Membro com acesso autorizado pode usar cartão compartilhado sem aprovação por
compra ou correção. Titular, usuário, pagador, beneficiários e responsáveis
podem ser pessoas distintas.

O código já mantém acesso compartilhado por `sharedWithHousehold` e
`cardAccess`. Isso ainda não autoriza, no crédito, lançamento por não titular:
`registerCreditCardPurchase` e a UI exigem titular autenticado. Cartão de
saldo/benefício possui suporte parcial a uso compartilhado, preservando o
titular como pagador.

### 3.2 Responsabilidade financeira

- `memberShares` é divisão manual da responsabilidade, nunca consumo.
- Para cartão compartilhado, não aplicar 50/50 automático.
- Valores devem somar exatamente o valor atual da despesa, em centavos.
- Titular define e altera a divisão; a alteração registra autor, data, revisão,
  estado anterior e estado posterior.
- Definir responsabilidade não é aprovação do uso do cartão.

Exemplo aprovado: Aline usa cartão de Matheus em compra de R$ 300. Matheus
responde pela fatura e define R$ 180 para si e R$ 120 para Aline. Há uma única
charge/fatura de R$ 300 e, depois da definição, somente um acerto de R$ 120 de
Aline para Matheus.

### 3.3 Compra compartilhada sem divisão definida

Decisão aprovada:

1. Registrar normalmente compra e charge.
2. Inserir a cobrança imediatamente na fatura, quando for crédito.
3. Manter o titular responsável pela fatura integral.
4. Marcar o acerto entre membros como pendente de definição.
5. Não criar divisão automática nem acerto antes da definição manual.
6. Após definição pelo titular, atualizar acertos derivados de `memberShares`.

Esse estado deve ser materializado como `responsibilityStatus`:
`pendingOwnerDefinition` ou `defined`. Pendência de acerto não é pendência de
pagamento da fatura.

## 4. Arquitetura atual verificada

### 4.1 Conta financeira

`settleFinancialObligation` cria
`financialOperations/{transactionId}:wallet-impact:v1`, registra pagador e
origem, marca `settled` e aplica o delta em uma transação Firestore.

`correctSettledTransaction` aceita apenas `valueCorrection` e
`assignmentCorrection`. `TransactionMaintenanceService` chama essa Function
diretamente para valor, pagador e origem. `reverseSettledTransaction` cria
`wallet-reversal:v1`.

### 4.2 Cartões e faturas

| Fluxo | Callable | Estado/efeito atual |
|---|---|---|
| Compra no crédito | `registerCreditCardPurchase` | `invoice`; cria charge, fatura e uso de limite |
| Pagamento de fatura | `payCreditCardInvoice` | Debita conta e marca fatura como paga |
| Cartão de saldo/benefício | `registerBalanceCardPurchase` | `settled`; reduz `balanceAmount`, sem fatura |

Não existem callables para corrigir conta↔cartão, desfazer charge, corrigir
fatura/limite por emenda ou reabrir fatura paga.

### 4.3 Acertos e consumo

`BalanceEngine` calcula acertos por `paidByMemberId` e `memberShares`; não usa
consumo por item. Isto está alinhado à regra aprovada. Porém,
`BalanceSettlementSynchronizer` recalcula e materializa acertos fora do commit
da compra/correção. Portanto, não há atomicidade global atual entre emenda e
acertos derivados.

## 5. Contrato append-only proposto

### 5.1 Estado materializado

Além dos campos atuais, a transação passa a ter:

```text
financialRevision: number
financialAmendedAt: timestamp|null
financialAmendedByUserId: string|null
cardUsedByMemberId: string|null
responsibilityStatus: pendingOwnerDefinition|defined|null
responsibilityDefinedByMemberId: string|null
responsibilityDefinedAt: timestamp|null
```

### 5.2 Eventos

Cada evento em `financialOperations` deve preservar:

```text
operationId, commandId, transactionId, transactionPath, operationType
revisionBefore, revisionAfter, actorUserId, occurredAt
previousFinancialState, nextFinancialState, effects[]
responsibilityBefore, responsibilityAfter, responsibilityDefinedByMemberId
```

`effects[]` identifica tipo/ID de instrumento, `invoiceId` e `chargeId` quando
existirem, e delta monetário. Tipos esperados incluem `transactionSettlement`,
`financialAmendment`, `cardInstrumentTransition`, `responsibilityAllocation` e
`transactionReversal`.

### 5.3 Comando backend

`amendSettledTransaction` recebe:

```text
transactionId
transactionWalletId
commandId
expectedRevision
amendment (campos financeiros, de apresentação, cartão e responsabilidade)
```

Pagador, método e origem são uma unidade atômica. O backend valida ator,
participação na carteira, acesso ao instrumento, direito do pagador e regra de
titularidade antes de gravar transação, conta/cartão/fatura/charge e evento no
mesmo commit.

### 5.4 Idempotência, concorrência e estorno

| Situação | Contrato |
|---|---|
| Mesmo `commandId` e payload | Retornar resultado anterior sem novo efeito. |
| Mesmo `commandId`, payload diferente | Rejeitar conflito. |
| `expectedRevision` desatualizada | Rejeitar sem escrita. |
| Nova revisão | Permitida e gera novo evento. |
| Estorno | Compensa efeito líquido vigente e referencia revisões aplicadas. |

O estorno não pode validar somente `wallet-impact:v1`.

## 6. Transições de instrumento

### Conta para conta

Permitida: compensar origem anterior, aplicar efeito na nova conta, atualizar
pagador/origem e registrar realocação no mesmo commit.

### Conta para cartão de saldo compartilhado

Fluxo futuro condicionado: compensar conta, validar acesso e saldo, debitar
`balanceAmount`, criar charge única, atualizar pagador/origem/usuário e gravar
um evento de transição.

### Conta para crédito compartilhado

Fluxo futuro condicionado: compensar conta, validar acesso e titularidade,
criar charge única em fatura aberta, ajustar limite, marcar `invoice`, manter
`cardUsedByMemberId` separado de `paidByMemberId` e gravar evento único.

### Cartão para conta

Saldo/benefício exige crédito do saldo e neutralização da charge antes de
aplicar conta. Crédito exige reduzir charge, fatura e limite, somente com
fatura aberta. Nenhum dos fluxos existe hoje.

## 7. Faturas pagas

### Regras aprovadas

Fatura paga não é editada, corrigida nem tem pagamento desfeito diretamente.
Alteração que a modifique exige reabertura explícita e auditável; o pagamento
original permanece no histórico e não pode haver duplicidade. Somente o titular
pode reabrir, com confirmação explícita e motivo obrigatório.

### Proposta técnica

Reabertura é operação append-only ligada ao pagamento original, com revisão,
`commandId` e proteção de concorrência. Pagamentos devem ser lançamentos
imutáveis e possuir `amountApplied` para a obrigação de cada versão da fatura.
O saldo para novo fechamento é: **obrigação final menos pagamentos aplicados
menos ajustes de liquidação já efetivados**. Assim, a chamada de pagamento só
debita o saldo residual positivo; não pode debitar novamente o total histórico.

### Regra aprovada para pagamento excedente

Quando a obrigação final for menor que o pagamento já aplicado, o excedente é
crédito disponível no cartão para uso em faturas futuras. Não há devolução
automática à conta pagadora. O crédito é append-only, vinculado ao pagamento,
à fatura e à correção geradora, e somente pode ser consumido por aplicações
idempotentes registradas no histórico. Detalhes e exemplos estão na seção 12.

## 8. Defeitos atuais a resolver

1. Após correção, `correctSettledTransaction` compara a transação atual ao
   impacto original antes da resposta idempotente; retry pode falhar.
2. `reverseSettledTransaction` também compara ao impacto original; estorno
   pós-correção pode falhar.
3. Chaves fixas de correção impedem uma segunda correção legítima.
4. Ajustes não preservam uniformemente cadeia de revisões, estados anterior e
   posterior, deltas e vínculos com fatura/charge.

## 9. Decisões aprovadas na Missão 04

### Dados sem `wallet-impact` — decisão aprovada

- **Atual:** correção e estorno exigem operação original.
- **Regra aprovada:** permitir somente alterações cadastrais sem efeito
  financeiro: descrição, categoria e observações. Subcategoria pode ser
  metadado cadastral somente quando não produzir efeito financeiro.
- **Bloqueio obrigatório:** valor, pagador, origem, meio de pagamento,
  responsabilidades e qualquer dado que mova saldo, limite, fatura ou acerto.
- **Integridade:** não reconstruir automaticamente registros ausentes nem criar
  baseline ou ajuste artificial para contornar a ausência de histórico.

### Visibilidade do histórico — decisão aprovada

- **Atual:** não há contrato de leitura das revisões.
- **Regra aprovada:** todo membro autorizado do espaço Nós pode consultar o
  histórico completo das correções financeiras.
- **Conteúdo obrigatório:** solicitante, executor ou confirmador, data/hora,
  estado anterior/posterior, pagador, origem e efeitos financeiros.
- **Imutabilidade:** membros não podem editar nem apagar o histórico.

### Reabertura e correção de fatura paga — decisão aprovada

- **Atual:** `payCreditCardInvoice` marca fatura como paga; não existe
  reabertura.
- **Regra aprovada:** somente o titular pode reabrir, com confirmação explícita
  e motivo obrigatório. A ação registra responsável, data, hora e motivo.
- **Histórico:** preservar integralmente o pagamento anterior; não apagar nem
  duplicar cobranças ou pagamentos.
- **Depois da reabertura:** correções exigem novo fechamento; novo pagamento
  ocorre somente se houver saldo residual positivo após considerar pagamentos
  e ajustes já aplicados.
- **Limite:** reabertura nunca ocorre automaticamente durante uma correção.

### Sincronização de acertos — decisão aprovada

- **Atual:** sincronizador opera fora do commit da correção.
- **Regra aprovada:** correção só é concluída após confirmação da sincronização
  necessária.
- **Falha:** registrar pendência de reconciliação rastreável, recuperável e
  idempotente; não apresentar acerto inconsistente como definitivo.
- **Repetição:** não pode duplicar efeitos financeiros, transações ou acertos.

## 10. Critérios de aceite futuros

1. Correções sequenciais preservam histórico e obedecem `commandId` e revisão.
2. Retry idêntico não movimenta saldo, limite, fatura ou cartão duas vezes.
3. Estorno após emendas compensa efeito líquido atual.
4. Cartão compartilhado separa titular, usuário, pagador, beneficiários e
   responsabilidade.
5. `memberShares` manual soma exatamente a compra e não muda por consumo ou
   divisão automática.
6. Uma compra gera uma charge/fatura única e, no máximo, acertos internos.
7. Compra sem divisão entra na fatura e não gera acerto até definição manual.
8. Fatura paga permanece imutável até fluxo aprovado de reabertura.

## 11. Desenho técnico backend proposto

### 11.1 Comando unificado de emenda liquidada

Substituir o escopo restrito de `correctSettledTransaction` por um comando
versionado, por exemplo `amendSettledTransaction`. Isto é uma proposta de
contrato, não uma afirmação de que o endpoint já exista.

| Campo de entrada | Regra de validação |
| --- | --- |
| `transactionId`, `walletId` | Transação pertence à carteira e está liquidada ou faturada conforme o instrumento. |
| `commandId` | Obrigatório; repetição com o mesmo payload devolve o resultado original. |
| `expectedRevision` | Obrigatório; deve coincidir com `financialRevision` materializada. |
| `reason` | Obrigatório para efeito financeiro e preservado no histórico. |
| `changes.amount` | Valor positivo, em centavos; pode compor-se com as demais mudanças. |
| `changes.payerMemberId` | Pagador autorizado no contexto da carteira. |
| `changes.instrument` | Conta, cartão de saldo ou cartão de crédito; valida autorização e estado de fatura. |
| `changes.cardUsedByMemberId` | Membro autorizado a usar o cartão; independente de titular e responsável. |
| `changes.responsibility` | Somente crédito compartilhado; soma exata dos valores atribuídos. |

Campos materializados propostos na transação: `financialRevision`,
`financialAmendedAt`, `financialAmendedByUserId`, `cardUsedByMemberId`,
`responsibilityDefinitionId` e referência à revisão corrente. A correção
atualiza a projeção visível, mas não substitui a revisão anterior.

### 11.2 Unidade atômica e efeito líquido

Uma transação Firestore deve validar autorização, revisão esperada, comando,
estado de fatura e cadeia de efeitos; criar a revisão e eventos imutáveis;
atualizar a projeção; e aplicar o **delta líquido** entre a revisão anterior e
a próxima. O identificador de cada evento deriva de `transactionId`, número da
revisão e tipo de efeito. Assim, retry e reconciliação não criam segunda saída,
charge, pagamento ou ajuste.

O estorno deixa de procurar somente `wallet-impact:v1`: deve compensar todos os
eventos financeiros líquidos ainda ativos da revisão corrente. O dado histórico
sem `wallet-impact` segue a regra da seção 9: apenas metadados, sem tentativa
de reconstrução ou lançamento compensatório artificial.

### 11.3 Histórico e autorização

Cada revisão deve registrar `revision`, `commandId`, autor do pedido,
executor/confirmador quando aplicável, data/hora de servidor, motivo, estado
anterior e posterior, alteração de pagador/origem/instrumento, efeitos
financeiros, resultado da reconciliação e referências aos eventos. Todos os
membros autorizados de Nós podem consultar o histórico completo; gravação e
operações sensíveis permanecem autorizadas pelo papel específico.

Para crédito compartilhado, validar separadamente titular do cartão, usuário
da compra, beneficiários e distribuição de responsabilidade. A autorização de
uso não concede titularidade nem a faculdade de reabrir fatura; a distribuição
manual é definida pelo titular e não deve criar outra charge.

## 12. Fluxo proposto de fatura paga e reabertura

### Regras aprovadas

`reopenCreditCardInvoice` requer `cardId`, `invoiceId`, `commandId`, `reason` e
confirmação explícita do titular. A operação registra ator, instante e motivo;
preserva pagamento e charge existentes; nunca reabre automaticamente; e exige
novo fechamento antes de nova liquidação.

### Proposta técnica: saldo de liquidação versionado

Cada pagamento imutável possui `paymentId`, `commandId`, valor, conta debitada,
`amountApplied` e referências à versão de fatura. A reabertura cria um evento
`invoice-reopened`, preserva o pagamento e muda a projeção para `reopened`.
O novo fechamento calcula:

```text
saldoResidual = obrigacaoFinal - pagamentosAplicados - ajustesDeLiquidacaoAplicados
```

`closeCreditCardInvoice` materializa a obrigação final e esse saldo. Se for
positivo, `payCreditCardInvoice` só pode debitar o residual. Se for zero, não
há novo débito. Se for negativo, gera crédito disponível no cartão conforme a
regra aprovada desta seção. Repetir reabertura, fechamento ou pagamento com o
mesmo `commandId` e payload devolve o resultado original; mesmo identificador
com payload diferente é conflito. Cada etapa também exige a revisão esperada.

A emenda de conta para crédito deve primeiro compensar o efeito líquido da
conta e depois criar ou atualizar uma única charge da fatura reaberta. A direção
crédito para conta deve remover ou ajustar essa charge uma única vez e aplicar
o delta de conta. Nenhum desses passos pode ser disparado implicitamente por
`amendSettledTransaction`.

### Exemplos numéricos

| Caso | Pagamento e correção | Fechamento e ajuste necessário | Novo pagamento / efeito líquido na conta |
| --- | --- | --- | --- |
| 1. R$ 1.000 para R$ 800 | Pagamento histórico: débito de R$ 1.000. Correção reduz obrigação em R$ 200. | `saldoResidual = 800 - 1.000 = -200`; gera crédito de R$ 200 disponível no cartão. | Não há novo débito nem devolução bancária. Na próxima fatura de R$ 500, aplicar R$ 200 do crédito e cobrar somente R$ 300; o crédito é consumido uma vez. |
| 2. R$ 1.000 para R$ 1.200 | Pagamento histórico: débito de R$ 1.000. Correção aumenta obrigação em R$ 200. | `saldoResidual = 1.200 - 1.000 = 200`. | Novo pagamento idempotente de R$ 200; débito líquido de R$ 1.200. Nunca um segundo débito de R$ 1.200. |
| 3. R$ 1.000 sem alteração | Pagamento histórico: débito de R$ 1.000. Não há alteração de charge. | `saldoResidual = 1.000 - 1.000 = 0`. | Novo fechamento registra saldo zero; não há pagamento nem ajuste; débito líquido permanece R$ 1.000. |

### Regra aprovada: crédito excedente no cartão

Quando `saldoResidual` for negativo, não há devolução automática à conta
bancária original. O valor absoluto torna-se crédito disponível no cartão, não
saldo bancário. O evento de crédito deve referenciar pagamento original, fatura
reaberta e correção que o gerou; preservar seus valores, autores e instantes.

Faturas futuras calculam o valor a pagar depois de aplicar esse crédito. Cada
aplicação deve gerar evento append-only vinculado ao crédito, à fatura de
destino e ao fechamento, com valor aplicado e saldo remanescente. A soma das
aplicações nunca pode exceder o crédito gerado; identificadores determinísticos
e `commandId` garantem que geração, aplicação e retry sejam idempotentes.

O crédito não cria despesa, charge ou pagamento adicional e não altera o saldo
da conta bancária até existir efetivo pagamento residual de uma fatura futura.

## 13. Acertos e reconciliação pós-correção

O `BalanceSettlementSynchronizer` atual não participa do commit financeiro. A
proposta mantém o limite transacional do Firestore para ledger e projeção, mas
modela a etapa dependente como `settlementReconciliations/{walletId}:{sourceRevision}`.

| Estado | Significado e apresentação |
| --- | --- |
| `pending` | Efeito financeiro confirmado; acerto ainda não é definitivo. |
| `applied` | Sincronização concluída, com referências a acertos criados ou ajustados. |
| `failed` | Erro e tentativa registrados; reprocessamento seguro pelo mesmo identificador. |
| `notRequired` | Revisão não afeta o grafo de acertos. |

O comando só responde concluído quando a reconciliação exigida estiver
`applied` ou `notRequired`. Se processamento assíncrono falhar, a revisão
permanece rastreável como pendente ou fracassada; telas de saldo e acerto devem
indicar que aquele resultado não é definitivo. O reconciliador usa chave
determinística por revisão e eventos de delta, permitindo repetição e
recuperação sem duplicar transfers ou alterar saldo duas vezes.

### Regra de preservação de acertos aprovada

Corrigir o saldo derivado **não apaga o que as pessoas combinaram ou pagaram**.
O reconciliador pode substituir acertos `pending` e `awaiting_confirmation`: o
documento anterior recebe estado terminal `superseded`, com a revisão que o
substituiu, motivo, origem e data/hora, e uma nova projeção é criada. Acertos
`settled` são imutáveis; uma nova diferença gera somente novo acerto pendente.
Nenhum fluxo pode apagar acerto como forma de recalcular saldo.

## 14. Plano de testes de aceite

Cada linha define cenário, pré-condição, ação, resultado e invariantes. A
implementação futura deve cobrir a mesma matriz em unidade, integração e
Firebase Emulator; nenhuma execução desta missão acessa Firebase real.

| # | Cenário / pré-condição | Ação | Resultado esperado e invariantes |
| --- | --- | --- | --- |
| 1 | Conta liquidada, revisão 1 | Corrigir somente valor | Delta único no saldo; revisão 2; histórico 1 intacto. |
| 2 | Conta liquidada, revisão 1 | Corrigir pagador | Compensa origem anterior e aplica nova uma única vez. |
| 3 | Conta liquidada, revisão 1 | Trocar conta de origem | Saldo A recebe delta inverso e B recebe delta direto, atomicamente. |
| 4 | Conta liquidada | Alterar valor e origem juntos | Uma revisão e efeito líquido combinado, sem estado intermediário. |
| 5 | Requisição já aplicada | Repetir mesmo `commandId` e payload | Retorna resultado original; zero evento/saldo adicional. |
| 6 | Requisição já aplicada | Repetir `commandId` com payload diferente | Rejeita conflito de idempotência; estado imutável. |
| 7 | Revisão atual 2 | Enviar `expectedRevision` 1 | Rejeita concorrência; nenhuma escrita financeira. |
| 8 | Revisões 1, 2 e 3 | Estornar a transação | Compensa efeito líquido corrente; preserva todas as revisões. |
| 9 | Registro antigo sem `wallet-impact` | Alterar descrição | Permite metadado, sem evento financeiro. |
| 10 | Registro antigo sem `wallet-impact` | Alterar valor ou origem | Bloqueia; não reconstrói ledger nem cria ajuste artificial. |
| 11 | Compra no crédito, fatura aberta | Corrigir valor | Atualiza uma charge/fatura única; responsabilidades continuam somando o valor. |
| 12 | Compra no crédito, fatura aberta | Conta para crédito | Compensa conta e cria uma charge, sem duplicar despesa. |
| 13 | Compra no crédito, fatura aberta | Crédito para conta | Ajusta uma charge e aplica um delta de conta. |
| 14 | Fatura paga | Tentar correção financeira | Bloqueia e preserva pagamento e fatura. |
| 15 | Fatura paga, chamada por titular | Reabrir com confirmação e motivo | Estado reaberto; evento com ator, hora e motivo; pagamento preservado. |
| 16 | Fatura paga, chamada por não titular | Reabrir | Bloqueia autorização; nenhuma alteração. |
| 17 | Fatura paga, titular | Reabrir sem motivo ou confirmação | Bloqueia validação; nenhuma alteração. |
| 18 | Fatura reaberta e corrigida | Fechar e pagar o residual, se positivo | Nenhum pagamento se residual zero; complemento único se positivo; vínculo com pagamento anterior preservado. |
| 19 | Cartão compartilhado, membro autorizado | Registrar usuário de compra distinto do titular | Permite uso se autorizado; titular e usuário permanecem distintos. |
| 20 | Crédito compartilhado | Titular atribui responsabilidades não iguais | Aceita somente soma exata; uma única charge e nenhum split automático. |
| 21 | Crédito compartilhado | Responsabilidades não somam a compra | Rejeita; não cria charge, acerto ou evento parcial. |
| 22 | Revisão afeta acertos | Sincronização conclui | Marca `applied`; acertos apontam para a revisão fonte. |
| 23 | Revisão afeta acertos | Sincronização falha e é repetida | Marca pendência/erro e retry idempotente, sem transfer duplicado. |
| 24 | Membro autorizado de Nós | Consultar histórico | Exibe pedido, executor/confirmador, hora, antes/depois, origem/pagador e efeitos; somente leitura. |
| 25 | Compra compartilhada no crédito, `responsibilityStatus=pendingOwnerDefinition` | Registrar compra sem `memberShares` | Uma única charge e fatura; nenhum acerto ou transferência é criado. |
| 26 | Compra do caso 25, ainda sem acerto | Titular define `memberShares` válidos | Acertos derivados são calculados uma única vez; soma das shares iguala a compra e não altera a charge. |
| 27 | Cartão de saldo compartilhado e membro com `cardAccess` | Membro autorizado usa o cartão | Permite uso autorizado; reduz saldo uma vez; titular, usuário e pagador permanecem campos distintos. |
| 28 | Fatura paga e comando de reabertura já aplicado | Repetir `reopenCreditCardInvoice` com mesmo `commandId` | Retorna a mesma reabertura; não cria evento, crédito ou alteração adicional. |
| 29 | Fatura paga R$ 1.000, reaberta, pagamento aplicado R$ 1.000 | Corrigir obrigação para R$ 1.200 e fechar | Residual R$ 200; somente pagamento complementar idempotente de R$ 200. |
| 30 | Compra de cartão com uma ou mais revisões financeiras | Estornar compra | Compensa charge, limite e efeitos líquidos vigentes uma vez, preservando histórico. |
| 31 | Reconciliação `applied` para revisão fonte | Repetir reconciliador | Resultado idêntico; não duplica transferências, acertos nem saldo. |
| 32 | Fatura paga R$ 1.000, reaberta sem mudança | Fechar e tentar pagar | Residual zero; não cria pagamento, débito, crédito ou charge adicional. |
| 33 | Fatura paga R$ 1.000, correção reduz obrigação para R$ 800 | Fechar após a correção | Gera crédito disponível no cartão de R$ 200, vinculado ao pagamento, fatura e revisão; nenhuma devolução bancária. |
| 34 | Crédito disponível de R$ 200 e próxima fatura de R$ 500 | Aplicar crédito no fechamento | Consome R$ 200 uma vez e cobra R$ 300; histórico liga crédito, aplicação e fatura destino. |
| 35 | Crédito disponível de R$ 200 e próxima fatura de R$ 100 | Aplicar crédito integralmente necessário | Consome R$ 100, cobra R$ 0 e preserva R$ 100 como crédito disponível. |
| 36 | Correção já gerou crédito de R$ 200 | Repetir fechamento ou geração com mesmo `commandId` | Retorna o crédito original; não gera segundo crédito nem altera seu saldo. |
| 37 | Crédito de R$ 200 já aplicado em R$ 200 | Repetir aplicação ou tentar usar o mesmo crédito outra vez | Retorna aplicação original ou bloqueia saldo insuficiente; total consumido nunca excede R$ 200. |
| 38 | Crédito gerado e aplicado em fatura futura | Consultar histórico do cartão | Exibe pagamento original, correção geradora, crédito, todas as aplicações e saldo remanescente, sem editar eventos. |
| 39 | Crédito R$ 200, R$ 150 já aplicado; nova correção reduz crédito de origem | Corrigir compra original | Reduz os R$ 50 disponíveis e registra recuperação dos R$ 150 aplicados; aplicação histórica permanece. |
| 40 | Crédito totalmente aplicado; nova correção elimina origem | Corrigir ou estornar origem | Cria recuperação para todo o valor aplicado; não recria pagamento nem apaga crédito histórico. |
| 41 | Compra em cartão, fatura já paga | Estornar compra | Registra `cardPurchaseReversed`; recalcula efeito líquido sem excluir compra, charge ou pagamento. |
| 42 | Crédito parcialmente aplicado em fatura aberta | Estornar compra de origem | Recalcula residual da fatura beneficiada e registra recuperação idempotente. |
| 43 | Crédito integralmente aplicado em fatura já paga | Estornar compra de origem | Registra obrigação futura no cartão; não debita conta automaticamente. |
| 44 | Dois créditos no mesmo cartão, com datas diferentes | Fechar nova fatura | Consome automaticamente o mais antigo primeiro; saldo do mais novo só é usado após esgotar o anterior. |
| 45 | Crédito de R$ 500 e fatura futura de R$ 100 | Aplicar crédito | Quita R$ 100 e preserva R$ 400 no mesmo `creditId`; nenhum pagamento é criado. |
| 46 | Cartão temporariamente inativo com crédito | Consultar e reativar cartão | Crédito e histórico permanecem íntegros; inatividade não invalida saldo. |
| 47 | Cartão encerrado com crédito remanescente | Encerrar cartão | Preserva crédito e bloqueia transferência automática; destino permanece pendente de decisão de produto. |
| 48 | Duas aplicações concorrentes para o mesmo saldo de crédito | Fechar faturas simultaneamente | Reserva FIFO determinística permite somente valores até o disponível; nenhuma aplicação excedente é confirmada. |
| 49 | Recuperação já aplicada ou em retry | Repetir mesmo comando de recuperação | Retorna evento original; não duplica obrigação futura, pagamento ou acerto. |
| 50 | Crédito aplicado em fatura compartilhada | Sincronizar acertos | Crédito não cria acerto; somente mudança de `memberShares` da compra recalcula responsabilidades. |
| 51 | Recuperação altera residual de fatura e sincronização falha | Repetir reconciliação | Mantém `pending` ou `failed` sem resultado definitivo; retry aplica uma única reconciliação. |
| 52 | Geração R$ 200, aplicação R$ 150, nova correção elimina origem | Recuperar e repetir após timeout | `available=0`, obrigação de recuperação R$ 150 única; valores em centavos reconciliam e histórico permanece append-only. |
| 53 | Dois créditos R$ 100 e R$ 200, timestamps distintos, duas faturas concorrentes | Fechar ambas em paralelo | Reserva consome primeiro o crédito R$ 100; desempate por `creditId`; nenhuma aplicação supera os R$ 300 totais. |
| 54 | Aplicação R$ 150 já recuperada parcialmente em R$ 60 | Repetir recuperação com mesmo `recoveryId` | Mantém obrigação pendente R$ 90; não reaplica os R$ 60 nem cria segunda obrigação. |
| 55 | Crédito R$ 200 com aplicação ativa R$ 150 | Reverter parcial ou integralmente a aplicação | Evento compensatório reduz `A_active`, recompõe `available` corretamente e preserva aplicação original; não duplica crédito. |
| 56 | Duas correções distintas invalidam parcelas do mesmo crédito | Aplicar invalidações e repetir cada comando | `I` é a soma append-only das invalidações confirmadas; chaves por correção/revisão impedem duplicidade e sobrescrita. |
| 57 | `R_due` R$ 150 já materializado para aplicação e revisão | Repetir recuperação após timeout | Consulta o mesmo `recoveryId`; obrigação futura única de R$ 150, sem recalcular ou duplicar `R_due`. |
| 58 | Geração R$ 200, aplicação ativa R$ 150, correção elimina entitlement | Invalidar e reverter aplicação | `E=0`, `I=200`, `A_active=0`, `available=0`; recuperação pendente é cancelada append-only, sem restaurar crédito. |
| 59 | Caso 58 com recuperação pendente R$ 90 e R$ 60 já pagos | Reverter aplicação e repetir após timeout | Preserva pagamento R$ 60, cancela somente R$ 90 pendentes e registra `R_compensation=60`; não cria crédito, devolução bancária ou segunda recuperação. |
| 60 | Aplicação R$ 150 e recuperação integral R$ 150 | Reverter aplicação | Preserva obrigação quitada e registra `R_compensation=150`; nenhum evento histórico desaparece ou é cobrado novamente. |
| 61 | Aplicação parcial, duas invalidações e reversão parcial | Executar a sequência e repetir cada comando | `I` acumulado respeita `I=G-E`; `A_history`, `A_active` e `A_reversed` reconciliam sem saldo negativo ou valor simultaneamente disponível e aplicado. |
| 62 | Aplicação, correção, recuperação e nova correção | Materializar causas por revisão | Cada revisão cria ou ajusta eventos compensatórios próprios; `R_due` anterior não é recalculado, sobrescrito ou duplicado. |
| 63 | Sequência completa: geração R$ 200 → aplicação R$ 150 → invalidação R$ 200 → recuperação R$ 60 → reversão → retry | Executar e repetir retry | `available=0`, `A_active=0`, `A_reversed=150`, recuperação pendente cancelada e `R_compensation=60`; histórico append-only e nenhuma obrigação duplicada. |
| 64 | Recuperação com R$ 90 pendentes e reversão causadora | Repetir cancelamento após timeout | Mesmo `recoveryCancellationId`; cancela uma vez R$ 90, deixa `recoveryPending=0` e `R_compensation=0`. |
| 65 | Recuperação com R$ 60 pagos e reversão causadora | Repetir compensação após timeout | Mesmo `recoveryCompensationId`; registra uma vez R$ 60 de compensação restrita, sem crédito normal ou acerto. |
| 66 | Recuperação R$ 150 já integralmente cancelada | Tentar novo cancelamento para a mesma causa | Rejeita ou retorna evento existente; `R_cancelled` permanece R$ 150 e não excede `R_due-R_paid`. |
| 67 | Recuperação R$ 150 com R$ 60 já pagos | Tentar cancelar R$ 100 | Bloqueia valor que alcançaria parcela paga; máximo cancelável é R$ 90 e compensação só pode ser R$ 60. |
| 68 | Duas recuperações de R$ 75 e R$ 40 para a mesma aplicação, causas/revisões distintas | Cancelar e compensar a primeira | IDs e valores permanecem alocados à primeira recuperação; segunda não recebe cancelamento ou compensação cruzada. |
| 69 | Recuperações em cartões distintos | Executar cancelamento e compensação no cartão A | Eventos referenciam somente cartão A; nenhum saldo, crédito ou compensação é misturado com o cartão B. |
| 70 | Fatura R$ 1.000 paga; correção para R$ 800 | Gerar crédito complementar inicial | Cria crédito normal R$ 200 com `creditId` determinístico; pagamento e crédito original permanecem auditáveis. |
| 71 | Caso 70; nova correção reduz obrigação para R$ 740 | Gerar complementar de R$ 60 | Cria segundo `creditId`; total projetado R$ 260 sem modificar os R$ 200 iniciais. |
| 72 | Crédito complementar R$ 60 já criado | Repetir comando após timeout | Retorna o mesmo `creditId`; não cria saldo adicional nem segundo evento. |
| 73 | Créditos de R$ 200 e R$ 60; correção posterior aumenta obrigação | Invalidar ou recuperar conforme aplicações ativas | Reduz `E` por crédito afetado ou cria recuperação por causa; preserva ambos os créditos e não duplica efeitos. |
| 74 | Créditos originados por correções distintas na mesma fatura | Consultar e aplicar créditos | Mantém origens individualizadas, com IDs e histórico próprios; nenhuma soma sobrescreve eventos. |
| 75 | Crédito original e complementar com datas de servidor distintas | Fechar fatura futura | FIFO consome primeiro o mais antigo; complementar só é usado após o original conforme reserva atômica. |
| 76 | Recuperações de causas distintas para aplicação e revisão | Cancelar ou compensar uma causa | `recoveryRequired_r`, `recoveryId` e valores permanecem isolados; não há compensação cruzada. |

Além dos testes de regra, os casos 1 a 8, 11 a 18 e 28 a 76 exigem testes de
transação no Emulator para corrida e retry; os casos 19, 20, 21 e 27 exigem
regras de acesso; e os casos 22, 23, 31, 51, 52, 54, 57, 59, 63, 64 e 65 exigem falha injetada e repetição do
reconciliador.

## 15. Riscos e limites remanescentes

- O Firestore não torna atômico um processamento posterior de acertos; por isso
  a pendência de reconciliação é parte explícita do contrato, não um sucesso
  silencioso.
- A mudança de instrumento exige inventário prévio de todos os efeitos de
  cartão e conta; implementar antes desse mapeamento pode duplicar charge ou
  saldo.
- Registros históricos sem prova de impacto financeiro não podem ser tratados
  como se tivessem ledger confiável.
- A visualização completa do histórico depende de regras de leitura que não
  ampliem, por acidente, o poder de correção ou reabertura.
- A proposta precisa ser aplicada gradualmente e com compatibilidade de leitura
  para os campos atuais; nenhum backfill automático é autorizado.

## 16. Crédito do cartão: modelo, eventos e recuperação

### 16.1 Regras aprovadas

Crédito perante a operadora reduz somente a obrigação da fatura. Não é saldo
bancário, não é pagamento entre membros, não altera automaticamente
`memberShares` e não cria novo acerto. Responsabilidades continuam aquelas das
transações; somente correção da própria responsabilidade recalcula acertos.

O consumo em faturas futuras é automático por FIFO, do crédito mais antigo para
o mais novo, sem seleção manual, sem expiração interna e sem mistura entre
cartões. Cartão temporariamente inativo preserva os créditos. Cartão encerrado
preserva créditos remanescentes, sem transferência automática para banco ou
outro cartão.

Se correção posterior reduzir ou eliminar crédito já gerado, reduz ou invalida
o valor ainda disponível, preserva aplicações ocorridas e cria eventos
compensatórios de recuperação para a parcela já consumida que deixou de ser
devida. Fatura beneficiada aberta recalcula residual; se paga, a recuperação
vira obrigação futura no cartão. Não cria cobrança bancária nem acerto entre
membros por si só.

Estorno de compra é evento compensatório da compra e charge; não é reversão de
pagamento nem recuperação de crédito. Cada operação preserva registros e
referências próprias, recalcula o efeito líquido, atualiza acertos somente se a
responsabilidade mudou e bloqueia repetição por idempotência.

### 16.2 Proposta técnica de ledger

Cada crédito possui `creditId`, `cardId`, `sourcePaymentId`, `sourceInvoiceId`,
`sourceCorrectionId`, `sourceRevision`, `originalAmount`, `availableAmount`,
`appliedAmount`, `recoveredAmount`, eventos e referência à linha de ledger.
Aplicações possuem `creditApplicationId`, `creditId`, `targetInvoiceId`, valor,
ordem FIFO e `commandId`. Recuperações possuem `recoveryId`, crédito, correção
ou estorno causador, fatura afetada quando houver, valor e `commandId`.

Eventos separados: `cardCreditGenerated`, `cardCreditApplied`,
`cardCreditRecovered`, `cardCreditInvalidated`, `cardPurchaseReversed` e,
quando existir contrato próprio, `invoicePaymentReversed`. Nenhum evento
substitui retroativamente pagamento, charge, aplicação ou recuperação anterior.

### 16.3 Invariantes

1. A mesma correção gera no máximo um crédito pelo seu `creditId` determinístico.
2. Aplicações nunca superam `availableAmount`; a mesma aplicação não é consumida duas vezes.
3. Valores original, aplicado, recuperado, invalidado e disponível são reconciliáveis pelo ledger; saldo nunca é sobrescrito.
4. FIFO é ordenado por criação de crédito e `creditId`, determinístico sob concorrência.
5. Correção ou estorno da origem considera aplicações prévias antes de reduzir ou recuperar crédito.
6. Créditos de cartões distintos não se misturam e jamais são saldo bancário.
7. Recuperação não cria pagamento nem acerto entre membros; acertos só mudam por correção de responsabilidade.

O saldo de crédito e a ordem FIFO podem ser projeções derivadas do ledger, mas
a reserva concorrente da aplicação e a chave idempotente precisam ser persistidas.

### 16.4 Estados e transições ortogonais

Não há um único estado mutuamente exclusivo para todo o ciclo. As projeções são:

| Dimensão | Estados / fonte |
| --- | --- |
| Crédito | `available`, `partiallyApplied`, `fullyApplied` e `invalidated`, derivados de geração, aplicações e invalidações. |
| Aplicação | `reserved`, `applied` ou `reversed`, persistida por `creditApplicationId`. |
| Recuperação | `none`, `pending`, `applied` ou `failed`, persistida por `recoveryId`; pode coexistir com saldo disponível ou aplicações. |
| Reconciliação | `pending`, `applied`, `failed` ou `notRequired`, vinculada à revisão/evento. |

`cardCreditGenerated` inicia crédito disponível. Aplicações FIFO levam a parcial
ou totalmente aplicado. Correção ou estorno pode invalidar somente a parcela
ainda disponível e criar recuperação para aplicações que deixaram de ser devidas.
Recuperação aplicada não apaga a aplicação histórica nem reduz uma segunda vez
o disponível. Falha de reconciliação não altera o ledger e exige retry idempotente.

### 16.5 Matemática do crédito em centavos

Todos os valores monetários são inteiros em centavos. `G` é o valor gerado;
`E` é o entitlement corrente da origem após todas as correções; `I = G - E`
é a soma append-only das invalidações confirmadas; `A_history` é a soma de
todas as aplicações históricas; `A_active` soma somente aplicações ainda ativas;
e `A_reversed = A_history - A_active` é a parcela revertida por eventos
compensatórios. Nenhum desses eventos é apagado.

`G` e `E` são sempre calculados por `creditId`, nunca por fatura como um único
saldo mutável. Se correção posterior aumentar o excedente, ela gera um novo
`cardCreditGenerated` complementar, com `creditId` determinístico vinculado à
transação, fatura, pagamento, correção e revisão. O crédito original permanece
imutável; o complementar entra no FIFO por seu próprio `createdAt` de servidor.
Retries da mesma causa devolvem o mesmo crédito complementar. Para uma visão de
fatura, os créditos normais são individualizados e somados somente como projeção.

Exemplo: fatura paga de R$ 1.000 corrigida para R$ 800 gera crédito original de
R$ 200. Nova correção para R$ 740 gera crédito complementar de R$ 60, com outro
`creditId`; o total projetado é R$ 260 e o primeiro evento não é alterado. Se
correção posterior aumentar o valor devido, cada crédito afetado reduz `E` por
invalidação ou gera recuperação para aplicações ativas, sem apagar eventos nem
duplicar efeitos.

Para cada aplicação e causa imutável (correção e `sourceRevision`), `R_due` é
a obrigação de recuperação emitida; `R_paid` é a parcela dessa obrigação já
liquidada; `R_cancelled` cancela somente parcela ainda não paga; e
`R_compensation` registra valor já pago que deixou de ser devido após reversão.
Todos são alocados à mesma recuperação imutável: não há compensação cruzada
entre cartão, crédito, aplicação, revisão ou `recoveryId`. As projeções globais
são a soma dessas projeções individuais.

O sufixo `r` identifica uma causa única (`creditId`, aplicação, correção e
revisão). `E_r` e `A_active_r` são as parcelas daquela causa; logo, a soma de
`recoveryRequired_r` reconstrói o requisito global sem compensar causas distintas.

```text
0 <= E <= G
available = max(0, E - A_active)
recoveryRequired = Σ(recoveryRequired_r)
recoveryRequired_r = max(0, A_active_r - E_r)
recoveryPending = Σ(recoveryPending_r)
recoveryPending_r = R_due_r - R_paid_r - R_cancelled_r
restrictedCompensation = Σ(R_compensation)
I = G - E
0 <= A_active <= A_history <= G
0 <= R_paid <= R_due
0 <= R_cancelled <= R_due - R_paid
R_due_r = R_paid_r + R_cancelled_r + recoveryPending_r
0 <= R_compensation <= R_paid
```

`R_due` é imutável por causa e não é recalculado por retry. Mudança posterior
na origem ou reversão de aplicação é representada por evento de cancelamento da
parcela pendente ou por `R_compensation` da parcela já paga. Assim, uma reversão
não devolve crédito invalidado, não reduz duas vezes o disponível e não faz uma
obrigação já paga desaparecer. `R_compensation` é crédito compensatório
**restrito** no cartão de origem: permanece no ledger, não entra no FIFO, não
paga compras ou faturas, não altera limite, não vira saldo bancário e não gera
acerto entre membros. Ele referencia recuperação, aplicação, correção e reversão.

| Situação | Exemplo em centavos | Projeção |
| --- | --- | --- |
| Não utilizado | `G=20000, E=20000, A_active=0` | `available=20000`, sem recuperação. |
| Parcialmente aplicado | `G=20000, E=20000, A_active=15000` | `available=5000`, sem recuperação. |
| Correção elimina crédito parcial | `G=20000, E=0, A_active=15000` | `I=20000`, `available=0`, `recoveryRequired=15000`. |
| Recuperação pendente R$ 90 | caso anterior, `R_paid=6000` | `recoveryPending=9000`; histórico de R$ 60 permanece. |
| Reversão após recuperação parcial | caso anterior, `A_active=0` | recuperação pendente é cancelada; `R_compensation=6000`, sem recompor crédito. |
| Reversão após recuperação integral | `R_paid=15000, A_active=0` | `R_compensation=15000`; pagamento histórico é preservado. |
| Retry após timeout | mesma causa e `recoveryId` | consulta o mesmo `R_due`; não altera projeções duas vezes. |

### 16.6 Idempotência e FIFO concorrente

`recoveryId` é determinístico por `cardId`, `creditId`,
`creditApplicationId`, `sourceCorrectionId` e `sourceRevision`. A obrigação
futura referencia cartão, crédito, aplicação, fatura beneficiada e correção
causadora. `R_due` é o valor do evento imutável identificado por esse
`recoveryId`, não um valor novamente materializável em retry. A mesma origem
produz uma única recuperação; timeout, resposta perdida ou repetição consultam
ou devolvem o mesmo evento e não criam obrigação ou efeito adicional.

`creditId` de crédito complementar é determinístico por cartão, transação,
fatura, pagamento, correção e revisão de origem. Correções distintas, inclusive
na mesma fatura, possuem créditos individualizados. Concorrência entre correção
e geração valida a revisão de origem e cria no máximo um evento por causa.

`recoveryCancellationId` e `recoveryCompensationId` são determinísticos por
`cardId`, `creditId`, `creditApplicationId`, `recoveryId`, `sourceRevision` e
evento de reversão causador. Repetir a mesma reversão consulta os mesmos eventos
de cancelamento e compensação; uma nova causa ou revisão legítima produz novas
chaves sem colidir com as anteriores. Cancelamento nunca alcança `R_paid`, e
compensação só pode alcançar parcela efetivamente paga daquela recuperação.

FIFO ordena por `createdAt` confirmado pelo servidor e, em empate, por
`creditId`. O fechamento reserva créditos em transação atômica; a chave da
reserva e aplicação é `targetInvoiceId:commandId:creditId` e exige
`expectedInvoiceRevision`. Reserva, aplicação e fechamento validam a revisão
esperada da fatura no mesmo commit; revisão desatualizada é rejeitada.
Concorrência valida saldo e versão dentro da reserva. Ordenação em memória não
é suficiente.

### 16.7 Matriz de compatibilidade de eventos

| Operação | Fatura aberta | Fatura paga | Fatura reaberta | Regra |
| --- | --- | --- | --- |
| Aplicar crédito disponível | Permitida com reserva FIFO | Bloqueada; não altera fatura quitada | Permitida no novo fechamento | Não cria acerto entre membros. |
| Estorno de compra | Permitido com compensação de charge e residual | Permitido como `cardPurchaseReversed` | Permitido com compensação | Preserva compra, charge e pagamentos. |
| Recuperar crédito aplicado | Recalcula residual | Cria obrigação futura no cartão | Recalcula novo residual | Nunca cria débito bancário automático. |
| Reversão de pagamento | Depende de contrato específico | Bloqueada sem contrato específico | Depende de contrato específico | Não é estorno nem recuperação. |

Estorno e correção da origem devem considerar aplicações prévias; não podem ser
executados como simples remoção. Reversão de pagamento permanece dependente de
decisão de produto e de contrato próprio: por exemplo, se pagamento de R$ 500
foi efetivamente liquidado pela operadora, o Product Owner deve definir se pode
haver reversão financeira externa e em quais condições.

### 16.8 Decisão pendente do Product Owner

O destino dos **créditos normais** remanescentes quando o cartão é encerrado
definitivamente permanece pendente. O contrato somente exige preservação,
proíbe transferência automática e não autoriza devolução bancária automática.
`R_compensation` é classe distinta: continua restrita no ledger do cartão de
origem, não pode ser transferida, consumida, convertida em crédito normal ou
usada para compras e faturas, inclusive após o encerramento.
