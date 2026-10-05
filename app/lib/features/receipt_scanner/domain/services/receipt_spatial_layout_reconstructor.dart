import '../models/receipt_scan_item.dart';
import '../models/receipt_text_recognition.dart';

/// Reagrupa palavras que o OCR separou em blocos distintos, mas que pertencem
/// à mesma faixa física. Não associa conteúdo de faixas verticais diferentes.
class ReceiptSpatialLayoutReconstructor {
  const ReceiptSpatialLayoutReconstructor();

  ReceiptSpatialLayout reconstruct(List<ReceiptRecognizedLine> lines) {
    final elements = [
      for (final line in lines)
        if (line.elements.isEmpty)
          ReceiptRecognizedElement(text: line.text, bounds: line.bounds)
        else
          ...line.elements,
    ]..sort((a, b) => a.bounds.centerY.compareTo(b.bounds.centerY));

    final rows = <_MutableRow>[];
    for (final element in elements) {
      final row = rows.cast<_MutableRow?>().lastWhere(
        (candidate) =>
            candidate != null &&
            (candidate.centerY - element.bounds.centerY).abs() <=
                _verticalTolerance(candidate, element),
        orElse: () => null,
      );
      if (row == null) {
        rows.add(_MutableRow(element));
      } else {
        row.add(element);
      }
    }

    final physicalRows = rows.map((row) => row.freeze()).toList(growable: false)
      ..sort((a, b) => a.bounds.top.compareTo(b.bounds.top));
    final itemBuild = _items(physicalRows);
    return ReceiptSpatialLayout(
      rows: physicalRows,
      items: itemBuild.items,
      diagnostic: ReceiptSpatialDiagnostic(
        verticalTolerance:
            'min(14 px, max(4 px, 0,65 × menor entre a altura '
            'média da faixa e a altura do elemento)); 6 px quando a altura é 0.',
        rowDecisions: itemBuild.decisions,
      ),
    );
  }

  double _verticalTolerance(_MutableRow row, ReceiptRecognizedElement element) {
    final height = row.averageHeight < element.bounds.height
        ? row.averageHeight
        : element.bounds.height;
    return height <= 0 ? 6 : (height * .65).clamp(4, 14).toDouble();
  }

  _SpatialItemsBuild _items(List<ReceiptPhysicalRow> rows) {
    final result = <ReceiptScanItem>[];
    final decisions = <ReceiptSpatialRowDecision>[];
    var inTable = false;
    for (final row in rows) {
      final compact = _compact(row.text);
      if (compact.contains('CODIGO') && compact.contains('DESCR')) {
        inTable = true;
        decisions.add(
          ReceiptSpatialRowDecision(
            row: row,
            reason: 'Cabeçalho da tabela identificado.',
          ),
        );
        continue;
      }
      if (inTable &&
          (compact.contains('QTDETOTAL') ||
              compact.contains('FORMAPAGAMENTO'))) {
        decisions.add(
          ReceiptSpatialRowDecision(
            row: row,
            reason: 'Fim da tabela identificado.',
          ),
        );
        break;
      }
      if (!inTable) {
        decisions.add(
          ReceiptSpatialRowDecision(
            row: row,
            reason:
                'Fora da tabela: cabeçalho Código/Descrição ainda não identificado.',
          ),
        );
        continue;
      }
      final assessment = _itemFromRow(row);
      decisions.add(assessment.decision(row));
      if (assessment.item != null) result.add(assessment.item!);
    }
    return _SpatialItemsBuild(
      items: List.unmodifiable(result),
      decisions: List.unmodifiable(decisions),
    );
  }

  _SpatialItemAssessment _itemFromRow(ReceiptPhysicalRow row) {
    final cells = row.elements;
    final hasOrdinal =
        cells.isNotEmpty && RegExp(r'^\d{1,3}$').hasMatch(cells.first.text);
    if (cells.length < 3 || !hasOrdinal) {
      return _SpatialItemAssessment(
        reason: cells.length < 3
            ? 'Recusada: menos de três elementos na faixa física.'
            : 'Recusada: o primeiro elemento não é um número ordinal de item (001–999).',
      );
    }
    final codeIndex = cells.indexWhere(
      (cell) =>
          RegExp(r'^[0-9A-Za-z| ]{8,18}$').hasMatch(cell.text) &&
          RegExp(r'\d').allMatches(cell.text).length >= 6,
      1,
    );
    if (codeIndex < 0 || codeIndex + 1 >= cells.length) {
      return const _SpatialItemAssessment(
        reason:
            'Recusada: nenhum código impresso com ao menos seis dígitos foi encontrado após o ordinal.',
      );
    }

    final quantityIndex = cells.indexWhere(
      (cell) => RegExp(r'^\d+(?:[,.]\d+)?$').hasMatch(cell.text),
      codeIndex + 1,
    );
    final descriptionEnd = quantityIndex < 0 ? cells.length : quantityIndex;
    final description = cells
        .sublist(codeIndex + 1, descriptionEnd)
        .map((cell) => cell.text)
        .join(' ')
        .trim();
    final quantityCandidate = quantityIndex < 0
        ? null
        : cells[quantityIndex].text;
    final unitCandidate =
        quantityIndex >= 0 &&
            quantityIndex + 1 < cells.length &&
            _isUnit(cells[quantityIndex + 1].text)
        ? cells[quantityIndex + 1].text
        : null;
    if (!_plausibleDescription(description)) {
      return _SpatialItemAssessment(
        descriptionCandidate: description.isEmpty ? null : description,
        quantityCandidate: quantityCandidate,
        unitCandidate: unitCandidate,
        reason:
            'Recusada: não há uma descrição alfabética plausível entre código e quantidade.',
      );
    }

    double? quantity;
    String? unit;
    double? unitPrice;
    double? totalPrice;
    final priceCandidates = <String>[];
    if (quantityIndex >= 0) {
      quantity = _number(cells[quantityIndex].text);
      var cursor = quantityIndex + 1;
      if (cursor < cells.length && _isUnit(cells[cursor].text)) {
        unit = _unit(cells[cursor].text);
        cursor++;
      }
      if (cursor < cells.length && cells[cursor].text.toUpperCase() == 'X') {
        cursor++;
      }
      final prices = <double>[];
      for (; cursor < cells.length; cursor++) {
        final price = _money(cells[cursor].text);
        if (price != null) {
          prices.add(price);
          priceCandidates.add(cells[cursor].text);
        }
      }
      if (prices.isNotEmpty) unitPrice = prices.first;
      if (prices.length >= 2) totalPrice = prices[1];
    }
    return _SpatialItemAssessment(
      item: ReceiptScanItem(
        description: description,
        originalDescription: row.text,
        printedCode: cells[codeIndex].text.replaceAll(' ', ''),
        quantity: quantity,
        unit: unit,
        unitPrice: unitPrice,
        totalPrice: totalPrice,
      ),
      descriptionCandidate: description,
      quantityCandidate: quantityCandidate,
      unitCandidate: unitCandidate,
      priceCandidates: priceCandidates,
      reason: quantityIndex < 0
          ? 'Item parcial: não há quantidade na mesma faixa física; nenhum preço foi associado.'
          : priceCandidates.length < 2
          ? 'Item parcial: quantidade na mesma faixa, mas há menos de dois preços nela.'
          : 'Associada: ordinal, código, descrição, quantidade e dois preços estão na mesma faixa física.',
    );
  }

  bool _plausibleDescription(String text) =>
      RegExp(r'[A-Za-zÀ-ÿ]{2}').hasMatch(text);

  String _compact(String value) => value
      .toUpperCase()
      .replaceAll('Á', 'A')
      .replaceAll('Ã', 'A')
      .replaceAll('Â', 'A')
      .replaceAll('Ç', 'C')
      .replaceAll('É', 'E')
      .replaceAll('Ê', 'E')
      .replaceAll('Í', 'I')
      .replaceAll('Ó', 'O')
      .replaceAll('Ô', 'O')
      .replaceAll('Õ', 'O')
      .replaceAll('Ú', 'U')
      .replaceAll(RegExp(r'[^A-Z0-9]'), '');

  bool _isUnit(String value) => const [
    'UN',
    'UND',
    'UNID',
    'UH',
    'KG',
    'KGS',
    'G',
    'GR',
    'L',
    'LT',
    'ML',
  ].contains(value.toUpperCase());

  String _unit(String value) {
    final normalized = value.toUpperCase();
    if (const ['UND', 'UNID', 'UH'].contains(normalized)) return 'UN';
    if (normalized == 'KGS') return 'KG';
    if (normalized == 'GR') return 'G';
    if (normalized == 'LT') return 'L';
    return normalized;
  }

  double? _money(String value) =>
      RegExp(r'^\d[\d.,]*[.,]\d{2}$').hasMatch(value) ? _number(value) : null;

  double? _number(String value) {
    final normalized = value.replaceAll('.', '').replaceAll(',', '.');
    return double.tryParse(normalized);
  }
}

class ReceiptSpatialLayout {
  final List<ReceiptPhysicalRow> rows;
  final List<ReceiptScanItem> items;
  final ReceiptSpatialDiagnostic diagnostic;

  const ReceiptSpatialLayout({
    this.rows = const [],
    this.items = const [],
    this.diagnostic = const ReceiptSpatialDiagnostic(),
  });
}

/// Evidência temporária de QA; não participa do resultado financeiro.
class ReceiptSpatialDiagnostic {
  final String verticalTolerance;
  final List<ReceiptSpatialRowDecision> rowDecisions;

  const ReceiptSpatialDiagnostic({
    this.verticalTolerance =
        'min(14 px, max(4 px, 0,65 × menor entre as alturas)); 6 px se altura 0.',
    this.rowDecisions = const [],
  });
}

class ReceiptSpatialRowDecision {
  final ReceiptPhysicalRow row;
  final String reason;
  final String? descriptionCandidate;
  final String? quantityCandidate;
  final String? unitCandidate;
  final List<String> priceCandidates;

  const ReceiptSpatialRowDecision({
    required this.row,
    required this.reason,
    this.descriptionCandidate,
    this.quantityCandidate,
    this.unitCandidate,
    this.priceCandidates = const [],
  });
}

class ReceiptPhysicalRow {
  final List<ReceiptRecognizedElement> elements;
  final ReceiptTextBounds bounds;

  const ReceiptPhysicalRow({required this.elements, required this.bounds});

  String get text => elements.map((element) => element.text).join(' ');
}

class _SpatialItemsBuild {
  final List<ReceiptScanItem> items;
  final List<ReceiptSpatialRowDecision> decisions;

  const _SpatialItemsBuild({required this.items, required this.decisions});
}

class _SpatialItemAssessment {
  final ReceiptScanItem? item;
  final String reason;
  final String? descriptionCandidate;
  final String? quantityCandidate;
  final String? unitCandidate;
  final List<String> priceCandidates;

  const _SpatialItemAssessment({
    this.item,
    required this.reason,
    this.descriptionCandidate,
    this.quantityCandidate,
    this.unitCandidate,
    this.priceCandidates = const [],
  });

  ReceiptSpatialRowDecision decision(ReceiptPhysicalRow row) =>
      ReceiptSpatialRowDecision(
        row: row,
        reason: reason,
        descriptionCandidate: descriptionCandidate,
        quantityCandidate: quantityCandidate,
        unitCandidate: unitCandidate,
        priceCandidates: priceCandidates,
      );
}

class _MutableRow {
  final List<ReceiptRecognizedElement> elements;

  _MutableRow(ReceiptRecognizedElement element) : elements = [element];

  double get centerY =>
      elements
          .map((element) => element.bounds.centerY)
          .reduce((a, b) => a + b) /
      elements.length;
  double get averageHeight =>
      elements.map((element) => element.bounds.height).reduce((a, b) => a + b) /
      elements.length;

  void add(ReceiptRecognizedElement element) => elements.add(element);

  ReceiptPhysicalRow freeze() {
    elements.sort((a, b) => a.bounds.left.compareTo(b.bounds.left));
    return ReceiptPhysicalRow(
      elements: List.unmodifiable(elements),
      bounds: ReceiptTextBounds(
        left: elements.map((element) => element.bounds.left).reduce(_min),
        top: elements.map((element) => element.bounds.top).reduce(_min),
        right: elements.map((element) => element.bounds.right).reduce(_max),
        bottom: elements.map((element) => element.bounds.bottom).reduce(_max),
      ),
    );
  }
}

double _min(double a, double b) => a < b ? a : b;
double _max(double a, double b) => a > b ? a : b;
