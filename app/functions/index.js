'use strict';
const {assertOwnerFinancialWritesOpen, readWritableCard} = require('./card-lifecycle');
const {planCardReceipt} = require('./card-receipt-proof');
const {stageSettlementSource, contributesToSettlement, advanceSettlementGraph} = require('./settlement-source');
const {transfersFor: settlementTransfersFor} = require('./settlement-source-reconciler');

const financialLedger = require('./financial-ledger');
const {createInvoiceLedgerService} = require('./invoice-ledger');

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
module.exports.financialLedger = financialLedger;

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
  const {FieldValue} = require('firebase-admin/firestore');
  if (!admin.apps.length) admin.initializeApp();
  const adminDb = admin.firestore();
  const adminAuth = admin.auth();
  const cardAccess = module.exports.createCardAccessService({db: adminDb, auth: adminAuth});
  const service = createPartnerInviteService({db: adminDb, auth: adminAuth, cardAccessService: cardAccess});
  const membership = module.exports.createMembershipService({db: adminDb, auth: adminAuth, cardAccessService: cardAccess});
  const sharing = cardAccess;
  const invoiceLedger = createInvoiceLedgerService({db: adminDb, auth: adminAuth, FieldValue});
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
  const personalResetPilot = require('./personal-reset-pilot');
  const privateReads = require('./v1-private-reads').createPrivateReads(adminDb);
  const goalAccess = require('./savings-goal-access').createSavingsGoalAccess(adminDb);
  const privateRead = method => onCall(async (data, context) =>
    call(context, async idToken => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      return privateReads[method](uid, data ?? {});
    }));
  module.exports.listV1Cards = privateRead('listCards');
  module.exports.getV1Card = privateRead('getCard');
  module.exports.listV1CardInvoices = privateRead('listInvoices');
  module.exports.listV1SharedCardInvoiceSummaries = privateRead('listSharedInvoiceSummaries');
  module.exports.getV1SharedProfiles = privateRead('profiles');
  module.exports.listV1SavingsGoals = privateRead('listSavingsGoals');
  const goalCall = method => onCall(async (data, context) =>
    call(context, async idToken => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      return goalAccess[method](uid, data ?? {});
    }));
  module.exports.getSavingsGoal = goalCall('get');
  module.exports.getSavingsGoalMovements = goalCall('movements');
  module.exports.createSavingsGoal = goalCall('create');
  module.exports.updateSavingsGoalMetadata = goalCall('update');
  module.exports.archiveSavingsGoal = goalCall('archive');
  module.exports.shareSavingsGoal = goalCall('share');
  module.exports.listMySettlements = privateRead('listSettlements');
  const {changeSettlementDeclaration} = require('./settlement-declaration');
  const declaration = action => onCall(async (data, context) =>
    call(context, async idToken => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      return changeSettlementDeclaration(adminDb, uid, data, action);
    }));
  module.exports.declareSettlementPayment = declaration('declare');
  module.exports.cancelSettlementPaymentDeclaration = declaration('cancel');
  module.exports.reconcileSharedSettlementSource = onCall(async (data, context) =>
    call(context, async idToken => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      if (!data || Object.keys(data).sort().join(',') !== 'sourceKey,sourceKind,walletId' ||
          typeof data.walletId !== 'string') {
        throw new Error('settlement_source_input_invalid');
      }
      return require('./settlement-source-reconciler')
        .reconcileSettlementSource(adminDb, uid, data.walletId, data.sourceKind, data.sourceKey);
    }));
  module.exports.recoverSharedSettlementSource = onCall(async (data, context) =>
    call(context, async idToken => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      if (!data || Object.keys(data).length !== 1 || typeof data.walletId !== 'string') {
        throw new Error('settlement_source_input_invalid');
      }
      return require('./settlement-source-reconciler')
        .recoverSettlementSource(adminDb, uid, data.walletId);
    }));
  const {bootstrapUserAccount} = require('./user-bootstrap');
  module.exports.bootstrapUserAccount = onCall(async (data, context) =>
    call(context, async idToken => {
      if (data != null && (typeof data !== 'object' || Array.isArray(data) || Object.keys(data).length)) {
        throw new Error('bootstrap_takes_no_account_data');
      }
      return bootstrapUserAccount(adminDb, await adminAuth.verifyIdToken(idToken));
    }));
  if (personalResetPilot.isIsolatedResetEmulator()) {
    module.exports.stepPersonalResetPilot = onCall(async (data, context) =>
      call(context, async idToken => {
        const {uid} = await adminAuth.verifyIdToken(idToken);
        return personalResetPilot.stepPersonalReset(adminDb, uid, data);
      }));
  }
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
  module.exports.recoverHouseholdCardAccess = onCall(async (data, context) =>
    call(context, (idToken) => membership.recoverCardAccess({walletId: data?.walletId, idToken})));
  module.exports.createCreditCard = onCall(async (data, context) =>
    call(context, async (idToken) => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      return require('./card-registration').registerCard(adminDb, {uid, data});
    }));
  module.exports.setCreditCardActive = onCall(async (data, context) =>
    call(context, async (idToken) => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      const cardId = String(data?.cardId || '').trim();
      if (!cardId || cardId.includes('/') || typeof data?.isActive !== 'boolean') {
        throw new Error('card_active_input_invalid');
      }
      const ref = adminDb.collection('creditCards').doc(cardId);
      return adminDb.runTransaction(async tx => {
        const card = await readWritableCard(adminDb, tx, ref);
        if (!card.exists || card.data().ownerMemberId !== uid) throw new Error('card_active_access_denied');
        if (card.data().isActive === data.isActive) return {idempotent: true};
        tx.update(ref, {isActive: data.isActive});
        return {idempotent: false};
      });
    }));
  module.exports.updateCreditCardDetails = onCall(async (data, context) =>
    call(context, async (idToken) => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      const {cardId, walletId, name, lastFourDigits, creditLimit, closingDay, dueDay,
        balanceAmount, sharedWithHousehold} = data || {};
      const validId = value => typeof value === 'string' && Boolean(value.trim()) && !value.includes('/');
      const validDay = value => Number.isInteger(value) && value >= 1 && value <= 31;
      if (!validId(cardId) || (walletId !== null && !validId(walletId)) ||
          typeof name !== 'string' || !name.trim() || typeof sharedWithHousehold !== 'boolean' ||
          (lastFourDigits !== null && (typeof lastFourDigits !== 'string' || !/^\d{4}$/.test(lastFourDigits)))) {
        throw new Error('card_details_input_invalid');
      }
      const ref = adminDb.collection('creditCards').doc(cardId);
      return adminDb.runTransaction(async tx => {
        const snapshot = await readWritableCard(adminDb, tx, ref);
        const card = snapshot.data();
        if (!card || card.ownerMemberId !== uid) throw new Error('card_owner_required');
        if ((card.sharedWithHousehold === true) !== sharedWithHousehold) throw new Error('card_sharing_conflict');
        const patch = {walletId, name: name.trim(), lastFourDigits};
        if (card.modality === 'balance') {
          if (!Number.isFinite(balanceAmount) || balanceAmount < 0) throw new Error('card_details_balance_invalid');
          patch.balanceAmount = balanceAmount;
        } else {
          if (!Number.isFinite(creditLimit) || creditLimit <= 0 || !validDay(closingDay) || !validDay(dueDay)) {
            throw new Error('card_details_credit_invalid');
          }
          Object.assign(patch, {creditLimit, closingDay, dueDay});
        }
        if (walletId !== null) {
          const walletRef = walletId === 'principal' ? adminDb.doc(`users/${uid}/wallets/principal`) : adminDb.doc(`wallets/${walletId}`);
          const wallet = (await tx.get(walletRef)).data();
          const owner = String(wallet?.ownerId ?? '').trim() || (walletId === 'principal' ? uid : '');
          const type = String(wallet?.type ?? '').trim() || (walletId === 'principal' ? 'individual' : '');
          if (!wallet || owner !== uid || type !== 'individual') {
            throw new Error('card_details_wallet_access_denied');
          }
        }
        tx.update(ref, patch);
        return {card: {...card, ...patch, id: ref.id}};
      });
    }));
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
          : transactionWallet.ownerId === uid ||
            (transactionWalletId === 'principal' && !transactionWallet.ownerId);
        if (!transactionAuthorized || obligation.walletId !== transactionWalletId) throw new Error('transaction_wallet_access_denied');
        if (financialWallet.type && financialWallet.type !== 'individual') throw new Error('financial_wallet_must_be_individual');
        if (financialWallet.ownerId && financialWallet.ownerId !== uid) throw new Error('financial_wallet_access_denied');
        if (financialWalletId !== 'principal' &&
            (!financialWallet.ownerId || !financialWallet.type)) throw new Error('financial_wallet_access_denied');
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
        await Promise.all([...new Set(transactionWallet.type === 'shared' ? members : [uid])]
          .map(member => assertOwnerFinancialWritesOpen(adminDb, tx, member)));

        const now = String(data?.settledAt || '').trim() || new Date().toISOString();
        if (Number.isNaN(new Date(now).getTime())) throw new Error('settlement_date_invalid');
        const amountCents = financialLedger.amountToCents(obligation.value, 'financial_value');
        const settled = {
          ...obligation,
          paidByMemberId: uid,
          paymentSourceId: financialWalletId,
          financialStatus: 'settled',
          financialSettledAt: now,
          // Settlement is the first ledger event. Pending legacy documents
          // always enter the versioned ledger at its initial revision.
          financialRevision: 0,
          financialLedgerVersion: financialLedger.LEDGER_VERSION,
        };
        const delta = obligation.type === 'income' ? Number(obligation.value) : -Number(obligation.value);
        tx.update(financialWalletReference, {balance: FieldValue.increment(delta), updatedAt: now});
        tx.set(transactionReference, settled, {merge: true});
        tx.create(operationReference, {
          operationId: operationReference.id,
          transactionId,
          transactionPath: transactionReference.path,
          operationType: 'transactionSettlement',
          sourceType: 'wallet',
          sourceId: financialWalletId,
          ...(obligation.paymentMethod == null ? {} : {paymentMethod: obligation.paymentMethod}),
          amount: Number(obligation.value),
          amountCents,
          direction: obligation.type === 'income' ? 'credit' : 'debit',
          state: 'applied',
          version: 1,
          ledgerVersion: financialLedger.LEDGER_VERSION,
          financialRevision: 0,
          commandId: `legacy-settlement:${transactionId}:v1`,
          actorUserId: uid,
          appliedAt: now,
          createdAt: now,
        });
        const reconciliationId = transactionWallet.type === 'shared' && contributesToSettlement(settled)
          ? await stageSettlementSource(adminDb, tx, {walletRef: transactionWalletSnapshot.ref,
            wallet: transactionWallet, transactionRefs: [transactionReference],
            kind: 'obligation-settlement', sourceId: transactionId, uid, now}) : null;
        return {transaction: settled, idempotent: false,
          reconciliationStatus: reconciliationId ? 'pending' : 'notRequired', reconciliationId};
      });
    });
  });
  module.exports.savePurchaseReceipt = onCall(async (data, context) =>
    call(context, async idToken => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      return require('./purchase-mutations').savePurchase(adminDb, uid, data?.purchase);
    }));
  module.exports.requestPurchaseDeletion = onCall(async (data, context) =>
    call(context, async idToken => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      return require('./purchase-mutations').requestPurchaseDeletion(adminDb, uid, data?.purchaseId);
    }));
  module.exports.mutatePurchaseItems = onCall(async (data, context) =>
    call(context, async idToken => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      return require('./purchase-item-mutations').mutatePurchaseItems(adminDb, uid, data);
    }));
  module.exports.createUnpostedTransactions = onCall(async (data, context) =>
    call(context, async idToken => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      return require('./unposted-transactions').createUnpostedTransactions(adminDb, uid, data);
    }));
  module.exports.updateTransactionDetails = onCall(async (data, context) =>
    call(context, async idToken => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      return require('./transaction-maintenance').updateTransactionDetails(adminDb, uid, data);
    }));
  module.exports.editRecurringOccurrence = onCall(async (data, context) =>
    call(context, async idToken => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      return require('./recurring-maintenance').editRecurringOccurrence(adminDb, uid, data);
    }));
  module.exports.migratePendingTransaction = onCall(async (data, context) =>
    call(context, async idToken => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      return require('./transaction-maintenance').migratePendingTransaction(adminDb, uid, data);
    }));
  module.exports.assignPendingTransaction = onCall(async (data, context) =>
    call(context, async idToken => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      return require('./transaction-maintenance').assignPendingTransaction(adminDb, uid, data);
    }));
  module.exports.deletePendingTransactions = onCall(async (data, context) =>
    call(context, async idToken => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      return require('./transaction-maintenance').deletePendingTransactions(adminDb, uid, data);
    }));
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
          : transactionWallet.ownerId === uid ||
            (transactionWalletId === 'principal' && !transactionWallet.ownerId);
        if (!transactionAuthorized) throw new Error('transaction_wallet_access_denied');
        if (financialWallet.type && financialWallet.type !== 'individual') {
          throw new Error('financial_wallet_must_be_individual');
        }
        if (financialWallet.ownerId && financialWallet.ownerId !== uid) {
          throw new Error('financial_wallet_access_denied');
        }
        if (financialWalletId !== 'principal' && (!financialWallet.ownerId || !financialWallet.type)) {
          throw new Error('financial_wallet_access_denied');
        }

        // Only the authenticated payer's individual wallet is debited here,
        // including when the transaction itself is stored in a shared wallet.
        await assertOwnerFinancialWritesOpen(adminDb, tx, uid);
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
          if (transaction.createdByUserId && transaction.createdByUserId !== uid) {
            throw new Error('financial_author_mismatch');
          }
          if (transaction.paidByMemberId && transaction.paidByMemberId !== uid) {
            throw new Error('financial_payer_mismatch');
          }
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
            if (!existingTransaction.exists ||
                (operation.transactionPath && operation.transactionPath !== transactionReference.path) ||
                operation.sourceId !== financialWalletId || Number(operation.amount) !== value ||
                operation.direction !== (type === 'income' ? 'credit' : 'debit')) {
              throw new Error('financial_operation_conflict');
            }
            returnedTransactions.push(existingTransaction.data());
            continue;
          }
          if (existingTransaction.exists) throw new Error('financial_transaction_conflict');
          const now = new Date().toISOString();
          const persisted = {...transaction, createdByUserId: uid, financialStatus: 'settled', paymentSourceId: financialWalletId, paidByMemberId: uid, financialSettledAt: transaction.financialSettledAt || now};
          writes.push({transactionReference, operationReference, transaction: persisted, transactionId, type, value, now});
          returnedTransactions.push(persisted);
          totalDelta += type === 'income' ? value : -value;
        }
        const now = new Date().toISOString();
        if (writes.length > 0) {
          tx.update(financialWalletReference, {balance: FieldValue.increment(totalDelta), updatedAt: now});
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
        const contributors = writes.filter(write => contributesToSettlement(write.transaction))
          .map(write => write.transactionReference);
        const reconciliationId = transactionWallet.type === 'shared' && contributors.length
          ? await stageSettlementSource(adminDb, tx, {walletRef: transactionWalletReference,
            wallet: transactionWallet, transactionRefs: contributors,
            kind: 'financial-creation', sourceId: inputTransactions.map(item => item.id).sort().join(':'),
            uid, now}) : null;
        return {transactions: returnedTransactions, idempotent: writes.length === 0,
          reconciliationStatus: reconciliationId ? 'pending' : 'notRequired', reconciliationId};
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
          : transactionWallet.ownerId === uid ||
            (transactionWalletId === 'principal' && !transactionWallet.ownerId);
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
            const operation = operationSnapshot.data();
            if (operation.transactionPath !== transactionReference.path ||
                operation.recurringTemplateId !== recurringTemplateId ||
                operation.sourceId !== financialWalletId ||
                occurrence.date !== occurrenceDate ||
                (data?.settledAt && operation.appliedAt !== data.settledAt)) {
              throw new Error('recurring_occurrence_replay_conflict');
            }
            return {transaction: occurrence, idempotent: true};
          }
          throw new Error('recurring_occurrence_state_conflict');
        }
        if (operationSnapshot.exists) throw new Error('financial_operation_conflict');
        await Promise.all([...new Set(transactionWallet.type === 'shared' ? members : [uid])]
          .map(member => assertOwnerFinancialWritesOpen(adminDb, tx, member)));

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
          balance: FieldValue.increment(delta),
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
        const reconciliationId = transactionWallet.type === 'shared' && contributesToSettlement(settled)
          ? await stageSettlementSource(adminDb, tx, {walletRef: transactionWalletReference,
            wallet: transactionWallet, transactionRefs: [transactionReference],
            kind: 'recurring-settlement', sourceId: occurrenceId, uid, now}) : null;
        return {transaction: settled, idempotent: false,
          reconciliationStatus: reconciliationId ? 'pending' : 'notRequired', reconciliationId};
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
        const isOwnedIndividual = (wallet, id) => {
          if (wallet.isArchived === true) return false;
          if (id === 'principal') {
            // Only this path is already scoped to the authenticated user.
            return (!wallet.ownerId || String(wallet.ownerId).trim() === uid) &&
              (!wallet.type || wallet.type === 'individual');
          }
          return String(wallet.ownerId || '').trim() === uid && wallet.type === 'individual';
        };
        if (!isOwnedIndividual(source, fromId) || !isOwnedIndividual(destination, toId)) {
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
        await assertOwnerFinancialWritesOpen(adminDb, tx, uid);

        const now = new Date().toISOString();
        tx.update(fromReference, {
          balance: FieldValue.increment(-amount),
          updatedAt: now,
        });
        tx.update(toReference, {
          balance: FieldValue.increment(amount),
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
  module.exports.getSettlementReceiptStatus = onCall(async (data, context) => {
    return call(context, async idToken => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      const {walletId, settlementId, receiverWalletId} = data || {};
      const validId = value => typeof value === 'string' && value.length > 0 && value.length <= 256 &&
        value.trim() === value && !value.includes('/') && value !== '.' && value !== '..';
      if (![uid, walletId, settlementId].every(validId) ||
          (receiverWalletId != null && !validId(receiverWalletId))) throw new Error('settlement_status_unavailable');
      const wallet = adminDb.collection('wallets').doc(walletId);
      return adminDb.runTransaction(async tx => {
        const [walletDoc, receiptDoc] = await tx.getAll(wallet, wallet.collection('settlements').doc(settlementId));
        const account = walletDoc.data();
        const receipt = receiptDoc.data();
        const members = account?.memberIds;
        if (account?.type !== 'shared' || !Array.isArray(members) || !members.includes(uid) || !receipt ||
            (receipt.walletId != null && receipt.walletId !== walletId) ||
            (receipt.id != null && receipt.id !== settlementId) ||
            ![receipt.fromMemberId, receipt.toMemberId].includes(uid) ||
            !['pending', 'awaiting_confirmation', 'settled', 'superseded'].includes(receipt.status)) {
          throw new Error('settlement_status_unavailable');
        }
        return {settlementId, status: receipt.status,
          ...(uid === receipt.toMemberId && receiverWalletId != null && receipt.status === 'settled'
            ? {destinationMatches: receipt.receiverWalletId === receiverWalletId} : {})};
      }, {readOnly: true});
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
      const expectedDeclarationRevision = data?.expectedDeclarationRevision;
      if (expectedDeclarationRevision != null &&
          (!Number.isSafeInteger(expectedDeclarationRevision) || expectedDeclarationRevision < 0)) {
        throw new Error('settlement_declaration_revision_invalid');
      }
      if (!uid || !settlementWalletId || !settlementId || !transactionId ||
          !receiverWalletId) throw new Error('settlement_receipt_input_invalid');

      const walletReference = adminDb.collection('wallets').doc(settlementWalletId);
      const settlementReference = walletReference.collection('settlements').doc(settlementId);
      const transactionReference = walletReference.collection('transactions').doc(transactionId);
      const operationReference = adminDb.collection('financialOperations')
        .doc(`${settlementId}:settlement-impact:v1`);
      const walletReferenceFor = (id, ownerId) => id === 'principal'
        ? adminDb.collection('users').doc(ownerId).collection('wallets').doc(id)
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
        // Old clients may confirm only records that predate versioned declarations.
        const declarationRevision = settlement.declarationRevision ?? 0;
        if (!Number.isSafeInteger(declarationRevision) || declarationRevision < 0 ||
            (expectedDeclarationRevision ?? 0) !== declarationRevision) {
          throw new Error('settlement_confirmation_declaration_conflict');
        }

        const payerWalletId = String(settlement.payerWalletId || '').trim();
        const payerId = String(settlement.fromMemberId || '').trim();
        if (!payerId || !members.includes(payerId) || payerId === uid ||
            !payerWalletId ||
            !Number.isFinite(Number(settlement.amount)) || Number(settlement.amount) <= 0) {
          throw new Error('settlement_financial_data_invalid');
        }
        const payerWalletReference = walletReferenceFor(payerWalletId, payerId);
        const receiverWalletReference = walletReferenceFor(receiverWalletId, uid);
        if (payerWalletReference.path === receiverWalletReference.path) {
          throw new Error('settlement_financial_data_invalid');
        }
        const [payerSnapshot, receiverSnapshot, transactionSnapshot] = await Promise.all([
          tx.get(payerWalletReference),
          tx.get(receiverWalletReference),
          tx.get(transactionReference),
        ]);
        const validateIndividualOwner = (snapshot, ownerId, id) => {
          const wallet = snapshot.data();
          if (!snapshot.exists || !wallet ||
              (wallet.type && wallet.type !== 'individual') ||
              (wallet.ownerId && wallet.ownerId !== ownerId) ||
              ((!wallet.ownerId || !wallet.type) && id !== 'principal')) {
            throw new Error('settlement_wallet_owner_invalid');
          }
        };
        validateIndividualOwner(payerSnapshot, payerId, payerWalletId);
        validateIndividualOwner(receiverSnapshot, uid, receiverWalletId);

        if (settlement.status === 'settled') {
          if (settlement.receiverWalletId !== receiverWalletId ||
              settlement.settlementTransactionId !== transactionId) {
            throw new Error('settlement_confirmation_conflict');
          }
          return {settlement, idempotent: true};
        }
        if (operationSnapshot.exists) throw new Error('settlement_operation_conflict');
        await Promise.all([...new Set(members)].map(member => assertOwnerFinancialWritesOpen(adminDb, tx, member)));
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
          balance: FieldValue.increment(-Number(settlement.amount)),
          updatedAt: now,
        });
        tx.update(receiverWalletReference, {
          balance: FieldValue.increment(Number(settlement.amount)),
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
  module.exports.payCreditCardInvoice = onCall(async (data, context) =>
    call(context, (idToken) => invoiceLedger.pay({data, idToken})));
  module.exports.reopenCreditCardInvoice = onCall(async (data, context) =>
    call(context, (idToken) => invoiceLedger.reopen({data, idToken})));
  module.exports.getInvoicePurchaseCorrectionContext = onCall(async (data, context) =>
    call(context, (idToken) => invoiceLedger.correctionContext({data, idToken})));
  module.exports.amendReopenedCreditCardPurchase = onCall(async (data, context) =>
    call(context, (idToken) => invoiceLedger.amendPurchase({data, idToken})));
  module.exports.closeCreditCardInvoice = onCall(async (data, context) =>
    call(context, (idToken) => invoiceLedger.close({data, idToken})));
  module.exports.getCreditCardInvoiceHistory = onCall(async (data, context) =>
    call(context, (idToken) => invoiceLedger.history({data, idToken})));
  module.exports.getCardPurchaseHistory = onCall(async (data, context) =>
    call(context, async (idToken) => {
      const {uid} = await adminAuth.verifyIdToken(idToken);
      const cardId = String(data?.cardId || '').trim();
      const invoiceId = String(data?.invoiceId || '').trim();
      const scopeWalletId = String(data?.scopeWalletId || '').trim();
      if (!uid || !cardId || cardId.includes('/') || invoiceId.includes('/') || scopeWalletId.includes('/')) {
        throw new Error('card_purchase_history_input_invalid');
      }
      return require('./card-history-access').readCardPurchases(adminDb, {
        cardId, uid, invoiceId, scopeWalletId, pageSize: data?.pageSize, afterChargeId: data?.afterChargeId,
      });
    }));
  module.exports.getCreditCardCreditHistory = onCall(async (data, context) =>
    call(context, (idToken) => invoiceLedger.creditHistory({data, idToken})));
  module.exports.payCardCreditRecovery = onCall(async (data, context) =>
    call(context, (idToken) => invoiceLedger.payRecovery({data, idToken})));
  module.exports.reverseCardCreditApplication = onCall(async (data, context) =>
    call(context, (idToken) => invoiceLedger.reverseApplication({data, idToken})));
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
        const cardSnapshot = await readWritableCard(adminDb, tx, cardReference);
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
          obligationAmountCents: financialLedger.amountToCents(previousTotal + delta, 'invoice_total'),
          paymentsAppliedCents: Number(existing?.paymentsAppliedCents || 0),
          residualAmountCents: financialLedger.amountToCents(previousTotal + delta, 'invoice_total') - Number(existing?.paymentsAppliedCents || 0),
          creditAmountCents: Number(existing?.creditAmountCents || 0),
          invoiceRevision: Number.isSafeInteger(Number(existing?.invoiceRevision)) ? Number(existing.invoiceRevision) : 0,
          initialBalance: amount,
          status: existing?.status || 'open',
          paidAt: existing?.paidAt || null,
          paymentWalletId: existing?.paymentWalletId || null,
          createdAt: existing?.createdAt || now,
          updatedAt: now,
        };
        tx.set(invoiceReference, invoice, {merge: true});
        if (delta !== 0) tx.update(cardReference, {usedLimit: FieldValue.increment(delta), updatedAt: now});
        return invoice;
      });
    });
  });
  // Versioned, append-only amendment for settled wallet transactions.  Card
  // transitions deliberately remain outside this callable: they need the
  // invoice/charge-specific protocol described by the financial contract.
  module.exports.amendSettledTransaction = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const transactionId = String(data?.transactionId || '').trim();
      const transactionWalletId = String(data?.transactionWalletId || '').trim();
      const reason = String(data?.reason || '').trim();
      const amendment = data?.amendment;
      if (!uid || !transactionId || !transactionWalletId || !amendment || typeof amendment !== 'object') {
        throw new Error('financial_amendment_input_invalid');
      }
      const transactionReference = transactionWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('transactions').doc(transactionId)
        : adminDb.collection('wallets').doc(transactionWalletId).collection('transactions').doc(transactionId);
      const transactionWalletReference = transactionWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc('principal')
        : adminDb.collection('wallets').doc(transactionWalletId);
      const sourceReferenceFor = (id, payerId) => id === 'principal'
        ? adminDb.collection('users').doc(payerId).collection('wallets').doc(id)
        : adminDb.collection('wallets').doc(id);

      return adminDb.runTransaction(async (tx) => {
        const transactionSnapshot = await tx.get(transactionReference);
        const transactionWalletSnapshot = await tx.get(transactionWalletReference);
        if (!transactionSnapshot.exists || !transactionSnapshot.data()) throw new Error('financial_transaction_not_found');
        if (!transactionWalletSnapshot.exists || !transactionWalletSnapshot.data()) throw new Error('transaction_wallet_not_found');
        const current = transactionSnapshot.data();
        const transactionWallet = transactionWalletSnapshot.data();
        const members = Array.isArray(transactionWallet.memberIds) ? transactionWallet.memberIds : [];
        const authorized = transactionWallet.type === 'shared'
          ? members.includes(uid)
          : (transactionWallet.ownerId || uid) === uid;
        if (!authorized || String(current.walletId || '') !== transactionWalletId) {
          throw new Error('financial_amendment_access_denied');
        }
        if (current.paymentMethod === 'creditCard' || current.financialStatus === 'invoice' ||
            current.isSettledByInvoice === true) throw new Error('credit_card_amendment_requires_invoice_flow');
        if (current.financialStatus !== 'settled') throw new Error('financial_amendment_only_settled');
        if (!['income', 'expense'].includes(current.type)) throw new Error('financial_amendment_data_invalid');

        const currentAmountCents = financialLedger.amountToCents(current.value, 'financial_value');
        const currentRevision = Number.isSafeInteger(Number(current.financialRevision)) && Number(current.financialRevision) >= 0
          ? Number(current.financialRevision) : 0;
        const requestedAmount = amendment.amount === undefined ? current.value : amendment.amount;
        const nextAmountCents = financialLedger.amountToCents(requestedAmount, 'amendment_amount');
        if (nextAmountCents <= 0) throw new Error('amendment_amount_invalid');
        const currentSourceId = String(current.paymentSourceId || '').trim();
        const currentPayerId = String(current.paidByMemberId || '').trim();
        const nextSourceId = String(amendment.paymentSourceId ?? currentSourceId).trim();
        const nextPayerId = String(amendment.paidByMemberId ?? currentPayerId).trim();
        const nextPaymentMethod = String(amendment.paymentMethod ?? current.paymentMethod ?? '').trim();
        const financialFields = ['amount', 'paymentSourceId', 'paidByMemberId', 'paymentMethod'];
        const financialChangeRequested = financialFields.some((field) => amendment[field] !== undefined);
        const metadataFields = ['description', 'date', 'dueDate', 'category', 'subcategory', 'notes'];
        const unsupportedField = Object.keys(amendment).some((field) => !financialFields.includes(field) && !metadataFields.includes(field));
        if (unsupportedField) throw new Error('financial_amendment_field_not_supported');
        if (nextPaymentMethod === 'creditCard' || !nextSourceId || !nextPayerId || !nextPaymentMethod) {
          throw new Error('financial_amendment_instrument_invalid');
        }
        if (financialChangeRequested && !reason) {
          throw new Error('financial_amendment_reason_required');
        }
        const command = financialLedger.buildCommand({
          commandId: data?.commandId,
          expectedRevision: data?.expectedRevision,
          operationType: financialChangeRequested ? 'financialAmendment' : 'financialMetadataAmendment',
          transactionId,
          amountCents: nextAmountCents,
          payload: {transactionWalletId, amendment, reason: financialChangeRequested ? reason : null},
        });
        const commandKey = financialLedger.fingerprint({commandId: command.commandId});
        const commandReference = adminDb.collection('financialCommands').doc(commandKey);
        const existingCommandSnapshot = await tx.get(commandReference);
        if (existingCommandSnapshot.exists && existingCommandSnapshot.data()) {
          const existingCommand = existingCommandSnapshot.data();
          financialLedger.assertIdempotentReplay({existingCommand, command});
          if (existingCommand.transactionId !== transactionId) throw new Error('financial_command_conflict');
          const replayOperation = existingCommand.operationId
            ? await tx.get(adminDb.collection('financialOperations').doc(existingCommand.operationId)) : null;
          if (!replayOperation?.exists || replayOperation.data()?.actorUserId !== uid) {
            throw new Error('financial_command_actor_mismatch');
          }
          return {
            transaction: existingCommand.resultTransaction,
            idempotent: true,
            completed: existingCommand.reconciliationStatus === 'notRequired',
            reconciliationStatus: existingCommand.reconciliationStatus,
            reconciliationId: existingCommand.reconciliationId || null,
          };
        }
        const originalOperationReference = adminDb.collection('financialOperations').doc(`${transactionId}:wallet-impact:v1`);
        const originalOperationSnapshot = await tx.get(originalOperationReference);
        if (!originalOperationSnapshot.exists || !originalOperationSnapshot.data()) {
          if (financialChangeRequested) throw new Error('financial_original_operation_missing');
        }
        const nextRevision = financialLedger.assertExpectedRevision({currentRevision, expectedRevision: command.expectedRevision});
        const now = new Date().toISOString();
        const next = {
          ...current,
          ...(amendment.description === undefined ? {} : {description: String(amendment.description)}),
          ...(amendment.date === undefined ? {} : {date: String(amendment.date)}),
          ...(amendment.dueDate === undefined ? {} : {dueDate: amendment.dueDate}),
          ...(amendment.category === undefined ? {} : {category: String(amendment.category)}),
          ...(amendment.subcategory === undefined ? {} : {subcategory: String(amendment.subcategory)}),
          ...(amendment.notes === undefined ? {} : {notes: amendment.notes}),
          ...(financialChangeRequested ? {
            value: nextAmountCents / financialLedger.CENTS_PER_UNIT,
            paymentSourceId: nextSourceId,
            paidByMemberId: nextPayerId,
            paymentMethod: nextPaymentMethod,
          } : {}),
          financialRevision: nextRevision,
          financialLedgerVersion: financialLedger.LEDGER_VERSION,
          financialAmendedAt: now,
          financialAmendedByUserId: uid,
          updatedAt: now,
        };
        const previousFinancialState = {
          value: current.value, amountCents: currentAmountCents, paymentSourceId: currentSourceId,
          paidByMemberId: currentPayerId, paymentMethod: current.paymentMethod,
        };
        const nextFinancialState = {
          value: next.value, amountCents: nextAmountCents, paymentSourceId: nextSourceId,
          paidByMemberId: nextPayerId, paymentMethod: nextPaymentMethod,
        };
        const effects = [];
        const resetOwners = new Set([uid, currentPayerId, ...(transactionWallet.type === 'shared' ? members : [])].filter(Boolean));
        if (financialChangeRequested) {
          const [currentSourceSnapshot, nextSourceSnapshot] = await Promise.all([
            tx.get(sourceReferenceFor(currentSourceId, currentPayerId)),
            tx.get(sourceReferenceFor(nextSourceId, nextPayerId)),
          ]);
          const assertSource = (snapshot, payerId, requesterMustHaveAccess) => {
            if (!snapshot.exists || !snapshot.data()) throw new Error('financial_source_not_found');
            const source = snapshot.data();
            const sourceMembers = Array.isArray(source.memberIds) ? source.memberIds : [];
            const payerAllowed = source.type === 'shared' ? sourceMembers.includes(payerId) : source.ownerId === payerId;
            const requesterAllowed = source.type === 'shared' ? sourceMembers.includes(uid) : source.ownerId === uid;
            if (!payerAllowed || (requesterMustHaveAccess && !requesterAllowed)) throw new Error('financial_source_access_denied');
          };
          assertSource(currentSourceSnapshot, currentPayerId, true);
          assertSource(nextSourceSnapshot, nextPayerId, true);
          resetOwners.add(nextPayerId);
          for (const snapshot of [currentSourceSnapshot, nextSourceSnapshot]) {
            const source = snapshot.data();
            if (source.type === 'shared' && Array.isArray(source.memberIds)) {
              for (const member of source.memberIds) resetOwners.add(member);
            }
          }
          await Promise.all([...resetOwners].map(owner => assertOwnerFinancialWritesOpen(adminDb, tx, owner)));
          const previousEffectCents = current.type === 'income' ? currentAmountCents : -currentAmountCents;
          const nextEffectCents = current.type === 'income' ? nextAmountCents : -nextAmountCents;
          if (currentSourceId === nextSourceId) {
            const deltaCents = nextEffectCents - previousEffectCents;
            if (deltaCents) tx.update(sourceReferenceFor(currentSourceId, currentPayerId), {balance: FieldValue.increment(deltaCents / financialLedger.CENTS_PER_UNIT), updatedAt: now});
            effects.push({instrumentType: 'wallet', instrumentId: currentSourceId, deltaCents});
          } else {
            tx.update(sourceReferenceFor(currentSourceId, currentPayerId), {balance: FieldValue.increment(-previousEffectCents / financialLedger.CENTS_PER_UNIT), updatedAt: now});
            tx.update(sourceReferenceFor(nextSourceId, nextPayerId), {balance: FieldValue.increment(nextEffectCents / financialLedger.CENTS_PER_UNIT), updatedAt: now});
            effects.push({instrumentType: 'wallet', instrumentId: currentSourceId, deltaCents: -previousEffectCents});
            effects.push({instrumentType: 'wallet', instrumentId: nextSourceId, deltaCents: nextEffectCents});
          }
        } else {
          await Promise.all([...resetOwners].map(owner => assertOwnerFinancialWritesOpen(adminDb, tx, owner)));
        }
        const reconciliationStatus = transactionWallet.type === 'shared' ? 'pending' : 'notRequired';
        const reconciliationReference = reconciliationStatus === 'pending'
          ? adminDb.collection('settlementReconciliations').doc(`${transactionWalletId}:${transactionId}:${nextRevision}`)
          : null;
        const operationReference = adminDb.collection('financialOperations').doc(`${transactionId}:financial-amendment:${nextRevision}`);
        const operation = financialLedger.ledgerOperation({
          operationId: operationReference.id, command, revision: nextRevision, now,
          extra: {transactionPath: transactionReference.path, actorUserId: uid, occurredAt: now,
            reason: financialChangeRequested ? reason : null,
            previousFinancialState, nextFinancialState, effects, reconciliationStatus},
        });
        tx.set(transactionReference, next, {merge: true});
        tx.create(operationReference, operation);
        if (reconciliationReference) {
          const graphRevision = advanceSettlementGraph(adminDb, tx, transactionWalletReference,
            transactionWallet, reconciliationReference.id, now);
          tx.create(reconciliationReference, {
            reconciliationId: reconciliationReference.id,
            walletId: transactionWalletId,
            sourceRevision: `${transactionId}:${nextRevision}`,
            transactionId,
            financialRevision: nextRevision,
            graphRevision,
            status: 'pending',
            operationId: operationReference.id,
            createdAt: now,
            updatedAt: now,
          });
        }
        tx.create(commandReference, {...command, operationId: operationReference.id, resultTransaction: next,
          reconciliationStatus, reconciliationId: reconciliationReference?.id || null, createdAt: now});
        return {transaction: next, idempotent: false, completed: reconciliationStatus === 'notRequired',
          reconciliationStatus, reconciliationId: reconciliationReference?.id || null};
      });
    });
  });
  module.exports.reconcileSettlementAmendment = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const uid = String((await adminAuth.verifyIdToken(idToken)).uid || '').trim();
      const reconciliationId = String(data?.reconciliationId || '').trim();
      if (!uid || !reconciliationId) throw new Error('settlement_reconciliation_input_invalid');
      const reconciliationReference = adminDb.collection('settlementReconciliations').doc(reconciliationId);
      try {
        return await adminDb.runTransaction(async (tx) => {
        const reconciliationSnapshot = await tx.get(reconciliationReference);
        if (!reconciliationSnapshot.exists) throw new Error('settlement_reconciliation_not_found');
        const reconciliation = reconciliationSnapshot.data();
        const walletReference = adminDb.collection('wallets').doc(String(reconciliation.walletId));
        const sourceTransactionReference = walletReference.collection('transactions').doc(String(reconciliation.transactionId));
        const [walletSnapshot, transactionSnapshots, settlementSnapshots] = await Promise.all([
          tx.get(walletReference), tx.get(walletReference.collection('transactions')),
          tx.get(walletReference.collection('settlements')),
        ]);
        const wallet = walletSnapshot.data();
        if (!wallet || !Array.isArray(wallet.memberIds) || !wallet.memberIds.includes(uid)) throw new Error('settlement_reconciliation_access_denied');
        if (reconciliation.status === 'applied') return {idempotent: true, reconciliation};
        if (reconciliation.status === 'superseded') {
          return {idempotent: true, reconciliation};
        }
        // A legacy amendment must never overwrite a newer wallet-wide projection.
        // It remains recoverable as failed rather than claiming that it was applied.
        if (Number(wallet.settlementGraphRevision || 0) > Number(reconciliation.graphRevision || 0)) {
          tx.update(reconciliationReference, {status: 'failed',
            failureCode: 'settlement_reconciliation_stale_graph',
            failedAt: new Date().toISOString(), updatedAt: new Date().toISOString()});
          return {idempotent: false, reconciliation: {...reconciliation, status: 'failed'}};
        }
        if (reconciliation.graphRevision != null &&
            (reconciliation.graphRevision !== wallet.settlementGraphRevision ||
              wallet.pendingSettlementReconciliationId !== reconciliationId)) {
          throw new Error('settlement_reconciliation_graph_conflict');
        }
        await Promise.all([...new Set(wallet.memberIds)].map(owner => assertOwnerFinancialWritesOpen(adminDb, tx, owner)));
        const sourceTransaction = transactionSnapshots.docs.find((doc) => doc.ref.path === sourceTransactionReference.path);
        if (!sourceTransaction || Number(sourceTransaction.data().financialRevision || 0) !== Number(reconciliation.financialRevision)) {
          tx.update(reconciliationReference, {status: 'failed', failureCode: 'settlement_reconciliation_stale_revision', failedAt: new Date().toISOString(), updatedAt: new Date().toISOString()});
          return {idempotent: false, reconciliation: {...reconciliation, status: 'failed'}};
        }
        const sourceOperationReference = adminDb.collection('financialOperations').doc(String(reconciliation.operationId || ''));
        const sourceOperationSnapshot = reconciliation.operationId ? await tx.get(sourceOperationReference) : null;
        if (!sourceOperationSnapshot || !sourceOperationSnapshot.exists) throw new Error('settlement_reconciliation_source_operation_missing');
        const sourceOperation = sourceOperationSnapshot.data();
        const transfers = settlementTransfersFor(transactionSnapshots.docs,
          settlementSnapshots.docs, reconciliation.walletId, wallet.memberIds);
        const now = new Date().toISOString();
        const pending = settlementSnapshots.docs.filter((doc) => ['pending', 'awaiting_confirmation'].includes(String(doc.data().status || '')));
        const active = new Set(); const settlementIds = [];
        for (const transfer of transfers) {
          const amountCents = transfer.amountCents;
          if (!amountCents) continue;
          const id = `${reconciliationId}:${transfer.fromMemberId}:${transfer.toMemberId}`;
          active.add(id); const reference = walletReference.collection('settlements').doc(id);
          const existing = pending.find((doc) => doc.id === id);
          if (!existing) tx.create(reference, {id, walletId: reconciliation.walletId, fromMemberId: transfer.fromMemberId, toMemberId: transfer.toMemberId, amount: amountCents / 100, amountCents, status: 'pending', createdAt: now, sourceRevision: reconciliation.sourceRevision, reconciliationId});
          settlementIds.push(id);
        }
        for (const old of pending) {
          if (active.has(old.id)) continue;
          const eventReference = walletReference.collection('settlementSupersessions').doc(`${reconciliationId}:${old.id}`);
          tx.update(old.ref, {status: 'superseded', supersededAt: now, supersededByReconciliationId: reconciliationId, supersededBySourceRevision: reconciliation.sourceRevision, supersessionReason: String(sourceOperation.reason || ''), supersededByUserId: uid});
          tx.create(eventReference, {eventId: eventReference.id, settlementId: old.id, reconciliationId, sourceRevision: reconciliation.sourceRevision, reason: String(sourceOperation.reason || ''), actorUserId: uid, occurredAt: now, operationType: 'settlementSuperseded'});
        }
        const operationReference = adminDb.collection('financialOperations').doc(`${reconciliationId}:settlement-reconciliation`);
        tx.create(operationReference, {operationId: operationReference.id, operationType: 'settlementReconciliation', reconciliationId, sourceRevision: reconciliation.sourceRevision, financialRevision: reconciliation.financialRevision, state: 'applied', settlementIds, occurredAt: now, actorUserId: uid});
        tx.update(reconciliationReference, {status: 'applied', settlementIds, reconciliationOperationId: operationReference.id, appliedAt: now, updatedAt: now});
        if (wallet.pendingSettlementReconciliationId === reconciliationId) {
          tx.update(walletReference, {pendingSettlementReconciliationId: null,
            lastAppliedSettlementReconciliationId: reconciliationId});
        }
        return {idempotent: false, reconciliation: {...reconciliation, status: 'applied', settlementIds}};
        });
      } catch (error) {
        // A Firestore transaction either commits every projection/event or none.
        // The separate failure marker is recoverable and never claims success.
        if (!['settlement_reconciliation_access_denied', 'personal_financial_reset_in_progress'].includes(error?.message)) {
          await adminDb.runTransaction(async (tx) => {
            const snapshot = await tx.get(reconciliationReference);
            if (!snapshot.exists || snapshot.data().status === 'applied') return;
            const previous = snapshot.data();
            const wallet = (await tx.get(adminDb.collection('wallets').doc(String(previous.walletId)))).data();
            if (!Array.isArray(wallet?.memberIds) || !wallet.memberIds.includes(uid)) return;
            await Promise.all([...new Set(wallet.memberIds)].map(owner => assertOwnerFinancialWritesOpen(adminDb, tx, owner)));
            tx.update(reconciliationReference, {status: 'failed', failureCode: String(error?.message || 'settlement_reconciliation_failed'), failedAt: new Date().toISOString(), failureCount: Number(previous.failureCount || 0) + 1, updatedAt: new Date().toISOString()});
          });
        }
        throw error;
      }
    });
  });
  module.exports.correctSettledTransaction = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      // The former two-action endpoint cannot represent sequential revisions
      // safely.  Fail closed for stale clients rather than applying a fixed-key
      // correction that can no longer be reconciled with the versioned ledger.
      // Current clients use amendSettledTransaction above.
      throw new Error('financial_legacy_correction_retired_use_amendment');
      /* c8 ignore start -- retained temporarily as an implementation reference
       * while deployed clients finish migrating to the versioned command. */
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
            tx.update(sourceReferenceFor(originalSourceId), {balance: FieldValue.increment(-originalEffect), updatedAt: updated.updatedAt});
            tx.update(sourceReferenceFor(newSourceId), {balance: FieldValue.increment(originalEffect), updatedAt: updated.updatedAt});
          }
        } else {
          const newEffect = persisted.type === 'income' ? Number(updated.value) : -Number(updated.value);
          tx.update(sourceReferenceFor(originalSourceId), {balance: FieldValue.increment(newEffect - originalEffect), updatedAt: updated.updatedAt});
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
      /* c8 ignore stop */
    });
  });
  module.exports.reverseSettledTransaction = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const transactionId = String(data?.transactionId || '').trim();
      const transactionWalletId = String(data?.transactionWalletId || '').trim();
      if (!uid || !transactionId || !transactionWalletId) {
        throw new Error('financial_reversal_input_invalid');
      }

      const transactionReference = transactionWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('transactions').doc(transactionId)
        : adminDb.collection('wallets').doc(transactionWalletId).collection('transactions').doc(transactionId);
      const transactionWalletReference = transactionWalletId === 'principal'
        ? adminDb.collection('users').doc(uid).collection('wallets').doc('principal')
        : adminDb.collection('wallets').doc(transactionWalletId);
      const reversalReference = adminDb.collection('financialOperations')
        .doc(`${transactionId}:wallet-reversal:v1`);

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
        if (transaction.paymentMethod === 'creditCard' ||
            transaction.financialStatus === 'invoice' ||
            transaction.isSettledByInvoice === true) {
          throw new Error('credit_card_reversal_requires_invoice_flow');
        }
        if (!['income', 'expense'].includes(transaction.type) ||
            !Number.isFinite(Number(transaction.value)) || Number(transaction.value) <= 0) {
          throw new Error('financial_reversal_data_invalid');
        }

        if (transaction.financialStatus === 'reversed') {
          if (!reversalSnapshot.exists || !reversalSnapshot.data()) {
            throw new Error('financial_reversal_record_missing');
          }
          if (String(transaction.paidByMemberId || '').trim() !== uid ||
              String(reversalSnapshot.data().actorUserId || '').trim() !== uid) {
            throw new Error('financial_reversal_payer_only');
          }
          return {transaction, idempotent: true};
        }
        if (transaction.financialStatus !== 'settled') {
          throw new Error('financial_reversal_only_settled');
        }
        if (reversalSnapshot.exists) {
          throw new Error('financial_reversal_operation_conflict');
        }

        const sourceId = String(transaction.paymentSourceId || '').trim();
        const payerId = String(transaction.paidByMemberId || '').trim();
        if (!sourceId || !payerId) throw new Error('financial_reversal_source_missing');
        if (payerId !== uid) throw new Error('financial_reversal_payer_only');
        const sourceReference = sourceId === 'principal'
          ? adminDb.collection('users').doc(uid).collection('wallets').doc('principal')
          : adminDb.collection('wallets').doc(sourceId);
        const sourceSnapshot = await tx.get(sourceReference);
        if (!sourceSnapshot.exists || !sourceSnapshot.data()) {
          throw new Error('financial_reversal_source_not_found');
        }
        const source = sourceSnapshot.data();
        if ((source.type === 'individual' && source.ownerId !== payerId) ||
            (source.type === 'shared' &&
             (!Array.isArray(source.memberIds) || !source.memberIds.includes(payerId)))) {
          throw new Error('financial_reversal_source_access_denied');
        }

        const financialRevision = Number.isInteger(Number(transaction.financialRevision))
          ? Number(transaction.financialRevision)
          : 0;
        const activeOperationReference = adminDb.collection('financialOperations').doc(
          financialRevision > 0
            ? `${transactionId}:financial-amendment:${financialRevision}`
            : `${transactionId}:wallet-impact:v1`,
        );
        const activeOperationSnapshot = await tx.get(activeOperationReference);
        if (!activeOperationSnapshot.exists || !activeOperationSnapshot.data()) {
          throw new Error('financial_active_operation_missing');
        }
        const activeOperation = activeOperationSnapshot.data();
        const expectedDirection = transaction.type === 'income' ? 'credit' : 'debit';
        const activeState = financialRevision > 0 ? activeOperation.nextFinancialState : null;
        const activeSourceId = financialRevision > 0
          ? String(activeState?.paymentSourceId || '')
          : String(activeOperation.sourceId || '');
        const activeAmountCents = financialRevision > 0
          ? Number(activeState?.amountCents)
          : financialLedger.amountToCents(activeOperation.amount);
        if (activeSourceId !== sourceId ||
            activeAmountCents !== financialLedger.amountToCents(transaction.value) ||
            (financialRevision === 0 && String(activeOperation.direction || '') !== expectedDirection) ||
            String(activeOperation.state || '') !== 'applied') {
          throw new Error('financial_original_operation_conflict');
        }

        const resetOwners = new Set([payerId, ...(transactionWallet.type === 'shared' ? members : []),
          ...(source.type === 'shared' && Array.isArray(source.memberIds) ? source.memberIds : [])]);
        await Promise.all([...resetOwners].map(owner => assertOwnerFinancialWritesOpen(adminDb, tx, owner)));

        const now = new Date().toISOString();
        const reversed = {
          ...transaction,
          financialStatus: 'reversed',
          financialReversedAt: now,
          updatedAt: now,
        };
        const originalDelta = transaction.type === 'income'
          ? Number(transaction.value) : -Number(transaction.value);
        tx.update(sourceReference, {
          balance: FieldValue.increment(-originalDelta),
          updatedAt: now,
        });
        tx.set(transactionReference, reversed, {merge: true});
        tx.create(reversalReference, {
          operationId: reversalReference.id,
          transactionId,
          transactionPath: transactionReference.path,
          reversesOperationId: activeOperationReference.id,
          operationType: 'transactionReversal',
          sourceType: 'wallet',
          sourceId,
          amount: Number(transaction.value),
          amountCents: activeAmountCents,
          direction: expectedDirection === 'credit' ? 'debit' : 'credit',
          state: 'applied',
          version: 1,
          actorUserId: uid,
          reversedAt: now,
          createdAt: now,
        });
        const reconciliationId = transactionWallet.type === 'shared' &&
          contributesToSettlement(transaction)
          ? stageSettlementSource(adminDb, tx, {walletRef: transactionWalletReference,
            wallet: transactionWallet, transactionRefs: [transactionReference],
            kind: 'financial-reversal', sourceId: reversalReference.id, uid, now}) : null;
        return {transaction: reversed, idempotent: false,
          reconciliationStatus: reconciliationId ? 'pending' : 'notRequired', reconciliationId};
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
      const cardAccessReference = adminDb.collection('creditCardAccess').doc(uid).collection('cards').doc(cardId);
      const operationReference = adminDb.collection('financialOperations').doc(`${cardId}:${transactionId}:card-purchase:v1`);
      return adminDb.runTransaction(async (tx) => {
        const [cardSnapshot, walletSnapshot, chargeSnapshot, savedTransactionSnapshot, operationSnapshot, accessSnapshot] = await Promise.all([
          readWritableCard(adminDb, tx, cardReference), tx.get(walletReference), tx.get(chargeReference), tx.get(transactionReference), tx.get(operationReference), tx.get(cardAccessReference),
        ]);
        if (!cardSnapshot.exists || !cardSnapshot.data()) throw new Error('credit_card_not_found');
        if (!walletSnapshot.exists || !walletSnapshot.data()) throw new Error('transaction_wallet_not_found');
        const card = cardSnapshot.data();
        const wallet = walletSnapshot.data();
        const members = Array.isArray(wallet.memberIds) ? wallet.memberIds : [];
        const ownerMemberId = String(card.ownerMemberId || '').trim();
        const access = accessSnapshot.data() || {};
        const isOwner = ownerMemberId === uid;
        const householdAccess = accessSnapshot.exists && access.status === 'active' &&
          access.cardId === cardId && access.authorizedUid === uid &&
          access.householdWalletId === transactionWalletId;
        const hasWalletAccess = wallet.type === 'shared' ? members.includes(uid) :
          transactionWalletId === 'principal'
            ? (!wallet.type || wallet.type === 'individual') && (!wallet.ownerId || wallet.ownerId === uid)
            : wallet.type === 'individual' && wallet.ownerId === uid;
        if ((!isOwner && !householdAccess) || card.isActive === false ||
            (card.modality && card.modality !== 'credit') ||
            !hasWalletAccess) {
          throw new Error('credit_purchase_access_denied');
        }
        if (!isOwner && (wallet.type !== 'shared' || card.sharedWithHousehold !== true ||
            !members.includes(ownerMemberId) || String(card.householdWalletId || '') !== transactionWalletId)) {
          throw new Error('credit_purchase_access_denied');
        }
        if (purchase.type !== 'expense' || purchase.paymentMethod !== 'creditCard' ||
            String(purchase.paymentSourceId || '') !== cardId || purchase.financialStatus !== 'invoice' ||
            String(purchase.paidByMemberId || '') !== ownerMemberId || String(purchase.walletId || '') !== transactionWalletId ||
            (purchase.cardUsedByMemberId != null && String(purchase.cardUsedByMemberId) !== uid)) {
          throw new Error('credit_purchase_transaction_invalid');
        }
        const isSharedCardPurchase = wallet.type === 'shared' && card.sharedWithHousehold === true &&
          String(card.householdWalletId || '') === transactionWalletId;
        const rawShares = purchase.memberShares && typeof purchase.memberShares === 'object' ? purchase.memberShares : {};
        const responsibilityEntries = Object.entries(rawShares);
        let responsibilityStatus = null;
        let memberShares = rawShares;
        let splitType = purchase.splitType || 'none';
        if (isSharedCardPurchase) {
          if (responsibilityEntries.length) {
            if (!isOwner) throw new Error('card_responsibility_owner_required');
            let allocatedCents = 0;
            memberShares = {};
            for (const [memberId, rawValue] of responsibilityEntries) {
              if (!members.includes(memberId)) throw new Error('card_responsibility_member_invalid');
              const cents = financialLedger.amountToCents(rawValue, 'card_responsibility');
              if (cents <= 0) throw new Error('card_responsibility_invalid');
              allocatedCents += cents;
              memberShares[memberId] = cents / financialLedger.CENTS_PER_UNIT;
            }
            if (allocatedCents !== financialLedger.amountToCents(amount, 'credit_purchase_amount')) throw new Error('card_responsibility_total_invalid');
            responsibilityStatus = 'defined';
            splitType = 'custom';
          } else {
            responsibilityStatus = 'pendingOwnerDefinition';
            memberShares = {};
            splitType = 'none';
          }
        }
        const nextPurchase = {...purchase, paidByMemberId: ownerMemberId, cardUsedByMemberId: uid,
          memberShares, splitType,
          ...(responsibilityStatus ? {responsibilityStatus,
            ...(responsibilityStatus === 'defined' ? {responsibilityDefinedByMemberId: ownerMemberId, responsibilityDefinedAt: new Date().toISOString()} : {})} : {})};
        const persisted = savedTransactionSnapshot.data();
        if (persisted && (Number(persisted.value) !== amount || persisted.walletId !== transactionWalletId ||
            persisted.paymentSourceId !== cardId || persisted.type !== 'expense' ||
            String(persisted.cardUsedByMemberId || '') !== uid || String(persisted.paidByMemberId || '') !== ownerMemberId ||
            financialLedger.fingerprint(persisted.memberShares || {}) !== financialLedger.fingerprint(memberShares))) {
          throw new Error('credit_purchase_transaction_conflict');
        }
        const receiptPlan = await planCardReceipt(adminDb, tx, {receipt: data?.receipt, uid, wallet,
          walletId: transactionWalletId, purchase, cardRef: cardReference, chargeRef: chargeReference,
          transactionRef: transactionReference, operationRef: operationReference, chargeSnapshot,
          transactionSnapshot: savedTransactionSnapshot, operationSnapshot});
        if (chargeSnapshot.exists && chargeSnapshot.data()) {
          const charge = chargeSnapshot.data();
          if (Number(charge.amount) !== amount || String(charge.transactionId || '') !== transactionId) throw new Error('credit_purchase_charge_conflict');
          const invoiceSnapshot = await tx.get(cardReference.collection('invoices').doc(String(charge.invoiceId || '')));
          if (!invoiceSnapshot.exists || !invoiceSnapshot.data()) throw new Error('credit_purchase_invoice_missing');
          return {invoice: invoiceSnapshot.data(), idempotent: true,
            reconciliationStatus: contributesToSettlement(persisted)
              ? 'pending' : 'notRequired'};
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
        const nextInvoiceTotalCents = financialLedger.amountToCents(Number(current?.total || 0) + amount, 'invoice_total');
        const invoice = current ? {...current, total: nextInvoiceTotalCents / 100,
          obligationAmountCents: nextInvoiceTotalCents,
          residualAmountCents: nextInvoiceTotalCents - Number(current.paymentsAppliedCents || 0),
          updatedAt: String(purchase.date)} : {
          id: invoiceId, cardId, ownerMemberId: String(card.ownerMemberId), referenceYear: year, referenceMonth: month,
          closingDate, dueDate,
          total: amount, obligationAmountCents: nextInvoiceTotalCents, paymentsAppliedCents: 0,
          residualAmountCents: nextInvoiceTotalCents, creditAmountCents: 0, invoiceRevision: 0,
          initialBalance: 0, status: 'open', paidAt: null, paymentWalletId: null,
          createdAt: now, updatedAt: String(purchase.date),
        };
        tx.set(invoiceReference, invoice, {merge: true});
        tx.update(cardReference, {usedLimit: FieldValue.increment(amount), updatedAt: String(purchase.date)});
        tx.create(chargeReference, {transactionId, invoiceId, amount, amountCents: financialLedger.amountToCents(amount, 'credit_purchase_amount'), purchaseDate: String(purchase.date), cardUsedByMemberId: uid, paidByMemberId: ownerMemberId, responsibilityStatus, createdAt: now});
        tx.set(transactionReference, nextPurchase);
        tx.create(operationReference, {operationId: operationReference.id, cardId, transactionId, transactionPath: transactionReference.path, invoiceId, operationType: 'creditCardPurchase', amount, amountCents: financialLedger.amountToCents(amount, 'credit_purchase_amount'), sourceType: 'creditCard', sourceId: cardId, state: 'applied', version: 1, actorUserId: uid, cardUsedByMemberId: uid, paidByMemberId: ownerMemberId, responsibilityStatus, responsibilityAfter: memberShares, appliedAt: now, createdAt: now});
        const reconciliationId = wallet.type === 'shared' && contributesToSettlement(nextPurchase)
          ? await stageSettlementSource(adminDb, tx, {walletRef: walletReference, wallet,
            transactionRefs: [transactionReference], kind: 'credit-card-purchase',
            sourceId: `${cardId}:${transactionId}`, uid, now}) : null;
        receiptPlan?.write(now);
        return {invoice, idempotent: false, reconciliationStatus: reconciliationId ? 'pending' : 'notRequired',
          reconciliationId};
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
      const cardAccessReference = adminDb.collection('creditCardAccess').doc(uid).collection('cards').doc(cardId);
      const operationReference = adminDb.collection('financialOperations').doc(`${cardId}:${transactionId}:balance-card-purchase:v1`);
      return adminDb.runTransaction(async (tx) => {
        const [cardSnapshot, walletSnapshot, chargeSnapshot, transactionSnapshot, operationSnapshot, accessSnapshot] = await Promise.all([readWritableCard(adminDb, tx, cardReference), tx.get(walletReference), tx.get(chargeReference), tx.get(transactionReference), tx.get(operationReference), tx.get(cardAccessReference)]);
        if (!cardSnapshot.exists || !cardSnapshot.data() || !walletSnapshot.exists || !walletSnapshot.data()) throw new Error('balance_purchase_document_missing');
        const card = cardSnapshot.data(); const wallet = walletSnapshot.data(); const members = Array.isArray(wallet.memberIds) ? wallet.memberIds : [];
        const ownerMemberId = String(card.ownerMemberId || '').trim(); const access = accessSnapshot.data() || {};
        const sharedUse = wallet.type === 'shared' && members.includes(uid) && members.includes(ownerMemberId) && card.sharedWithHousehold === true && String(card.householdWalletId || '') === transactionWalletId;
        const householdAccess = accessSnapshot.exists && access.status === 'active' && access.cardId === cardId && access.authorizedUid === uid && access.householdWalletId === transactionWalletId;
        const hasWalletAccess = wallet.type === 'shared' ? members.includes(uid) :
          transactionWalletId === 'principal'
            ? (!wallet.type || wallet.type === 'individual') && (!wallet.ownerId || wallet.ownerId === uid)
            : wallet.type === 'individual' && wallet.ownerId === uid;
        if (card.modality !== 'balance' || card.isActive === false || (!householdAccess && ownerMemberId !== uid) ||
            !hasWalletAccess || (!ownerMemberId && ownerMemberId !== uid) || (!sharedUse && ownerMemberId !== uid) ||
            purchase.type !== 'expense' || purchase.paymentMethod !== 'creditCard' || String(purchase.paymentSourceId || '') !== cardId || purchase.financialStatus !== 'settled' || String(purchase.paidByMemberId || '') !== ownerMemberId || String(purchase.walletId || '') !== transactionWalletId ||
            (purchase.cardUsedByMemberId !== undefined && String(purchase.cardUsedByMemberId || '') !== uid)) throw new Error('balance_purchase_access_denied');
        const rawShares = purchase.memberShares && typeof purchase.memberShares === 'object' ? purchase.memberShares : {};
        const entries = Object.entries(rawShares); let responsibilityStatus = null; let memberShares = rawShares; let splitType = purchase.splitType || 'none';
        if (sharedUse) {
          if (entries.length) {
            if (uid !== ownerMemberId) throw new Error('card_responsibility_owner_required');
            let totalCents = 0; memberShares = {};
            for (const [memberId, rawValue] of entries) {
              if (!members.includes(memberId)) throw new Error('card_responsibility_member_invalid');
              const cents = financialLedger.amountToCents(rawValue, 'card_responsibility');
              if (cents <= 0) throw new Error('card_responsibility_invalid');
              totalCents += cents; memberShares[memberId] = cents / financialLedger.CENTS_PER_UNIT;
            }
            if (totalCents !== financialLedger.amountToCents(amount, 'balance_purchase_amount')) throw new Error('card_responsibility_total_invalid');
            responsibilityStatus = 'defined'; splitType = 'custom';
          } else { responsibilityStatus = 'pendingOwnerDefinition'; memberShares = {}; splitType = 'none'; }
        }
        const nextPurchase = {...purchase, paidByMemberId: ownerMemberId, cardUsedByMemberId: uid, memberShares, splitType,
          ...(responsibilityStatus ? {responsibilityStatus, ...(responsibilityStatus === 'defined' ? {responsibilityDefinedByMemberId: ownerMemberId, responsibilityDefinedAt: new Date().toISOString()} : {})} : {})};
        const persisted = transactionSnapshot.data();
        if (persisted && (Number(persisted.value) !== amount || persisted.walletId !== transactionWalletId || String(persisted.cardUsedByMemberId || '') !== uid || String(persisted.paidByMemberId || '') !== ownerMemberId || financialLedger.fingerprint(persisted.memberShares || {}) !== financialLedger.fingerprint(memberShares))) throw new Error('balance_purchase_transaction_conflict');
        const receiptPlan = await planCardReceipt(adminDb, tx, {receipt: data?.receipt, uid, wallet,
          walletId: transactionWalletId, purchase, cardRef: cardReference, chargeRef: chargeReference,
          transactionRef: transactionReference, operationRef: operationReference, chargeSnapshot,
          transactionSnapshot, operationSnapshot});
        if (chargeSnapshot.exists && chargeSnapshot.data()) {
          if (Number(chargeSnapshot.data().amount) !== amount) throw new Error('balance_purchase_charge_conflict');
          return {idempotent: true};
        }
        if (operationSnapshot.exists) throw new Error('balance_purchase_operation_conflict');
        if (Number(card.balanceAmount) < amount) throw new Error('balance_purchase_insufficient_balance');
        const now = new Date().toISOString();
        tx.update(cardReference, {balanceAmount: FieldValue.increment(-amount)});
        tx.create(chargeReference, {transactionId, amount, amountCents: financialLedger.amountToCents(amount, 'balance_purchase_amount'), purchaseDate: String(purchase.date || now), cardUsedByMemberId: uid, paidByMemberId: ownerMemberId, responsibilityStatus, createdAt: now});
        tx.set(transactionReference, nextPurchase);
        tx.create(operationReference, {operationId: operationReference.id, cardId, transactionId, transactionPath: transactionReference.path, operationType: 'balanceCardPurchase', amount, amountCents: financialLedger.amountToCents(amount, 'balance_purchase_amount'), sourceType: 'creditCard', sourceId: cardId, state: 'applied', version: 1, actorUserId: uid, cardUsedByMemberId: uid, paidByMemberId: ownerMemberId, responsibilityStatus, responsibilityAfter: memberShares, appliedAt: now, createdAt: now});
        const reconciliationId = wallet.type === 'shared' && contributesToSettlement(nextPurchase)
          ? await stageSettlementSource(adminDb, tx, {walletRef: walletReference, wallet,
            transactionRefs: [transactionReference], kind: 'balance-card-purchase',
            sourceId: `${cardId}:${transactionId}`, uid, now}) : null;
        receiptPlan?.write(now);
        return {idempotent: false, reconciliationStatus: reconciliationId ? 'pending' : 'notRequired',
          reconciliationId};
      });
    });
  });
  module.exports.defineCardPurchaseResponsibilities = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const uid = String((await adminAuth.verifyIdToken(idToken)).uid || '').trim();
      const cardId = String(data?.cardId || '').trim();
      const transactionWalletId = String(data?.transactionWalletId || '').trim();
      const transactionId = String(data?.transactionId || '').trim();
      const reason = String(data?.reason || '').trim();
      const requestedShares = data?.memberShares;
      if (!uid || !cardId || !transactionWalletId || !transactionId || !reason || !requestedShares || typeof requestedShares !== 'object') {
        throw new Error('card_responsibility_input_invalid');
      }
      const cardReference = adminDb.collection('creditCards').doc(cardId);
      const walletReference = adminDb.collection('wallets').doc(transactionWalletId);
      const transactionReference = walletReference.collection('transactions').doc(transactionId);
      return adminDb.runTransaction(async (tx) => {
        const [cardSnapshot, walletSnapshot, transactionSnapshot] = await Promise.all([readWritableCard(adminDb, tx, cardReference), tx.get(walletReference), tx.get(transactionReference)]);
        if (!cardSnapshot.exists || !walletSnapshot.exists || !transactionSnapshot.exists) throw new Error('card_responsibility_not_found');
        const card = cardSnapshot.data(); const wallet = walletSnapshot.data(); const transaction = transactionSnapshot.data();
        const members = Array.isArray(wallet.memberIds) ? wallet.memberIds : [];
        if (wallet.type !== 'shared' || String(card.ownerMemberId || '') !== uid || card.sharedWithHousehold !== true ||
            String(card.householdWalletId || '') !== transactionWalletId || !members.includes(uid) ||
            String(transaction.paymentSourceId || '') !== cardId || transaction.type !== 'expense') throw new Error('card_responsibility_access_denied');
        const currentRevision = Number.isSafeInteger(Number(transaction.financialRevision)) ? Number(transaction.financialRevision) : 0;
        const command = financialLedger.buildCommand({commandId: data?.commandId, expectedRevision: data?.expectedRevision,
          operationType: 'cardResponsibilityAllocation', transactionId,
          amountCents: financialLedger.amountToCents(transaction.value, 'card_responsibility_amount'),
          payload: {cardId, transactionWalletId, memberShares: requestedShares, reason}});
        const commandReference = adminDb.collection('financialCommands').doc(financialLedger.fingerprint({commandId: command.commandId}));
        const existingCommand = await tx.get(commandReference);
        if (existingCommand.exists) {
          financialLedger.assertIdempotentReplay({existingCommand: existingCommand.data(), command});
          if (existingCommand.data().expectedRevision !== command.expectedRevision) {
            throw new Error('financial_command_revision_conflict');
          }
          const replayOperationId = String(existingCommand.data().operationId || '');
          const replayOperation = replayOperationId
            ? await tx.get(adminDb.collection('financialOperations').doc(replayOperationId)) : null;
          if (!replayOperation?.exists || replayOperation.data()?.actorUserId !== uid) {
            throw new Error('financial_command_actor_mismatch');
          }
          return {transaction: existingCommand.data().resultTransaction, idempotent: true, completed: false,
            reconciliationStatus: 'pending', reconciliationId: existingCommand.data().reconciliationId || null};
        }
        const shares = {}; let allocatedCents = 0;
        for (const [memberId, rawValue] of Object.entries(requestedShares)) {
          if (!members.includes(memberId)) throw new Error('card_responsibility_member_invalid');
          const cents = financialLedger.amountToCents(rawValue, 'card_responsibility');
          if (cents <= 0) throw new Error('card_responsibility_invalid');
          allocatedCents += cents; shares[memberId] = cents / financialLedger.CENTS_PER_UNIT;
        }
        const amountCents = financialLedger.amountToCents(transaction.value, 'card_responsibility_amount');
        if (!Object.keys(shares).length || allocatedCents !== amountCents) throw new Error('card_responsibility_total_invalid');
        const nextRevision = financialLedger.assertExpectedRevision({currentRevision, expectedRevision: command.expectedRevision});
        const now = new Date().toISOString();
        const next = {...transaction, memberShares: shares, splitType: 'custom', responsibilityStatus: 'defined',
          responsibilityDefinedByMemberId: uid, responsibilityDefinedAt: now, financialRevision: nextRevision,
          financialLedgerVersion: financialLedger.LEDGER_VERSION, financialAmendedAt: now, financialAmendedByUserId: uid, updatedAt: now};
        const operationReference = adminDb.collection('financialOperations').doc(`${transactionId}:card-responsibility:${nextRevision}`);
        const reconciliationReference = adminDb.collection('settlementReconciliations').doc(`${transactionWalletId}:${transactionId}:${nextRevision}`);
        const operation = financialLedger.ledgerOperation({operationId: operationReference.id, command, revision: nextRevision, now,
          extra: {transactionPath: transactionReference.path, cardId, actorUserId: uid, occurredAt: now, reason,
            responsibilityBefore: transaction.memberShares || {}, responsibilityAfter: shares, responsibilityDefinedByMemberId: uid,
            effects: [], reconciliationStatus: 'pending'}});
        tx.set(transactionReference, next, {merge: true});
        tx.create(operationReference, operation);
        const graphRevision = advanceSettlementGraph(adminDb, tx, walletReference,
          wallet, reconciliationReference.id, now);
        tx.create(reconciliationReference, {reconciliationId: reconciliationReference.id, walletId: transactionWalletId,
          sourceRevision: `${transactionId}:${nextRevision}`, transactionId, financialRevision: nextRevision,
          graphRevision,
          status: 'pending', operationId: operationReference.id, createdAt: now, updatedAt: now});
        tx.create(commandReference, {...command, operationId: operationReference.id, resultTransaction: next,
          reconciliationStatus: 'pending', reconciliationId: reconciliationReference.id, createdAt: now});
        return {transaction: next, idempotent: false, completed: false,
          reconciliationStatus: 'pending', reconciliationId: reconciliationReference.id};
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
        await assertOwnerFinancialWritesOpen(adminDb, tx, uid);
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
          balance: FieldValue.increment(amount),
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
      financialLedger.requirePositiveCents(financialLedger.amountToCents(amount, 'goal_movement_amount'), 'goal_movement_amount');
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
        // A stored memberIds snapshot cannot authorize a member removed later.
        const {access: currentGoalAccess} = await goalAccess.authorized(tx, uid, goalId);
        const legacy = walletId === 'principal' && !wallet.ownerId && !wallet.type;
        if ((!legacy && wallet.type !== 'individual') || (!legacy && wallet.ownerId !== uid)) {
          throw new Error('goal_wallet_access_denied');
        }
        if (movementSnapshot.exists && movementSnapshot.data()) {
          const previous = movementSnapshot.data();
          if (previous.createdByUserId !== uid || String(previous.type || '') !== movementType ||
              Number(previous.amount) !== amount || String(previous.walletId || '') !== walletId) {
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
        await Promise.all(currentGoalAccess.members.map(member => assertOwnerFinancialWritesOpen(adminDb, tx, member)));
        const updatedGoal = {
          ...goal,
          savedAmount: updatedSavedAmount,
          status: updatedSavedAmount >= targetAmount ? 'completed' : 'active',
          updatedAt: occurredAt,
        };
        tx.update(walletReference, {
          balance: FieldValue.increment(movementType === 'contribution' ? -amount : amount),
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
