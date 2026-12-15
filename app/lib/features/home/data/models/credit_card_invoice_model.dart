class CreditCardInvoiceModel {
  static const String openStatus = 'open';
  static const String closedStatus = 'closed';
  static const String paidStatus = 'paid';
  static const String reopenedStatus = 'reopened';

  final String id;
  final String cardId;
  final String ownerMemberId;
  final int referenceYear;
  final int referenceMonth;
  final DateTime closingDate;
  final DateTime dueDate;
  final double total;
  final double initialBalance;
  final int obligationAmountCents;
  final int paymentsAppliedCents;
  final int residualAmountCents;
  final int creditAmountCents;
  final int invoiceRevision;
  final String status;
  final DateTime? paidAt;
  final String? paymentWalletId;
  final DateTime createdAt;
  final DateTime updatedAt;

  CreditCardInvoiceModel({
    required this.id,
    required this.cardId,
    required this.ownerMemberId,
    required this.referenceYear,
    required this.referenceMonth,
    required this.closingDate,
    required this.dueDate,
    this.total = 0,
    this.initialBalance = 0,
    int? obligationAmountCents,
    this.paymentsAppliedCents = 0,
    int? residualAmountCents,
    this.creditAmountCents = 0,
    this.invoiceRevision = 0,
    this.status = openStatus,
    this.paidAt,
    this.paymentWalletId,
    required this.createdAt,
    required this.updatedAt,
  }) : obligationAmountCents = obligationAmountCents ?? (total * 100).round(),
       residualAmountCents =
           residualAmountCents ??
           ((total * 100).round() - paymentsAppliedCents);

  bool get isOpen => status == openStatus;
  bool get isClosed => status == closedStatus;
  bool get isPaid => status == paidStatus;
  bool get isReopened => status == reopenedStatus;
  double get obligationAmount => obligationAmountCents / 100;
  double get paymentsApplied => paymentsAppliedCents / 100;
  double get residualAmount => residualAmountCents / 100;
  double get creditAmount => creditAmountCents / 100;

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'cardId': cardId,
      'ownerMemberId': ownerMemberId,
      'referenceYear': referenceYear,
      'referenceMonth': referenceMonth,
      'closingDate': closingDate.toIso8601String(),
      'dueDate': dueDate.toIso8601String(),
      'total': total,
      'initialBalance': initialBalance,
      'obligationAmountCents': obligationAmountCents,
      'paymentsAppliedCents': paymentsAppliedCents,
      'residualAmountCents': residualAmountCents,
      'creditAmountCents': creditAmountCents,
      'invoiceRevision': invoiceRevision,
      'status': status,
      'paidAt': paidAt?.toIso8601String(),
      'paymentWalletId': paymentWalletId,
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
    };
  }

  factory CreditCardInvoiceModel.fromMap(Map<String, dynamic> map) {
    final now = DateTime.now();

    return CreditCardInvoiceModel(
      id: map['id']?.toString() ?? '',
      cardId: map['cardId']?.toString() ?? '',
      ownerMemberId: map['ownerMemberId']?.toString() ?? '',
      referenceYear: _parseInt(map['referenceYear']),
      referenceMonth: _parseInt(map['referenceMonth']),
      closingDate: _parseDateTime(map['closingDate']) ?? now,
      dueDate: _parseDateTime(map['dueDate']) ?? now,
      total: _parseDouble(map['total']),
      initialBalance: _parseDouble(map['initialBalance']),
      obligationAmountCents: _parseNullableInt(map['obligationAmountCents']),
      paymentsAppliedCents: _parseInt(map['paymentsAppliedCents']),
      residualAmountCents: _parseNullableInt(map['residualAmountCents']),
      creditAmountCents: _parseInt(map['creditAmountCents']),
      invoiceRevision: _parseInt(map['invoiceRevision']),
      status: map['status']?.toString() ?? openStatus,
      paidAt: _parseDateTime(map['paidAt']),
      paymentWalletId: _parseNullableString(map['paymentWalletId']),
      createdAt: _parseDateTime(map['createdAt']) ?? now,
      updatedAt: _parseDateTime(map['updatedAt']) ?? now,
    );
  }

  static String? _parseNullableString(dynamic value) {
    final normalized = value?.toString().trim();
    return normalized == null || normalized.isEmpty ? null : normalized;
  }

  static int _parseInt(dynamic value) {
    if (value is num) {
      return value.toInt();
    }
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static int? _parseNullableInt(dynamic value) {
    if (value == null) return null;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString());
  }

  static double _parseDouble(dynamic value) {
    if (value is num) {
      return value.toDouble();
    }
    return double.tryParse(value?.toString() ?? '') ?? 0;
  }

  static DateTime? _parseDateTime(dynamic value) {
    if (value is DateTime) {
      return value;
    }
    return DateTime.tryParse(value?.toString() ?? '');
  }
}

class CreditCardInvoiceHistory {
  const CreditCardInvoiceHistory({
    required this.payments,
    required this.operations,
  });

  final List<Map<String, dynamic>> payments;
  final List<Map<String, dynamic>> operations;

  factory CreditCardInvoiceHistory.fromMap(Map<String, dynamic> map) {
    List<Map<String, dynamic>> values(dynamic raw) => raw is List
        ? raw
              .whereType<Map>()
              .map((value) => Map<String, dynamic>.from(value))
              .toList(growable: false)
        : const [];
    return CreditCardInvoiceHistory(
      payments: values(map['payments']),
      operations: values(map['operations']),
    );
  }
}

class CreditCardCreditLedger {
  const CreditCardCreditLedger({
    required this.availableAmountCents,
    required this.recoveryRevision,
    required this.restrictedCompensationCents,
    required this.credits,
    required this.applications,
    required this.recoveries,
    required this.reversals,
  });

  final int availableAmountCents;
  final int recoveryRevision;
  final int restrictedCompensationCents;
  final List<Map<String, dynamic>> credits;
  final List<Map<String, dynamic>> applications;
  final List<Map<String, dynamic>> recoveries;
  final List<Map<String, dynamic>> reversals;

  double get availableAmount => availableAmountCents / 100;

  factory CreditCardCreditLedger.fromMap(Map<String, dynamic> map) {
    List<Map<String, dynamic>> values(dynamic raw) => raw is List
        ? raw
              .whereType<Map>()
              .map((value) => Map<String, dynamic>.from(value))
              .toList(growable: false)
        : const [];
    return CreditCardCreditLedger(
      availableAmountCents: map['availableAmountCents'] is num
          ? (map['availableAmountCents'] as num).toInt()
          : int.tryParse(map['availableAmountCents']?.toString() ?? '') ?? 0,
      recoveryRevision: map['recoveryRevision'] is num
          ? (map['recoveryRevision'] as num).toInt()
          : 0,
      restrictedCompensationCents: map['restrictedCompensationCents'] is num
          ? (map['restrictedCompensationCents'] as num).toInt()
          : 0,
      credits: values(map['credits']),
      applications: values(map['applications']),
      recoveries: values(map['recoveries']),
      reversals: values(map['reversals']),
    );
  }
}
