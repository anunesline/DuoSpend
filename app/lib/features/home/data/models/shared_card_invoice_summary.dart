/// Only the three invoice fields approved for a non-owner card member.
class SharedCardInvoiceSummary {
  const SharedCardInvoiceSummary({
    required this.total,
    required this.dueDate,
    required this.status,
  });

  final double total;
  final DateTime dueDate;
  final String status;

  factory SharedCardInvoiceSummary.fromMap(Map<String, dynamic> data) {
    final total = data['total'];
    final dueDate = DateTime.tryParse(data['dueDate']?.toString() ?? '');
    final status = data['status'];
    if (total is! num || !total.isFinite || dueDate == null ||
        status is! String || status.trim().isEmpty) {
      throw const FormatException('Resumo de fatura inválido.');
    }
    return SharedCardInvoiceSummary(
      total: total.toDouble(), dueDate: dueDate, status: status,
    );
  }
}
