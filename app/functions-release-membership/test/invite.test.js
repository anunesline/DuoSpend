const test = require('node:test');
const assert = require('node:assert/strict');
const admin = require('firebase-admin');
const {createPartnerInviteService, createCardAccessService} = require('../index');

if (!admin.apps.length) admin.initializeApp({projectId: 'demo-orbit-security'});
const db = admin.firestore();
const tokenClaims = {
  tokenA: {uid: 'invite-owner', email: 'owner@example.test', email_verified: true},
  tokenB: {uid: 'invite-member', email: 'member@example.test', email_verified: true},
  tokenC: {uid: 'third-party', email: 'third@example.test', email_verified: true},
  tokenUnverified: {uid: 'unverified', email: 'member@example.test', email_verified: false},
};
const auth = {verifyIdToken: async (token) => tokenClaims[token] || (() => { throw new Error('invalid_token'); })()};
const cardAccessService = createCardAccessService({db, auth, clock: () => '2026-10-11T00:00:00.000Z'});
const service = createPartnerInviteService({db, auth, cardAccessService, clock: () => '2026-10-11T00:00:00.000Z'});

async function seed(id, {email = 'member@example.test', status = 'pending', members = ['invite-owner']} = {}) {
  await db.doc(`wallets/${id}`).set({ownerId: 'invite-owner', memberIds: members, type: 'shared', updatedAt: 'now'});
  await db.doc(`partnerInvites/${id}`).set({
    id, walletId: id, inviterUserId: 'invite-owner', invitedEmail: email,
    invitedUserId: '', status, createdAt: 'now', updatedAt: 'now',
  });
}

test('accepts a pending invite atomically for the verified recipient', async () => {
  await seed('invite-success');
  const result = await service.accept({inviteId: 'invite-success', idToken: 'tokenB'});
  assert.equal(result.status, 'accepted');
  assert.deepEqual((await db.doc('wallets/invite-success').get()).data().memberIds.slice().sort(), ['invite-member', 'invite-owner']);
  assert.equal((await db.doc('partnerInvites/invite-success').get()).data().invitedUserId, 'invite-member');
});

test('accepting an invite reconciles cards explicitly linked to that household wallet', async () => {
  await seed('invite-card-access');
  await db.doc('creditCards/invite-card').set({
    ownerMemberId: 'invite-owner', householdWalletId: 'invite-card-access',
    sharedWithHousehold: true, walletId: 'owner-wallet', modality: 'balance',
  });
  const result = await service.accept({inviteId: 'invite-card-access', idToken: 'tokenB'});
  assert.equal(result.cardAccess.cardsReconciled, 1);
  assert.equal((await db.doc('creditCardAccess/invite-member/cards/invite-card').get()).data().status, 'active');
});

test('rejects a third party and leaves both documents unchanged', async () => {
  await seed('invite-third');
  await assert.rejects(service.accept({inviteId: 'invite-third', idToken: 'tokenC'}), /invite_recipient_mismatch/);
  assert.deepEqual((await db.doc('wallets/invite-third').get()).data().memberIds, ['invite-owner']);
  assert.equal((await db.doc('partnerInvites/invite-third').get()).data().status, 'pending');
});

test('rejects an unverified recipient', async () => {
  await seed('invite-unverified');
  await assert.rejects(service.accept({inviteId: 'invite-unverified', idToken: 'tokenUnverified'}), /verified_email_required/);
});

test('repeated acceptance is idempotent', async () => {
  await seed('invite-repeat');
  await service.accept({inviteId: 'invite-repeat', idToken: 'tokenB'});
  const result = await service.accept({inviteId: 'invite-repeat', idToken: 'tokenB'});
  assert.equal(result.idempotent, true);
  assert.deepEqual((await db.doc('wallets/invite-repeat').get()).data().memberIds.slice().sort(), ['invite-member', 'invite-owner']);
});

test('already-member acceptance does not duplicate the member', async () => {
  await seed('invite-existing', {members: ['invite-owner', 'invite-member']});
  const result = await service.accept({inviteId: 'invite-existing', idToken: 'tokenB'});
  assert.equal(result.idempotent, true);
  assert.deepEqual((await db.doc('wallets/invite-existing').get()).data().memberIds, ['invite-owner', 'invite-member']);
});
