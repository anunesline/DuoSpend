import 'package:app/features/receipt_scanner/data/providers/parana_fiscal_qr_lookup_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final provider = ParanaFiscalQrLookupProvider();
  final prQr = Uri.parse(
    'http://www.fazenda.pr.gov.br/nfce/qrcode?'
    'p=41123456789012345678901234567890123456789012%7C3%7C1',
  );

  test('reconhece QR oficial de NFC-e do Paraná', () {
    expect(provider.supports(prQr), isTrue);
  });

  test('QR de outra UF não é assumido pelo provider do Paraná', () {
    final otherStateQr = Uri.parse(
      'https://www.nfce.fazenda.sp.gov.br/qrcode?'
      'p=35123456789012345678901234567890123456789012%7C3%7C1',
    );

    expect(provider.supports(otherStateQr), isFalse);
  });

  test('provider PR habilita consulta estruturada', () {
    expect(provider.canResolveStructuredReceipt, isTrue);
  });

  test('aceita QR PR v2 com token e hash hexadecimal de 40 caracteres', () {
    final uri = Uri.parse(
      'https://www.fazenda.pr.gov.br/nfce/qrcode?'
      'p=41261040789271000192651230002640871004981130%7C2%7C1%7C1%7C'
      '8F5279EC8DE7CCF42CD9DBE4C7816B425B89602E',
    );
    expect(provider.supports(uri), isTrue);
  });

  test('rejeita QR v2 com hash de 41 caracteres antes da rede', () {
    final diagnostic = provider.diagnoseRaw(
      'https://www.fazenda.pr.gov.br/nfce/qrcode?'
      'p=41261040789271000192651230002640871004981130|2|1|1|'
      'BF5279EC8DE7CCF42CD9DBEE4C7816B425B89602E',
    );
    expect(diagnostic.providerAccepts, isFalse);
    expect(diagnostic.rejectionReason, contains('Aponte novamente'));
  });
}
