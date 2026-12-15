'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {centsFromInvoice, revisionFromInvoice, creditProjection} = require('../invoice-ledger');

test('invoice amount uses persisted integer cents before legacy total', () => {
  assert.equal(centsFromInvoice({obligationAmountCents: 120001, total: 1}), 120001);
  assert.equal(centsFromInvoice({total: 1000}), 100000);
});

test('legacy invoice starts at revision zero and invalid revisions fail closed', () => {
  assert.equal(revisionFromInvoice({status: 'paid'}), 0);
  assert.equal(revisionFromInvoice({invoiceRevision: 4}), 4);
  assert.throws(() => revisionFromInvoice({invoiceRevision: -1}), /invoice_revision_invalid/);
});

test('credit projection reconciles entitlement, active applications, reversals, and recovery', () => {
  const projection = creditProjection({
    credit: {creditId: 'credit-1', originalAmountCents: 20000},
    applications: [{applicationId: 'application-1', creditId: 'credit-1', amountCents: 15000}],
    reversals: [{applicationId: 'application-1', creditId: 'credit-1', amountCents: 5000}],
    invalidations: [{creditId: 'credit-1', amountCents: 12000}],
  });
  assert.equal(projection.generatedCents, 20000);
  assert.equal(projection.entitlementCents, 8000);
  assert.equal(projection.activeApplicationCents, 10000);
  assert.equal(projection.reversedApplicationCents, 5000);
  assert.equal(projection.availableAmountCents, 0);
  assert.equal(projection.recoveryRequiredCents, 2000);
});
