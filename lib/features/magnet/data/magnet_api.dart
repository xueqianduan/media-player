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

  Uri _uri(String path) => connection.origin.resolve(path);

  Future<dynamic> _request(
    String method,
    String path, [
    MagnetJson? body,
    Duration timeout = const Duration(seconds: 15),
  ]) async {
    try {
      final HttpClientRequest request = await _client
          .openUrl(method, _uri(path))
          .timeout(timeout);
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
        timeout,
      );
      final String text = await utf8.decoder
          .bind(response)
          .join()
          .timeout(timeout);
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

  /// 任务详情：含单文件清单与实时上传字段。
  Future<MagnetJson> job(String jobId) async =>
      await _request('GET', '/magnet/jobs/$jobId') as MagnetJson;

  /// 播放器串流地址（复用完整 PlayerPage / 轻量播放页）。
  Uri streamUrl(String jobId, int index) =>
      _uri('/magnet/jobs/$jobId/files/$index/stream');

  /// 请求服务端开启顺序下载 / 首尾分片优先，供边下边播使用。
  Future<MagnetJson> prepareStream(String jobId, int index) async =>
      await _request(
            'POST',
            '/magnet/jobs/$jobId/files/$index/prepare-stream',
            <String, String>{},
          )
          as MagnetJson;

  /// 轮询边下边播可播区间（0~1）。
  ///
  /// 优先读服务端的分片闸门结果；旧服务端回退到单文件进度。
  Future<double?> streamProgress(String jobId, int index) async {
    final MagnetJson job = await this.job(jobId);
    final dynamic streaming = job['streaming'];
    if (streaming is Map &&
        streaming['index'] == index &&
        streaming['ready_ratio'] is num) {
      return (streaming['ready_ratio'] as num).toDouble().clamp(0.0, 1.0);
    }
    final dynamic files = job['files'];
    if (files is List) {
      for (final dynamic entry in files) {
        if (entry is Map && entry['index'] == index) {
          final num? progress = entry['progress'] as num?;
          if (progress != null) return progress.toDouble().clamp(0.0, 1.0);
        }
      }
    }
    return job['state'] == 'completed' ? 1.0 : null;
  }

  /// 直连 VPS 的鉴权头，交给远端播放器使用。
  Map<String, String> authHeaders() => <String, String>{
    HttpHeaders.authorizationHeader: 'Bearer ${connection.token}',
  };

  /// Google Drive 空间与连接状态。
  Future<MagnetJson> driveAbout({bool refresh = false}) async =>
      await _request(
            'GET',
            '/magnet/drive/about${refresh ? '?refresh=1' : ''}',
            null,
            const Duration(seconds: 45),
          )
          as MagnetJson;

  /// 云库片单：view = recent / folders / all。
  Future<MagnetJson> driveItems({
    String view = 'recent',
    String path = '',
    bool refresh = false,
  }) async {
    final Map<String, String> query = <String, String>{
      'view': view,
      if (path.isNotEmpty) 'path': path,
      if (refresh) 'refresh': '1',
    };
    final String suffix = Uri(queryParameters: query).query;
    return await _request(
          'GET',
          '/magnet/drive/items?$suffix',
          null,
          const Duration(seconds: 45),
        )
        as MagnetJson;
  }

  /// 云库视频串流地址。
  Uri driveStreamUrl(String relativePath) => _uri(
    '/magnet/drive/stream'
    '?path=${Uri.encodeQueryComponent(relativePath)}',
  );

  void close() => _client.close(force: true);
}
