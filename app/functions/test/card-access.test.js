const test = require('node:test');
const assert = require('node:assert/strict');
const admin = require('firebase-admin');
const {randomUUID} = require('node:crypto');
const {createCardAccessService} = require('../index');

if (!admin.apps.length) admin.initializeApp({projectId: 'demo-orbit-security'});
const db = admin.firestore();
const claims = {
  adminToken: {uid: 'moderator', admin: true},
  userToken: {uid: 'ordinary-user', admin: false},
  ownerToken: {uid: 'card-owner', admin: false},
  partnerToken: {uid: 'card-partner', admin: false},
};
const auth = {verifyIdToken: async (token) => {
  if (!claims[token]) throw new Error('invalid_token');
  return claims[token];
}};
const service = createCardAccessService({db, auth, clock: () => '2026-10-11T00:00:00.000Z'});

async function seedCard(cardId, {shared = true, members = ['card-owner', 'card-partner'], owner = 'card-owner'} = {}) {
  await db.doc(`creditCards/${cardId}`).set({ownerMemberId: owner, sharedWithHousehold: shared, householdWalletId: `${cardId}-wallet`, isActive: true});
  await db.doc(`wallets/${cardId}-wallet`).set({ownerId: owner, memberIds: members, type: 'shared'});
}

test('reconciles owner and household access idempotently', async () => {
  await seedCard('access-shared');
  const first = await service.reconcile({cardId: 'access-shared', idToken: 'adminToken'});
  const second = await service.reconcile({cardId: 'access-shared', idToken: 'adminToken'});
  assert.equal(first.desiredAccessCount, 2);
  assert.equal(second.desiredAccessCount, 2);
  assert.equal((await db.doc('creditCardAccess/card-owner/cards/access-shared').get()).data().accessKind, 'owner');
  assert.equal((await db.doc('creditCardAccess/card-partner/cards/access-shared').get()).data().accessKind, 'household');
});

test('requires backend administrator and ignores arbitrary destination identity', async () => {
  await assert.rejects(service.reconcile({cardId: 'access-admin', idToken: 'userToken'}), /admin_authorization_required/);
  const result = await service.reconcile({cardId: 'access-admin', uid: 'attacker', idToken: 'adminToken'});
  assert.equal(result.desiredAccessCount, 0);
  assert.equal((await db.collection('creditCardAccess').doc('attacker').collection('cards').doc('access-admin').get()).exists, false);
});

test('reset defers reconstruction grants but commits stale access revocations', async () => {
  const scenario = randomUUID();
  const cardId = `access-reset-rebuild-${scenario}`;
  const owner = `rebuild-owner-${scenario}`;
  const oldMember = `rebuild-old-${scenario}`;
  const nextMember = `rebuild-next-${scenario}`;
  const projection = (uid) => db.doc(`creditCardAccess/${uid}/cards/${cardId}`);
  const marker = db.doc(`personalFinancialResets/${owner}`);
  await seedCard(cardId, {owner, members: [owner, oldMember]});
  const rebuild = () => service.reconcile({cardId, idToken: 'adminToken'});
  await rebuild();
  await marker.set({status: 'running'});
  await db.doc(`wallets/${cardId}-wallet`).update({memberIds: [owner, nextMember]});

  for (const retry of [rebuild, () => service.reconcileWalletInternal({walletId: `${cardId}-wallet`, reconciledBy: owner})]) {
    await assert.rejects(retry(), /personal_financial_reset_in_progress/);
    assert.equal((await projection(oldMember).get()).data().status, 'revoked');
    assert.equal((await projection(nextMember).get()).exists, false);
    assert.equal((await projection(owner).get()).data().status, 'active');
  }
  await marker.update({status: 'completed'});
  await rebuild();
  assert.equal((await projection(nextMember).get()).data().status, 'active');
  assert.equal((await projection(oldMember).get()).data().status, 'revoked');
});

test('revokes household access when sharing or membership is removed', async () => {
  await seedCard('access-revoke');
  await service.reconcile({cardId: 'access-revoke', idToken: 'adminToken'});
  await db.doc('creditCards/access-revoke').update({sharedWithHousehold: false});
  await service.reconcile({cardId: 'access-revoke', idToken: 'adminToken'});
  assert.equal((await db.doc('creditCardAccess/card-partner/cards/access-revoke').get()).data().status, 'revoked');

  await db.doc('creditCards/access-revoke').update({sharedWithHousehold: true});
  await db.doc('wallets/access-revoke-wallet').update({memberIds: ['card-owner']});
  await service.reconcile({cardId: 'access-revoke', idToken: 'adminToken'});
  assert.equal((await db.doc('creditCardAccess/card-partner/cards/access-revoke').get()).data().status, 'revoked');
});

test('does not create household access for incomplete or inconsistent data', async () => {
  await seedCard('access-legacy', {shared: true, members: ['other-owner'], owner: 'other-owner'});
  await service.reconcile({cardId: 'access-legacy', idToken: 'adminToken'});
  assert.equal((await db.doc('creditCardAccess/other-owner/cards/access-legacy').get()).data().accessKind, 'owner');
  assert.equal((await db.doc('creditCardAccess/card-partner/cards/access-legacy').get()).exists, false);

  await db.doc('creditCards/access-legacy').set({ownerMemberId: '', sharedWithHousehold: true});
  await service.reconcile({cardId: 'access-legacy', idToken: 'adminToken'});
  assert.equal((await db.doc('creditCardAccess/other-owner/cards/access-legacy').get()).data().status, 'revoked');
});

test('inactivated card retains projection for history without granting payment authority', async () => {
  await seedCard('access-inactive');
  await db.doc('creditCards/access-inactive').update({isActive: false});
  const result = await service.reconcile({cardId: 'access-inactive', idToken: 'adminToken'});
  assert.equal(result.desiredAccessCount, 2);
  assert.equal((await db.doc('creditCardAccess/card-partner/cards/access-inactive').get()).data().status, 'active');
});

test('concurrent reconciliation converges to one deterministic projection per identity', async () => {
  await seedCard('access-concurrent');
  await Promise.all([
    service.reconcile({cardId: 'access-concurrent', idToken: 'adminToken'}),
    service.reconcile({cardId: 'access-concurrent', idToken: 'adminToken'}),
  ]);
  const owner = await db.doc('creditCardAccess/card-owner/cards/access-concurrent').get();
  const partner = await db.doc('creditCardAccess/card-partner/cards/access-concurrent').get();
  assert.equal(owner.exists, true);
  assert.equal(partner.exists, true);
  assert.equal(partner.data().status, 'active');
});

test('titular links a legitimate shared wallet atomically and preserves financial fields', async () => {
  const suffix = randomUUID();
  await db.doc(`creditCards/link-card-${suffix}`).set({ownerMemberId: 'card-owner', walletId: 'owner-wallet', modality: 'balance', balanceAmount: 42, usedLimit: 7, sharedWithHousehold: false});
  await db.doc(`wallets/link-wallet-${suffix}`).set({ownerId: 'card-owner', memberIds: ['card-owner', 'card-partner'], type: 'shared'});
  const result = await service.setHouseholdSharing({cardId: `link-card-${suffix}`, householdWalletId: `link-wallet-${suffix}`, enabled: true, idToken: 'ownerToken'});
  const card = (await db.doc(`creditCards/link-card-${suffix}`).get()).data();
  assert.equal(result.enabled, true);
  assert.equal(card.householdWalletId, `link-wallet-${suffix}`);
  assert.equal(card.walletId, 'owner-wallet');
  assert.equal(card.balanceAmount, 42);
  assert.equal(card.usedLimit, 7);
  assert.equal((await db.doc(`creditCardAccess/card-partner/cards/link-card-${suffix}`).get()).data().status, 'active');
});

test('non-owner, individual wallet, third-party wallet, and mismatched wallet are rejected', async () => {
  await db.doc('creditCards/link-denied').set({ownerMemberId: 'card-owner', sharedWithHousehold: false});
  await db.doc('wallets/individual-link').set({ownerId: 'card-owner', memberIds: ['card-owner'], type: 'individual'});
  await db.doc('wallets/other-link').set({ownerId: 'other-owner', memberIds: ['other-owner', 'card-partner'], type: 'shared'});
  await assert.rejects(service.setHouseholdSharing({cardId: 'link-denied', householdWalletId: 'individual-link', enabled: true, idToken: 'partnerToken'}), /card_owner_required/);
  await assert.rejects(service.setHouseholdSharing({cardId: 'link-denied', householdWalletId: 'individual-link', enabled: true, idToken: 'ownerToken'}), /household_wallet_invalid/);
  await assert.rejects(service.setHouseholdSharing({cardId: 'link-denied', householdWalletId: 'other-link', enabled: true, idToken: 'ownerToken'}), /household_wallet_invalid/);
});

test('one household link is enforced and repeated activation is idempotent', async () => {
  const suffix = randomUUID();
  await db.doc(`creditCards/link-once-${suffix}`).set({ownerMemberId: 'card-owner', sharedWithHousehold: false});
  await db.doc(`wallets/link-once-a-${suffix}`).set({ownerId: 'card-owner', memberIds: ['card-owner', 'card-partner'], type: 'shared'});
  await db.doc(`wallets/link-once-b-${suffix}`).set({ownerId: 'card-owner', memberIds: ['card-owner', 'card-partner'], type: 'shared'});
  await service.setHouseholdSharing({cardId: `link-once-${suffix}`, householdWalletId: `link-once-a-${suffix}`, enabled: true, idToken: 'ownerToken'});
  await service.setHouseholdSharing({cardId: `link-once-${suffix}`, householdWalletId: `link-once-a-${suffix}`, enabled: true, idToken: 'ownerToken'});
  await assert.rejects(service.setHouseholdSharing({cardId: `link-once-${suffix}`, householdWalletId: `link-once-b-${suffix}`, enabled: true, idToken: 'ownerToken'}), /card_already_linked/);
});

test('disabling sharing revokes household access but preserves owner and financial fields', async () => {
  const suffix = randomUUID();
  await db.doc(`creditCards/unlink-card-${suffix}`).set({ownerMemberId: 'card-owner', walletId: 'owner-wallet', usedLimit: 11, sharedWithHousehold: false});
  await db.doc(`wallets/unlink-wallet-${suffix}`).set({ownerId: 'card-owner', memberIds: ['card-owner', 'card-partner'], type: 'shared'});
  await service.setHouseholdSharing({cardId: `unlink-card-${suffix}`, householdWalletId: `unlink-wallet-${suffix}`, enabled: true, idToken: 'ownerToken'});
  await service.setHouseholdSharing({cardId: `unlink-card-${suffix}`, householdWalletId: `unlink-wallet-${suffix}`, enabled: false, idToken: 'ownerToken'});
  const card = (await db.doc(`creditCards/unlink-card-${suffix}`).get()).data();
  assert.equal(card.householdWalletId, null);
  assert.equal(card.usedLimit, 11);
  assert.equal((await db.doc(`creditCardAccess/card-partner/cards/unlink-card-${suffix}`).get()).data().status, 'revoked');
  assert.equal((await db.doc(`creditCardAccess/card-owner/cards/unlink-card-${suffix}`).get()).data().status, 'active');
});
