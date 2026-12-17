// INTERIM v2 (firestore.rules.interim-v2), emulator only. Same as
// firestore.rules.interim except that legacy consumer profiles with walletId
// 'principal' (no owner; the id is the same for every user) are closed.
import test, { after, before, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { collection, deleteDoc, doc, getDoc, getDocs, query, setDoc, updateDoc, where } from 'firebase/firestore';
import { assertFails, assertSucceeds, initializeTestEnvironment } from '@firebase/rules-unit-testing';
import { firestoreHost, firestorePort } from './proposed-rules-environment.js';

const here = path.dirname(fileURLToPath(import.meta.url));
const appRoot = path.resolve(here, '..', '..');
const interimPath = path.join(appRoot, 'firestore.rules.interim');
const v2Path = path.join(appRoot, 'firestore.rules.interim-v2');
// ORBIT_INTERIM_V2_RULES runs the V2-01..03 cases against a later variant
// (e.g. firestore.rules.interim-v3); V2-00 always checks the v2 file itself.
const rulesUnderTest = path.join(appRoot, process.env.ORBIT_INTERIM_V2_RULES ?? 'firestore.rules.interim-v2');
let env;

before(async () => {
  assert.equal(process.env.FIRESTORE_EMULATOR_HOST, `${firestoreHost}:${firestorePort}`);
  env = await initializeTestEnvironment({
    projectId: 'demo-orbit-interim-v2',
    firestore: {host: firestoreHost, port: firestorePort, rules: fs.readFileSync(rulesUnderTest, 'utf8')},
  });
});
beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (context) => {
    const db = context.firestore();
    await setDoc(doc(db, 'wallets/w-home'), {id: 'w-home', type: 'shared', ownerId: 'alice', memberIds: ['alice', 'bob']});
    await setDoc(doc(db, 'consumers/principal_owner'), {id: 'principal_owner', walletId: 'principal', name: 'Eu'});
    await setDoc(doc(db, 'consumers/w-home_owner'), {id: 'w-home_owner', walletId: 'w-home', name: 'Casa'});
    await setDoc(doc(db, 'users/alice/transactions/seed'), {id: 'seed', value: 1});
  });
});
after(async () => { if (env) { await env.clearFirestore(); await env.cleanup(); } });

const as = (uid) => env.authenticatedContext(uid, {email: `${uid}@example.test`}).firestore();
function log(group, actor, name, expected, result) {
  console.log(`EVIDENCE|${group}|${actor}|${name}|${expected}|${result}`);
}
async function allowCase(group, actor, name, run) {
  try { await assertSucceeds(run()); } catch (error) { log(group, actor, name, 'ALLOW', 'DENIED'); throw error; }
  log(group, actor, name, 'ALLOW', 'ALLOWED');
}
async function denyCase(group, actor, name, run) {
  try { await assertFails(run()); } catch (error) { log(group, actor, name, 'DENY', 'ALLOWED'); throw error; }
  log(group, actor, name, 'DENY', 'DENIED');
}

test('V2-00 v2 differs from firestore.rules.interim only in the consumers access', () => {
  const normalize = (source) => source.split(/\r?\n/)
    .filter((line) => !line.trim().startsWith('//'))
    .map((line) => line
      .replace("(walletId == 'principal' || walletMember(walletId))", "walletId != 'principal' && walletMember(walletId)")
      .replace("(resource.data.walletId == 'principal' || walletMember(resource.data.walletId))",
        "resource.data.walletId != 'principal' && walletMember(resource.data.walletId)"))
    .join('\n');
  assert.equal(normalize(fs.readFileSync(interimPath, 'utf8')), normalize(fs.readFileSync(v2Path, 'utf8')));
});

test('V2-01 legacy "principal" consumers are closed to every client', async () => {
  for (const [actor, uid] of [['alice', 'alice'], ['mallory (terceiro)', 'mallory']]) {
    const db = as(uid);
    await denyCase('V2', actor, 'read principal_owner', () => getDoc(doc(db, 'consumers/principal_owner')));
    await denyCase('V2', actor, 'list walletId == principal', () =>
      getDocs(query(collection(db, 'consumers'), where('walletId', '==', 'principal'))));
    await denyCase('V2', actor, 'create principal consumer', () =>
      setDoc(doc(db, `consumers/principal_${uid}`), {id: `principal_${uid}`, walletId: 'principal', name: 'X'}));
    await denyCase('V2', actor, 'update principal_owner', () => updateDoc(doc(db, 'consumers/principal_owner'), {name: 'Y'}));
    await denyCase('V2', actor, 'delete principal_owner', () => deleteDoc(doc(db, 'consumers/principal_owner')));
  }
});

test('V2-02 consumers of a shared wallet still work for members only', async () => {
  const alice = as('alice');
  const bob = as('bob');
  const mallory = as('mallory');
  await allowCase('V2', 'alice', 'list w-home consumers', () =>
    getDocs(query(collection(alice, 'consumers'), where('walletId', '==', 'w-home'))));
  await allowCase('V2', 'bob (parceiro)', 'create w-home consumer', () =>
    setDoc(doc(bob, 'consumers/w-home_kid'), {id: 'w-home_kid', walletId: 'w-home', name: 'Filho'}));
  await allowCase('V2', 'alice', 'update w-home consumer', () => updateDoc(doc(alice, 'consumers/w-home_owner'), {name: 'Nós'}));
  await denyCase('V2', 'mallory (terceiro)', 'list w-home consumers', () =>
    getDocs(query(collection(mallory, 'consumers'), where('walletId', '==', 'w-home'))));
  await denyCase('V2', 'mallory (terceiro)', 'delete w-home consumer', () => deleteDoc(doc(mallory, 'consumers/w-home_owner')));
  // Unrelated paths keep the interim behaviour.
  await allowCase('V2', 'alice', 'own transaction', () => setDoc(doc(alice, 'users/alice/transactions/t1'), {value: 2}));
  await denyCase('V2', 'mallory (terceiro)', 'read Alice transactions', () => getDocs(collection(mallory, 'users/alice/transactions')));
});

test('V2-03 another account cannot read, list, change or delete consumer profiles', async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    await setDoc(doc(context.firestore(), 'users/alice/consumers/solo:alice:owner'),
      {id: 'solo:alice:owner', walletId: 'solo', name: 'Eu'});
  });
  const alice = as('alice');
  const mallory = as('mallory');
  const t = 'mallory (terceiro)';
  // (a) consumers of a shared wallet Mallory does not belong to.
  await denyCase('V2-03', t, 'get shared-wallet consumer', () => getDoc(doc(mallory, 'consumers/w-home_owner')));
  await denyCase('V2-03', t, 'list shared-wallet consumers', () =>
    getDocs(query(collection(mallory, 'consumers'), where('walletId', '==', 'w-home'))));
  await denyCase('V2-03', t, 'list whole consumers collection', () => getDocs(collection(mallory, 'consumers')));
  await denyCase('V2-03', t, 'update shared-wallet consumer', () => updateDoc(doc(mallory, 'consumers/w-home_owner'), {name: 'X'}));
  await denyCase('V2-03', t, 'move consumer to own wallet', () => updateDoc(doc(mallory, 'consumers/w-home_owner'), {walletId: 'principal'}));
  await denyCase('V2-03', t, 'delete shared-wallet consumer', () => deleteDoc(doc(mallory, 'consumers/w-home_owner')));
  await denyCase('V2-03', t, 'create consumer inside the shared wallet', () =>
    setDoc(doc(mallory, 'consumers/w-home_fake'), {id: 'w-home_fake', walletId: 'w-home', name: 'Falso'}));
  // (b) legacy 'principal' consumer.
  await denyCase('V2-03', t, 'get principal consumer', () => getDoc(doc(mallory, 'consumers/principal_owner')));
  await denyCase('V2-03', t, 'delete principal consumer', () => deleteDoc(doc(mallory, 'consumers/principal_owner')));
  // (c) per-user consumers written by the current app (users/{uid}/consumers).
  await denyCase('V2-03', t, 'get Alice per-user consumer', () => getDoc(doc(mallory, 'users/alice/consumers/solo:alice:owner')));
  await denyCase('V2-03', t, 'list Alice per-user consumers', () => getDocs(collection(mallory, 'users/alice/consumers')));
  await denyCase('V2-03', t, 'update Alice per-user consumer', () =>
    updateDoc(doc(mallory, 'users/alice/consumers/solo:alice:owner'), {name: 'X'}));
  await denyCase('V2-03', t, 'delete Alice per-user consumer', () => deleteDoc(doc(mallory, 'users/alice/consumers/solo:alice:owner')));
  await denyCase('V2-03', t, 'create into Alice per-user consumers', () =>
    setDoc(doc(mallory, 'users/alice/consumers/x'), {id: 'x', name: 'X'}));
  // The owner keeps full access to her own per-user profiles.
  await allowCase('V2-03', 'alice', 'list own per-user consumers', () => getDocs(collection(alice, 'users/alice/consumers')));
  await allowCase('V2-03', 'alice', 'update own per-user consumer', () =>
    updateDoc(doc(alice, 'users/alice/consumers/solo:alice:owner'), {name: 'Eu mesma'}));
  await allowCase('V2-03', 'alice', 'delete own per-user consumer', () => deleteDoc(doc(alice, 'users/alice/consumers/solo:alice:owner')));
});
