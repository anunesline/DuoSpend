'use strict';

const assert = require('node:assert/strict');

function resetStep(user, commandId) {
  assert.equal(process.env.GCLOUD_PROJECT, 'demo-orbit-security');
  assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
  return async () => {
    const r = await fetch('http://127.0.0.1:5001/demo-orbit-security/us-central1/stepPersonalResetPilot', {
      method: 'POST', headers: {'Content-Type': 'application/json', Authorization: `Bearer ${user.idToken}`},
      body: JSON.stringify({data: {commandId, version: 'solo-tasks-routines-empty-lists-v3'}}),
      signal: AbortSignal.timeout(38000),
    });
    const body = await r.json();
    assert.equal(r.status, 200, JSON.stringify(body));
    return body.result;
  };
}

async function exerciseFinancialResetOrder({db, user, order, perform, verify, operation}) {
  const step = resetStep(user, `${operation}-${order}`);
  const task = db.doc(`household_tasks/${user.uid}-${operation}-keep`);
  await task.create({id: task.id, scope: 'personal', scopeId: `user:${user.uid}`, title: 'Keep'});
  let reset, outcome;
  if (order === 'finance-first') {
    outcome = await perform();
    reset = await step();
  } else if (order === 'reset-first') {
    reset = await step();
    outcome = await perform();
  } else {
    [reset, outcome] = await Promise.all([step(), perform()]);
  }
  assert.equal(reset.status, 'preflight');
  const applied = outcome.http === 200;
  if (order === 'finance-first') assert.equal(applied, true, JSON.stringify(outcome));
  if (order === 'reset-first') assert.equal(applied, false, JSON.stringify(outcome));
  if (!applied) assert.equal(outcome.body.error?.message, 'personal_financial_reset_in_progress');
  await verify(applied);
  const rejected = await step();
  assert.equal(rejected.status, 'rejected');
  assert.equal(rejected.cursor, 0);
  assert.equal((await task.get()).exists, true);
  const replay = await perform();
  assert.equal(replay.http, 200, JSON.stringify(replay));
  assert.equal(replay.body.result.idempotent, applied);
  await verify(true);
}

module.exports = {exerciseFinancialResetOrder};
