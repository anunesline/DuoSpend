'use strict';

const IDENTITY_FIELDS = [
  'name', 'normalizedName', 'categoryId', 'categoryName', 'brand',
  'presentation', 'nominalQuantity', 'unit', 'barcode', 'aliases',
];

function normalize(value) {
  return String(value ?? '').trim().toLowerCase().normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '').replace(/\s+/g, ' ');
}

function identityOnly(candidate) {
  if (!candidate || typeof candidate !== 'object') throw new Error('invalid_candidate');
  const product = candidate.product || {};
  const variant = candidate.variant || {};
  if (!String(product.name || '').trim()) throw new Error('missing_product_name');
  if (!String(variant.unit || '').trim()) throw new Error('missing_variant_unit');
  if (!Number.isFinite(Number(variant.nominalQuantity)) || Number(variant.nominalQuantity) <= 0) {
    throw new Error('invalid_nominal_quantity');
  }
  const pick = (source, fields) => Object.fromEntries(fields
    .filter((field) => source[field] !== undefined)
    .map((field) => [field, source[field]]));
  return {
    product: {id: product.id, ...pick(product, ['name', 'normalizedName', 'categoryId', 'categoryName', 'aliases'])},
    variant: {id: variant.id, canonicalProductId: variant.canonicalProductId,
      ...pick(variant, ['brand', 'presentation', 'nominalQuantity', 'unit', 'barcode', 'aliases'])},
  };
}

function reviewDocument({candidatePath, candidate, now}) {
  const identity = identityOnly(candidate);
  return {
    candidatePath,
    submittedBy: String(candidate.submittedBy || ''),
    proposalType: candidate.variant?.canonicalProductId ? 'variant' : 'product',
    status: 'pending',
    product: identity.product,
    variant: identity.variant,
    createdAt: now,
    updatedAt: now,
  };
}

// The production adapter must inject firebase-admin. Keeping the domain
// operations dependency-injected makes this module testable without touching
// a real project or requiring service credentials in the repository.
function createModerationService({db, auth, clock = () => new Date().toISOString()}) {
  if (!db || typeof db.runTransaction !== 'function') throw new Error('firestore_adapter_required');
  if (!auth || typeof auth.verifyIdToken !== 'function') throw new Error('admin_auth_adapter_required');
  const queue = (id) => db.collection('catalogReviewQueue').doc(id);
  const candidateRef = (uid, id) => db.collection('users').doc(uid)
    .collection('catalogCandidates').doc(id);

  return {
    async materialize({uid, candidateId}) {
      return db.runTransaction(async (tx) => {
        const source = candidateRef(uid, candidateId);
        const snapshot = await tx.get(source);
        if (!snapshot.exists) throw new Error('candidate_not_found');
        const data = snapshot.data();
        const target = queue(`${uid}_${candidateId}`);
        const existing = await tx.get(target);
        if (existing.exists) return existing.data();
        const review = reviewDocument({candidatePath: source.path, candidate: data, now: clock()});
        tx.create(target, review);
        tx.update(source, {reviewStatus: 'pending', reviewId: target.id, updatedAt: clock()});
        return review;
      });
    },
    async decide({reviewId, decision, idToken, product, variant, targetProductId, targetVariantId, reason}) {
      const claims = await auth.verifyIdToken(idToken);
      if (claims.admin !== true) throw new Error('admin_authorization_required');
      const adminUid = claims.uid;
      if (!['approve', 'link', 'reject'].includes(decision)) throw new Error('invalid_decision');
      return db.runTransaction(async (tx) => {
        const reviewRef = queue(reviewId);
        const reviewSnap = await tx.get(reviewRef);
        if (!reviewSnap.exists) throw new Error('review_not_found');
        const review = reviewSnap.data();
        if (review.status !== 'pending') return review;
        const now = clock();
        const result = {status: decision === 'reject' ? 'rejected' : 'approved', decidedBy: adminUid, decisionAt: now, reason: reason || null};
        if (decision === 'link') {
          if (!targetProductId) throw new Error('link_target_required');
          const target = await tx.get(db.collection('catalogProducts').doc(targetProductId));
          if (!target.exists || target.data().reviewStatus !== 'published') throw new Error('link_target_not_published');
          if (targetVariantId) {
            const targetVariant = await tx.get(db.collection('catalogProducts').doc(targetProductId).collection('variants').doc(targetVariantId));
            if (!targetVariant.exists || targetVariant.data().reviewStatus !== 'published') throw new Error('link_variant_not_published');
          }
          result.linkedProductId = targetProductId;
          result.linkedVariantId = targetVariantId || null;
        } else if (decision === 'approve') {
          const identity = identityOnly({product: product || review.product, variant: variant || review.variant});
          tx.set(db.collection('catalogProducts').doc(identity.product.id), identity.product, {merge: true});
          if (identity.variant.id) {
            tx.set(db.collection('catalogProducts').doc(identity.product.id).collection('variants').doc(identity.variant.id), identity.variant, {merge: true});
          }
        }
        tx.update(reviewRef, {...result, updatedAt: now});
        const path = String(review.candidatePath || '').split('/');
        const uid = path[1]; const candidateId = path[3];
        if (uid && candidateId) tx.update(candidateRef(uid, candidateId), {reviewStatus: result.status, reviewDecision: result, updatedAt: now});
        tx.create(db.collection('catalogModerationAudit').doc(), {reviewId, ...result});
        return result;
      });
    },
  };
}

module.exports = {IDENTITY_FIELDS, identityOnly, normalize, reviewDocument, createModerationService};

function createPartnerInviteService({db, auth, clock = () => new Date().toISOString(), cardAccessService = null}) {
  if (!db || typeof db.runTransaction !== 'function') throw new Error('firestore_adapter_required');
  if (!auth || typeof auth.verifyIdToken !== 'function') throw new Error('admin_auth_adapter_required');
  const inviteRef = (id) => db.collection('partnerInvites').doc(id);
  const walletRef = (id) => db.collection('wallets').doc(id);

  return {
    async accept({inviteId, idToken}) {
      const claims = await auth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const email = String(claims.email || '').trim().toLowerCase();
      if (!uid) throw new Error('authenticated_uid_required');
      if (!email || claims.email_verified !== true) throw new Error('verified_email_required');

      const result = await db.runTransaction(async (tx) => {
        const inviteReference = inviteRef(inviteId);
        const inviteSnapshot = await tx.get(inviteReference);
        if (!inviteSnapshot.exists) throw new Error('invite_not_found');
        const invite = inviteSnapshot.data();
        if (invite.status === 'accepted' && invite.invitedUserId === uid) {
          return {status: 'accepted', idempotent: true, walletId: invite.walletId};
        }
        if (invite.status !== 'pending') throw new Error('invite_unavailable');
        if (invite.invitedEmail !== email) throw new Error('invite_recipient_mismatch');
        if (invite.expiresAt && String(invite.expiresAt) < clock()) throw new Error('invite_expired');

        const walletReference = walletRef(invite.walletId);
        const walletSnapshot = await tx.get(walletReference);
        if (!walletSnapshot.exists) throw new Error('wallet_not_found');
        const wallet = walletSnapshot.data();
        if (wallet.type !== 'shared') throw new Error('wallet_not_shared');
        if (wallet.ownerId !== invite.inviterUserId) throw new Error('wallet_owner_mismatch');
        if (!Array.isArray(wallet.memberIds) || !wallet.memberIds.includes(wallet.ownerId)) {
          throw new Error('wallet_membership_invalid');
        }
        if (wallet.memberIds.includes(uid)) {
          const members = [...new Set(wallet.memberIds.map(String))].sort();
          const householdReference = db.collection('households').doc(`household:${members.join('|')}`);
          tx.set(householdReference, {id: householdReference.id, walletId: invite.walletId, ownerId: wallet.ownerId, memberIds: members, status: 'active', updatedAt: clock()}, {merge: true});
          tx.update(inviteReference, {invitedUserId: uid, status: 'accepted', acceptedAt: clock(), updatedAt: clock()});
          return {status: 'accepted', idempotent: true, walletId: invite.walletId};
        }

        const now = clock();
        const nextMembers = [...new Set([...wallet.memberIds, uid].map(String))].sort();
        tx.update(walletReference, {memberIds: nextMembers, updatedAt: now});
        const householdReference = db.collection('households').doc(`household:${nextMembers.join('|')}`);
        tx.set(householdReference, {id: householdReference.id, walletId: invite.walletId, ownerId: wallet.ownerId, memberIds: nextMembers, status: 'active', updatedAt: now}, {merge: true});
        tx.update(inviteReference, {invitedUserId: uid, status: 'accepted', acceptedAt: now, updatedAt: now});
        return {status: 'accepted', idempotent: false, walletId: invite.walletId};
      });
      let cardAccess = null;
      if (cardAccessService && typeof cardAccessService.reconcileWalletInternal === 'function') {
        cardAccess = await cardAccessService.reconcileWalletInternal({walletId: result.walletId || null, reconciledBy: uid});
      }
      return {...result, cardAccess};
    },
  };
}

module.exports.createPartnerInviteService = createPartnerInviteService;
module.exports.createCardAccessService = require('./card-access').createCardAccessService;
module.exports.createMembershipService = require('./membership').createMembershipService;

try {
  const {onCall, HttpsError} = require('firebase-functions/v1/https');
  const admin = require('firebase-admin');
  if (!admin.apps.length) admin.initializeApp();
  const adminDb = admin.firestore();
  const adminAuth = admin.auth();
  const cardAccess = module.exports.createCardAccessService({db: adminDb, auth: adminAuth});
  const service = createPartnerInviteService({db: adminDb, auth: adminAuth, cardAccessService: cardAccess});
  const membership = module.exports.createMembershipService({db: adminDb, auth: adminAuth, cardAccessService: cardAccess});
  const sharing = cardAccess;
  const tokenFrom = (context) => {
    if (!context.auth || !context.rawRequest?.headers?.authorization) {
      throw new HttpsError('unauthenticated', 'Authentication is required.');
    }
    return context.rawRequest.headers.authorization.replace(/^Bearer\s+/i, '');
  };
  const call = async (context, work) => {
    try { return await work(tokenFrom(context)); }
    catch (error) { throw new HttpsError('permission-denied', error.message || 'Operation denied.'); }
  };
  module.exports.acceptPartnerInvite = onCall(async (data, context) => {
    return call(context, (idToken) => service.accept({inviteId: String(data?.inviteId || ''), idToken}));
  });
  module.exports.ensureHouseholdDocument = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const walletId = String(data?.walletId || '').trim();
      if (!uid || !walletId) throw new Error('household_wallet_required');
      return adminDb.runTransaction(async (tx) => {
        const walletReference = adminDb.collection('wallets').doc(walletId);
        const walletSnapshot = await tx.get(walletReference);
        if (!walletSnapshot.exists || !walletSnapshot.data()) throw new Error('wallet_not_found');
        const wallet = walletSnapshot.data();
        const members = Array.isArray(wallet.memberIds) ? [...new Set(wallet.memberIds.map(String))].sort() : [];
        if (wallet.type !== 'shared' || wallet.ownerId !== String(wallet.ownerId || '').trim() || !members.includes(uid) || !members.includes(wallet.ownerId)) {
          throw new Error('active_shared_wallet_required');
        }
        const householdId = `household:${members.join('|')}`;
        const householdReference = adminDb.collection('households').doc(householdId);
        const householdSnapshot = await tx.get(householdReference);
        if (householdSnapshot.exists) {
          const existing = householdSnapshot.data() || {};
          if (existing.status !== 'active' || existing.walletId !== walletId || JSON.stringify(existing.memberIds || []) !== JSON.stringify(members)) {
            throw new Error('household_inconsistency_requires_review');
          }
          return {householdId, idempotent: true};
        }
        const now = new Date().toISOString();
        tx.create(householdReference, {id: householdId, walletId, ownerId: wallet.ownerId, memberIds: members, status: 'active', createdAt: now, updatedAt: now});
        return {householdId, idempotent: false};
      });
    });
  });
  module.exports.leaveSharedWallet = onCall(async (data, context) => {
    return call(context, (idToken) => membership.leave({walletId: data?.walletId, idToken}));
  });
  module.exports.removeSharedMember = onCall(async (data, context) => {
    return call(context, (idToken) => membership.removeMember({walletId: data?.walletId, memberId: data?.memberId, idToken}));
  });
  module.exports.setHouseholdSharing = onCall(async (data, context) => {
    return call(context, (idToken) => sharing.setHouseholdSharing({
      cardId: data?.cardId,
      householdWalletId: data?.householdWalletId,
      enabled: data?.enabled === true,
      idToken,
    }));
  });
  module.exports.settleFinancialObligation = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const transactionId = String(data?.transactionId || '').trim();
      const transactionWalletId = String(data?.transactionWalletId || '').trim();
      const financialWalletId = String(data?.financialWalletId || '').trim();
      if (!uid || !transactionId || !transactionWalletId || !financialWalletId) {
        throw new Error('financial_settlement_input_invalid');
      }

      const transactionReference = transactionWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('transactions').doc(transactionId)
        : adminDb.collection('wallets').doc(transactionWalletId).collection('transactions').doc(transactionId);
      const financialWalletReference = financialWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc('principal')
        : adminDb.collection('wallets').doc(financialWalletId);
      const operationReference = adminDb.collection('financialOperations')
        .doc(`${transactionId}:wallet-impact:v1`);

      return adminDb.runTransaction(async (tx) => {
        const [transactionSnapshot, transactionWalletSnapshot, financialWalletSnapshot, operationSnapshot] = await Promise.all([
          tx.get(transactionReference),
          transactionWalletId === 'principal'
            ? tx.get(adminDb.collection('users').doc(uid).collection('wallets').doc('principal'))
            : tx.get(adminDb.collection('wallets').doc(transactionWalletId)),
          tx.get(financialWalletReference),
          tx.get(operationReference),
        ]);
        if (!transactionSnapshot.exists || !transactionSnapshot.data()) throw new Error('financial_obligation_not_found');
        if (!transactionWalletSnapshot.exists || !transactionWalletSnapshot.data()) throw new Error('transaction_wallet_not_found');
        if (!financialWalletSnapshot.exists || !financialWalletSnapshot.data()) throw new Error('financial_wallet_not_found');

        const obligation = transactionSnapshot.data();
        const transactionWallet = transactionWalletSnapshot.data();
        const financialWallet = financialWalletSnapshot.data();
        const members = Array.isArray(transactionWallet.memberIds) ? transactionWallet.memberIds : [];
        const transactionAuthorized = transactionWallet.type === 'shared'
          ? members.includes(uid)
          : (transactionWallet.ownerId || uid) === uid;
        if (!transactionAuthorized || obligation.walletId !== transactionWalletId) throw new Error('transaction_wallet_access_denied');
        if (financialWallet.type && financialWallet.type !== 'individual') throw new Error('financial_wallet_must_be_individual');
        if (financialWallet.ownerId && financialWallet.ownerId !== uid) throw new Error('financial_wallet_access_denied');
        if (!['income', 'expense'].includes(obligation.type)) throw new Error('financial_type_invalid');
        if (!Number.isFinite(Number(obligation.value)) || Number(obligation.value) <= 0) throw new Error('financial_value_invalid');
        if (obligation.paymentMethod === 'creditCard' || obligation.isSettledByInvoice === true) throw new Error('invoice_settlement_required');
        if (obligation.paymentSourceId && String(obligation.paymentSourceId).trim() !== financialWalletId) throw new Error('financial_source_mismatch');

        if (obligation.financialStatus === 'settled') {
          if (!operationSnapshot.exists || !operationSnapshot.data()) throw new Error('financial_operation_missing');
          return {transaction: obligation, idempotent: true};
        }
        if (obligation.financialStatus !== 'pending') throw new Error('financial_state_invalid');
        if (operationSnapshot.exists) throw new Error('financial_operation_conflict');

        const now = new Date().toISOString();
        const settled = {
          ...obligation,
          paidByMemberId: uid,
          paymentSourceId: financialWalletId,
          financialStatus: 'settled',
          financialSettledAt: now,
        };
        const delta = obligation.type === 'income' ? Number(obligation.value) : -Number(obligation.value);
        tx.update(financialWalletReference, {balance: admin.firestore.FieldValue.increment(delta), updatedAt: now});
        tx.set(transactionReference, settled, {merge: true});
        tx.create(operationReference, {
          operationId: operationReference.id,
          transactionId,
          transactionPath: transactionReference.path,
          operationType: 'transactionSettlement',
          sourceType: 'wallet',
          sourceId: financialWalletId,
          paymentMethod: obligation.paymentMethod,
          amount: Number(obligation.value),
          direction: obligation.type === 'income' ? 'credit' : 'debit',
          state: 'applied',
          version: 1,
          actorUserId: uid,
          appliedAt: now,
          createdAt: now,
        });
        return {transaction: settled, idempotent: false};
      });
    });
  });
  module.exports.createFinancialTransactions = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const transactionWalletId = String(data?.transactionWalletId || '').trim();
      const financialWalletId = String(data?.financialWalletId || '').trim();
      const inputTransactions = Array.isArray(data?.transactions) ? data.transactions : [];
      if (!uid || !transactionWalletId || !financialWalletId || inputTransactions.length === 0) {
        throw new Error('financial_creation_input_invalid');
      }
      if (inputTransactions.length > 50) throw new Error('financial_creation_batch_too_large');

      const transactionWalletReference = transactionWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc('principal')
        : adminDb.collection('wallets').doc(transactionWalletId);
      const financialWalletReference = financialWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc('principal')
        : adminDb.collection('wallets').doc(financialWalletId);
      const transactionCollection = transactionWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('transactions')
        : adminDb.collection('wallets').doc(transactionWalletId).collection('transactions');

      return adminDb.runTransaction(async (tx) => {
        const [transactionWalletSnapshot, financialWalletSnapshot] = await Promise.all([
          tx.get(transactionWalletReference),
          tx.get(financialWalletReference),
        ]);
        if (!transactionWalletSnapshot.exists || !financialWalletSnapshot.exists) {
          throw new Error('financial_wallet_not_found');
        }
        const transactionWallet = transactionWalletSnapshot.data() || {};
        const financialWallet = financialWalletSnapshot.data() || {};
        const members = Array.isArray(transactionWallet.memberIds) ? transactionWallet.memberIds : [];
        const transactionAuthorized = transactionWallet.type === 'shared'
          ? members.includes(uid)
          : (transactionWallet.ownerId || uid) === uid;
        if (!transactionAuthorized) throw new Error('transaction_wallet_access_denied');
        if (financialWallet.type && financialWallet.type !== 'individual') {
          throw new Error('financial_wallet_must_be_individual');
        }
        if (financialWallet.ownerId && financialWallet.ownerId !== uid) {
          throw new Error('financial_wallet_access_denied');
        }

        const writes = [];
        let totalDelta = 0;
        const returnedTransactions = [];
        for (const input of inputTransactions) {
          const transaction = input && typeof input === 'object' ? input : {};
          const transactionId = String(transaction.id || '').trim();
          const type = String(transaction.type || '').trim();
          const value = Number(transaction.value);
          if (!transactionId || !['income', 'expense'].includes(type) || !Number.isFinite(value) || value <= 0) {
            throw new Error('financial_transaction_invalid');
          }
          if (String(transaction.walletId || '').trim() !== transactionWalletId) {
            throw new Error('transaction_wallet_mismatch');
          }
          if (transaction.financialStatus !== 'settled') throw new Error('financial_state_invalid');
          if (transaction.paymentSourceId && String(transaction.paymentSourceId).trim() !== financialWalletId) {
            throw new Error('financial_source_mismatch');
          }
          if (transaction.paymentMethod === 'creditCard' || transaction.isSettledByInvoice === true) {
            throw new Error('invoice_settlement_required');
          }
          const transactionReference = transactionCollection.doc(transactionId);
          const operationReference = adminDb.collection('financialOperations').doc(`${transactionId}:wallet-impact:v1`);
          const [existingTransaction, existingOperation] = await Promise.all([
            tx.get(transactionReference),
            tx.get(operationReference),
          ]);
          if (existingOperation.exists) {
            const operation = existingOperation.data() || {};
            if (operation.sourceId !== financialWalletId || Number(operation.amount) !== value || operation.direction !== (type === 'income' ? 'credit' : 'debit')) {
              throw new Error('financial_operation_conflict');
            }
            returnedTransactions.push(existingTransaction.exists ? existingTransaction.data() : transaction);
            continue;
          }
          if (existingTransaction.exists) throw new Error('financial_transaction_conflict');
          const now = new Date().toISOString();
          const persisted = {...transaction, financialStatus: 'settled', paymentSourceId: financialWalletId, paidByMemberId: transaction.paidByMemberId || uid, financialSettledAt: transaction.financialSettledAt || now};
          writes.push({transactionReference, operationReference, transaction: persisted, transactionId, type, value, now});
          returnedTransactions.push(persisted);
          totalDelta += type === 'income' ? value : -value;
        }
        const now = new Date().toISOString();
        if (writes.length > 0) {
          tx.update(financialWalletReference, {balance: admin.firestore.FieldValue.increment(totalDelta), updatedAt: now});
          for (const write of writes) {
            tx.create(write.transactionReference, write.transaction);
            tx.create(write.operationReference, {
              operationId: write.operationReference.id,
              transactionId: write.transactionId,
              transactionPath: write.transactionReference.path,
              operationType: 'transactionSettlement',
              sourceType: 'wallet',
              sourceId: financialWalletId,
              paymentMethod: write.transaction.paymentMethod || null,
              amount: write.value,
              direction: write.type === 'income' ? 'credit' : 'debit',
              state: 'applied',
              version: 1,
              actorUserId: uid,
              appliedAt: write.transaction.financialSettledAt || write.now,
              createdAt: write.now,
            });
          }
        }
        return {transactions: returnedTransactions, idempotent: writes.length === 0};
      });
    });
  });
  module.exports.settleRecurringOccurrence = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const occurrenceId = String(data?.occurrenceId || '').trim();
      const occurrenceDate = String(data?.occurrenceDate || '').trim();
      const recurringTemplateId = String(data?.recurringTemplateId || '').trim();
      const transactionWalletId = String(data?.transactionWalletId || '').trim();
      const financialWalletId = String(data?.financialWalletId || '').trim();
      if (!uid || !occurrenceId || !occurrenceDate || !recurringTemplateId ||
          !transactionWalletId || !financialWalletId) {
        throw new Error('recurring_settlement_input_invalid');
      }
      const requestedDate = new Date(occurrenceDate);
      if (Number.isNaN(requestedDate.getTime()) ||
          !occurrenceId.startsWith(`${recurringTemplateId}-`)) {
        throw new Error('recurring_occurrence_id_invalid');
      }
      const occurrenceSuffix = occurrenceId.slice(recurringTemplateId.length + 1);
      const occurrenceInstant = new Date(occurrenceSuffix);
      if (Number.isNaN(occurrenceInstant.getTime()) ||
          occurrenceInstant.getTime() !== requestedDate.getTime()) {
        throw new Error('recurring_occurrence_date_mismatch');
      }

      const transactionCollection = transactionWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('transactions')
        : adminDb.collection('wallets').doc(transactionWalletId).collection('transactions');
      const transactionWalletReference = transactionWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc('principal')
        : adminDb.collection('wallets').doc(transactionWalletId);
      const transactionReference = transactionCollection.doc(occurrenceId);
      const templateReference = transactionCollection.doc(recurringTemplateId);
      const financialWalletReference = financialWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc('principal')
        : adminDb.collection('wallets').doc(financialWalletId);
      const operationReference = adminDb.collection('financialOperations')
        .doc(`${occurrenceId}:wallet-impact:v1`);

      return adminDb.runTransaction(async (tx) => {
        const [occurrenceSnapshot, templateSnapshot, transactionWalletSnapshot,
          financialWalletSnapshot, operationSnapshot] = await Promise.all([
            tx.get(transactionReference),
            tx.get(templateReference),
            tx.get(transactionWalletReference),
            tx.get(financialWalletReference),
            tx.get(operationReference),
          ]);
        if (!templateSnapshot.exists || !templateSnapshot.data()) {
          throw new Error('recurring_template_not_found');
        }
        if (!transactionWalletSnapshot.exists || !transactionWalletSnapshot.data()) {
          throw new Error('transaction_wallet_not_found');
        }
        if (!financialWalletSnapshot.exists || !financialWalletSnapshot.data()) {
          throw new Error('financial_wallet_not_found');
        }

        const template = templateSnapshot.data();
        const transactionWallet = transactionWalletSnapshot.data();
        const financialWallet = financialWalletSnapshot.data();
        const members = Array.isArray(transactionWallet.memberIds)
          ? transactionWallet.memberIds : [];
        const transactionAuthorized = transactionWallet.type === 'shared'
          ? members.includes(uid)
          : (transactionWallet.ownerId || uid) === uid;
        if (!transactionAuthorized || template.walletId !== transactionWalletId ||
            template.id && template.id !== recurringTemplateId) {
          throw new Error('recurring_transaction_wallet_access_denied');
        }
        if (template.isRecurring !== true || !String(template.recurringId || '').trim()) {
          throw new Error('recurring_template_invalid');
        }
        const responsiblePayer = String(
          template.paidByMemberId || template.plannedPayerMemberId || '',
        ).trim();
        if (responsiblePayer !== uid) throw new Error('recurring_payer_access_denied');
        if (!['income', 'expense'].includes(template.type)) {
          throw new Error('financial_type_invalid');
        }
        if (!Number.isFinite(Number(template.value)) || Number(template.value) <= 0) {
          throw new Error('financial_value_invalid');
        }
        if (template.paymentMethod === 'creditCard' || template.isSettledByInvoice === true) {
          throw new Error('invoice_settlement_required');
        }
        if (template.paymentSourceId &&
            String(template.paymentSourceId).trim() !== financialWalletId) {
          throw new Error('financial_source_mismatch');
        }
        const legacyFinancialWallet = financialWalletId === 'principal';
        if ((financialWallet.type && financialWallet.type !== 'individual') ||
            (financialWallet.ownerId && financialWallet.ownerId !== uid) ||
            (!financialWallet.type && !legacyFinancialWallet) ||
            (!financialWallet.ownerId && !legacyFinancialWallet)) {
          throw new Error('financial_wallet_access_denied');
        }

        if (occurrenceSnapshot.exists && occurrenceSnapshot.data()) {
          const occurrence = occurrenceSnapshot.data();
          if (occurrence.financialStatus === 'settled') {
            if (!operationSnapshot.exists || !operationSnapshot.data()) {
              throw new Error('financial_operation_missing');
            }
            return {transaction: occurrence, idempotent: true};
          }
          throw new Error('recurring_occurrence_state_conflict');
        }
        if (operationSnapshot.exists) throw new Error('financial_operation_conflict');

        const now = String(data?.settledAt || '').trim() || new Date().toISOString();
        if (Number.isNaN(new Date(now).getTime())) throw new Error('settlement_date_invalid');
        const settled = {
          ...template,
          id: occurrenceId,
          paidByMemberId: uid,
          paymentSourceId: financialWalletId,
          date: occurrenceDate,
          isRecurring: false,
          financialStatus: 'settled',
          financialSettledAt: now,
        };
        const amount = Number(template.value);
        const delta = template.type === 'income' ? amount : -amount;
        tx.update(financialWalletReference, {
          balance: admin.firestore.FieldValue.increment(delta),
          updatedAt: now,
        });
        tx.create(transactionReference, settled);
        tx.create(operationReference, {
          operationId: operationReference.id,
          transactionId: occurrenceId,
          recurringTemplateId,
          transactionPath: transactionReference.path,
          operationType: 'recurringTransactionSettlement',
          sourceType: 'wallet',
          sourceId: financialWalletId,
          paymentMethod: template.paymentMethod,
          amount,
          direction: template.type === 'income' ? 'credit' : 'debit',
          state: 'applied',
          version: 1,
          actorUserId: uid,
          appliedAt: now,
          createdAt: now,
        });
        return {transaction: settled, idempotent: false};
      });
    });
  });
  module.exports.transferBetweenWallets = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const fromId = String(data?.fromId || '').trim();
      const toId = String(data?.toId || '').trim();
      const operationId = String(data?.operationId || '').trim();
      const amount = Number(data?.amount);
      if (!uid || !fromId || !toId || !operationId ||
          !Number.isFinite(amount) || amount <= 0 ||
          Math.abs(amount * 100 - Math.round(amount * 100)) > 0.000001) {
        throw new Error('wallet_transfer_input_invalid');
      }
      if (fromId === toId) throw new Error('wallet_transfer_same_account');

      const accountReference = (id) => id === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc(id)
        : adminDb.collection('wallets').doc(id);
      const fromReference = accountReference(fromId);
      const toReference = accountReference(toId);
      const operationReference = adminDb.collection('users').doc(uid)
        .collection('accountTransfers').doc(operationId);

      return adminDb.runTransaction(async (tx) => {
        const [previousSnapshot, fromSnapshot, toSnapshot] = await Promise.all([
          tx.get(operationReference),
          tx.get(fromReference),
          tx.get(toReference),
        ]);
        if (previousSnapshot.exists && previousSnapshot.data()) {
          const previous = previousSnapshot.data();
          if (String(previous.fromId || '') !== fromId ||
              String(previous.toId || '') !== toId ||
              Number(previous.amount) !== amount) {
            throw new Error('wallet_transfer_operation_conflict');
          }
          return {operationId, idempotent: true};
        }
        if (!fromSnapshot.exists || !fromSnapshot.data() ||
            !toSnapshot.exists || !toSnapshot.data()) {
          throw new Error('wallet_transfer_account_not_found');
        }

        const source = fromSnapshot.data();
        const destination = toSnapshot.data();
        const sourceOwner = String(source.ownerId || uid).trim();
        const destinationOwner = String(destination.ownerId || uid).trim();
        if (sourceOwner !== uid || destinationOwner !== uid ||
            (source.type && source.type !== 'individual') ||
            (destination.type && destination.type !== 'individual') ||
            source.isArchived === true || destination.isArchived === true) {
          throw new Error('wallet_transfer_access_denied');
        }
        const sourceBalance = Number(source.balance);
        const destinationBalance = Number(destination.balance);
        if (!Number.isFinite(sourceBalance) || !Number.isFinite(destinationBalance)) {
          throw new Error('wallet_transfer_balance_invalid');
        }
        if (Math.round(sourceBalance * 100) < Math.round(amount * 100)) {
          throw new Error('wallet_transfer_insufficient_balance');
        }

        const now = new Date().toISOString();
        tx.update(fromReference, {
          balance: admin.firestore.FieldValue.increment(-amount),
          updatedAt: now,
        });
        tx.update(toReference, {
          balance: admin.firestore.FieldValue.increment(amount),
          updatedAt: now,
        });
        tx.create(operationReference, {
          fromId,
          toId,
          fromName: String(source.name || ''),
          toName: String(destination.name || ''),
          amount,
          date: now,
        });
        return {operationId, idempotent: false};
      });
    });
  });
  module.exports.confirmSettlementReceipt = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const settlementWalletId = String(data?.settlementWalletId || '').trim();
      const settlementId = String(data?.settlementId || '').trim();
      const transactionId = String(data?.transactionId || '').trim();
      const receiverWalletId = String(data?.receiverWalletId || '').trim();
      if (!uid || !settlementWalletId || !settlementId || !transactionId ||
          !receiverWalletId) throw new Error('settlement_receipt_input_invalid');

      const walletReference = adminDb.collection('wallets').doc(settlementWalletId);
      const settlementReference = walletReference.collection('settlements').doc(settlementId);
      const transactionReference = walletReference.collection('transactions').doc(transactionId);
      const operationReference = adminDb.collection('financialOperations')
        .doc(`${settlementId}:settlement-impact:v1`);
      const walletReferenceFor = (id) => id === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc(id)
        : adminDb.collection('wallets').doc(id);

      return adminDb.runTransaction(async (tx) => {
        const [settlementSnapshot, sharedWalletSnapshot, operationSnapshot] = await Promise.all([
          tx.get(settlementReference),
          tx.get(walletReference),
          tx.get(operationReference),
        ]);
        if (!settlementSnapshot.exists || !settlementSnapshot.data()) {
          throw new Error('settlement_not_found');
        }
        if (!sharedWalletSnapshot.exists || !sharedWalletSnapshot.data()) {
          throw new Error('settlement_wallet_not_found');
        }
        const settlement = settlementSnapshot.data();
        const sharedWallet = sharedWalletSnapshot.data();
        const members = Array.isArray(sharedWallet.memberIds) ? sharedWallet.memberIds : [];
        if (sharedWallet.type !== 'shared' || !members.includes(uid)) {
          throw new Error('settlement_wallet_access_denied');
        }
        if (String(settlement.toMemberId || '').trim() !== uid) {
          throw new Error('settlement_receiver_access_denied');
        }
        if (!['awaiting_confirmation', 'settled'].includes(settlement.status)) {
          throw new Error('settlement_state_invalid');
        }

        const payerWalletId = String(settlement.payerWalletId || '').trim();
        if (!payerWalletId || payerWalletId === receiverWalletId ||
            !Number.isFinite(Number(settlement.amount)) || Number(settlement.amount) <= 0) {
          throw new Error('settlement_financial_data_invalid');
        }
        const payerWalletReference = walletReferenceFor(payerWalletId);
        const receiverWalletReference = walletReferenceFor(receiverWalletId);
        const [payerSnapshot, receiverSnapshot, transactionSnapshot] = await Promise.all([
          tx.get(payerWalletReference),
          tx.get(receiverWalletReference),
          tx.get(transactionReference),
        ]);
        const validateIndividualOwner = (snapshot, ownerId) => {
          const wallet = snapshot.data();
          if (!snapshot.exists || !wallet ||
              (wallet.type && wallet.type !== 'individual') ||
              (wallet.ownerId && wallet.ownerId !== ownerId) ||
              (!wallet.ownerId && ownerId !== uid)) {
            throw new Error('settlement_wallet_owner_invalid');
          }
        };
        validateIndividualOwner(payerSnapshot, String(settlement.fromMemberId || '').trim());
        validateIndividualOwner(receiverSnapshot, uid);

        if (settlement.status === 'settled') {
          if (settlement.receiverWalletId !== receiverWalletId ||
              settlement.settlementTransactionId !== transactionId) {
            throw new Error('settlement_confirmation_conflict');
          }
          return {settlement, idempotent: true};
        }
        if (operationSnapshot.exists) throw new Error('settlement_operation_conflict');
        const now = String(data?.confirmedAt || '').trim() || new Date().toISOString();
        if (Number.isNaN(new Date(now).getTime())) throw new Error('settlement_date_invalid');
        const existingTransaction = transactionSnapshot.data();
        if (existingTransaction &&
            (existingTransaction.settlementId !== settlementId ||
             existingTransaction.walletId !== settlementWalletId ||
             Number(existingTransaction.value) !== Number(settlement.amount))) {
          throw new Error('settlement_transaction_conflict');
        }
        const settled = {
          ...settlement,
          id: settlementId,
          status: 'settled',
          settledAt: now,
          receiptConfirmedAt: now,
          receiptConfirmedByMemberId: uid,
          settlementTransactionId: transactionId,
          receiverWalletId,
          notes: data?.notes ?? settlement.notes ?? null,
        };
        const transaction = existingTransaction || {
          id: transactionId,
          description: 'Acerto de contas',
          value: Number(settlement.amount),
          type: 'expense',
          date: now,
          walletId: settlementWalletId,
          paidByMemberId: String(settlement.fromMemberId).trim(),
          purchaseFor: 'partner',
          splitType: 'custom',
          memberShares: {[String(settlement.toMemberId).trim()]: Number(settlement.amount)},
          isSettlement: true,
          settlementId,
          category: 'Acerto de contas',
          subcategory: 'Pagamento entre membros',
          items: [],
          financialStatus: 'settled',
          financialSettledAt: now,
        };
        tx.update(payerWalletReference, {
          balance: admin.firestore.FieldValue.increment(-Number(settlement.amount)),
          updatedAt: now,
        });
        tx.update(receiverWalletReference, {
          balance: admin.firestore.FieldValue.increment(Number(settlement.amount)),
          updatedAt: now,
        });
        tx.set(transactionReference, {...transaction, financialStatus: 'settled', financialSettledAt: now});
        tx.set(settlementReference, settled);
        tx.create(operationReference, {
          operationId: operationReference.id,
          settlementId,
          transactionId,
          operationType: 'settlementReceiptConfirmation',
          sourceId: payerWalletId,
          destinationId: receiverWalletId,
          amount: Number(settlement.amount),
          state: 'applied',
          version: 1,
          actorUserId: uid,
          appliedAt: now,
          createdAt: now,
        });
        return {settlement: settled, idempotent: false};
      });
    });
  });
  module.exports.payCreditCardInvoice = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const cardId = String(data?.cardId || '').trim();
      const invoiceId = String(data?.invoiceId || '').trim();
      const requestedWalletId = String(data?.walletId || '').trim();
      if (!uid || !cardId || !invoiceId) {
        throw new Error('invoice_payment_input_invalid');
      }

      const cardReference = adminDb.collection('creditCards').doc(cardId);
      const invoiceReference = cardReference.collection('invoices').doc(invoiceId);
      const operationReference = adminDb.collection('financialOperations')
        .doc(`${cardId}:${invoiceId}:invoice-payment:v1`);
      const walletReferenceFor = (walletId) => walletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc(walletId)
        : adminDb.collection('wallets').doc(walletId);

      return adminDb.runTransaction(async (tx) => {
        const [cardSnapshot, invoiceSnapshot, operationSnapshot] = await Promise.all([
          tx.get(cardReference),
          tx.get(invoiceReference),
          tx.get(operationReference),
        ]);
        if (!cardSnapshot.exists || !cardSnapshot.data()) throw new Error('credit_card_not_found');
        if (!invoiceSnapshot.exists || !invoiceSnapshot.data()) throw new Error('invoice_not_found');

        const card = cardSnapshot.data();
        const invoice = invoiceSnapshot.data();
        if (card.modality && card.modality !== 'credit') throw new Error('card_invoice_not_supported');
        if (String(card.ownerMemberId || '').trim() !== uid ||
            String(invoice.ownerMemberId || '').trim() !== uid ||
            String(invoice.cardId || '').trim() !== cardId) {
          throw new Error('invoice_access_denied');
        }
        if (invoice.status === 'paid') {
          return {invoice, idempotent: true};
        }
        if (!['open', 'closed'].includes(invoice.status)) throw new Error('invoice_state_invalid');
        const total = Number(invoice.total);
        if (!Number.isFinite(total) || total <= 0) throw new Error('invoice_amount_invalid');
        if (operationSnapshot.exists) throw new Error('invoice_payment_operation_conflict');

        const selectedWalletId = requestedWalletId || String(card.walletId || '').trim();
        if (!selectedWalletId) throw new Error('invoice_payment_wallet_required');
        const walletReference = walletReferenceFor(selectedWalletId);
        const walletSnapshot = await tx.get(walletReference);
        if (!walletSnapshot.exists || !walletSnapshot.data()) throw new Error('invoice_payment_wallet_not_found');
        const wallet = walletSnapshot.data();
        const legacyWallet = selectedWalletId === 'principal' && !wallet.ownerId && !wallet.type;
        if ((!legacyWallet && wallet.type !== 'individual') ||
            (!legacyWallet && wallet.ownerId !== uid) ||
            (wallet.isArchived === true)) {
          throw new Error('invoice_payment_wallet_access_denied');
        }
        const balance = Number(wallet.balance);
        if (!Number.isFinite(balance) || Math.round(balance * 100) < Math.round(total * 100)) {
          throw new Error('invoice_payment_insufficient_balance');
        }

        const paidAt = String(data?.paidAt || '').trim() || new Date().toISOString();
        if (Number.isNaN(new Date(paidAt).getTime())) throw new Error('invoice_payment_date_invalid');
        const paidInvoice = {
          ...invoice,
          id: invoiceId,
          status: 'paid',
          paidAt,
          paymentWalletId: selectedWalletId,
          updatedAt: paidAt,
        };
        tx.update(walletReference, {
          balance: admin.firestore.FieldValue.increment(-total),
          updatedAt: paidAt,
        });
        tx.update(cardReference, {
          usedLimit: admin.firestore.FieldValue.increment(-total),
          updatedAt: paidAt,
        });
        tx.set(invoiceReference, paidInvoice, {merge: true});
        tx.create(operationReference, {
          operationId: operationReference.id,
          cardId,
          invoiceId,
          operationType: 'creditCardInvoicePayment',
          sourceType: 'wallet',
          sourceId: selectedWalletId,
          destinationId: cardId,
          amount: total,
          state: 'applied',
          version: 1,
          actorUserId: uid,
          appliedAt: paidAt,
          createdAt: paidAt,
        });
        return {invoice: paidInvoice, idempotent: false};
      });
    });
  });
  module.exports.initializeCreditCardInvoice = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const cardId = String(data?.cardId || '').trim();
      const amount = Number(data?.amount);
      const referenceDate = new Date(String(data?.referenceDate || new Date().toISOString()));
      if (!uid || !cardId || !Number.isFinite(amount) || amount < 0 || Number.isNaN(referenceDate.getTime())) {
        throw new Error('invoice_initialization_input_invalid');
      }
      const cardReference = adminDb.collection('creditCards').doc(cardId);
      return adminDb.runTransaction(async (tx) => {
        const cardSnapshot = await tx.get(cardReference);
        if (!cardSnapshot.exists || !cardSnapshot.data()) throw new Error('credit_card_not_found');
        const card = cardSnapshot.data();
        if (String(card.ownerMemberId || '') !== uid || card.isActive === false ||
            (card.modality && card.modality !== 'credit') ||
            !Number.isInteger(Number(card.closingDay)) || !Number.isInteger(Number(card.dueDay))) {
          throw new Error('invoice_initialization_access_denied');
        }
        let referenceYear = referenceDate.getUTCFullYear();
        let referenceMonth = referenceDate.getUTCMonth() + 1;
        const closingDay = Number(card.closingDay);
        const dueDay = Number(card.dueDay);
        if (referenceDate.getUTCDate() > closingDay) {
          referenceMonth += 1;
          if (referenceMonth > 12) { referenceMonth = 1; referenceYear += 1; }
        }
        const daysInMonth = (year, month) => new Date(Date.UTC(year, month, 0)).getUTCDate();
        const closingDate = new Date(Date.UTC(referenceYear, referenceMonth - 1, Math.min(closingDay, daysInMonth(referenceYear, referenceMonth))));
        let dueYear = referenceYear;
        let dueMonth = referenceMonth;
        if (dueDay <= closingDay) {
          dueMonth += 1;
          if (dueMonth > 12) { dueMonth = 1; dueYear += 1; }
        }
        const dueDate = new Date(Date.UTC(dueYear, dueMonth - 1, Math.min(dueDay, daysInMonth(dueYear, dueMonth))));
        const invoiceId = `${String(referenceYear).padStart(4, '0')}-${String(referenceMonth).padStart(2, '0')}`;
        const invoiceReference = cardReference.collection('invoices').doc(invoiceId);
        const invoiceSnapshot = await tx.get(invoiceReference);
        const existing = invoiceSnapshot.exists ? invoiceSnapshot.data() : null;
        if (existing && existing.status === 'paid') throw new Error('invoice_already_paid');
        const previousInitialBalance = existing ? Number(existing.initialBalance || 0) : 0;
        const previousTotal = existing ? Number(existing.total || 0) : 0;
        const delta = amount - previousInitialBalance;
        const now = new Date().toISOString();
        const invoice = {
          id: invoiceId,
          cardId,
          ownerMemberId: String(card.ownerMemberId),
          referenceYear,
          referenceMonth,
          closingDate: existing?.closingDate || closingDate.toISOString(),
          dueDate: existing?.dueDate || dueDate.toISOString(),
          total: previousTotal + delta,
          initialBalance: amount,
          status: existing?.status || 'open',
          paidAt: existing?.paidAt || null,
          paymentWalletId: existing?.paymentWalletId || null,
          createdAt: existing?.createdAt || now,
          updatedAt: now,
        };
        tx.set(invoiceReference, invoice, {merge: true});
        if (delta !== 0) tx.update(cardReference, {usedLimit: admin.firestore.FieldValue.increment(delta), updatedAt: now});
        return invoice;
      });
    });
  });
  module.exports.correctSettledTransaction = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const action = String(data?.action || '').trim();
      const transactionId = String(data?.transactionId || '').trim();
      const transactionWalletId = String(data?.transactionWalletId || '').trim();
      if (!uid || !transactionId || !transactionWalletId ||
          !['valueCorrection', 'assignmentCorrection'].includes(action)) {
        throw new Error('financial_correction_input_invalid');
      }
      const transactionCollection = transactionWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('transactions')
        : adminDb.collection('wallets').doc(transactionWalletId).collection('transactions');
      const transactionWalletReference = transactionWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc('principal')
        : adminDb.collection('wallets').doc(transactionWalletId);
      const transactionReference = transactionCollection.doc(transactionId);
      const sourceReferenceFor = (id) => id === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc(id)
        : adminDb.collection('wallets').doc(id);
      return adminDb.runTransaction(async (tx) => {
        const transactionSnapshot = await tx.get(transactionReference);
        const transactionWalletSnapshot = await tx.get(transactionWalletReference);
        if (!transactionSnapshot.exists || !transactionSnapshot.data()) throw new Error('financial_transaction_not_found');
        if (!transactionWalletSnapshot.exists || !transactionWalletSnapshot.data()) throw new Error('transaction_wallet_not_found');
        const persisted = transactionSnapshot.data();
        const transactionWallet = transactionWalletSnapshot.data();
        const members = Array.isArray(transactionWallet.memberIds) ? transactionWallet.memberIds : [];
        const authorized = transactionWallet.type === 'shared'
          ? members.includes(uid)
          : (transactionWallet.ownerId || uid) === uid;
        if (!authorized || persisted.walletId !== transactionWalletId ||
            persisted.financialStatus !== 'settled') throw new Error('financial_correction_access_denied');
        if (persisted.paymentMethod === 'creditCard' || persisted.isSettledByInvoice === true) {
          throw new Error('credit_card_correction_not_supported');
        }
        const originalSourceId = String(persisted.paymentSourceId || '').trim();
        if (!originalSourceId || !['income', 'expense'].includes(persisted.type) ||
            !Number.isFinite(Number(persisted.value)) || Number(persisted.value) <= 0) {
          throw new Error('financial_correction_data_invalid');
        }
        const originalOperationReference = adminDb.collection('financialOperations')
          .doc(`${transactionId}:wallet-impact:v1`);
        const originalOperationSnapshot = await tx.get(originalOperationReference);
        if (!originalOperationSnapshot.exists || !originalOperationSnapshot.data()) {
          throw new Error('financial_original_operation_missing');
        }
        const originalOperation = originalOperationSnapshot.data();
        if (String(originalOperation.transactionId || '') !== transactionId ||
            String(originalOperation.sourceId || '') !== originalSourceId ||
            Number(originalOperation.amount) !== Number(persisted.value)) {
          throw new Error('financial_original_operation_conflict');
        }
        const originalPayerId = String(persisted.paidByMemberId || '').trim();
        const originalSource = (await tx.get(sourceReferenceFor(originalSourceId))).data();
        if (!originalSource ||
            (originalSource.type === 'individual' && originalSource.ownerId !== originalPayerId) ||
            (originalSource.type === 'shared' &&
             (!Array.isArray(originalSource.memberIds) || !originalSource.memberIds.includes(originalPayerId)))) {
          throw new Error('financial_original_source_access_denied');
        }

        const originalEffect = persisted.type === 'income' ? Number(persisted.value) : -Number(persisted.value);
        let updated = {...persisted};
        let operationSuffix;
        let newSourceId = originalSourceId;
        let newPayerId = String(persisted.paidByMemberId || '').trim();
        if (action === 'valueCorrection') {
          const newValue = Number(data?.newValue);
          if (!Number.isFinite(newValue) || newValue <= 0) throw new Error('financial_correction_value_invalid');
          operationSuffix = 'value';
          updated = {
            ...updated,
            value: newValue,
            description: String(data?.description ?? persisted.description),
            date: String(data?.date || persisted.date),
            dueDate: data?.dueDate ?? persisted.dueDate ?? null,
            category: String(data?.category ?? persisted.category ?? ''),
            subcategory: String(data?.subcategory ?? persisted.subcategory ?? ''),
            notes: data?.notes ?? persisted.notes ?? null,
            updatedAt: new Date().toISOString(),
          };
        } else {
          newSourceId = String(data?.newSourceWalletId || '').trim();
          newPayerId = String(data?.newPayerMemberId || '').trim();
          if (!newSourceId || !newPayerId) throw new Error('financial_assignment_input_invalid');
          operationSuffix = 'assignment';
          updated = {...updated, paymentSourceId: newSourceId, paidByMemberId: newPayerId, updatedAt: new Date().toISOString()};
        }
        const correctionReference = adminDb.collection('financialOperations')
          .doc(`${transactionId}:financial-correction:${operationSuffix}`);
        const correctionSnapshot = await tx.get(correctionReference);
        if (correctionSnapshot.exists && correctionSnapshot.data()) {
          const previousCorrection = correctionSnapshot.data();
          if (Number(previousCorrection.newAmount) !== Number(updated.value) ||
              String(previousCorrection.newSourceId || '') !== newSourceId ||
              String(previousCorrection.newPayerId || '') !== newPayerId) {
            throw new Error('financial_correction_operation_conflict');
          }
          return {transaction: updated, idempotent: true};
        }

        const originalSourceSnapshot = await tx.get(sourceReferenceFor(originalSourceId));
        if (!originalSourceSnapshot.exists || !originalSourceSnapshot.data()) throw new Error('financial_source_not_found');
        if (action === 'assignmentCorrection') {
          const newSourceSnapshot = await tx.get(sourceReferenceFor(newSourceId));
          if (!newSourceSnapshot.exists || !newSourceSnapshot.data()) throw new Error('financial_new_source_not_found');
          const newSource = newSourceSnapshot.data();
          if ((newSource.type && newSource.type !== 'individual' && newSource.type !== 'shared') ||
              (newSource.type === 'individual' && newSource.ownerId !== newPayerId) ||
              (newSource.type === 'shared' && !Array.isArray(newSource.memberIds) ||
               newSource.type === 'shared' && !newSource.memberIds.includes(newPayerId))) {
            throw new Error('financial_new_source_access_denied');
          }
          const newMembers = Array.isArray(newSource.memberIds) ? newSource.memberIds : [];
          if ((newSource.type === 'shared' && !newMembers.includes(uid)) ||
              (newSource.type === 'individual' && newSource.ownerId !== uid)) {
            throw new Error('financial_new_source_requester_denied');
          }
          if (newSourceId !== originalSourceId) {
            tx.update(sourceReferenceFor(originalSourceId), {balance: admin.firestore.FieldValue.increment(-originalEffect), updatedAt: updated.updatedAt});
            tx.update(sourceReferenceFor(newSourceId), {balance: admin.firestore.FieldValue.increment(originalEffect), updatedAt: updated.updatedAt});
          }
        } else {
          const newEffect = persisted.type === 'income' ? Number(updated.value) : -Number(updated.value);
          tx.update(sourceReferenceFor(originalSourceId), {balance: admin.firestore.FieldValue.increment(newEffect - originalEffect), updatedAt: updated.updatedAt});
        }
        tx.set(transactionReference, updated, {merge: true});
        tx.create(correctionReference, {
          operationId: correctionReference.id,
          transactionId,
          operationType: action,
          originalSourceId,
          newSourceId,
          originalAmount: Number(persisted.value),
          newAmount: Number(updated.value),
          newPayerId,
          state: 'applied',
          version: 1,
          actorUserId: uid,
          createdAt: updated.updatedAt,
        });
        return {transaction: updated, idempotent: false};
      });
    });
  });
  module.exports.reverseSettledTransaction = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const transactionId = String(data?.transactionId || '').trim();
      const transactionWalletId = String(data?.transactionWalletId || '').trim();
      const reason = String(data?.reason || '').trim();
      if (!uid || !transactionId || !transactionWalletId) {
        throw new Error('financial_reversal_input_invalid');
      }
      if (reason.length > 500) throw new Error('financial_reversal_reason_invalid');

      const transactionReference = transactionWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('transactions').doc(transactionId)
        : adminDb.collection('wallets').doc(transactionWalletId).collection('transactions').doc(transactionId);
      const transactionWalletReference = transactionWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc('principal')
        : adminDb.collection('wallets').doc(transactionWalletId);
      const reversalReference = adminDb.collection('financialOperations')
        .doc(`${transactionId}:financial-reversal:v1`);
      const sourceReferenceFor = (id) => id === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc(id)
        : adminDb.collection('wallets').doc(id);

      return adminDb.runTransaction(async (tx) => {
        const [transactionSnapshot, transactionWalletSnapshot, reversalSnapshot] = await Promise.all([
          tx.get(transactionReference),
          tx.get(transactionWalletReference),
          tx.get(reversalReference),
        ]);
        if (!transactionSnapshot.exists || !transactionSnapshot.data()) {
          throw new Error('financial_transaction_not_found');
        }
        if (!transactionWalletSnapshot.exists || !transactionWalletSnapshot.data()) {
          throw new Error('transaction_wallet_not_found');
        }
        const transaction = transactionSnapshot.data();
        const transactionWallet = transactionWalletSnapshot.data();
        const members = Array.isArray(transactionWallet.memberIds) ? transactionWallet.memberIds : [];
        const authorized = transactionWallet.type === 'shared'
          ? members.includes(uid)
          : (transactionWallet.ownerId || uid) === uid;
        if (!authorized || String(transaction.walletId || '') !== transactionWalletId) {
          throw new Error('financial_reversal_access_denied');
        }
        if (transaction.financialStatus === 'reversed') {
          if (reversalSnapshot.exists && reversalSnapshot.data()) {
            return {transaction, idempotent: true};
          }
          throw new Error('financial_reversal_record_missing');
        }
        if (!['settled', 'invoice'].includes(transaction.financialStatus) ||
            !['income', 'expense'].includes(transaction.type) ||
            !Number.isFinite(Number(transaction.value)) || Number(transaction.value) <= 0) {
          throw new Error('financial_reversal_state_invalid');
        }
        if (transaction.isSettlement === true) {
          throw new Error('financial_settlement_reversal_not_supported');
        }
        if (reversalSnapshot.exists) throw new Error('financial_reversal_conflict');

        const now = new Date().toISOString();
        const amount = Number(transaction.value);
        const isCardPurchase = transaction.paymentMethod === 'creditCard' ||
          transaction.financialStatus === 'invoice' ||
          transaction.isSettledByInvoice === true;
        let reversalKind = 'wallet';
        let sourceId = String(transaction.paymentSourceId || '').trim();
        let originalOperationReference;
        let cardReference;
        let chargeReference;
        let invoiceReference;
        let originalOperationSnapshot;
        let cardSnapshot;
        let chargeSnapshot;
        let invoiceSnapshot;
        let invoice;

        if (isCardPurchase) {
          if (transaction.type !== 'expense' || !sourceId) {
            throw new Error('financial_reversal_card_data_invalid');
          }
          cardReference = adminDb.collection('creditCards').doc(sourceId);
          chargeReference = cardReference.collection('charges').doc(transactionId);
          const cardOperationId = `${sourceId}:${transactionId}:${transaction.financialStatus === 'invoice' ? 'card-purchase' : 'balance-card-purchase'}:v1`;
          originalOperationReference = adminDb.collection('financialOperations').doc(cardOperationId);
          [cardSnapshot, chargeSnapshot, originalOperationSnapshot] = await Promise.all([
            tx.get(cardReference), tx.get(chargeReference), tx.get(originalOperationReference),
          ]);
          if (!cardSnapshot.exists || !cardSnapshot.data() ||
              !chargeSnapshot.exists || !chargeSnapshot.data() ||
              !originalOperationSnapshot.exists || !originalOperationSnapshot.data()) {
            throw new Error('financial_reversal_card_history_missing');
          }
          const card = cardSnapshot.data();
          const charge = chargeSnapshot.data();
          if (String(card.ownerMemberId || '') !== uid ||
              String(charge.transactionId || '') !== transactionId ||
              Number(charge.amount) !== amount ||
              String(originalOperationSnapshot.data().transactionId || '') !== transactionId ||
              Number(originalOperationSnapshot.data().amount) !== amount ||
              originalOperationSnapshot.data().state !== 'applied') {
            throw new Error('financial_reversal_card_conflict');
          }
          if (charge.reversedAt || originalOperationSnapshot.data().state === 'reversed') {
            throw new Error('financial_reversal_card_already_recorded');
          }
          if (transaction.financialStatus === 'invoice') {
            const invoiceId = String(charge.invoiceId || '');
            if (!invoiceId) throw new Error('financial_reversal_invoice_missing');
            invoiceReference = cardReference.collection('invoices').doc(invoiceId);
            invoiceSnapshot = await tx.get(invoiceReference);
            if (!invoiceSnapshot.exists || !invoiceSnapshot.data()) {
              throw new Error('financial_reversal_invoice_missing');
            }
            invoice = invoiceSnapshot.data();
            // Paying the invoice already debited a real wallet. Do not silently
            // rewrite a paid invoice; that needs a separate refund operation.
            if (invoice.status === 'paid') {
              throw new Error('financial_reversal_paid_invoice_requires_refund');
            }
            if (!['open', 'closed'].includes(invoice.status) ||
                Number(invoice.total) < amount) {
              throw new Error('financial_reversal_invoice_state_invalid');
            }
            reversalKind = 'creditCardPurchase';
          } else {
            if (card.modality !== 'balance' ||
                !Number.isFinite(Number(card.balanceAmount))) {
              throw new Error('financial_reversal_card_modality_invalid');
            }
            reversalKind = 'balanceCardPurchase';
          }
        } else {
          if (transaction.financialStatus !== 'settled' || !sourceId) {
            throw new Error('financial_reversal_source_missing');
          }
          originalOperationReference = adminDb.collection('financialOperations')
            .doc(`${transactionId}:wallet-impact:v1`);
          originalOperationSnapshot = await tx.get(originalOperationReference);
          if (!originalOperationSnapshot.exists || !originalOperationSnapshot.data()) {
            throw new Error('financial_original_operation_missing');
          }
          const originalOperation = originalOperationSnapshot.data();
          if (String(originalOperation.transactionId || '') !== transactionId ||
              String(originalOperation.sourceId || '') !== sourceId ||
              Number(originalOperation.amount) !== amount ||
              originalOperation.state !== 'applied') {
            throw new Error('financial_original_operation_conflict');
          }
          const payerId = String(transaction.paidByMemberId || '').trim();
          if (payerId && payerId !== uid) {
            throw new Error('financial_reversal_payer_required');
          }
          const sourceSnapshot = await tx.get(sourceReferenceFor(sourceId));
          if (!sourceSnapshot.exists || !sourceSnapshot.data()) {
            throw new Error('financial_source_not_found');
          }
          const source = sourceSnapshot.data();
          if ((source.type === 'individual' && source.ownerId && source.ownerId !== uid) ||
              (source.type === 'shared' &&
                (!Array.isArray(source.memberIds) || !source.memberIds.includes(uid)))) {
            throw new Error('financial_reversal_source_access_denied');
          }
        }

        const updated = {
          ...transaction,
          financialStatus: 'reversed',
          financialReversedAt: now,
          financialReversalOperationId: reversalReference.id,
          financialReversalReason: reason || null,
          updatedAt: now,
        };
        if (isCardPurchase) {
          const card = cardSnapshot.data();
          if (reversalKind === 'creditCardPurchase') {
            tx.update(invoiceReference, {
              total: Math.round((Number(invoice.total) - amount) * 100) / 100,
              updatedAt: now,
            });
            tx.update(cardReference, {
              usedLimit: admin.firestore.FieldValue.increment(-amount),
              updatedAt: now,
            });
          } else {
            tx.update(cardReference, {
              balanceAmount: admin.firestore.FieldValue.increment(amount),
              updatedAt: now,
            });
          }
          tx.set(chargeReference, {
            ...chargeSnapshot.data(),
            reversedAt: now,
            reversalOperationId: reversalReference.id,
            reversedByUserId: uid,
          }, {merge: true});
        } else {
          const delta = transaction.type === 'income' ? -amount : amount;
          tx.update(sourceReferenceFor(sourceId), {
            balance: admin.firestore.FieldValue.increment(delta),
            updatedAt: now,
          });
        }
        tx.set(transactionReference, updated, {merge: true});
        tx.create(reversalReference, {
          operationId: reversalReference.id,
          operationType: 'transactionReversal',
          transactionId,
          transactionPath: transactionReference.path,
          originalOperationId: originalOperationReference.id,
          reversalKind,
          sourceType: isCardPurchase ? 'creditCard' : 'wallet',
          sourceId,
          amount,
          originalType: transaction.type,
          originalFinancialStatus: transaction.financialStatus,
          reason: reason || null,
          state: 'applied',
          version: 1,
          actorUserId: uid,
          appliedAt: now,
          createdAt: now,
        });
        return {transaction: updated, idempotent: false};
      });
    });
  });

  module.exports.registerCreditCardPurchase = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const cardId = String(data?.cardId || '').trim();
      const transactionWalletId = String(data?.transactionWalletId || '').trim();
      const purchase = data?.transaction;
      const transactionId = String(purchase?.id || '').trim();
      const amount = Number(purchase?.value);
      if (!uid || !cardId || !transactionWalletId || !transactionId ||
          !Number.isFinite(amount) || amount <= 0) throw new Error('credit_purchase_input_invalid');
      const cardReference = adminDb.collection('creditCards').doc(cardId);
      const walletReference = transactionWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc('principal')
        : adminDb.collection('wallets').doc(transactionWalletId);
      const transactionReference = transactionWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('transactions').doc(transactionId)
        : adminDb.collection('wallets').doc(transactionWalletId).collection('transactions').doc(transactionId);
      const chargeReference = cardReference.collection('charges').doc(transactionId);
      const operationReference = adminDb.collection('financialOperations').doc(`${cardId}:${transactionId}:card-purchase:v1`);
      return adminDb.runTransaction(async (tx) => {
        const [cardSnapshot, walletSnapshot, chargeSnapshot, savedTransactionSnapshot, operationSnapshot] = await Promise.all([
          tx.get(cardReference), tx.get(walletReference), tx.get(chargeReference), tx.get(transactionReference), tx.get(operationReference),
        ]);
        if (!cardSnapshot.exists || !cardSnapshot.data()) throw new Error('credit_card_not_found');
        if (!walletSnapshot.exists || !walletSnapshot.data()) throw new Error('transaction_wallet_not_found');
        const card = cardSnapshot.data();
        const wallet = walletSnapshot.data();
        const members = Array.isArray(wallet.memberIds) ? wallet.memberIds : [];
        if (String(card.ownerMemberId || '') !== uid || card.isActive === false ||
            (card.modality && card.modality !== 'credit') ||
            (wallet.type === 'shared' ? !members.includes(uid) : (wallet.ownerId || uid) !== uid)) {
          throw new Error('credit_purchase_access_denied');
        }
        if (purchase.type !== 'expense' || purchase.paymentMethod !== 'creditCard' ||
            String(purchase.paymentSourceId || '') !== cardId || purchase.financialStatus !== 'invoice' ||
            String(purchase.paidByMemberId || '') !== uid || String(purchase.walletId || '') !== transactionWalletId) {
          throw new Error('credit_purchase_transaction_invalid');
        }
        const persisted = savedTransactionSnapshot.data();
        if (persisted && (Number(persisted.value) !== amount || persisted.walletId !== transactionWalletId ||
            persisted.paymentSourceId !== cardId || persisted.type !== 'expense')) {
          throw new Error('credit_purchase_transaction_conflict');
        }
        if (chargeSnapshot.exists && chargeSnapshot.data()) {
          const charge = chargeSnapshot.data();
          if (Number(charge.amount) !== amount || String(charge.transactionId || '') !== transactionId) throw new Error('credit_purchase_charge_conflict');
          const invoiceSnapshot = await tx.get(cardReference.collection('invoices').doc(String(charge.invoiceId || '')));
          if (!invoiceSnapshot.exists || !invoiceSnapshot.data()) throw new Error('credit_purchase_invoice_missing');
          return {invoice: invoiceSnapshot.data(), idempotent: true};
        }
        if (operationSnapshot.exists) throw new Error('credit_purchase_operation_conflict');
        const purchaseDate = new Date(String(purchase.date || ''));
        if (Number.isNaN(purchaseDate.getTime()) || !Number.isInteger(Number(card.closingDay)) || !Number.isInteger(Number(card.dueDay))) throw new Error('credit_purchase_billing_cycle_invalid');
        let year = purchaseDate.getUTCFullYear();
        let month = purchaseDate.getUTCMonth() + 1;
        if (purchaseDate.getUTCDate() > Number(card.closingDay)) { month += 1; if (month === 13) { month = 1; year += 1; } }
        const pad = (value) => String(value).padStart(2, '0');
        const invoiceId = `${year}-${pad(month)}`;
        const invoiceReference = cardReference.collection('invoices').doc(invoiceId);
        const invoiceSnapshot = await tx.get(invoiceReference);
        const current = invoiceSnapshot.data();
        if (current && current.status === 'paid') throw new Error('credit_purchase_invoice_paid');
        const now = new Date().toISOString();
        const daysInMonth = (targetYear, targetMonth) => new Date(Date.UTC(targetYear, targetMonth, 0)).getUTCDate();
        const closingDate = new Date(Date.UTC(year, month - 1, Math.min(Number(card.closingDay), daysInMonth(year, month)))).toISOString();
        const dueMonth = Number(card.dueDay) > Number(card.closingDay) ? month : month + 1;
        const dueYear = dueMonth === 13 ? year + 1 : year;
        const dueMonthNormalized = dueMonth === 13 ? 1 : dueMonth;
        const dueDate = new Date(Date.UTC(dueYear, dueMonthNormalized - 1, Math.min(Number(card.dueDay), daysInMonth(dueYear, dueMonthNormalized)))).toISOString();
        const invoice = current ? {...current, total: Number(current.total || 0) + amount, updatedAt: String(purchase.date)} : {
          id: invoiceId, cardId, ownerMemberId: String(card.ownerMemberId), referenceYear: year, referenceMonth: month,
          closingDate, dueDate,
          total: amount, initialBalance: 0, status: 'open', paidAt: null, paymentWalletId: null,
          createdAt: now, updatedAt: String(purchase.date),
        };
        tx.set(invoiceReference, invoice, {merge: true});
        tx.update(cardReference, {usedLimit: admin.firestore.FieldValue.increment(amount), updatedAt: String(purchase.date)});
        tx.create(chargeReference, {transactionId, invoiceId, amount, purchaseDate: String(purchase.date), createdAt: now});
        tx.set(transactionReference, purchase);
        tx.create(operationReference, {operationId: operationReference.id, cardId, transactionId, invoiceId, operationType: 'creditCardPurchase', amount, sourceType: 'creditCard', sourceId: cardId, state: 'applied', version: 1, actorUserId: uid, appliedAt: now, createdAt: now});
        return {invoice, idempotent: false};
      });
    });
  });
  module.exports.registerBalanceCardPurchase = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const cardId = String(data?.cardId || '').trim();
      const transactionWalletId = String(data?.transactionWalletId || '').trim();
      const purchase = data?.transaction;
      const transactionId = String(purchase?.id || '').trim();
      const amount = Number(purchase?.value);
      if (!uid || !cardId || !transactionWalletId || !transactionId || !Number.isFinite(amount) || amount <= 0) throw new Error('balance_purchase_input_invalid');
      const cardReference = adminDb.collection('creditCards').doc(cardId);
      const walletReference = transactionWalletId === 'principal' ? adminDb.collection('users').doc(uid).collection('wallets').doc('principal') : adminDb.collection('wallets').doc(transactionWalletId);
      const transactionReference = transactionWalletId === 'principal' ? adminDb.collection('users').doc(uid).collection('transactions').doc(transactionId) : adminDb.collection('wallets').doc(transactionWalletId).collection('transactions').doc(transactionId);
      const chargeReference = cardReference.collection('charges').doc(transactionId);
      const operationReference = adminDb.collection('financialOperations').doc(`${cardId}:${transactionId}:balance-card-purchase:v1`);
      return adminDb.runTransaction(async (tx) => {
        const [cardSnapshot, walletSnapshot, chargeSnapshot, transactionSnapshot, operationSnapshot] = await Promise.all([tx.get(cardReference), tx.get(walletReference), tx.get(chargeReference), tx.get(transactionReference), tx.get(operationReference)]);
        if (!cardSnapshot.exists || !cardSnapshot.data() || !walletSnapshot.exists || !walletSnapshot.data()) throw new Error('balance_purchase_document_missing');
        const card = cardSnapshot.data(); const wallet = walletSnapshot.data(); const members = Array.isArray(wallet.memberIds) ? wallet.memberIds : [];
        const sharedUse = wallet.type === 'shared' && members.includes(uid) && members.includes(String(card.ownerMemberId || '')) && card.sharedWithHousehold === true;
        if (card.modality !== 'balance' || card.isActive === false || (!sharedUse && String(card.ownerMemberId || '') !== uid) ||
            purchase.type !== 'expense' || purchase.paymentMethod !== 'creditCard' || String(purchase.paymentSourceId || '') !== cardId || purchase.financialStatus !== 'settled' || String(purchase.paidByMemberId || '') !== String(card.ownerMemberId || '') || String(purchase.walletId || '') !== transactionWalletId) throw new Error('balance_purchase_access_denied');
        const persisted = transactionSnapshot.data();
        if (persisted && (Number(persisted.value) !== amount || persisted.walletId !== transactionWalletId)) throw new Error('balance_purchase_transaction_conflict');
        if (chargeSnapshot.exists && chargeSnapshot.data()) {
          if (Number(chargeSnapshot.data().amount) !== amount) throw new Error('balance_purchase_charge_conflict');
          return {idempotent: true};
        }
        if (operationSnapshot.exists) throw new Error('balance_purchase_operation_conflict');
        if (Number(card.balanceAmount) < amount) throw new Error('balance_purchase_insufficient_balance');
        const now = new Date().toISOString();
        tx.update(cardReference, {balanceAmount: admin.firestore.FieldValue.increment(-amount)});
        tx.create(chargeReference, {transactionId, amount, purchaseDate: String(purchase.date || now), createdAt: now});
        tx.set(transactionReference, purchase);
        tx.create(operationReference, {operationId: operationReference.id, cardId, transactionId, operationType: 'balanceCardPurchase', amount, sourceType: 'creditCard', sourceId: cardId, state: 'applied', version: 1, actorUserId: uid, appliedAt: now, createdAt: now});
        return {idempotent: false};
      });
    });
  });
  module.exports.depositIntoWallet = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const walletId = String(data?.walletId || '').trim();
      const operationId = String(data?.operationId || '').trim();
      const amount = Number(data?.amount);
      if (!uid || !walletId || !operationId || !Number.isFinite(amount) || amount <= 0 ||
          Math.abs(amount * 100 - Math.round(amount * 100)) > 0.000001) {
        throw new Error('wallet_deposit_input_invalid');
      }
      const walletReference = walletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc('principal')
        : adminDb.collection('wallets').doc(walletId);
      const entryReference = adminDb.collection('users').doc(uid)
        .collection('transactions').doc(`deposit_${operationId}`);
      return adminDb.runTransaction(async (tx) => {
        const [walletSnapshot, entrySnapshot] = await Promise.all([
          tx.get(walletReference),
          tx.get(entryReference),
        ]);
        if (!walletSnapshot.exists || !walletSnapshot.data()) throw new Error('wallet_deposit_account_not_found');
        const wallet = walletSnapshot.data();
        const legacy = walletId === 'principal' && !wallet.ownerId && !wallet.type;
        if ((!legacy && wallet.type !== 'individual') ||
            (!legacy && wallet.ownerId !== uid) || wallet.isArchived === true) {
          throw new Error('wallet_deposit_access_denied');
        }
        if (entrySnapshot.exists && entrySnapshot.data()) {
          const previous = entrySnapshot.data();
          if (String(previous.walletId || '') !== walletId || Number(previous.value) !== amount) {
            throw new Error('wallet_deposit_operation_conflict');
          }
          return {idempotent: true};
        }
        const now = new Date().toISOString();
        const transaction = {
          id: entryReference.id,
          description: `Depósito em ${String(wallet.name || 'conta')}`,
          value: amount,
          type: 'income',
          date: now,
          walletId,
          paidByMemberId: uid,
          category: 'Outras receitas',
          subcategory: 'Depósito',
          paymentMethod: 'other',
          financialStatus: 'settled',
          financialSettledAt: now,
        };
        tx.update(walletReference, {
          balance: admin.firestore.FieldValue.increment(amount),
          updatedAt: now,
        });
        tx.create(entryReference, transaction);
        return {idempotent: false, transaction};
      });
    });
  });
  module.exports.moveSavingsGoalMoney = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const goalId = String(data?.goalId || '').trim();
      const walletId = String(data?.walletId || '').trim();
      const operationId = String(data?.operationId || '').trim();
      const movementType = String(data?.movementType || '').trim();
      const amount = Number(data?.amount);
      if (!uid || !goalId || !walletId || !operationId ||
          !['contribution', 'withdrawal'].includes(movementType) ||
          !Number.isFinite(amount) || amount <= 0) {
        throw new Error('goal_movement_input_invalid');
      }
      const goalReference = adminDb.collection('savingsGoals').doc(goalId);
      const walletReference = walletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc('principal')
        : adminDb.collection('wallets').doc(walletId);
      const movementReference = goalReference.collection('movements').doc(operationId);
      return adminDb.runTransaction(async (tx) => {
        const [goalSnapshot, walletSnapshot, movementSnapshot] = await Promise.all([
          tx.get(goalReference), tx.get(walletReference), tx.get(movementReference),
        ]);
        if (!goalSnapshot.exists || !goalSnapshot.data()) throw new Error('goal_not_found');
        if (!walletSnapshot.exists || !walletSnapshot.data()) throw new Error('goal_wallet_not_found');
        const goal = goalSnapshot.data();
        const wallet = walletSnapshot.data();
        const members = Array.isArray(goal.memberIds) ? goal.memberIds : [];
        if (!members.includes(uid) || (movementType === 'withdrawal' && String(goal.createdByUserId || '') !== uid)) {
          throw new Error('goal_access_denied');
        }
        const legacy = walletId === 'principal' && !wallet.ownerId && !wallet.type;
        if ((!legacy && wallet.type !== 'individual') || (!legacy && wallet.ownerId !== uid)) {
          throw new Error('goal_wallet_access_denied');
        }
        if (movementSnapshot.exists && movementSnapshot.data()) {
          const previous = movementSnapshot.data();
          if (String(previous.type || '') !== movementType || Number(previous.amount) !== amount || String(previous.walletId || '') !== walletId) {
            throw new Error('goal_movement_operation_conflict');
          }
          return {goal, idempotent: true};
        }
        const currentBalance = Number(wallet.balance);
        const savedAmount = Number(goal.savedAmount || 0);
        const targetAmount = Number(goal.targetAmount || 0);
        if (!Number.isFinite(currentBalance) || !Number.isFinite(savedAmount) || !Number.isFinite(targetAmount)) throw new Error('goal_financial_data_invalid');
        let updatedSavedAmount;
        if (movementType === 'contribution') {
          if (goal.status !== 'active') throw new Error('goal_not_active');
          if (amount > Math.max(0, targetAmount - savedAmount)) throw new Error('goal_target_exceeded');
          if (amount > currentBalance) throw new Error('goal_wallet_insufficient_balance');
          updatedSavedAmount = savedAmount + amount;
        } else {
          if (goal.status === 'archived' || amount > savedAmount) throw new Error('goal_withdrawal_invalid');
          updatedSavedAmount = savedAmount - amount;
        }
        const occurredAt = String(data?.occurredAt || '').trim() || new Date().toISOString();
        if (Number.isNaN(new Date(occurredAt).getTime())) throw new Error('goal_movement_date_invalid');
        const updatedGoal = {
          ...goal,
          savedAmount: updatedSavedAmount,
          status: updatedSavedAmount >= targetAmount ? 'completed' : 'active',
          updatedAt: occurredAt,
        };
        tx.update(walletReference, {
          balance: admin.firestore.FieldValue.increment(movementType === 'contribution' ? -amount : amount),
          updatedAt: occurredAt,
        });
        tx.set(goalReference, updatedGoal, {merge: true});
        tx.create(movementReference, {
          id: operationId,
          goalId,
          walletId,
          type: movementType,
          amount,
          createdByUserId: uid,
          occurredAt,
        });
        return {goal: updatedGoal, idempotent: false};
      });
    });
  });
} catch (_) {
  // Dependency-free domain tests can import this module without the Functions runtime.
}
