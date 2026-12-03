import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

typedef MagnetJson = Map<String, dynamic>;

const String defaultMagnetServer = 'https://66.245.221.244';

const FlutterSecureStorage _magnetStorage = FlutterSecureStorage();

Future<bool> markMagnetClipboard(String link) async {
  final Uri? uri = Uri.tryParse(link);
  late final List<String>? topics;
  try {
    topics = uri?.queryParametersAll['xt'];
  } on FormatException {
    return true;
  }
  if (topics == null || topics.isEmpty) return true;
  const String key = 'lumiplayer.magnet.clipboard_identity';
  final String identity = topics.first.toLowerCase();
  if (await _magnetStorage.read(key: key) == identity) return false;
  await _magnetStorage.write(key: key, value: identity);
  return true;
}

String? magnetIn(String? text) => text == null
    ? null
    : RegExp(
        r'magnet:\?[^\s<>"\u3000]+',
        caseSensitive: false,
      ).firstMatch(text)?.group(0);

class MagnetApiException implements Exception {
  const MagnetApiException(this.message);
  final String message;
  @override
  String toString() => message;
}

class MagnetConnection {
  MagnetConnection(String address, String token)
    : origin = Uri.parse(address.trim()),
      token = token.trim() {
    if (origin.scheme != 'https' ||
        origin.host.isEmpty ||
        origin.userInfo.isNotEmpty ||
        origin.hasQuery ||
        origin.hasFragment ||
        (origin.path.isNotEmpty && origin.path != '/')) {
      throw const MagnetApiException(
        '请输入 HTTPS 服务器地址，例如 https://66.245.221.244',
      );
    }
    if (this.token.isEmpty || RegExp(r'\s').hasMatch(this.token)) {
      throw const MagnetApiException('请输入完整的 VPS 访问令牌');
    }
  }

  final Uri origin;
  final String token;
  static const FlutterSecureStorage _storage = FlutterSecureStorage();
  static const String _key = 'lumiplayer.magnet.connection';

  static Future<MagnetConnection?> read() async {
    final String? saved = await _storage.read(key: _key);
    if (saved == null) return null;
    final MagnetJson json = jsonDecode(saved) as MagnetJson;
    return MagnetConnection(json['address'] as String, json['token'] as String);
  }

  Future<void> save() => _storage.write(
    key: _key,
    value: jsonEncode(<String, String>{
      'address': origin.toString(),
      'token': token,
    }),
  );
}

class MagnetApi {
  MagnetApi(this.connection);
  final MagnetConnection connection;
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10);

  Uri _uri(String path) => connection.origin.replace(path: path);

  Future<dynamic> _request(
    String method,
    String path, [
    MagnetJson? body,
  ]) async {
    try {
      final HttpClientRequest request = await _client
          .openUrl(method, _uri(path))
          .timeout(const Duration(seconds: 15));
      request.followRedirects = false;
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${connection.token}',
      );
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final HttpClientResponse response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      final String text = await utf8.decoder
          .bind(response)
          .join()
          .timeout(const Duration(seconds: 15));
      if (response.statusCode == HttpStatus.unauthorized) {
        throw const MagnetApiException('访问令牌无效，请检查磁力服务器设置');
      }
      final dynamic value = jsonDecode(text);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw MagnetApiException(
          value is Map && value['error'] is String
              ? value['error'] as String
              : '服务器返回 ${response.statusCode}',
        );
      }
      return value;
    } on FormatException {
      throw const MagnetApiException('服务器响应格式异常，请检查连接地址');
    } on SocketException {
      throw const MagnetApiException('无法连接 VPS，请检查网络和服务器地址');
    } on HandshakeException {
      throw const MagnetApiException('服务器 HTTPS 证书无法验证');
    }
  }

  Future<List<MagnetJson>> jobs() async =>
      (await _request('GET', '/magnet/jobs') as List<dynamic>)
          .cast<MagnetJson>();

  Future<MagnetJson> startPreview(String magnet) async =>
      await _request('POST', '/magnet/previews', <String, String>{
            'magnet': magnet,
          })
          as MagnetJson;

  Future<MagnetJson> preview(String id) async =>
      await _request('GET', '/magnet/previews/$id') as MagnetJson;

  Future<MagnetJson> submit(
    String previewId,
    Set<int> indexes,
    String destination,
  ) async =>
      await _request('POST', '/magnet/jobs', <String, dynamic>{
            'preview_id': previewId,
            'file_indexes': indexes.toList(),
            'destination': destination,
          })
          as MagnetJson;

  Uri fileUrl(String jobId, int index) =>
      _uri('/magnet/jobs/$jobId/files/$index');

  void close() => _client.close(force: true);
}
