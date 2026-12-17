// INTERIM ownership rules (firestore.rules.interim), emulator only, never
// deployed by these tests. (I1) flows of the installed app (code at 006f8aa0)
// keep working, (I2) a third user is denied, (I3) the shared-wallet partner
// keeps access, (I4) shapes written by the current app are also accepted.
import test, { after, before, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  arrayUnion, collection, deleteDoc, doc, getDoc, getDocs, query, runTransaction, setDoc,
  updateDoc, where, writeBatch,
} from 'firebase/firestore';
import { assertFails, assertSucceeds, initializeTestEnvironment } from '@firebase/rules-unit-testing';
import { firestoreHost, firestorePort } from './proposed-rules-environment.js';

const here = path.dirname(fileURLToPath(import.meta.url));
// ORBIT_INTERIM_RULES lets the same cases run against a variant (e.g. interim-v2).
const interimPath = path.resolve(here, '..', '..', process.env.ORBIT_INTERIM_RULES ?? 'firestore.rules.interim');
let env;

before(async () => {
  assert.equal(process.env.FIRESTORE_EMULATOR_HOST, `${firestoreHost}:${firestorePort}`);
  env = await initializeTestEnvironment({
    projectId: 'demo-orbit-interim',
    firestore: {host: firestoreHost, port: firestorePort, rules: fs.readFileSync(interimPath, 'utf8')},
  });
});
beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (context) => {
    const db = context.firestore();
    await setDoc(doc(db, 'users/alice'), {id: 'alice', displayName: 'Alice', email: 'alice@example.test'});
    await setDoc(doc(db, 'users/bob'), {id: 'bob', displayName: 'Bob', email: 'bob@example.test'});
    await setDoc(doc(db, 'users/alice/transactions/seed'), {id: 'seed', value: 10, walletId: 'principal'});
    await setDoc(doc(db, 'users/alice/wallets/principal'), {id: 'principal', ownerId: 'alice', type: 'individual', balance: 0});
    await setDoc(doc(db, 'wallets/w-home'), {id: 'w-home', type: 'shared', ownerId: 'alice', memberIds: ['alice', 'bob']});
    await setDoc(doc(db, 'wallets/w-home/transactions/seed'), {id: 'seed', value: 5});
    await setDoc(doc(db, 'creditCards/c-alice'), {id: 'c-alice', ownerMemberId: 'alice', walletId: 'principal',
      name: 'Alice', lastFourDigits: '1234', sharedWithHousehold: false, isActive: true});
    await setDoc(doc(db, 'creditCards/c-shared'), {id: 'c-shared', ownerMemberId: 'alice', walletId: 'w-home',
      name: 'Casa', sharedWithHousehold: true, isActive: true});
    await setDoc(doc(db, 'savingsGoals/g-home'), {id: 'g-home', walletId: 'w-home', memberIds: ['alice', 'bob'],
      createdByUserId: 'alice', savedAmount: 0});
    await setDoc(doc(db, 'household_tasks/shared-task'), {id: 'shared-task', scopeId: 'household:alice|bob',
      scope: 'shared', title: 'Lixo', status: 'pending'});
    await setDoc(doc(db, 'partnerInvites/inv-1'), {id: 'inv-1', walletId: 'w-home', inviterUserId: 'alice',
      invitedEmail: 'carol@example.test', status: 'pending'});
  });
});
after(async () => { if (env) { await env.clearFirestore(); await env.cleanup(); } });

const as = (uid, email = `${uid}@example.test`) => env.authenticatedContext(uid, {email}).firestore();
const L0 = '2026-11-20T10:00:00.000';
// Evidence lines for the review package: EVIDENCE|group|actor|case|expected|result
async function allowCase(group, actor, name, run) {
  try { await assertSucceeds(run()); } catch (error) {
    console.log(`EVIDENCE|${group}|${actor}|${name}|ALLOW|DENIED`);
    throw new Error(`${name}: ${error.message}`);
  }
  console.log(`EVIDENCE|${group}|${actor}|${name}|ALLOW|ALLOWED`);
}
async function denyCase(group, actor, name, run) {
  try { await assertFails(run()); } catch (error) {
    console.log(`EVIDENCE|${group}|${actor}|${name}|DENY|ALLOWED`);
    throw new Error(`${name}: ${error.message}`);
  }
  console.log(`EVIDENCE|${group}|${actor}|${name}|DENY|DENIED`);
}

test('I1 installed-app flows of the owner keep working', async () => {
  const alice = as('alice');
  const i1Failures = [];
  for (const [name, run] of [
    ['own transaction', () => setDoc(doc(alice, 'users/alice/transactions/t1'), {id: 't1', value: 10, paidByMemberId: 'alice'})],
    ['own main wallet', () => setDoc(doc(alice, 'users/alice/wallets/principal'), {id: 'principal', ownerId: 'alice', balance: 5})],
    ['own purchases/products/price history/budgets', async () => {
      await setDoc(doc(alice, 'users/alice/purchases/p1'), {id: 'p1', total: 10});
      await setDoc(doc(alice, 'users/alice/products/leite'), {id: 'leite', name: 'Leite'});
      await setDoc(doc(alice, 'users/alice/products/leite/priceHistory/o1'), {price: 5});
      await setDoc(doc(alice, 'users/alice/budgets/b1'), {id: 'b1', limit: 100});
      await setDoc(doc(alice, 'users/alice/merchant_memory/m1'), {merchantId: 'm1'});
      await setDoc(doc(alice, 'users/alice/catalogCandidates/k1'), {name: 'Novo'});
    }],
    ['create shared wallet', () => setDoc(doc(alice, 'wallets/w-new'), {id: 'w-new', type: 'shared', ownerId: 'alice', memberIds: ['alice']})],
    ['list own wallets (ownerId and memberIds queries)', async () => {
      await getDocs(query(collection(alice, 'wallets'), where('ownerId', '==', 'alice')));
      await getDocs(query(collection(alice, 'wallets'), where('memberIds', 'array-contains', 'alice')));
    }],
    ['owner adds partner to member list', () => updateDoc(doc(alice, 'wallets/w-home'), {memberIds: arrayUnion('carol')})],
    ['shared wallet subcollections', async () => {
      await setDoc(doc(alice, 'wallets/w-home/transactions/t2'), {id: 't2', value: 3});
      await setDoc(doc(alice, 'wallets/w-home/settlements/s1'), {id: 's1', amount: 2});
      await setDoc(doc(alice, 'wallets/w-home/budgets/b1'), {id: 'b1'});
      await setDoc(doc(alice, 'wallets/w-home/customCategories/c1'), {id: 'c1'});
      await setDoc(doc(alice, 'wallets/w-home/resetRequests/r1'), {status: 'pending'});
      await setDoc(doc(alice, 'wallets/w-home/purchases/p1'), {id: 'p1'});
    }],
    ['card create, whole-collection list, invoices and charges', async () => {
      await setDoc(doc(alice, 'creditCards/c-new'), {id: 'c-new', ownerMemberId: 'alice', name: 'Novo'});
      await getDocs(collection(alice, 'creditCards'));
      await setDoc(doc(alice, 'creditCards/c-alice/invoices/i1'), {total: 10});
      await setDoc(doc(alice, 'creditCards/c-alice/charges/ch1'), {amount: 10});
      await updateDoc(doc(alice, 'creditCards/c-alice'), {usedLimit: 10});
    }],
    ['goal create, member query and movements', async () => {
      await setDoc(doc(alice, 'savingsGoals/g-solo'), {id: 'g-solo', walletId: 'principal', memberIds: ['alice'], createdByUserId: 'alice'});
      await getDocs(query(collection(alice, 'savingsGoals'), where('memberIds', 'array-contains', 'alice')));
      await setDoc(doc(alice, 'savingsGoals/g-home/movements/m1'), {amount: 1});
    }],
    ['financial journal by its actor (transaction read of a missing doc first)', () => runTransaction(alice, async (tx) => {
      const ref = doc(alice, 'financialOperations/op-1');
      await tx.get(ref);
      tx.set(ref, {operationType: 'transactionWalletMigration', actorUserId: 'alice'});
    })],
    ['invites: create, list sent, cancel', async () => {
      await setDoc(doc(alice, 'partnerInvites/inv-2'), {id: 'inv-2', inviterUserId: 'alice', invitedEmail: 'dan@example.test', status: 'pending'});
      await getDocs(query(collection(alice, 'partnerInvites'), where('inviterUserId', '==', 'alice')));
      await setDoc(doc(alice, 'partnerInvites/inv-1'), {status: 'cancelled'}, {merge: true});
    }],
    ['consumers by wallet (shared and legacy principal)', async () => {
      await setDoc(doc(alice, 'consumers/c1'), {id: 'c1', walletId: 'w-home', name: 'Casa'});
      await setDoc(doc(alice, 'consumers/principal_alice'), {id: 'principal_alice', walletId: 'principal', name: 'Eu'});
      await getDocs(query(collection(alice, 'consumers'), where('walletId', '==', 'w-home')));
    }],
    ['consumption events: own scope write, product-only query', async () => {
      await setDoc(doc(alice, 'consumption_events/e1'), {id: 'e1', scopeId: 'user:alice', productId: 'leite'});
      await getDocs(query(collection(alice, 'consumption_events'), where('productId', '==', 'leite')));
    }],
    ['household data: Solo, shared and legacy wallet scope', async () => {
      await setDoc(doc(alice, 'household_tasks/solo'), {id: 'solo', scopeId: 'user:alice', title: 'Solo', createdAt: L0, updatedAt: L0});
      await setDoc(doc(alice, 'household_lists/l1'), {id: 'l1', scopeId: 'household:alice|bob', name: 'Mercado'});
      await setDoc(doc(alice, 'household_list_items/i1'), {id: 'i1', listId: 'l1', scopeId: 'household:alice|bob'});
      await setDoc(doc(alice, 'household_list_purchase_events/p1'), {id: 'p1', itemId: 'i1', listId: 'l1', scopeId: 'household:alice|bob'});
      await setDoc(doc(alice, 'household_routines/r1'), {id: 'r1', scopeId: 'w-home', name: 'Legado'});
      await getDocs(query(collection(alice, 'household_tasks'), where('scopeId', '==', 'household:alice|bob')));
      await getDocs(query(collection(alice, 'household_tasks'), where('scopeId', '==', 'user:alice')));
    }],
    ['partner profile and catalog reads', async () => {
      await getDoc(doc(alice, 'users/bob'));
      await getDocs(collection(alice, 'catalogProducts'));
    }],
  ]) {
    // Run every case even after a failure so the evidence lists all of them.
    try { await allowCase('I1', 'alice (titular)', name, run); } catch (error) { i1Failures.push(error.message); }
  }
  assert.deepEqual(i1Failures, []);
});

test('I2 a third user cannot read or change other people data (the reproduced attack fails)', async () => {
  const mallory = as('mallory');
  for (const [name, run] of [
    ['read Alice transactions', () => getDocs(collection(mallory, 'users/alice/transactions'))],
    ['read one Alice transaction', () => getDoc(doc(mallory, 'users/alice/transactions/seed'))],
    ['overwrite Alice main wallet', () => setDoc(doc(mallory, 'users/alice/wallets/principal'), {balance: 999999})],
    ['list profiles', () => getDocs(collection(mallory, 'users'))],
    ['read shared wallet', () => getDoc(doc(mallory, 'wallets/w-home'))],
    ['add self to shared wallet', () => updateDoc(doc(mallory, 'wallets/w-home'), {memberIds: arrayUnion('mallory')})],
    ['take over wallet ownership', () => setDoc(doc(mallory, 'wallets/w-home'), {ownerId: 'mallory', memberIds: ['mallory']})],
    ['read shared wallet transactions', () => getDocs(collection(mallory, 'wallets/w-home/transactions'))],
    ['write shared wallet transaction', () => setDoc(doc(mallory, 'wallets/w-home/transactions/x'), {value: 1})],
    ['change Alice card', () => updateDoc(doc(mallory, 'creditCards/c-alice'), {creditLimit: 1})],
    ['delete Alice card', () => deleteDoc(doc(mallory, 'creditCards/c-alice'))],
    ['create card for Alice', () => setDoc(doc(mallory, 'creditCards/c-fake'), {ownerMemberId: 'alice'})],
    ['read Alice card invoices', () => getDocs(collection(mallory, 'creditCards/c-alice/invoices'))],
    ['read shared goal', () => getDoc(doc(mallory, 'savingsGoals/g-home'))],
    ['join shared goal', () => updateDoc(doc(mallory, 'savingsGoals/g-home'), {memberIds: ['alice', 'bob', 'mallory']})],
    ['read household tasks of the couple', () => getDocs(query(collection(mallory, 'household_tasks'),
      where('scopeId', '==', 'household:alice|bob')))],
    ['write in the couple household', () => setDoc(doc(mallory, 'household_tasks/x'), {scopeId: 'household:alice|bob'})],
    ['write in Alice Solo scope', () => setDoc(doc(mallory, 'household_lists/x'), {scopeId: 'user:alice'})],
    ['consumption event in Alice scope', () => setDoc(doc(mallory, 'consumption_events/x'), {scopeId: 'user:alice'})],
    ['journal as Alice', () => setDoc(doc(mallory, 'financialOperations/x'), {actorUserId: 'alice'})],
    ['read Alice invite', () => getDoc(doc(mallory, 'partnerInvites/inv-1'))],
    ['shared wallet consumers', () => getDocs(query(collection(mallory, 'consumers'), where('walletId', '==', 'w-home')))],
    ['reset markers', () => setDoc(doc(mallory, 'personalFinancialResets/alice'), {status: 'completed'})],
    ['write minimum version', () => setDoc(doc(mallory, 'appConfig/minimumVersion'), {minBuild: 0})],
    ['write catalog', () => setDoc(doc(mallory, 'catalogProducts/p'), {name: 'x'})],
  ]) await denyCase('I2', 'mallory (terceiro)', name, run);
  await denyCase('I2', 'anônimo (sem login)', 'read Alice profile without signing in',
    () => getDoc(doc(env.unauthenticatedContext().firestore(), 'users/alice')));
});

test('I3 the shared-wallet partner keeps access to the shared data', async () => {
  const bob = as('bob');
  const partner = 'bob (parceiro)';
  await allowCase('I3', partner, 'read shared wallet wallets/w-home', () => getDoc(doc(bob, 'wallets/w-home')));
  await allowCase('I3', partner, 'list shared wallet transactions', () => getDocs(collection(bob, 'wallets/w-home/transactions')));
  await allowCase('I3', partner, 'create shared wallet transaction', () => setDoc(doc(bob, 'wallets/w-home/transactions/t-bob'), {value: 7}));
  await allowCase('I3', partner, 'charge on the card shared with the household', () => setDoc(doc(bob, 'creditCards/c-shared/charges/ch-bob'), {amount: 7}));
  await allowCase('I3', partner, 'update usage of the shared card', () => updateDoc(doc(bob, 'creditCards/c-shared'), {usedLimit: 7}));
  await denyCase('I3', partner, 'update Alice private card', () => updateDoc(doc(bob, 'creditCards/c-alice'), {usedLimit: 7}));
  await allowCase('I3', partner, 'update shared goal', () => updateDoc(doc(bob, 'savingsGoals/g-home'), {savedAmount: 1}));
  await allowCase('I3', partner, 'complete shared household task', () => updateDoc(doc(bob, 'household_tasks/shared-task'), {status: 'completed'}));
  await denyCase('I3', partner, 'read Alice Solo transactions', () => getDocs(collection(bob, 'users/alice/transactions')));
  // The invited person can see and decline the invite sent to their e-mail.
  const carol = as('carol', 'carol@example.test');
  const invited = 'carol (convidada)';
  await allowCase('I3', invited, 'list invites sent to her e-mail', () => getDocs(query(collection(carol, 'partnerInvites'), where('invitedEmail', '==', 'carol@example.test'))));
  await allowCase('I3', invited, 'decline the invite', () => setDoc(doc(carol, 'partnerInvites/inv-1'), {status: 'declined'}, {merge: true}));
  await denyCase('I3', invited, 'change the invited e-mail', () => setDoc(doc(carol, 'partnerInvites/inv-1'), {invitedEmail: 'other@example.test'}, {merge: true}));
});

test('I4 shapes written by the current app are accepted', async () => {
  const alice = as('alice');
  const T = '2026-12-15T10:00:00.000Z';
  const actor = 'alice (app atual)';
  await allowCase('I4', actor, 'task with UTC dates and clientBuild', () => setDoc(doc(alice, 'household_tasks/new'), {id: 'new', scopeId: 'household:alice|bob',
    scope: 'shared', title: 'Nova', status: 'completed', createdAt: T, updatedAt: T, clientBuild: 2, reopenCount: 0}));
  await allowCase('I4', actor, 'reopen with history entry in one batch', () => {
    const batch = writeBatch(alice);
    batch.update(doc(alice, 'household_tasks/new'), {status: 'pending', reopenCount: 1, reopenedByUserId: 'alice', reopenedAt: T});
    batch.set(doc(alice, 'household_task_events/reopen_new_1'), {id: 'reopen_new_1', taskId: 'new',
      scopeId: 'household:alice|bob', type: 'reopened', sequence: 1, actorUserId: 'alice', createdAt: T, clientBuild: 2});
    return batch.commit();
  });
  await denyCase('I4', actor, 'delete a history entry', () => deleteDoc(doc(alice, 'household_task_events/reopen_new_1')));
  await allowCase('I4', actor, 'read appConfig/minimumVersion', () => getDoc(doc(alice, 'appConfig/minimumVersion')));
});
