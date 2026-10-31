class ReceiptScanItem {
  final String description;
  final String? originalDescription;
  final double? quantity;
  final String? unit;
  final String? brand;
  final String? productId;

  /// Código de barras informado manualmente na revisão; nunca vem de cProd.
  final String? barcodeCandidate;

  /// Código impresso no cupom, sem assumir que seja GTIN/EAN.
  final String? printedCode;
  final double? unitPrice;
  final double? totalPrice;
  final double? discount;

  const ReceiptScanItem({
    required this.description,
    this.originalDescription,
    this.quantity,
    this.unit,
    this.brand,
    this.productId,
    this.barcodeCandidate,
    this.printedCode,
    this.unitPrice,
    this.totalPrice,
    this.discount,
  });

  ReceiptScanItem copyWith({
    String? description,
    String? originalDescription,
    double? quantity,
    String? unit,
    String? brand,
    String? productId,
    String? barcodeCandidate,
    String? printedCode,
    double? unitPrice,
    double? totalPrice,
    double? discount,
    bool clearQuantity = false,
    bool clearUnitPrice = false,
    bool clearTotalPrice = false,
    bool clearProductId = false,
    bool clearBarcodeCandidate = false,
    bool clearPrintedCode = false,
    bool clearDiscount = false,
  }) {
    return ReceiptScanItem(
      description: description ?? this.description,
      originalDescription: originalDescription ?? this.originalDescription,
      quantity: clearQuantity ? null : quantity ?? this.quantity,
      unit: unit ?? this.unit,
      brand: brand ?? this.brand,
      productId: clearProductId ? null : productId ?? this.productId,
      barcodeCandidate: clearBarcodeCandidate
          ? null
          : barcodeCandidate ?? this.barcodeCandidate,
      printedCode: clearPrintedCode ? null : printedCode ?? this.printedCode,
      unitPrice: clearUnitPrice ? null : unitPrice ?? this.unitPrice,
      totalPrice: clearTotalPrice ? null : totalPrice ?? this.totalPrice,
      discount: clearDiscount ? null : discount ?? this.discount,
    );
  }
}
