import '../../domain/models/receipt_scan_result.dart';
import '../../domain/repositories/fiscal_qr_lookup_provider.dart';
import '../parsers/parana_nfce_danfe_parser.dart';
import 'parana_nfce_public_danfe_provider.dart';

class ParanaFiscalQrDiagnostic {
  final String rawValue;
  final Uri? uri;
  final String? accessKey;
  final String? version;
  final String? environment;
  final List<String> parameters;
  final String? rejectionReason;

  const ParanaFiscalQrDiagnostic({
    required this.rawValue,
    required this.uri,
    required this.accessKey,
    required this.version,
    required this.environment,
    required this.parameters,
    required this.rejectionReason,
  });

  bool get providerAccepts => rejectionReason == null;
}

/// Reconhece a URL oficial de QR Code de NFC-e do Paraná.
///
/// A SEFA/PR oferece uma página pública de consulta ao consumidor, mas não uma
/// resposta estruturada e estável para consumo por aplicativo. Por isso este
/// adapter deliberadamente não faz scraping do HTML: devolve `null` para que o
/// caso de uso mantenha OCR e revisão manual como fallback seguro.
///
/// Quando a SEFA/PR disponibilizar uma API autorizada, a chamada e a
/// normalização para [ReceiptScanResult] devem ser implementadas aqui, sem
/// contaminar o domínio financeiro.
class ParanaFiscalQrLookupProvider implements FiscalQrLookupProvider {
  static const _hosts = {'fazenda.pr.gov.br', 'www.fazenda.pr.gov.br'};
  final ParanaNfcePublicDanfeProvider _danfeProvider;
  final ParanaNfceDanfeParser _danfeParser;

  ParanaFiscalQrLookupProvider({
    ParanaNfcePublicDanfeProvider? danfeProvider,
    ParanaNfceDanfeParser danfeParser = const ParanaNfceDanfeParser(),
  }) : _danfeProvider = danfeProvider ?? ParanaNfcePublicDanfeProvider(),
       _danfeParser = danfeParser;

  @override
  bool get canResolveStructuredReceipt => true;

  @override
  bool supports(Uri uri) {
    return _diagnoseUri(uri).providerAccepts;
  }

  ParanaFiscalQrDiagnostic diagnoseRaw(String rawValue) {
    final trimmed = rawValue.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null) {
      return ParanaFiscalQrDiagnostic(
        rawValue: rawValue,
        uri: null,
        accessKey: null,
        version: null,
        environment: null,
        parameters: const [],
        rejectionReason: 'O rawValue não é uma URL válida.',
      );
    }
    return _diagnoseUri(uri, rawValue: rawValue);
  }

  ParanaFiscalQrDiagnostic _diagnoseUri(Uri uri, {String? rawValue}) {
    final rawParameters = uri.queryParameters['p'];
    final parts = rawParameters?.split('|') ?? const <String>[];
    final accessKey = parts.isEmpty ? null : parts.first;
    final version = parts.length > 1 ? parts[1] : null;
    final environment = parts.length > 2 ? parts[2] : null;
    String? rejectionReason;

    if (!uri.hasAuthority || (uri.scheme != 'http' && uri.scheme != 'https')) {
      rejectionReason =
          'A URL não possui esquema HTTP/HTTPS e autoridade válidos.';
    } else if (!_hosts.contains(uri.host.toLowerCase())) {
      rejectionReason =
          'O host "${uri.host}" não é um host oficial aceito pelo provider PR.';
    } else if (!uri.path.toLowerCase().contains('/nfce/qrcode')) {
      rejectionReason = 'O caminho "${uri.path}" não contém /nfce/qrcode.';
    } else if (rawParameters == null) {
      rejectionReason = 'O parâmetro p não foi encontrado na URL.';
    } else if (parts.length < 3) {
      rejectionReason =
          'O payload p possui ${parts.length} parâmetros; são necessários pelo menos 3.';
    } else if (!RegExp(r'^\d{44}$').hasMatch(accessKey ?? '')) {
      rejectionReason =
          'A chave de acesso possui formato inválido: "${accessKey ?? ''}".';
    } else if (environment != '1' && environment != '2') {
      rejectionReason =
          'O ambiente "${environment ?? ''}" é inválido; esperado 1 (produção) ou 2 (homologação).';
    } else if (version == '2') {
      if (parts.length != 5 ||
          !RegExp(r'^\d+$').hasMatch(parts[3]) ||
          !RegExp(r'^[A-Fa-f0-9]{40}$').hasMatch(parts[4])) {
        rejectionReason =
            'Não foi possível ler o QR corretamente. Aponte novamente para o código.';
      }
    } else if (version != '3' || parts.length != 3) {
      rejectionReason = 'A versão ou estrutura do QR NFC-e não é suportada.';
    }

    return ParanaFiscalQrDiagnostic(
      rawValue: rawValue ?? uri.toString(),
      uri: uri,
      accessKey: accessKey,
      version: version,
      environment: environment,
      parameters: List.unmodifiable(parts),
      rejectionReason: rejectionReason,
    );
  }

  @override
  Future<ReceiptScanResult?> lookup(Uri uri) async {
    final diagnostic = _diagnoseUri(uri);
    if (!diagnostic.providerAccepts || diagnostic.accessKey == null) {
      return null;
    }
    final officialUri = uri.scheme == 'https'
        ? uri
        : uri.replace(scheme: 'https');
    final html = await _danfeProvider.fetch(officialUri);
    if (html == null) {
      return null;
    }
    return _danfeParser.parseDanfe(
      html: html,
      expectedAccessKey: diagnostic.accessKey!,
    );
  }
}
