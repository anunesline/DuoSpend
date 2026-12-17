const test = require('node:test');
const assert = require('node:assert/strict');
const admin = require('firebase-admin');
const {execFile} = require('node:child_process');
const {promisify} = require('node:util');
const path = require('node:path');
const {fingerprint} = require('../financial-ledger');

const project = 'demo-orbit-security';
assert.equal(process.env.GCLOUD_PROJECT, project);
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
if (!admin.apps.length) admin.initializeApp({projectId: project});
const db = admin.firestore();

async function actor() {
  const email = `transfer-${crypto.randomUUID()}@example.test`;
  const password = 'OrbitTest123!';
  const {uid} = await admin.auth().createUser({email, password});
  const login = await fetch('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo', {
    method: 'POST', headers: {'content-type': 'application/json'},
    body: JSON.stringify({email, password, returnSecureToken: true}),
  });
  assert.ok(login.ok);
  const {idToken} = await login.json();
  const call = async (name, data) => {
    const response = await fetch(`http://127.0.0.1:5001/${project}/us-central1/${name}`, {
      method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${idToken}`},
      body: JSON.stringify({data}),
    });
    return {status: response.status, body: await response.json()};
  };
  return {uid, call, idToken};
}

async function denied(call, name, data, message) {
  const response = await call(name, data);
  assert.equal(response.status, 403);
  assert.equal(response.body.error.message, message);
}

async function sharedWallet(label) {
  const [owner, member, outsider] = await Promise.all([actor(), actor(), actor()]);
  const wallet = db.doc(`wallets/${owner.uid}-${label}`);
  const memberIds = [owner.uid, member.uid].sort();
  const household = db.doc(`households/household:${memberIds.join('|')}`);
  await wallet.set({type: 'shared', ownerId: owner.uid, memberIds});
  return {owner, member, outsider, wallet, memberIds, household};
}

test('ensureHouseholdDocument creates one active household for the authorized wallet', async () => {
  const {member, outsider, owner, wallet, memberIds, household} = await sharedWallet('ensure');
  const name = 'ensureHouseholdDocument';
  await denied(outsider.call, name, {walletId: wallet.id}, 'active_shared_wallet_required');
  await denied(member.call, name, {walletId: `${wallet.id}-missing`}, 'wallet_not_found');
  assert.equal((await household.get()).exists, false);
  const results = await Promise.all([owner.call(name, {walletId: wallet.id}), member.call(name, {walletId: wallet.id})]);
  assert.deepEqual(results.map(result => result.status), [200, 200]);
  assert.deepEqual(results.map(result => result.body.result.idempotent).sort(), [false, true]);
  const before = (await household.get()).data();
  assert.equal(before.walletId, wallet.id);
  assert.equal(before.status, 'active');
  assert.deepEqual(before.memberIds, memberIds);
  const collision = db.doc(`wallets/${wallet.id}-second`);
  await collision.set({type: 'shared', ownerId: owner.uid, memberIds});
  await denied(member.call, name, {walletId: collision.id}, 'household_inconsistency_requires_review');
  assert.deepEqual((await household.get()).data(), before);
});

test('leaveSharedWallet closes the former household and restricts departure to the caller', async () => {
  const {member, outsider, owner, wallet, memberIds, household} = await sharedWallet('leave');
  const name = 'leaveSharedWallet';
  await denied(outsider.call, name, {walletId: wallet.id}, 'shared_membership_required');
  await denied(owner.call, name, {walletId: wallet.id}, 'owner_cannot_be_removed');
  await denied(member.call, name, {walletId: `${wallet.id}-missing`}, 'wallet_not_found');
  assert.deepEqual((await wallet.get()).data().memberIds, memberIds);
  assert.equal((await household.get()).exists, false);
  const result = await member.call(name, {walletId: wallet.id, memberId: owner.uid});
  assert.equal(result.status, 200, JSON.stringify(result.body));
  assert.equal(result.body.result.removedMemberId, member.uid);
  assert.deepEqual((await wallet.get()).data().memberIds, [owner.uid]);
  assert.equal((await household.get()).data().status, 'closed');
  await denied(member.call, name, {walletId: wallet.id}, 'shared_membership_required');
  assert.deepEqual((await wallet.get()).data().memberIds, [owner.uid]);
});

test('removeSharedMember requires the owner and converges on one removal', async () => {
  const {member, outsider, owner, wallet, memberIds, household} = await sharedWallet('remove');
  const name = 'removeSharedMember';
  const data = {walletId: wallet.id, memberId: member.uid};
  await denied(outsider.call, name, data, 'shared_membership_required');
  await denied(member.call, name, data, 'wallet_owner_required');
  await denied(owner.call, name, {...data, walletId: `${wallet.id}-missing`}, 'wallet_not_found');
  assert.deepEqual((await wallet.get()).data().memberIds, memberIds);
  assert.equal((await household.get()).exists, false);
  const results = await Promise.all([owner.call(name, data), owner.call(name, data)]);
  assert.deepEqual(results.map(result => result.status), [200, 200]);
  assert.deepEqual(results.map(result => result.body.result.idempotent).sort(), [false, true]);
  assert.deepEqual((await wallet.get()).data().memberIds, [owner.uid]);
  assert.equal((await household.get()).data().status, 'closed');
});

test('depositIntoWallet requires ownership and commits one credit and one history entry', async () => {
  const {uid, call} = await actor();
  const wallet = db.doc(`wallets/${uid}-deposit`);
  const foreign = db.doc(`wallets/${uid}-foreign-deposit`);
  await Promise.all([
    wallet.set({ownerId: uid, type: 'individual', balance: 10}),
    foreign.set({ownerId: 'other', type: 'individual', balance: 20}),
  ]);
  const payload = {walletId: wallet.id, amount: 4.25, operationId: 'test-deposit'};
  const name = 'depositIntoWallet';
  await denied(call, name, {...payload, walletId: foreign.id}, 'wallet_deposit_access_denied');
  await denied(call, name, {...payload, walletId: `${uid}-missing`}, 'wallet_deposit_account_not_found');
  await denied(call, name, {...payload, amount: 1.001}, 'wallet_deposit_input_invalid');
  const entries = db.collection(`users/${uid}/transactions`);
  assert.equal((await entries.get()).size, 0);
  assert.equal((await wallet.get()).data().balance, 10);
  assert.equal((await foreign.get()).data().balance, 20);
  const results = await Promise.all([call(name, payload), call(name, payload)]);
  assert.deepEqual(results.map(result => result.status), [200, 200]);
  assert.deepEqual(results.map(result => result.body.result.idempotent).sort(), [false, true]);
  await denied(call, name, {...payload, amount: 5}, 'wallet_deposit_operation_conflict');
  assert.equal((await wallet.get()).data().balance, 14.25);
  const snapshot = await entries.get();
  assert.equal(snapshot.size, 1);
  assert.equal(snapshot.docs[0].data().value, 4.25);
  assert.equal(snapshot.docs[0].data().paidByMemberId, uid);
});

test('confirmSettlementReceipt binds each private principal to its recorded member', async () => {
  const {owner: payer, member: receiver, outsider, wallet} = await sharedWallet('receipt');
  const from = db.doc(`users/${payer.uid}/wallets/principal`);
  const to = db.doc(`users/${receiver.uid}/wallets/principal`);
  const settlement = wallet.collection('settlements').doc(`${payer.uid}-receipt`);
  const transaction = wallet.collection('transactions').doc(`${payer.uid}-receipt-tx`);
  const operation = db.doc(`financialOperations/${settlement.id}:settlement-impact:v1`);
  const state = {fromMemberId: payer.uid, toMemberId: receiver.uid, status: 'awaiting_confirmation',
    payerWalletId: 'principal', amount: 12.25};
  await Promise.all([from.set({balance: 40}), to.set({balance: 10}), settlement.set(state)]);
  const name = 'confirmSettlementReceipt';
  const payload = {settlementWalletId: wallet.id, settlementId: settlement.id,
    transactionId: transaction.id, receiverWalletId: 'principal'};
  await denied(outsider.call, name, payload, 'settlement_wallet_access_denied');
  await denied(payer.call, name, payload, 'settlement_receiver_access_denied');
  await denied(receiver.call, name, {...payload, settlementId: 'missing'}, 'settlement_not_found');
  await denied(receiver.call, name, {...payload, receiverWalletId: 'missing'}, 'settlement_wallet_owner_invalid');
  const marker = db.doc(`personalFinancialResets/${payer.uid}`);
  await marker.set({status: 'running'});
  await denied(receiver.call, name, payload, 'personal_financial_reset_in_progress');
  await marker.update({status: 'completed'});
  assert.deepEqual((await settlement.get()).data(), state);
  assert.equal((await transaction.get()).exists, false);
  assert.equal((await operation.get()).exists, false);
  assert.equal((await from.get()).data().balance, 40);
  assert.equal((await to.get()).data().balance, 10);
  const results = await Promise.all([receiver.call(name, payload), receiver.call(name, payload)]);
  assert.deepEqual(results.map(result => result.status), [200, 200], JSON.stringify(results));
  assert.deepEqual(results.map(result => result.body.result.idempotent).sort(), [false, true]);
  assert.equal((await from.get()).data().balance, 27.75);
  assert.equal((await to.get()).data().balance, 22.25);
  assert.equal((await settlement.get()).data().status, 'settled');
  assert.equal((await transaction.get()).data().paidByMemberId, payer.uid);
  assert.equal((await operation.get()).data().actorUserId, receiver.uid);
});

for (const recurring of [false, true]) {
  const name = recurring ? 'settleRecurringOccurrence' : 'settleFinancialObligation';
  test(`${name} authorizes the persisted source and settles exactly once`, async () => {
    const {owner, member, outsider, wallet} = await sharedWallet(name);
    const principal = db.doc(`users/${owner.uid}/wallets/principal`);
    const foreign = db.doc(`wallets/${outsider.uid}-source`);
    const unproven = db.doc(`wallets/${owner.uid}-unproven-source`);
    const base = `${owner.uid}-${name}`;
    const date = '2026-10-02T12:00:00.000Z';
    const id = recurring ? `${base}-${date}` : base;
    const input = wallet.collection('transactions').doc(base);
    const output = wallet.collection('transactions').doc(id);
    const operation = db.doc(`financialOperations/${id}:wallet-impact:v1`);
    const state = {id: base, type: 'expense', walletId: wallet.id, value: 12.25,
      financialStatus: 'pending', paidByMemberId: owner.uid, date, paymentMethod: 'pix',
      ...(recurring ? {isRecurring: true, recurringId: base} : {})};
    await Promise.all([input.set(state), principal.set({balance: 50}), unproven.set({balance: 25}),
      foreign.set({type: 'individual', ownerId: outsider.uid, balance: 80})]);
    const data = {transactionWalletId: wallet.id, financialWalletId: 'principal',
      ...(recurring ? {recurringTemplateId: base, occurrenceId: id, occurrenceDate: date} : {transactionId: id})};
    await denied(outsider.call, name, {...data, financialWalletId: foreign.id},
      recurring ? 'recurring_transaction_wallet_access_denied' : 'transaction_wallet_access_denied');
    await denied(owner.call, name, {...data, financialWalletId: foreign.id}, 'financial_wallet_access_denied');
    await denied(owner.call, name, {...data, financialWalletId: unproven.id}, 'financial_wallet_access_denied');
    await denied(owner.call, name, {...data, financialWalletId: `${base}-missing`}, 'financial_wallet_not_found');
    if (recurring) {
      await denied(member.call, name, {...data, financialWalletId: foreign.id}, 'recurring_payer_access_denied');
    }
    const marker = db.doc(`personalFinancialResets/${member.uid}`);
    await marker.set({status: 'running'});
    await denied(owner.call, name, data, 'personal_financial_reset_in_progress');
    await marker.update({status: 'completed'});
    assert.deepEqual((await input.get()).data(), state);
    assert.equal((await operation.get()).exists, false);
    assert.equal((await principal.get()).data().balance, 50);
    const results = await Promise.all([owner.call(name, data), owner.call(name, data)]);
    assert.deepEqual(results.map(result => result.status), [200, 200], JSON.stringify(results));
    assert.equal((await output.get()).data().financialStatus, 'settled');
    assert.equal((await principal.get()).data().balance, 37.75);
    assert.equal((await foreign.get()).data().balance, 80);
    assert.equal((await unproven.get()).data().balance, 25);
    assert.equal((await operation.get()).data().amount, 12.25);
    if (recurring) assert.deepEqual((await input.get()).data(), state);
  });
}

test('createFinancialTransactions rejects a mixed batch atomically and deduplicates a valid batch', async () => {
  const {owner, outsider, wallet} = await sharedWallet('batch');
  const principal = db.doc(`users/${owner.uid}/wallets/principal`);
  const foreign = db.doc(`wallets/${outsider.uid}-batch`);
  const unproven = db.doc(`wallets/${owner.uid}-unproven-batch`);
  await Promise.all([principal.set({balance: 50}), unproven.set({balance: 25}),
    foreign.set({type: 'individual', ownerId: outsider.uid, balance: 80})]);
  const name = 'createFinancialTransactions';
  const entry = {id: `${owner.uid}-batch-tx`, walletId: wallet.id, value: 12.25,
    type: 'expense', financialStatus: 'settled'};
  const operation = db.doc(`financialOperations/${entry.id}:wallet-impact:v1`);
  const transaction = wallet.collection('transactions').doc(entry.id);
  const data = {transactionWalletId: wallet.id, financialWalletId: 'principal', transactions: [entry]};
  const reset = db.doc(`personalFinancialResets/${owner.uid}`);
  await reset.set({status: 'running'});
  await denied(owner.call, name, data, 'personal_financial_reset_in_progress');
  assert.equal((await transaction.get()).exists, false);
  assert.equal((await operation.get()).exists, false);
  assert.equal((await principal.get()).data().balance, 50);
  await reset.update({status: 'completed'});
  await denied(outsider.call, name, {...data, financialWalletId: foreign.id}, 'transaction_wallet_access_denied');
  await denied(owner.call, name, {...data, financialWalletId: foreign.id}, 'financial_wallet_access_denied');
  await denied(owner.call, name, {...data, financialWalletId: unproven.id}, 'financial_wallet_access_denied');
  await denied(owner.call, name, {...data, financialWalletId: 'missing'}, 'financial_wallet_not_found');
  await denied(owner.call, name, {...data, transactions: [{...entry, createdByUserId: outsider.uid}]},
    'financial_author_mismatch');
  await denied(owner.call, name, {...data, transactions: [{...entry, paidByMemberId: outsider.uid}]},
    'financial_payer_mismatch');
  await denied(owner.call, name, {...data, transactions: [{...entry, walletId: foreign.id}]},
    'transaction_wallet_mismatch');
  await denied(owner.call, name, {...data, transactions: [entry, {...entry, id: 'invalid', value: -1}]},
    'financial_transaction_invalid');
  assert.equal((await transaction.get()).exists, false);
  assert.equal((await operation.get()).exists, false);
  assert.equal((await principal.get()).data().balance, 50);
  const results = await Promise.all([owner.call(name, data), owner.call(name, data)]);
  assert.deepEqual(results.map(result => result.status), [200, 200], JSON.stringify(results));
  await denied(owner.call, name, {...data, transactions: [{...entry, value: 13}]}, 'financial_operation_conflict');
  assert.equal((await wallet.collection('transactions').get()).size, 1);
  assert.equal((await transaction.get()).data().createdByUserId, owner.uid);
  assert.equal((await operation.get()).data().amount, 12.25);
  assert.equal((await principal.get()).data().balance, 37.75);
  assert.equal((await foreign.get()).data().balance, 80);
  assert.equal((await unproven.get()).data().balance, 25);
});

test('unposted batch verifies participants, is create-only and observes the owner reset marker', async () => {
  const {owner, member, outsider, wallet} = await sharedWallet('unposted');
  const name = 'createUnpostedTransactions';
  const row = {id: 'unposted-1', walletId: wallet.id, type: 'expense', financialStatus: 'pending',
    value: 24, date: '2026-12-01T12:00:00.000Z'};
  const data = {sharedWalletId: wallet.id, transactions: [row]};
  const transaction = wallet.collection('transactions').doc(row.id);
  const marker = db.doc(`personalFinancialResets/${owner.uid}`);
  await denied(outsider.call, name, data, 'unposted_wallet_access_denied');
  await marker.set({status: 'running'});
  await denied(member.call, name, data, 'personal_financial_reset_in_progress');
  assert.equal((await transaction.get()).exists, false);
  await marker.update({status: 'completed'});
  for (const result of await Promise.all([member.call(name, data), member.call(name, data)])) {
    assert.equal(result.status, 200, JSON.stringify(result));
  }
  await denied(member.call, name, {...data, transactions: [{...row, value: 50}]}, 'unposted_transaction_conflict');
  await denied(member.call, name, {...data, transactions: [{...row, createdByUserId: outsider.uid}]}, 'unposted_transaction_invalid');
  assert.deepEqual((await transaction.get()).data(), {...row, createdByUserId: member.uid});
  assert.equal((await wallet.collection('transactions').get()).size, 1);
});

test('transaction details checks ownership and member reset before any write', async () => {
  const [owner, outsider] = await Promise.all([actor(), actor()]);
  const marker = db.doc(`personalFinancialResets/${owner.uid}`);
  const wallet = db.doc(`users/${owner.uid}/wallets/principal`);
  const ref = db.doc(`users/${owner.uid}/transactions/details`);
  const initial = {id: 'details', walletId: 'principal', type: 'expense', financialStatus: 'settled', value: 5, description: 'Before'};
  await Promise.all([wallet.create({balance: 50}), ref.create(initial)]);
  const input = {transactionId: 'details', walletId: 'principal', patch: {description: 'After'}};
  await denied(outsider.call, 'updateTransactionDetails', input, 'transaction_maintenance_access_denied');
  await marker.create({status: 'running'});
  await denied(owner.call, 'updateTransactionDetails', input, 'personal_financial_reset_in_progress');
  assert.deepEqual((await ref.get()).data(), initial);
  await marker.update({status: 'completed'});
  await denied(owner.call, 'updateTransactionDetails', {...input, patch: {value: 10}}, 'transaction_maintenance_protected_history');
  for (let i = 0; i < 2; i++) assert.equal((await owner.call('updateTransactionDetails', input)).status, 200);
  assert.deepEqual((await ref.get()).data(), {...initial, description: 'After'});
  assert.equal((await wallet.get()).data().balance, 50);
});

test('occurrence edit respects member reset and atomically preserves recurring history', async () => {
  const [owner, partner] = await Promise.all([actor(), actor()]);
  const wallet = db.doc(`wallets/recurring-${owner.uid}`);
  const rows = wallet.collection('transactions');
  const template = rows.doc(`series-${owner.uid}`);
  const marker = db.doc(`personalFinancialResets/${partner.uid}`);
  const date = '2026-10-10T00:00:00.000';
  const start = '2026-09-10T00:00:00.000';
  const record = {id: template.id, walletId: wallet.id, financialStatus: 'pending', paymentMethod: 'pix',
    value: 30, date: start, recurringStartDate: start, isRecurring: true, recurringId: template.id,
    recurringFrequency: 'monthly', recurringNeverEnds: true};
  const settled = rows.doc(`${template.id}-2026-11-10T00:00:00.000`);
  const posted = {...record, id: settled.id, isRecurring: false, financialStatus: 'settled'};
  await Promise.all([wallet.create({type: 'shared', ownerId: owner.uid, memberIds: [owner.uid, partner.uid], balance: 90}),
    marker.create({status: 'running'}), template.create(record), settled.create(posted)]);
  const input = {walletId: wallet.id, shared: true, transactionId: template.id, occurrenceDay: '2026-10-10',
    scope: 'thisAndFollowing', patch: {date, value: 35, description: 'Edited', category: '', subcategory: '', notes: null}};
  await denied(owner.call, 'editRecurringOccurrence', input, 'personal_financial_reset_in_progress');
  assert.deepEqual((await template.get()).data(), record);
  assert.equal((await rows.get()).size, 2);
  await marker.update({status: 'completed'});
  for (let i = 0; i < 2; i++) assert.equal((await owner.call('editRecurringOccurrence', input)).status, 200);
  const entries = (await rows.get()).docs.map(doc => doc.data());
  assert.equal(entries.length, 4);
  assert.equal(entries.find(row => row.id === template.id).recurringEndDate, start);
  assert.equal(entries.find(row => row.id.startsWith('recurring-')).recurringStartDate, '2026-12-10T00:00:00.000');
  assert.equal(entries.find(row => row.id.startsWith('recurring-')).value, 35);
  assert.deepEqual((await settled.get()).data(), posted);
  assert.equal((await wallet.get()).data().balance, 90);
});

test('pending wallet migration respects destination member reset and preserves balances on replay', async () => {
  const [owner, partner] = await Promise.all([actor(), actor()]);
  const origin = db.doc(`users/${owner.uid}/wallets/principal`);
  const wallet = db.doc(`wallets/move-${owner.uid}`);
  const from = db.doc(`users/${owner.uid}/transactions/move-${owner.uid}`);
  const target = wallet.collection('transactions').doc(from.id);
  const marker = db.doc(`personalFinancialResets/${partner.uid}`);
  const record = {id: from.id, walletId: 'principal', financialStatus: 'pending', value: 20, paymentMethod: 'pix'};
  await Promise.all([origin.create({balance: 30}), wallet.create({ownerId: owner.uid, type: 'shared',
    memberIds: [owner.uid, partner.uid], balance: 70}), from.create(record), marker.create({status: 'running'})]);
  const input = {transactionId: from.id, from: 'principal', to: wallet.id, fromShared: false, toShared: true};
  await denied(owner.call, 'migratePendingTransaction', input, 'personal_financial_reset_in_progress');
  assert.deepEqual((await from.get()).data(), record);
  assert.equal((await target.get()).exists, false);
  await marker.update({status: 'completed'});
  for (let i = 0; i < 2; i++) assert.equal((await owner.call('migratePendingTransaction', input)).status, 200);
  assert.equal((await from.get()).exists, false);
  assert.deepEqual((await target.get()).data(), {...record, walletId: wallet.id});
  assert.equal((await origin.get()).data().balance, 30);
  assert.equal((await wallet.get()).data().balance, 70);
  assert.equal((await db.collection('financialOperations').where('transactionId', '==', from.id).get()).size, 1);
  const back = {...input, from: wallet.id, to: 'principal', fromShared: true, toShared: false};
  assert.equal((await owner.call('migratePendingTransaction', back)).status, 200);
  assert.deepEqual((await from.get()).data(), record);
  assert.equal((await target.get()).exists, false);
  assert.equal((await db.collection('financialOperations').where('transactionId', '==', from.id).get()).size, 2);
});

test('pending assignment observes both wallet scopes and creates one audit event without moving balances', async () => {
  const owner = await actor();
  const principal = db.doc(`users/${owner.uid}/wallets/principal`);
  const source = db.doc(`wallets/assignment-${owner.uid}`);
  const ref = db.doc(`users/${owner.uid}/transactions/assignment-${owner.uid}`);
  const marker = db.doc(`personalFinancialResets/${owner.uid}`);
  const original = {id: ref.id, walletId: 'principal', type: 'expense', financialStatus: 'pending',
    paymentMethod: 'pix', paidByMemberId: owner.uid, paymentSourceId: 'principal', value: 20};
  await Promise.all([principal.create({balance: 100}), source.create({type: 'individual', ownerId: owner.uid, balance: 50}),
    ref.create(original), marker.create({status: 'running'})]);
  const input = {walletId: 'principal', transactionId: ref.id, payerId: owner.uid, sourceId: source.id,
    expectedPayer: owner.uid, expectedSource: 'principal', expectedValue: 20};
  await denied(owner.call, 'assignPendingTransaction', input, 'personal_financial_reset_in_progress');
  assert.deepEqual((await ref.get()).data(), original);
  await marker.update({status: 'completed'});
  for (let i = 0; i < 2; i++) assert.equal((await owner.call('assignPendingTransaction', input)).status, 200);
  assert.deepEqual((await ref.get()).data(), {...original, paymentSourceId: source.id});
  assert.equal((await db.collection('financialOperations').where('transactionPath', '==', ref.path).get()).size, 1);
  assert.equal((await principal.get()).data().balance, 100);
  assert.equal((await source.get()).data().balance, 50);
});

test('shared context and planned payer changes honor the other member reset', async () => {
  const [owner, partner, outsider] = await Promise.all([actor(), actor(), actor()]);
  const wallet = db.doc(`wallets/context-${owner.uid}`);
  const ref = wallet.collection('transactions').doc('context');
  const marker = db.doc(`personalFinancialResets/${partner.uid}`);
  const initial = {id: ref.id, walletId: wallet.id, financialStatus: 'pending', type: 'expense',
    purchaseFor: 'self', paidByMemberId: owner.uid, value: 20};
  await Promise.all([wallet.create({type: 'shared', ownerId: owner.uid, memberIds: [owner.uid, partner.uid], balance: 70}),
    ref.create(initial), marker.create({status: 'running'})]);
  const input = {transactionId: ref.id, walletId: wallet.id, shared: true};
  const context = {...input, patch: {purchaseFor: 'both'}};
  const planned = {...input, patch: {plannedPayerMemberId: partner.uid}};
  await denied(outsider.call, 'updateTransactionDetails', context, 'transaction_maintenance_access_denied');
  await denied(owner.call, 'updateTransactionDetails', context, 'personal_financial_reset_in_progress');
  await denied(owner.call, 'updateTransactionDetails', planned, 'personal_financial_reset_in_progress');
  assert.deepEqual((await ref.get()).data(), initial);
  await marker.update({status: 'completed'});
  assert.equal((await owner.call('updateTransactionDetails', context)).status, 200);
  assert.equal((await ref.get()).data().paidByMemberId, owner.uid);
  assert.equal((await owner.call('updateTransactionDetails', planned)).status, 200);
  assert.equal((await owner.call('updateTransactionDetails', planned)).status, 200);
  assert.deepEqual((await ref.get()).data(), {...initial, purchaseFor: 'both', paidByMemberId: null, plannedPayerMemberId: partner.uid});
  assert.equal((await wallet.get()).data().balance, 70);
});

test('individual pending deletion keeps Solo and shared scopes isolated', async () => {
  const [owner, partner, outsider] = await Promise.all([actor(), actor(), actor()]);
  const principal = db.doc(`users/${owner.uid}/wallets/principal`);
  const shared = db.doc(`wallets/delete-${owner.uid}`);
  const solo = db.doc(`users/${owner.uid}/transactions/delete-solo`);
  const joint = shared.collection('transactions').doc('delete-joint');
  const card = shared.collection('transactions').doc('keep-card');
  const marker = db.doc(`personalFinancialResets/${partner.uid}`);
  const pending = {paymentMethod: 'pix', financialStatus: 'pending', value: 10};
  const purchase = {id: card.id, walletId: shared.id, ...pending, paymentMethod: 'creditCard'};
  await Promise.all([principal.create({balance: 20}), shared.create({type: 'shared', ownerId: owner.uid,
    memberIds: [owner.uid, partner.uid], balance: 100}), solo.create({id: solo.id, walletId: 'principal', ...pending}),
    joint.create({id: joint.id, walletId: shared.id, ...pending}), card.create(purchase), marker.create({status: 'running'})]);
  const jointInput = {walletId: shared.id, transactionId: joint.id, shared: true};
  await denied(outsider.call, 'deletePendingTransactions', jointInput, 'transaction_maintenance_access_denied');
  await denied(owner.call, 'deletePendingTransactions', jointInput, 'personal_financial_reset_in_progress');
  assert.equal((await joint.get()).exists, true);
  const soloInput = {walletId: 'principal', transactionId: solo.id};
  assert.equal((await owner.call('deletePendingTransactions', soloInput)).body.result?.deleted, 1);
  await marker.update({status: 'completed'});
  await denied(owner.call, 'deletePendingTransactions', {...jointInput, transactionId: card.id}, 'transaction_maintenance_protected_history');
  assert.equal((await partner.call('deletePendingTransactions', jointInput)).body.result?.deleted, 1);
  assert.equal((await partner.call('deletePendingTransactions', jointInput)).body.result?.deleted, 0);
  assert.equal((await solo.get()).exists, false);
  assert.equal((await joint.get()).exists, false);
  assert.deepEqual((await card.get()).data(), purchase);
  assert.equal((await principal.get()).data().balance, 20);
  assert.equal((await shared.get()).data().balance, 100);
});

test('pending series deletion is atomic under reset and preserves posted history', async () => {
  const owner = await actor();
  const root = db.doc(`users/${owner.uid}`);
  const wallet = root.collection('wallets').doc('principal');
  const first = root.collection('transactions').doc('repeat-first');
  const second = root.collection('transactions').doc('repeat-second');
  const marker = db.doc(`personalFinancialResets/${owner.uid}`);
  const input = {walletId: 'principal', recurringId: 'same-series'};
  const pending = {walletId: 'principal', recurringId: input.recurringId, isRecurring: true,
    financialStatus: 'pending', paymentMethod: 'pix', value: 2};
  await Promise.all([wallet.create({balance: 50}), first.create({...pending, id: first.id}),
    second.create({...pending, id: second.id, financialStatus: 'settled'}), marker.create({status: 'running'})]);
  await denied(owner.call, 'deletePendingTransactions', input, 'personal_financial_reset_in_progress');
  await marker.update({status: 'completed'});
  await denied(owner.call, 'deletePendingTransactions', input, 'transaction_maintenance_protected_history');
  assert.equal((await first.get()).exists, true);
  assert.equal((await second.get()).data().financialStatus, 'settled');
  const independent = {...pending, recurringId: 'independent-series'};
  const [third, fourth] = ['repeat-third', 'repeat-fourth'].map(id => root.collection('transactions').doc(id));
  await Promise.all([third.create({...independent, id: third.id}), fourth.create({...independent, id: fourth.id})]);
  const valid = {...input, recurringId: independent.recurringId};
  assert.equal((await owner.call('deletePendingTransactions', valid)).body.result?.deleted, 2);
  assert.equal((await owner.call('deletePendingTransactions', valid)).body.result?.deleted, 0);
  assert.equal((await third.get()).exists, false);
  assert.equal((await fourth.get()).exists, false);
  assert.equal((await wallet.get()).data().balance, 50);
});

test('unposted private batch serializes with the owner marker without changing balances', async () => {
  const [owner, other] = await Promise.all([actor(), actor()]);
  const principal = uid => db.doc(`users/${uid}/wallets/principal`);
  const transaction = uid => db.doc(`users/${uid}/transactions/unposted-solo`);
  await Promise.all([principal(owner.uid).set({balance: 50}), principal(other.uid).set({balance: 80})]);
  const data = {transactions: [{id: 'unposted-solo', walletId: 'principal', type: 'expense',
    financialStatus: 'pending', value: 12, date: '2026-12-01T12:00:00.000Z'}]};
  const marker = db.doc(`personalFinancialResets/${owner.uid}`);
  const name = 'createUnpostedTransactions';
  const [attempt] = await Promise.all([owner.call(name, data), marker.set({status: 'running'})]);
  assert.ok([200, 403].includes(attempt.status), JSON.stringify(attempt));
  if (attempt.status === 403) assert.equal(attempt.body.error.message, 'personal_financial_reset_in_progress');
  assert.equal((await transaction(owner.uid).get()).exists, attempt.status === 200);
  await denied(owner.call, name, data, 'personal_financial_reset_in_progress');
  assert.equal((await other.call(name, data)).status, 200);
  assert.equal((await transaction(other.uid).get()).data().createdByUserId, other.uid);
  assert.equal((await principal(owner.uid).get()).data().balance, 50);
  assert.equal((await principal(other.uid).get()).data().balance, 80);
});

test('purchase receipts enforce scope and replay without touching financial records', async () => {
  const {owner, member, outsider, wallet, memberIds} = await sharedWallet('receipt');
  const principal = db.doc(`users/${owner.uid}/wallets/principal`);
  await principal.set({balance: 50});
  const personal = {id: 'receipt-1', userId: owner.uid, walletId: 'principal', scopeId: `user:${owner.uid}`,
    purchaseDate: '2026-12-01T12:00:00Z', items: [{id: 'item-1'}], total: 25};
  const shared = {...personal, userId: member.uid, walletId: wallet.id, scopeId: `household:${memberIds.join('|')}`};
  const soloRef = db.doc(`users/${owner.uid}/purchases/${personal.id}`);
  const sharedRef = wallet.collection('purchases').doc(shared.id);
  const other = db.doc(`users/${owner.uid}/transactions/${personal.id}`);
  await other.set({id: personal.id, walletId: 'principal', value: 25});
  const save = 'savePurchaseReceipt';
  await denied(outsider.call, save, {purchase: {...shared, userId: outsider.uid}}, 'purchase_scope_denied');
  await denied(member.call, save, {purchase: personal}, 'purchase_input_invalid');
  assert.equal((await owner.call(save, {purchase: personal})).body.result.created, true);
  assert.equal((await owner.call(save, {purchase: personal})).body.result.created, false);
  await denied(owner.call, save, {purchase: {...personal, total: 26}}, 'purchase_replay_conflict');
  assert.equal((await member.call(save, {purchase: shared})).body.result.created, true);
  const marker = db.doc(`personalFinancialResets/${owner.uid}`);
  const [deletion] = await Promise.all([owner.call('requestPurchaseDeletion', {purchaseId: personal.id}), marker.set({status: 'running'})]);
  assert.equal(deletion.status, 403);
  assert.ok(['purchase_deletion_history_unverified', 'personal_financial_reset_in_progress'].includes(deletion.body.error.message));
  await denied(member.call, save, {purchase: {...shared, id: 'blocked'}}, 'personal_financial_reset_in_progress');
  await denied(owner.call, 'requestPurchaseDeletion', {purchaseId: personal.id}, 'personal_financial_reset_in_progress');
  await marker.update({status: 'completed'});
  await denied(owner.call, 'requestPurchaseDeletion', {purchaseId: personal.id}, 'purchase_deletion_history_unverified');
  await denied(outsider.call, 'requestPurchaseDeletion', {purchaseId: personal.id}, 'purchase_not_found_in_personal_scope');
  const racing = {...personal, id: 'racing-receipt'};
  const [write] = await Promise.all([owner.call(save, {purchase: racing}), marker.update({status: 'running'})]);
  assert.ok([200, 403].includes(write.status), JSON.stringify(write));
  if (write.status === 403) assert.equal(write.body.error.message, 'personal_financial_reset_in_progress');
  const racingRef = db.doc(`users/${owner.uid}/purchases/${racing.id}`);
  assert.equal((await racingRef.get()).exists, write.status === 200);
  if (write.status === 200) assert.deepEqual((await racingRef.get()).data(), racing);
  assert.deepEqual((await soloRef.get()).data(), personal);
  assert.deepEqual((await sharedRef.get()).data(), shared);
  assert.equal((await wallet.collection('purchases').doc('blocked').get()).exists, false);
  assert.equal((await other.get()).data().value, 25);
  assert.equal((await principal.get()).data().balance, 50);
});

for (const shared of [false, true]) {
  test(`purchase item provenance ${shared ? 'shared' : 'solo'} enforces proof, replay and reset`, async () => {
    const {owner, member, outsider, wallet, memberIds} = await sharedWallet('receipt-edit');
    const principal = db.doc(`users/${owner.uid}/wallets/principal`);
    await principal.set({balance: 50});
    const parent = shared ? wallet : db.doc(`users/${owner.uid}`);
    const receipt = parent.collection('purchases').doc('receipt-edit');
    const transaction = parent.collection('transactions').doc('tx-not-receipt-id');
    const card = db.doc(`creditCards/${owner.uid}-proof`);
    const charge = card.collection('charges').doc(transaction.id);
    const operation = db.doc(`financialOperations/${card.id}:${transaction.id}:card-purchase:v1`);
    const competing = db.doc(`financialOperations/${card.id}:${transaction.id}:balance-card-purchase:v1`);
    const binding = db.doc(`purchaseFinancialBindings/${fingerprint(receipt.path)}`);
    const item = {id: 'item-1', name: 'Antes', brand: '', quantity: 1, unitPrice: 25, totalPrice: 25};
    const txData = {id: transaction.id, walletId: shared ? wallet.id : principal.id, paymentSourceId: card.id, value: 25, items: [item]};
    const receiptData = {id: receipt.id, userId: owner.uid, walletId: txData.walletId,
      scopeId: shared ? `household:${memberIds.join('|')}` : `user:${owner.uid}`, total: 25, items: [item]};
    const operationData = {operationType: 'creditCardPurchase', transactionId: transaction.id, cardId: card.id,
      transactionPath: transaction.path, state: 'applied', amountCents: 2500};
    await Promise.all([receipt.set(receiptData), card.set({ownerMemberId: owner.uid, sharedWithHousehold: shared,
      householdWalletId: shared ? wallet.id : null, usedLimit: 25}), charge.set({transactionId: transaction.id, amount: 25}),
    operation.set(operationData)]);
    const actor = shared ? member : owner;
    const name = 'mutatePurchaseItems';
    const request = {purchaseId: receipt.id, sharedWalletId: shared ? wallet.id : null, mode: 'metadata',
      expectedTransactionId: transaction.id, edits: [{itemId: item.id, expected: item, changes: {name: 'Depois'}}]};
    await denied(actor.call, name, request, 'purchase_financial_link_absent');
    await binding.set({status: 'proven', receiptPath: receipt.path, purchasePath: charge.path, operationPath: operation.path,
      cardId: card.id, transactionId: transaction.id});
    await denied(actor.call, name, request, 'purchase_transaction_missing');
    await transaction.set(txData);
    const unauthorized = await outsider.call(name, request);
    assert.equal(unauthorized.status, 403);
    await competing.set({...operationData, operationType: 'balanceCardPurchase'});
    await denied(actor.call, name, request, 'purchase_financial_link_ambiguous');
    assert.deepEqual((await receipt.get()).data(), receiptData);
    assert.deepEqual((await transaction.get()).data(), txData);
    await competing.delete(); // synthetic evidence only
    const result = await actor.call(name, request);
    assert.equal(result.status, 200, JSON.stringify(result.body));
    assert.equal((await actor.call(name, request)).status, 200);
    await denied(actor.call, name, {...request, edits: [{...request.edits[0], changes: {name: 'Divergente'}}]}, 'purchase_item_replay_conflict');
    const before = (await receipt.get()).data().items[0];
    const consumption = {...request, mode: 'consumption', expectedTransactionId: null, edits: [{itemId: item.id, expected: before,
      changes: {consumptions: [{consumerId: actor.uid, percentage: 1}]}}]};
    const marker = db.doc(`personalFinancialResets/${owner.uid}`);
    const [race] = await Promise.all([actor.call(name, consumption), marker.set({status: 'running'})]);
    assert.ok([200, 403].includes(race.status), JSON.stringify(race));
    if (race.status === 403) assert.equal(race.body.error.message, 'personal_financial_reset_in_progress');
    assert.equal(Boolean((await receipt.get()).data().items[0].consumptions), race.status === 200);
    await denied(actor.call, name, consumption, 'personal_financial_reset_in_progress');
    await marker.update({status: 'completed'});
    assert.equal((await actor.call(name, consumption)).status, 200);
    assert.deepEqual((await transaction.get()).data(), {...txData, items: [{...item, name: 'Depois'}]});
    assert.deepEqual((await operation.get()).data(), operationData);
    assert.equal((await charge.get()).data().amount, 25);
    assert.equal((await card.get()).data().usedLimit, 25);
    assert.equal((await principal.get()).data().balance, 50);
  });
}

for (const version of ['solo-standalone-tasks-v1', 'solo-tasks-routines-v2', 'solo-tasks-routines-empty-lists-v3']) {
test(`personal reset pilot ${version} resumes across processes and freezes real Solo writes`, async () => {
  const [owner, other] = await Promise.all([actor(), actor()]);
  const commandId = 'interruptible-reset';
  const multi = version !== 'solo-standalone-tasks-v1';
  const includeLists = version === 'solo-tasks-routines-empty-lists-v3';
  const name = 'stepPersonalResetPilot';
  const input = {commandId, version};
  const task = i => db.doc(`household_tasks/${owner.uid}-pilot-${i}`);
  const fixture = i => ({id: task(i).id, scopeId: `user:${owner.uid}`, scope: 'personal', title: 'Synthetic task'});
  const unrelated = db.doc(`household_tasks/${other.uid}-preserved`);
  const shared = db.doc(`household_tasks/${owner.uid}-shared-preserved`);
  const routine = db.doc(`household_routines/${owner.uid}-pilot-routine`);
  const event = db.doc(`consumption_events/${owner.uid}-pilot-event`);
  const list = db.doc(`household_lists/${owner.uid}-pilot-list`);
  const listItem = db.doc(`household_list_items/${owner.uid}-pilot-list-item`);
  const routineData = {id: routine.id, scopeId: `user:${owner.uid}`, name: 'Routine',
    steps: [{title: 'Step', delayMinutes: 0, assigneeId: owner.uid}]};
  await Promise.all([0, 1, 2].map(i => task(i).set(fixture(i))).concat([
    unrelated.set({scopeId: `user:${other.uid}`}), shared.set({scopeId: `household:${owner.uid}|${other.uid}`} ),
  ]));
  const write = (ref, fields) => fetch(`http://127.0.0.1:8080/v1/projects/${project}/databases/(default)/documents/${ref.path}`, {
    method: 'PATCH', headers: {'Content-Type': 'application/json', Authorization: `Bearer ${owner.idToken}`},
    body: JSON.stringify({fields}),
  });
  const strings = data => Object.fromEntries(Object.entries(data).map(([key, value]) => [key, {stringValue: value}]));
  const writeTask = () => write(task(0), strings(fixture(0)));
  const writeRoutine = () => write(routine, {...strings({id: routine.id, scopeId: routineData.scopeId, name: routineData.name}),
    steps: {arrayValue: {values: [{mapValue: {fields: {...strings({title: 'Step', assigneeId: owner.uid}), delayMinutes: {integerValue: '0'}}}}]}}});
  const writeEvent = () => write(event, strings({scopeId: `user:${owner.uid}`}));
  const writeList = () => write(list, strings({id: list.id, scopeId: `user:${owner.uid}`, type: 'general', name: 'Empty list', status: 'active'}));
  assert.equal((await writeTask()).status, 200);
  if (multi) assert.equal((await writeRoutine()).status, 200);
  if (includeLists) assert.equal((await writeList()).status, 200);
  const step = async () => {
    const response = await owner.call(name, input);
    assert.equal(response.status, 200, JSON.stringify(response));
    return response.body.result;
  };
  const dieAfterStep = async () => {
    const child = `const admin = require('firebase-admin');
      admin.initializeApp({projectId:'demo-orbit-security'});
      require('./personal-reset-pilot').stepPersonalReset(admin.firestore(),process.argv[1],
        {commandId:process.argv[2], version:process.argv[3]}).then(() => process.exit(77), err => {
        console.error(err.message); process.exit(1);
      });`;
    await assert.rejects(promisify(execFile)(process.execPath, ['-e', child, owner.uid, commandId, version], {
      cwd: path.join(__dirname, '..'), env: {...process.env, FUNCTIONS_EMULATOR: 'true'}, timeout: 15000,
    }), error => error.code === 77);
  };
  const [started, raced] = await Promise.all([step(), writeTask()]);
  assert.equal(started.status, 'preflight');
  assert.ok([200, 403].includes(raced.status));
  assert.equal((await writeTask()).status, 403);
  if (multi) {
    assert.equal((await writeRoutine()).status, 403);
    assert.equal((await writeEvent()).status, 403);
  }
  if (includeLists) {
    assert.equal((await writeList()).status, 403);
    assert.equal((await write(listItem, strings({scopeId: `user:${owner.uid}`, listId: list.id}))).status, 403);
  }
  await denied(owner.call, name, {commandId: 'different', version}, 'personal_reset_other_command_active');
  await denied(owner.call, name, {...input, uid: other.uid}, 'personal_reset_command_invalid');
  const journal = db.doc(`personalFinancialResets/${owner.uid}/commands/${commandId}`);
  await dieAfterStep();
  assert.equal((await journal.get()).data().status, 'planned');
  assert.equal((await journal.get()).data().cursor, 0);
  for (const i of [0, 1, 2]) assert.equal((await task(i).get()).exists, true);
  await dieAfterStep();
  assert.equal((await journal.get()).data().cursor, 2);
  assert.equal((await writeTask()).status, 403);
  if (multi) assert.equal((await writeRoutine()).status, 403);
  const both = await Promise.all([step(), step()]);
  assert.ok(both.some(result => result.cursor === (includeLists ? 5 : multi ? 4 : 3)));
  assert.equal((await step()).status, 'completed');
  assert.equal((await journal.get()).data().cursor, includeLists ? 5 : multi ? 4 : 3);
  for (const i of [0, 1, 2]) assert.equal((await task(i).get()).exists, false);
  assert.equal((await unrelated.get()).exists, true);
  assert.equal((await shared.get()).exists, true);
  assert.equal((await writeTask()).status, 200);
  if (multi) {
    assert.equal((await routine.get()).exists, false);
    assert.equal((await writeRoutine()).status, 200);
    assert.equal((await writeEvent()).status, 200);
  }
  if (includeLists) {
    assert.equal((await list.get()).exists, false);
    assert.equal((await writeList()).status, 200);
  }
});
}

test('personal reset pilot v3 refuses an empty Solo list with a cross-scope reference', async () => {
  const [owner, outsider] = await Promise.all([actor(), actor()]);
  const list = db.doc(`household_lists/${owner.uid}-cross-scope`);
  const foreign = db.doc(`household_list_items/${outsider.uid}-foreign-reference`);
  await Promise.all([list.set({id: list.id, scopeId: `user:${owner.uid}`, type: 'general', name: 'List', status: 'active'}),
    foreign.set({scopeId: `user:${outsider.uid}`, listId: list.id})]);
  const input = {commandId: 'blocked-list', version: 'solo-tasks-routines-empty-lists-v3'};
  await owner.call('stepPersonalResetPilot', input);
  const result = (await owner.call('stepPersonalResetPilot', input)).body.result;
  assert.equal(result.status, 'rejected');
  assert.equal(result.reason, 'solo_dependency_found');
  assert.equal(result.cursor, 0);
  assert.equal((await list.get()).exists, true);
  assert.equal((await foreign.get()).exists, true);
});

test('personal reset pilot v3 stops before deletion if an Admin writer links a classified list', async () => {
  const [owner, outsider] = await Promise.all([actor(), actor()]);
  const list = db.doc(`household_lists/${owner.uid}-late-reference`);
  const foreign = db.doc(`household_list_items/${outsider.uid}-late-reference`);
  const shared = db.doc(`household_tasks/${owner.uid}-keep-shared`);
  const finance = db.doc(`users/${outsider.uid}/transactions/keep-finance`);
  const command = db.doc(`personalFinancialResets/${owner.uid}/commands/late-reference`);
  const input = {commandId: 'late-reference', version: 'solo-tasks-routines-empty-lists-v3'};
  const step = () => owner.call('stepPersonalResetPilot', input);
  const sharedData = {scopeId: `household:${owner.uid}|${outsider.uid}`};
  const financeData = {financialStatus: 'settled', amountCents: 4200};
  await Promise.all([list.create({id: list.id, scopeId: `user:${owner.uid}`, type: 'general', name: 'List', status: 'active'}),
    shared.create(sharedData), finance.create(financeData)]);
  assert.equal((await step()).body.result?.status, 'preflight');
  assert.equal((await step()).body.result?.status, 'planned');
  // Rules cannot enforce invariants on an Admin SDK writer. The executor must
  // revalidate the persisted dependency before deleting the referenced list.
  await foreign.create({scopeId: `user:${outsider.uid}`, listId: list.id});
  const blocked = await step();
  assert.equal(blocked.body.error?.message, 'personal_reset_dependency_changed');
  assert.equal((await command.get()).data().cursor, 0);
  assert.equal((await list.get()).exists, true);
  assert.equal((await foreign.get()).data().listId, list.id);
  assert.deepEqual((await shared.get()).data(), sharedData);
  assert.deepEqual((await finance.get()).data(), financeData);
});

test('personal reset pilot v3 preserves a list linked by Admin between committed batches', async () => {
  const [owner, other] = await Promise.all([actor(), actor()]);
  const scopeId = `user:${owner.uid}`;
  const tasks = ['a', 'b'].map(id => db.doc(`household_tasks/${owner.uid}-${id}`));
  const list = db.doc(`household_lists/${owner.uid}-remaining`);
  const link = db.doc(`household_list_items/${other.uid}-new-link`);
  const commandId = 'reference-between-batches';
  const marker = db.doc(`personalFinancialResets/${owner.uid}`);
  const journal = marker.collection('commands').doc(commandId);
  const step = () => owner.call('stepPersonalResetPilot', {commandId, version: 'solo-tasks-routines-empty-lists-v3'});
  await Promise.all([...tasks.map(ref => ref.create({id: ref.id, scope: 'personal', scopeId, title: 'Independent'})),
    list.create({id: list.id, scopeId, type: 'general', name: 'Remaining', status: 'active'})]);
  assert.equal((await step()).body.result?.status, 'preflight');
  assert.equal((await step()).body.result?.status, 'planned');
  assert.equal((await step()).body.result?.cursor, 2);
  assert.equal((await list.get()).exists, true);
  await link.create({scopeId: `user:${other.uid}`, listId: list.id});
  assert.equal((await step()).body.error?.message, 'personal_reset_dependency_changed');
  assert.equal((await journal.get()).data().cursor, 2);
  assert.equal((await marker.get()).data().status, 'running');
  assert.equal((await list.get()).exists, true);
  assert.equal((await link.get()).data().listId, list.id);
});

test('personal reset pilot v3 serializes deletion with a concurrent Admin reference transaction', async () => {
  const [owner, other] = await Promise.all([actor(), actor()]);
  const scopeId = `user:${owner.uid}`;
  const list = db.doc(`household_lists/${owner.uid}-race-list`);
  const link = db.doc(`household_list_items/${other.uid}-race-link`);
  const marker = db.doc(`personalFinancialResets/${owner.uid}`);
  const commandId = 'concurrent-reference';
  const journal = marker.collection('commands').doc(commandId);
  const step = () => owner.call('stepPersonalResetPilot', {commandId, version: 'solo-tasks-routines-empty-lists-v3'});
  const original = {id: list.id, scopeId, type: 'general', name: 'Race', status: 'active'};
  const reference = {scopeId: `user:${other.uid}`, listId: list.id};
  await list.create(original);
  assert.equal((await step()).body.result?.status, 'preflight');
  assert.equal((await step()).body.result?.status, 'planned');

  // A privileged writer must read the target in the same transaction as
  // link creation. Unlike a client write, Admin writes bypass Firestore rules.
  const writeReference = () => db.runTransaction(async tx => {
    const target = await tx.get(list);
    if (!target.exists) return false;
    tx.create(link, reference);
    return true;
  });
  const [reset, linked] = await Promise.all([step(), writeReference()]);
  const [savedList, savedLink, savedJournal] = await db.getAll(list, link, journal);
  if (linked) {
    assert.equal(reset.body.error?.message, 'personal_reset_dependency_changed');
    assert.deepEqual(savedList.data(), original);
    assert.deepEqual(savedLink.data(), reference);
    assert.equal(savedJournal.data().cursor, 0);
    assert.equal((await marker.get()).data().status, 'running');
  } else {
    assert.equal(reset.status, 200, JSON.stringify(reset));
    assert.equal(savedList.exists, false);
    assert.equal(savedLink.exists, false);
    assert.equal(savedJournal.data().cursor, 1);
    assert.equal((await step()).body.result?.status, 'completed');
  }
});

test('personal reset pilot v3 retains atomicity with injected preparation, pre-commit and response failures', async () => {
  const [owner, other] = await Promise.all([actor(), actor()]);
  const tasks = [0, 1, 2].map(i => db.doc(`household_tasks/${owner.uid}-fault-${i}`));
  const shared = db.doc(`household_tasks/${owner.uid}-shared-fault`);
  const thirdPartyFinance = db.doc(`users/${other.uid}/transactions/keep`);
  const journal = db.doc(`personalFinancialResets/${owner.uid}/commands/faults`);
  const marker = db.doc(`personalFinancialResets/${owner.uid}`);
  await Promise.all([...tasks.map(ref => ref.set({id: ref.id, scope: 'personal', scopeId: `user:${owner.uid}`, title: 'Task'})),
    shared.set({scopeId: `household:${owner.uid}|${other.uid}`}), thirdPartyFinance.set({financialStatus: 'settled', value: 42})]);
  const input = {commandId: 'faults', version: 'solo-tasks-routines-empty-lists-v3'};
  const step = async () => {
    const result = await owner.call('stepPersonalResetPilot', input);
    assert.equal(result.status, 200, JSON.stringify(result));
    return result.body.result;
  };
  assert.equal((await step()).status, 'preflight');
  assert.equal((await step()).status, 'planned');

  // The child uses the real Firestore transaction. Only the point where a
  // fault is raised is controlled by the test; there is no callable flag.
  const child = `const admin = require('firebase-admin');
    admin.initializeApp({projectId:'demo-orbit-security'});
    const db = admin.firestore();
    const [uid, stage] = process.argv.slice(1);
    const run = db.runTransaction.bind(db);
    db.runTransaction = async callback => {
      const result = await run(async tx => {
        const decorated = new Proxy(tx, {get(target, key) {
          const method = target[key];
          if (typeof method !== 'function') return method;
          return (...args) => {
            const value = method.apply(target, args);
            if (stage === 'prepare' && key === 'delete') throw new Error('injected_prepare');
            return value;
          };
        }});
        const value = await callback(decorated);
        if (stage === 'before') throw new Error('injected_before');
        return value;
      }, {maxAttempts: 1});
      if (stage === 'after') throw new Error('injected_after');
      return result;
    };
    require('./personal-reset-pilot').stepPersonalReset(db, uid,
      {commandId:'faults',version:'solo-tasks-routines-empty-lists-v3'}).then(() => process.exit(1), async err => {
      if (err.message === 'injected_' + stage) {
        // The SDK dispatches rollback asynchronously. Drain pending RPCs before
        // exiting so preparation-failure fixtures do not strand emulator locks.
        await db.terminate();
        process.exit(77);
      }
      console.error(err); process.exit(1);
    });`;
  const inject = stage => assert.rejects(promisify(execFile)(process.execPath, ['-e', child, owner.uid, stage], {
    cwd: path.join(__dirname, '..'), env: {...process.env, FUNCTIONS_EMULATOR: 'true'}, timeout: 15000,
  }), error => {
    assert.equal(error.code, 77, `${stage}: ${error.stderr || error.message}`);
    return true;
  });
  for (const stage of ['prepare', 'before']) {
    await inject(stage);
    assert.equal((await journal.get()).data().cursor, 0);
    assert.equal((await marker.get()).data().status, 'running');
    for (const task of tasks) assert.equal((await task.get()).exists, true);
  }
  await inject('after');
  assert.equal((await journal.get()).data().cursor, 2);
  assert.equal((await marker.get()).data().status, 'running');
  assert.deepEqual(await Promise.all(tasks.map(async task => (await task.get()).exists)), [false, false, true]);
  const results = await Promise.all([step(), step()]);
  assert.ok(results.some(result => result.status === 'completed'));
  assert.equal((await step()).cursor, 3);
  assert.equal((await marker.get()).data().status, 'completed');
  for (const task of tasks) assert.equal((await task.get()).exists, false);
  assert.equal((await shared.get()).exists, true);
  assert.deepEqual((await thirdPartyFinance.get()).data(), {financialStatus: 'settled', value: 42});
});

test('personal reset pilot marker serializes with real wallet deposit and refuses financial scope', async () => {
  const owner = await actor();
  const wallet = db.doc(`users/${owner.uid}/wallets/principal`);
  const ledger = db.doc(`users/${owner.uid}/transactions/deposit_race`);
  const task = db.doc(`household_tasks/${owner.uid}-deposit-task`);
  await Promise.all([wallet.set({balance: 20}), task.set({id: task.id, scopeId: `user:${owner.uid}`, scope: 'personal', title: 'Task'})]);
  const reset = {commandId: 'deposit-race', version: 'solo-tasks-routines-empty-lists-v3'};
  const deposit = {walletId: 'principal', operationId: 'race', amount: 5};
  const [started, written] = await Promise.all([owner.call('stepPersonalResetPilot', reset), owner.call('depositIntoWallet', deposit)]);
  assert.equal(started.body.result.status, 'preflight');
  assert.ok([200, 403].includes(written.status), JSON.stringify(written));
  if (written.status === 403) assert.equal(written.body.error.message, 'personal_financial_reset_in_progress');
  assert.equal((await ledger.get()).exists, written.status === 200);
  assert.equal((await wallet.get()).data().balance, written.status === 200 ? 25 : 20);
  await denied(owner.call, 'depositIntoWallet', {...deposit, operationId: 'new'}, 'personal_financial_reset_in_progress');
  const rejected = (await owner.call('stepPersonalResetPilot', reset)).body.result;
  assert.equal(rejected.status, 'rejected');
  assert.equal(rejected.cursor, 0);
  assert.equal((await task.get()).exists, true);
  assert.equal((await wallet.get()).data().balance, written.status === 200 ? 25 : 20);
});

test('personal reset pilot v2 refuses a late financial footprint before the next batch', async () => {
  const owner = await actor();
  const tasks = [0, 1, 2].map(i => db.doc(`household_tasks/${owner.uid}-late-${i}`));
  await Promise.all(tasks.map(ref => ref.set({id: ref.id, scope: 'personal', scopeId: `user:${owner.uid}`, title: 'Synthetic task'})));
  const input = {commandId: 'late', version: 'solo-tasks-routines-v2'};
  const step = async () => (await owner.call('stepPersonalResetPilot', input)).body.result;
  assert.equal((await step()).status, 'preflight');
  assert.equal((await step()).status, 'planned');
  assert.equal((await step()).cursor, 2);
  const financial = db.doc(`financialOperations/${owner.uid}-late`);
  await financial.set({actorUserId: owner.uid, state: 'applied', amountCents: 500, transactionPath: 'unresolved'});
  await denied(owner.call, 'stepPersonalResetPilot', input, 'personal_reset_scope_expanded');
  assert.equal((await tasks[2].get()).exists, true);
  assert.equal((await financial.get()).data().amountCents, 500);
  assert.equal((await db.doc(`personalFinancialResets/${owner.uid}/commands/late`).get()).data().cursor, 2);
  assert.equal((await db.doc(`personalFinancialResets/${owner.uid}`).get()).data().status, 'running');
});

test('personal reset pilot v2 refuses unproven receipts, installments and recurring documents before a batch', async () => {
  for (const [relativePath, data] of [
    ['purchases/legacy', {total: 24}],
    ['transactions/installment', {isInstallment: true, installmentNumber: 1, financialStatus: 'invoice'}],
    ['transactions/recurring', {isRecurring: true, recurringId: 'unresolved', financialStatus: 'pending'}],
  ]) {
    const owner = await actor();
    const source = db.doc(`users/${owner.uid}/${relativePath}`);
    const task = db.doc(`household_tasks/${owner.uid}-protected`);
    await Promise.all([source.set(data), task.set({id: task.id, scope: 'personal', scopeId: `user:${owner.uid}`})]);
    const input = {commandId: 'unsupported', version: 'solo-tasks-routines-v2'};
    const step = async () => (await owner.call('stepPersonalResetPilot', input)).body.result;
    assert.equal((await step()).status, 'preflight');
    const result = await step();
    assert.equal(result.status, 'rejected');
    assert.equal(result.cursor, 0);
    assert.deepEqual((await source.get()).data(), data);
    assert.equal((await task.get()).exists, true);
  }
});

test('personal reset pilot rejects ambiguous and financial footprints before deletion', async () => {
  for (const financial of [true, false]) {
    const owner = await actor();
    const task = db.doc(`household_tasks/${owner.uid}-untouched`);
    const original = {id: task.id, scopeId: `user:${owner.uid}`, scope: 'personal',
      ...(financial ? {} : {listId: 'unverified-dependency'})};
    await task.set(original);
    const transaction = db.doc(`users/${owner.uid}/transactions/unproven`);
    if (financial) await transaction.set({value: 11, paymentSourceId: 'unresolved'});
    const input = {commandId: 'blocked-reset', version: 'solo-standalone-tasks-v1'};
    assert.equal((await owner.call('stepPersonalResetPilot', input)).body.result.status, 'preflight');
    const rejected = (await owner.call('stepPersonalResetPilot', input)).body.result;
    assert.equal(rejected.status, 'rejected');
    assert.equal(rejected.cursor, 0);
    assert.equal(rejected.reason, financial ? 'unsupported_or_inconclusive_scope' : 'task_independence_unverified');
    assert.deepEqual((await task.get()).data(), original);
    if (financial) assert.equal((await transaction.get()).data().value, 11);
  }
});

test('moveSavingsGoalMoney enforces goal membership and wallet ownership and records one movement', async () => {
  const owner = await actor();
  const member = await actor();
  const outsider = await actor();
  const wallet = db.doc(`wallets/${owner.uid}-goal`);
  const scopeWallet = db.doc(`wallets/${owner.uid}-goal-scope`);
  const goal = db.doc(`savingsGoals/${owner.uid}-goal`);
  const initial = {memberIds: [owner.uid, member.uid], createdByUserId: owner.uid,
    walletId: scopeWallet.id, status: 'active', savedAmount: 10, targetAmount: 100};
  await Promise.all([goal.set(initial), wallet.set({ownerId: owner.uid, type: 'individual', balance: 50}),
    scopeWallet.set({ownerId: owner.uid, type: 'shared', memberIds: [owner.uid, member.uid]})]);
  const data = {walletId: wallet.id, goalId: goal.id, operationId: 'test-movement',
    movementType: 'contribution', amount: 12.25};
  const name = 'moveSavingsGoalMoney';
  await denied(outsider.call, name, data, 'goal_access_denied');
  await denied(member.call, name, data, 'goal_wallet_access_denied');
  await denied(member.call, name, {...data, movementType: 'withdrawal'}, 'goal_access_denied');
  await denied(owner.call, name, {...data, goalId: `${owner.uid}-missing`}, 'goal_not_found');
  await denied(owner.call, name, {...data, amount: 51}, 'goal_wallet_insufficient_balance');
  await denied(owner.call, name, {...data, amount: 0.001}, 'goal_movement_amount_must_have_at_most_two_decimal_places');
  for (const amount of [0, -1]) {
    await denied(owner.call, name, {...data, amount}, 'goal_movement_input_invalid');
  }
  const marker = db.doc(`personalFinancialResets/${member.uid}`);
  await marker.set({status: 'running'});
  await denied(owner.call, name, data, 'personal_financial_reset_in_progress');
  await marker.update({status: 'completed'});
  assert.deepEqual((await goal.get()).data(), initial);
  assert.equal((await wallet.get()).data().balance, 50);
  assert.equal((await goal.collection('movements').get()).size, 0);
  const results = await Promise.all([owner.call(name, data), owner.call(name, data)]);
  assert.deepEqual(results.map(result => result.status), [200, 200]);
  assert.deepEqual(results.map(result => result.body.result.idempotent).sort(), [false, true]);
  await denied(owner.call, name, {...data, amount: 13}, 'goal_movement_operation_conflict');
  assert.equal((await wallet.get()).data().balance, 37.75);
  assert.equal((await goal.get()).data().savedAmount, 22.25);
  const movements = await goal.collection('movements').get();
  assert.equal(movements.size, 1);
  assert.equal(movements.docs[0].data().createdByUserId, owner.uid);
  const ownerPrincipal = db.doc(`users/${owner.uid}/wallets/principal`);
  const memberPrincipal = db.doc(`users/${member.uid}/wallets/principal`);
  await Promise.all([ownerPrincipal.set({balance: 20}), memberPrincipal.set({balance: 20})]);
  const principal = {...data, walletId: 'principal', operationId: 'principal-movement', amount: 5};
  assert.equal((await owner.call(name, principal)).status, 200);
  await denied(member.call, name, principal, 'goal_movement_operation_conflict');
  assert.equal((await ownerPrincipal.get()).data().balance, 15);
  assert.equal((await memberPrincipal.get()).data().balance, 20);
  assert.equal((await goal.get()).data().savedAmount, 27.25);
  assert.equal((await goal.collection('movements').get()).size, 2);
});

test('initializeCreditCardInvoice checks the owner and preserves paid invoices', async () => {
  const owner = await actor();
  const outsider = await actor();
  const card = db.doc(`creditCards/${owner.uid}-init`);
  await card.set({ownerMemberId: owner.uid, modality: 'credit', isActive: true,
    usedLimit: 20, closingDay: 20, dueDay: 5});
  const data = {cardId: card.id, amount: 15.25, referenceDate: '2026-10-21T12:00:00Z'};
  const name = 'initializeCreditCardInvoice';
  await denied(outsider.call, name, data, 'invoice_initialization_access_denied');
  await denied(owner.call, name, {...data, cardId: `${card.id}-missing`}, 'credit_card_not_found');
  await denied(owner.call, name, {...data, amount: -1}, 'invoice_initialization_input_invalid');
  assert.equal((await card.get()).data().usedLimit, 20);
  assert.equal((await card.collection('invoices').get()).size, 0);
  const results = await Promise.all([owner.call(name, data), owner.call(name, data)]);
  assert.deepEqual(results.map(result => result.status), [200, 200]);
  const invoice = card.collection('invoices').doc('2026-11');
  assert.equal((await invoice.get()).data().obligationAmountCents, 1525);
  assert.equal((await card.get()).data().usedLimit, 35.25);
  assert.equal((await card.collection('invoices').get()).size, 1);
  await invoice.update({status: 'paid'});
  const before = (await invoice.get()).data();
  await denied(owner.call, name, {...data, amount: 16}, 'invoice_already_paid');
  assert.deepEqual((await invoice.get()).data(), before);
  assert.equal((await card.get()).data().usedLimit, 35.25);
});

test('transfer proves global ownership and preserves private principal, balance and replay', async () => {
  const {uid, call: invoke} = await actor();
  const call = data => invoke('transferBetweenWallets', data);
  const personal = db.doc(`users/${uid}/wallets/principal`);
  const owned = db.doc(`wallets/${uid}-owned`);
  const unknown = db.doc(`wallets/${uid}-unknown`);
  const foreign = db.doc(`wallets/${uid}-foreign`);
  const operations = db.collection(`users/${uid}/accountTransfers`);
  await Promise.all([
    personal.set({balance: 100}),
    owned.set({ownerId: uid, type: 'individual', balance: 50}),
    unknown.set({balance: 50}),
    foreign.set({ownerId: 'another-member', type: 'individual', balance: 50}),
  ]);
  for (const [fromId, toId] of [[unknown.id, 'principal'], ['principal', unknown.id],
    [foreign.id, 'principal'], ['principal', foreign.id]]) {
    const denied = await call({fromId, toId, amount: 10, operationId: crypto.randomUUID()});
    assert.equal(denied.status, 403);
    assert.equal(denied.body.error.message, 'wallet_transfer_access_denied');
  }
  const balances = async () => (await Promise.all([personal, owned, unknown, foreign]
    .map(ref => ref.get()))).map(snapshot => snapshot.data().balance);
  assert.deepEqual(await balances(), [100, 50, 50, 50]);
  assert.equal((await operations.get()).size, 0);
  const payload = {fromId: 'principal', toId: owned.id, amount: 12.34, operationId: 'same-command'};
  const marker = db.doc(`personalFinancialResets/${uid}`);
  await marker.set({status: 'running'});
  assert.equal((await call(payload)).body.error?.message, 'personal_financial_reset_in_progress');
  assert.deepEqual(await balances(), [100, 50, 50, 50]);
  assert.equal((await operations.get()).size, 0);
  await marker.update({status: 'completed'});
  const results = await Promise.all([call(payload), call(payload)]);
  assert.deepEqual(results.map(result => result.status), [200, 200]);
  assert.deepEqual(results.map(result => result.body.result.idempotent).sort(), [false, true]);
  assert.equal((await call({...payload, amount: 11})).body.error.message, 'wallet_transfer_operation_conflict');
  assert.deepEqual((await balances()).map(amount => Math.round(amount * 100)), [8766, 6234, 5000, 5000]);
  assert.equal((await operations.get()).size, 1);
});

test('retired correction rejects an authenticated legacy request without writing', async () => {
  const {uid, call} = await actor();
  const wallet = db.doc(`users/${uid}/wallets/principal`);
  const transaction = db.doc(`users/${uid}/transactions/retired-correction`);
  const state = {walletId: 'principal', financialStatus: 'settled', type: 'expense', value: 10};
  await Promise.all([wallet.set({balance: 90}), transaction.set(state)]);
  const operations = db.collection('financialOperations').where('transactionId', '==', transaction.id);
  const before = (await operations.get()).docs.map(doc => ({id: doc.id, data: doc.data()}));
  const response = await call('correctSettledTransaction', {
    action: 'amend', transactionId: transaction.id, transactionWalletId: 'principal',
  });
  assert.equal(response.status, 403);
  assert.equal(response.body.error.message, 'financial_legacy_correction_retired_use_amendment');
  assert.deepEqual((await wallet.get()).data(), {balance: 90});
  assert.deepEqual((await transaction.get()).data(), state);
  assert.deepEqual((await operations.get()).docs.map(doc => ({id: doc.id, data: doc.data()})), before);
});
