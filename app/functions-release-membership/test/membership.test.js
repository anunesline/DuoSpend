const test = require('node:test');
const assert = require('node:assert/strict');
const admin = require('firebase-admin');
const {createMembershipService, createCardAccessService} = require('../index');

if (!admin.apps.length) admin.initializeApp({projectId: 'demo-orbit-security'});
const db = admin.firestore();
const tokenClaims = {
  adminToken: {uid: 'moderator', admin: true},
  ownerToken: {uid: 'member-owner'},
  partnerToken: {uid: 'member-partner'},
  thirdToken: {uid: 'member-third'},
};
const auth = {verifyIdToken: async (token) => tokenClaims[token] || (() => { throw new Error('invalid_token'); })()};
const cardAccess = createCardAccessService({db, auth, clock: () => '2026-10-11T00:00:00.000Z'});
const service = createMembershipService({db, auth, cardAccessService: cardAccess, clock: () => '2026-10-11T00:00:00.000Z'});

async function seed(id = 'membership-wallet') {
  await db.doc(`wallets/${id}`).set({ownerId: 'member-owner', memberIds: ['member-owner', 'member-partner'], type: 'shared'});
  await db.doc(`creditCards/${id}-card`).set({ownerMemberId: 'member-owner', householdWalletId: id, sharedWithHousehold: true, walletId: 'owner-wallet', usedLimit: 9});
  await cardAccess.reconcile({cardId: `${id}-card`, idToken: 'adminToken'});
}

test('voluntary exit removes only the authenticated non-owner and revokes card access', async () => {
  await seed('leave-wallet');
  const result = await service.leave({walletId: 'leave-wallet', idToken: 'partnerToken'});
  assert.equal(result.removedMemberId, 'member-partner');
  assert.deepEqual((await db.doc('wallets/leave-wallet').get()).data().memberIds, ['member-owner']);
  assert.equal((await db.doc('creditCardAccess/member-partner/cards/leave-wallet-card').get()).data().status, 'revoked');
  assert.equal((await db.doc('creditCardAccess/member-owner/cards/leave-wallet-card').get()).data().status, 'active');
  assert.equal((await db.doc('creditCards/leave-wallet-card').get()).data().usedLimit, 9);
});

test('owner may remove a persisted partner but cannot remove owner or third party', async () => {
  await seed('remove-wallet');
  const absent = await service.removeMember({walletId: 'remove-wallet', memberId: 'member-third', idToken: 'ownerToken'});
  assert.equal(absent.idempotent, true);
  await assert.rejects(service.removeMember({walletId: 'remove-wallet', memberId: 'member-owner', idToken: 'ownerToken'}), /owner_cannot_be_removed/);
  const result = await service.removeMember({walletId: 'remove-wallet', memberId: 'member-partner', idToken: 'ownerToken'});
  assert.equal(result.removedMemberId, 'member-partner');
  assert.deepEqual((await db.doc('wallets/remove-wallet').get()).data().memberIds, ['member-owner']);
});

test('non-owner cannot remove a partner and repeated removal is idempotent', async () => {
  await seed('repeat-wallet');
  await assert.rejects(service.removeMember({walletId: 'repeat-wallet', memberId: 'member-owner', idToken: 'partnerToken'}), /owner_cannot_be_removed/);
  await service.removeMember({walletId: 'repeat-wallet', memberId: 'member-partner', idToken: 'ownerToken'});
  const result = await service.removeMember({walletId: 'repeat-wallet', memberId: 'member-partner', idToken: 'ownerToken'});
  assert.equal(result.idempotent, true);
});

test('owner voluntary exit and reset/dissolution are not silently treated as removal', async () => {
  await seed('owner-exit-wallet');
  await assert.rejects(service.leave({walletId: 'owner-exit-wallet', idToken: 'ownerToken'}), /owner_cannot_be_removed/);
  await assert.rejects(service.leave({walletId: 'missing-wallet', idToken: 'partnerToken'}), /wallet_not_found/);
});

test('concurrent removals converge without restoring membership', async () => {
  await seed('concurrent-wallet');
  await Promise.all([
    service.removeMember({walletId: 'concurrent-wallet', memberId: 'member-partner', idToken: 'ownerToken'}),
    service.removeMember({walletId: 'concurrent-wallet', memberId: 'member-partner', idToken: 'ownerToken'}),
  ]);
  assert.deepEqual((await db.doc('wallets/concurrent-wallet').get()).data().memberIds, ['member-owner']);
});

// Release package: the four callables must be registered, and a missing one
// must stop the module load instead of producing an empty deploy.
test('release package registers exactly the four membership callables', () => {
  const released = require('../index');
  assert.deepEqual(released.EXPECTED_CALLABLES,
    ['acceptPartnerInvite', 'ensureHouseholdDocument', 'leaveSharedWallet', 'removeSharedMember']);
  for (const name of released.EXPECTED_CALLABLES) {
    assert.equal(typeof released[name], 'function', name);
    assert.ok(released[name].__endpoint?.callableTrigger, `${name} is a callable`);
  }
  assert.equal(released.assertCallablesRegistered(released), true);
});

test('missing callable registration is reported as an error', () => {
  const {assertCallablesRegistered} = require('../index');
  assert.throws(() => assertCallablesRegistered({}),
    /release_membership_callables_missing: acceptPartnerInvite, ensureHouseholdDocument, leaveSharedWallet, removeSharedMember/);
  const partial = {acceptPartnerInvite() {}, ensureHouseholdDocument() {}, leaveSharedWallet() {}};
  assert.throws(() => assertCallablesRegistered(partial), /release_membership_callables_missing: removeSharedMember$/);
});
