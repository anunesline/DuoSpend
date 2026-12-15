import 'package:app/features/home/data/models/credit_card_invoice_model.dart';
import 'package:app/features/home/data/models/credit_card_model.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';

Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)
fakeCreditCardCallable(FakeFirebaseFirestore firestore, {String? ownerId}) {
  return (name, payload) async {
    if (name == 'listV1Cards') {
      final rows = await firestore.collection('creditCards')
          .where('ownerMemberId', isEqualTo: ownerId).get();
      return {'cards': rows.docs.map((doc) => {...doc.data(), 'id': doc.id}).toList()};
    }
    if (name == 'createCreditCard') {
      if (ownerId == null) throw StateError('Fixture precisa definir o titular.');
      final reference = firestore.collection('creditCards').doc();
      final card = <String, dynamic>{
        ...payload,
        'id': reference.id,
        'ownerMemberId': ownerId,
        'isActive': true,
        'usedLimit': 0,
      };
      await reference.set(card);
      return {'card': card};
    }
    final cardId = payload['cardId'] as String;
    final cardReference = firestore.collection('creditCards').doc(cardId);
    final cardSnapshot = await cardReference.get();
    final cardData = cardSnapshot.data();
    if (name == 'getV1Card') {
      return {'card': cardData?['ownerMemberId'] == ownerId && cardData != null
          ? {...cardData, 'id': cardId} : null};
    }
    if (name == 'listV1CardInvoices') {
      if (cardData == null || cardData['ownerMemberId'] != ownerId) {
        throw StateError('Cartão não encontrado.');
      }
      final rows = await cardReference.collection('invoices').get();
      return {'invoices': rows.docs.map((doc) => {...doc.data(), 'id': doc.id}).toList()};
    }
    if (cardData == null) throw StateError('Cartão não encontrado.');
    final card = CreditCardModel.fromMap({...cardData, 'id': cardId});
    final transaction = Map<String, dynamic>.from(payload['transaction'] as Map);
    final transactionId = transaction['id'] as String;
    final amount = (transaction['value'] as num).toDouble();

    if (name == 'registerBalanceCardPurchase') {
      final charge = cardReference.collection('charges').doc(transactionId);
      if ((await charge.get()).exists) return const {};
      final balance = card.balanceAmount ?? 0;
      if (balance < amount) throw StateError('Saldo insuficiente.');
      await cardReference.update({'balanceAmount': balance - amount});
      await charge.set({'transactionId': transactionId, 'amount': amount});
      return const {};
    }

    if (name != 'registerCreditCardPurchase') {
      throw StateError('Callable inesperado: $name');
    }
    final charge = cardReference.collection('charges').doc(transactionId);
    final existingCharge = await charge.get();
    if (existingCharge.exists) {
      final invoiceId = existingCharge.data()!['invoiceId'] as String;
      return {
        'invoice': (await cardReference.collection('invoices').doc(invoiceId).get()).data()!,
      };
    }

    final purchaseDate = DateTime.parse(transaction['date'] as String);
    final closingDay = card.closingDay!;
    var year = purchaseDate.year;
    var month = purchaseDate.month + (purchaseDate.day > closingDay ? 1 : 0);
    if (month == 13) {
      month = 1;
      year++;
    }
    final invoiceId = '$cardId-$year-${month.toString().padLeft(2, '0')}';
    final invoiceReference = cardReference.collection('invoices').doc(invoiceId);
    final previous = await invoiceReference.get();
    final previousTotal = (previous.data()?['total'] as num?)?.toDouble() ?? 0;
    final now = DateTime(2026, 1, 1);
    final invoice = CreditCardInvoiceModel(
      id: invoiceId,
      cardId: cardId,
      ownerMemberId: card.ownerMemberId,
      referenceYear: year,
      referenceMonth: month,
      closingDate: DateTime(year, month, closingDay),
      dueDate: DateTime(year, month, card.dueDay!),
      total: previousTotal + amount,
      createdAt: previous.exists
          ? DateTime.parse(previous.data()!['createdAt'] as String)
          : now,
      updatedAt: now,
    );
    await invoiceReference.set(invoice.toMap());
    await cardReference.update({'usedLimit': card.usedLimit + amount});
    await charge.set({
      'transactionId': transactionId,
      'invoiceId': invoiceId,
      'amount': amount,
    });
    await firestore
        .collection('users')
        .doc(card.ownerMemberId)
        .collection('transactions')
        .doc(transactionId)
        .set(transaction, SetOptions(merge: true));
    return {'invoice': invoice.toMap()};
  };
}
