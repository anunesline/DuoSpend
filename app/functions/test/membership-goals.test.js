// Removal/leave also takes the member out of the shared wallet's savings goals.
const test = require('node:test');
const assert = require('node:assert/strict');
const admin = require('firebase-admin');
const {createMembershipService, createCardAccessService} = require('../index');
const {createSavingsGoalAccess} = require('../savings-goal-access');

if (!admin.apps.length) admin.initializeApp({projectId: 'demo-orbit-security'});
const db = admin.firestore();
const claims = {ownerToken: {uid: 'g-owner'}, partnerToken: {uid: 'g-partner'}, thirdToken: {uid: 'g-third'}};
const auth = {verifyIdToken: async (token) => claims[token] || (() => { throw new Error('invalid_token'); })()};
const clock = () => '2026-12-16T00:00:00.000Z';
const cardAccess = createCardAccessService({db, auth, clock});
const service = createMembershipService({db, auth, cardAccessService: cardAccess, clock});

async function seed(w) {
  await db.doc(`wallets/${w}`).set({id: w, ownerId: 'g-owner', memberIds: ['g-owner', 'g-partner'], type: 'shared'});
  await db.doc(`wallets/${w}-other`).set({id: `${w}-other`, ownerId: 'g-partner', memberIds: ['g-partner', 'g-third'], type: 'shared'});
  const goal = (id, walletId, memberIds, createdBy, saved) => db.doc(`savingsGoals/${id}`).set({
    id, walletId, memberIds, createdByUserId: createdBy, name: id, targetAmount: 1000, savedAmount: saved, category: 'others', deadline: null,
    status: 'active', createdAt: '2026-01-01T00:00:00.000Z', updatedAt: '2026-01-01T00:00:00.000Z'});
  await goal(`${w}-casa-a`, w, ['g-owner', 'g-partner'], 'g-owner', 30);
  await goal(`${w}-casa-b`, w, ['g-owner', 'g-partner'], 'g-partner', 70); // created by the one leaving
  await goal(`${w}-solo-owner`, 'principal', ['g-owner'], 'g-owner', 5);
  await goal(`${w}-solo-partner`, 'principal', ['g-partner'], 'g-partner', 9);
  await goal(`${w}-other-goal`, `${w}-other`, ['g-partner', 'g-third'], 'g-third', 11);
  await db.doc(`savingsGoals/${w}-casa-b/movements/m1`).set({id: 'm1', goalId: `${w}-casa-b`, type: 'contribution', amount: 70, createdByUserId: 'g-partner'});
  await db.doc(`savingsGoals/${w}-casa-a/movements/m1`).set({id: 'm1', goalId: `${w}-casa-a`, type: 'contribution', amount: 30, createdByUserId: 'g-owner'});
}
const data = async (path) => (await db.doc(path).get()).data();
const listedFor = async (uid) => (await db.collection('savingsGoals').where('memberIds', 'array-contains', uid).get()).docs.map(d => d.id).sort();

async function assertDetached(w, removed, reason = 'member_removed') {
  for (const id of ['casa-a', 'casa-b']) {
    const goal = await data(`savingsGoals/${w}-${id}`);
    assert.deepEqual(goal.memberIds, ['g-owner'], `${id} memberIds`);
    assert.equal(goal.status, 'active');
    assert.equal(goal.targetAmount, 1000);
    assert.equal(goal.name, `${w}-${id}`);
    assert.equal(goal.createdAt, '2026-01-01T00:00:00.000Z');
  }
  // Progress, history and authorship kept.
  assert.equal((await data(`savingsGoals/${w}-casa-a`)).savedAmount, 30);
  assert.equal((await data(`savingsGoals/${w}-casa-b`)).savedAmount, 70);
  // Responsibility of the goal the leaving member created passes to the owner;
  // the original author stays recorded on the goal and on its movements.
  const b = await data(`savingsGoals/${w}-casa-b`);
  assert.equal(b.createdByUserId, 'g-owner');
  assert.equal(b.originalCreatedByUserId, 'g-partner');
  assert.equal(b.responsibilityTransferredFrom, 'g-partner');
  assert.equal(b.responsibilityTransferredTo, 'g-owner');
  assert.equal(b.responsibilityTransferReason, reason);
  assert.equal(b.responsibilityTransferredAt, '2026-12-16T00:00:00.000Z');
  assert.equal((await data(`savingsGoals/${w}-casa-b/movements/m1`)).createdByUserId, 'g-partner');
  // A goal the owner created is not marked as transferred.
  const a = await data(`savingsGoals/${w}-casa-a`);
  assert.equal(a.createdByUserId, 'g-owner');
  assert.equal(a.originalCreatedByUserId, undefined);
  assert.equal(a.responsibilityTransferredFrom, undefined);
  // Solo goal of the leaving member keeps its author.
  assert.equal((await data(`savingsGoals/${w}-solo-partner`)).createdByUserId, 'g-partner');
  assert.equal((await data(`savingsGoals/${w}-other-goal`)).createdByUserId, 'g-third');
  assert.equal((await data(`savingsGoals/${w}-casa-b/movements/m1`)).amount, 70);
  assert.equal((await data(`savingsGoals/${w}-casa-a/movements/m1`)).amount, 30);
  // Solo goals and goals of another wallet untouched.
  assert.deepEqual((await data(`savingsGoals/${w}-solo-owner`)).memberIds, ['g-owner']);
  assert.deepEqual((await data(`savingsGoals/${w}-solo-partner`)).memberIds, ['g-partner']);
  assert.equal((await data(`savingsGoals/${w}-solo-partner`)).updatedAt, '2026-01-01T00:00:00.000Z');
  assert.deepEqual((await data(`savingsGoals/${w}-other-goal`)).memberIds, ['g-partner', 'g-third']);
  assert.equal((await data(`savingsGoals/${w}-other-goal`)).updatedAt, '2026-01-01T00:00:00.000Z');
  // What the installed app's list query returns now.
  const removedList = (await listedFor(removed)).filter(id => id.startsWith(w));
  assert.deepEqual(removedList, [`${w}-other-goal`, `${w}-solo-partner`]);
  const ownerList = (await listedFor('g-owner')).filter(id => id.startsWith(w));
  assert.deepEqual(ownerList, [`${w}-casa-a`, `${w}-casa-b`, `${w}-solo-owner`]);
  console.log(`GOALS_EVIDENCE|${w}|removed list=${removedList.join(',')}|owner list=${ownerList.join(',')}`);
}

test('removal takes the member out of the shared goals only, keeping progress and history', async () => {
  await seed('gw-remove');
  const result = await service.removeMember({walletId: 'gw-remove', memberId: 'g-partner', idToken: 'ownerToken'});
  assert.equal(result.goalsDetached, 2);
  assert.deepEqual((await data('wallets/gw-remove')).memberIds, ['g-owner']);
  assert.equal((await data('households/household:g-owner|g-partner')).status, 'closed');
  await assertDetached('gw-remove', 'g-partner');
});

test('voluntary leave detaches the leaving member from the shared goals', async () => {
  await seed('gw-leave');
  const result = await service.leave({walletId: 'gw-leave', idToken: 'partnerToken'});
  assert.equal(result.goalsDetached, 2);
  await assertDetached('gw-leave', 'g-partner', 'member_left');
});

test('repeating the removal is a no-op', async () => {
  await seed('gw-repeat');
  await service.removeMember({walletId: 'gw-repeat', memberId: 'g-partner', idToken: 'ownerToken'});
  const before = await data('savingsGoals/gw-repeat-casa-a');
  const again = await service.removeMember({walletId: 'gw-repeat', memberId: 'g-partner', idToken: 'ownerToken'});
  assert.equal(again.idempotent, true);
  assert.equal(again.goalsDetached, 0);
  assert.deepEqual(await data('savingsGoals/gw-repeat-casa-a'), before);
  await Promise.all([1, 2, 3].map(() => service.removeMember({walletId: 'gw-repeat', memberId: 'g-partner', idToken: 'ownerToken'})));
  await assertDetached('gw-repeat', 'g-partner');
});

test('concurrent removals converge', async () => {
  await seed('gw-concurrent');
  await Promise.all([1, 2].map(() => service.removeMember({walletId: 'gw-concurrent', memberId: 'g-partner', idToken: 'ownerToken'})));
  assert.deepEqual((await data('wallets/gw-concurrent')).memberIds, ['g-owner']);
  await assertDetached('gw-concurrent', 'g-partner');
});

test('a failure in the middle leaves everything as it was; the retry completes', async () => {
  await seed('gw-fail');
  // db proxy whose transaction throws on the 2nd goal update (after the wallet
  // update and the 1st goal update were queued).
  let goalUpdates = 0;
  const failing = new Proxy(db, {get(target, prop) {
    if (prop !== 'runTransaction') { const v = target[prop]; return typeof v === 'function' ? v.bind(target) : v; }
    return (fn, opts) => target.runTransaction((tx) => fn(new Proxy(tx, {get(t, p) {
      if (p === 'update') return (ref, value) => {
        if (ref.path.startsWith('savingsGoals/') && ++goalUpdates === 2) throw new Error('simulated_crash');
        return t.update(ref, value);
      };
      const v = t[p]; return typeof v === 'function' ? v.bind(t) : v;
    }})), opts);
  }});
  const crashing = createMembershipService({db: failing, auth, cardAccessService: cardAccess, clock});
  await assert.rejects(crashing.removeMember({walletId: 'gw-fail', memberId: 'g-partner', idToken: 'ownerToken'}), /simulated_crash/);
  assert.deepEqual((await data('wallets/gw-fail')).memberIds, ['g-owner', 'g-partner'], 'wallet unchanged');
  assert.deepEqual((await data('savingsGoals/gw-fail-casa-a')).memberIds, ['g-owner', 'g-partner'], 'goal a unchanged');
  assert.deepEqual((await data('savingsGoals/gw-fail-casa-b')).memberIds, ['g-owner', 'g-partner'], 'goal b unchanged');
  assert.equal((await db.doc('households/household:g-owner|g-partner').get()).data()?.walletId === 'gw-fail', false, 'household not closed for this wallet');
  console.log('GOALS_EVIDENCE|gw-fail|after crash: wallet, goals and household unchanged');
  await service.removeMember({walletId: 'gw-fail', memberId: 'g-partner', idToken: 'ownerToken'});
  await assertDetached('gw-fail', 'g-partner');
});

test('a member removed before this change is detached on the next removal call', async () => {
  await seed('gw-legacy');
  await db.doc('wallets/gw-legacy').update({memberIds: ['g-owner']}); // old function: wallet only
  const result = await service.removeMember({walletId: 'gw-legacy', memberId: 'g-partner', idToken: 'ownerToken'});
  assert.equal(result.idempotent, false);
  assert.equal(result.goalsDetached, 2);
  await assertDetached('gw-legacy', 'g-partner');
});

test('callers without rights change nothing in goals', async () => {
  await seed('gw-denied');
  await assert.rejects(service.removeMember({walletId: 'gw-denied', memberId: 'g-partner', idToken: 'thirdToken'}), /shared_membership_required/);
  await assert.rejects(service.removeMember({walletId: 'gw-denied', memberId: 'g-owner', idToken: 'partnerToken'}), /owner_cannot_be_removed/);
  assert.deepEqual((await data('savingsGoals/gw-denied-casa-a')).memberIds, ['g-owner', 'g-partner']);
});

test('the owner can edit and archive a goal the removed member created; the removed member cannot', async () => {
  await seed('gw-resp');
  await db.doc('savingsGoals/gw-resp-casa-c').set({id: 'gw-resp-casa-c', walletId: 'gw-resp', memberIds: ['g-owner', 'g-partner'],
    createdByUserId: 'g-partner', name: 'vazia', targetAmount: 100, savedAmount: 0, category: 'others', deadline: null, status: 'active',
    createdAt: '2026-01-01T00:00:00.000Z', updatedAt: '2026-01-01T00:00:00.000Z'});
  const goals = createSavingsGoalAccess(db);
  await assert.rejects(goals.update('g-owner', {goalId: 'gw-resp-casa-b', name: 'Nova', targetAmount: 900}), /goal_owner_required/);
  const result = await service.removeMember({walletId: 'gw-resp', memberId: 'g-partner', idToken: 'ownerToken'});
  assert.equal(result.goalsDetached, 3);
  const edited = await goals.update('g-owner', {goalId: 'gw-resp-casa-b', name: 'Nova', targetAmount: 900});
  assert.equal(edited.goal.savedAmount, 70);
  assert.equal(edited.goal.originalCreatedByUserId, 'g-partner', 'audit kept after edit');
  assert.equal((await goals.archive('g-owner', {goalId: 'gw-resp-casa-c'})).goal.status, 'archived');
  assert.equal((await data('savingsGoals/gw-resp-casa-c')).originalCreatedByUserId, 'g-partner');
  await assert.rejects(goals.get('g-partner', {goalId: 'gw-resp-casa-b'}), /goal_access_denied/);
  await assert.rejects(goals.update('g-partner', {goalId: 'gw-resp-casa-b', name: 'X', targetAmount: 900}), /goal_access_denied/);
  const moves = await goals.movements('g-owner', {goalId: 'gw-resp-casa-b'});
  assert.equal(moves.movements[0].createdByUserId, 'g-partner');
  console.log('GOALS_EVIDENCE|gw-resp|owner edited (saved 70 kept) and archived the goals created by the removed member; history author g-partner');
});
