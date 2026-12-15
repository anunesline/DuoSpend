import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class PendingInvoiceCommand {
  const PendingInvoiceCommand({
    required this.commandId,
    required this.operation,
    required this.entityId,
    required this.payloadFingerprint,
    this.uid,
    this.walletId,
    this.payload,
  });

  final String commandId;
  final String operation;
  final String entityId;
  final String payloadFingerprint;
  final String? uid;
  final String? walletId;
  final Map<String, dynamic>? payload;

  Map<String, dynamic> toMap() => {
    'commandId': commandId,
    'operation': operation,
    'entityId': entityId,
    'payloadFingerprint': payloadFingerprint,
    if (uid != null) 'uid': uid,
    if (walletId != null) 'walletId': walletId,
    if (payload != null) 'payload': payload,
  };

  static PendingInvoiceCommand? fromMap(Map<String, dynamic> map) {
    final commandId = map['commandId']?.toString().trim() ?? '';
    final operation = map['operation']?.toString().trim() ?? '';
    final entityId = map['entityId']?.toString().trim() ?? '';
    final payloadFingerprint =
        map['payloadFingerprint']?.toString().trim() ?? '';
    if ([
      commandId,
      operation,
      entityId,
      payloadFingerprint,
    ].any((value) => value.isEmpty)) {
      return null;
    }
    return PendingInvoiceCommand(
      commandId: commandId,
      operation: operation,
      entityId: entityId,
      payloadFingerprint: payloadFingerprint,
      uid: map['uid']?.toString(),
      walletId: map['walletId']?.toString(),
      payload: map['payload'] is Map
          ? Map<String, dynamic>.from(map['payload'] as Map)
          : null,
    );
  }
}

abstract interface class InvoiceCommandStore {
  Future<PendingInvoiceCommand?> find({
    required String operation,
    required String entityId,
    required String payloadFingerprint,
  });

  Future<void> save(PendingInvoiceCommand command);
  Future<PendingInvoiceCommand?> findUnresolved({
    required String uid,
    required String walletId,
    required String operation,
  });
  Future<void> remove(String commandId);
}

class SharedPreferencesInvoiceCommandStore implements InvoiceCommandStore {
  static const _key = 'orbit.pending_invoice_commands.v1';

  @override
  Future<PendingInvoiceCommand?> find({
    required String operation,
    required String entityId,
    required String payloadFingerprint,
  }) async {
    final commands = await _read();
    for (final command in commands) {
      if (command.operation == operation &&
          command.entityId == entityId &&
          command.payloadFingerprint == payloadFingerprint) {
        return command;
      }
    }
    return null;
  }

  @override
  Future<PendingInvoiceCommand?> findUnresolved({
    required String uid,
    required String walletId,
    required String operation,
  }) async {
    for (final command in await _read()) {
      if (command.uid == uid && command.walletId == walletId &&
          command.operation == operation) {
        return command;
      }
    }
    return null;
  }

  @override
  Future<void> save(PendingInvoiceCommand command) async {
    final commands = await _read();
    for (final existing in commands) {
      if (existing.uid != null && existing.uid == command.uid &&
          existing.walletId == command.walletId &&
          existing.operation == command.operation &&
          existing.commandId != command.commandId) {
        throw StateError('Há uma operação de responsabilidade pendente nesta carteira.');
      }
      if (existing.commandId == command.commandId &&
          invoiceCommandFingerprint(existing.toMap()) !=
              invoiceCommandFingerprint(command.toMap())) {
        throw StateError('O comando pendente não pode ser sobrescrito.');
      }
    }
    await _write([
      ...commands.where((item) => item.commandId != command.commandId),
      command,
    ]);
  }

  @override
  Future<void> remove(String commandId) async {
    final commands = await _read();
    await _write(
      commands.where((item) => item.commandId != commandId).toList(),
    );
  }

  Future<List<PendingInvoiceCommand>> _read() async {
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final commands = <PendingInvoiceCommand>[];
      for (final value in jsonDecode(raw) as List<dynamic>) {
        if (value is! Map) throw const FormatException('Comando inválido.');
        final command = PendingInvoiceCommand.fromMap(
          Map<String, dynamic>.from(value));
        if (command == null) throw const FormatException('Comando inválido.');
        commands.add(command);
      }
      return commands;
    } catch (_) {
      throw const FormatException('Comandos de fatura pendentes inválidos.');
    }
  }

  Future<void> _write(List<PendingInvoiceCommand> commands) async {
    final saved = await (await SharedPreferences.getInstance()).setString(
      _key,
      jsonEncode(commands.map((command) => command.toMap()).toList()),
    );
    if (!saved) throw StateError('Não foi possível preservar o comando financeiro.');
  }
}

String invoiceCommandFingerprint(Map<String, dynamic> payload) =>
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
