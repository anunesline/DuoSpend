'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {performance} = require('node:perf_hooks');
const admin = require('firebase-admin');
const {readCardPurchases} = require('../card-history-access');

const projectId = 'demo-orbit-security';
assert.equal(process.env.GCLOUD_PROJECT, projectId);
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
if (!admin.apps.length) admin.initializeApp({projectId});
const db = admin.firestore();

test('Q-05 measures history read operations on small and larger synthetic cards', async () => {
  const uid = `synthetic-${crypto.randomUUID()}`;
  for (const count of [75, 120]) {
    const cardId = `${uid}-${count}`;
    const cardRef = db.collection('creditCards').doc(cardId);
    const batch = db.batch();
    batch.set(cardRef, {ownerMemberId: uid});
    for (let i = 0; i < count; i++) {
      const id = `tx-${i}`;
      const transaction = db.doc(`users/${uid}/transactions/${cardId}-${id}`);
      batch.set(transaction, {id: transaction.id, walletId: 'principal', paymentSourceId: cardId});
      batch.set(cardRef.collection('charges').doc(transaction.id), {
        transactionId: transaction.id,
        invoiceId: 'month',
      });
      batch.set(db.doc(`financialOperations/${cardId}:${transaction.id}:card-purchase:v1`), {
        operationType: 'creditCardPurchase', cardId, invoiceId: 'month', state: 'applied',
        transactionId: transaction.id, transactionPath: transaction.path,
      });
    }
    await batch.commit();
    let requests = 0;
    let returnedDocuments = 0;
    const adapter = {
      collection: name => db.collection(name),
      doc: path => db.doc(path),
      runTransaction: callback => db.runTransaction(tx => callback({
        async get(ref) {
          requests++;
          const result = await tx.get(ref);
          returnedDocuments += result.size ?? Number(result.exists);
          return result;
        },
        async getAll(...refs) {
          requests++;
          const results = await tx.getAll(...refs);
          returnedDocuments += results.filter(snapshot => snapshot.exists).length;
          return results;
        },
      })),
    };
    const start = performance.now();
    const result = await readCardPurchases(adapter, {cardId, uid, invoiceId: 'month'});
    const elapsedMs = Math.round(performance.now() - start);
    assert.equal(result.transactions.length, count);
    assert.equal(requests, 3 + 3 * count);
    assert.equal(returnedDocuments, 1 + 3 * count);
    console.log(`Q05_VOLUME charges=${count} requests=${requests} foundDocuments=${returnedDocuments} elapsedMs=${elapsedMs}`);
    requests = 0;
    returnedDocuments = 0;
    const seen = [];
    let cursor;
    let pages = 0;
    const pagedStart = performance.now();
    do {
      const page = await readCardPurchases(adapter, {
        cardId, uid, invoiceId: 'month', pageSize: 25, afterChargeId: cursor,
      });
      seen.push(...page.transactions.map(transaction => transaction.id));
      cursor = page.nextAfterChargeId;
      pages++;
      assert.ok(pages <= Math.ceil(count / 25));
    } while (cursor);
    assert.equal(seen.length, count);
    assert.equal(new Set(seen).size, count);
    assert.deepEqual(seen, [...seen].sort());
    assert.equal(requests, count + 4 * pages);
    console.log(`Q05_PAGED charges=${count} pages=${pages} requests=${requests} foundDocuments=${returnedDocuments} elapsedMs=${Math.round(performance.now() - pagedStart)}`);
  }
});
