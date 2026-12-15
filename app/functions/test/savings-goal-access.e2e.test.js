'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {randomUUID} = require('node:crypto');
const admin = require('firebase-admin');
assert.equal(process.env.GCLOUD_PROJECT, 'demo-orbit-security');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
if (!admin.apps.length) admin.initializeApp({projectId: 'demo-orbit-security'});
const db = admin.firestore();

async function actor() {
  const email = `${randomUUID()}@example.test`, password = 'OrbitDemo2026!';
  const {uid} = await admin.auth().createUser({email, password});
  const response = await fetch('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo', {
    method: 'POST', headers: {'content-type': 'application/json'},
    body: JSON.stringify({email, password, returnSecureToken: true}),
  });
  assert.equal(response.status, 200);
  const token = (await response.json()).idToken;
  return {uid, call: async (name, data) => {
    const result = await fetch(`http://127.0.0.1:5001/demo-orbit-security/us-central1/${name}`, {
      method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${token}`},
      body: JSON.stringify({data}),
    });
    return {status: result.status, body: await result.json()};
  }};
}
async function denied(who, name, data, reason) {
  const result = await who.call(name, data);
  assert.equal(result.status, 403, JSON.stringify(result.body));
  assert.equal(result.body.error.message, reason);
}

test('GOAL-01: creator shares Solo goal atomically; current members alone can read and move', async () => {
  const [owner, member, outsider] = await Promise.all([actor(), actor(), actor()]);
  const soloId = `${owner.uid}-solo`, sharedId = `${owner.uid}-shared`, goalId = `${owner.uid}-goal`;
  const solo = db.doc(`wallets/${soloId}`), shared = db.doc(`wallets/${sharedId}`);
  const goal = db.doc(`savingsGoals/${goalId}`);
  await Promise.all([
    solo.set({type: 'individual', ownerId: owner.uid, memberIds: [owner.uid], balance: 80}),
    shared.set({type: 'shared', ownerId: owner.uid, memberIds: [owner.uid, member.uid]}),
    db.doc(`wallets/${member.uid}-solo`).set({type: 'individual', ownerId: member.uid, memberIds: [member.uid], balance: 40}),
  ]);
  const create = {goalId, walletId: soloId, name: 'Reserva', targetAmount: 100,
    category: 'emergency', deadline: null};
  await denied(outsider, 'createSavingsGoal', create, 'goal_access_denied');
  assert.equal((await owner.call('createSavingsGoal', create)).status, 200);
  await denied(outsider, 'getSavingsGoal', {goalId}, 'goal_access_denied');
  await denied(member, 'shareSavingsGoal', {goalId, walletId: sharedId}, 'goal_access_denied');
  await denied(owner, 'shareSavingsGoal', {goalId, walletId: soloId}, 'goal_destination_invalid');
  await denied(owner, 'shareSavingsGoal', {goalId, walletId: `${sharedId}-wrong`}, 'goal_wallet_not_found');
  const foreignWallet = db.doc(`wallets/${outsider.uid}-shared`);
  await foreignWallet.set({type: 'shared', ownerId: outsider.uid,
    memberIds: [outsider.uid, member.uid]});
  await denied(owner, 'shareSavingsGoal', {goalId, walletId: foreignWallet.id}, 'goal_access_denied');
  const beforeShare = (await goal.get()).data();
  assert.equal(beforeShare.walletId, soloId);
  const movement = {goalId, walletId: soloId, operationId: 'first', amount: 10,
    movementType: 'contribution'};
  assert.equal((await owner.call('moveSavingsGoalMoney', movement)).status, 200);
  const originalMovement = (await goal.collection('movements').doc('first').get()).data();
  const responses = await Promise.all([owner.call('shareSavingsGoal', {goalId, walletId: sharedId}),
    owner.call('shareSavingsGoal', {goalId, walletId: sharedId})]);
  assert.deepEqual(responses.map(x => x.status), [200, 200]);
  assert.deepEqual(responses.map(x => x.body.result.idempotent).sort(), [false, true]);
  const sharedGoal = (await goal.get()).data();
  assert.equal(sharedGoal.walletId, sharedId);
  assert.equal(sharedGoal.savedAmount, 10);
  assert.equal(sharedGoal.createdByUserId, owner.uid);
  assert.deepEqual((await goal.collection('movements').doc('first').get()).data(), originalMovement);
  await goal.update({internalNote: 'not-client-data'});
  await goal.collection('movements').doc('first').update({internalNote: 'not-client-data'});
  const detail = await member.call('getSavingsGoal', {goalId});
  assert.equal(detail.status, 200);
  assert.equal(Object.hasOwn(detail.body.result.goal, 'internalNote'), false);
  const history = await member.call('getSavingsGoalMovements', {goalId});
  assert.equal(history.body.result.movements.length, 1);
  assert.equal(Object.hasOwn(history.body.result.movements[0], 'internalNote'), false);
  await denied(outsider, 'getSavingsGoalMovements', {goalId}, 'goal_access_denied');
  const memberMovement = {goalId, walletId: `${member.uid}-solo`, operationId: 'member-move',
    amount: 5, movementType: 'contribution'};
  assert.equal((await member.call('moveSavingsGoalMoney', memberMovement)).status, 200);
  const withdrawal = {goalId, walletId: soloId, operationId: 'owner-withdrawal',
    amount: 3, movementType: 'withdrawal'};
  assert.equal((await owner.call('moveSavingsGoalMoney', withdrawal)).status, 200);
  assert.equal((await owner.call('moveSavingsGoalMoney', withdrawal)).body.result.idempotent, true);
  await denied(owner, 'moveSavingsGoalMoney', {...withdrawal, amount: 4}, 'goal_movement_operation_conflict');
  await shared.update({memberIds: [owner.uid]});
  await denied(member, 'getSavingsGoal', {goalId}, 'goal_access_denied');
  await denied(member, 'getSavingsGoalMovements', {goalId}, 'goal_access_denied');
  await denied(member, 'moveSavingsGoalMoney', {...memberMovement, operationId: 'after-removal'}, 'goal_access_denied');
  assert.deepEqual((await owner.call('getSavingsGoal', {goalId})).body.result.goal.memberIds, [owner.uid]);
  assert.equal((await goal.get()).data().savedAmount, 12);
  assert.equal((await goal.collection('movements').get()).size, 3);
  assert.equal((await solo.get()).data().balance, 73);
});

test('GOAL-01: metadata, archive, reset marker and financial state remain server-controlled', async () => {
  const [owner, outsider] = await Promise.all([actor(), actor()]);
  const walletId = `${owner.uid}-wallet`, goalId = `${owner.uid}-goal`;
  const wallet = db.doc(`wallets/${walletId}`), goal = db.doc(`savingsGoals/${goalId}`);
  await wallet.set({type: 'individual', ownerId: owner.uid, memberIds: [owner.uid], balance: 50});
  const create = {goalId, walletId, name: 'Teste', targetAmount: 20, category: 'others'};
  assert.equal((await owner.call('createSavingsGoal', create)).status, 200);
  await denied(owner, 'createSavingsGoal', create, 'goal_already_exists');
  await denied(outsider, 'updateSavingsGoalMetadata', {goalId, name: 'Ataque', targetAmount: 25}, 'goal_access_denied');
  const update = {goalId, name: 'Nova meta', targetAmount: 25, savedAmount: 999};
  assert.equal((await owner.call('updateSavingsGoalMetadata', update)).status, 200);
  assert.equal((await goal.get()).data().savedAmount, 0);
  const reset = db.doc(`personalFinancialResets/${owner.uid}`);
  await reset.set({status: 'running'});
  await denied(owner, 'updateSavingsGoalMetadata', update, 'personal_financial_reset_in_progress');
  await denied(owner, 'archiveSavingsGoal', {goalId}, 'personal_financial_reset_in_progress');
  await denied(owner, 'moveSavingsGoalMoney', {goalId, walletId, operationId: 'reset-move',
    amount: 1, movementType: 'contribution'}, 'personal_financial_reset_in_progress');
  assert.equal((await goal.get()).data().name, 'Nova meta');
  assert.equal((await wallet.get()).data().balance, 50);
  await reset.update({status: 'completed'});
  assert.equal((await owner.call('archiveSavingsGoal', {goalId})).status, 200);
  assert.equal((await owner.call('archiveSavingsGoal', {goalId})).body.result.idempotent, true);
  assert.equal((await goal.get()).data().status, 'archived');
});

test('GOAL-01: response discarded after commit replays one movement without a second financial effect', async () => {
  const owner = await actor();
  const walletId = `${owner.uid}-response-loss-wallet`;
  const goalId = `${owner.uid}-response-loss-goal`;
  const wallet = db.doc(`wallets/${walletId}`);
  const goal = db.doc(`savingsGoals/${goalId}`);
  await wallet.set({type: 'individual', ownerId: owner.uid,
    memberIds: [owner.uid], balance: 100});
  const creation = await owner.call('createSavingsGoal', {
    goalId, walletId, name: 'Reserva', targetAmount: 60, category: 'others',
  });
  assert.equal(creation.status, 200, JSON.stringify(creation.body));
  const payload = {goalId, walletId, operationId: 'stable-response-loss-command',
    amount: 12.34, movementType: 'contribution',
    occurredAt: '2026-12-11T12:00:00.000Z'};
  // The transport receives the backend response, but the caller discards it.
  // This isolates an unknown outcome strictly after the commit, without a
  // timing-dependent network abort that might cancel the request beforehand.
  async function loseResponseAfterCommit() {
    const response = await owner.call('moveSavingsGoalMoney', payload);
    assert.equal(response.status, 200, JSON.stringify(response.body));
    throw new Error('synthetic_response_lost_after_commit');
  }
  await assert.rejects(loseResponseAfterCommit(), /synthetic_response_lost_after_commit/);
  const movement = goal.collection('movements').doc(payload.operationId);
  const original = (await movement.get()).data();
  assert.equal(original.amount, 12.34);
  assert.equal(original.createdByUserId, owner.uid);
  assert.equal((await goal.get()).data().savedAmount, 12.34);
  assert.equal((await wallet.get()).data().balance, 87.66);
  const replay = await owner.call('moveSavingsGoalMoney', payload);
  assert.equal(replay.status, 200, JSON.stringify(replay.body));
  assert.equal(replay.body.result.idempotent, true);
  await denied(owner, 'moveSavingsGoalMoney', {...payload, amount: 12.35},
    'goal_movement_operation_conflict');
  assert.equal((await goal.collection('movements').get()).size, 1);
  assert.deepEqual((await movement.get()).data(), original);
  assert.equal((await goal.get()).data().savedAmount, 12.34);
  assert.equal((await wallet.get()).data().balance, 87.66);
});
