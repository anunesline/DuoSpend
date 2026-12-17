# Orbit — contrato de acesso Firebase

Status: especificação da Etapa 1; não é uma regra implantável.

Data da auditoria: 2026-11-20

Branch auditada: `orbit-fixes-ui-audit`

HEAD de referência: `006f8aa0514214cd39645fd24619fe51a5d120d9`

## 1. Objetivo e limites

Este documento inventaria as operações Firestore observadas no Flutter e nas
Cloud Functions e define a fronteira que deverá orientar as regras de
produção. Ele não autoriza deploy, não substitui
`docs/orbit_financial_contract.md` e não resolve decisões de produto ainda
abertas.

Convenções:

- `C` — acesso direto pelo SDK Firestore do Flutter.
- `F` — acesso pelo Admin SDK dentro de Cloud Function.
- `Solo` — documento pertencente a um único `uid`.
- `Nós` — documento de carteira ou household com membership atual.
- `AO` — append-only; cliente nunca cria, altera ou exclui.
- `FI` — possui ou pode produzir efeito financeiro.
- `NV` — requisito ou campo não verificado no código disponível.
- `owner` — titular da carteira; `cardOwner` — titular do cartão.
- `member` — membro atual do Nós; `authorizedCardUser` — usuário com projeção
  ativa em `creditCardAccess` e autorização canônica ainda válida.

Regras transversais:

1. Regras Firestore não protegem Admin SDK. Toda operação `F` deve repetir
   autenticação, titularidade, membership, revisão e validação de payload.
2. Nenhum campo financeiro pode ser gravado por `C` sem autorização explícita
   neste contrato.
3. `ownerId`, `memberIds`, `ownerMemberId`, IDs de escopo e identidades de
   autoria são imutáveis para `C`.
4. Históricos `AO` só podem ser escritos pelo backend e nunca podem ser
   atualizados ou excluídos.
5. Regras não são filtros: toda query deve carregar no próprio predicado as
   condições necessárias para provar autorização.
6. Compatibilidade legada autoriza leitura do caminho legado, não ampliação de
   permissão nem reconstrução de histórico.

## 2. Classificação de coleções

| Coleção/caminho | Leitura C | Escrita C | Escrita F | Escopo/ator | FI/AO |
|---|---|---|---|---|---|
| `users/{uid}` | somente o próprio uid; leitura do documento completo de terceiro é proibida, inclusive entre membros | create inicial e campos de perfil permitidos | bootstrap, se necessário | Solo | não |
| projeção mínima de perfil (caminho a decidir em PROFILE-01) | membro autenticado apenas dentro do escopo autorizado | deny até haver contrato | materialização/callable, conforme decisão | Nós | não |
| `users/{uid}/wallets/{walletId}` | próprio uid | metadata não financeira definida | saldo/efeitos | Solo legado | FI parcial |
| `wallets/{walletId}` | owner ou member atual | create e metadata permitida | membership e saldo | Solo/Nós | FI parcial |
| `.../transactions/{id}` | owner/member do escopo | apenas operação não financeira explicitamente classificada | efeitos, liquidação, emenda e estorno | Solo/Nós | FI |
| `.../budgets/{id}` | owner/member | somente autor; em Nós exige associação atual (BUD-01) | opcional | Solo/Nós | não diretamente |
| `.../settlements/{id}` | membro autorizado | declaração/cancelamento: decisão SET-01 | projeção, confirmação e liquidação | Nós | FI |
| `settlementSupersessions` | membros do escopo | deny | create | Nós | AO |
| `settlementReconciliations` | preferir callable/status autorizado | deny | create/update controlado | Nós | FI/AO de eventos |
| `financialCommands` | deny | deny | create/read idempotente | backend | AO |
| `financialOperations` | via callable ou read autorizado | deny | create | Solo/Nós | FI/AO |
| `creditCards/{cardId}` | cardOwner ou authorizedCardUser | metadata do titular: decisão CARD-01 | efeitos e compartilhamento | titular/Nós | FI parcial |
| `creditCards/{id}/invoices/{id}` | cardOwner/authorizedCardUser | deny | total | cartão | FI |
| `creditCards/{id}/charges/{id}` | cardOwner/authorizedCardUser | deny | total | cartão | FI/AO |
| subcoleções de crédito/pagamento/recuperação | via callable ou read-only autorizado | deny | total | cartão | FI/AO |
| `creditCardAccess/{uid}/cards/{cardId}` | somente uid da projeção | deny | total | usuário autorizado | autorização/AO eventos |
| `partnerInvites/{id}` | remetente/destinatário verificado | create/cancel/decline limitados | accept | Nós | não |
| `households/{id}` | member atual | deny | membership | Nós | não |
| `household_tasks`, `household_routines` | escopo pessoal/member | CRUD com scope imutável | lembrete/push | Solo/Nós | não |
| `household_lists`, `household_list_items` | escopo pessoal/member | CRUD com scope/list imutáveis | sincronização opcional | Solo/Nós | não |
| `household_list_purchase_events` | escopo pessoal/member | create somente | opcional | Solo/Nós | AO |
| `users/{uid}/purchases`, `wallets/{id}/purchases` | owner/member | metadata/consumo: decisão PUR-01 | vínculos FI | Solo/Nós | FI parcial |
| `consumers` | membro da carteira | CRUD com `walletId` imutável | — | Solo/Nós | não |
| `consumption_events` | membro do escopo | create e invalidação limitada | — | Solo/Nós | AO após criação, salvo invalidação |
| `savingsGoals/{id}` | owner/member indicado | metadata: fields limitados | movimentos monetários | Solo/Nós | FI parcial |
| `savingsGoals/{id}/movements/{id}` | participantes | deny | create | Solo/Nós | FI/AO |
| `customCategories` | owner/member do scope | create/update/archive limitado | — | Solo/Nós | não |
| produtos, preços e memória do usuário | próprio uid | CRUD próprio | — | Solo | não |
| catálogo publicado | autenticado | deny | moderação | global publicado | não |
| candidatos de catálogo | próprio uid | create/update identidade | status/revisão | Solo/backend | AO de moderação |
| reset requests | membros do wallet | decisão RESET-01 | recomendado | Nós | controle |

## 3. Inventário executável — Flutter

Cada ID abaixo deve originar ao menos um teste positivo e um negativo na Etapa
2. “Modelo completo” significa que os campos são derivados de `toMap()` e
devem ser congelados em uma lista explícita antes da escrita das regras.

### 3.1 Perfil e bootstrap

| ID | Caminho/operação | Arquivo e método | Campos | Validação atual | Regra necessária | Teste atual |
|---|---|---|---|---|---|---|
| USR-C01 | `users/{uid}` get/create | `user_repository.dart:createUser` | lê documento; cria modelo de usuário | `FirebaseAuth.currentUser`; path usa uid autenticado | create apenas no próprio uid; allowlist de campos; sem delete | segurança cobre isolamento, não schema/create completo |
| USR-C02 | `users/{uid}/wallets/principal` create | `user_repository.dart:createUser` | modelo de wallet inicial | path próprio | create owner=`uid`, individual, members=`[uid]`, saldo inicial contratual | caminho legado básico |
| USR-C03 | `users/{uid}` get | `getUserDisplayName`, `getUserProfileSummaries` | hoje lê documento de terceiro para obter displayName, photoUrl e fallback de email | usuário autenticado; membership não é provada no get | **incompatível**: documento completo de terceiro deve ser negado; PROFILE-01 deve escolher projeção mínima, callable ou mecanismo equivalente | não coberto |
| USR-C04 | `users/{uid}` merge update | `home_page.dart`, `orbit_appearance_controller.dart` | `primaryWalletId`, `appearance`, `updatedAt` | path próprio | campos exatos; `primaryWalletId` precisa apontar para wallet do próprio usuário | não coberto |

### 3.2 Carteiras, contas, saldo e transferências

| ID | Caminho/operação | Arquivo e método | Campos | Validação atual | Regra necessária | Teste atual |
|---|---|---|---|---|---|---|
| WAL-C01 | `wallets` queries | `wallet_repository.dart:getAllUserWallets` | documentos completos | queries `type=individual && ownerId=uid`; `type=shared && memberIds array-contains uid` | list somente com predicados compatíveis | coberto |
| WAL-C02 | `wallets/{id}` get | `getWalletById`, `_getModernMainWallet` | documento completo | valida membership após leitura | get owner/member atual | coberto parcialmente |
| WAL-C03 | `wallets/{id}` create | `createWallet` | modelo completo | owner e membership montados no Flutter | owner=`uid`; uid em members; type coerente; saldo inicial sem efeito externo | criação forjada coberta parcialmente |
| WAL-C04 | `wallets/{id}` set/update | `saveWallet`, `updateWallet`, `financial_accounts_repository:save/setArchived` | nome, banco, holder, pix, accountKind, archive, divide flag, timestamps | valida owner/member em memória | allowlist; `ownerId/memberIds/type/balance` imutáveis | owner/member imutáveis cobertos |
| WAL-C06 | membership direta legada | `wallet_repository:addMember` usa update direto de `memberIds` | `memberIds` | validação somente no cliente | **não autorizar C**; caminho legado incompatível | sem teste de regra |
| WAL-F03 | remover membro | `wallet_repository:removeMember` -> callable `removeSharedMember` | wallet, household e projeções de acesso | owner validado na Function | SDK direto deny; somente F | membership unit |
| WAL-F04 | sair do Nós | `wallet_repository:leaveSharedWallet` -> callable homônimo | wallet, household e projeções de acesso | membro não owner validado na Function | SDK direto deny; somente F | membership unit |
| WAL-F05 | depósito | `financial_accounts_repository:deposit` -> `_callFunction('depositIntoWallet')` -> `FirebaseFunctions.instance.httpsCallable` | saldo, operação e transação | operationId; callable autenticado | SDK direto deny; F valida owner | teste repository; E2E específico NV |
| WAL-F06 | transferência | `financial_accounts_repository:transfer` -> `_callFunction('transferBetweenWallets')` -> `FirebaseFunctions.instance.httpsCallable` | dois saldos, `accountTransfers` | operationId; ownership de origem/destino em F | SDK direto deny; F atômica/idempotente | testes financeiros parciais |
| WAL-C09 | `users/{uid}/accountTransfers` query | `loadTransfers` | transferências do próprio usuário | path uid | read próprio; writes somente F | não coberto por regras |

**API desativada, fora do inventário executável:** `WAL-C05` permanece apenas como referência histórica a `WalletRepository.updateBalance`. O método lança `UnsupportedError` incondicionalmente e não lê nem grava Firestore. Ele não representa operação cliente, não possui substituto inferido neste contrato e não participa das contagens de IDs válidos.

### 3.3 Transações e operações financeiras

| ID | Caminho/operação | Arquivo e método | Campos | Validação atual | Regra necessária | Teste atual |
|---|---|---|---|---|---|---|
| TX-C01 | `users/{uid}/transactions`, `wallets/{id}/transactions` create/batch | `transaction_repository:addTransaction/addTransactions` | modelo completo | Auth e membership em memória | decisão TX-01: permitir somente pending/draft com campos FI neutros ou mover tudo para F | fake/unit; não regra |
| TX-C02 | mesmas coleções query `orderBy(date desc)` | `getTransactions*` | documento completo | path próprio ou wallet validada | read próprio/member | não coberto por regras |
| TX-C03 | update | `updateTransaction/updateRecurringTransaction` | modelo completo | Auth e membership em memória | não permitir alteração de estado/valor/origem FI; matriz de campos por status | unit, não regra |
| TX-C04 | query `recurringId` + batch delete | `deleteRecurringSeries` | exclui série | Auth/membership em memória | decisão TX-02; jamais excluir histórico efetivado | unit, não regra |
| TX-F01 | create FI | `createTransactionsWithFinancialImpact` -> callable | transações, wallets e efeitos | Function valida Auth/scope e transação | deny C para campos FI; F atômica | E2E financeiro |
| TX-F02 | liquidar obrigação | callable `settleFinancialObligation` | status, settledAt, saldo, operação | F autentica e valida wallet | somente F | E2E e Flutter |
| TX-F05 | materializar/liquidar recorrência | callable `settleRecurringOccurrence` | template, occurrence, saldo, operação | F autentica e valida wallet | somente F | E2E e Flutter |
| TX-F03 | estorno | `reverseSettledTransaction` | nova operação/revisão; original preservado | payer/origem/estado na F | somente F; AO | `financial-reversal.e2e` |
| TX-F04 | emenda | `transaction_maintenance_service` -> `amendSettledTransaction` | revisão, deltas, motivo, origem, payer | commandId, expectedRevision, motivo | somente F; AO | `financial-amendment.e2e` e Flutter |
| TX-C05 | `financialOperations` get | `transaction_maintenance_service` | operação pelo ID | cliente usa para verificar idempotência/legado | preferir callable; se read direto, provar vínculo com uid/scope no documento | sem regra/teste |

### 3.4 Acertos e reconciliações

| ID | Caminho/operação | Arquivo e método | Campos | Validação atual | Regra necessária | Teste atual |
|---|---|---|---|---|---|---|
| SET-C01 | `wallets/{id}/settlements` create/update/delete | `balance_settlement_repository:saveSettlement/declarePayment/cancelPaymentDeclaration/markAsSettled/deleteSettlement` | modelo completo e recibo | valida wallet/membro no cliente | decisão SET-01; settled/superseded e efeitos somente F; settled nunca delete | unit; regras ausentes |
| SET-C02 | settlements query `orderBy(createdAt desc)` | `getSettlements` | documento completo | membership do wallet | read member atual | não coberto por regras |
| SET-F01 | confirmação de recebimento | `confirmReceipt` -> `confirmSettlementReceipt` | receipt actor/time e efeitos | recebedor e estado validados em F | somente F | testes de acerto |
| SET-F02 | reconciliação | `reconcileSettlementAmendment` | settlements, supersessions, reconciliation status | revisão e IDs determinísticos | somente F; supersession AO; settled imutável | `settlement-reconciliation.e2e` |

### 3.5 Cartões, faturas, cobranças e créditos

| ID | Caminho/operação | Arquivo e método | Campos | Validação atual | Regra necessária | Teste atual |
|---|---|---|---|---|---|---|
| CARD-C01 | `creditCards` query owner | `credit_card_repository:getCards` | cartões completos | `ownerMemberId == uid` | list apenas com query de owner | regra/teste cobrem |
| CARD-C02 | `creditCards` query global | `getEligibleCards` | todos os cartões | filtra em Dart | **incompatível**; consultar `creditCardAccess/{uid}/cards` e point-get | teste prova bloqueio global |
| CARD-C03 | card get | `getCardById/getAuthorizedCardById` | cartão completo | valida owner/membership em Dart | regra deve exigir owner ou projeção ativa + estado canônico | coberto |
| CARD-C04 | card create/update/delete | `createCard/updateCard/setCardActive/deleteCard` | modelo; metadata e também campos FI no modelo | owner no cliente; histórico verificado por queries | decisão CARD-01; efeitos e titularidade nunca C; delete só sem história por F ou regra forte | não coberto por regras; test rules negam |
| CARD-C05 | invoices/charges read | `getInvoices/getCardPurchases/getInvoicePurchases` | invoices, charges, transações | card get autorizado | read owner/authorizedCardUser | invoices/charges básicos cobertos |
| CARD-C06 | collectionGroup `transactions` por `paymentSourceId` | compras do cartão/fatura, `cardHasFinancialHistory` | transações correspondentes | filtra IDs depois da query | incompatível com isolamento geral; substituir por refs em charges ou callable | sem regra/teste positivo |
| CARD-F01 | compartilhamento | `setHouseholdSharing` | card flags, access projections, authorization events | cardOwner + wallet owner/members na F | somente F; membership/titular imutáveis | unit e E2E |
| CARD-F02 | compra em cartão de crédito | `registerCreditCardPurchase` | transaction, charge, invoice | Auth, access ativo, wallet, centavos | somente F; atômica/idempotente | `shared-card-purchase.e2e` |
| CARD-F04 | compra em cartão de saldo | `registerBalanceCardPurchase` | transaction, card balance | Auth, access ativo, wallet, centavos | somente F; atômica/idempotente | `shared-card-purchase.e2e` |
| CARD-F03 | responsabilidades | `defineCardPurchaseResponsibilities` | shares, autor, motivo, revisão | somente cardOwner; soma exata | somente F; AO de revisão | E2E |
| INV-F01 | inicializar fatura | `initializeCreditCardInvoice` | invoice baseline/revisão | Auth, owner/access | somente F | invoice E2E |
| INV-F02 | histórico de fatura | `getCreditCardInvoiceHistory` | invoices, payments, operations | acesso ao cartão validado na F | callable; subcoleções C deny | invoice E2E |
| INV-F03 | pagar recuperação | `payCardCreditRecovery` | recovery payments/credits/operations | owner, revisão, commandId | somente F; AO | recovery E2E |
| INV-F04 | pagar fatura | `payCreditCardInvoice` | invoice, payments, wallet, operations | Auth, owner/access, revision, commandId | somente F | invoice E2E |
| INV-F05 | reabrir fatura | `reopenCreditCardInvoice` | invoice, operations | cardOwner, confirmação, motivo e revisão | somente F; AO | reopening E2E |
| INV-F06 | emendar compra de fatura reaberta | `amendReopenedCreditCardPurchase` | transaction, charge, invoice, credits | cardOwner, motivo, revisão e commandId | somente F; AO | credit E2E |
| INV-F07 | fechar fatura | `closeCreditCardInvoice` | invoice, credits, applications | cardOwner, revisão e commandId | somente F; AO | credit E2E |
| INV-F08 | histórico de crédito | `getCreditCardCreditHistory` | credits, applications, recoveries, reversões | acesso ao cartão validado na F | callable; subcoleções C deny | credit E2E |
| INV-F09 | reverter aplicação de crédito | `reverseCardCreditApplication` | application, reversal, compensation | owner, revisão, commandId e motivo | somente F; AO | recovery E2E |

### 3.6 Orçamentos

| ID | Caminho/operação | Arquivo e método | Campos | Validação atual | Regra necessária | Teste atual |
|---|---|---|---|---|---|---|
| BUD-C01 | `users/{uid}/budgets` ou `wallets/{id}/budgets` CRUD/batch | `budget_repository:create/getByWallet/update/splitRecurring/deleteFromMonth/changeStatus` | category, month, limit, status, recurrence, creator, wallet, timestamps | Auth; escopo; somente autor altera no Solo e em Nós | BUD-01; `walletId/createdByUserId/createdAt` imutáveis; sem efeito em saldo | unit/fake e matriz candidata |

### 3.7 Metas

| ID | Caminho/operação | Arquivo e método | Campos | Validação atual | Regra necessária | Teste atual |
|---|---|---|---|---|---|---|
| GOAL-C01 | `savingsGoals` query `memberIds array-contains uid` | `getGoalsForWallets/getGoalsByWallet` | meta completa | filtra wallet depois | query exige membership no documento | unit; não regra |
| GOAL-C02 | goal create/update/share/archive | `createGoal/shareWithWallet/update/archive` | metadata, memberIds, amount/revision presentes no modelo | valida wallet/members no cliente | metadata C somente; membership e valores FI não C; decisão GOAL-01 para share | unit; não regra |
| GOAL-C03 | movements read | `getMovements` | histórico completo | goal autorizado no cliente | read participantes; write deny | unit |
| GOAL-F01 | contribuir/retirar | `contribute/withdraw` -> `moveSavingsGoalMoney` | wallet balance, goal amount, movement | Auth, owner/member, centavos e operationId na F | somente F; movement AO | service tests; E2E específico NV |

### 3.8 Compras, consumidores e consumo

| ID | Caminho/operação | Arquivo e método | Campos | Validação atual | Regra necessária | Teste atual |
|---|---|---|---|---|---|---|
| PUR-C01 | `users/{uid}/purchases` e `wallets/{id}/purchases` CRUD | `firebase_purchase_repository:savePurchase/get*/updateItem*/deletePurchase` | purchase/items completos | Auth e membership em memória | decisão PUR-01; IDs/scope/transaction link imutáveis; campos FI nunca C | ampla cobertura fake, não regras |
| PUR-C02 | queries por wallet, merchant, date range + order | `getPurchasesByWallet/getPurchasesByMerchant/getPurchasesByDateRange` | purchases | path/where de scope | read owner/member; índices necessários | testes repository |
| CON-C01 | `consumers` query `walletId`, get/set/delete | `firestore_consumer_profile_repository` | perfil completo | validação no domínio | walletId imutável; member atual | unit/fake |
| CON-C02 | `consumption_events` create/get/query/invalidate | `firestore_consumption_event_repository` | evento; invalidação | scope no payload; transação impede duplicar ID | create member; update somente campos de invalidação; delete deny | unit/fake |
| MEM-C01 | `users/{uid}/products`, `priceHistory`, `merchant_memory` CRUD | product/price/merchant repositories | dados de consumo do usuário | path próprio | somente uid; IDs/createdAt imutáveis conforme modelo | unit/fake |

### 3.9 Tarefas, rotinas e listas

| ID | Caminho/operação | Arquivo e método | Campos | Validação atual | Regra necessária | Teste atual |
|---|---|---|---|---|---|---|
| TASK-C01 | `household_tasks` set/get/query/delete | `firestore_household_task_repository` | modelo completo | scope derivado no controller | pessoal próprio ou household member; scope/author/createdAt imutáveis | integração fake; regra não testada |
| ROUT-C01 | `household_routines` set/get/query/delete | `firestore_household_routine_repository` | modelo completo | scope derivado | mesma política; decisão ROUT-01 para delete compartilhado | integração fake; regra não testada |
| LIST-C01 | `household_lists` CRUD/query | `firestore_household_list_repository` | lista completa | scope no modelo | member; scope/author imutáveis | integração fake; regra não testada |
| LIST-C02 | list items CRUD/query `listId` | `saveItem/deleteItem/getItemsByList` | item completo | autorização apenas indireta via UI | regra deve validar scope original e novo, listId imutável e lista pertencente ao mesmo scope | lacuna; vulnerabilidade conhecida |
| LIST-C03 | marcar comprado batch/transaction | `markItemPurchased/markItemPurchasedFromFinancialTransaction` | item + evento de compra | IDs determinísticos na integração financeira | member; evento create-only AO; impedir alteração cruzada | testes funcionais, não regras |
| LIST-C04 | purchase events query `scopeId` | `getPurchaseEvents*` | histórico completo | filtro local adicional por list | read member; writes create-only | não regra |

### 3.10 Categorias, convites e catálogo

| ID | Caminho/operação | Arquivo e método | Campos | Validação atual | Regra necessária | Teste atual |
|---|---|---|---|---|---|---|
| CAT-C01 | `users/{uid}/customCategories` ou `wallets/{id}/customCategories` CRUD | `custom_category_repository:list/save/archive` | id, name, scope, parent, icon, archived, timestamps | `_assertScopeAccess` | scope/id/createdAt imutáveis; member atual | regras parciais |
| INVITE-C01 | `partnerInvites` create/query/get/update | `partner_invite_repository:create/get*/decline/cancel` | inviter, recipient email, wallet, status, timestamps | Auth/email e status no cliente | sender create/cancel; verified recipient read/decline; identidade imutável | regras cobrem |
| INVITE-F01 | accept | `acceptInvite` -> `acceptPartnerInvite` | invite, wallet members, household, card access | email verificado, wallet owner e estado na F | somente F | unit/E2E |
| CATALOG-C01 | published products/variants queries | `firestore_catalog_repository` | identidade publicada | reviewStatus query | authenticated read somente published | parcialmente coberto |
| CATALOG-C02 | candidate create/query | `submit/getMine/findDuplicate` | proposta de identidade | path uid | uid próprio; status/review fields imutáveis por C | moderação unit; regra parcial |

### 3.11 Reset

| ID | Caminho/operação | Arquivo e método | Campos | Validação atual | Regra necessária | Teste atual |
|---|---|---|---|---|---|---|
| RESET-C01 | exclusões multi-coleção Solo | `orbit_reset_service:resetMyData` | wallets, transactions, budgets, settlements, cards, goals, products, tasks/lists | apenas Auth no cliente | **não conceder permissões amplas**; mover para F e preservar históricos FI | tests de serviço/fake |
| RESET-C02 | `wallets/{id}/resetRequests` create/update/query | request/confirm/cancel | requester, confirmations, status | membership no cliente | decisão RESET-01; IDs/membros imutáveis; owner/consenso explícito | testes locais |
| RESET-C03 | exclusões multi-coleção Nós | `_resetSharedData` | dados compartilhados | confirmações no cliente | somente F; nunca apagar ledger, settled ou AO | não seguro para regra cliente |

### 3.12 Notification Worker

O worker não usa Admin SDK. Ele encaminha o ID token do usuário para a API REST
do Firestore e, portanto, está sujeito às mesmas regras que o Flutter.

| ID | Caminho/operação | Arquivo e método | Campos | Validação atual | Regra necessária | Teste atual |
|---|---|---|---|---|---|---|
| WORK-C01 | `household_tasks/{taskId}` get | `notification-worker/src/index.js:loadTask` | scopeId, assignee/recipient e estado da tarefa | token Auth do remetente; validação posterior do payload | mesma autorização de task do Flutter | worker unit mocka HTTP; não prova rules |
| WORK-C02 | `wallets` REST `runQuery` com `memberIds ARRAY_CONTAINS sender` | `validateConnectedHousehold` | type e memberIds | confirma remetente, destinatário e householdId após a query | query deve incluir predicado exigido pela regra (`type == shared`) ou usar lookup seguro | worker unit; query incompatível com regra test atual |
| WORK-C03 | wallet e `wallets/{id}/transactions/{id}` point-get | `loadPaymentRequest` | type, memberIds, financialStatus, plannedPayerMemberId | remetente precisa ser member; transaction pending; destinatário é planned payer | read member atual; shared transaction precisa de regra explícita | worker unit; regra test não autoriza shared transaction |

## 4. Inventário de Cloud Functions

Todas as Functions abaixo usam Admin SDK e ignoram regras Firestore. O wrapper
comum exige token Auth e verifica o ID token; cada linha ainda precisa manter
autorização de domínio própria. App Check não está aplicado atualmente.

| ID | Callable | Caminhos principais | Ator/validação | Efeito/histórico | Testes |
|---|---|---|---|---|---|
| F-INV-01 | `acceptPartnerInvite` | invite, wallet, household, card access | destinatário com email verificado | membership atômica | invite unit/E2E |
| F-HH-01 | `ensureHouseholdDocument` | wallet, household | member atual; wallet shared consistente | projeção idempotente | cobertura parcial |
| F-HH-02 | `leaveSharedWallet` | wallet, household, card access | member não owner | revoga membership/acesso | membership unit |
| F-HH-03 | `removeSharedMember` | mesmos | owner remove member, nunca owner | revoga membership/acesso | membership unit |
| F-CARD-01 | `setHouseholdSharing` | card, wallet, access, authorizationEvents | cardOwner e owner do household | evento de autorização AO | card access unit/E2E |
| F-TX-01 | `createFinancialTransactions` | transactions, wallets, operations | actor autorizado em ambas as wallets | atômico/idempotente | E2E financeiro |
| F-TX-02 | `settleFinancialObligation` | transaction, wallet, operation | actor autorizado/payer | saldo + AO | tests Flutter/Node |
| F-TX-03 | `settleRecurringOccurrence` | template, occurrence, wallet, operation | actor autorizado | materialização determinística | tests Flutter/Node |
| F-WAL-01 | `transferBetweenWallets` | wallets, `accountTransfers` | owner das fontes | dois saldos + AO | unit/Flutter |
| F-SET-01 | `confirmSettlementReceipt` | settlement, transaction, wallets, operation | recebedor legítimo | liquidação atômica | tests de acerto |
| F-INV-02 | `initializeCreditCardInvoice` | card/invoice | cardOwner | baseline/revisão | invoice tests |
| F-INV-03 | `payCreditCardInvoice` | invoice/payments/wallet/operations | cardOwner/autorização contratual | FI/AO | invoice E2E |
| F-INV-04 | `reopenCreditCardInvoice` | invoice/operations | cardOwner, confirmação e motivo | revisão/AO | reopening E2E |
| F-INV-05 | `amendReopenedCreditCardPurchase` | transaction/charge/invoice/credits/reconciliation | cardOwner + revisão + motivo | FI/AO | credit E2E |
| F-INV-06 | `closeCreditCardInvoice` | invoice/credits/applications | cardOwner + revisão | FI/AO | credit E2E |
| F-INV-07 | `getCreditCardInvoiceHistory` | invoices/payments/operations | acesso ao cartão | read-only agregado | invoice E2E |
| F-INV-08 | `payCardCreditRecovery` | recovery payments/credits/operations | cardOwner + revisão + commandId | FI/AO | recovery E2E |
| F-INV-09 | `getCreditCardCreditHistory` | credits/applications/recoveries/operations | acesso ao cartão | read-only agregado | credit E2E |
| F-INV-10 | `reverseCardCreditApplication` | application/reversal/compensation ledgers | cardOwner + revisão + motivo | FI/AO | recovery E2E |
| F-AMEND-01 | `amendSettledTransaction` | transaction, wallets, commands, operations, reconciliation | payer/owner, revision, commandId, reason | FI/AO | amendment E2E |
| F-AMEND-02 | `correctSettledTransaction` | transaction, wallets, commands, operations, reconciliation | payer/owner, revision, commandId, reason | FI/AO | amendment E2E |
| F-REC-01 | `reconcileSettlementAmendment` | reconciliation, settlements, supersessions | actor/scope/revisão | projeção; nunca altera settled | reconciliation E2E |
| F-REV-01 | `reverseSettledTransaction` | transaction, wallet, operation | payer original | compensação/AO | reversal E2E |
| F-PUR-01 | `registerCreditCardPurchase` | card/access/wallet/transaction/charge/invoice | owner ou authorizedCardUser atual | FI atômico | shared-card E2E |
| F-PUR-02 | `defineCardPurchaseResponsibilities` | transaction/operation/reconciliation | somente cardOwner | revisão/motivo/AO | shared-card E2E |
| F-PUR-03 | `registerBalanceCardPurchase` | card/access/wallet/transaction/saldo | owner ou authorizedCardUser atual | FI atômico | shared-card E2E |
| F-WAL-02 | `depositIntoWallet` | wallet/transaction/operation | owner | FI/AO | repository test; E2E NV |
| F-GOAL-01 | `moveSavingsGoalMoney` | goal/movement/wallet | participante autorizado | FI/AO | service tests; E2E NV |
| F-CATALOG-01 | serviço interno `createModerationService.materialize/decide`; **não exportado como callable/HTTP** | candidates, review queue, catálogo, audit | usuário dono no materialize; admin claim no decide | audit AO | moderation unit; exposição externa NV |

### 4.1 Relação exata de exports

O runtime exporta **28 callables `onCall`**. Cada um possui linha individual na tabela acima. `F-CATALOG-01` é o único serviço interno inventariado e não integra essa contagem. Não foi encontrado export `onRequest`.

`acceptPartnerInvite`, `ensureHouseholdDocument`, `leaveSharedWallet`,
`removeSharedMember`, `setHouseholdSharing`, `settleFinancialObligation`,
`createFinancialTransactions`, `settleRecurringOccurrence`,
`transferBetweenWallets`, `confirmSettlementReceipt`,
`payCreditCardInvoice`, `reopenCreditCardInvoice`,
`amendReopenedCreditCardPurchase`, `closeCreditCardInvoice`,
`getCreditCardInvoiceHistory`, `getCreditCardCreditHistory`,
`payCardCreditRecovery`, `reverseCardCreditApplication`,
`initializeCreditCardInvoice`, `amendSettledTransaction`,
`reconcileSettlementAmendment`, `correctSettledTransaction`,
`reverseSettledTransaction`, `registerCreditCardPurchase`,
`registerBalanceCardPurchase`, `defineCardPurchaseResponsibilities`,
`depositIntoWallet` e `moveSavingsGoalMoney`.

## 5. Matriz de campos

As allowlists abaixo são o mínimo observado. Antes de escrever regras, a Etapa
2 deve comparar cada lista com `toMap()` e criar testes de campo adicional.

| Entidade | Editáveis por C | Imutáveis para C | Somente F/AO |
|---|---|---|---|
| User | no documento próprio: `displayName`, `photoUrl`, `appearance`, `primaryWalletId`, `updatedAt` | uid, email/claims de autenticação; documento completo nunca legível por terceiro | claims/admin; projeção mínima de membro depende de PROFILE-01 |
| Wallet | `name`, `accountKind`, `bank`, `holder`, `pix`, `isArchived`, `divideExpensesEnabled`, `updatedAt` | `ownerId`, `memberIds`, `type`, createdAt | `balance`, membership events |
| Transaction | decisão TX-01 para draft/metadata | id, walletId, creator, ledger links | amount/value quando efetivado, payer/source, status FI, revision, commandId, reversals, reasons |
| Budget | category, month, limit, status, recurrence conforme BUD-01 | id, walletId, createdBy, createdAt | nenhum atual |
| Settlement | decisão SET-01 para declaração | walletId, parties, source transaction, settled history | status final, settledAt, supersession, reconciliation |
| Card | nome/apresentação e estado não financeiro conforme CARD-01 | id, ownerMemberId, household identity | balanceAmount, usedLimit, invoice/charge links, access projection |
| Invoice/charge/credit/payment | nenhum | todos | todos; AO quando evento/histórico |
| Goal | nome, target, prazo, descrição/status conforme GOAL-01 | id, creator, wallet/membership sem operação segura | currentAmount, revision, movements |
| Purchase | item metadata/consumo conforme PUR-01 | id, scope, transaction/payment links, creator | qualquer efeito ou responsabilidade financeira |
| Consumer | nome/avatar/status | id, walletId, createdAt | — |
| Task/routine/list | conteúdo operacional | id, scopeId, creator/createdAt | eventos de push quando aplicável |
| List item | descrição, quantidade, estado | id, listId, scopeId, autoria | purchase event AO |
| Consumption event | nenhum após create, exceto campos explícitos de invalidação | id, scopeId, product/purchase identity, createdAt | — |
| Custom category | name, parentId, icon, archived, updatedAt | id, scopeId, createdAt | — |
| Invite | status limitado e updatedAt | walletId, inviter, recipient identity, createdAt | acceptance/membership |

## 6. Consultas, autorização e índices

Não existe `firestore.indexes.json` no estado auditado. As seguintes consultas
devem ser reproduzidas em testes e registradas em índices quando exigido pelo
Firestore:

As famílias Q-03, Q-07, Q-10, Q-12 e Q-13 possuem formatos materialmente diferentes e foram desdobradas. O ID da família permanece como referência; somente os IDs folha abaixo contam como consultas executáveis.

| ID | Consumidor e predicados reais | Autorização | Índice | Compatibilidade com `firestore.rules.proposed` | Teste positivo / negativo |
|---|---|---|---|---|---|
| Q-01 | `WalletRepository`: `wallets`, `type == individual AND ownerId == uid` | owner no predicado | duas igualdades; verificar no Emulator | **parcial**: `walletMember` permite owner/member, mas a regra não diferencia Solo e não há teste da query | owner lista / outro uid e query ampla negados |
| Q-02 | `WalletRepository`: `type == shared AND memberIds array-contains uid` | member atual no predicado | composto provável (`type`, array) | **parcial**: membership é compatível, mas `type` não é exigido pela regra | member lista / externo e removido negados |
| Q-03a | `PartnerInviteRepository.getSentInvites`: `inviterUserId == uid`, `orderBy createdAt desc` | remetente | composto provável (igualdade + ordem) | **incompatível**: linha 116 nega todo read | remetente lista / outro uid negado |
| Q-03b | `getReceivedInvites`: `invitedEmail == auth.email AND status == pending` | destinatário por email verificado | duas igualdades; verificar no Emulator | **incompatível**: linha 116 nega todo read | destinatário lista / email diferente, status diferente e não verificado negados |
| Q-04 | `CreditCardRepository.getCards`: `ownerMemberId == uid` | cardOwner; campo é Auth UID | single-field | **incompatível**: linha 73 nega todo read | titular lista / terceiro negado |
| Q-05 | `CreditCardRepository.getCardPurchases/getInvoicePurchases/cardHasFinancialHistory`: collection group `transactions`, `paymentSourceId == cardId`, com filtro posterior por IDs de charges em dois consumidores | predicado não prova acesso ao cartão nem ao wallet | collection-group ainda NV | **incompatível**: transactions são deny e a query não prova escopo | futuro caminho autorizado / SDK direto de owner e terceiro negado |
| Q-06 | `SavingsGoalRepository`: `memberIds array-contains uid` | participante | single-field array | **incompatível**: coleção sem match, cai no deny final | participante lista / externo negado |
| Q-07a | purchases Solo por wallet: `users/{uid}/purchases`, `walletId == value`, `orderBy purchaseDate desc` | path do próprio uid | composto provável | **incompatível**: linha 43 nega | owner consulta / outro uid negado |
| Q-07b | purchases Nós por wallet: `wallets/{id}/purchases`, `orderBy purchaseDate desc`; `walletId` é filtrado depois | membership do wallet pai | single-field order | **incompatível**: linha 70 nega | member consulta / externo negado |
| Q-07c | purchases Solo por merchant: `merchantId == value`, `orderBy purchaseDate desc` | path do próprio uid | composto provável | **incompatível**: linha 43 nega | owner consulta / outro uid negado |
| Q-07d-SOLO | `FirebasePurchaseRepository.getPurchasesByDateRange`: `users/{uid}/purchases`, `walletId == value`, `purchaseDate >= start`, `purchaseDate <= end`, `orderBy purchaseDate desc` | path do próprio uid e walletId no predicado | composto comprovadamente necessário pela combinação igualdade + faixa/ordem; definição exata e execução no Emulator NV | **incompatível**: linha 43 nega purchases Solo | owner consulta / outro uid, wallet divergente e query sem walletId negados; `T-Q07d-SOLO` planejado |
| Q-07d-NÓS | `FirebasePurchaseRepository.getPurchasesByDateRange`: `wallets/{walletId}/purchases`, `purchaseDate >= start`, `purchaseDate <= end`, `orderBy purchaseDate desc`, sem filtro `walletId` | membership do wallet pai; o path fixa o escopo | índice de faixa/ordem; necessidade de definição composta e execução no Emulator NV | **incompatível**: linha 70 nega purchases Nós | member consulta / externo, removido e path de outro wallet negados; `T-Q07d-NÓS` planejado |
| Q-08a | `TransactionRepository.getTransactions*`: path Solo ou wallet, `orderBy date desc` | path do próprio uid ou membership do wallet pai | single-field de ordenação; validar no Emulator | **incompatível**: linhas 40/67 negam transactions | owner/member lista / cross-scope negado; `T-Q08a` planejado |
| Q-08b | `TransactionRepository.deleteRecurringSeries`: path Solo ou wallet, `recurringId == id`; o batch delete subsequente continua sujeito a TX-02 | path do próprio uid ou membership do wallet pai; leitura não autoriza delete de histórico | single-field de igualdade; validar no Emulator | **incompatível**: linhas 40/67 negam transactions | owner/member encontra série no escopo / cross-scope negado; delete de efetivada permanece deny; `T-Q08b` planejado |
| Q-09 | `BalanceSettlementRepository`: `orderBy createdAt desc` no wallet | membership pai | single-field | **incompatível**: linha 69 nega | member consulta / externo/removido negado |
| Q-10a | tasks/routines/lists: `scopeId == scope` | uid pessoal ou household member | single-field | **compatível para leitura**, mas updates/deletes são permissivos: linhas 82–98 preservam somente scope e ROUT-01 segue aberta | ator consulta / scope alheio negado |
| Q-10b | `household_list_purchase_events`: `scopeId == scope` | uid pessoal ou household member; evento AO | single-field | **compatível para read/create**; linhas 105–08 negam update/delete | ator consulta / externo e mutação posterior negados |
| Q-11 | list items: `listId == id`, sem `scopeId` no predicado | acesso à lista/scope precisa ser provado | single-field | **incompatível**: linha 101 depende de scope do recurso e a query não o restringe; update também não preserva listId/autoria | membro consulta / conhecedor apenas do listId negado |
| Q-12a | consumption events: `scopeId == scope` | uid pessoal ou household member | single-field | **parcial**: leitura/create compatíveis; linha 113 permite update amplo mantendo scope, contra invalidação limitada | membro consulta / externo negado; update extra negado |
| Q-12b | consumption events: `productId == id`, sem scope | nenhum predicado de autorização | single-field | **incompatível**: regra exige escopo do recurso, que a query não prova | consulta só por produto deve falhar / versão futura com scope passa |
| Q-13a | `FirestoreCatalogRepository`: products `reviewStatus == published`, com/sem `limit(100)` | autenticado e publicado | single-field | **parcial e excessivamente permissiva**: linha 120 permite qualquer documento a autenticado, inclusive draft | publicado passa / draft e query sem status devem falhar |
| Q-13b | variants: `reviewStatus == published AND barcode == value` | autenticado e publicado | composto provável | **parcial e excessivamente permissiva**: linha 123 não verifica status | variant publicada passa / draft deve falhar |
| Q-14 | backend: collection group `cards`, `cardId == id` | Admin SDK valida domínio | collection-group NV | **não aplicável**: Admin SDK ignora rules; SDK cliente deve permanecer negado | Function autorizada / SDK direto negado |
| Q-15 | backend: `financialOperations`, `invoiceId == id` | callable valida acesso ao cartão | single-field/ordem real NV | **não aplicável ao backend**; linha 72 nega SDK direto | callable autorizado / SDK direto negado |
| Q-16 | `OrbitResetService`: `wallets/{id}/resetRequests`, `status == pending`, `limit(1)` | member atual; mutação depende de RESET-01 | single-field | **incompatível**: não há match da subcoleção | member consulta / externo negado |
| Q-17 | `notification-worker/src/index.js:validateConnectedHousehold`: REST `runQuery`, somente `memberIds ARRAY_CONTAINS sender`; `type == shared` e recipient são filtrados após leitura | token do sender; query deveria provar wallet shared e membership | composto provável ao adicionar `type` | **parcial**: `walletMember` pode aceitar membership, mas a proposta não exige `type`; não satisfaz a política pretendida | worker autorizado / query sem type e sender externo negados |

## 7. Incompatibilidades confirmadas

1. `firestore.rules.proposed` bloqueia onboarding, wallets create, transações,
   cartões, metas, compras, orçamentos, convites e históricos usados pelo app.
2. `firestore.rules.test` não é política de produção e não cobre a maior parte
   dos repositórios acima.
3. `getEligibleCards` faz scan global de cartões; nunca deve ser resolvido
   tornando cartões globalmente legíveis.
4. collection group global de transações de cartão não prova autorização do
   chamador.
5. `household_list_items` permite hoje update baseado apenas no novo scope.
6. a regra raiz de `users/{uid}` em test permite qualquer write/delete.
7. cliente ainda tenta escrever saldo, transações, settlements, cards e reset
   amplo em caminhos que uma política segura deve negar total ou parcialmente.
8. a proposta omite `creditCardAccess` e subcoleções financeiras de cartão.
9. não há configuração versionada de índices.
10. testes Flutter com fake Firestore não comprovam regras reais.
11. App Check não está exigido nos callables.
12. o Notification Worker usa token do usuário e depende das regras: sua query
    de wallets não contém `type == shared`, e o point-get de transação Nós não
    possui autorização correspondente nas regras atuais.
13. `catalogProducts` e `variants` permitem qualquer leitura autenticada nas linhas 120/123 da proposta, sem exigir `reviewStatus == published`.
14. tasks, routines e lists preservam apenas `scopeId` no update; autoria, `createdAt` e demais imutáveis da seção 5 não estão protegidos.
15. routines podem ser excluídas por qualquer membro enquanto ROUT-01 está aberta; o comportamento seguro é deny.
16. `consumption_events` aceita update amplo se o scope não mudar, em conflito com invalidação limitada.
17. `catalogCandidates` permite delete direto pelo dono, incompatível com a preservação do fluxo de moderação e sem contrato de remoção aprovado.

### 7.1 Q-05 — histórico de cartões

- **Existe:** `CreditCardRepository.getCardPurchases`, `getInvoicePurchases` e `cardHasFinancialHistory`. Os dois primeiros autorizam inicialmente por `getCardById` (titular) ou `getAuthorizedCardById` (usuário autorizado no contexto Nós), leem charges e depois fazem collection group global por `paymentSourceId`; o filtro por IDs de charges ocorre em Dart. O terceiro retorna booleano para impedir exclusão de cartão com histórico.
- **Dados usados hoje:** os fluxos de listagem materializam `TransactionModel` completo e ordenam por data; o guard de exclusão precisa apenas da existência de histórico. Esses contratos de retorno são diferentes e não devem compartilhar uma permissão global.
- **Não existe:** callable ou projeção comprovada que substitua essas consultas. Os callables de histórico de fatura/crédito não foram comprovados como substitutos do histórico geral de compras nem do booleano de exclusão.
- **Recomendação arquitetural, não decisão:** expor somente dados vinculados a charges do cartão após validar cardOwner ou `authorizedCardUser` ativo; separar listagem do guard de existência; migrar os três consumidores apenas depois de definir contrato de retorno e idempotência.
- **Estado:** **PENDENTE DE PROJETO TÉCNICO — NÃO IMPLEMENTAR AINDA**. Não há nome de endpoint, path de projeção ou payload aprovado.

### 7.2 Q-17 — Notification Worker

- Consumidor: `notification-worker/src/index.js:validateConnectedHousehold`.
- Consulta atual: REST `documents:runQuery` com apenas `memberIds ARRAY_CONTAINS senderUserId`.
- Validação posterior: o Worker filtra `type == shared`, confirma sender e recipient em `memberIds` e confere o `scopeId`. Isso reduz o resultado usado, mas não torna a leitura inicial autorizável por uma regra que exija `type` no predicado.
- Alteração técnica necessária: compor `AND(type EQUAL shared, memberIds ARRAY_CONTAINS sender)` no StructuredQuery. O campo `type` existe e é comparado com `shared` nos documentos retornados, portanto a forma é compatível com a estrutura observada; a necessidade de índice composto permanece NV até Emulator.
- Impacto esperado: reduz documentos candidatos e permite que uma regra de listagem exija simultaneamente tipo compartilhado e membership do sender. A validação de recipient e `scopeId` continua obrigatória no Worker.
- Estado: mudança futura comprovável no consumidor, mas **não implementada nesta etapa**.

## 8. Decisões de produto ainda necessárias

Nenhuma decisão abaixo deve ser inferida durante a escrita das regras.

Responsável provisório por todas as decisões: **Aline / Product Owner — pendente de validação**. Esta atribuição não implica decisão tomada.

| ID | Decisão e alternativas | Responsável | Impacto funcional | Consequência enquanto aberta |
|---|---|---|---|---|
| BUD-01 | Somente o autor pode editar, pausar, arquivar, restaurar ou excluir um orçamento Nós, enquanto membro atual | Aline / Product Owner — aprovada | Membros atuais podem consultar e criar em nome próprio; o titular não recebe exceção por titularidade | negar mutação por terceiros, membros removidos e registros sem autoria comprovada |
| TX-01 | Draft/pending por (a) allowlist direta ou (b) somente Function | Aline / Product Owner — pendente de validação | define criação offline e edição preliminar | negar campos FI e efetivação; usar F |
| TX-02 | Recorrência por (a) excluir somente futuras não efetivadas ou (b) arquivar template | Aline / Product Owner — pendente de validação | define o que some da agenda futura | nunca excluir histórico efetivado |
| SET-01 | Declaração/cancelamento por (a) C com allowlist ou (b) somente F | Aline / Product Owner — pendente de validação | define latência e trilha de confirmação | confirmação/liquidação sempre F; settled imutável |
| CARD-01 | Metadata editável por (a) allowlist do titular ou (b) somente F | Aline / Product Owner — pendente de validação | define edição de apresentação/estado | titularidade, acesso, limites usados e efeitos somente F |
| GOAL-01 | Sharing por (a) titular direto ou (b) Function transacional | Aline / Product Owner — pendente de validação | define inclusão/remoção de participantes | negar mudança direta de membership |
| PUR-01 | Após efetivação: (a) allowlist cadastral ou (b) toda correção por F | Aline / Product Owner — pendente de validação | define edição de itens sem mudar o ledger | preservar links financeiros/identidade; correção FI via F |
| PROFILE-01 | Perfil de membro por (a) projeção mínima, (b) callable, ou (c) mecanismo seguro equivalente | Aline / Product Owner — pendente de validação | mantém nomes/avatares sem expor email, preferências ou documento completo | negar leitura de `users/{uid}` de terceiro; UI pode ficar sem nome/avatar até existir mecanismo seguro |
| ROUT-01 | Exclusão por (a) autor, (b) owner, ou (c) qualquer membro | Aline / Product Owner — pendente de validação | define governança de rotinas compartilhadas | negar exclusão compartilhada |
| RESET-01 | Quórum por (a) owner, (b) todos, ou (c) limiar explícito | Aline / Product Owner — pendente de validação | define quando o reset pode prosseguir | nenhuma exclusão; request não implica execução |

## 9. Testes obrigatórios para a Etapa 2

Para cada operação `C`, executar a família `T-G01` a `T-G10` aplicável:

1. `T-G01`: ator autorizado executa a operação real;
2. `T-G02`: não autenticado é bloqueado;
3. `T-G03`: usuário externo é bloqueado;
4. `T-G04`: membro removido/revogado é bloqueado imediatamente;
5. `T-G05`: mudança de owner/member/scope/creator/createdAt é bloqueada;
6. `T-G06`: campo adicional fora da allowlist é bloqueado;
7. `T-G07`: update/delete de FI/AO é bloqueado;
8. `T-G08`: query ampla sem predicado de autorização é bloqueada;
9. `T-G09`: query real passa sem depender de filtro posterior em Flutter/Worker;
10. `T-G10`: caminhos Solo legado e moderno mantêm o mesmo isolamento.

Para operações backend-only: `T-F01` exercita o caminho positivo através da Function; `T-F02` comprova que a mesma escrita/leitura privilegiada pelo SDK cliente é negada, inclusive ao owner.

### 9.1 Testes individuais de queries

Cada ID abaixo é uma **especificação planejada**, não um teste implementado ou executado. Os testes existentes em `firestore-security-tests` carregam `firestore.rules.test`; nenhum resultado deles comprova `firestore.rules.proposed`. Toda especificação abaixo permanece pendente de implementação e execução no Emulator contra as regras candidatas.

| ID | Query/objetivo | Ator/contexto | Positivo | Negativo | Esperado |
|---|---|---|---|---|---|
| T-Q01 | Q-01, listar Solo | owner autenticado | predicados type+owner corretos | outro uid ou query ampla | somente wallets próprias; demais deny |
| T-Q02 | Q-02, listar Nós | member atual | type+array membership | externo e removido | member recebe somente seus wallets; demais deny |
| T-Q03 | Q-03a/Q-03b, convites enviados e recebidos | remetente; destinatário com email verificado | cada formato retorna apenas sua parte | uid/email diferente, email não verificado e query ampla | allow somente por identidade; demais deny |
| T-Q04 | Q-04, cartões do titular | cardOwner (`ownerMemberId == auth.uid`) | titular lista | terceiro/authorized user tenta query de owner | titular allow; demais deny |
| T-Q05 | Q-05, impedir collection group global e validar futuro substituto | cardOwner ou authorizedCardUser ativo | futuro caminho backend retorna apenas charges vinculadas | SDK direto por owner/terceiro e card revogado | backend allow após projeto; SDK deny |
| T-Q06 | Q-06, metas participantes | participante | array membership | externo/removido | somente participante allow |
| T-Q07a | Q-07a, compras Solo por wallet | owner Solo | walletId + order no path próprio | outro uid, wallet divergente e query ampla | formato autorizado allow; demais deny |
| T-Q07b | Q-07b, compras Nós por wallet | member atual | order no path do wallet | externo/removido e outro wallet | formato autorizado allow; demais deny |
| T-Q07c | Q-07c, compras Solo por merchant | owner Solo | merchantId + order no path próprio | outro uid e query ampla | formato autorizado allow; demais deny |
| T-Q07d-SOLO | Q-07d-SOLO, intervalo Solo | owner Solo | walletId + limites de data + order | outro uid, wallet divergente e ausência de walletId | formato autorizado allow; demais deny; índice validado no Emulator |
| T-Q07d-NÓS | Q-07d-NÓS, intervalo Nós | member atual | limites de data + order no path do wallet | externo/removido e outro wallet | formato autorizado allow; demais deny; índice validado no Emulator |
| T-Q08a | Q-08a, listagem por data | owner/member do path | orderBy date no escopo | cross-scope | somente escopo autorizado allow |
| T-Q08b | Q-08b, série recorrente | owner/member do path | recurringId no escopo | cross-scope e tentativa de apagar histórico efetivado | leitura no escopo allow; delete protegido por TX-02 |
| T-Q09 | Q-09, settlements ordenados | member atual | query no wallet membro | externo/removido | member allow; demais deny |
| T-Q10 | Q-10a/Q-10b, objetos de rotina e eventos AO | uid pessoal ou household member | cada coleção por scope | scope alheio; update/delete de evento | read autorizado; evento imutável |
| T-Q11 | Q-11, itens por lista | member da lista e scope | futura query que prove list+scope | query apenas por listId e externo | consulta atual deny até provar scope |
| T-Q12 | Q-12a/Q-12b, consumo por scope/produto | member do scope | consulta por scope | productId sem scope, externo e update amplo | scope allow; forma global/update extra deny |
| T-Q13 | Q-13a/Q-13b, catálogo publicado | autenticado | products e variants published | draft e query sem reviewStatus | apenas published allow |
| T-Q14 | Q-14, reconciliação backend | Function com ator autorizado | Admin SDK após validação | SDK cliente e Function sem autorização | somente backend autorizado |
| T-Q15 | Q-15, histórico financeiro backend | callable com acesso ao cartão | invoice autorizada | SDK direto, card alheio/revogado | somente callable autorizado |
| T-Q16 | Q-16, reset request pendente | member atual | status pending no wallet | externo/removido e mutação sem quórum | read member; execução continua bloqueada |
| T-Q17 | Q-17, wallet compartilhada no Worker | sender member com token | consulta futura type+array e valida recipient/scope | consulta atual sem type, sender externo, recipient ausente | somente forma completa allow |

| Classe de autorização | Caminho positivo | Caminho negativo obrigatório |
|---|---|---|
| Cliente direto permitido | SDK autenticado com owner/member/scope e allowlist corretos | externo, revogado, scope alheio ou campo extra negado |
| Cliente direto proibido mesmo ao owner | nenhum write privilegiado por SDK | owner e terceiro recebem deny |
| Somente Cloud Function | callable autenticado valida ator, payload e revisão e executa via Admin SDK | chamada sem autorização falha; SDK direto permanece negado |
| Leitura por escopo | query inclui todos os predicados que provam owner/member/publicação | query ampla ou filtro posterior em Flutter/Worker é negado |
| Append-only | Function cria novo evento; leitor autorizado o consulta | cliente não cria, atualiza nem exclui; backend não reescreve evento |

Casos específicos:

- criação de perfil próprio; criação para terceiro e delete bloqueados;
- carteiras Solo/Nós, queries Q-01/Q-02 e membership direta bloqueada;
- pending/draft permitido conforme TX-01, efetivação e campos FI bloqueados;
- budgets conforme BUD-01;
- settlements: settled/superseded/delete bloqueados;
- cartão owner, authorizedCardUser, revogado e terceiro;
- `creditCardAccess` ilegível por terceiros e impossível de escrever por C;
- invoices/charges/history read-only autorizado;
- metas compartilhadas e movement write bloqueado;
- purchase cross-wallet/cross-user bloqueada;
- consumer com troca de walletId bloqueado;
- consumption event com troca de scope/identidade bloqueado;
- task/routine/list cross-household bloqueados;
- list item com mudança de scope/listId bloqueado;
- categorias cross-scope bloqueadas;
- convite com identidade alterada/aceite direto bloqueados;
- reset amplo impossível pelo cliente;
- todos os callables rejeitam ausência de Auth e, quando ativado, App Check;
- callables sensíveis rejeitam owner/member/revision/commandId inválidos.

## 10. Critério de aceite deste contrato

A Etapa 1 pode ser aceita quando:

- cada operação executável de repositório Firestore e callable listado estiver associada a um ID; APIs desativadas devem permanecer explicitamente fora da contagem;
- decisões abertas tiverem owner humano e não forem escondidas em regras;
- campos FI e AO estiverem classificados como backend-only;
- os 26 formatos executáveis das famílias Q-01 a Q-17 tiverem especificação de teste positivo/negativo, compatibilidade com a proposta e índice avaliado;
- os testes planejados forem implementados e executados no Emulator contra as regras candidatas; testes atuais de `firestore.rules.test` não satisfazem este critério;
- Q-05 tiver projeto técnico aprovado e Q-17 tiver o predicado completo implementado e validado;
- nenhuma solução depender de leitura global seguida de filtro em Dart;
- a Etapa 2 puder derivar testes diretamente dos IDs deste documento.

## 11. Registro central de IDs estáveis

Este registro referencia as definições canônicas e enumera cada ID individualmente. Q-03, Q-07, Q-10, Q-12 e Q-13 são nomes de família, não IDs executáveis adicionais.

| Categoria | IDs definidos | Definição canônica |
|---|---|---|
| Operações Flutter diretas | `USR-C01`, `USR-C02`, `USR-C03`, `USR-C04`; `WAL-C01`, `WAL-C02`, `WAL-C03`, `WAL-C04`, `WAL-C06`, `WAL-C09`; `TX-C01`, `TX-C02`, `TX-C03`, `TX-C04`, `TX-C05`; `SET-C01`, `SET-C02`; `CARD-C01`, `CARD-C02`, `CARD-C03`, `CARD-C04`, `CARD-C05`, `CARD-C06`; `BUD-C01`; `GOAL-C01`, `GOAL-C02`, `GOAL-C03`; `PUR-C01`, `PUR-C02`; `CON-C01`, `CON-C02`; `MEM-C01`; `TASK-C01`; `ROUT-C01`; `LIST-C01`, `LIST-C02`, `LIST-C03`, `LIST-C04`; `CAT-C01`; `INVITE-C01`; `CATALOG-C01`, `CATALOG-C02`; `RESET-C01`, `RESET-C02`, `RESET-C03`; `WORK-C01`, `WORK-C02`, `WORK-C03` | seções 3.1–3.12; 48 IDs |
| Invocações Flutter de backend | `WAL-F03`, `WAL-F04`, `WAL-F05`, `WAL-F06`; `TX-F01`, `TX-F02`, `TX-F03`, `TX-F04`, `TX-F05`; `SET-F01`, `SET-F02`; `CARD-F01`, `CARD-F02`, `CARD-F03`, `CARD-F04`; `INV-F01`, `INV-F02`, `INV-F03`, `INV-F04`, `INV-F05`, `INV-F06`, `INV-F07`, `INV-F08`, `INV-F09`; `GOAL-F01`; `INVITE-F01` | seções 3.2–3.10; 26 IDs |
| Callables exportados | `F-INV-01`; `F-HH-01`, `F-HH-02`, `F-HH-03`; `F-CARD-01`; `F-TX-01`, `F-TX-02`, `F-TX-03`; `F-WAL-01`; `F-SET-01`; `F-INV-02`, `F-INV-03`, `F-INV-04`, `F-INV-05`, `F-INV-06`, `F-INV-07`, `F-INV-08`, `F-INV-09`, `F-INV-10`; `F-AMEND-01`, `F-AMEND-02`; `F-REC-01`; `F-REV-01`; `F-PUR-01`, `F-PUR-02`, `F-PUR-03`; `F-WAL-02`; `F-GOAL-01` | seção 4; 28 exports `onCall` |
| Serviço backend interno | `F-CATALOG-01` | seção 4; factory não exportada como callable/HTTP |
| Consultas executáveis | `Q-01`, `Q-02`, `Q-03a`, `Q-03b`, `Q-04`, `Q-05`, `Q-06`, `Q-07a`, `Q-07b`, `Q-07c`, `Q-07d-SOLO`, `Q-07d-NÓS`, `Q-08a`, `Q-08b`, `Q-09`, `Q-10a`, `Q-10b`, `Q-11`, `Q-12a`, `Q-12b`, `Q-13a`, `Q-13b`, `Q-14`, `Q-15`, `Q-16`, `Q-17` | seção 6; 26 formatos |
| Decisões | `BUD-01`, `TX-01`, `TX-02`, `SET-01`, `CARD-01`, `GOAL-01`, `PUR-01`, `PROFILE-01`, `ROUT-01`, `RESET-01` | seção 8; 10 IDs |
| Especificações de teste planejadas | `T-G01`, `T-G02`, `T-G03`, `T-G04`, `T-G05`, `T-G06`, `T-G07`, `T-G08`, `T-G09`, `T-G10`; `T-Q01`, `T-Q02`, `T-Q03`, `T-Q04`, `T-Q05`, `T-Q06`, `T-Q07a`, `T-Q07b`, `T-Q07c`, `T-Q07d-SOLO`, `T-Q07d-NÓS`, `T-Q08a`, `T-Q08b`, `T-Q09`, `T-Q10`, `T-Q11`, `T-Q12`, `T-Q13`, `T-Q14`, `T-Q15`, `T-Q16`, `T-Q17`; `T-F01`, `T-F02` | seção 9; 34 IDs; nenhum declarado executado contra a proposta |

Contagem recalculada: **74 operações Flutter reais** (48 diretas e 26 invocações backend), **29 elementos backend** (28 callables exportados + 1 serviço interno), **26 formatos de consulta**, **10 decisões** e **34 especificações de teste planejadas**, totalizando **173 IDs válidos**. `WAL-C05` é somente referência histórica desativada e está fora da contagem. `TX-F06` continua ausente do inventário Flutter; `F-AMEND-02` representa o callable backend `correctSettledTransaction`.

## 12. Evidências fechadas e itens não verificados

- **Confirmado, confiança alta:** `ownerMemberId` contém Firebase Auth UID. `lib/features/home/data/repositories/credit_card_repository.dart:createCard/getCards` grava e consulta o `currentUser.uid`; `functions/lib/card-access.js` compara o campo com `claims.uid`. O nome do campo não representa ID interno de membro.
- **Confirmado no repositório, confiança alta:** `createModerationService` em `functions/index.js` é factory injetável exportada pelo módulo, mas não é registrada por `onCall`/`onRequest`. `docs/catalog_moderation_local.md` a descreve como ferramenta administrativa autenticada a ser configurada fora do repositório. Uma exposição administrativa externa existente permanece **NV**.
- **Confirmado, confiança alta:** `TransactionModel.toMap()` mistura identidade (`walletId`, `createdByUserId`, payer/user do cartão), responsabilidade (`memberShares`), valor, origem, estados/revisão do ledger e metadata; `CreditCardModel.toMap()` mistura `ownerMemberId`, `usedLimit`, `balanceAmount`, limite/modalidade e metadata; `PurchaseModel.toMap()` mistura `userId`, `walletId`, `scopeId`, subtotal/desconto/total e itens. Logo, nenhuma regra pode aceitar `toMap()` integral como allowlist de update; a lista exata por estado continua sendo requisito da Etapa 2.
- **Confirmado, confiança alta:** Q-01 a Q-17 agora registram os predicados observados e o teste de autorização esperado. A suficiência de cada índice permanece **NV** até execução no Emulator com o arquivo de índices futuro.
- **NV residual:** correspondência linha a linha de todos os campos concretos de `toMap()` com allowlists finais; contrato de PROFILE-01; decisões BUD/TX/SET/CARD/GOAL/PUR/ROUT/RESET; exposição administrativa externa da moderação; índices efetivamente exigidos pelo planner.
