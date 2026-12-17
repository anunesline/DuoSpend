# Fase 1 — Auditoria das funções (2026-12-17, só análise)

Nada foi publicado, commitado ou criado. As alterações locais continuam
intactas. O pacote mínimo foi montado **fora do repositório**, numa pasta
temporária minha, a partir de `git archive 006f8aa0`, e testado no emulador.

## 1. As alterações de cartões e finanças na pasta `functions/`

Comparação com o app instalado (HEAD `006f8aa0`). Todas já estão no backup
`92e9fdec`, exceto as mudanças de metas em `membership.js`.

**Arquivos modificados (7):**

| Arquivo | Linhas | O que mudou |
|---|---|---|
| `card-access.js` | +47 −54 | Trava do "reset financeiro pessoal" (`card-lifecycle`); evento de autorização ao compartilhar cartão; reconciliação unificada em `reconcileInternal` |
| `index.js` | +910 −157 | Cerca de 45 funções novas (faturas, liquidação, ledger, compras, metas no backend, leituras privadas v1, bootstrap, reset) e 7 módulos carregados no início do arquivo |
| `membership.js` | +100 −3 | Já no backup: checkpoint e nova tentativa da reconciliação de cartões, `recoverCardAccess`, checagem de permissão antes do retorno idempotente. Ainda não commitado: tirar das metas e transferir a responsabilidade |
| `package.json` | +2 −2 | Só as listas de testes |
| `test/card-access.test.js` | +49 −19 | Testes da trava de reset |
| `test/card-sharing-callable.e2e.test.js` | +30 −3 | Testes do evento de autorização |
| `test/financial-reversal.e2e.test.js` | +62 −0 | Testes de estorno |

**Arquivos novos (não rastreados), 21 módulos:**
- cartões: `card-lifecycle`, `card-receipt-proof`, `card-registration`,
  `card-history-access`;
- finanças: `financial-ledger`, `invoice-ledger`, `settlement-*`
  (`source`, `source-reconciler`, `declaration`);
- compras e transações: `purchase-*`, `transaction-maintenance`,
  `unposted-transactions`, `recurring-maintenance`;
- outros: `savings-goal-access`, `v1-private-reads`, `user-bootstrap`,
  `personal-reset-pilot`, `q05-synthetic-migration`.

Também há mais de 30 arquivos de teste novos.

## 2. Funções exportadas e dependências

| Grupo | Funções | Arquivo | Dependências locais | 006f8aa0? |
|---|---|---|---|---|
| **Membros (necessárias)** | `acceptPartnerInvite`, `removeSharedMember`, `leaveSharedWallet`, `ensureHouseholdDocument` | `index.js` (convite e casa) + `membership.js` | `membership.js` → `card-access.js` (reconciliação de cartões). No pacote atual, `card-access.js` → `card-lifecycle.js` | **Sim**, as 4 |
| Cartão compartilhado | `setHouseholdSharing`, `recoverHouseholdCardAccess`* | `card-access.js`, `membership.js` | `card-lifecycle`* | 1 de 2 |
| Aporte e retirada em meta | `moveSavingsGoalMoney` | `index.js` | atual: `savings-goal-access`*, `card-lifecycle`* | Sim |
| Metas no backend* | `getSavingsGoal`, `getSavingsGoalMovements`, `createSavingsGoal`, `updateSavingsGoalMetadata`, `archiveSavingsGoal`, `shareSavingsGoal` | `savings-goal-access.js`* | `card-lifecycle`* | Não |
| Finanças (no 006f8aa0) | `settleFinancialObligation`, `createFinancialTransactions`, `settleRecurringOccurrence`, `transferBetweenWallets`, `confirmSettlementReceipt`, `payCreditCardInvoice`, `initializeCreditCardInvoice`, `correctSettledTransaction`, `reverseSettledTransaction`, `registerCreditCardPurchase`, `registerBalanceCardPurchase`, `depositIntoWallet` | `index.js` | atual: `financial-ledger`*, `invoice-ledger`*, `settlement-*`*, `card-*`* | Sim (versão antiga) |
| Finanças novas* | cerca de 30 (faturas, liquidação, ledger, compras, transações pendentes, recorrência, histórico de cartão, crédito) | vários* | vários* | Não |
| Leituras e conta* | `listV1*`, `getV1*`, `listMySettlements`, `bootstrapUserAccount`, `stepPersonalResetPilot` (só no emulador isolado) | `v1-private-reads`*, `user-bootstrap`*, `personal-reset-pilot`* | — | Não |

\* = existe só no trabalho local não commitado (está no backup 92e9fdec).

O `index.js` atual faz `require` de `card-lifecycle`, `card-receipt-proof`,
`settlement-source`, `settlement-source-reconciler`, `financial-ledger` e
`invoice-ledger` logo no topo. Dentro do `try`, carrega
`personal-reset-pilot`, `v1-private-reads` e `savings-goal-access`.

Ao carregar não há efeitos colaterais: só fábricas e constantes, e o reset só
liga no emulador isolado. Mesmo assim, **todo esse código é empacotado e
executado na inicialização** de qualquer função publicada a partir da pasta
atual.

## 3. O que as funções de membros precisam

- **Convite (`acceptPartnerInvite`):** `createPartnerInviteService` em
  `index.js`, idêntico ao 006f8aa0. Grava a casa `active` e reconcilia os
  cartões.
- **Remoção e saída:** `membership.js`. Tira o membro da carteira, fecha a
  casa, tira o membro das metas, transfere a responsabilidade das metas e
  reconcilia os cartões (`card-access.reconcileWalletInternal`).
- **Casa (`ensureHouseholdDocument`):** só Firestore, idêntico ao 006f8aa0.
- **O que as alterações de cartões e finanças mudam nessas funções:**
  - em `card-access.js`, a reconciliação recusa liberar acesso durante um
    reset financeiro pessoal (`personalFinancialResets`) e registra eventos de
    autorização;
  - em `membership.js`, checkpoint e nova tentativa da reconciliação, mais
    `recoverCardAccess`.

  Sem essas alterações, a reconciliação de cartões roda como no 006f8aa0:
  uma vez, sem checkpoint. Remoção, casa e metas funcionam da mesma forma.

## 4. Publicação seletiva

- `firebase deploy --only functions:acceptPartnerInvite,functions:removeSharedMember,...`
  cria ou atualiza **só** as funções listadas.
- Mas a CLI **envia e compila a pasta `source` inteira** e carrega o
  `index.js` para descobrir as funções. Cada instância publicada executa o
  `index.js` completo.
- **Conclusão:** publicar a partir da pasta atual coloca em produção, sendo
  executado, todo o trabalho de cartões e finanças que ainda não foi revisto,
  mesmo expondo só 4 funções. **Não dá para isolar de forma limpa a partir da
  pasta atual.**
- Não há grupos (`exports.grupo`). Há *codebases* (`"codebase"` no
  `firebase.json`), mas elas separam pastas, não arquivos dentro da mesma
  pasta.

## 5. Proposta de separação segura: o pacote mínimo

- **Base:** `app/functions` do **006f8aa0**, o mesmo código do app instalado.
  São 18 funções e só os módulos `card-access` e `membership`.
- **Única mudança:** `membership.js` (diff:
  `functions_phase1_membership_package.diff`, 82 linhas):
  1. tirar o membro das metas e transferir a responsabilidade para a dona;
  2. checar a permissão **antes** do retorno idempotente. Essa correção veio
     do trabalho local. Sem ela, um membro que não é dono poderia disparar a
     limpeza de metas de alguém já removido.
- **Mais:** o teste `membership-goals.test.js`, adaptado porque o backend de
  metas não existe nessa base.
- **Como montar sem tocar no trabalho local:**
  1. `git archive 006f8aa0 app/functions` numa pasta nova (sugestão:
     `app/functions-release-membership/`, ou fora do repositório);
  2. aplicar o diff;
  3. criar `firebase.release-membership.json` com
     `"functions": {"source": "functions-release-membership"}` e a v3.
  A pasta `functions/` e o `firebase.json` de produção não mudam.
- **Publicação (NÃO executada), depois da v3:**

  ```
  firebase deploy --config firebase.release-membership.json --project <projeto> --only functions:acceptPartnerInvite,functions:removeSharedMember,functions:leaveSharedWallet,functions:ensureHouseholdDocument
  ```

- **Recomendação:** usar a codebase padrão e sempre `--only`. Quando o
  trabalho de cartões e finanças for revisto e publicado, a mesma codebase
  substitui essas funções sem conflito de nomes.
- **Atenção:** o **app atual** (não o instalado) chama funções que só existem
  no trabalho local. Este pacote serve ao app instalado. Os cartões continuam
  com a reconciliação do 006f8aa0, sem a trava de reset.

| Função | Arquivo | Finalidade | Dependências | Alterações incluídas | Testes | Publicação isolada |
|---|---|---|---|---|---|---|
| `acceptPartnerInvite` | `index.js` | aceitar convite: carteira, casa `active`, cartões | `card-access` (006f8aa0) | nenhuma (idêntica ao 006f8aa0) | `invite.test.js`, `invite-callable.e2e` | **sim, pelo pacote** |
| `removeSharedMember` | `index.js` → `membership.js` | remover parceiro: carteira, casa `closed`, metas, cartões | `membership`, `card-access` | metas, transferência e ordem das checagens | `membership.test.js`, `membership-goals.test.js` (8), app instalado | **sim, pelo pacote** |
| `leaveSharedWallet` | `index.js` → `membership.js` | saída voluntária (o mesmo caminho) | idem | idem | idem | **sim, pelo pacote** |
| `ensureHouseholdDocument` | `index.js` | criar casa `active` para casal existente | só Firestore | nenhuma | e2e de convite e casa | **sim, pelo pacote** |
| cartões, finanças e metas no backend (as outras) | vários | — | trabalho local | trabalho local não revisto | suítes locais | **não**: fora deste escopo |

## 6. Testes do pacote (emulador, projeto demo)

- `npm test` do pacote: **31/31**, incluindo 8 de metas na remoção.
- `npm run test:e2e` do pacote: **15/15** (convite, cartão compartilhado,
  estorno).
- App instalado 006f8aa0 no AVD, com regras v3 e as funções do pacote:
  **105/105**.
  - A primeira rodada deu 104/105: um aporte esgotou o tempo na partida a frio
    do emulador. A segunda passou. O log está em `functions_phase1/`.
  - O removido ficou com 0 metas da casa. A dona editou, retirou e arquivou a
    meta herdada, com o autor original registrado.
- **Plano para o projeto de teste, quando for criado:**
  1. publicar a v3;
  2. publicar as 4 funções do pacote;
  3. seguir o roteiro do `staging_functions_plan.md`: convite, aceite, uso,
     remoção, tentativas do removido, saída, metas transferidas;
  4. conferir os logs e o custo.
