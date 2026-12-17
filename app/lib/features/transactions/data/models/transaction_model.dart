import '../../domain/models/shared_transaction_confirmation_status.dart';
import 'transaction_item_model.dart';

class TransactionModel {
  final String id;
  final String description;
  final double value;
  final String type; // income | expense

  /// Data de competência ou vencimento escolhida para a transação.
  final DateTime date;

  /// Optional contractual due date. It is distinct from competence [date]
  /// and from the real cash movement [financialSettledAt].
  final DateTime? dueDate;

  /// Momento real em que a transação foi incluída.
  final DateTime createdAt;
  final String walletId;
  final String? createdByUserId;

  /// Consumidor relacionado à compra.
  ///
  /// Mantido para compatibilidade com o fluxo de consumidores
  /// e com transações criadas antes da Sprint 18.5.
  final String? consumerId;

  /// Identificador do membro da carteira que realizou o pagamento.
  ///
  /// Em carteiras compartilhadas, normalmente corresponde
  /// ao UID do usuário pagador.
  ///
  /// Pode ser nulo em transações antigas.
  final String? paidByMemberId;
  final String? plannedPayerMemberId;

  /// Membro que utilizou fisicamente ou digitalmente o cartão. Não é autor
  /// do registro, consumidor nem necessariamente quem pagará a fatura.
  final String? cardUsedByMemberId;

  /// Estado da divisão manual de uma compra em cartão compartilhado.
  final String? responsibilityStatus;
  final String? responsibilityDefinedByMemberId;
  final DateTime? responsibilityDefinedAt;

  /// Indica para quem a compra foi realizada.
  ///
  /// Valores esperados:
  /// - self: compra destinada ao próprio pagador;
  /// - partner: compra destinada ao outro membro;
  /// - both: compra destinada aos dois membros.
  ///
  /// O valor padrão é self para preservar o comportamento
  /// das transações individuais já existentes.
  final String purchaseFor;

  /// Define como o valor da transação foi dividido.
  ///
  /// Valores esperados:
  /// - none: não existe divisão financeira;
  /// - equal: valor dividido igualmente entre os membros;
  /// - custom: divisão personalizada.
  final String splitType;

  /// Valor financeiro atribuído a cada membro da carteira.
  ///
  /// A chave corresponde ao identificador do membro
  /// e o valor representa a parte da transação atribuída a ele.
  ///
  /// Exemplo:
  /// {
  ///   'user-1': 50.0,
  ///   'user-2': 50.0,
  /// }
  final Map<String, double> memberShares;

  /// Estado da confirmação bilateral da despesa compartilhada.
  ///
  /// Transações antigas são consideradas aceitas por padrão,
  /// preservando o comportamento financeiro existente antes
  /// da Sprint 20.5.
  final SharedTransactionConfirmationStatus confirmationStatus;

  /// Momento em que a confirmação bilateral foi solicitada
  /// ao outro membro da carteira.
  ///
  /// Pode ser nulo em transações individuais, settlements
  /// ou transações antigas.
  final DateTime? confirmationRequestedAt;

  /// Momento em que a confirmação bilateral recebeu
  /// uma decisão definitiva.
  ///
  /// É preenchido tanto em aceitações quanto em recusas.
  final DateTime? confirmationResolvedAt;

  /// Identificador do membro que aceitou ou recusou
  /// a despesa compartilhada.
  final String? confirmationRespondedByMemberId;

  /// Indica que esta transação representa o pagamento
  /// de um acerto financeiro entre membros da carteira.
  ///
  /// Transações antigas recebem false por padrão.
  final bool isSettlement;

  /// Identificador do acerto financeiro que originou
  /// esta transação.
  ///
  /// Permite rastrear o pagamento e impedir que o mesmo
  /// acerto gere mais de uma transação.
  final String? settlementId;

  /// Indica se esta transação pertence a uma série recorrente.
  ///
  /// Transações antigas recebem false por padrão.
  final bool isRecurring;

  /// Identificador da série recorrente.
  ///
  /// Todas as ocorrências geradas a partir da mesma
  /// configuração compartilham este identificador.
  final String? recurringId;

  /// Frequência configurada para a recorrência.
  ///
  /// Valores esperados:
  /// - daily: diária;
  /// - weekly: semanal;
  /// - monthly: mensal;
  /// - yearly: anual.
  final String? recurringFrequency;

  /// Data de início da recorrência.
  ///
  /// Representa a primeira data válida para geração
  /// das ocorrências da série.
  final DateTime? recurringStartDate;

  /// Data final da recorrência.
  ///
  /// Pode ser nula quando a recorrência nunca expira.
  final DateTime? recurringEndDate;

  /// Indica que a recorrência não possui data final.
  ///
  /// Quando verdadeiro, recurringEndDate deve ser ignorada.
  final bool recurringNeverEnds;

  /// Forma utilizada para pagar a transação.
  ///
  /// Valores esperados inicialmente:
  /// - cash
  /// - pix
  /// - debitCard
  /// - creditCard
  /// - boleto
  /// - carne
  /// - other
  ///
  /// Transações antigas recebem null para manter compatibilidade.
  final String? paymentMethod;

  /// Indica se a transação faz parte de um parcelamento.
  final bool isInstallment;

  /// Quantidade total de parcelas do parcelamento.
  final int? installmentCount;

  /// Número desta parcela dentro do parcelamento.
  ///
  /// Exemplo: 3 em uma compra 3/10.
  final int? installmentNumber;

  /// Identificador compartilhado por todas as parcelas
  /// originadas da mesma compra.
  final String? installmentGroupId;

  /// Origem/meio financeiro específico usado no pagamento.
  ///
  /// Quando paymentMethod for creditCard, este campo poderá
  /// apontar para o identificador do cartão/carteira do cartão.
  /// Permanece separado de walletId e paidByMemberId.
  final String? paymentSourceId;

  /// Estado da movimentação na carteira financeira.
  ///
  /// Valores:
  /// - pending: ainda não movimentou o saldo;
  /// - settled: saldo já movimentado;
  /// - invoice: será liquidada pelo pagamento da fatura.
  final String financialStatus;

  /// Momento em que a obrigação movimentou o saldo real.
  final DateTime? financialSettledAt;

  /// Moment when a previously settled wallet impact was reversed. The original
  /// transaction remains immutable evidence of the movement.
  final DateTime? financialReversedAt;

  /// Revisão monotônica do ledger financeiro desta transação.
  ///
  /// Documentos anteriores ao ledger versionado são projetados como revisão 0.
  final int financialRevision;

  /// Versão do contrato de ledger que materializou o estado financeiro.
  final int financialLedgerVersion;

  /// Última emenda financeira confirmada pelo ledger append-only.
  final DateTime? financialAmendedAt;

  /// Usuário que confirmou a última emenda financeira no backend.
  final String? financialAmendedByUserId;

  final String category;
  final String subcategory;

  /// Observação livre e opcional sobre a transação.
  final String? notes;

  final List<TransactionItemModel> items;

  TransactionModel({
    required this.id,
    required this.description,
    required this.value,
    required this.type,
    required this.date,
    this.dueDate,
    DateTime? createdAt,
    required this.walletId,
    this.createdByUserId,
    this.consumerId,
    this.paidByMemberId,
    this.plannedPayerMemberId,
    this.cardUsedByMemberId,
    this.responsibilityStatus,
    this.responsibilityDefinedByMemberId,
    this.responsibilityDefinedAt,
    this.purchaseFor = 'self',
    this.splitType = 'none',
    this.memberShares = const {},
    this.confirmationStatus = SharedTransactionConfirmationStatus.accepted,
    this.confirmationRequestedAt,
    this.confirmationResolvedAt,
    this.confirmationRespondedByMemberId,
    this.isSettlement = false,
    this.settlementId,
    this.isRecurring = false,
    this.recurringId,
    this.recurringFrequency,
    this.recurringStartDate,
    this.recurringEndDate,
    this.recurringNeverEnds = true,
    this.paymentMethod,
    this.isInstallment = false,
    this.installmentCount,
    this.installmentNumber,
    this.installmentGroupId,
    this.paymentSourceId,
    this.financialStatus = 'settled',
    this.financialSettledAt,
    this.financialReversedAt,
    this.financialRevision = 0,
    this.financialLedgerVersion = 0,
    this.financialAmendedAt,
    this.financialAmendedByUserId,
    required this.category,
    required this.subcategory,
    this.notes,
    this.items = const [],
  }) : createdAt = createdAt ?? DateTime.now();

  bool get isFinanciallySettled => financialStatus == 'settled';

  bool get isFinanciallyPending => financialStatus == 'pending';

  bool get isSettledByInvoice => financialStatus == 'invoice';

  bool get isFinanciallyReversed => financialStatus == 'reversed';

  String get financialStatusLabel => isFinanciallySettled
      ? 'Efetivada'
      : isFinanciallyPending
      ? 'Prevista'
      : isFinanciallyReversed
      ? 'Estornada'
      : 'Em fatura';

  /// Retorna verdadeiro quando a transação possui
  /// algum tipo de divisão entre membros.
  bool get hasFinancialSplit {
    return splitType != 'none' && memberShares.isNotEmpty;
  }

  /// Retorna verdadeiro quando a compra foi destinada
  /// aos dois membros da carteira.
  bool get isForBoth {
    return purchaseFor == 'both';
  }

  /// Retorna verdadeiro quando a transação representa
  /// uma despesa compartilhada entre membros.
  bool get isSharedExpense {
    return type == 'expense' && !isSettlement && hasFinancialSplit && isForBoth;
  }

  /// Indica que a despesa compartilhada ainda aguarda
  /// a decisão do outro membro.
  bool get isAwaitingConfirmation {
    return isSharedExpense && confirmationStatus.isPending;
  }

  /// Indica que a confirmação bilateral já recebeu
  /// uma decisão definitiva.
  bool get hasConfirmationDecision {
    return confirmationStatus.isResolved;
  }

  /// Indica que a divisão financeira desta transação
  /// pode impactar os saldos entre os membros.
  ///
  /// Transações sem divisão financeira continuam válidas
  /// normalmente. Despesas compartilhadas somente produzem
  /// impacto definitivo após serem aceitas.
  bool get canAffectSharedBalance {
    if (!hasFinancialSplit) {
      return true;
    }

    return confirmationStatus.canAffectSharedBalance;
  }

  /// Retorna verdadeiro quando existe um vínculo válido
  /// com um acerto financeiro.
  bool get hasSettlementReference {
    final normalizedSettlementId = settlementId?.trim();

    return isSettlement &&
        normalizedSettlementId != null &&
        normalizedSettlementId.isNotEmpty;
  }

  /// Retorna o valor atribuído a um membro específico.
  ///
  /// Caso o membro não esteja presente na divisão,
  /// retorna zero.
  double shareForMember(String memberId) {
    return memberShares[memberId] ?? 0;
  }

  /// Retorna quanto o pagador desembolsou em benefício
  /// dos demais membros.
  ///
  /// Despesas compartilhadas pendentes ou recusadas
  /// não geram responsabilidade financeira definitiva.
  double get amountPaidForOthers {
    if (!canAffectSharedBalance) {
      return 0;
    }

    final payerId = paidByMemberId;

    if (payerId == null || payerId.isEmpty) {
      return 0;
    }

    final payerShare = shareForMember(payerId);
    final amount = value - payerShare;

    if (amount <= 0) {
      return 0;
    }

    return amount;
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'description': description,
      'value': value,
      'type': type,
      'date': date.toIso8601String(),
      if (dueDate != null) 'dueDate': dueDate!.toIso8601String(),
      'createdAt': createdAt.toIso8601String(),
      'walletId': walletId,
      'createdByUserId': createdByUserId,
      'consumerId': consumerId,
      'paidByMemberId': paidByMemberId,
      'plannedPayerMemberId': plannedPayerMemberId,
      'cardUsedByMemberId': cardUsedByMemberId,
      'responsibilityStatus': responsibilityStatus,
      'responsibilityDefinedByMemberId': responsibilityDefinedByMemberId,
      'responsibilityDefinedAt': responsibilityDefinedAt?.toIso8601String(),
      'purchaseFor': purchaseFor,
      'splitType': splitType,
      'memberShares': memberShares,
      'confirmationStatus': confirmationStatus.value,
      'confirmationRequestedAt': confirmationRequestedAt?.toIso8601String(),
      'confirmationResolvedAt': confirmationResolvedAt?.toIso8601String(),
      'confirmationRespondedByMemberId': confirmationRespondedByMemberId,
      'isSettlement': isSettlement,
      'settlementId': settlementId,
      'isRecurring': isRecurring,
      'recurringId': recurringId,
      'recurringFrequency': recurringFrequency,
      'recurringStartDate': recurringStartDate?.toIso8601String(),
      'recurringEndDate': recurringEndDate?.toIso8601String(),
      'recurringNeverEnds': recurringNeverEnds,
      'paymentMethod': paymentMethod,
      'isInstallment': isInstallment,
      'installmentCount': installmentCount,
      'installmentNumber': installmentNumber,
      'installmentGroupId': installmentGroupId,
      'paymentSourceId': paymentSourceId,
      'financialStatus': financialStatus,
      'financialSettledAt': financialSettledAt?.toIso8601String(),
      'financialReversedAt': financialReversedAt?.toIso8601String(),
      'financialRevision': financialRevision,
      'financialLedgerVersion': financialLedgerVersion,
      'financialAmendedAt': financialAmendedAt?.toIso8601String(),
      'financialAmendedByUserId': financialAmendedByUserId,
      'category': category,
      'subcategory': subcategory,
      'notes': notes,
      'items': items.map((item) => item.toMap()).toList(),
    };
  }

  factory TransactionModel.fromMap(Map<String, dynamic> map) {
    final rawItems = map['items'];
    final rawMemberShares = map['memberShares'];

    return TransactionModel(
      id: map['id']?.toString() ?? '',
      description: map['description']?.toString() ?? '',
      value: _parseDouble(map['value']),
      type: map['type']?.toString() ?? 'expense',
      date: _parseDateTime(map['date']) ?? DateTime.now(),
      dueDate: _parseDateTime(map['dueDate']),
      createdAt:
          _parseDateTime(map['createdAt']) ??
          _parseDateTime(map['date']) ??
          DateTime.now(),
      walletId: map['walletId']?.toString() ?? 'principal',
      createdByUserId: _parseNullableString(map['createdByUserId']),
      consumerId: map['consumerId']?.toString(),
      paidByMemberId: map['paidByMemberId']?.toString(),
      plannedPayerMemberId: _parseNullableString(map['plannedPayerMemberId']),
      cardUsedByMemberId: _parseNullableString(map['cardUsedByMemberId']),
      responsibilityStatus: _parseNullableString(map['responsibilityStatus']),
      responsibilityDefinedByMemberId: _parseNullableString(
        map['responsibilityDefinedByMemberId'],
      ),
      responsibilityDefinedAt: _parseDateTime(map['responsibilityDefinedAt']),
      purchaseFor: map['purchaseFor']?.toString() ?? 'self',
      splitType: map['splitType']?.toString() ?? 'none',
      memberShares: _parseMemberShares(rawMemberShares),
      confirmationStatus: SharedTransactionConfirmationStatus.fromValue(
        map['confirmationStatus'],
      ),
      confirmationRequestedAt: _parseDateTime(map['confirmationRequestedAt']),
      confirmationResolvedAt: _parseDateTime(map['confirmationResolvedAt']),
      confirmationRespondedByMemberId: map['confirmationRespondedByMemberId']
          ?.toString(),
      isSettlement: _parseBool(map['isSettlement']),
      settlementId: map['settlementId']?.toString(),
      isRecurring: _parseBool(map['isRecurring']),
      recurringId: map['recurringId']?.toString(),
      recurringFrequency: map['recurringFrequency']?.toString(),
      recurringStartDate: _parseDateTime(map['recurringStartDate']),
      recurringEndDate: _parseDateTime(map['recurringEndDate']),
      recurringNeverEnds: map['recurringNeverEnds'] == null
          ? true
          : _parseBool(map['recurringNeverEnds']),
      paymentMethod: _parseNullableString(map['paymentMethod']),
      isInstallment: _parseBool(map['isInstallment']),
      installmentCount: _parseNullableInt(map['installmentCount']),
      installmentNumber: _parseNullableInt(map['installmentNumber']),
      installmentGroupId: _parseNullableString(map['installmentGroupId']),
      paymentSourceId: _parseNullableString(map['paymentSourceId']),
      financialStatus: _parseFinancialStatus(map),
      financialSettledAt: _parseDateTime(map['financialSettledAt']),
      financialReversedAt: _parseDateTime(map['financialReversedAt']),
      financialRevision: _parseNonNegativeInt(map['financialRevision']),
      financialLedgerVersion: _parseNonNegativeInt(
        map['financialLedgerVersion'],
      ),
      financialAmendedAt: _parseDateTime(map['financialAmendedAt']),
      financialAmendedByUserId: _parseNullableString(
        map['financialAmendedByUserId'],
      ),
      category: map['category']?.toString() ?? 'Sem categoria',
      subcategory: map['subcategory']?.toString() ?? 'Sem subcategoria',
      notes: _parseNullableString(map['notes']),
      items: rawItems is List
          ? rawItems
                .whereType<Map<String, dynamic>>()
                .map(TransactionItemModel.fromMap)
                .toList()
          : const [],
    );
  }

  TransactionModel copyWith({
    String? id,
    String? description,
    double? value,
    String? type,
    DateTime? date,
    DateTime? dueDate,
    DateTime? createdAt,
    String? walletId,
    String? createdByUserId,
    String? consumerId,
    String? paidByMemberId,
    String? plannedPayerMemberId,
    String? cardUsedByMemberId,
    bool clearCardUsedByMemberId = false,
    String? responsibilityStatus,
    bool clearResponsibilityStatus = false,
    String? responsibilityDefinedByMemberId,
    bool clearResponsibilityDefinedByMemberId = false,
    DateTime? responsibilityDefinedAt,
    bool clearResponsibilityDefinedAt = false,
    String? purchaseFor,
    String? splitType,
    Map<String, double>? memberShares,
    SharedTransactionConfirmationStatus? confirmationStatus,
    DateTime? confirmationRequestedAt,
    DateTime? confirmationResolvedAt,
    String? confirmationRespondedByMemberId,
    bool? isSettlement,
    String? settlementId,
    bool? isRecurring,
    String? recurringId,
    String? recurringFrequency,
    DateTime? recurringStartDate,
    DateTime? recurringEndDate,
    bool clearRecurringEndDate = false,
    bool? recurringNeverEnds,
    String? paymentMethod,
    bool clearPaymentMethod = false,
    bool? isInstallment,
    int? installmentCount,
    bool clearInstallmentCount = false,
    int? installmentNumber,
    bool clearInstallmentNumber = false,
    String? installmentGroupId,
    bool clearInstallmentGroupId = false,
    String? paymentSourceId,
    bool clearPaymentSourceId = false,
    String? financialStatus,
    DateTime? financialSettledAt,
    bool clearFinancialSettledAt = false,
    DateTime? financialReversedAt,
    bool clearFinancialReversedAt = false,
    int? financialRevision,
    int? financialLedgerVersion,
    DateTime? financialAmendedAt,
    bool clearFinancialAmendedAt = false,
    String? financialAmendedByUserId,
    bool clearFinancialAmendedByUserId = false,
    String? category,
    String? subcategory,
    String? notes,
    bool clearNotes = false,
    List<TransactionItemModel>? items,
  }) {
    return TransactionModel(
      id: id ?? this.id,
      description: description ?? this.description,
      value: value ?? this.value,
      type: type ?? this.type,
      date: date ?? this.date,
      dueDate: dueDate ?? this.dueDate,
      createdAt: createdAt ?? this.createdAt,
      walletId: walletId ?? this.walletId,
      createdByUserId: createdByUserId ?? this.createdByUserId,
      consumerId: consumerId ?? this.consumerId,
      paidByMemberId: paidByMemberId ?? this.paidByMemberId,
      plannedPayerMemberId: plannedPayerMemberId ?? this.plannedPayerMemberId,
      cardUsedByMemberId: clearCardUsedByMemberId
          ? null
          : cardUsedByMemberId ?? this.cardUsedByMemberId,
      responsibilityStatus: clearResponsibilityStatus
          ? null
          : responsibilityStatus ?? this.responsibilityStatus,
      responsibilityDefinedByMemberId: clearResponsibilityDefinedByMemberId
          ? null
          : responsibilityDefinedByMemberId ??
                this.responsibilityDefinedByMemberId,
      responsibilityDefinedAt: clearResponsibilityDefinedAt
          ? null
          : responsibilityDefinedAt ?? this.responsibilityDefinedAt,
      purchaseFor: purchaseFor ?? this.purchaseFor,
      splitType: splitType ?? this.splitType,
      memberShares: memberShares ?? this.memberShares,
      confirmationStatus: confirmationStatus ?? this.confirmationStatus,
      confirmationRequestedAt:
          confirmationRequestedAt ?? this.confirmationRequestedAt,
      confirmationResolvedAt:
          confirmationResolvedAt ?? this.confirmationResolvedAt,
      confirmationRespondedByMemberId:
          confirmationRespondedByMemberId ??
          this.confirmationRespondedByMemberId,
      isSettlement: isSettlement ?? this.isSettlement,
      settlementId: settlementId ?? this.settlementId,
      isRecurring: isRecurring ?? this.isRecurring,
      recurringId: recurringId ?? this.recurringId,
      recurringFrequency: recurringFrequency ?? this.recurringFrequency,
      recurringStartDate: recurringStartDate ?? this.recurringStartDate,
      recurringEndDate: clearRecurringEndDate
          ? null
          : recurringEndDate ?? this.recurringEndDate,
      recurringNeverEnds: recurringNeverEnds ?? this.recurringNeverEnds,
      paymentMethod: clearPaymentMethod
          ? null
          : paymentMethod ?? this.paymentMethod,
      isInstallment: isInstallment ?? this.isInstallment,
      installmentCount: clearInstallmentCount
          ? null
          : installmentCount ?? this.installmentCount,
      installmentNumber: clearInstallmentNumber
          ? null
          : installmentNumber ?? this.installmentNumber,
      installmentGroupId: clearInstallmentGroupId
          ? null
          : installmentGroupId ?? this.installmentGroupId,
      paymentSourceId: clearPaymentSourceId
          ? null
          : paymentSourceId ?? this.paymentSourceId,
      financialStatus: financialStatus ?? this.financialStatus,
      financialSettledAt: clearFinancialSettledAt
          ? null
          : financialSettledAt ?? this.financialSettledAt,
      financialReversedAt: clearFinancialReversedAt
          ? null
          : financialReversedAt ?? this.financialReversedAt,
      financialRevision: financialRevision ?? this.financialRevision,
      financialLedgerVersion:
          financialLedgerVersion ?? this.financialLedgerVersion,
      financialAmendedAt: clearFinancialAmendedAt
          ? null
          : financialAmendedAt ?? this.financialAmendedAt,
      financialAmendedByUserId: clearFinancialAmendedByUserId
          ? null
          : financialAmendedByUserId ?? this.financialAmendedByUserId,
      category: category ?? this.category,
      subcategory: subcategory ?? this.subcategory,
      notes: clearNotes ? null : notes ?? this.notes,
      items: items ?? this.items,
    );
  }

  static String _parseFinancialStatus(Map<String, dynamic> map) {
    final status = map['financialStatus']?.toString().trim();

    if (status == 'pending' ||
        status == 'settled' ||
        status == 'invoice' ||
        status == 'reversed') {
      return status!;
    }

    final paymentMethod = map['paymentMethod']?.toString();
    final installmentNumber = _parseNullableInt(map['installmentNumber']);

    if (paymentMethod == 'creditCard') {
      return 'invoice';
    }

    if (paymentMethod == 'boleto' ||
        paymentMethod == 'carne' ||
        ((_parseBool(map['isInstallment'])) && (installmentNumber ?? 1) > 1)) {
      return 'pending';
    }

    return 'settled';
  }

  static String? _parseNullableString(dynamic value) {
    final normalizedValue = value?.toString().trim();

    if (normalizedValue == null || normalizedValue.isEmpty) {
      return null;
    }

    return normalizedValue;
  }

  static int? _parseNullableInt(dynamic value) {
    if (value == null) {
      return null;
    }

    if (value is int) {
      return value;
    }

    if (value is num) {
      return value.toInt();
    }

    return int.tryParse(value.toString());
  }

  static int _parseNonNegativeInt(dynamic value) {
    final parsed = _parseNullableInt(value);
    return parsed == null || parsed < 0 ? 0 : parsed;
  }

  static double _parseDouble(dynamic value) {
    if (value is num) {
      return value.toDouble();
    }

    return double.tryParse(value?.toString() ?? '') ?? 0;
  }

  static bool _parseBool(dynamic value) {
    if (value is bool) {
      return value;
    }

    return value?.toString().toLowerCase() == 'true';
  }

  static DateTime? _parseDateTime(dynamic value) {
    if (value == null) {
      return null;
    }

    if (value is DateTime) {
      return value;
    }

    return DateTime.tryParse(value.toString());
  }

  static Map<String, double> _parseMemberShares(dynamic rawValue) {
    if (rawValue is! Map) {
      return const {};
    }

    final result = <String, double>{};

    for (final entry in rawValue.entries) {
      final memberId = entry.key.toString().trim();

      if (memberId.isEmpty) {
        continue;
      }

      result[memberId] = _parseDouble(entry.value);
    }

    return result;
  }
}
