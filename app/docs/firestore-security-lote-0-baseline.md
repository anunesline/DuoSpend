# Orbit — Firestore security Lote 0 baseline

This is a local-only Emulator baseline. It is not a production security approval.

## Isolation

- Firebase project ID: `demo-orbit-security`
- Firestore: `8080`
- Authentication: `9099`
- Functions: `5001`
- Emulator UI: `4000`
- Rules: `firestore.rules.test`
- Java 17: `C:\Program Files\Eclipse Adoptium\jdk-17.0.19.10-hotspot\bin\java.exe`
- Firebase CLI: `15.33.0`, invoked through `npx firebase-tools@15.33.0`

The production Flutter block remains in `firebase.json`. `.firebaserc` selects the fictitious local project for Emulator commands. No production project is selected by the local test command.

## Initial test scope

- unauthenticated versus authenticated access;
- user A versus user B private profile data;
- Solo wallet ownership;
- shared wallet membership;
- rejection of `ownerId` and `memberIds` changes;
- administrative catalog queue denial.

## Known limitations

These are test-only rules for Lote 0. They are not complete Orbit rules and do not cover the full transactions, purchases, cards, invoices, budgets, goals, routines, consumption, invitations, legacy paths, or multi-document financial operations. Passing this suite does not mean Orbit is secure and is not a deployment recommendation.

## Initial legacy/modern inventory

- `users/{uid}/wallets/{walletId}` and `wallets/{walletId}`;
- `users/{uid}/transactions/{transactionId}` and `wallets/{walletId}/transactions/{transactionId}`;
- `users/{uid}/purchases/{purchaseId}` and `wallets/{walletId}/purchases/{purchaseId}`;
- `users/{uid}/budgets/{budgetId}` and `wallets/{walletId}/budgets/{budgetId}`;
- `users/{uid}/products/{productId}/priceHistory/{observationId}`;
- `creditCards/{cardId}` with `invoices` and `charges`;
- `savingsGoals/{goalId}` with `movements`;
- household collections using `scopeId`;
- `consumption_events` using `scopeId`;
- catalog and private candidate/moderation collections.

All paths not covered by `firestore.rules.test` remain outside this Lote 0 baseline, especially shared scope collections, cards, transactions, purchases, goals, routines, consumption, invitations, and legacy fallbacks.
