enum CardModality { credit, balance }

class CreditCardModel {
  static const _unset = Object();
  final String id;

  /// Identificador do membro proprietário/responsável pelo cartão.
  final String ownerMemberId;

  /// Conta/carteira financeira normalmente associada ao cartão.
  ///
  /// Serve como vínculo com a instituição financeira, mas NÃO significa
  /// que compras no crédito devam movimentar o saldo desta conta.
  final String? walletId;

  /// Nome exibido para o usuário.
  ///
  /// Exemplo: Inter Gold, Nubank, Visa Itaú.
  final String name;

  /// Últimos dígitos do cartão, quando informados.
  final String? lastFourDigits;

  /// Modalidade financeira do instrumento. Documentos antigos são crédito.
  final CardModality modality;

  /// Modalidades financeiras suportadas by this instrument. Older documents
  /// only have [modality] and are promoted to the corresponding capability.
  final Set<CardModality> supportedModalities;

  /// Whether this card can be selected from the shared household context.
  final bool sharedWithHousehold;

  /// Limite total concedido ao cartão de crédito.
  final double? creditLimit;

  /// Valor atualmente comprometido por compras/faturas.
  final double usedLimit;

  /// Dia de fechamento da fatura.
  final int? closingDay;

  /// Dia de vencimento da fatura.
  final int? dueDay;

  /// Saldo disponível de cartões de benefício, VR/VA e pré-pagos.
  final double? balanceAmount;

  /// Permite desativar um cartão sem perder seu histórico.
  final bool isActive;

  const CreditCardModel({
    required this.id,
    required this.ownerMemberId,
    this.walletId,
    required this.name,
    this.lastFourDigits,
    this.modality = CardModality.credit,
    this.supportedModalities = const {},
    this.sharedWithHousehold = false,
    this.creditLimit,
    this.usedLimit = 0,
    this.closingDay,
    this.dueDay,
    this.balanceAmount,
    this.isActive = true,
  });

  double get availableLimit {
    final available = (creditLimit ?? 0) - usedLimit;

    if (available <= 0) {
      return 0;
    }

    return available;
  }

  bool get hasAvailableLimit {
    return availableLimit > 0;
  }

  bool get isCredit => modality == CardModality.credit;
  bool get isBalance => modality == CardModality.balance;
  bool supports(CardModality value) => supportedModalities.isEmpty
      ? value == modality
      : supportedModalities.contains(value);

  double get availableBalance => balanceAmount ?? 0;

  bool canSpendBalance(double value) => value > 0 && value <= availableBalance;

  bool canPurchase(double value) {
    return value > 0 && value <= availableLimit;
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'ownerMemberId': ownerMemberId,
      'walletId': walletId,
      'name': name,
      'lastFourDigits': lastFourDigits,
      'creditLimit': creditLimit,
      'usedLimit': usedLimit,
      'closingDay': closingDay,
      'dueDay': dueDay,
      'modality': modality.name,
      'supportedModalities': supportedModalities
          .map((item) => item.name)
          .toList(),
      'sharedWithHousehold': sharedWithHousehold,
      'balanceAmount': balanceAmount,
      'isActive': isActive,
    };
  }

  factory CreditCardModel.fromMap(Map<String, dynamic> map) {
    return CreditCardModel(
      id: map['id']?.toString() ?? '',
      ownerMemberId: map['ownerMemberId']?.toString() ?? '',
      walletId: _parseNullableString(map['walletId']),
      name: map['name']?.toString() ?? 'Cartão',
      lastFourDigits: _parseNullableString(map['lastFourDigits']),
      modality: _modality(map['modality']),
      supportedModalities: _modalities(
        map['supportedModalities'],
        map['modality'],
      ),
      sharedWithHousehold: map['sharedWithHousehold'] == true,
      creditLimit: _parseNullableDouble(map['creditLimit']),
      usedLimit: _parseDouble(map['usedLimit']),
      closingDay: _parseNullableInt(map['closingDay']),
      dueDay: _parseNullableInt(map['dueDay']),
      balanceAmount: _parseNullableDouble(map['balanceAmount']),
      isActive: map['isActive'] == null ? true : _parseBool(map['isActive']),
    );
  }

  CreditCardModel copyWith({
    String? id,
    String? ownerMemberId,
    Object? walletId = _unset,
    String? name,
    String? lastFourDigits,
    bool clearLastFourDigits = false,
    Object? creditLimit = _unset,
    double? usedLimit,
    Object? closingDay = _unset,
    Object? dueDay = _unset,
    CardModality? modality,
    Set<CardModality>? supportedModalities,
    bool? sharedWithHousehold,
    Object? balanceAmount = _unset,
    bool? isActive,
  }) {
    return CreditCardModel(
      id: id ?? this.id,
      ownerMemberId: ownerMemberId ?? this.ownerMemberId,
      walletId: identical(walletId, _unset)
          ? this.walletId
          : walletId as String?,
      name: name ?? this.name,
      lastFourDigits: clearLastFourDigits
          ? null
          : lastFourDigits ?? this.lastFourDigits,
      modality: modality ?? this.modality,
      supportedModalities: supportedModalities ?? this.supportedModalities,
      sharedWithHousehold: sharedWithHousehold ?? this.sharedWithHousehold,
      creditLimit: identical(creditLimit, _unset)
          ? this.creditLimit
          : _asNullableDouble(creditLimit),
      usedLimit: usedLimit ?? this.usedLimit,
      closingDay: identical(closingDay, _unset)
          ? this.closingDay
          : closingDay as int?,
      dueDay: identical(dueDay, _unset) ? this.dueDay : dueDay as int?,
      balanceAmount: identical(balanceAmount, _unset)
          ? this.balanceAmount
          : _asNullableDouble(balanceAmount),
      isActive: isActive ?? this.isActive,
    );
  }

  static String? _parseNullableString(dynamic value) {
    final normalizedValue = value?.toString().trim();

    if (normalizedValue == null || normalizedValue.isEmpty) {
      return null;
    }

    return normalizedValue;
  }

  static double _parseDouble(dynamic value) {
    if (value is num) {
      return value.toDouble();
    }

    return double.tryParse(value?.toString() ?? '') ?? 0;
  }

  static double? _parseNullableDouble(dynamic value) {
    if (value == null || value.toString().trim().isEmpty) return null;
    return _parseDouble(value);
  }

  static double? _asNullableDouble(Object? value) {
    if (value == null) return null;
    if (value is num) return value.toDouble();
    return double.tryParse(value.toString());
  }

  static int? _parseNullableInt(dynamic value) {
    if (value == null || value.toString().trim().isEmpty) return null;
    if (value is int) {
      return value;
    }

    if (value is num) {
      return value.toInt();
    }

    return int.tryParse(value.toString());
  }

  static CardModality _modality(dynamic value) {
    final raw = value?.toString().trim();
    for (final item in CardModality.values) {
      if (item.name == raw) return item;
    }
    return CardModality.credit;
  }

  static Set<CardModality> _modalities(dynamic value, dynamic legacy) {
    final raw = value is List ? value : const [];
    final parsed = <CardModality>{
      for (final item in raw)
        for (final modality in CardModality.values)
          if (modality.name == item.toString()) modality,
    };
    return parsed.isEmpty ? {_modality(legacy)} : parsed;
  }

  static bool _parseBool(dynamic value) {
    if (value is bool) {
      return value;
    }

    return value?.toString().toLowerCase() == 'true';
  }
}
