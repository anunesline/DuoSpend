import 'package:http/http.dart' as http;

/// Acesso efêmero à DANFE pública. Não persiste HTML, cookies ou CPF.
class ParanaNfcePublicDanfeProvider {
  final http.Client _client;

  ParanaNfcePublicDanfeProvider({http.Client? client})
    : _client = client ?? http.Client();

  Future<String?> fetch(Uri uri) async {
    if (uri.scheme != 'https') {
      return null;
    }
    try {
      final response = await _client
          .get(uri)
          .timeout(const Duration(seconds: 15));
      final contentType = response.headers['content-type']?.toLowerCase() ?? '';
      if (response.statusCode != 200 || !contentType.startsWith('text/html')) {
        return null;
      }
      if (response.body.contains('Url do QRCode mal formatado')) {
        return null;
      }
      return response.body;
    } catch (_) {
      return null;
    }
  }
}
