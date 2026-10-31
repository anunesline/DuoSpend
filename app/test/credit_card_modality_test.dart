import 'package:app/features/home/data/models/credit_card_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('cartão legado sem modalidade continua sendo crédito', () {
    final card = CreditCardModel.fromMap({
      'id': 'legacy',
      'ownerMemberId': 'owner',
      'name': 'Legado',
      'creditLimit': 1000,
      'closingDay': 10,
      'dueDay': 17,
    });

    expect(card.modality, CardModality.credit);
    expect(card.closingDay, 10);
    expect(card.dueDay, 17);
  });

  test('cartão de saldo persiste sem ciclo de fatura', () {
    const original = CreditCardModel(
      id: 'vr',
      ownerMemberId: 'owner',
      name: 'VR',
      modality: CardModality.balance,
      balanceAmount: 250,
    );

    final restored = CreditCardModel.fromMap(original.toMap());
    expect(restored.isBalance, isTrue);
    expect(restored.balanceAmount, 250);
    expect(restored.creditLimit, isNull);
    expect(restored.closingDay, isNull);
    expect(restored.dueDay, isNull);
  });
}
