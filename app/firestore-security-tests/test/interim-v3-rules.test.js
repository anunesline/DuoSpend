// INTERIM v3 (firestore.rules.interim-v3), emulator only. Same as v2 except
// that a member removed from a household (households/{scopeId} closed by the
// backend) loses access to that household's data; remaining wallet members
// keep it. Without a households document the v2 behaviour is unchanged.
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
const v2Path = path.join(appRoot, 'firestore.rules.interim-v2');
const v3Path = path.join(appRoot, 'firestore.rules.interim-v3');
const scope = 'household:alice|bob';
const editable = ['household_tasks', 'household_routines', 'household_lists', 'household_list_items'];
const appendOnly = ['household_list_purchase_events', 'household_task_events'];
let env;

before(async () => {
  assert.equal(process.env.FIRESTORE_EMULATOR_HOST, `${firestoreHost}:${firestorePort}`);
  env = await initializeTestEnvironment({
    projectId: 'demo-orbit-interim-v3',
    firestore: {host: firestoreHost, port: firestorePort, rules: fs.readFileSync(v3Path, 'utf8')},
  });
});
after(async () => { if (env) { await env.clearFirestore(); await env.cleanup(); } });

// household: undefined (no document, installed app), 'active' or 'closed'.
async function seed({walletMembers = ['alice', 'bob'], household} = {}) {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (context) => {
    const db = context.firestore();
    await setDoc(doc(db, 'wallets/w-home'), {id: 'w-home', type: 'shared', ownerId: 'alice', memberIds: walletMembers});
    if (household) {
      await setDoc(doc(db, `households/${scope}`), {id: scope, walletId: 'w-home', ownerId: 'alice',
        memberIds: ['alice', 'bob'], status: household});
    }
    for (const name of [...editable, ...appendOnly]) {
      await setDoc(doc(db, `${name}/seed`), {id: 'seed', scopeId: scope, title: 'Casa'});
      await setDoc(doc(db, `${name}/solo-alice`), {id: 'solo-alice', scopeId: 'user:alice', title: 'Solo'});
    }
    await setDoc(doc(db, 'consumption_events/seed'), {id: 'seed', scopeId: scope, productId: 'p'});
  });
}
beforeEach(() => seed());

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

// Full household access check for one account (expect = allowCase/denyCase).
async function householdAccess(group, actor, uid, expect, tag) {
  const db = as(uid);
  for (const name of editable) {
    await expect(group, actor, `${name} get`, () => getDoc(doc(db, `${name}/seed`)));
    await expect(group, actor, `${name} list scopeId==casa`, () =>
      getDocs(query(collection(db, name), where('scopeId', '==', scope))));
    await expect(group, actor, `${name} create`, () =>
      setDoc(doc(db, `${name}/new-${tag}`), {id: `new-${tag}`, scopeId: scope, title: 'Novo'}));
    await expect(group, actor, `${name} update`, () => updateDoc(doc(db, `${name}/seed`), {title: `upd-${tag}`}));
    await expect(group, actor, `${name} delete`, () => deleteDoc(doc(db, `${name}/seed`)));
  }
  for (const name of appendOnly) {
    await expect(group, actor, `${name} get`, () => getDoc(doc(db, `${name}/seed`)));
    await expect(group, actor, `${name} list scopeId==casa`, () =>
      getDocs(query(collection(db, name), where('scopeId', '==', scope))));
    await expect(group, actor, `${name} create`, () =>
      setDoc(doc(db, `${name}/new-${tag}`), {id: `new-${tag}`, scopeId: scope, title: 'Novo'}));
  }
  await expect(group, actor, 'consumption_events create in casa', () =>
    setDoc(doc(db, `consumption_events/new-${tag}`), {id: `new-${tag}`, scopeId: scope, productId: 'p'}));
  await expect(group, actor, 'consumption_events update in casa', () =>
    updateDoc(doc(db, 'consumption_events/seed'), {productId: `p-${tag}`}));
  await expect(group, actor, 'consumption_events delete in casa', () => deleteDoc(doc(db, 'consumption_events/seed')));
}

test('V3-00 v3 differs from v2 only in household membership, list-item reads and shared goals', () => {
  const v2 = fs.readFileSync(v2Path, 'utf8').replace(/\r\n/g, '\n');
  const v3 = fs.readFileSync(v3Path, 'utf8').replace(/\r\n/g, '\n');
  const strip = (source) => source.split('\n').filter((line) => !line.trim().startsWith('//')).join('\n');
  const expected = strip(v2)
    .replace("&& request.auth.uid in scopeId.split(':')[1].split('[|]'))",
      "&& request.auth.uid in scopeId.split(':')[1].split('[|]')\n          && householdStillMember(scopeId))")
    .replace("    match /households/{householdId} {\n      allow read: if memberOfData(resource.data);",
      "    match /households/{householdId} {\n      allow read: if memberOfData(resource.data)\n"
      + "        && (resource.data.get('status', '') != 'closed'\n"
      + "          || walletMember(resource.data.get('walletId', '')));")
    .replace("    match /household_list_items/{docId} {\n      allow read, delete: if scopedRead();",
      "    match /household_list_items/{docId} {\n      allow read: if scopedRead() || listScopeRead();\n      allow delete: if scopedRead();")
    .replace("      allow get, update, delete: if goalMember(resource.data);", "      allow get, update, delete: if goalAccess(resource.data);")
    .replace("      allow create: if goalMember(request.resource.data);", "      allow create: if goalAccess(request.resource.data);")
    .replace("          && goalMember(get(/databases/$(database)/documents/savingsGoals/$(goalId)).data);",
      "          && goalAccess(get(/databases/$(database)/documents/savingsGoals/$(goalId)).data);");
  const withoutHelper = strip(v3)
    .replace(/    function householdStillMember\(scopeId\) \{[\s\S]*?\n    \}\n/, '')
    .replace(/    function listScopeRead\(\) \{[\s\S]*?\n    \}\n/, '')
    .replace(/    function goalAccess\(data\) \{[\s\S]*?\n    \}\n/, '');
  assert.equal(withoutHelper, expected);
});

test('V3-01 removed member loses every access to the household data', async () => {
  await seed({walletMembers: ['alice'], household: 'closed'});
  await householdAccess('V3-01', 'bob (removido)', 'bob', denyCase, 'bob');
  const bob = as('bob');
  await denyCase('V3-01', 'bob (removido)', 'households doc get', () => getDoc(doc(bob, `households/${scope}`)));
});

test('V3-02 remaining member keeps full access after the removal', async () => {
  await seed({walletMembers: ['alice'], household: 'closed'});
  await householdAccess('V3-02', 'alice (continua)', 'alice', allowCase, 'alice');
  const alice = as('alice');
  await allowCase('V3-02', 'alice (continua)', 'households doc get', () => getDoc(doc(alice, `households/${scope}`)));
});

test('V3-03 active household: both members work, a third account does not', async () => {
  await seed({household: 'active'});
  await householdAccess('V3-03', 'alice', 'alice', allowCase, 'alice');
  await seed({household: 'active'});
  await householdAccess('V3-03', 'bob', 'bob', allowCase, 'bob');
  await seed({household: 'active'});
  await householdAccess('V3-03', 'mallory (terceiro)', 'mallory', denyCase, 'mallory');
});

test('V3-04 no households document (installed app): unchanged from v2', async () => {
  await householdAccess('V3-04', 'alice', 'alice', allowCase, 'alice');
  await seed();
  await householdAccess('V3-04', 'bob', 'bob', allowCase, 'bob');
  await seed();
  await householdAccess('V3-04', 'mallory (terceiro)', 'mallory', denyCase, 'mallory');
});

test('V3-05 member re-invited after removal regains access', async () => {
  await seed({walletMembers: ['alice', 'bob'], household: 'active'});
  await allowCase('V3-05', 'bob (reconvidado)', 'household_routines list', () =>
    getDocs(query(collection(as('bob'), 'household_routines'), where('scopeId', '==', scope))));
});

test('V3-06 Solo is not affected, before or after a removal', async () => {
  for (const state of [undefined, 'closed']) {
    await seed({walletMembers: state ? ['alice'] : ['alice', 'bob'], household: state});
    const label = state ? 'após remoção' : 'sem casa';
    const alice = as('alice');
    const bob = as('bob');
    for (const name of editable) {
      await allowCase('V3-06', `alice (${label})`, `${name} Solo list`, () =>
        getDocs(query(collection(alice, name), where('scopeId', '==', 'user:alice'))));
      await allowCase('V3-06', `alice (${label})`, `${name} Solo update`, () =>
        updateDoc(doc(alice, `${name}/solo-alice`), {title: 'Solo 2'}));
      await denyCase('V3-06', `bob (${label})`, `${name} Alice Solo list`, () =>
        getDocs(query(collection(bob, name), where('scopeId', '==', 'user:alice'))));
    }
    await allowCase('V3-06', `bob (${label})`, 'own Solo routine create', () =>
      setDoc(doc(bob, 'household_routines/solo-bob'), {id: 'solo-bob', scopeId: 'user:bob', title: 'Solo'}));
  }
});

test('V3-07 Nós (shared wallet) data is not affected by the household change', async () => {
  await seed({household: 'active'});
  const alice = as('alice');
  const bob = as('bob');
  await allowCase('V3-07', 'bob', 'wallet get', () => getDoc(doc(bob, 'wallets/w-home')));
  await allowCase('V3-07', 'bob', 'shared transaction create', () =>
    setDoc(doc(bob, 'wallets/w-home/transactions/t1'), {id: 't1', value: 10}));
  await allowCase('V3-07', 'alice', 'shared transactions list', () => getDocs(collection(alice, 'wallets/w-home/transactions')));
  await seed({walletMembers: ['alice'], household: 'closed'});
  await denyCase('V3-07', 'bob (removido)', 'wallet get', () => getDoc(doc(as('bob'), 'wallets/w-home')));
  await allowCase('V3-07', 'alice (continua)', 'wallet get', () => getDoc(doc(as('alice'), 'wallets/w-home')));
});

// The installed app (006f8aa0) loads a list's items with where('listId', '==', id) only.
test('V3-08 list items load by listId for members of the list scope, nobody else', async () => {
  for (const state of [undefined, 'active', 'closed']) {
    await seed({walletMembers: state === 'closed' ? ['alice'] : ['alice', 'bob'], household: state});
    await env.withSecurityRulesDisabled(async (context) => {
      const db = context.firestore();
      await setDoc(doc(db, 'household_lists/l-casa'), {id: 'l-casa', scopeId: scope, name: 'Mercado'});
      await setDoc(doc(db, 'household_lists/l-solo'), {id: 'l-solo', scopeId: 'user:alice', name: 'Solo'});
      for (let i = 1; i <= 4; i++) {
        await setDoc(doc(db, `household_list_items/casa-${i}`), {id: `casa-${i}`, listId: 'l-casa', scopeId: scope, displayName: `Item ${i}`});
        await setDoc(doc(db, `household_list_items/solo-${i}`), {id: `solo-${i}`, listId: 'l-solo', scopeId: 'user:alice', displayName: `Solo ${i}`});
      }
      await setDoc(doc(db, 'household_list_items/orphan'), {id: 'orphan', listId: 'missing', scopeId: 'user:alice', displayName: 'Sem lista'});
    });
    const label = state ?? 'sem casa';
    const byList = (db, listId) => getDocs(query(collection(db, 'household_list_items'), where('listId', '==', listId)));
    const alice = as('alice');
    await allowCase('V3-08', `alice (${label})`, 'Solo list items by listId', async () => {
      const snap = await byList(alice, 'l-solo'); assert.equal(snap.size, 4); return snap;
    });
    await allowCase('V3-08', `alice (${label})`, 'casa list items by listId', async () => {
      const snap = await byList(alice, 'l-casa'); assert.equal(snap.size, 4); return snap;
    });
    await allowCase('V3-08', `alice (${label})`, 'own item by listId of a missing list (scope query still works)', () =>
      getDocs(query(collection(alice, 'household_list_items'), where('scopeId', '==', 'user:alice'), where('listId', '==', 'missing'))));
    const bob = as('bob');
    if (state === 'closed') {
      await denyCase('V3-08', 'bob (removido)', 'casa list items by listId', () => byList(bob, 'l-casa'));
      await denyCase('V3-08', 'bob (removido)', 'casa item get', () => getDoc(doc(bob, 'household_list_items/casa-1')));
    } else {
      await allowCase('V3-08', `bob (${label})`, 'casa list items by listId', async () => {
        const snap = await byList(bob, 'l-casa'); assert.equal(snap.size, 4); return snap;
      });
    }
    await denyCase('V3-08', `bob (${label})`, 'Alice Solo items by listId', () => byList(bob, 'l-solo'));
    const mallory = as('mallory');
    await denyCase('V3-08', 'mallory (terceiro)', 'casa items by listId', () => byList(mallory, 'l-casa'));
    await denyCase('V3-08', 'mallory (terceiro)', 'Alice Solo items by listId', () => byList(mallory, 'l-solo'));
    await denyCase('V3-08', 'mallory (terceiro)', 'items of a missing list', () => byList(mallory, 'missing'));
    await denyCase('V3-08', 'mallory (terceiro)', 'whole items collection', () => getDocs(collection(mallory, 'household_list_items')));
    await denyCase('V3-08', 'mallory (terceiro)', 'casa item get', () => getDoc(doc(mallory, 'household_list_items/casa-1')));
    // Writes are unchanged: still by the item's own scope.
    await denyCase('V3-08', 'mallory (terceiro)', 'update casa item', () => updateDoc(doc(mallory, 'household_list_items/casa-1'), {displayName: 'X'}));
    await denyCase('V3-08', 'mallory (terceiro)', 'delete casa item', () => deleteDoc(doc(mallory, 'household_list_items/casa-1')));
    await allowCase('V3-08', `alice (${label})`, 'edit Solo item', () => updateDoc(doc(alice, 'household_list_items/solo-1'), {displayName: 'Editado'}));
    await allowCase('V3-08', `alice (${label})`, 'delete Solo item', () => deleteDoc(doc(alice, 'household_list_items/solo-2')));
  }
});

// Savings goals (installed app: savingsGoals/{id} with walletId, memberIds,
// createdByUserId; movements subcollection; Solo goals use walletId 'principal').
test('V3-09 removed member loses the shared goals; remaining member and Solo goals keep working', async () => {
  const seedGoals = async (walletMembers) => {
    await seed({walletMembers, household: walletMembers.length === 1 ? 'closed' : 'active'});
    await env.withSecurityRulesDisabled(async (context) => {
      const db = context.firestore();
      await setDoc(doc(db, 'savingsGoals/g-casa'), {id: 'g-casa', walletId: 'w-home', memberIds: ['alice', 'bob'], createdByUserId: 'bob', name: 'Viagem', savedAmount: 10});
      await setDoc(doc(db, 'savingsGoals/g-casa/movements/m1'), {id: 'm1', amount: 10});
      await setDoc(doc(db, 'savingsGoals/g-solo'), {id: 'g-solo', walletId: 'principal', memberIds: ['alice'], createdByUserId: 'alice', name: 'Reserva', savedAmount: 5});
      await setDoc(doc(db, 'savingsGoals/g-solo/movements/m1'), {id: 'm1', amount: 5});
    });
  };
  const byMember = (db, uid) => getDocs(query(collection(db, 'savingsGoals'), where('memberIds', 'array-contains', uid)));
  // Before the removal: both members use the shared goal.
  await seedGoals(['alice', 'bob']);
  for (const uid of ['alice', 'bob']) {
    const db = as(uid);
    await allowCase('V3-09', `${uid} (antes)`, 'get shared goal', () => getDoc(doc(db, 'savingsGoals/g-casa')));
    await allowCase('V3-09', `${uid} (antes)`, 'list goals by memberIds', () => byMember(db, uid));
    await allowCase('V3-09', `${uid} (antes)`, 'contribute (update shared goal)', () => updateDoc(doc(db, 'savingsGoals/g-casa'), {savedAmount: 20}));
    await allowCase('V3-09', `${uid} (antes)`, 'read movements', () => getDocs(collection(db, 'savingsGoals/g-casa/movements')));
    await allowCase('V3-09', `${uid} (antes)`, 'add movement', () => setDoc(doc(db, `savingsGoals/g-casa/movements/${uid}`), {id: uid, amount: 1}));
  }
  await allowCase('V3-09', 'bob (antes)', 'create shared goal', () =>
    setDoc(doc(as('bob'), 'savingsGoals/g-new'), {id: 'g-new', walletId: 'w-home', memberIds: ['alice', 'bob'], createdByUserId: 'bob', name: 'Nova'}));
  // After the removal (wallet without bob, household closed).
  await seedGoals(['alice']);
  const bob = as('bob');
  const t = 'bob (removido)';
  await denyCase('V3-09', t, 'get shared goal (he created it)', () => getDoc(doc(bob, 'savingsGoals/g-casa')));
  await denyCase('V3-09', t, 'update shared goal', () => updateDoc(doc(bob, 'savingsGoals/g-casa'), {savedAmount: 0}));
  await denyCase('V3-09', t, 'delete shared goal', () => deleteDoc(doc(bob, 'savingsGoals/g-casa')));
  await denyCase('V3-09', t, 'read movements', () => getDocs(collection(bob, 'savingsGoals/g-casa/movements')));
  await denyCase('V3-09', t, 'get movement', () => getDoc(doc(bob, 'savingsGoals/g-casa/movements/m1')));
  await denyCase('V3-09', t, 'add movement', () => setDoc(doc(bob, 'savingsGoals/g-casa/movements/x'), {id: 'x', amount: 1}));
  await denyCase('V3-09', t, 'delete movement', () => deleteDoc(doc(bob, 'savingsGoals/g-casa/movements/m1')));
  await denyCase('V3-09', t, 'create goal in the old wallet', () =>
    setDoc(doc(bob, 'savingsGoals/g-bob'), {id: 'g-bob', walletId: 'w-home', memberIds: ['bob'], createdByUserId: 'bob', name: 'X'}));
  await denyCase('V3-09', t, 'get Alice Solo goal', () => getDoc(doc(bob, 'savingsGoals/g-solo')));
  // Known limit: the installed app lists goals with memberIds array-contains;
  // a query rule cannot check the wallet without breaking that query for
  // everyone, so the list still returns the goal while memberIds keeps bob.
  await allowCase('V3-09', `${t} [limite conhecido]`, 'list goals by memberIds still returns the shared goal', async () => {
    const snap = await byMember(bob, 'bob'); assert.equal(snap.size, 1); return snap;
  });
  const alice = as('alice');
  await allowCase('V3-09', 'alice (continua)', 'get shared goal', () => getDoc(doc(alice, 'savingsGoals/g-casa')));
  await allowCase('V3-09', 'alice (continua)', 'list goals by memberIds', () => byMember(alice, 'alice'));
  await allowCase('V3-09', 'alice (continua)', 'contribute (update shared goal)', () => updateDoc(doc(alice, 'savingsGoals/g-casa'), {savedAmount: 30}));
  await allowCase('V3-09', 'alice (continua)', 'read movements', () => getDocs(collection(alice, 'savingsGoals/g-casa/movements')));
  await allowCase('V3-09', 'alice (continua)', 'add movement', () => setDoc(doc(alice, 'savingsGoals/g-casa/movements/a2'), {id: 'a2', amount: 1}));
  // Solo goals unchanged.
  await allowCase('V3-09', 'alice (Solo)', 'get Solo goal', () => getDoc(doc(alice, 'savingsGoals/g-solo')));
  await allowCase('V3-09', 'alice (Solo)', 'update Solo goal', () => updateDoc(doc(alice, 'savingsGoals/g-solo'), {savedAmount: 6}));
  await allowCase('V3-09', 'alice (Solo)', 'Solo movements', () => getDocs(collection(alice, 'savingsGoals/g-solo/movements')));
  await allowCase('V3-09', 'alice (Solo)', 'create Solo goal', () =>
    setDoc(doc(alice, 'savingsGoals/g-solo2'), {id: 'g-solo2', walletId: 'principal', memberIds: ['alice'], createdByUserId: 'alice', name: 'Solo 2'}));
  await allowCase('V3-09', 'alice (Solo)', 'delete Solo goal', () => deleteDoc(doc(alice, 'savingsGoals/g-solo2')));
  const mallory = as('mallory');
  await denyCase('V3-09', 'mallory (terceiro)', 'get Solo goal', () => getDoc(doc(mallory, 'savingsGoals/g-solo')));
  await denyCase('V3-09', 'mallory (terceiro)', 'get shared goal', () => getDoc(doc(mallory, 'savingsGoals/g-casa')));
  await denyCase('V3-09', 'mallory (terceiro)', 'list goals of Alice', () => byMember(mallory, 'alice'));
});
