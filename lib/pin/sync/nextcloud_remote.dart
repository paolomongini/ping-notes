import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:ping_notes/pin/sync/remote_store.dart';

/// The server refused a request.
class RemoteRefusedException implements Exception {
  new(this.status, this.path);
  final int status;
  final String path;

  /// The password of the app was revoked, or the account is gone.
  bool get isLoggedOut => status == 401;
  bool get isFull => status == 507;

  @override
  String toString() => 'RemoteRefusedException: $status for $path';
}

/// Notebooks in a folder of a Nextcloud account, through WebDAV.
class NextcloudRemote implements RemoteStore {
  new({
    required Uri server,
    required String user,
    required String password,
    required this._client,
    this.root = 'Ping Notes',
  }) : _base = server.replace(
         pathSegments: [
           ...server.pathSegments.where((segment) => segment.isNotEmpty),
           'remote.php',
           'webdav',
         ],
       ),
       _login = 'Basic ${base64Encode(utf8.encode('$user:$password'))}';

  final Uri _base;
  final String _login;
  final http.Client _client;

  /// The folder of the app on the server.
  final String root;

  /// Without any news from the server for this long, it is not there.
  static const _timeout = Duration(seconds: 60);

  /// Nothing says how much of a file has left: time for a slow network.
  static const _slowestBytesPerSecond = 20000;

  Uri _uri(String path) => _base.replace(
    pathSegments: [
      ..._base.pathSegments,
      root,
      ...path.split('/').where((segment) => segment.isNotEmpty),
    ],
  );

  Future<http.Response> _send(
    String method,
    String path, {
    List<int>? body,
    Map<String, String> headers = const {},
  }) async {
    final request = http.Request(method, _uri(path))
      ..headers.addAll({
        'Authorization': _login,
        'OCS-APIRequest': 'true',
        ...headers,
      });
    if (body != null) request.bodyBytes = Uint8List.fromList(body);
    final answer = await _client
        .send(request)
        .timeout(
          _timeout +
              Duration(
                seconds: request.contentLength ~/ _slowestBytesPerSecond,
              ),
        );
    return http.Response.fromStream(
      http.StreamedResponse(
        http.ByteStream(answer.stream.timeout(_timeout)),
        answer.statusCode,
        contentLength: answer.contentLength,
        headers: answer.headers,
      ),
    );
  }

  Never _refused(http.Response response, String path) =>
      throw RemoteRefusedException(response.statusCode, path);

  /// Some servers between add `-gzip` or a `W/` to it.
  static String? _tagOf(http.Response response) {
    final tag = response.headers['oc-etag'] ?? response.headers['etag'];
    return tag == null ? null : _plain(tag);
  }

  static String _plain(String tag) =>
      tag.replaceAll(RegExp(r'^W/|"|&quot;|-gzip'), '');

  static final _entry = RegExp(
    r'<(?:\w+:)?response>(.*?)</(?:\w+:)?response>',
    dotAll: true,
  );
  static final _href = RegExp(r'<(?:\w+:)?href>([^<]*)</');
  static final _etag = RegExp(r'<(?:\w+:)?getetag>([^<]*)</');

  @override
  Future<Map<String, String>> list(String folder) async {
    final response = await _send(
      'PROPFIND',
      folder,
      headers: {'Depth': '1', 'Content-Type': 'application/xml'},
      body: utf8.encode(
        '<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop>'
        '<d:getetag/></d:prop></d:propfind>',
      ),
    );
    if (response.statusCode == 404) return {};
    if (response.statusCode != 207) _refused(response, folder);
    final depth = _uri(folder).pathSegments.length;
    return {
      for (final (:href, :tag) in _entriesOf(response.body))
        if (Uri.parse(href).pathSegments.where((s) => s.isNotEmpty).toList()
            case final segments when segments.length > depth)
          segments[depth]: tag,
    };
  }

  static Iterable<({String href, String tag})> _entriesOf(String body) sync* {
    for (final entry in _entry.allMatches(body)) {
      final href = _href.firstMatch(entry[1]!)?[1];
      if (href == null) continue;
      final tag = _etag.firstMatch(entry[1]!)?[1] ?? '';
      yield (href: href.trim(), tag: _plain(tag.trim()));
    }
  }

  @override
  Future<void> delete(String path) async {
    final response = await _send('DELETE', path);
    if (!_isDone(response) && response.statusCode != 404) {
      _refused(response, path);
    }
    _folders.clear();
  }

  @override
  Future<({List<int> bytes, String tag})?> read(String path) async {
    final response = await _send('GET', path);
    if (response.statusCode == 404) return null;
    final tag = _tagOf(response);
    if (response.statusCode != 200 || tag == null) _refused(response, path);
    return (bytes: response.bodyBytes, tag: tag);
  }

  final _folders = <String>{};

  /// Makes [folder] and the ones it is in.
  Future<void> _makeFolder(String folder) async {
    if (_folders.contains(folder)) return;
    final parts = folder.split('/');
    for (var i = 0; i <= parts.length; i++) {
      final path = parts.take(i).join('/');
      if (_folders.contains(path)) continue;
      final response = await _send('MKCOL', path);
      // 405: it is there.
      if (response.statusCode != 201 && response.statusCode != 405) {
        _refused(response, path);
      }
      _folders.add(path);
    }
  }

  Future<http.Response> _put(
    String path,
    List<int> bytes, [
    Map<String, String> headers = const {},
  ]) async {
    final folder = path.substring(0, path.lastIndexOf('/'));
    await _makeFolder(folder);
    var response = await _send('PUT', path, body: bytes, headers: headers);
    if (response.statusCode == 409 || response.statusCode == 404) {
      // The folder was deleted since.
      _folders.clear();
      await _makeFolder(folder);
      response = await _send('PUT', path, body: bytes, headers: headers);
    }
    return response;
  }

  static bool _isDone(http.Response response) => const {
    HttpStatus.created,
    HttpStatus.noContent,
    HttpStatus.ok,
  }.contains(response.statusCode);

  @override
  Future<void> write(String path, List<int> bytes) async {
    final response = await _put(path, bytes);
    if (!_isDone(response)) _refused(response, path);
  }

  @override
  Future<String> replace(
    String path,
    List<int> bytes, {
    required String? tag,
  }) async {
    final response = await _put(path, bytes, {
      if (tag == null) 'If-None-Match': '*' else 'If-Match': '"$tag"',
    });
    // 423: somebody is writing it right now.
    if (response.statusCode == 412 || response.statusCode == 423) {
      throw RemoteChangedException(path);
    }
    if (!_isDone(response)) _refused(response, path);
    final now = _tagOf(response);
    if (now != null) return now;
    // Not said: what is there now, if it is still this.
    final there = await read(path);
    if (there == null || !_same(there.bytes, bytes)) {
      throw RemoteChangedException(path);
    }
    return there.tag;
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
