import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class PendingFinancialCommand {
  const PendingFinancialCommand({
    required this.commandId,
    required this.transactionId,
    required this.amendmentFingerprint,
    this.uid,
    this.walletId,
    this.payload,
  });

  final String commandId;
  final String transactionId;
  final String amendmentFingerprint;
  final String? uid;
  final String? walletId;
  final Map<String, dynamic>? payload;

  Map<String, dynamic> toMap() => {
    'commandId': commandId,
    'transactionId': transactionId,
    'amendmentFingerprint': amendmentFingerprint,
    if (uid != null) 'uid': uid,
    if (walletId != null) 'walletId': walletId,
    if (payload != null) 'payload': payload,
  };

  static PendingFinancialCommand? fromMap(Map<String, dynamic> map) {
    final commandId = map['commandId']?.toString().trim() ?? '';
    final transactionId = map['transactionId']?.toString().trim() ?? '';
    final amendmentFingerprint = map['amendmentFingerprint']?.toString() ?? '';
    if (commandId.isEmpty ||
        transactionId.isEmpty ||
        amendmentFingerprint.isEmpty) {
      return null;
    }
    return PendingFinancialCommand(
      commandId: commandId,
      transactionId: transactionId,
      amendmentFingerprint: amendmentFingerprint,
      uid: map['uid']?.toString(),
      walletId: map['walletId']?.toString(),
      payload: map['payload'] is Map
          ? Map<String, dynamic>.from(map['payload'] as Map)
          : null,
    );
  }
}

abstract interface class FinancialCommandStore {
  Future<PendingFinancialCommand?> find({
    required String transactionId,
    required String amendmentFingerprint,
  });

  Future<void> save(PendingFinancialCommand command);

  Future<PendingFinancialCommand?> findUnresolved({
    required String uid,
    required String walletId,
  });

  Future<void> remove(String commandId);
}

class SharedPreferencesFinancialCommandStore implements FinancialCommandStore {
  static const _key = 'orbit.pending_financial_commands.v1';

  Future<List<String>> pendingInvoiceCorrectionWallets(String uid) async {
    final commands = await _read();
    return commands.where((command) => command.uid == uid &&
        command.walletId != null && command.payload?['cardId'] != null)
        .map((command) => command.walletId!).toSet().toList(growable: false);
  }

  @override
  Future<PendingFinancialCommand?> find({
    required String transactionId,
    required String amendmentFingerprint,
  }) async {
    final commands = await _read();
    for (final command in commands) {
      if (command.transactionId == transactionId &&
          command.amendmentFingerprint == amendmentFingerprint) {
        return command;
      }
    }
    return null;
  }

  @override
  Future<PendingFinancialCommand?> findUnresolved({
    required String uid,
    required String walletId,
  }) async {
    final commands = await _read();
    for (final command in commands) {
      if (command.uid == uid && command.walletId == walletId) return command;
    }
    return null;
  }

  @override
  Future<void> save(PendingFinancialCommand command) async {
    final commands = await _read();
    for (final existing in commands) {
      if (existing.uid == command.uid && existing.walletId == command.walletId &&
          existing.uid != null && existing.commandId != command.commandId) {
        throw StateError('Há outra emenda pendente nesta carteira.');
      }
      if (existing.commandId == command.commandId &&
          financialAmendmentFingerprint(existing.toMap()) !=
              financialAmendmentFingerprint(command.toMap())) {
        throw StateError('O comando financeiro pendente não pode ser sobrescrito.');
      }
    }
    final next = [
      ...commands.where((item) => item.commandId != command.commandId),
      command,
    ];
    await _write(next);
  }

  @override
  Future<void> remove(String commandId) async {
    final commands = await _read();
    await _write(
      commands.where((item) => item.commandId != commandId).toList(),
    );
  }

  Future<List<PendingFinancialCommand>> _read() async {
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final values = jsonDecode(raw) as List<dynamic>;
      final commands = <PendingFinancialCommand>[];
      for (final value in values) {
        if (value is! Map) throw const FormatException('Comando financeiro inválido.');
        final command = PendingFinancialCommand.fromMap(
          Map<String, dynamic>.from(value),
        );
        if (command == null) throw const FormatException('Comando financeiro inválido.');
        commands.add(command);
      }
      return commands;
    } catch (_) {
      throw const FormatException('Comandos financeiros pendentes inválidos.');
    }
  }

  Future<void> _write(List<PendingFinancialCommand> commands) async {
    final saved = await (await SharedPreferences.getInstance()).setString(
      _key,
      jsonEncode(commands.map((command) => command.toMap()).toList()),
    );
    if (!saved) throw StateError('Não foi possível persistir o comando financeiro.');
  }
}

String financialAmendmentFingerprint(Map<String, dynamic> payload) =>
    jsonEncode(_stableValue(payload));

dynamic _stableValue(dynamic value) {
  if (value is Map) {
    final entries = value.entries.toList()
      ..sort(
        (left, right) => left.key.toString().compareTo(right.key.toString()),
      );
    return {
      for (final entry in entries)
        entry.key.toString(): _stableValue(entry.value),
    };
  }
  if (value is List) return value.map(_stableValue).toList(growable: false);
  return value;
}
