import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// A server on this computer that stores files as Nextcloud does, so that the
/// tests of the synchronization need neither an account nor the network.
class FakeNextcloud {
  new _(this._server) {
    _server.listen(_answer);
  }

  static Future<FakeNextcloud> start() async =>
      FakeNextcloud._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;

  /// The files by path, for example `Ping Notes/config.sbc`.
  final files = <String, Uint8List>{};
  final folders = <String>{};

  /// A number that changes when a file is written, as its ETag.
  final tags = <String, int>{};
  var _writes = 0;

  /// If set, the answer to everything, e.g. 401 or 507.
  int? refuses;

  /// How many requests more are answered 423.
  var busyFor = 0;

  /// As on a slow server: a folder is locked while it is being made.
  final _making = <String>{};

  /// How many requests found a folder locked.
  var locked = 0;

  String get url => 'http://${_server.address.host}:${_server.port}';

  Future<void> stop() => _server.close(force: true);

  Future<void> _answer(HttpRequest request) async {
    final body = BytesBuilder();
    await request.forEach(body.add);
    final response = request.response;
    final path = request.uri.pathSegments
        .skipWhile((segment) => segment != 'remote.php')
        .skip(2)
        .where((segment) => segment.isNotEmpty)
        .join('/');
    final parent = path.contains('/')
        ? path.substring(0, path.lastIndexOf('/'))
        : null;

    if (refuses case final status?) {
      response.statusCode = status;
      await response.close();
      return;
    }
    if (busyFor > 0) {
      busyFor--;
      response.statusCode = 423;
      await response.close();
      return;
    }
    if (request.method == 'MKCOL') {
      if (!_making.add(path)) {
        locked++;
        response.statusCode = 423;
        await response.close();
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      _making.remove(path);
    }
    final ifMatch = request.headers.value('if-match');
    final ifNone = request.headers.value('if-none-match');
    switch (request.method) {
      case 'PUT'
          when ifMatch != null && ifMatch != '"${tags[path]}"' ||
              ifNone == '*' && files.containsKey(path):
        response.statusCode = 412;
      case 'MKCOL':
        response.statusCode = folders.add(path) ? 201 : 405;
      case 'PUT' when parent == null || folders.contains(parent):
        response.statusCode = files.containsKey(path) ? 204 : 201;
        files[path] = body.takeBytes();
        tags[path] = ++_writes;
        response.headers.set('etag', '"${tags[path]}"');
      case 'PUT':
        response.statusCode = 409;
      case 'GET' when files.containsKey(path):
        response
          ..headers.set('etag', '"${tags[path]}"')
          ..add(files[path]!);
      case 'DELETE' when files.containsKey(path) || folders.contains(path):
        bool inside(String key) => '$key/'.startsWith('$path/');
        files.removeWhere((key, _) => inside(key));
        folders.removeWhere(inside);
        response.statusCode = 204;
      case 'PROPFIND' when files.containsKey(path) || folders.contains(path):
        response
          ..statusCode = 207
          ..headers.contentType = ContentType('application', 'xml')
          ..write('<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">');
        if (folders.contains(path)) {
          response.write(_properties('$path/', null, tag: _tagOf(path)));
          for (final folder in folders) {
            if (folder.startsWith('$path/') &&
                !folder.substring(path.length + 1).contains('/')) {
              response.write(
                _properties('$folder/', null, tag: _tagOf(folder)),
              );
            }
          }
          for (final MapEntry(:key, :value) in files.entries) {
            if (key.startsWith('$path/') &&
                !key.substring(path.length + 1).contains('/')) {
              response.write(_properties(key, value.length, tag: _tagOf(key)));
            }
          }
        } else {
          response.write(
            _properties(path, files[path]!.length, tag: _tagOf(path)),
          );
        }
        response.write('</d:multistatus>');
      default:
        response.statusCode = 404;
    }
    await response.close();
  }

  /// As on the real one, that of a folder changes with what is inside.
  int _tagOf(String path) => tags.entries.fold(
    0,
    (newest, entry) => '${entry.key}/'.startsWith('$path/')
        ? max(newest, entry.value)
        : newest,
  );

  String _properties(String path, int? size, {required int tag}) =>
      '<d:response><d:href>/remote.php/webdav/${Uri.encodeFull(path)}</d:href>'
      '<d:propstat><d:prop><d:getetag>&quot;$tag&quot;</d:getetag>'
      '<d:getlastmodified>${HttpDate.format(DateTime.now())}</d:getlastmodified>'
      '${size == null ? '' : '<d:getcontentlength>$size</d:getcontentlength>'}'
      '</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>'
      '</d:response>';
}
