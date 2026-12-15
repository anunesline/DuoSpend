import test, { after, before } from 'node:test';
import { doc, getDoc, setDoc } from 'firebase/firestore';
import { assertFails, assertSucceeds } from '@firebase/rules-unit-testing';
import {
  assertCandidateRulesConfiguration,
  createCandidateTestEnvironment,
} from './proposed-rules-environment.js';

let env;

before(async () => {
  assertCandidateRulesConfiguration();
  env = await createCandidateTestEnvironment();
  await env.clearFirestore();
});

after(async () => {
  if (env) {
    await env.clearFirestore();
    await env.cleanup();
  }
});

test('SEC-ENV-01 loads only the candidate rules in the isolated demo project', () => {
  assertCandidateRulesConfiguration();
});

test('T-G02 unauthenticated clients cannot read private profiles', async () => {
  const db = env.unauthenticatedContext().firestore();
  await assertFails(getDoc(doc(db, 'users/alice')));
});

test('T-G01/T-G03 profile owner reads own profile and another user cannot', async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    await setDoc(doc(context.firestore(), 'users/alice'), {
      displayName: 'Alice',
      email: 'alice@example.test',
    });
  });
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  await assertSucceeds(getDoc(doc(alice, 'users/alice')));
  await assertFails(getDoc(doc(bob, 'users/alice')));
});

test('T-F02 direct client writes to financial operations remain denied', async () => {
  const alice = env.authenticatedContext('alice').firestore();
  await assertFails(setDoc(doc(alice, 'financialOperations/op-1'), {
    actorId: 'alice',
    amountCents: 100,
  }));
});
