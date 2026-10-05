import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/models/receipt_recognition_diagnostic.dart';
import '../../domain/models/receipt_scan_item.dart';
import '../../domain/models/receipt_text_recognition.dart';
import '../../domain/services/receipt_spatial_layout_reconstructor.dart';

/// TEMPORÁRIO QA: remover após a captura do cupom real no Galaxy S20.
/// Esta tela apenas exibe/copía diagnóstico; não altera o rascunho.
class ReceiptOcrDiagnosticPage extends StatelessWidget {
  final ReceiptRecognitionDiagnostic diagnostic;

  const ReceiptOcrDiagnosticPage({super.key, required this.diagnostic});

  String _value(Object? value) => value?.toString() ?? '[não reconhecido]';

  String _formatMoney(double? value) => value == null
      ? '[não reconhecido]'
      : value.toStringAsFixed(2).replaceAll('.', ',');

  String _formatItem(int index, ReceiptScanItem item) {
    return [
      'Item ${index + 1}',
      'descrição: ${_value(item.description.isEmpty ? null : item.description)}',
      'código impresso: ${_value(item.printedCode)}',
      'quantidade: ${_value(item.quantity)}',
      'unidade: ${_value(item.unit)}',
      'preço unitário: R\$ ${_formatMoney(item.unitPrice)}',
      'total: R\$ ${_formatMoney(item.totalPrice)}',
      'desconto do item: R\$ ${_formatMoney(item.discount)}',
    ].join('\n');
  }

  String _formatSpatialItem(ReceiptScanItem item) {
    final quantity = item.quantity == null
        ? '[quantidade?]'
        : '${item.quantity!.toStringAsFixed(item.quantity! % 1 == 0 ? 0 : 3)} ${item.unit ?? '[unidade?]'}';
    return '${item.printedCode ?? '???'} | ${item.description} | '
        '$quantity | ${_formatMoney(item.unitPrice)} | '
        '${_formatMoney(item.totalPrice)}';
  }

  Future<void> _copyRawText(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: diagnostic.rawText));
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Texto bruto copiado.')));
  }

  String _number(double value) => value.toStringAsFixed(1);

  String _formatBounds(ReceiptTextBounds bounds) =>
      'left=${_number(bounds.left)}; top=${_number(bounds.top)}; '
      'right=${_number(bounds.right)}; bottom=${_number(bounds.bottom)}; '
      'centerX=${_number(bounds.centerX)}; centerY=${_number(bounds.centerY)}; '
      'altura=${_number(bounds.height)}';

  String _formatLine(int index, ReceiptRecognizedLine line) {
    final source = line.blockIndex == null || line.lineIndex == null
        ? 'TextBlock/TextLine: indisponível'
        : 'TextBlock ${line.blockIndex} / TextLine ${line.lineIndex}';
    final elements = line.elements.isEmpty
        ? '  [sem elementos internos]'
        : line.elements
              .map(
                (element) =>
                    '  elemento: "${element.text}" | '
                    '${_formatBounds(element.bounds)}',
              )
              .join('\n');
    return 'Linha OCR $index | $source\n'
        'texto: "${line.text}"\n'
        '${_formatBounds(line.bounds)}\n'
        '$elements';
  }

  String _formatDecision(ReceiptSpatialRowDecision decision) {
    final candidates = [
      if (decision.descriptionCandidate != null)
        'descrição candidata: "${decision.descriptionCandidate}"',
      if (decision.quantityCandidate != null)
        'quantidade candidata: "${decision.quantityCandidate}"',
      if (decision.unitCandidate != null)
        'unidade candidata: "${decision.unitCandidate}"',
      if (decision.priceCandidates.isNotEmpty)
        'preços candidatos: ${decision.priceCandidates.join(', ')}',
    ];
    return 'faixa: "${decision.row.text}"\n'
        '${_formatBounds(decision.row.bounds)}\n'
        '${candidates.isEmpty ? 'candidatos: [nenhum]' : candidates.join('\n')}\n'
        'decisão: ${decision.reason}';
  }

  String _spatialDiagnosticText() {
    final layout = diagnostic.spatialLayout;
    return [
      'Tolerância de agrupamento vertical:',
      layout.diagnostic.verticalTolerance,
      '',
      'Linhas OCR com geometria (${diagnostic.recognizedLines.length}):',
      for (var index = 0; index < diagnostic.recognizedLines.length; index++)
        _formatLine(index, diagnostic.recognizedLines[index]),
      '',
      'Faixas físicas e decisões (${layout.diagnostic.rowDecisions.length}):',
      for (final decision in layout.diagnostic.rowDecisions)
        _formatDecision(decision),
    ].join('\n\n');
  }

  Future<void> _copySpatialDiagnostic(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: _spatialDiagnosticText()));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Diagnóstico espacial copiado.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final result = diagnostic.parsedResult;
    return Scaffold(
      appBar: AppBar(title: const Text('Diagnóstico OCR — QA')),
      body: SelectionArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Text(
              'Captura temporária. O texto abaixo é o retorno bruto do ML Kit, '
              'antes do ReceiptTextParser.',
            ),
            const SizedBox(height: 16),
            const Text(
              'Texto bruto completo (ML Kit)',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            SelectableText(
              diagnostic.rawText.isEmpty ? '[vazio]' : diagnostic.rawText,
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () => _copyRawText(context),
              icon: const Icon(Icons.copy_outlined),
              label: const Text('Copiar texto bruto'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () => _copySpatialDiagnostic(context),
              icon: const Icon(Icons.copy_outlined),
              label: const Text('Copiar diagnóstico espacial'),
            ),
            const SizedBox(height: 8),
            ExpansionTile(
              title: const Text('Diagnóstico espacial bruto'),
              subtitle: const Text(
                'Linhas, elementos, bounding boxes, candidatos e recusas.',
              ),
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: SelectableText(_spatialDiagnosticText()),
                ),
              ],
            ),
            const SizedBox(height: 20),
            const Text(
              'Linhas reconhecidas pelo ML Kit',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            SelectableText(
              diagnostic.recognizedLines.isEmpty
                  ? '[nenhuma linha com geometria disponível]'
                  : '${diagnostic.recognizedLines.length} linhas com '
                        'bounding boxes capturadas.',
            ),
            const SizedBox(height: 20),
            const Text(
              'Reconstrução espacial dos itens',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            const Text(
              'Cada candidato usa apenas elementos da mesma faixa física. '
              'Campos ausentes permanecem para revisão.',
            ),
            const SizedBox(height: 8),
            if (diagnostic.spatialLayout.items.isEmpty)
              const SelectableText(
                '[nenhum item espacialmente associável nesta imagem]',
              )
            else
              ...diagnostic.spatialLayout.items.map(
                (item) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: SelectableText(_formatSpatialItem(item)),
                ),
              ),
            const SizedBox(height: 20),
            const Text(
              'Resultado do ReceiptTextParser',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            SelectableText('merchant: ${_value(result.merchant)}'),
            SelectableText('CNPJ: ${_value(result.merchantTaxId)}'),
            SelectableText('endereço: ${_value(result.merchantAddress)}'),
            SelectableText('total: R\$ ${_formatMoney(result.totalAmount)}'),
            SelectableText(
              'forma de pagamento: ${_value(result.paymentMethodSuggestion)}',
            ),
            SelectableText('quantidade de itens: ${result.items.length}'),
            const SizedBox(height: 12),
            if (result.items.isEmpty)
              const SelectableText('itens finais: [nenhum item reconhecido]')
            else
              ...List.generate(
                result.items.length,
                (index) => Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: SelectableText(
                    _formatItem(index, result.items[index]),
                  ),
                ),
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Continuar para revisão'),
            ),
          ],
        ),
      ),
    );
  }
}
