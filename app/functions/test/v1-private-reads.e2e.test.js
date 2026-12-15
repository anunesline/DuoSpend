'use strict';
const assert = require('node:assert/strict');
const {test} = require('node:test');
const {randomUUID} = require('node:crypto');
assert.equal(process.env.GCLOUD_PROJECT, 'demo-orbit-security');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
const admin = require('firebase-admin');
admin.initializeApp({projectId: 'demo-orbit-security'});
const db = admin.firestore();

if (process.env.ORBIT_A02_VALIDATE === '1') {
  test('A02 diagnostic checks the candidate rules with the same local Functions instance', async () => {
    const fs = require('node:fs');
    const path = require('node:path');
    const crypto = require('node:crypto');
    const {initializeTestEnvironment, assertFails} =
      await import('../../firestore-security-tests/node_modules/@firebase/rules-unit-testing/dist/index.cjs.js');
    const rulesPath = path.resolve(__dirname, '../../firestore.rules.proposed');
    const rules = fs.readFileSync(rulesPath, 'utf8');
    const environment = await initializeTestEnvironment({
      projectId: 'demo-orbit-security', firestore: {host: '127.0.0.1', port: 8080, rules},
    });
    try {
      const user = await actor();
      assert.equal((await call(user, 'bootstrapUserAccount', {})).ready, true);
      assert.equal((await db.doc(`users/${user.uid}/wallets/principal`).get()).exists, true);
      const client = environment.authenticatedContext(user.uid).firestore();
      assert.equal((await client.doc(`users/${user.uid}`).get()).exists, true);
      const principal = `users/${user.uid}/wallets/principal`;
      assert.equal((await client.doc(principal).get()).data().ownerId, user.uid);
      const products = `users/${user.uid}/products`;
      assert.equal((await client.collection(products).get()).size, 0);
      const outsider = await actor();
      const outsiderClient = environment.authenticatedContext(outsider.uid).firestore();
      await assertFails(outsiderClient.doc(principal).get());
      await assertFails(outsiderClient.collection(products).get());
      console.log('A02 candidate SHA256', crypto.createHash('sha256').update(rules).digest('hex'));
      console.log('A02 candidate: bootstrap principal readable by owner only');
    } finally {
      await environment.cleanup();
    }
  });
}

async function actor() {
  const email = `${randomUUID()}@example.test`, password = 'OrbitDemo2026!';
  const {uid} = await admin.auth().createUser({email, password, emailVerified: true});
  const response = await fetch('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo', {
    method: 'POST', headers: {'content-type': 'application/json'},
    body: JSON.stringify({email, password, returnSecureToken: true}),
  });
  assert.equal(response.status, 200);
  return {uid, email, token: (await response.json()).idToken};
}
async function call(actor, name, data) {
  const res = await fetch(`http://127.0.0.1:5001/demo-orbit-security/us-central1/${name}`, {
    method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${actor.token}`},
    body: JSON.stringify({data}),
  });
  const body = await res.json();
  if (!res.ok) {
    assert.ok(body.error);
    return {denied: true};
  }
  return body.result;
}
test('goal listing isolates Solo principal, scopes and stale membership on every page', async () => {
  const [owner, member, outsider] = await Promise.all([actor(), actor(), actor()]);
  const wallet = db.collection('wallets').doc();
  const another = db.collection('wallets').doc();
  const solo = db.collection('wallets').doc();
  const goals = db.collection('savingsGoals');
  const prefix = randomUUID();
  const goal = (suffix, walletId, creator, members) => {
    const ref = goals.doc(`${prefix}-${suffix}`);
    return [ref, {id: ref.id, walletId, createdByUserId: creator,
      memberIds: members, name: suffix, targetAmount: 12, savedAmount: 3,
      status: 'active', internal: 'must not leave the server'}];
  };
  const batch = db.batch();
  batch.create(wallet, {type: 'shared', ownerId: owner.uid, memberIds: [owner.uid, member.uid]});
  batch.create(another, {type: 'shared', ownerId: owner.uid, memberIds: [owner.uid, member.uid]});
  batch.create(solo, {type: 'individual', ownerId: owner.uid, memberIds: [owner.uid]});
  for (const user of [owner, outsider]) {
    batch.create(db.doc(`users/${user.uid}/wallets/principal`), {type: 'individual', ownerId: user.uid});
  }
  const entries = [
    goal('principal-owner', 'principal', owner.uid, [owner.uid]),
    goal('principal-foreign', 'principal', outsider.uid, [owner.uid, outsider.uid]),
    goal('individual', solo.id, owner.uid, [owner.uid, outsider.uid]),
    goal('another', another.id, owner.uid, [owner.uid, member.uid]),
    goal('not-a-goal-member', wallet.id, owner.uid, [owner.uid]),
    ...Array.from({length: 51}, (_, i) => goal(`shared-${String(i).padStart(2, '0')}`,
      wallet.id, owner.uid, [owner.uid, member.uid, outsider.uid])),
  ];
  for (const [ref, data] of entries) batch.create(ref, data);
  await batch.commit();
  const list = (who, walletId, after) => call(who, 'listV1SavingsGoals', {walletId, after});
  const names = page => page.goals.map(data => data.name);
  assert.deepEqual(names(await list(owner, 'principal')), ['principal-owner']);
  assert.deepEqual(names(await list(outsider, 'principal')), ['principal-foreign']);
  const legacy = db.doc(`users/${outsider.uid}/wallets/principal`);
  await legacy.set({name: 'Carteira legada'});
  assert.deepEqual(names(await list(outsider, 'principal')), ['principal-foreign']);
  await legacy.set({type: 'individual', ownerId: owner.uid});
  assert.deepEqual(await list(outsider, 'principal'), {denied: true});
  assert.deepEqual(names(await list(owner, solo.id)), ['individual']);
  assert.deepEqual(await list(outsider, solo.id), {denied: true});
  assert.deepEqual(await list(member, 'principal'), {denied: true});
  assert.deepEqual(await list(outsider, wallet.id), {denied: true});
  assert.deepEqual(await list(owner, 'absent-wallet'), {denied: true});
  assert.deepEqual(await list(owner, '../wallet'), {denied: true});
  const page = await list(member, wallet.id);
  assert.equal(page.goals.length, 50);
  assert.ok(page.goals.every(data => data.walletId === wallet.id && data.name.startsWith('shared-') &&
    data.internal === undefined && !data.memberIds.includes(outsider.uid)));
  const last = await list(member, wallet.id, page.nextCursor);
  assert.deepEqual(names(last), ['shared-50']);
  assert.equal(last.nextCursor, null);
  await wallet.update({memberIds: [owner.uid]});
  assert.deepEqual(await list(member, wallet.id, page.nextCursor), {denied: true});
  assert.deepEqual(names(await list(member, another.id)), ['another']);
  assert.ok((await wallet.get()).exists);
  assert.ok((await entries.at(-1)[0].get()).data().memberIds.includes(member.uid));
});

test('card, invoice and profile callables isolate current owners, scopes and revoked grants', async () => {
  const [owner, member, outsider] = await Promise.all([actor(), actor(), actor()]);
  const wallet = db.collection('wallets').doc(), other = db.collection('wallets').doc();
  const card = db.collection('creditCards').doc(), foreign = db.collection('creditCards').doc();
  const access = db.doc(`creditCardAccess/${member.uid}/cards/${card.id}`);
  const scope = db.collection('households').doc();
  const grant = {authorizedUid: member.uid, cardId: card.id, ownerMemberId: owner.uid,
    householdWalletId: wallet.id, status: 'active', accessKind: 'household'};
  const members = [owner.uid, member.uid];
  const invoice = card.collection('invoices').doc('invoice');
  await Promise.all([
    wallet.create({type: 'shared', ownerId: owner.uid, memberIds: members}),
    other.create({type: 'shared', ownerId: outsider.uid, memberIds: [outsider.uid, member.uid]}),
    scope.create({status: 'active', walletId: wallet.id, memberIds: members}),
    card.create({ownerMemberId: owner.uid, name: 'Autorizado', sharedWithHousehold: true,
      householdWalletId: wallet.id, secret: 'no', balanceAmount: 480, usedLimit: 123}),
    foreign.create({ownerMemberId: outsider.uid, name: 'Privado', balanceAmount: 777}),
    access.create(grant),
    invoice.create({cardId: card.id, ownerMemberId: owner.uid, total: 12,
      dueDate: '2026-12-20T00:00:00.000Z', status: 'open', payments: ['private']}),
    invoice.collection('payments').doc('private').create({amount: 12}),
    card.collection('invoices').doc('mismatched').create({cardId: foreign.id, total: 777}),
    db.doc(`users/${owner.uid}`).create({name: 'Titular', photoUrl: 'https://example.test/a', email: 'private', phone: 'private', balance: 777}),
  ]);
  assert.deepEqual((await call(owner, 'listV1Cards', {})).cards.map(x => x.id), [card.id]);
  assert.deepEqual((await call(member, 'listV1Cards', {})).cards, []);
  const eligible = (await call(member, 'listV1Cards', {walletId: wallet.id})).cards;
  assert.deepEqual(eligible.map(x => x.id), [card.id]);
  assert.equal(eligible[0].secret, undefined);
  assert.equal(eligible[0].balanceAmount, undefined);
  assert.equal(eligible[0].usedLimit, undefined);
  assert.deepEqual(await call(outsider, 'getV1Card', {cardId: card.id, walletId: wallet.id}), {card: null});
  assert.deepEqual(await call(member, 'getV1Card', {cardId: card.id, walletId: other.id}), {card: null});
  assert.deepEqual(await call(outsider, 'listV1Cards', {walletId: wallet.id}), {denied: true});
  assert.deepEqual(await call(owner, 'listV1CardInvoices', {cardId: card.id}), {
    invoices: [{id: 'invoice', cardId: card.id, ownerMemberId: owner.uid,
      total: 12, dueDate: '2026-12-20T00:00:00.000Z', status: 'open'}],
  });
  const summary = {summaries: [{total: 12, dueDate: '2026-12-20T00:00:00.000Z', status: 'open'}]};
  assert.deepEqual(await call(member, 'listV1SharedCardInvoiceSummaries', {cardId: card.id}), summary);
  assert.deepEqual(await call(owner, 'listV1SharedCardInvoiceSummaries', {cardId: card.id}), {denied: true});
  assert.deepEqual(await call(outsider, 'listV1SharedCardInvoiceSummaries', {cardId: card.id}), {denied: true});
  assert.deepEqual(await call(member, 'listV1SharedCardInvoiceSummaries', {cardId: foreign.id}), {denied: true});
  const unauthenticated = await fetch(
    'http://127.0.0.1:5001/demo-orbit-security/us-central1/listV1SharedCardInvoiceSummaries', {
      method: 'POST', headers: {'content-type': 'application/json'},
      body: JSON.stringify({data: {cardId: card.id}}),
    });
  assert.notEqual(unauthenticated.status, 200);
  assert.deepEqual(await call(member, 'listV1CardInvoices', {cardId: card.id}), {denied: true});
  assert.deepEqual(await call(owner, 'listV1CardInvoices', {cardId: foreign.id}), {denied: true});
  const request = {walletId: wallet.id, memberIds: [owner.uid]};
  const expected = {profiles: [{userId: owner.uid, displayName: 'Titular', photoUrl: 'https://example.test/a'}]};
  assert.deepEqual(await call(member, 'getV1SharedProfiles', request), {denied: true});
  assert.deepEqual(await call(outsider, 'getV1SharedProfiles', {
    walletId: other.id, memberIds: [member.uid],
  }), {denied: true});
  const invite = await db.collection('partnerInvites').add({
    status: 'pending', inviterUserId: owner.uid, invitedUserId: '',
    walletId: wallet.id, invitedEmail: member.email,
  });
  assert.equal((await call(member, 'acceptPartnerInvite', {inviteId: invite.id})).status, 'accepted');
  assert.deepEqual(await call(member, 'getV1SharedProfiles', request), expected);
  assert.deepEqual(await call(member, 'getV1SharedProfiles', {householdId: scope.id, memberIds: [owner.uid]}), expected);
  assert.deepEqual(await call(outsider, 'getV1SharedProfiles', request), {denied: true});
  assert.deepEqual(await call(member, 'getV1SharedProfiles', {...request, memberIds: [outsider.uid]}), {denied: true});
  await access.update({status: 'revoked'});
  assert.deepEqual(await call(member, 'listV1SharedCardInvoiceSummaries', {cardId: card.id}), {denied: true});
  assert.deepEqual(await call(member, 'getV1Card', {cardId: card.id, walletId: wallet.id}), {card: null});
  assert.deepEqual((await call(member, 'listV1Cards', {walletId: wallet.id})).cards, []);
  await access.update({status: 'active'});
  await wallet.update({memberIds: [owner.uid]});
  assert.deepEqual(await call(member, 'listV1SharedCardInvoiceSummaries', {cardId: card.id}), {denied: true});
  assert.deepEqual(await call(member, 'getV1Card', {cardId: card.id, walletId: wallet.id}), {card: null});
  assert.deepEqual(await call(member, 'listV1CardInvoices', {cardId: card.id}), {denied: true});
  assert.deepEqual(await call(member, 'getV1SharedProfiles', {householdId: scope.id, memberIds: [owner.uid]}), {denied: true});
  assert.equal((await invoice.get()).data().total, 12);
  const soloCard = db.collection('creditCards').doc();
  await soloCard.create({ownerMemberId: owner.uid, name: 'Solo', sharedWithHousehold: false});
  await soloCard.collection('invoices').doc('solo-invoice').create({
    cardId: soloCard.id, ownerMemberId: owner.uid, total: 8,
    dueDate: '2026-12-25T00:00:00.000Z', status: 'open',
  });
  assert.deepEqual(await call(owner, 'listV1CardInvoices', {cardId: soloCard.id}), {
    invoices: [{id: 'solo-invoice', cardId: soloCard.id, ownerMemberId: owner.uid,
      total: 8, dueDate: '2026-12-25T00:00:00.000Z', status: 'open'}],
  });
  assert.deepEqual(await call(member, 'listV1SharedCardInvoiceSummaries', {cardId: soloCard.id}), {denied: true});
});

test('settlement pages expose only participant summaries and recheck membership on each page', async () => {
  const [payer, receiver, other] = await Promise.all([actor(), actor(), actor()]);
  const wallet = db.collection('wallets').doc();
  const rows = wallet.collection('settlements');
  const batch = db.batch();
  batch.create(wallet, {type: 'shared', ownerId: payer.uid,
    memberIds: [payer.uid, receiver.uid, other.uid]});
  for (let i = 0; i < 42; i++) {
    batch.create(rows.doc(`row-${String(i).padStart(2, '0')}`), {
      fromMemberId: i % 2 ? payer.uid : receiver.uid,
      toMemberId: i % 2 ? receiver.uid : payer.uid,
      status: 'settled', amount: 17, payerWalletId: 'private-source',
      receiverWalletId: 'private-destination', notes: 'private', createdAt: '2026-01-01',
    });
  }
  batch.create(rows.doc('unrelated'), {
    fromMemberId: payer.uid, toMemberId: other.uid, status: 'pending', amount: 98,
  });
  await batch.commit();
  const data = {walletId: wallet.id};
  const first = await call(receiver, 'listMySettlements', data);
  assert.equal(first.settlements.length, 40);
  assert.equal(first.nextCursor, 'row-39');
  const second = await call(receiver, 'listMySettlements', {...data, after: first.nextCursor});
  assert.equal(second.nextCursor, null);
  assert.deepEqual(second.settlements.map(row => row.id), ['row-40', 'row-41']);
  for (const row of [...first.settlements, ...second.settlements]) {
    assert.deepEqual(Object.keys(row).sort(), [
      'amount', 'createdAt', 'fromMemberId', 'id', 'status', 'toMemberId', 'walletId',
    ]);
  }
  assert.deepEqual((await call(other, 'listMySettlements', data)).settlements.map(row => row.id), ['unrelated']);
  await wallet.update({memberIds: [payer.uid, other.uid]});
  assert.deepEqual(await call(receiver, 'listMySettlements', {...data, after: first.nextCursor}), {denied: true});
  assert.equal((await rows.get()).size, 43);
});

test('declaration and cancellation authorize the payer, reject stale revisions and race safely with confirmation', async () => {
  const [payer, receiver, outsider] = await Promise.all([actor(), actor(), actor()]);
  const wallet = db.collection('wallets').doc();
  const ref = wallet.collection('settlements').doc();
  const source = db.doc(`users/${payer.uid}/wallets/principal`);
  const destination = db.doc(`users/${receiver.uid}/wallets/principal`);
  await Promise.all([
    wallet.create({type: 'shared', ownerId: payer.uid, memberIds: [payer.uid, receiver.uid]}),
    ref.create({status: 'pending', amount: 12, fromMemberId: payer.uid, toMemberId: receiver.uid,
      walletId: wallet.id, id: ref.id, legacyMetadata: 'preserve'}),
    source.create({balance: 40}),
    destination.create({balance: 10}),
  ]);
  const base = {walletId: wallet.id, settlementId: ref.id};
  const first = {...base, expectedRevision: 0, payerWalletId: 'principal'};
  const declare = (actor, data) => call(actor, 'declareSettlementPayment', data);
  const cancel = (actor, data) => call(actor, 'cancelSettlementPaymentDeclaration', data);
  assert.deepEqual(await declare(receiver, first), {denied: true});
  assert.deepEqual(await declare(outsider, first), {denied: true});
  assert.deepEqual(await declare(payer, {...first, payerWalletId: wallet.id}), {denied: true});
  const marker = db.doc(`personalFinancialResets/${payer.uid}`);
  await marker.create({status: 'running'});
  assert.deepEqual(await declare(payer, first), {denied: true});
  await marker.delete();
  const responses = await Promise.all([declare(payer, first), declare(payer, first)]);
  assert.deepEqual(responses.map(result => result.idempotent).sort(), [false, true]);
  assert.equal(responses[0].settlement.status, 'awaiting_confirmation');
  assert.equal(responses[0].settlement.payerWalletId, undefined);
  assert.deepEqual(await declare(payer, {...first, notes: 'different'}), {denied: true});
  assert.deepEqual(await cancel(receiver, {...base, expectedRevision: 1}), {denied: true});
  assert.equal((await cancel(payer, {...base, expectedRevision: 1})).settlement.status, 'pending');
  assert.equal((await cancel(payer, {...base, expectedRevision: 1})).idempotent, true);
  assert.deepEqual(await declare(payer, first), {denied: true});
  assert.equal((await source.get()).data().balance, 40);
  assert.equal((await destination.get()).data().balance, 10);
  assert.equal((await ref.get()).data().legacyMetadata, 'preserve');
  assert.equal((await declare(payer, {...first, expectedRevision: 2})).settlement.declarationRevision, 3);
  assert.deepEqual(await cancel(payer, {...base, expectedRevision: 1}), {denied: true});
  const [cancelled, confirmed] = await Promise.all([
    cancel(payer, {...base, expectedRevision: 3}),
    call(receiver, 'confirmSettlementReceipt', {
      settlementWalletId: wallet.id, settlementId: ref.id,
      transactionId: `settlement-${ref.id}`, receiverWalletId: 'principal',
      expectedDeclarationRevision: 3,
    }),
  ]);
  const settled = confirmed.settlement?.status === 'settled';
  assert.equal(cancelled.settlement?.status === 'pending', !settled);
  assert.equal((await ref.get()).data().status, settled ? 'settled' : 'pending');
  assert.equal((await source.get()).data().balance, settled ? 28 : 40);
  assert.equal((await destination.get()).data().balance, settled ? 22 : 10);
  assert.equal((await wallet.collection('transactions').get()).size, settled ? 1 : 0);
  assert.equal((await db.doc(`financialOperations/${ref.id}:settlement-impact:v1`).get()).exists, settled);
});

if (process.env.ORBIT_A02_VALIDATE === '1') {
  test('A02 release criterion: confirmation from an obsolete declaration must not debit the new origin', async () => {
    const [payer, receiver] = await Promise.all([actor(), actor()]);
    const wallet = db.collection('wallets').doc();
    const ref = wallet.collection('settlements').doc();
    const oldSource = db.doc(`users/${payer.uid}/wallets/principal`);
    const newSource = db.collection('wallets').doc();
    const destination = db.doc(`users/${receiver.uid}/wallets/principal`);
    const impact = db.doc(`financialOperations/${ref.id}:settlement-impact:v1`);
    await Promise.all([
      wallet.create({type: 'shared', ownerId: payer.uid, memberIds: [payer.uid, receiver.uid]}),
      ref.create({id: ref.id, walletId: wallet.id, status: 'pending', amount: 12,
        fromMemberId: payer.uid, toMemberId: receiver.uid}),
      oldSource.create({balance: 40}),
      newSource.create({type: 'individual', ownerId: payer.uid, balance: 50}),
      destination.create({balance: 10}),
    ]);
    const base = {walletId: wallet.id, settlementId: ref.id};
    assert.equal((await call(payer, 'declareSettlementPayment', {
      ...base, expectedRevision: 0, payerWalletId: 'principal',
    })).settlement.declarationRevision, 1);
    const heldConfirmation = {settlementWalletId: wallet.id, settlementId: ref.id,
      transactionId: `settlement-${ref.id}`, receiverWalletId: 'principal',
      expectedDeclarationRevision: 1};
    assert.equal((await call(payer, 'cancelSettlementPaymentDeclaration', {
      ...base, expectedRevision: 1,
    })).settlement.declarationRevision, 2);
    assert.equal((await call(payer, 'declareSettlementPayment', {
      ...base, expectedRevision: 2, payerWalletId: newSource.id,
    })).settlement.declarationRevision, 3);
    const result = await call(receiver, 'confirmSettlementReceipt', heldConfirmation);
    const [oldWallet, newWallet, receiptWallet, settlement, transactions, operation] =
      await Promise.all([oldSource.get(), newSource.get(), destination.get(), ref.get(),
        wallet.collection('transactions').get(), impact.get()]);
    const actual = {denied: result.denied === true, status: settlement.data().status,
      oldBalance: oldWallet.data().balance, newBalance: newWallet.data().balance,
      receiverBalance: receiptWallet.data().balance, transactions: transactions.size,
      impact: operation.exists};
    console.log('A02 stale confirmation:', JSON.stringify(actual));
    assert.deepEqual(actual, {denied: true, status: 'awaiting_confirmation',
      oldBalance: 40, newBalance: 50, receiverBalance: 10, transactions: 0, impact: false});
    const {expectedDeclarationRevision, ...legacyRequest} = heldConfirmation;
    assert.deepEqual(await call(receiver, 'confirmSettlementReceipt', legacyRequest), {denied: true});
    const fresh = {...heldConfirmation, expectedDeclarationRevision: 3};
    assert.equal((await call(receiver, 'confirmSettlementReceipt', fresh)).settlement.status, 'settled');
    assert.equal((await call(receiver, 'confirmSettlementReceipt', fresh)).idempotent, true);
    assert.deepEqual(await call(receiver, 'confirmSettlementReceipt', heldConfirmation), {denied: true});
    assert.equal((await newSource.get()).data().balance, 38);
    assert.equal((await destination.get()).data().balance, 22);
    assert.equal((await wallet.collection('transactions').get()).size, 1);
  });
}
