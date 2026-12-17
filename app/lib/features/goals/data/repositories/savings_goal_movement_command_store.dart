import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// The exact payload of one financial command. No token or user profile is stored.
class PendingSavingsGoalMovement {
  const PendingSavingsGoalMovement({
    required this.userId,
    required this.goalId,
    required this.goalWalletId,
    required this.walletId,
    required this.operationId,
    required this.movementType,
    required this.amount,
    required this.occurredAt,
  });

  final String userId;
  final String goalId;
  final String goalWalletId;
  final String walletId;
  final String operationId;
  final String movementType;
  final double amount;
  final DateTime occurredAt;

  bool matches({
    required String userId,
    required String goalId,
    required String goalWalletId,
    required String walletId,
    required String movementType,
    required double amount,
  }) =>
      this.userId == userId &&
      this.goalId == goalId &&
      this.goalWalletId == goalWalletId &&
      this.walletId == walletId &&
      this.movementType == movementType &&
      this.amount == amount;

  Map<String, Object> toMap() => {
    'version': 1,
    'userId': userId,
    'goalId': goalId,
    'goalWalletId': goalWalletId,
    'walletId': walletId,
    'operationId': operationId,
    'movementType': movementType,
    'amount': amount,
    'occurredAt': occurredAt.toIso8601String(),
  };

  static PendingSavingsGoalMovement fromMap(Map<String, dynamic> data) {
    String field(String name) => data[name] is String
        ? (data[name] as String).trim()
        : '';
    final occurredAt = DateTime.tryParse(field('occurredAt'));
    final amount = data['amount'];
    if (data['version'] != 1 ||
        [field('userId'), field('goalId'), field('goalWalletId'),
         field('walletId'), field('operationId')].any((value) => value.isEmpty) ||
        !['contribution', 'withdrawal'].contains(field('movementType')) ||
        amount is! num || !amount.isFinite || amount <= 0 ||
        occurredAt == null) {
      throw const FormatException('Comando pendente de Cofrinho inválido.');
    }
    return PendingSavingsGoalMovement(
      userId: field('userId'),
      goalId: field('goalId'),
      goalWalletId: field('goalWalletId'),
      walletId: field('walletId'),
      operationId: field('operationId'),
      movementType: field('movementType'),
      amount: amount.toDouble(),
      occurredAt: occurredAt,
    );
  }
}

abstract interface class SavingsGoalMovementCommandStore {
  Future<PendingSavingsGoalMovement?> read(String userId);
  Future<PendingSavingsGoalMovement> saveIfVacant(
    PendingSavingsGoalMovement command,
  );
  Future<void> removeIfMatches(PendingSavingsGoalMovement command);
}

class SharedPreferencesSavingsGoalMovementCommandStore
    implements SavingsGoalMovementCommandStore {
  static const _prefix = 'orbit.goal.pending.v1.';
  static Future<void> _tail = Future<void>.value();

  String _key(String userId) => '$_prefix${Uri.encodeComponent(userId)}';

  Future<T> _serialized<T>(Future<T> Function() work) async {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    await previous;
    try {
      return await work();
    } finally {
      done.complete();
    }
  }

  PendingSavingsGoalMovement? _decode(String? raw, String userId) {
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) throw const FormatException('Formato inválido.');
      final command = PendingSavingsGoalMovement.fromMap(
        Map<String, dynamic>.from(decoded),
      );
      if (command.userId != userId) throw const FormatException('UID divergente.');
      return command;
    } catch (_) {
      // Never erase an unreadable financial command or replace its operationId.
      throw StateError('Pendência de Cofrinho inválida; nenhuma nova movimentação é permitida.');
    }
  }

  @override
  Future<PendingSavingsGoalMovement?> read(String userId) => _serialized(() async {
    final preferences = await SharedPreferences.getInstance();
    return _decode(preferences.getString(_key(userId)), userId);
  });

  @override
  Future<PendingSavingsGoalMovement> saveIfVacant(
    PendingSavingsGoalMovement command,
  ) => _serialized(() async {
    final preferences = await SharedPreferences.getInstance();
    final key = _key(command.userId);
    final existing = _decode(preferences.getString(key), command.userId);
    if (existing != null) return existing;
    if (!await preferences.setString(key, jsonEncode(command.toMap()))) {
      throw StateError('Não foi possível persistir a movimentação pendente.');
    }
    return command;
  });

  @override
  Future<void> removeIfMatches(PendingSavingsGoalMovement command) => _serialized(() async {
    final preferences = await SharedPreferences.getInstance();
    final key = _key(command.userId);
    final existing = _decode(preferences.getString(key), command.userId);
    if (existing == null) return;
    if (existing.operationId != command.operationId ||
        jsonEncode(existing.toMap()) != jsonEncode(command.toMap())) {
      throw StateError('A pendência mudou; ela não será apagada.');
    }
    if (!await preferences.remove(key)) {
      throw StateError('Não foi possível limpar a movimentação confirmada.');
    }
  });
}
