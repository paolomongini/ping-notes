import 'dart:io';

import 'package:ping_notes/pin/sync/remote_store.dart';

/// An online service in memory, for tests. It can fail at any request, and
/// lets something happen just before one.
class MemoryRemote implements RemoteStore {
  final files = <String, (List<int>, int)>{};
  var _tags = 0;

  /// Requests done so far.
  var requests = 0;

  /// The request that fails, counted from [requests].
  int? failAt;

  /// If that request fails after being done: the answer got lost.
  var failAfter = false;

  Future<void> Function(String request)? before;

  /// Takes the next head whatever there is, as Nextcloud does now and then
  /// with two at the same moment.
  var careless = false;

  Future<T> _request<T>(String name, T Function() run) async {
    await before?.call(name);
    await Future<void>.delayed(Duration.zero);
    final fails = requests++ == failAt;
    if (fails && !failAfter) throw const SocketException('No network');
    final result = run();
    if (fails) throw const SocketException('No answer');
    return result;
  }

  @override
  Future<Set<String>> list(String folder) => _request(
    'list $folder',
    () => {
      for (final path in files.keys)
        if (path.startsWith('$folder/'))
          path.substring(folder.length + 1).split('/').first,
    },
  );

  @override
  Future<({List<int> bytes, String tag})?> read(String path) => _request(
    'read $path',
    () => switch (files[path]) {
      (final bytes, final tag) => (bytes: bytes, tag: '$tag'),
      null => null,
    },
  );

  @override
  Future<void> write(String path, List<int> bytes) =>
      _request('write $path', () => files[path] = (bytes, ++_tags));

  @override
  Future<String> replace(
    String path,
    List<int> bytes, {
    required String? tag,
  }) => _request('replace $path', () {
    final now = files[path]?.$2;
    if (now?.toString() != tag && !careless) throw RemoteChangedException(path);
    careless = false;
    files[path] = (bytes, ++_tags);
    return '$_tags';
  });
}
