import 'dart:convert';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef SettlementCreationCallable = Future<Map<String, dynamic>> Function(
    String name, Map<String, dynamic> payload);

class PendingSettlementCreation {
  const PendingSettlementCreation({required this.uid, required this.walletId,
    required this.sourceKind, required this.sourceKey, required this.commands});

  final String uid;
  final String walletId;
  final String sourceKind;
  final String sourceKey;
  final List<Map<String, dynamic>> commands;

  Map<String, dynamic> toMap() => {'uid': uid, 'walletId': walletId,
    'sourceKind': sourceKind, 'sourceKey': sourceKey, 'commands': commands};

  static PendingSettlementCreation fromMap(Map<String, dynamic> value) =>
      PendingSettlementCreation(
        uid: value['uid'] as String, walletId: value['walletId'] as String,
        sourceKind: value['sourceKind'] as String,
        sourceKey: value['sourceKey'] as String,
        commands: (value['commands'] as List).map((item) =>
            Map<String, dynamic>.from(item as Map)).toList(growable: false),
      );
}

/// The exact backend payload is durable before the first financial write.
/// A different action cannot replace an unresolved command for the same wallet.
class PendingSettlementCreationStore {
  const PendingSettlementCreationStore();

  String _key(String uid, String walletId) =>
      'orbit.pending_settlement_creation.v1.${Uri.encodeComponent(uid)}.${Uri.encodeComponent(walletId)}';

  Future<PendingSettlementCreation?> load(String uid, String walletId) async {
    final raw = (await SharedPreferences.getInstance()).getString(_key(uid, walletId));
    if (raw == null) return null;
    final command = PendingSettlementCreation.fromMap(
        Map<String, dynamic>.from(jsonDecode(raw) as Map));
    if (command.uid != uid || command.walletId != walletId ||
        command.sourceKind.isEmpty || command.sourceKey.isEmpty ||
        command.commands.isEmpty) {
      throw const FormatException('Comando financeiro pendente inválido.');
    }
    return command;
  }

  Future<void> stage(PendingSettlementCreation command) async {
    final previous = await load(command.uid, command.walletId);
    if (previous != null) {
      if (_canonical(previous.toMap()) != _canonical(command.toMap())) {
        throw StateError('Há uma movimentação anterior sem resultado confirmado. Atualize os acertos.');
      }
      return;
    }
    final saved = await (await SharedPreferences.getInstance())
        .setString(_key(command.uid, command.walletId), jsonEncode(command.toMap()));
    if (!saved) throw StateError('Não foi possível preservar a identidade da movimentação.');
  }

  Future<void> clear(PendingSettlementCreation command) async {
    final current = await load(command.uid, command.walletId);
    if (current == null || _canonical(current.toMap()) != _canonical(command.toMap())) {
      throw StateError('A identidade pendente mudou antes da confirmação.');
    }
    if (!await (await SharedPreferences.getInstance())
        .remove(_key(command.uid, command.walletId))) {
      throw StateError('A confirmação foi recebida, mas a pendência local não pôde ser limpa.');
    }
  }

  Future<String> recover(PendingSettlementCreation command,
      {SettlementCreationCallable? callable, String? Function()? currentUid}) async {
    if (currentUid != null && currentUid() != command.uid) {
      throw StateError('Sessão alterada antes da recuperação financeira.');
    }
    final persisted = await load(command.uid, command.walletId);
    if (persisted == null || _canonical(persisted.toMap()) != _canonical(command.toMap())) {
      throw StateError('O comando persistido não corresponde à tentativa de recuperação.');
    }
    final send = callable ?? _callFirebase;
    var cardPurchaseConfirmedWithoutSettlement =
        command.sourceKind == 'credit-card-purchase';
    for (final entry in command.commands) {
      if (currentUid != null && currentUid() != command.uid) {
        throw StateError('Sessão alterada durante a recuperação financeira.');
      }
      final name = entry['name'] as String;
      final payload = Map<String, dynamic>.from(entry['payload'] as Map);
      final result = await send(name, payload);
      cardPurchaseConfirmedWithoutSettlement =
          cardPurchaseConfirmedWithoutSettlement &&
          name == 'registerCreditCardPurchase' &&
          result['reconciliationStatus'] == 'notRequired';
    }
    if (cardPurchaseConfirmedWithoutSettlement) {
      if (currentUid != null && currentUid() != command.uid) {
        throw StateError('Sessão alterada durante a recuperação financeira.');
      }
      await clear(command);
      return 'notRequired';
    }
    final result = await send('reconcileSharedSettlementSource', {
      'walletId': command.walletId, 'sourceKind': command.sourceKind,
      'sourceKey': command.sourceKey,
    });
    final status = result['status'];
    if (currentUid != null && currentUid() != command.uid) {
      throw StateError('Sessão alterada durante a recuperação financeira.');
    }
    if (status == 'applied' || status == 'notRequired') {
      await clear(command);
      return status as String;
    }
    return 'pending';
  }

  Future<Map<String, dynamic>> _callFirebase(String name,
      Map<String, dynamic> payload) async {
    final response = await FirebaseFunctions.instance.httpsCallable(name).call(payload);
    return Map<String, dynamic>.from(response.data as Map);
  }
}

String _canonical(dynamic value) {
  dynamic sorted(dynamic item) {
    if (item is Map) {
      final keys = item.keys.map((key) => key.toString()).toList()..sort();
      return {for (final key in keys) key: sorted(item[key])};
    }
    if (item is List) return item.map(sorted).toList();
    return item;
  }
  return jsonEncode(sorted(value));
}
