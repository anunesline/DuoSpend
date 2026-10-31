import '../models/receipt_scan_item.dart';
import '../models/receipt_scan_result.dart';
import 'receipt_spatial_layout_reconstructor.dart';

/// Interpreta texto produzido pelo OCR local. Campos incertos ficam vazios.
class ReceiptTextParser {
  const ReceiptTextParser();

  ReceiptScanResult parse(String text, {ReceiptSpatialLayout? spatialLayout}) {
    final lines = text
        .replaceAll('\r', '')
        .split('\n')
        .map(
          (line) => line
              .replaceAllMapped(
                RegExp(r'(?<=\d)([,.])\s+(?=\d{2}(?:\D|$))'),
                (match) => match.group(1)!,
              )
              .replaceAll(RegExp(r'\s+'), ' ')
              .trim(),
        )
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    return ReceiptScanResult(
      rawText: text,
      merchant: _merchant(lines),
      merchantTaxId: _merchantTaxId(lines),
      merchantAddress: _merchantAddress(lines),
      date: _date(lines),
      subtotal:
          _labelledMoney(
            lines,
            RegExp(
              r'^(?:SUB\s*TOTAL|VALOR\s+DOS\s+PRODUTOS)\b',
              caseSensitive: false,
            ),
          ) ??
          _summaryTotals(lines)?.subtotal,
      discount:
          _labelledMoney(
            lines,
            RegExp(
              r'^(?:DESCONTO|DESCONTOS|TOTAL\s+DESCONTOS)\b',
              caseSensitive: false,
            ),
          )?.abs() ??
          _summaryTotals(lines)?.discount,
      totalAmount: _totalAmount(lines) ?? _summaryTotals(lines)?.total,
      paymentMethodSuggestion: _payment(text),
      items: spatialLayout?.items.isNotEmpty == true
          ? spatialLayout!.items
          : _items(lines),
    );
  }

  String? _merchant(List<String> lines) {
    for (final line in lines.take(20)) {
      final fromTaxId = _merchantAfterTaxId(line);
      if (fromTaxId != null) return fromTaxId;
    }
    for (final line in lines.take(20)) {
      if (_irrelevant(line) || !RegExp(r'[A-Za-zÀ-ÿ]{2}').hasMatch(line))
        continue;
      if (_isAddress(line)) continue;
      return line;
    }
    return null;
  }

  String? _merchantTaxId(List<String> lines) {
    for (final line in lines.take(20)) {
      final match = _taxIdMatch(line);
      if (match == null) continue;
      final digits = match.group(1)!.replaceAll(RegExp(r'\D'), '');
      if (digits.length == 14) return digits;
    }
    return null;
  }

  String? _merchantAfterTaxId(String line) {
    final match = _taxIdMatch(line);
    if (match == null) return null;
    final remainder = match
        .group(2)!
        .trim()
        .replaceFirst(RegExp(r'^[\s:;|–—-]+'), '')
        .trim();
    if (remainder.isEmpty || _isAddress(remainder)) return null;
    if (!_plausibleDescription(remainder)) return null;
    return remainder;
  }

  String? _merchantAddress(List<String> lines) {
    for (final line in lines.take(20)) {
      if (_isAddress(line)) return line;
    }
    return null;
  }

  bool _isAddress(String line) => RegExp(
    r'^\s*(?:R\.?|RUA|AV\.?|AVENIDA|AL\.?|ALAMEDA|TRAV\.?|TRAVESSA|ROD\.?|RODOVIA)\b|\b\d{5}-?\d{3}\b',
    caseSensitive: false,
  ).hasMatch(line);

  RegExpMatch? _taxIdMatch(String line) => RegExp(
    r'^\s*(?:CNPJ|[Tt]NPJ)\s*[:.]?\s*([\d./-]{14,18})\s*(.*)$',
    caseSensitive: false,
  ).firstMatch(line);

  DateTime? _date(List<String> lines) {
    final pattern = RegExp(r'\b(\d{2})[/.-](\d{2})[/.-](\d{2}|\d{4})\b');
    final preferred = lines.where(
      (line) => RegExp(
        r'EMISS[AÃ]O|DATA\s+DA\s+COMPRA',
        caseSensitive: false,
      ).hasMatch(line),
    );
    for (final line in [...preferred, ...lines]) {
      final match = pattern.firstMatch(line);
      if (match == null) continue;
      final day = int.parse(match.group(1)!);
      final month = int.parse(match.group(2)!);
      final rawYear = int.parse(match.group(3)!);
      final year = rawYear < 100 ? rawYear + 2000 : rawYear;
      final date = DateTime(year, month, day);
      if (date.day == day && date.month == month && date.year == year)
        return date;
    }
    return null;
  }

  double? _labelledMoney(List<String> lines, RegExp label) {
    final trailing = RegExp(r'(-?\d[\d.,]*[.,]\d{2})\s*$');
    for (final line in lines) {
      if (!label.hasMatch(_normalized(line))) continue;
      final match = trailing.firstMatch(line);
      if (match != null) return _number(match.group(1)!);
    }
    return null;
  }

  double? _totalAmount(List<String> lines) {
    final labels = [
      RegExp(r'VALOR\s+A\s+PAGAR\b', caseSensitive: false),
      RegExp(r'VALOR\s+TOTAL\b', caseSensitive: false),
      RegExp(r'^TOTAL\b', caseSensitive: false),
    ];
    for (final label in labels) {
      for (final line in lines) {
        final normalized = _normalized(line);
        if (!label.hasMatch(normalized) ||
            RegExp(
              r'QTDE|ITENS|SUBTOTAL|DESCONTOS|PAGO|TROCO',
            ).hasMatch(normalized)) {
          continue;
        }
        final value = _trailingMoney(line);
        if (value != null && value >= 0) return value;
      }
    }
    return null;
  }

  double? _trailingMoney(String line) {
    final match = RegExp(r'(-?\d[\d.,]*[.,]\d{2})\s*$').firstMatch(line);
    return match == null ? null : _number(match.group(1)!);
  }

  _SummaryTotals? _summaryTotals(List<String> lines) {
    for (var index = 0; index + 3 < lines.length; index++) {
      final subtotal = _moneyOnly(lines[index]);
      final discount = _moneyOnly(lines[index + 1]);
      final total = _moneyOnly(lines[index + 2]);
      if (subtotal == null || discount == null || total == null) continue;
      if (discount >= 0 || subtotal <= 0 || total <= 0) continue;
      final following = _normalized(lines[index + 3]);
      if (!RegExp(r'VALOR|UALOR|PAGO|TOTAL').hasMatch(following)) continue;
      if ((subtotal + discount - total).abs() > 0.02) continue;
      return _SummaryTotals(
        subtotal: subtotal,
        discount: discount.abs(),
        total: total,
      );
    }
    return null;
  }

  String? _payment(String text) {
    final upper = _normalized(text);
    if (upper.contains('PIX')) return 'pix';
    if (upper.contains('CRÉDITO') || upper.contains('CREDITO'))
      return 'creditCard';
    if (upper.contains('DÉBITO') ||
        upper.contains('DEBITO') ||
        upper.contains('DEBITA'))
      return 'debitCard';
    if (upper.contains('DINHEIRO')) return 'cash';
    return null;
  }

  List<ReceiptScanItem>? _separatedItems(List<String> lines) {
    final section = _productSection(lines);
    if (section == null) return null;
    final candidates = <_ProductCandidate>[];
    for (var index = section.start + 1; index < section.end; index++) {
      final line = lines[index];
      final ordinal = RegExp(r'^\s*(\d{1,3})\s+(.+)$').firstMatch(line);
      if (ordinal != null) {
        final candidate = _productCandidate(ordinal.group(2)!);
        if (candidate != null) candidates.add(candidate);
        continue;
      }
      if (candidates.isNotEmpty && _looksLikePrintedCodeLine(line)) {
        final candidate = _productCandidate(line);
        if (candidate != null) candidates.add(candidate);
      }
    }
    if (candidates.length < 2) return null;

    final values = <_QuantityPrice>[];
    for (var index = section.end + 1; index < lines.length; index++) {
      final quantity = _parseQuantityLine(lines[index]);
      if (quantity != null) values.add(quantity);
    }
    if (values.length == candidates.length && _valuesReconcile(lines, values)) {
      return [
        for (var index = 0; index < candidates.length; index++)
          candidates[index].toItem(values[index]),
      ];
    }
    return [for (final candidate in candidates) candidate.toItem(null)];
  }

  _ProductSection? _productSection(List<String> lines) {
    var header = -1;
    for (var index = 0; index < lines.length; index++) {
      final compact = _compact(lines[index]);
      if (compact.contains('CODIGO') && compact.contains('DESCR')) {
        header = index;
        break;
      }
    }
    if (header < 0) return null;
    for (var index = header + 1; index < lines.length; index++) {
      final compact = _compact(lines[index]);
      if (compact.contains('QTDETOTALDEITENS') ||
          compact.contains('FORMAPAGAMENTO')) {
        return _ProductSection(start: header, end: index);
      }
    }
    return null;
  }

  _ProductCandidate? _productCandidate(String remainder) {
    final split = _splitProductCode(remainder);
    if (split == null || !_plausibleDescription(split.description)) return null;
    return _ProductCandidate(
      description: _cleanDescription(split.description),
      originalDescription: remainder.trim(),
      printedCode: split.code,
    );
  }

  _CodeDescription? _splitProductCode(String value) {
    final single = RegExp(
      r'^([0-9A-Za-z|]{8,14})\s+(.+)$',
    ).firstMatch(value.trim());
    if (single != null && _digitCount(single.group(1)!) >= 6) {
      return _CodeDescription(
        code: single.group(1)!,
        description: single.group(2)!,
      );
    }
    final pair = RegExp(
      r'^([0-9A-Za-z|]{4,8}\s+[0-9A-Za-z|]{4,14})\s+(.+)$',
    ).firstMatch(value.trim());
    if (pair != null && _digitCount(pair.group(1)!) >= 6) {
      return _CodeDescription(
        code: pair.group(1)!,
        description: pair.group(2)!,
      );
    }
    return null;
  }

  bool _looksLikePrintedCodeLine(String line) =>
      _splitProductCode(line) != null;

  int _digitCount(String value) => RegExp(r'\d').allMatches(value).length;

  bool _valuesReconcile(List<String> lines, List<_QuantityPrice> values) {
    final totals = _summaryTotals(lines);
    if (totals == null || values.any((value) => value.totalPrice == null)) {
      return false;
    }
    final sum = values.fold<double>(
      0,
      (total, value) => total + value.totalPrice!,
    );
    return (sum - totals.subtotal).abs() <= 0.02 ||
        (sum - totals.total - totals.discount).abs() <= 0.02;
  }

  List<ReceiptScanItem> _items(List<String> lines) {
    final separated = _separatedItems(lines);
    if (separated != null) return List.unmodifiable(separated);
    final result = <ReceiptScanItem>[];
    var closed = false;
    for (var index = 0; index < lines.length; index++) {
      final line = lines[index];
      if (_endsItems(line)) {
        closed = true;
        continue;
      }
      if (closed) continue;
      if (_parseQuantityLine(line) != null) continue;
      final itemLine = _stripOrdinal(line);

      final itemDiscount = _discountLine(line);
      if (_isDiscountLabel(line)) {
        final hasFollowingItem = _hasFollowingItem(lines, index);
        if (itemDiscount != null && result.isNotEmpty && hasFollowingItem) {
          result[result.length - 1] = result.last.copyWith(
            discount: itemDiscount.abs(),
          );
        }
        if (_trailingMoney(line) == null && index + 1 < lines.length) {
          final nextDiscount = _moneyOnly(lines[index + 1]);
          if (nextDiscount != null && hasFollowingItem) {
            if (result.isNotEmpty) {
              result[result.length - 1] = result.last.copyWith(
                discount: nextDiscount.abs(),
              );
            }
            index++;
          }
        }
        continue;
      }
      if (_irrelevant(line)) continue;

      final detailed = _parseDetailedItem(itemLine);
      if (detailed != null) {
        result.add(detailed);
        continue;
      }

      if (index + 1 < lines.length &&
          !_irrelevant(lines[index + 1]) &&
          !_endsItems(lines[index + 1])) {
        final next = _parseQuantityLine(lines[index + 1]);
        if (next != null && _plausibleDescription(itemLine)) {
          result.add(
            ReceiptScanItem(
              description: _cleanDescription(itemLine),
              originalDescription: itemLine,
              printedCode: _printedCode(itemLine),
              quantity: next.quantity,
              unit: next.unit,
              unitPrice: next.unitPrice,
              totalPrice: next.totalPrice,
            ),
          );
          index++;
          continue;
        }
      }

      final single = _parseTotalOnly(itemLine);
      if (single != null) {
        result.add(single);
      }
    }
    return List.unmodifiable(result);
  }

  ReceiptScanItem? _parseDetailedItem(String line) {
    final match = RegExp(
      r'^(.+?)\s+(\d+(?:[.,]\d+)?)\s*(UN|UND|UNID|KG|KGS|G|GR|L|LT|ML)?\s*[Xx]\s*(\d[\d.,]*[.,]\d{2})\s+(\d[\d.,]*[.,]\d{2})$',
      caseSensitive: false,
    ).firstMatch(line);
    final noXMatch = match == null
        ? RegExp(
            r'^(.+?)\s+(\d+(?:[.,]\d+)?)\s+(UN|UND|UNID|KG|KGS|G|GR|L|LT|ML)\s+(\d[\d.,]*[.,]\d{2})\s+(\d[\d.,]*[.,]\d{2})$',
            caseSensitive: false,
          ).firstMatch(line)
        : null;
    final selected = match ?? noXMatch;
    if (selected == null || !_plausibleDescription(selected.group(1)!)) {
      return null;
    }
    final quantity = _number(selected.group(2)!);
    final unit = _unit(selected.group(3));
    final unitPrice = _number(selected.group(4)!);
    final total = _number(selected.group(5)!);
    if (quantity == null ||
        quantity <= 0 ||
        unitPrice == null ||
        total == null) {
      return null;
    }
    final originalDescription = selected.group(1)!.trim();
    return ReceiptScanItem(
      description: _cleanDescription(originalDescription),
      originalDescription: originalDescription,
      printedCode: _printedCode(originalDescription),
      quantity: quantity,
      unit: unit,
      unitPrice: unitPrice,
      totalPrice: total,
    );
  }

  _QuantityPrice? _parseQuantityLine(String line) {
    final match = RegExp(
      r'^(?:QTD?E?\.?\s*[:.]?\s*)?([0-9Il]+(?:[.,]\d+)?)\s*(UN|UND|UNID|UH|KG|KGS|G|GR|L|LT|ML)?\s*(?:[Xx]|VL\.?\s*UNIT\.?\s*[:.]?)\s*(\d[\d.,]*[.,]\d{2})(?:\s+(?:VL\.?\s*TOTAL\s*[:.]?)?\s*(\d[\d.,]*[.,]\d{2}))?$',
      caseSensitive: false,
    ).firstMatch(line);
    if (match == null) return null;
    final quantity = _quantityNumber(match.group(1)!);
    final unitPrice = _number(match.group(3)!);
    final total = match.group(4) == null ? unitPrice : _number(match.group(4)!);
    if (quantity == null || quantity <= 0 || unitPrice == null) return null;
    return _QuantityPrice(
      quantity: quantity,
      unit: _unit(match.group(2)),
      unitPrice: unitPrice,
      totalPrice: total,
    );
  }

  ReceiptScanItem? _parseTotalOnly(String line) {
    final match = RegExp(
      r'^(.+?[A-Za-zÀ-ÿ].*?)\s+(\d[\d.,]*[.,]\d{2})$',
    ).firstMatch(line);
    if (match == null || !_plausibleDescription(match.group(1)!)) return null;
    return ReceiptScanItem(
      description: _cleanDescription(match.group(1)!.trim()),
      originalDescription: match.group(1)!.trim(),
      printedCode: _printedCode(match.group(1)!.trim()),
      totalPrice: _number(match.group(2)!),
    );
  }

  String _stripOrdinal(String line) {
    return line.replaceFirst(RegExp(r'^\d{1,3}\s+'), '').trim();
  }

  String? _printedCode(String line) {
    final parenthesized = RegExp(
      r'\(?C[ÓO]D(?:IGO)?\s*[:.]?\s*(\d{4,14})\)?',
      caseSensitive: false,
    ).firstMatch(line);
    if (parenthesized != null) return parenthesized.group(1);
    final leading = RegExp(r'^(\d{4,14})\s+').firstMatch(line);
    return leading?.group(1);
  }

  double? _discountLine(String line) {
    return _trailingMoney(line);
  }

  bool _isDiscountLabel(String line) => RegExp(
    r'^\s*(?:DESCONTO|DESCONTOS)\b',
    caseSensitive: false,
  ).hasMatch(line);

  bool _hasFollowingItem(List<String> lines, int discountIndex) {
    var candidateIndex = discountIndex + 1;
    if (candidateIndex < lines.length &&
        _moneyOnly(lines[candidateIndex]) != null) {
      candidateIndex++;
    }
    if (candidateIndex >= lines.length) return false;
    final candidate = _stripOrdinal(lines[candidateIndex]);
    if (_parseDetailedItem(candidate) != null) return true;
    if (_parseQuantityLine(candidate) != null ||
        !_plausibleDescription(candidate)) {
      return false;
    }
    return candidateIndex + 1 < lines.length &&
        _parseQuantityLine(lines[candidateIndex + 1]) != null;
  }

  double? _moneyOnly(String line) {
    if (!RegExp(r'^\s*-?\d[\d.,]*[.,]\d{2}\s*$').hasMatch(line)) {
      return null;
    }
    return _number(line.trim());
  }

  bool _irrelevant(String line) => RegExp(
    r'CNPJ|CPF|CHAVE|ACESSO|PROTOCOLO|EMISSAO|DATA\b|TOTAL|VALOR\s+A\s+PAGAR|DESCONTO|TRIBUTO|PAGAMENTO|PIX|DINHEIRO|CREDITO|DEBITO|CONSUMIDOR|ENDERECO|^\s*(?:RUA|R\.?|AVENIDA|AV\.?|ALAMEDA|TRAVESSA|RODOVIA)\b|DOCUMENTO|FISCAL|NFC|CUPOM|QTDE?\.?\s+TOTAL|VOCE\s+ECONOMIZOU|OPERADOR|CAIXA|PDV|^\s*(?:C[ÓO]DIGO|COD)\b|^\d{2}[/.-]\d{2}[/.-]\d{2,4}',
    caseSensitive: false,
  ).hasMatch(_normalized(line));

  bool _endsItems(String line) => RegExp(
    r'QTDE?\.?\s+TOTAL|SUB\s*TOTAL|VALOR\s+DOS\s+PRODUTOS|TOTAL\s+DESCONTOS|VALOR\s+A\s+PAGAR|VALOR\s+TOTAL|FORMA\s+DE\s+PAGAMENTO|VALOR\s+PAGO|TROCO',
    caseSensitive: false,
  ).hasMatch(_normalized(line));

  bool _plausibleDescription(String line) {
    final normalized = _normalized(line);
    if (_irrelevant(line) || RegExp(r'^\d{1,14}$').hasMatch(normalized)) {
      return false;
    }
    final letters = RegExp(r'[A-Z]{2}').hasMatch(normalized);
    final words = RegExp(r'[A-Z]{2}').allMatches(normalized).length;
    return letters &&
        words >= 1 &&
        !RegExp(r'^\d+[A-Z]+\d*$').hasMatch(normalized);
  }

  String _normalized(String value) => value
      .toUpperCase()
      .replaceAll('Á', 'A')
      .replaceAll('Ä', 'A')
      .replaceAll('À', 'A')
      .replaceAll('Ã', 'A')
      .replaceAll('Â', 'A')
      .replaceAll('É', 'E')
      .replaceAll('Ê', 'E')
      .replaceAll('Í', 'I')
      .replaceAll('Ó', 'O')
      .replaceAll('Ô', 'O')
      .replaceAll('Õ', 'O')
      .replaceAll('Ú', 'U')
      .replaceAll('Ç', 'C');

  String _compact(String value) =>
      _normalized(value).replaceAll(RegExp(r'[^A-Z0-9]'), '');

  String _cleanDescription(String value) => value
      .replaceAll(
        RegExp(r'\s*\(?C[ÓO]D(?:IGO)?\s*[:.]\s*\d+\)?', caseSensitive: false),
        '',
      )
      .replaceFirst(RegExp(r'^\d{4,14}\s+'), '')
      .trim();

  String? _unit(String? value) {
    if (value == null) return null;
    final normalized = value.toUpperCase();
    if (const ['UND', 'UNID', 'UH'].contains(normalized)) return 'UN';
    if (normalized == 'KGS') return 'KG';
    if (normalized == 'GR') return 'G';
    if (normalized == 'LT') return 'L';
    return normalized;
  }

  double? _number(String value) {
    final input = value.trim();
    if (!RegExp(r'^-?\d[\d.,]*$').hasMatch(input)) return null;
    final negative = input.startsWith('-');
    final unsigned = negative ? input.substring(1) : input;
    final comma = unsigned.lastIndexOf(',');
    final dot = unsigned.lastIndexOf('.');
    final separator = comma > dot ? comma : dot;
    if (separator < 0) return double.tryParse(input);
    final integer = unsigned
        .substring(0, separator)
        .replaceAll(RegExp(r'[.,]'), '');
    final fractional = unsigned.substring(separator + 1);
    if (fractional.length > 3 || fractional.isEmpty) return null;
    final parsed = double.tryParse('$integer.$fractional');
    return parsed == null ? null : (negative ? -parsed : parsed);
  }

  double? _quantityNumber(String value) {
    final normalized = value
        .toUpperCase()
        .replaceAll('I', '1')
        .replaceAll('L', '1');
    return _number(normalized);
  }
}

class _QuantityPrice {
  final double quantity;
  final String? unit;
  final double unitPrice;
  final double? totalPrice;

  const _QuantityPrice({
    required this.quantity,
    required this.unit,
    required this.unitPrice,
    required this.totalPrice,
  });
}

class _SummaryTotals {
  final double subtotal;
  final double discount;
  final double total;

  const _SummaryTotals({
    required this.subtotal,
    required this.discount,
    required this.total,
  });
}

class _ProductSection {
  final int start;
  final int end;

  const _ProductSection({required this.start, required this.end});
}

class _CodeDescription {
  final String code;
  final String description;

  const _CodeDescription({required this.code, required this.description});
}

class _ProductCandidate {
  final String description;
  final String originalDescription;
  final String printedCode;

  const _ProductCandidate({
    required this.description,
    required this.originalDescription,
    required this.printedCode,
  });

  ReceiptScanItem toItem(_QuantityPrice? values) => ReceiptScanItem(
    description: description,
    originalDescription: originalDescription,
    printedCode: printedCode,
    quantity: values?.quantity,
    unit: values?.unit,
    unitPrice: values?.unitPrice,
    totalPrice: values?.totalPrice,
  );
}
