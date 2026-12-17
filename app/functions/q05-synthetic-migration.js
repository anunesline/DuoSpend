'use strict';

const {createHash} = require('node:crypto');

// This tool accepts only fixture-owned documents and never changes a source.
async function recordLegacyLink(db, {projectId, fixtureId, chargeId}) {
  if (projectId !== 'demo-orbit-security' ||
      process.env.GCLOUD_PROJECT !== projectId ||
      process.env.FIRESTORE_EMULATOR_HOST !== '127.0.0.1:8080' ||
      ![fixtureId, chargeId].every(value => typeof value === 'string' && /^[a-zA-Z0-9_-]+$/.test(value))) {
    throw new Error('q05_synthetic_environment_required');
  }
  const root = db.collection('q05SyntheticFixtures').doc(fixtureId);
  const chargeRef = root.collection('charges').doc(chargeId);
  const auditRef = root.collection('linkDecisions').doc(chargeId);
  return db.runTransaction(async tx => {
    const [charge, audit, evidence] = await Promise.all([
      tx.get(chargeRef),
      tx.get(auditRef),
      tx.get(root.collection('provenance').where('chargeId', '==', chargeId)),
    ]);
    if (!charge.exists) throw new Error('q05_synthetic_charge_missing');
    const source = charge.data();
    const witnesses = evidence.docs.map(doc => ({...doc.data(), id: doc.id}));
    let status = witnesses.length === 0 ? 'absent' : 'ambiguous';
    let locator = null;
    if (witnesses.length === 1) {
      const witness = witnesses[0];
      if (witness.kind === 'syntheticHistoricalReceipt' && witness.cardId === source.cardId &&
          witness.transactionId === source.transactionId &&
          typeof witness.recordId === 'string' && /^[a-zA-Z0-9_-]+$/.test(witness.recordId)) {
        const target = root.collection('transactions').doc(witness.recordId);
        const transaction = (await tx.get(target)).data();
        if (transaction?.cardId === source.cardId && transaction.transactionId === source.transactionId &&
            transaction.historicalReceiptId === witness.id) {
          status = 'proven';
          locator = target.path;
        }
      }
    }
    const decision = {status, locator, chargePath: chargeRef.path,
      evidenceFingerprint: createHash('sha256').update(JSON.stringify([source, witnesses])).digest('hex')};
    if (audit.exists) {
      const previous = audit.data();
      if (Object.keys(decision).some(key => previous[key] !== decision[key])) {
        throw new Error('q05_synthetic_evidence_changed');
      }
      return {...decision, idempotent: true};
    }
    tx.create(auditRef, decision);
    return {...decision, idempotent: false};
  });
}

module.exports = {recordLegacyLink};
