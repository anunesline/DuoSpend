'use strict';
const {readWritableCard} = require('./card-lifecycle');

const {canReadCardHistory} = require('./card-history-access');

const financialLedger = require('./financial-ledger');
const {advanceSettlementGraph} = require('./settlement-source');

const centsFromInvoice = (invoice) => {
  if (Number.isSafeInteger(Number(invoice.obligationAmountCents))) {
    return Number(invoice.obligationAmountCents);
  }
  return financialLedger.amountToCents(invoice.total, 'invoice_total');
};

const revisionFromInvoice = (invoice) => {
  const revision = Number(invoice.invoiceRevision ?? 0);
  if (!Number.isSafeInteger(revision) || revision < 0) throw new Error('invoice_revision_invalid');
  return revision;
};

const commandFor = ({data, operationType, entityId, amountCents, payload}) => {
  const commandId = String(data?.commandId || '').trim();
  const expectedRevision = Number(data?.expectedRevision);
  if (!commandId) throw new Error('command_id_required');
  if (!Number.isSafeInteger(expectedRevision) || expectedRevision < 0) throw new Error('expectedRevision_invalid');
  if (!Number.isSafeInteger(amountCents) || amountCents < 0) throw new Error('invoice_amount_cents_invalid');
  return {
    commandId,
    expectedRevision,
    operationType,
    transactionId: entityId,
    amountCents,
    payload,
    payloadFingerprint: financialLedger.fingerprint({operationType, entityId, amountCents, payload}),
  };
};

const assertReplay = (existing, command) => {
  if (!existing || existing.commandId !== command.commandId ||
      existing.operationType !== command.operationType ||
      existing.transactionId !== command.transactionId ||
      existing.payloadFingerprint !== command.payloadFingerprint) {
    throw new Error('financial_command_conflict');
  }
};

const sumBy = (values, selector) => values.reduce((sum, value) => sum + selector(value), 0);

const creditProjection = ({credit, applications, reversals, invalidations}) => {
  const creditId = String(credit.creditId || '');
  const generatedCents = Number(credit.originalAmountCents || 0);
  const invalidatedCents = sumBy(invalidations.filter((value) => value.creditId === creditId),
    (value) => Number(value.amountCents || 0));
  const entitlementCents = generatedCents - invalidatedCents;
  const relatedApplications = applications.filter((value) => value.creditId === creditId);
  const reversedByApplication = new Map();
  for (const reversal of reversals.filter((value) => value.creditId === creditId)) {
    reversedByApplication.set(reversal.applicationId,
      (reversedByApplication.get(reversal.applicationId) || 0) + Number(reversal.amountCents || 0));
  }
  const activeApplications = relatedApplications.map((application) => ({...application,
    activeAmountCents: Number(application.amountCents || 0) -
      (reversedByApplication.get(application.applicationId) || 0),
  })).filter((application) => application.activeAmountCents > 0);
  const applicationHistoryCents = sumBy(relatedApplications, (value) => Number(value.amountCents || 0));
  const activeApplicationCents = sumBy(activeApplications, (value) => value.activeAmountCents);
  return {...credit, creditId, generatedCents, invalidatedCents, entitlementCents,
    applicationHistoryCents, activeApplicationCents,
    reversedApplicationCents: applicationHistoryCents - activeApplicationCents,
    availableAmountCents: Math.max(0, entitlementCents - activeApplicationCents),
    recoveryRequiredCents: Math.max(0, activeApplicationCents - entitlementCents),
    activeApplications};
};

function createInvoiceLedgerService({db, auth, FieldValue, clock = () => new Date().toISOString()}) {
  if (!db || !auth || !FieldValue) throw new Error('invoice_ledger_dependencies_required');

  const verify = async (idToken) => String((await auth.verifyIdToken(idToken)).uid || '').trim();
  const refs = (cardId, invoiceId) => {
    const card = db.collection('creditCards').doc(cardId);
    return {card, invoice: card.collection('invoices').doc(invoiceId)};
  };
  const commandReference = (commandId) => db.collection('financialCommands')
    .doc(financialLedger.fingerprint({commandId}));
  const ownerGuard = (card, invoice, uid, cardId) => {
    if (String(card.ownerMemberId || '').trim() !== uid ||
        String(invoice.ownerMemberId || '').trim() !== uid ||
        String(invoice.cardId || '').trim() !== cardId) throw new Error('invoice_access_denied');
  };
  const resultFor = (invoice, extras = {}) => ({invoice, ...extras});
  const legacyPaymentId = (cardId, invoiceId) => `legacy-${financialLedger.fingerprint({cardId, invoiceId}).slice(0, 24)}`;

  async function reopen({data, idToken}) {
    const uid = await verify(idToken);
    const cardId = String(data?.cardId || '').trim();
    const invoiceId = String(data?.invoiceId || '').trim();
    const reason = String(data?.reason || '').trim();
    if (!uid || !cardId || !invoiceId || !reason) throw new Error('invoice_reopen_input_invalid');
    if (data?.confirmed !== true) throw new Error('invoice_reopen_confirmation_required');
    const {card: cardRef, invoice: invoiceRef} = refs(cardId, invoiceId);
    const entityId = `invoice:${cardId}:${invoiceId}`;

    return db.runTransaction(async (tx) => {
      const [cardSnapshot, invoiceSnapshot] = await Promise.all([readWritableCard(db, tx, cardRef), tx.get(invoiceRef)]);
      if (!cardSnapshot.exists || !invoiceSnapshot.exists) throw new Error('invoice_not_found');
      const card = cardSnapshot.data();
      const invoice = invoiceSnapshot.data();
      ownerGuard(card, invoice, uid, cardId);
      const obligationAmountCents = centsFromInvoice(invoice);
      const command = commandFor({data, operationType: 'invoiceReopened', entityId,
        amountCents: obligationAmountCents, payload: {cardId, invoiceId, reason, confirmed: true}});
      const commandRef = commandReference(command.commandId);
      const existingCommand = await tx.get(commandRef);
      if (existingCommand.exists) {
        assertReplay(existingCommand.data(), command);
        return {...existingCommand.data().result, idempotent: true};
      }
      const currentRevision = revisionFromInvoice(invoice);
      if (currentRevision !== command.expectedRevision) throw new Error('financial_revision_conflict');
      if (invoice.status !== 'paid') throw new Error('invoice_reopen_state_invalid');

      const nextRevision = currentRevision + 1;
      const now = clock();
      let paymentsAppliedCents = Number(invoice.paymentsAppliedCents || 0);
      let sourcePaymentId = String(invoice.lastPaymentId || '').trim();
      if (!Number.isSafeInteger(paymentsAppliedCents) || paymentsAppliedCents < 0) {
        throw new Error('invoice_payments_applied_invalid');
      }
      if (!paymentsAppliedCents) {
        const legacyOperationRef = db.collection('financialOperations').doc(`${cardId}:${invoiceId}:invoice-payment:v1`);
        const legacyOperationSnapshot = await tx.get(legacyOperationRef);
        const legacyOperation = legacyOperationSnapshot.data();
        if (!legacyOperationSnapshot.exists || !legacyOperation || legacyOperation.state !== 'applied') {
          throw new Error('invoice_payment_history_missing');
        }
        const legacyAmountCents = Number.isSafeInteger(Number(legacyOperation.amountCents))
          ? Number(legacyOperation.amountCents)
          : financialLedger.amountToCents(legacyOperation.amount, 'legacy_invoice_payment');
        if (legacyAmountCents <= 0) throw new Error('invoice_payment_history_invalid');
        sourcePaymentId = legacyPaymentId(cardId, invoiceId);
        const paymentRef = invoiceRef.collection('payments').doc(sourcePaymentId);
        const existingPayment = await tx.get(paymentRef);
        if (!existingPayment.exists) {
          tx.create(paymentRef, {
            paymentId: sourcePaymentId, cardId, invoiceId,
            commandId: String(legacyOperation.commandId || `legacy-payment:${cardId}:${invoiceId}`),
            amountCents: legacyAmountCents, amountAppliedCents: legacyAmountCents,
            walletId: String(legacyOperation.sourceId || invoice.paymentWalletId || ''),
            actorUserId: String(legacyOperation.actorUserId || invoice.ownerMemberId || uid),
            paidAt: String(legacyOperation.appliedAt || invoice.paidAt || now),
            sourceOperationId: legacyOperationRef.id, immutable: true,
            createdAt: String(legacyOperation.createdAt || legacyOperation.appliedAt || invoice.paidAt || now),
          });
        }
        paymentsAppliedCents = legacyAmountCents;
      }
      const next = {...invoice, status: 'reopened', invoiceRevision: nextRevision,
        obligationAmountCents, paymentsAppliedCents,
        residualAmountCents: obligationAmountCents - paymentsAppliedCents,
        reopenedAt: now, reopenedByUserId: uid, reopenReason: reason,
        lastPaymentId: sourcePaymentId || null, updatedAt: now};
      const operationRef = db.collection('financialOperations')
        .doc(`${cardId}:${invoiceId}:invoice-reopened:${nextRevision}`);
      const operation = {operationId: operationRef.id, commandId: command.commandId,
        payloadFingerprint: command.payloadFingerprint, operationType: command.operationType,
        cardId, invoiceId, actorUserId: uid, reason, occurredAt: now,
        revisionBefore: currentRevision, revisionAfter: nextRevision,
        previousState: {status: invoice.status, obligationAmountCents, paymentsAppliedCents},
        nextState: {status: 'reopened', obligationAmountCents, paymentsAppliedCents},
        sourcePaymentId: sourcePaymentId || null, state: 'applied', createdAt: now};
      tx.set(invoiceRef, next, {merge: true});
      tx.create(operationRef, operation);
      const result = resultFor(next, {operation, idempotent: false});
      tx.create(commandRef, {...command, result, createdAt: now});
      return result;
    });
  }

  async function correctionContext({data, idToken}) {
    const uid = await verify(idToken);
    const cardId = String(data?.cardId || '').trim();
    const transactionId = String(data?.transactionId || '').trim();
    const walletId = String(data?.transactionWalletId || '').trim();
    if (!uid || !cardId || !transactionId || !walletId ||
        [cardId, transactionId, walletId].some((id) => id.includes('/'))) {
      throw new Error('invoice_correction_context_invalid');
    }
    const cardRef = db.collection('creditCards').doc(cardId);
    const chargeRef = cardRef.collection('charges').doc(transactionId);
    const walletRef = walletId === 'principal'
      ? db.collection('users').doc(uid).collection('wallets').doc('principal')
      : db.collection('wallets').doc(walletId);
    const transactionRef = walletId === 'principal'
      ? db.collection('users').doc(uid).collection('transactions').doc(transactionId)
      : db.collection('wallets').doc(walletId).collection('transactions').doc(transactionId);
    return db.runTransaction(async (tx) => {
      const [card, charge, wallet, transaction] = await Promise.all([
        tx.get(cardRef), tx.get(chargeRef), tx.get(walletRef), tx.get(transactionRef),
      ]);
      if (!card.exists || !charge.exists || !wallet.exists || !transaction.exists ||
          card.data().ownerMemberId !== uid ||
          (wallet.data().type === 'shared'
            ? !Array.isArray(wallet.data().memberIds) || !wallet.data().memberIds.includes(uid)
            : wallet.data().ownerId !== uid) ||
          transaction.data().walletId !== walletId ||
          transaction.data().paymentMethod !== 'creditCard' ||
          transaction.data().paymentSourceId !== cardId ||
          charge.data().transactionId !== transactionId) {
        throw new Error('invoice_correction_context_denied');
      }
      const invoiceId = String(charge.data().invoiceId || '').trim();
      if (!invoiceId || invoiceId.includes('/')) throw new Error('invoice_correction_invoice_missing');
      const invoice = await tx.get(cardRef.collection('invoices').doc(invoiceId));
      if (!invoice.exists || invoice.data().cardId !== cardId ||
          invoice.data().ownerMemberId !== uid || invoice.data().status !== 'reopened') {
        throw new Error('invoice_correction_invoice_unavailable');
      }
      return {invoiceId, expectedRevision: revisionFromInvoice(invoice.data())};
    });
  }

  async function amendPurchase({data, idToken}) {
    const uid = await verify(idToken);
    const cardId = String(data?.cardId || '').trim();
    const invoiceId = String(data?.invoiceId || '').trim();
    const transactionId = String(data?.transactionId || '').trim();
    const transactionWalletId = String(data?.transactionWalletId || '').trim();
    const reason = String(data?.reason || '').trim();
    const newAmountCents = Number(data?.newAmountCents);
    const metadata = data?.metadata && typeof data.metadata === 'object' ? data.metadata : {};
    const allowedMetadata = ['description', 'date', 'dueDate', 'category', 'subcategory', 'notes'];
    if (Object.keys(metadata).some((key) => !allowedMetadata.includes(key))) {
      throw new Error('invoice_amendment_metadata_invalid');
    }
    if (!uid || !cardId || !invoiceId || !transactionId || !transactionWalletId || !reason ||
        !Number.isSafeInteger(newAmountCents) || newAmountCents <= 0) {
      throw new Error('invoice_amendment_input_invalid');
    }
    const {card: cardRef, invoice: invoiceRef} = refs(cardId, invoiceId);
    const chargeRef = cardRef.collection('charges').doc(transactionId);
    const transactionRef = transactionWalletId === 'principal'
      ? db.collection('users').doc(uid).collection('transactions').doc(transactionId)
      : db.collection('wallets').doc(transactionWalletId).collection('transactions').doc(transactionId);
    const walletRef = transactionWalletId === 'principal'
      ? db.collection('users').doc(uid).collection('wallets').doc('principal')
      : db.collection('wallets').doc(transactionWalletId);
    const accessRef = db.collection('creditCardAccess').doc(uid).collection('cards').doc(cardId);
    const entityId = `invoice:${cardId}:${invoiceId}`;

    return db.runTransaction(async (tx) => {
      const [cardSnapshot, invoiceSnapshot, chargeSnapshot, transactionSnapshot, walletSnapshot, accessSnapshot,
        creditsSnapshot, applicationsSnapshot, reversalsSnapshot, invalidationsSnapshot] = await Promise.all([
        readWritableCard(db, tx, cardRef), tx.get(invoiceRef), tx.get(chargeRef), tx.get(transactionRef), tx.get(walletRef), tx.get(accessRef),
        tx.get(cardRef.collection('credits')), tx.get(cardRef.collection('creditApplications')),
        tx.get(cardRef.collection('creditApplicationReversals')),
        tx.get(cardRef.collection('creditInvalidations')),
      ]);
      if (!cardSnapshot.exists || !invoiceSnapshot.exists || !chargeSnapshot.exists ||
          !transactionSnapshot.exists || !walletSnapshot.exists) throw new Error('invoice_amendment_document_missing');
      const card = cardSnapshot.data();
      const invoice = invoiceSnapshot.data();
      const charge = chargeSnapshot.data();
      const transaction = transactionSnapshot.data();
      const wallet = walletSnapshot.data();
      const ownerMemberId = String(card.ownerMemberId || '').trim();
      const members = Array.isArray(wallet.memberIds) ? wallet.memberIds.map(String) : [];
      const access = accessSnapshot.data() || {};
      const isOwner = ownerMemberId === uid;
      const authorizedMember = accessSnapshot.exists && access.status === 'active' &&
        access.authorizedUid === uid && access.cardId === cardId &&
        access.householdWalletId === transactionWalletId;
      if ((!isOwner && !authorizedMember) || String(invoice.cardId || '') !== cardId ||
          String(invoice.ownerMemberId || '') !== ownerMemberId ||
          String(charge.invoiceId || '') !== invoiceId || String(charge.transactionId || '') !== transactionId ||
          String(transaction.paymentSourceId || '') !== cardId || transaction.paymentMethod !== 'creditCard' ||
          String(transaction.walletId || '') !== transactionWalletId ||
          (wallet.type === 'shared' ? !members.includes(uid) : (wallet.ownerId || uid) !== uid)) {
        throw new Error('invoice_amendment_access_denied');
      }
      // A replay is still an authenticated read of the original result. A
      // member who cannot define shared responsibility must not retrieve an
      // owner's full correction merely by knowing its commandId.
      if ((transaction.responsibilityStatus === 'defined' ||
          Object.keys(transaction.memberShares || {}).length) && !isOwner) {
        throw new Error('invoice_amendment_responsibility_required');
      }
      const previousAmountCents = Number.isSafeInteger(Number(charge.currentAmountCents))
        ? Number(charge.currentAmountCents)
        : Number.isSafeInteger(Number(charge.amountCents))
          ? Number(charge.amountCents)
          : financialLedger.amountToCents(charge.amount, 'charge_amount');
      const command = commandFor({data, operationType: 'invoicePurchaseAmended', entityId,
        amountCents: newAmountCents,
        payload: {cardId, invoiceId, transactionId, transactionWalletId, newAmountCents,
          memberShares: data?.memberShares || null, metadata, reason}});
      const commandRef = commandReference(command.commandId);
      const existingCommand = await tx.get(commandRef);
      if (existingCommand.exists) {
        assertReplay(existingCommand.data(), command);
        if (Number(existingCommand.data().expectedRevision) !== command.expectedRevision) {
          throw new Error('financial_command_conflict');
        }
        if (existingCommand.data().result?.operation?.actorUserId !== uid) {
          throw new Error('invoice_amendment_command_actor_mismatch');
        }
        return {...existingCommand.data().result, idempotent: true};
      }
      const currentRevision = revisionFromInvoice(invoice);
      if (currentRevision !== command.expectedRevision) throw new Error('financial_revision_conflict');
      if (invoice.status !== 'reopened') throw new Error('invoice_amendment_requires_reopened');
      const obligationBefore = centsFromInvoice(invoice);
      const obligationAfter = obligationBefore + newAmountCents - previousAmountCents;
      if (obligationAfter <= 0) throw new Error('invoice_obligation_invalid');
      const paymentsAppliedCents = Number(invoice.paymentsAppliedCents || 0);
      const generatedCreditCents = Number(invoice.generatedCreditCents || invoice.creditAmountCents || 0);
      const nextCreditEntitlementCents = Math.max(0, paymentsAppliedCents - obligationAfter);
      if (!Number.isSafeInteger(generatedCreditCents) || generatedCreditCents < 0) {
        throw new Error('invoice_generated_credit_invalid');
      }
      const sourceCredits = creditsSnapshot.docs.map((document) => ({...document.data(), creditId: document.id}))
        .filter((credit) => String(credit.sourceInvoiceId || '') === invoiceId);
      const applications = applicationsSnapshot.docs.map((document) => document.data());
      const reversals = reversalsSnapshot.docs.map((document) => document.data());
      const existingInvalidations = invalidationsSnapshot.docs.map((document) => document.data());
      const projections = sourceCredits.map((credit) => creditProjection({credit, applications,
        reversals, invalidations: existingInvalidations}));
      const currentEntitlementCents = sumBy(projections, (value) => value.entitlementCents);
      if (nextCreditEntitlementCents > currentEntitlementCents && generatedCreditCents > 0) {
        // A later close creates the complementary credit for this increase.
      }
      let entitlementReductionCents = Math.max(0, currentEntitlementCents - nextCreditEntitlementCents);
      const previousOutstanding = Math.max(0, obligationBefore - paymentsAppliedCents);
      const nextOutstanding = Math.max(0, obligationAfter - paymentsAppliedCents);

      let memberShares = transaction.memberShares || {};
      let reconciliationStatus = 'notRequired';
      let reconciliationId = null;
      if (transaction.responsibilityStatus === 'defined' || Object.keys(memberShares).length) {
        if (!isOwner || !data?.memberShares || typeof data.memberShares !== 'object') {
          throw new Error('invoice_amendment_responsibility_required');
        }
        memberShares = {};
        let allocated = 0;
        for (const [memberId, raw] of Object.entries(data.memberShares)) {
          if (!members.includes(memberId)) throw new Error('card_responsibility_member_invalid');
          const cents = Number(raw);
          if (!Number.isSafeInteger(cents) || cents <= 0) throw new Error('card_responsibility_invalid');
          allocated += cents;
          memberShares[memberId] = cents / 100;
        }
        if (allocated !== newAmountCents) throw new Error('card_responsibility_total_invalid');
        reconciliationStatus = 'pending';
      }
      const nextRevision = currentRevision + 1;
      const transactionRevision = Number.isSafeInteger(Number(transaction.financialRevision))
        ? Number(transaction.financialRevision) + 1 : 1;
      const now = clock();
      const operationRef = db.collection('financialOperations')
        .doc(`${cardId}:${invoiceId}:invoice-purchase-amendment:${nextRevision}`);
      const nextInvoice = {...invoice, invoiceRevision: nextRevision,
        obligationAmountCents: obligationAfter, total: obligationAfter / 100,
        residualAmountCents: obligationAfter - paymentsAppliedCents,
        reconciliationStatus, lastAmendmentOperationId: operationRef.id, updatedAt: now};
      const nextTransaction = {...transaction, value: newAmountCents / 100,
        ...metadata,
        memberShares, financialRevision: transactionRevision,
        financialLedgerVersion: financialLedger.LEDGER_VERSION,
        financialAmendedAt: now, financialAmendedByUserId: uid, updatedAt: now};
      const operation = {operationId: operationRef.id, commandId: command.commandId,
        payloadFingerprint: command.payloadFingerprint, operationType: command.operationType,
        cardId, invoiceId, transactionId, transactionPath: transactionRef.path,
        actorUserId: uid, reason, occurredAt: now,
        revisionBefore: currentRevision, revisionAfter: nextRevision,
        previousFinancialState: {amountCents: previousAmountCents, obligationAmountCents: obligationBefore},
        nextFinancialState: {amountCents: newAmountCents, obligationAmountCents: obligationAfter},
        effects: [{instrumentType: 'creditCardInvoice', instrumentId: invoiceId,
          deltaCents: obligationAfter - obligationBefore}], reconciliationStatus,
        state: 'applied', createdAt: now};
      const invalidations = [];
      const recoveries = [];
      const recoveryTargets = [];
      for (const projection of [...projections].sort((a, b) =>
        String(b.createdAt).localeCompare(String(a.createdAt)) || String(b.creditId).localeCompare(String(a.creditId)))) {
        if (entitlementReductionCents === 0) break;
        const amountCents = Math.min(entitlementReductionCents, projection.entitlementCents);
        if (amountCents <= 0) continue;
        const invalidationId = `${projection.creditId}:invalidation:${nextRevision}`;
        const invalidation = {invalidationId, cardId, creditId: projection.creditId,
          sourceInvoiceId: invoiceId, sourceCorrectionId: operationRef.id,
          sourceRevision: nextRevision, amountCents, commandId: command.commandId,
          actorUserId: uid, reason, immutable: true, createdAt: now};
        invalidations.push(invalidation);
        const riskBefore = projection.recoveryRequiredCents;
        const entitlementAfter = projection.entitlementCents - amountCents;
        const riskAfter = Math.max(0, projection.activeApplicationCents - entitlementAfter);
        let newRecoveryCents = riskAfter - riskBefore;
        for (const application of [...projection.activeApplications].sort((a, b) =>
          String(b.createdAt).localeCompare(String(a.createdAt)) ||
          String(b.applicationId).localeCompare(String(a.applicationId)))) {
          if (newRecoveryCents === 0) break;
          const dueCents = Math.min(newRecoveryCents, application.activeAmountCents);
          const recoveryId = `${projection.creditId}:${application.applicationId}:recovery:${nextRevision}`;
          const recovery = {recoveryId, cardId, creditId: projection.creditId,
            applicationId: application.applicationId,
            beneficiaryInvoiceId: String(application.destinationInvoiceId || ''),
            sourceInvoiceId: invoiceId, sourceCorrectionId: operationRef.id,
            sourceRevision: nextRevision, dueCents, paidCents: 0, cancelledCents: 0,
            compensationCents: 0, status: 'pending', commandId: command.commandId,
            actorUserId: uid, reason, immutable: true, createdAt: now};
          recoveries.push(recovery);
          recoveryTargets.push({recovery, invoiceRef: cardRef.collection('invoices')
            .doc(recovery.beneficiaryInvoiceId)});
          newRecoveryCents -= dueCents;
        }
        entitlementReductionCents -= amountCents;
      }
      if (entitlementReductionCents > 0) throw new Error('card_credit_entitlement_invalid');
      const targetSnapshots = await Promise.all(recoveryTargets.map((target) => tx.get(target.invoiceRef)));
      let futureRecoveryObligationCents = Number(card.futureRecoveryObligationCents || 0);
      recoveryTargets.forEach((target, index) => {
        const snapshot = targetSnapshots[index];
        if (!snapshot.exists) throw new Error('card_credit_beneficiary_invoice_missing');
        const beneficiary = snapshot.data();
        if (beneficiary.status === 'paid') {
          futureRecoveryObligationCents += target.recovery.dueCents;
        } else {
          const currentResidual = Number(beneficiary.residualAmountCents || 0);
          tx.set(target.invoiceRef, {...beneficiary,
            residualAmountCents: currentResidual + target.recovery.dueCents,
            recoveryObligationCents: Number(beneficiary.recoveryObligationCents || 0) + target.recovery.dueCents,
            status: 'closed', updatedAt: now}, {merge: true});
        }
      });
      if (reconciliationStatus === 'pending') {
        reconciliationId = `${transactionWalletId}:${transactionId}:${transactionRevision}`;
        const reconciliationRef = db.collection('settlementReconciliations').doc(reconciliationId);
        const graphRevision = advanceSettlementGraph(db, tx, walletRef, wallet,
          reconciliationId, now);
        tx.create(reconciliationRef, {reconciliationId, walletId: transactionWalletId,
          sourceRevision: `${transactionId}:${transactionRevision}`, transactionId,
          financialRevision: transactionRevision, graphRevision, status: 'pending',
          operationId: operationRef.id,
          createdAt: now, updatedAt: now});
        nextInvoice.reconciliationId = reconciliationId;
      }
      tx.update(cardRef, {usedLimit: FieldValue.increment((nextOutstanding - previousOutstanding) / 100),
        futureRecoveryObligationCents, creditRecoveryRevision: Number(card.creditRecoveryRevision || 0) +
          (invalidations.length || recoveries.length ? 1 : 0), updatedAt: now});
      tx.set(invoiceRef, nextInvoice, {merge: true});
      tx.set(chargeRef, {...charge,
        originalAmountCents: Number.isSafeInteger(Number(charge.originalAmountCents))
          ? Number(charge.originalAmountCents) : previousAmountCents,
        currentAmountCents: newAmountCents, amount: newAmountCents / 100,
        lastAmendmentOperationId: operationRef.id, updatedAt: now}, {merge: true});
      tx.set(transactionRef, nextTransaction, {merge: true});
      tx.create(operationRef, operation);
      for (const invalidation of invalidations) {
        tx.create(cardRef.collection('creditInvalidations').doc(invalidation.invalidationId), invalidation);
      }
      for (const recovery of recoveries) {
        tx.create(cardRef.collection('creditRecoveries').doc(recovery.recoveryId), recovery);
      }
      const result = resultFor(nextInvoice, {transaction: nextTransaction, operation,
        invalidations, recoveries, reconciliationStatus, reconciliationId,
        completed: reconciliationStatus === 'notRequired', idempotent: false});
      tx.create(commandRef, {...command, result, createdAt: now});
      return result;
    });
  }

  async function close({data, idToken}) {
    const uid = await verify(idToken);
    const cardId = String(data?.cardId || '').trim();
    const invoiceId = String(data?.invoiceId || '').trim();
    if (!uid || !cardId || !invoiceId) throw new Error('invoice_close_input_invalid');
    const {card: cardRef, invoice: invoiceRef} = refs(cardId, invoiceId);
    const entityId = `invoice:${cardId}:${invoiceId}`;
    return db.runTransaction(async (tx) => {
      const [cardSnapshot, invoiceSnapshot, creditsSnapshot, applicationsSnapshot,
        reversalsSnapshot, invalidationsSnapshot] = await Promise.all([
        readWritableCard(db, tx, cardRef), tx.get(invoiceRef), tx.get(cardRef.collection('credits')),
        tx.get(cardRef.collection('creditApplications')),
        tx.get(cardRef.collection('creditApplicationReversals')),
        tx.get(cardRef.collection('creditInvalidations')),
      ]);
      if (!cardSnapshot.exists || !invoiceSnapshot.exists) throw new Error('invoice_not_found');
      const card = cardSnapshot.data();
      const invoice = invoiceSnapshot.data();
      ownerGuard(card, invoice, uid, cardId);
      const obligationAmountCents = centsFromInvoice(invoice);
      const command = commandFor({data, operationType: 'invoiceClosed', entityId,
        amountCents: obligationAmountCents, payload: {cardId, invoiceId}});
      const commandRef = commandReference(command.commandId);
      const existingCommand = await tx.get(commandRef);
      if (existingCommand.exists) {
        assertReplay(existingCommand.data(), command);
        return {...existingCommand.data().result, idempotent: true};
      }
      const currentRevision = revisionFromInvoice(invoice);
      if (currentRevision !== command.expectedRevision) throw new Error('financial_revision_conflict');
      if (!['open', 'reopened'].includes(invoice.status)) throw new Error('invoice_close_state_invalid');
      if (invoice.reconciliationStatus === 'pending' || invoice.reconciliationStatus === 'failed') {
        const reconciliationSnapshot = invoice.reconciliationId
          ? await tx.get(db.collection('settlementReconciliations').doc(String(invoice.reconciliationId))) : null;
        if (!reconciliationSnapshot || !['applied', 'notRequired'].includes(reconciliationSnapshot.data()?.status)) {
          throw new Error('invoice_reconciliation_pending');
        }
      }
      const paymentsAppliedCents = Number(invoice.paymentsAppliedCents || 0);
      if (!Number.isSafeInteger(paymentsAppliedCents) || paymentsAppliedCents < 0) throw new Error('invoice_payments_applied_invalid');
      const rawResidualAmountCents = obligationAmountCents - paymentsAppliedCents;
      const nextRevision = currentRevision + 1;
      const now = clock();
      let credit = null;
      const generatedCreditCents = Number(invoice.generatedCreditCents || invoice.creditAmountCents || 0);
      if (!Number.isSafeInteger(generatedCreditCents) || generatedCreditCents < 0) {
        throw new Error('invoice_generated_credit_invalid');
      }
      const applications = applicationsSnapshot.docs.map((document) => document.data());
      const reversals = reversalsSnapshot.docs.map((document) => document.data());
      const invalidations = invalidationsSnapshot.docs.map((document) => document.data());
      const creditProjections = creditsSnapshot.docs.map((document) =>
        creditProjection({credit: {...document.data(), creditId: document.id}, applications,
          reversals, invalidations}));
      const creditEntitlementCents = Math.max(0, -rawResidualAmountCents);
      const currentSourceEntitlementCents = sumBy(creditProjections
        .filter((value) => String(value.sourceInvoiceId || '') === invoiceId),
      (value) => value.entitlementCents);
      const newCreditAmountCents = creditEntitlementCents - currentSourceEntitlementCents;
      if (newCreditAmountCents < 0) throw new Error('invoice_credit_recovery_incomplete');
      if (newCreditAmountCents > 0) {
        const creditId = `${cardId}:${invoiceId}:credit:${nextRevision}`;
        const creditRef = cardRef.collection('credits').doc(creditId);
        credit = {creditId, cardId, sourceInvoiceId: invoiceId,
          sourcePaymentId: String(invoice.lastPaymentId || ''),
          sourceCorrectionId: String(invoice.lastAmendmentOperationId || ''),
          sourceRevision: nextRevision, originalAmountCents: newCreditAmountCents,
          creditKind: generatedCreditCents > 0 ? 'complementary' : 'normal',
          immutable: true, commandId: command.commandId, createdAt: now};
        tx.create(creditRef, credit);
      }
      const availableCredits = creditProjections.filter((value) => value.availableAmountCents > 0)
        .sort((a, b) => String(a.createdAt).localeCompare(String(b.createdAt)) ||
          String(a.creditId).localeCompare(String(b.creditId)));
      let remainingToApply = Math.max(0, rawResidualAmountCents);
      const creditApplications = [];
      for (const availableCredit of availableCredits) {
        if (remainingToApply === 0) break;
        const amountCents = Math.min(remainingToApply, availableCredit.availableAmountCents);
        const applicationId = `${availableCredit.creditId}:to:${invoiceId}:${nextRevision}`;
        const application = {applicationId, commandId: command.commandId,
          cardId, creditId: availableCredit.creditId,
          sourceInvoiceId: String(availableCredit.sourceInvoiceId || ''),
          destinationInvoiceId: invoiceId, destinationRevision: nextRevision,
          amountCents, appliedAt: now, actorUserId: uid, immutable: true, createdAt: now};
        tx.create(cardRef.collection('creditApplications').doc(applicationId), application);
        creditApplications.push(application);
        remainingToApply -= amountCents;
      }
      const creditAppliedCents = creditApplications.reduce((sum, value) => sum + value.amountCents, 0);
      const residualAmountCents = Math.max(0, rawResidualAmountCents - creditAppliedCents);
      const status = residualAmountCents > 0 ? 'closed' : 'paid';
      const next = {...invoice, status, invoiceRevision: nextRevision,
        obligationAmountCents, paymentsAppliedCents, residualAmountCents,
        generatedCreditCents: generatedCreditCents + newCreditAmountCents,
        creditAmountCents: creditEntitlementCents,
        creditsAppliedCents: Number(invoice.creditsAppliedCents || 0) + creditAppliedCents,
        closedAt: now,
        closedByUserId: uid, updatedAt: now,
        ...(status === 'paid' ? {settledAt: now} : {})};
      const operationRef = db.collection('financialOperations')
        .doc(`${cardId}:${invoiceId}:invoice-closed:${nextRevision}`);
      const operation = {operationId: operationRef.id, commandId: command.commandId,
        payloadFingerprint: command.payloadFingerprint, operationType: command.operationType,
        cardId, invoiceId, actorUserId: uid, occurredAt: now,
        revisionBefore: currentRevision, revisionAfter: nextRevision,
        obligationAmountCents, paymentsAppliedCents,
        rawResidualAmountCents, creditAppliedCents, residualAmountCents,
        creditId: credit?.creditId || null,
        creditApplicationIds: creditApplications.map((value) => value.applicationId),
        state: 'applied', createdAt: now};
      tx.set(invoiceRef, next, {merge: true});
      tx.create(operationRef, operation);
      const generatedCreditProjection = credit == null ? null : {...credit,
        availableAmountCents: credit.originalAmountCents, appliedAmountCents: 0};
      const result = resultFor(next, {operation, credit: generatedCreditProjection,
        creditApplications, idempotent: false});
      tx.create(commandRef, {...command, result, createdAt: now});
      return result;
    });
  }

  async function pay({data, idToken}) {
    const uid = await verify(idToken);
    const cardId = String(data?.cardId || '').trim();
    const invoiceId = String(data?.invoiceId || '').trim();
    const requestedWalletId = String(data?.walletId || '').trim();
    if (!uid || !cardId || !invoiceId || !requestedWalletId) throw new Error('invoice_payment_input_invalid');
    const {card: cardRef, invoice: invoiceRef} = refs(cardId, invoiceId);
    const entityId = `invoice:${cardId}:${invoiceId}`;
    const walletRef = requestedWalletId === 'principal'
      ? db.collection('users').doc(uid).collection('wallets').doc('principal')
      : db.collection('wallets').doc(requestedWalletId);
    return db.runTransaction(async (tx) => {
      const [cardSnapshot, invoiceSnapshot, walletSnapshot] = await Promise.all([
        readWritableCard(db, tx, cardRef), tx.get(invoiceRef), tx.get(walletRef),
      ]);
      if (!cardSnapshot.exists || !invoiceSnapshot.exists || !walletSnapshot.exists) throw new Error('invoice_payment_document_missing');
      const card = cardSnapshot.data();
      const invoice = invoiceSnapshot.data();
      const wallet = walletSnapshot.data();
      ownerGuard(card, invoice, uid, cardId);
      const obligationAmountCents = centsFromInvoice(invoice);
      const paymentsAppliedCents = Number(invoice.paymentsAppliedCents || 0);
      const creditsAppliedCents = Number(invoice.creditsAppliedCents || 0);
      const availableResidualCents = obligationAmountCents - paymentsAppliedCents - creditsAppliedCents;
      const requestedAmountCents = data?.amountCents == null ? availableResidualCents : Number(data.amountCents);
      const command = commandFor({data, operationType: 'invoicePayment', entityId,
        amountCents: requestedAmountCents,
        payload: {cardId, invoiceId, walletId: requestedWalletId, amountCents: requestedAmountCents}});
      const commandRef = commandReference(command.commandId);
      const existingCommand = await tx.get(commandRef);
      if (existingCommand.exists) {
        assertReplay(existingCommand.data(), command);
        return {...existingCommand.data().result, idempotent: true};
      }
      const currentRevision = revisionFromInvoice(invoice);
      if (currentRevision !== command.expectedRevision) throw new Error('financial_revision_conflict');
      if (!['open', 'closed'].includes(invoice.status)) throw new Error('invoice_payment_state_invalid');
      if (!Number.isSafeInteger(requestedAmountCents) || requestedAmountCents <= 0 ||
          requestedAmountCents > availableResidualCents) throw new Error('invoice_payment_amount_invalid');
      const legacyWallet = requestedWalletId === 'principal' && !wallet.ownerId && !wallet.type;
      if ((!legacyWallet && wallet.type !== 'individual') ||
          (!legacyWallet && wallet.ownerId !== uid) || wallet.isArchived === true) {
        throw new Error('invoice_payment_wallet_access_denied');
      }
      const balanceCents = financialLedger.amountToCents(wallet.balance, 'wallet_balance');
      if (balanceCents < requestedAmountCents) throw new Error('invoice_payment_insufficient_balance');
      const nextRevision = currentRevision + 1;
      const now = clock();
      const paymentId = `${cardId}:${invoiceId}:payment:${nextRevision}`;
      const paymentRef = invoiceRef.collection('payments').doc(paymentId);
      const nextPayments = paymentsAppliedCents + requestedAmountCents;
      const nextResidual = obligationAmountCents - nextPayments - creditsAppliedCents;
      const status = nextResidual === 0 ? 'paid' : 'closed';
      const payment = {paymentId, cardId, invoiceId, commandId: command.commandId,
        amountCents: requestedAmountCents, amountAppliedCents: requestedAmountCents,
        walletId: requestedWalletId, actorUserId: uid, paidAt: now,
        invoiceRevision: nextRevision, immutable: true, createdAt: now};
      const next = {...invoice, status, invoiceRevision: nextRevision,
        obligationAmountCents, paymentsAppliedCents: nextPayments,
        residualAmountCents: nextResidual, lastPaymentId: paymentId,
        paymentWalletId: requestedWalletId, paidAt: status === 'paid' ? now : invoice.paidAt || null,
        updatedAt: now};
      const operationRef = db.collection('financialOperations')
        .doc(`${cardId}:${invoiceId}:invoice-payment:${nextRevision}`);
      const operation = {operationId: operationRef.id, commandId: command.commandId,
        payloadFingerprint: command.payloadFingerprint, operationType: command.operationType,
        cardId, invoiceId, paymentId, actorUserId: uid, occurredAt: now,
        revisionBefore: currentRevision, revisionAfter: nextRevision,
        amountCents: requestedAmountCents, amountAppliedCents: requestedAmountCents,
        residualAmountCents: nextResidual, sourceId: requestedWalletId,
        state: 'applied', createdAt: now};
      tx.update(walletRef, {balance: FieldValue.increment(-requestedAmountCents / 100), updatedAt: now});
      tx.update(cardRef, {usedLimit: FieldValue.increment(-requestedAmountCents / 100), updatedAt: now});
      tx.set(invoiceRef, next, {merge: true});
      tx.create(paymentRef, payment);
      tx.create(operationRef, operation);
      const result = resultFor(next, {payment, operation, idempotent: false});
      tx.create(commandRef, {...command, result, createdAt: now});
      return result;
    });
  }

  async function history({data, idToken}) {
    const uid = await verify(idToken);
    const cardId = String(data?.cardId || '').trim();
    const invoiceId = String(data?.invoiceId || '').trim();
    if (!uid || !cardId || !invoiceId) throw new Error('invoice_history_input_invalid');
    const {card: cardRef, invoice: invoiceRef} = refs(cardId, invoiceId);
    const [cardSnapshot, invoiceSnapshot, accessSnapshot] = await Promise.all([
      cardRef.get(), invoiceRef.get(),
      db.collection('creditCardAccess').doc(uid).collection('cards').doc(cardId).get(),
    ]);
    if (!cardSnapshot.exists || !invoiceSnapshot.exists) throw new Error('invoice_not_found');
    const card = cardSnapshot.data();
    const access = accessSnapshot.data() || {};
    if (card.ownerMemberId !== uid || !await canReadCardHistory({
      read: (ref) => ref.get(), db, card, cardId, uid, access,
    })) {
      throw new Error('invoice_access_denied');
    }
    const [payments, operations] = await Promise.all([
      invoiceRef.collection('payments').get(),
      db.collection('financialOperations').where('invoiceId', '==', invoiceId).get(),
    ]);
    return {
      invoice: invoiceSnapshot.data(),
      payments: payments.docs.map((doc) => doc.data()).sort((a, b) => String(a.createdAt).localeCompare(String(b.createdAt))),
      operations: operations.docs.map((doc) => doc.data())
        .filter((operation) => String(operation.cardId || '') === cardId)
        .map(({transactionPath, ...operation}) => operation)
        .sort((a, b) => String(a.createdAt).localeCompare(String(b.createdAt))),
    };
  }

  async function creditHistory({data, idToken}) {
    const uid = await verify(idToken);
    const cardId = String(data?.cardId || '').trim();
    if (!uid || !cardId) throw new Error('card_credit_history_input_invalid');
    const cardRef = db.collection('creditCards').doc(cardId);
    const [cardSnapshot, accessSnapshot, creditsSnapshot, applicationsSnapshot,
      reversalsSnapshot, invalidationsSnapshot, recoveriesSnapshot, recoveryPaymentsSnapshot,
      recoveryCancellationsSnapshot, recoveryCompensationsSnapshot] = await Promise.all([
      cardRef.get(), db.collection('creditCardAccess').doc(uid).collection('cards').doc(cardId).get(),
      cardRef.collection('credits').get(), cardRef.collection('creditApplications').get(),
      cardRef.collection('creditApplicationReversals').get(), cardRef.collection('creditInvalidations').get(),
      cardRef.collection('creditRecoveries').get(), cardRef.collection('creditRecoveryPayments').get(),
      cardRef.collection('creditRecoveryCancellations').get(),
      cardRef.collection('restrictedRecoveryCompensations').get(),
    ]);
    if (!cardSnapshot.exists) throw new Error('credit_card_not_found');
    const card = cardSnapshot.data();
    const access = accessSnapshot.data() || {};
    if (card.ownerMemberId !== uid || !await canReadCardHistory({
      read: (ref) => ref.get(), db, card, cardId, uid, access,
    })) {
      throw new Error('card_credit_access_denied');
    }
    const applicationReversals = reversalsSnapshot.docs.map((document) => document.data());
    const applications = applicationsSnapshot.docs.map((document) => {
      const application = document.data();
      const applicationId = String(application.applicationId || document.id);
      const reversedCents = sumBy(
        applicationReversals.filter((value) => value.applicationId === applicationId),
        (value) => Number(value.amountCents || 0),
      );
      return {...application, applicationId, reversedCents,
        activeAmountCents: Math.max(0, Number(application.amountCents || 0) - reversedCents)};
    })
      .sort((a, b) => String(a.createdAt).localeCompare(String(b.createdAt)) ||
        String(a.applicationId).localeCompare(String(b.applicationId)));
    const reversals = applicationReversals;
    const invalidations = invalidationsSnapshot.docs.map((document) => document.data());
    const credits = creditsSnapshot.docs.map((document) => creditProjection({
      credit: {...document.data(), creditId: document.id}, applications, reversals, invalidations,
    })).sort((a, b) => String(a.createdAt).localeCompare(String(b.createdAt)) ||
      String(a.creditId).localeCompare(String(b.creditId)));
    const recoveryPayments = recoveryPaymentsSnapshot.docs.map((document) => document.data());
    const recoveryCancellations = recoveryCancellationsSnapshot.docs.map((document) => document.data());
    const restrictedCompensations = recoveryCompensationsSnapshot.docs.map((document) => document.data());
    const recoveries = recoveriesSnapshot.docs.map((document) => {
      const recovery = document.data();
      const recoveryId = String(recovery.recoveryId || document.id);
      const paidCents = sumBy(recoveryPayments.filter((value) => value.recoveryId === recoveryId),
        (value) => Number(value.amountCents || 0));
      const cancelledCents = sumBy(recoveryCancellations.filter((value) => value.recoveryId === recoveryId),
        (value) => Number(value.amountCents || 0));
      const compensationCents = sumBy(restrictedCompensations.filter((value) => value.recoveryId === recoveryId),
        (value) => Number(value.amountCents || 0));
      return {...recovery, recoveryId, paidCents, cancelledCents, compensationCents,
        pendingCents: Number(recovery.dueCents || 0) - paidCents - cancelledCents};
    });
    return {cardId, recoveryRevision: Number(card.creditRecoveryRevision || 0),
      availableAmountCents: credits.reduce((sum, value) => sum + value.availableAmountCents, 0),
      restrictedCompensationCents: sumBy(restrictedCompensations, (value) => Number(value.amountCents || 0)),
      credits, applications, reversals, invalidations, recoveries, recoveryPayments,
      recoveryCancellations, restrictedCompensations};
  }

  async function payRecovery({data, idToken}) {
    const uid = await verify(idToken);
    const cardId = String(data?.cardId || '').trim();
    const recoveryId = String(data?.recoveryId || '').trim();
    const requestedCents = Number(data?.amountCents);
    if (!uid || !cardId || !recoveryId || !Number.isSafeInteger(requestedCents) || requestedCents <= 0) {
      throw new Error('card_credit_recovery_payment_input_invalid');
    }
    const cardRef = db.collection('creditCards').doc(cardId);
    const recoveryRef = cardRef.collection('creditRecoveries').doc(recoveryId);
    return db.runTransaction(async (tx) => {
      const [cardSnapshot, recoverySnapshot, paymentsSnapshot, cancellationsSnapshot] = await Promise.all([
        readWritableCard(db, tx, cardRef), tx.get(recoveryRef), tx.get(cardRef.collection('creditRecoveryPayments')),
        tx.get(cardRef.collection('creditRecoveryCancellations')),
      ]);
      if (!cardSnapshot.exists || !recoverySnapshot.exists) throw new Error('card_credit_recovery_not_found');
      const card = cardSnapshot.data();
      ownerGuard(card, {ownerMemberId: card.ownerMemberId, cardId}, uid, cardId);
      const recovery = recoverySnapshot.data();
      const command = commandFor({data, operationType: 'cardCreditRecoveryPaid',
        entityId: `recovery:${cardId}:${recoveryId}`, amountCents: requestedCents,
        payload: {cardId, recoveryId, amountCents: requestedCents}});
      const commandRef = commandReference(command.commandId);
      const existingCommand = await tx.get(commandRef);
      if (existingCommand.exists) { assertReplay(existingCommand.data(), command);
        return {...existingCommand.data().result, idempotent: true}; }
      const revision = Number(card.creditRecoveryRevision || 0);
      if (revision !== command.expectedRevision) throw new Error('financial_revision_conflict');
      const paidCents = sumBy(paymentsSnapshot.docs.filter((doc) => doc.data().recoveryId === recoveryId),
        (doc) => Number(doc.data().amountCents || 0));
      const cancelledCents = sumBy(cancellationsSnapshot.docs.filter((doc) => doc.data().recoveryId === recoveryId),
        (doc) => Number(doc.data().amountCents || 0));
      const pendingCents = Number(recovery.dueCents || 0) - paidCents - cancelledCents;
      if (requestedCents > pendingCents) throw new Error('card_credit_recovery_payment_exceeds_due');
      const beneficiaryRef = cardRef.collection('invoices')
        .doc(String(recovery.beneficiaryInvoiceId || ''));
      const beneficiarySnapshot = await tx.get(beneficiaryRef);
      if (!beneficiarySnapshot.exists) throw new Error('card_credit_beneficiary_invoice_missing');
      const beneficiary = beneficiarySnapshot.data();
      const nextRevision = revision + 1;
      const now = clock();
      const paymentId = `${recoveryId}:payment:${nextRevision}`;
      const payment = {paymentId, recoveryId, cardId, creditId: recovery.creditId,
        applicationId: recovery.applicationId, amountCents: requestedCents,
        commandId: command.commandId, actorUserId: uid, immutable: true, createdAt: now};
      tx.create(cardRef.collection('creditRecoveryPayments').doc(paymentId), payment);
      if (beneficiary.status === 'paid') {
        const futureDue = Number(card.futureRecoveryObligationCents || 0);
        if (requestedCents > futureDue) throw new Error('card_credit_future_obligation_invalid');
        tx.set(cardRef, {futureRecoveryObligationCents: futureDue - requestedCents,
          creditRecoveryRevision: nextRevision, updatedAt: now}, {merge: true});
      } else {
        const residual = Number(beneficiary.residualAmountCents || 0);
        const recoveryObligation = Number(beneficiary.recoveryObligationCents || 0);
        if (requestedCents > residual || requestedCents > recoveryObligation) {
          throw new Error('card_credit_beneficiary_obligation_invalid');
        }
        const nextResidual = residual - requestedCents;
        tx.set(beneficiaryRef, {residualAmountCents: nextResidual,
          recoveryObligationCents: recoveryObligation - requestedCents,
          status: nextResidual === 0 ? 'paid' : 'closed', updatedAt: now}, {merge: true});
        tx.set(cardRef, {creditRecoveryRevision: nextRevision, updatedAt: now}, {merge: true});
      }
      const result = {recovery: {...recovery, paidCents: paidCents + requestedCents,
        cancelledCents, pendingCents: pendingCents - requestedCents}, payment, idempotent: false};
      tx.create(commandRef, {...command, result, createdAt: now});
      return result;
    });
  }

  async function reverseApplication({data, idToken}) {
    const uid = await verify(idToken);
    const cardId = String(data?.cardId || '').trim();
    const applicationId = String(data?.applicationId || '').trim();
    const reason = String(data?.reason || '').trim();
    const requestedCents = Number(data?.amountCents);
    if (!uid || !cardId || !applicationId || !reason ||
        !Number.isSafeInteger(requestedCents) || requestedCents <= 0) {
      throw new Error('card_credit_application_reversal_input_invalid');
    }
    const cardRef = db.collection('creditCards').doc(cardId);
    const applicationRef = cardRef.collection('creditApplications').doc(applicationId);
    return db.runTransaction(async (tx) => {
      const [cardSnapshot, applicationSnapshot, reversalsSnapshot, recoveriesSnapshot,
        paymentsSnapshot, cancellationsSnapshot] = await Promise.all([
        readWritableCard(db, tx, cardRef), tx.get(applicationRef), tx.get(cardRef.collection('creditApplicationReversals')),
        tx.get(cardRef.collection('creditRecoveries')), tx.get(cardRef.collection('creditRecoveryPayments')),
        tx.get(cardRef.collection('creditRecoveryCancellations')),
      ]);
      if (!cardSnapshot.exists || !applicationSnapshot.exists) throw new Error('card_credit_application_not_found');
      const card = cardSnapshot.data();
      ownerGuard(card, {ownerMemberId: card.ownerMemberId, cardId}, uid, cardId);
      const application = applicationSnapshot.data();
      const command = commandFor({data, operationType: 'cardCreditApplicationReversed',
        entityId: `application:${cardId}:${applicationId}`, amountCents: requestedCents,
        payload: {cardId, applicationId, amountCents: requestedCents, reason}});
      const commandRef = commandReference(command.commandId);
      const existingCommand = await tx.get(commandRef);
      if (existingCommand.exists) { assertReplay(existingCommand.data(), command);
        return {...existingCommand.data().result, idempotent: true}; }
      const revision = Number(card.creditRecoveryRevision || 0);
      if (revision !== command.expectedRevision) throw new Error('financial_revision_conflict');
      const reversedCents = sumBy(reversalsSnapshot.docs.filter((doc) => doc.data().applicationId === applicationId),
        (doc) => Number(doc.data().amountCents || 0));
      if (requestedCents > Number(application.amountCents || 0) - reversedCents) {
        throw new Error('card_credit_application_reversal_exceeds_active');
      }
      const nextRevision = revision + 1;
      const now = clock();
      const reversalId = `${applicationId}:reversal:${nextRevision}`;
      const reversal = {reversalId, applicationId, cardId, creditId: application.creditId,
        amountCents: requestedCents, reason, commandId: command.commandId,
        actorUserId: uid, immutable: true, createdAt: now};
      let remaining = requestedCents;
      const cancellations = [];
      const compensations = [];
      const relatedRecoveries = recoveriesSnapshot.docs.map((doc) => doc.data())
        .filter((value) => value.applicationId === applicationId)
        .sort((a, b) => String(a.createdAt).localeCompare(String(b.createdAt)));
      for (const recovery of relatedRecoveries) {
        if (remaining === 0) break;
        const recoveryId = String(recovery.recoveryId || '');
        const paid = sumBy(paymentsSnapshot.docs.filter((doc) => doc.data().recoveryId === recoveryId),
          (doc) => Number(doc.data().amountCents || 0));
        const cancelled = sumBy(cancellationsSnapshot.docs.filter((doc) => doc.data().recoveryId === recoveryId),
          (doc) => Number(doc.data().amountCents || 0));
        const pending = Number(recovery.dueCents || 0) - paid - cancelled;
        const cancelAmount = Math.min(remaining, pending);
        if (cancelAmount > 0) {
          const cancellationId = `${recoveryId}:cancellation:${reversalId}`;
          const cancellation = {cancellationId, recoveryId, reversalId, cardId,
            creditId: recovery.creditId, applicationId, amountCents: cancelAmount,
            reason, commandId: command.commandId, actorUserId: uid, immutable: true, createdAt: now};
          cancellations.push(cancellation);
          remaining -= cancelAmount;
        }
        const compensationAmount = Math.min(remaining, paid);
        if (compensationAmount > 0) {
          const compensationId = `${recoveryId}:compensation:${reversalId}`;
          const compensation = {compensationId, recoveryId, reversalId, cardId,
            creditId: recovery.creditId, applicationId, amountCents: compensationAmount,
            compensationClass: 'restricted', reason, commandId: command.commandId,
            actorUserId: uid, immutable: true, createdAt: now};
          compensations.push(compensation);
          remaining -= compensationAmount;
        }
      }
      const beneficiaryRef = cardRef.collection('invoices').doc(String(application.destinationInvoiceId || ''));
      const beneficiarySnapshot = await tx.get(beneficiaryRef);
      if (!beneficiarySnapshot.exists) throw new Error('card_credit_beneficiary_invoice_missing');
      const beneficiary = beneficiarySnapshot.data();
      const uncoveredReversalCents = remaining;
      if (uncoveredReversalCents > 0) {
        if (beneficiary.status === 'paid') {
          tx.set(cardRef, {futureRecoveryObligationCents:
            Number(card.futureRecoveryObligationCents || 0) + uncoveredReversalCents}, {merge: true});
        } else {
          tx.set(beneficiaryRef, {residualAmountCents:
            Number(beneficiary.residualAmountCents || 0) + uncoveredReversalCents,
          recoveryObligationCents: Number(beneficiary.recoveryObligationCents || 0) + uncoveredReversalCents,
          status: 'closed', updatedAt: now}, {merge: true});
        }
      }
      tx.create(cardRef.collection('creditApplicationReversals').doc(reversalId), reversal);
      for (const cancellation of cancellations) tx.create(
        cardRef.collection('creditRecoveryCancellations').doc(cancellation.cancellationId), cancellation);
      for (const compensation of compensations) tx.create(
        cardRef.collection('restrictedRecoveryCompensations').doc(compensation.compensationId), compensation);
      tx.set(cardRef, {creditRecoveryRevision: nextRevision, updatedAt: now}, {merge: true});
      const result = {reversal, cancellations, compensations, idempotent: false};
      tx.create(commandRef, {...command, result, createdAt: now});
      return result;
    });
  }

  return {reopen, correctionContext, amendPurchase, close, pay, history, creditHistory,
    payRecovery, reverseApplication};
}

module.exports = {createInvoiceLedgerService, centsFromInvoice, revisionFromInvoice, creditProjection};
