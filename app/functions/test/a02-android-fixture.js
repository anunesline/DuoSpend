'use strict';
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
assert.equal(process.env.GCLOUD_PROJECT, 'demo-orbit-security');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
const admin = require('firebase-admin');
admin.initializeApp({projectId: 'demo-orbit-security'});

async function main() {
  const {initializeTestEnvironment} = require('../../firestore-security-tests/node_modules/@firebase/rules-unit-testing');
  // A02_RULES selects another candidate file (e.g. firestore.rules.interim-v2).
  const rulesPath = path.resolve(__dirname, '../..', process.env.A02_RULES || 'firestore.rules.proposed');
  const rules = fs.readFileSync(rulesPath, 'utf8');
  const env = await initializeTestEnvironment({
    projectId: 'demo-orbit-security', firestore: {host: '127.0.0.1', port: 8080, rules},
  });
  try {
    for (const label of ['owner', 'member', 'outsider']) {
      await admin.auth().createUser({uid: `a02-android-${label}`,
        email: `${label}@a02.example.test`, password: 'OrbitA02Local!', emailVerified: true});
    }
    const db = admin.firestore();
    await db.doc('consumers/principal_owner').create({
      id: 'principal_owner', walletId: 'principal', name: 'Legado sem titularidade',
    });
    const owner = 'a02-android-owner';
    const member = 'a02-android-member';
    const walletId = 'a02-android-shared';
    const date = '2026-12-01T00:00:00.000Z';
    const batch = db.batch();
    batch.create(db.doc(`users/${owner}/merchant_memory/a02-store`), {
      merchantId: 'a02-store', merchantName: 'Loja A02', timesVisited: 1,
      totalSpent: 25, averageTicket: 25, lastPurchaseAt: date,
      lastProducts: ['Item sintético'],
    });
    // The owner already has financial history; seed its source before Android
    // signs in. The member and outsider still exercise first-login creation.
    batch.create(db.doc(`users/${owner}/wallets/principal`), {
      id: 'principal', type: 'individual', ownerId: owner, memberIds: [owner],
      name: 'Carteira Principal', balance: 0, createdAt: date, updatedAt: date,
    });
    batch.create(db.doc(`wallets/${walletId}`), {
      id: walletId, type: 'shared', ownerId: owner, memberIds: [owner, member],
      name: 'Nós sintético', balance: 0, createdAt: date, updatedAt: date,
    });
    const cardId = 'a02-android-card';
    const card = db.doc(`creditCards/${cardId}`);
    batch.create(card, {
      id: cardId, ownerMemberId: owner, name: 'Crédito sintético', modality: 'credit',
      creditLimit: 200, usedLimit: 50, isActive: true, sharedWithHousehold: true,
      householdWalletId: walletId, closingDay: 10, dueDay: 20,
    });
    batch.create(card.collection('invoices').doc('2026-12'), {
      cardId, ownerMemberId: owner, referenceYear: 2026, referenceMonth: 12,
      closingDate: date, dueDate: date, total: 50, status: 'open',
    });
    batch.create(db.doc(`creditCardAccess/${member}/cards/${cardId}`), {
      authorizedUid: member, cardId, ownerMemberId: owner, householdWalletId: walletId,
      accessKind: 'household', status: 'active',
    });
    batch.create(db.doc(`users/${member}/wallets/principal`), {
      id: 'principal', ownerId: member, type: 'individual', memberIds: [member], balance: 40,
      name: 'Carteira Principal', createdAt: date, updatedAt: date,
    });
    batch.create(db.doc(`wallets/${walletId}/settlements/a02-android-receipt`), {
      id: 'a02-android-receipt', walletId, fromMemberId: member, toMemberId: owner,
      status: 'pending', amount: 12, createdAt: date,
    });
    // Wallet details default to the month of the Android device clock.
    const transactionDate = new Date().toISOString();
    for (const [prefix, id, scopedWallet] of [
      [`users/${owner}`, 'solo', 'principal'],
      [`wallets/${walletId}`, 'shared', walletId],
    ]) {
      batch.create(db.doc(`savingsGoals/a02-android-${id}`), {
        id: `a02-android-${id}`, walletId: scopedWallet, name: `Meta ${id}`,
        createdByUserId: owner, memberIds: id === 'solo' ? [owner] : [owner, member],
        targetAmount: 100, savedAmount: 25, status: 'active', createdAt: date, updatedAt: date,
      });
      batch.create(db.doc(`${prefix}/transactions/${id}-tx`), {
        id: `${id}-tx`, walletId: scopedWallet, date: transactionDate, description: id, value: 25,
        type: 'expense', financialStatus: 'settled',
      });
      batch.create(db.doc(`${prefix}/purchases/${id}-receipt`), {
        id: `${id}-receipt`, walletId: scopedWallet, userId: owner,
        purchaseDate: date, createdAt: date, updatedAt: date, total: 25,
      });
    }
    await batch.commit();
    console.log('A02 Android: candidate', rulesPath,
      crypto.createHash('sha256').update(rules).digest('hex'));
  } finally {
    await env.cleanup();
    await admin.app().delete();
  }
}
main().catch(error => {console.error(error); process.exitCode = 1;});
