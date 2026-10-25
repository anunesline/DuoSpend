import 'package:app/features/home/data/models/credit_card_invoice_model.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/home/domain/services/orbit_home_overview_builder.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/domain/calendar/financial_calendar_entry.dart';
import 'package:app/features/transactions/domain/calendar/financial_calendar_service.dart';
import 'package:app/features/transactions/domain/calendar/financial_projection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const service = FinancialCalendarService();
  final today = DateTime(2026, 9, 23);
  final afterMidnight = DateTime(2026, 9, 23, 15);

  TransactionModel movement(
    String id,
    double value, {
    String type = 'expense',
    String status = 'pending',
    DateTime? date,
    DateTime? dueDate,
    DateTime? settledAt,
    bool recurring = false,
    String? paymentMethod,
  }) => TransactionModel(
    id: id,
    description: id,
    value: value,
    type: type,
    date: date ?? today,
    dueDate: dueDate,
    walletId: 'solo',
    category: 'Casa',
    subcategory: 'Outros',
    financialStatus: status,
    financialSettledAt: settledAt,
    paymentMethod: paymentMethod,
    isRecurring: recurring,
    recurringId: recurring ? id : null,
    recurringFrequency: recurring ? 'monthly' : null,
    recurringStartDate: recurring ? DateTime(2026, 8, 23) : null,
  );

  FinancialProjection projection({
    required DateTime now,
    List<TransactionModel> transactions = const [],
    List<CreditCardInvoiceModel> invoices = const [],
  }) => service.buildProjection(
    currentBalance: 1000,
    transactions: transactions,
    invoices: invoices,
    rangeStart: DateTime(now.year, now.month, now.day),
    rangeEnd: DateTime(2026, 9, 30),
    now: now,
  );

  test('receita e despesa futuras e de hoje compõem a projeção', () {
    final transactions = [
      movement('receita', 900, type: 'income'),
      movement('despesa', 550),
      movement('futura', 100, date: DateTime(2026, 9, 25)),
    ];
    final result = projection(now: afterMidnight, transactions: transactions);
    expect(result.projectedIncome, 900);
    expect(result.projectedExpense, 650);
    expect(result.projectedBalance, 1250);
  });

  test('virada do dia não remove recorrência ainda não efetivada', () {
    final transactions = [
      movement('Vale', 900, type: 'income', recurring: true),
      movement('Tokita', 550, recurring: true),
    ];
    final yesterday = projection(
      now: DateTime(2026, 9, 22, 15),
      transactions: transactions,
    );
    final current = projection(now: afterMidnight, transactions: transactions);
    expect(yesterday.projectedBalance, 1700);
    expect(current.projectedBalance, 1700);
    expect(current.entries.where((entry) => entry.isProjected), hasLength(4));
  });

  test('efetivada fica na lista mas não é efeito pendente adicional', () {
    final pending = movement('Vale', 900, type: 'income');
    final before = projection(now: afterMidnight, transactions: [pending]);
    final settled = movement('Vale', 900, type: 'income', status: 'settled');
    final after = service.buildProjection(
      currentBalance: 1900,
      transactions: [settled],
      invoices: const [],
      rangeStart: today,
      rangeEnd: DateTime(2026, 9, 30),
      now: afterMidnight,
    );
    expect(before.projectedBalance, 1900);
    expect(after.projectedBalance, 1900);
    expect(after.entries.single.transaction?.id, 'Vale');
    expect(after.entries.single.isProjected, isFalse);
  });

  test('efetivada usa a data real de pagamento no calendário', () {
    final dueDate = DateTime(2026, 9, 30);
    final settledAt = DateTime(2026, 10, 6, 22, 47);
    final transaction = movement(
      'efetivada-em-outro-mes',
      1500,
      status: 'settled',
      date: DateTime(2026, 9, 1),
      dueDate: dueDate,
      settledAt: settledAt,
    );
    final september = service.buildProjection(
      currentBalance: 1000,
      transactions: [transaction],
      invoices: const [],
      rangeStart: DateTime(2026, 9, 1),
      rangeEnd: DateTime(2026, 9, 30),
      now: DateTime(2026, 10, 6),
    );
    final october = service.buildProjection(
      currentBalance: 1000,
      transactions: [transaction],
      invoices: const [],
      rangeStart: DateTime(2026, 10, 1),
      rangeEnd: DateTime(2026, 10, 31),
      now: DateTime(2026, 10, 6),
    );

    expect(september.entries, isEmpty);
    final entry = october.entries.single;
    expect(entry.date, settledAt);
    expect(entry.transaction?.financialSettledAt, settledAt);
    expect(entry.isProjected, isFalse);
  });

  test('pendente usa vencimento e preserva status de atraso', () {
    final result = service.buildProjection(
      currentBalance: 1000,
      transactions: [
        movement(
          'pendente-vencida',
          203.35,
          date: DateTime(2026, 9, 1),
          dueDate: DateTime(2026, 9, 20),
        ),
      ],
      invoices: const [],
      rangeStart: DateTime(2026, 10, 1),
      rangeEnd: DateTime(2026, 10, 31),
      now: DateTime(2026, 10, 6),
    );

    final entry = result.entries.single;
    expect(entry.date, DateTime(2026, 9, 20));
    expect(entry.financialStatusLabel, 'Atrasada');
    expect(entry.isProjected, isTrue);
  });

  test('efetivada no mesmo mês aparece uma única vez na liquidação', () {
    final result = service.buildProjection(
      currentBalance: 1000,
      transactions: [
        movement(
          'mesmo-mes',
          80,
          status: 'settled',
          date: DateTime(2026, 9, 3),
          dueDate: DateTime(2026, 9, 20),
          settledAt: DateTime(2026, 9, 25, 14, 30),
        ),
      ],
      invoices: const [],
      rangeStart: DateTime(2026, 9, 1),
      rangeEnd: DateTime(2026, 9, 30),
      now: DateTime(2026, 9, 25),
    );

    expect(result.entries, hasLength(1));
    expect(result.entries.single.date, DateTime(2026, 9, 25, 14, 30));
  });

  test('ocorrência original recorrente efetivada não é somada outra vez', () {
    final original = TransactionModel(
      id: 'recorrente',
      description: 'recorrente',
      value: 200,
      type: 'expense',
      date: today,
      walletId: 'solo',
      category: 'Casa',
      subcategory: 'Outros',
      financialStatus: 'settled',
      isRecurring: true,
      recurringId: 'recorrente',
      recurringFrequency: 'monthly',
      recurringStartDate: today,
    );
    final result = projection(now: afterMidnight, transactions: [original]);
    expect(result.entries.single.isProjected, isFalse);
    expect(result.projectedBalance, 1000);
  });

  test('fatura não é duplicada por compra no crédito', () {
    final invoice = CreditCardInvoiceModel(
      id: 'fatura',
      cardId: 'cartao',
      ownerMemberId: 'one',
      referenceYear: 2026,
      referenceMonth: 9,
      closingDate: today,
      dueDate: today,
      total: 1500,
      createdAt: today,
      updatedAt: today,
    );
    final result = projection(
      now: afterMidnight,
      transactions: [
        movement(
          'compra',
          1500,
          status: 'invoice',
          paymentMethod: 'creditCard',
        ),
      ],
      invoices: [invoice],
    );
    expect(result.projectedExpense, 1500);
    expect(result.projectedBalance, -500);
    expect(
      result.entries.where((entry) => entry.transaction?.id == 'compra'),
      isEmpty,
    );
  });

  test(
    'parcelas no cartão compõem somente as faturas de suas competências',
    () {
      final invoices = [
        for (final month in [9, 10, 11])
          CreditCardInvoiceModel(
            id: '2026-$month',
            cardId: 'cartao',
            ownerMemberId: 'one',
            referenceYear: 2026,
            referenceMonth: month,
            closingDate: DateTime(2026, month, 30),
            dueDate: DateTime(2026, month, 30),
            total: 10,
            createdAt: today,
            updatedAt: today,
          ),
      ];
      final installments = [
        for (final month in [9, 10, 11])
          movement(
            'parcela-$month',
            10,
            status: 'invoice',
            date: DateTime(2026, month, 30),
            paymentMethod: 'creditCard',
          ),
      ];
      final result = service.buildProjection(
        currentBalance: 1000,
        transactions: installments,
        invoices: invoices,
        rangeStart: DateTime(2026, 9, 1),
        rangeEnd: DateTime(2026, 12, 31),
        now: afterMidnight,
      );

      expect(result.projectedExpense, 30);
      expect(result.entries, hasLength(3));
      expect(result.entries.map((entry) => entry.date.month), [9, 10, 11]);
      expect(
        result.entries.every(
          (entry) => entry.kind == FinancialCalendarEntryKind.creditCardInvoice,
        ),
        isTrue,
      );
    },
  );

  test('fatura sem valor não vira compromisso na competência seguinte', () {
    final emptyInvoice = CreditCardInvoiceModel(
      id: '2026-12',
      cardId: 'cartao',
      ownerMemberId: 'one',
      referenceYear: 2026,
      referenceMonth: 12,
      closingDate: DateTime(2026, 12, 30),
      dueDate: DateTime(2026, 12, 30),
      createdAt: today,
      updatedAt: today,
    );
    final result = service.buildProjection(
      currentBalance: 1000,
      transactions: const [],
      invoices: [emptyInvoice],
      rangeStart: DateTime(2026, 12, 1),
      rangeEnd: DateTime(2026, 12, 31),
      now: DateTime(2026, 12, 1),
    );

    expect(result.entries, isEmpty);
    expect(result.projectedExpense, 0);
  });

  test('fatura consolida compras do cartão sem compromisso duplicado', () {
    final invoice = CreditCardInvoiceModel(
      id: '2026-09',
      cardId: 'cartao',
      ownerMemberId: 'one',
      referenceYear: 2026,
      referenceMonth: 9,
      closingDate: DateTime(2026, 9, 30),
      dueDate: DateTime(2026, 9, 30),
      total: 30,
      createdAt: today,
      updatedAt: today,
    );
    final result = projection(
      now: afterMidnight,
      transactions: [
        movement('parcela', 10, status: 'invoice', paymentMethod: 'creditCard'),
        movement('compra', 20, status: 'invoice', paymentMethod: 'creditCard'),
      ],
      invoices: [invoice],
    );

    expect(result.projectedExpense, 30);
    expect(result.entries, hasLength(1));
    expect(result.entries.single.value, 30);
  });

  test(
    'pendências vencidas permanecem no saldo previsto e ficam atrasadas',
    () {
      for (final reference in [afterMidnight, DateTime(2026, 9, 24, 15)]) {
        final result = projection(
          now: reference,
          transactions: [
            movement('Tokita', 550, date: DateTime(2026, 9, 22)),
            movement('Vale', 900, type: 'income', date: DateTime(2026, 9, 22)),
          ],
        );
        expect(result.projectedExpense, 550);
        expect(result.projectedIncome, 900);
        expect(result.projectedBalance, 1350);
        expect(
          result.entries.map((entry) => entry.financialStatusLabel),
          everyElement('Atrasada'),
        );
      }
    },
  );

  test('pendência de hoje permanece prevista e efetivada não é somada', () {
    final result = projection(
      now: afterMidnight,
      transactions: [
        movement('hoje-despesa', 550),
        movement('hoje-receita', 900, type: 'income'),
        movement('efetivada', 1500, status: 'settled'),
      ],
    );
    expect(result.projectedExpense, 550);
    expect(result.projectedIncome, 900);
    expect(result.projectedBalance, 1350);
    expect(
      result.entries
          .firstWhere((entry) => entry.id == 'hoje-despesa')
          .financialStatusLabel,
      'Prevista',
    );
    expect(
      result.entries
          .firstWhere((entry) => entry.id == 'efetivada')
          .financialStatusLabel,
      'Efetivada',
    );
  });

  test(
    'recorrência vencida segue projetada até sua ocorrência ser materializada',
    () {
      final recurring = movement(
        'Tokita',
        550,
        recurring: true,
        date: DateTime(2026, 9, 22),
      ).copyWith(recurringStartDate: DateTime(2026, 9, 22));
      final result = projection(now: afterMidnight, transactions: [recurring]);
      final entry = result.entries.single;
      expect(entry.isProjected, isTrue);
      expect(entry.financialStatusLabel, 'Atrasada');
      expect(result.projectedBalance, 450);
    },
  );

  test('recorrência vencida em setembro continua pendente em outubro', () {
    final recurring = movement(
      'Tokita',
      550,
      recurring: true,
      date: DateTime(2026, 9, 22),
    ).copyWith(recurringStartDate: DateTime(2026, 9, 22));
    final result = service.buildProjection(
      currentBalance: 1000,
      transactions: [recurring],
      invoices: const [],
      rangeStart: DateTime(2026, 10, 1),
      rangeEnd: DateTime(2026, 10, 31),
      now: DateTime(2026, 10, 1, 15),
    );
    expect(
      result.entries
          .firstWhere((entry) => entry.date == DateTime(2026, 9, 22))
          .financialStatusLabel,
      'Atrasada',
    );
    expect(result.projectedExpense, 1100);
  });

  test(
    'fatura vencida não paga permanece projetada sem duplicar compra no crédito',
    () {
      final invoice = CreditCardInvoiceModel(
        id: 'fatura-vencida',
        cardId: 'cartao',
        ownerMemberId: 'one',
        referenceYear: 2026,
        referenceMonth: 9,
        closingDate: DateTime(2026, 9, 20),
        dueDate: DateTime(2026, 9, 22),
        total: 1500,
        createdAt: today,
        updatedAt: today,
      );
      final result = projection(
        now: afterMidnight,
        transactions: [
          movement(
            'compra-no-cartao',
            1500,
            status: 'invoice',
            paymentMethod: 'creditCard',
          ),
        ],
        invoices: [invoice],
      );
      expect(result.projectedExpense, 1500);
      expect(result.projectedBalance, -500);
      expect(
        result.entries
            .firstWhere(
              (entry) =>
                  entry.kind == FinancialCalendarEntryKind.creditCardInvoice,
            )
            .financialStatusLabel,
        'Atrasada',
      );
    },
  );

  test('Home e Calendário preservam o mesmo resultado após recarga', () {
    final wallet = WalletModel(
      id: 'solo',
      name: 'Solo',
      balance: 1000,
      type: WalletType.individual,
      ownerId: 'one',
      memberIds: const ['one'],
    );
    final transactions = [
      movement('Vale', 900, type: 'income', date: DateTime(2026, 9, 22)),
      movement('Tokita', 550, date: DateTime(2026, 9, 22)),
    ];
    final home = const OrbitHomeOverviewBuilder().build(
      wallet: wallet,
      currentUserId: 'one',
      reference: afterMidnight,
      transactions: transactions,
    );
    final calendar = service.buildProjection(
      currentBalance: home.wallet.balance,
      transactions: transactions,
      invoices: const [],
      rangeStart: today,
      rangeEnd: DateTime(2026, 9, 30),
      now: afterMidnight,
    );
    final reloaded = service.buildProjection(
      currentBalance: home.wallet.balance,
      transactions: transactions,
      invoices: const [],
      rangeStart: today,
      rangeEnd: DateTime(2026, 9, 30),
      now: afterMidnight,
    );
    expect(home.projection!.projectedBalance, calendar.projectedBalance);
    expect(reloaded.projectedBalance, calendar.projectedBalance);
  });
}
