import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../../data/models/transaction_model.dart';

/// Delivers a payment-request notification after the shared transaction has
/// already been persisted as pending. The transaction remains the source of
/// truth; this service never changes a balance, invoice, or ledger entry.
class TransactionPaymentRequestNotificationService {
  static const _defaultEndpoint = String.fromEnvironment(
    'TRANSACTION_PAYMENT_REQUEST_ENDPOINT',
    defaultValue:
        'https://duospend-household-reminders.saturnlabstech.workers.dev/transactions/payment-requests',
  );

  TransactionPaymentRequestNotificationService({
    FirebaseAuth? auth,
    http.Client? client,
    Uuid? uuid,
    String endpoint = _defaultEndpoint,
  }) : _auth = auth ?? FirebaseAuth.instance,
       _client = client ?? http.Client(),
       _uuid = uuid ?? const Uuid(),
       _endpoint = endpoint.trim();

  final FirebaseAuth _auth;
  final http.Client _client;
  final Uuid _uuid;
  final String _endpoint;

  Future<void> notifyPartner({
    required TransactionModel transaction,
    required String recipientUserId,
  }) async {
    if (_endpoint.isEmpty) {
      throw StateError(
        'TRANSACTION_PAYMENT_REQUEST_ENDPOINT não foi configurado para esta build.',
      );
    }
    final user = _auth.currentUser;
    if (user == null) {
      throw StateError(
        'É necessário estar autenticado para solicitar pagamento.',
      );
    }
    final token = await user.getIdToken(true);
    if (token == null || token.isEmpty) {
      throw StateError('Não foi possível validar a sessão atual.');
    }
    final response = await _client.post(
      Uri.parse(_endpoint),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'requestId': _uuid.v4(),
        'transactionId': transaction.id,
        'walletId': transaction.walletId,
        // The Worker derives and validates the recipient from the persisted
        // planned payer. This is informational only and cannot grant access.
        'recipientUserId': recipientUserId,
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final message = _readMessage(response.body);
      throw StateError(
        message ?? 'Não foi possível notificar o responsável pelo pagamento.',
      );
    }
    final data = _decode(response.body);
    if (data['ok'] != true ||
        (data['messageId']?.toString().trim().isEmpty ?? true)) {
      throw StateError('O servidor não confirmou a solicitação de pagamento.');
    }
  }

  static Map<String, dynamic> _decode(String source) {
    try {
      final value = jsonDecode(source);
      return value is Map<String, dynamic> ? value : const {};
    } catch (_) {
      return const {};
    }
  }

  static String? _readMessage(String source) {
    final message = _decode(source)['error']?.toString().trim();
    return message == null || message.isEmpty ? null : message;
  }
}
