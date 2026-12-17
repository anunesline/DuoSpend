const test = require('node:test');
const assert = require('node:assert/strict');
const {identityOnly, reviewDocument} = require('../index');

test('materialização remove dados financeiros e privados', () => {
  const result = reviewDocument({candidatePath: 'users/u/catalogCandidates/c', now: 'now', candidate: {
    submittedBy: 'u', product: {name: 'Leite', categoryName: 'Alimentos', price: 9},
    variant: {brand: 'X', presentation: '395 g', nominalQuantity: 395, unit: 'g', barcode: '1', walletId: 'private'},
  }});
  assert.equal(result.product.price, undefined);
  assert.equal(result.variant.walletId, undefined);
  assert.equal(result.status, 'pending');
});

test('identidade inválida é rejeitada', () => {
  assert.throws(() => identityOnly({product: {name: ''}, variant: {unit: 'un', nominalQuantity: 1}}), /missing_product_name/);
});
