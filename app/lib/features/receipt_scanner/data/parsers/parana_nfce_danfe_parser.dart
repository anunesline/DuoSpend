import 'package:html/parser.dart' show parse;

import '../../domain/models/receipt_scan_item.dart';
import '../../domain/models/receipt_scan_result.dart';

/// Parser estrito do HTML público da DANFE NFC-e PR. O HTML não atravessa
/// esta fronteira e qualquer divergência estrutural retorna null.
class ParanaNfceDanfeParser {
  const ParanaNfceDanfeParser();

  ReceiptScanResult? parseDanfe({
    required String html,
    required String expectedAccessKey,
  }) {
    final document = parse(html);
    final table = document.querySelector('#tabResult');
    final total = document.querySelector('#totalNota');
    final merchant = _text(document.querySelector('#u20'));
    if (table == null || total == null || merchant == null) return null;

    final items = <ReceiptScanItem>[];
    for (final row in table.querySelectorAll('tr')) {
      final description = _text(row.querySelector('span.txtTit2'));
      final codeText = _text(row.querySelector('span.RCod'));
      final quantity = _labelNumber(row.querySelector('span.Rqtd'));
      final unit = _labelText(row.querySelector('span.RUN'));
      final unitPrice = _labelNumber(row.querySelector('span.RvlUnit'));
      final itemTotal = _number(_text(row.querySelector('span.valor')));
      final printedCode = _code(codeText);
      if (description == null ||
          quantity == null ||
          quantity <= 0 ||
          unit == null ||
          unitPrice == null ||
          unitPrice <= 0 ||
          itemTotal == null ||
          itemTotal <= 0) {
        return null;
      }
      items.add(
        ReceiptScanItem(
          description: description,
          originalDescription: description,
          printedCode: printedCode,
          quantity: quantity,
          unit: unit,
          unitPrice: unitPrice,
          totalPrice: itemTotal,
        ),
      );
    }
    if (items.isEmpty) return null;

    final totals = _totals(total);
    final count = _integer(totals['QTD TOTAL DE ITENS']);
    final subtotal = totals['VALOR TOTAL R'];
    final discount = totals['DESCONTOS R'];
    final payable = totals['VALOR A PAGAR R'];
    final paymentLabel = total.querySelector('label.tx');
    final paid = _number(
      _text(paymentLabel?.parent?.querySelector('span.totalNumb')),
    );
    final payment = _payment(_text(paymentLabel));
    final key = _text(
      document.querySelector('span.chave'),
    )?.replaceAll(RegExp(r'\D'), '');
    if (count != items.length ||
        subtotal == null ||
        discount == null ||
        payable == null ||
        paid == null ||
        payment == null ||
        key != expectedAccessKey ||
        !_same(
          items.fold<double>(0, (sum, item) => sum + item.totalPrice!),
          subtotal,
        ) ||
        !_same(subtotal - discount, payable) ||
        !_same(paid, payable)) {
      return null;
    }

    final texts = document.querySelectorAll('#conteudo > .txtCenter > .text');
    final taxIds = texts
        .map(_text)
        .whereType<String>()
        .map((text) => text.replaceAll(RegExp(r'\D'), ''))
        .where((digits) => digits.length == 14)
        .toList(growable: false);
    final cnpj = taxIds.isEmpty ? null : taxIds.first;
    final address = texts
        .map(_text)
        .whereType<String>()
        .firstWhere((text) => !text.contains('CNPJ'), orElse: () => '');
    final general = document
        .querySelectorAll('[data-role="collapsible"]')
        .firstWhere(
          (node) =>
              _text(node.querySelector('h4')) == 'Informações gerais da Nota',
          orElse: () => document.createElement('div'),
        )
        .text;
    return ReceiptScanResult(
      rawText: '',
      merchant: merchant,
      merchantTaxId: cnpj,
      merchantAddress: address.isEmpty ? null : address,
      date: _date(general),
      subtotal: subtotal,
      discount: discount,
      totalAmount: payable,
      paymentMethodSuggestion: payment,
      items: List.unmodifiable(items),
    );
  }

  Map<String, double> _totals(dynamic total) {
    final values = <String, double>{};
    for (final row in total.querySelectorAll('div')) {
      final label = _normalize(_text(row.querySelector('label')) ?? '');
      final value = _number(_text(row.querySelector('span.totalNumb')));
      if (label.isNotEmpty && value != null) values[label] = value;
    }
    return values;
  }

  String? _text(dynamic node) {
    final value = node?.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return value == null || value.isEmpty ? null : value;
  }

  String? _labelText(dynamic node) {
    final value = _text(node)?.replaceFirst(RegExp(r'^[^:]+:\s*'), '').trim();
    return value == null || value.isEmpty ? null : value;
  }

  double? _labelNumber(dynamic node) => _number(_labelText(node));

  String? _code(String? value) {
    final match = RegExp(
      r'C[ÓO]DIGO:\s*([^\)]+)',
      caseSensitive: false,
    ).firstMatch(value ?? '');
    return match?.group(1)?.trim();
  }

  int? _integer(double? value) =>
      value == null || value % 1 != 0 ? null : value.toInt();

  double? _number(String? value) {
    final raw = value?.replaceAll(RegExp(r'[^0-9,.-]'), '').trim();
    if (raw == null || raw.isEmpty) return null;
    final normalized = raw.contains(',')
        ? raw.replaceAll('.', '').replaceAll(',', '.')
        : raw;
    return double.tryParse(normalized);
  }

  DateTime? _date(String value) {
    final match = RegExp(
      r'Emiss[aã]o:\s*(\d{2})/(\d{2})/(\d{4})\s+(\d{2}):(\d{2})',
      caseSensitive: false,
    ).firstMatch(value);
    if (match == null) return null;
    return DateTime(
      int.parse(match.group(3)!),
      int.parse(match.group(2)!),
      int.parse(match.group(1)!),
      int.parse(match.group(4)!),
      int.parse(match.group(5)!),
    );
  }

  String? _payment(String? value) {
    final text = _normalize(value ?? '');
    if (text.contains('DEBITO')) return 'debitCard';
    if (text.contains('CREDITO')) return 'creditCard';
    if (text.contains('PIX')) return 'pix';
    if (text.contains('DINHEIRO')) return 'cash';
    return null;
  }

  String _normalize(String value) => value
      .toUpperCase()
      .replaceAll('Á', 'A')
      .replaceAll('Ã', 'A')
      .replaceAll('Ç', 'C')
      .replaceAll('É', 'E')
      .replaceAll('Ê', 'E')
      .replaceAll('Í', 'I')
      .replaceAll('Ó', 'O')
      .replaceAll('Ú', 'U')
      .replaceAll(RegExp(r'[^A-Z0-9]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  bool _same(double left, double right) => (left - right).abs() <= .02;
}
