import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:ping_notes/pin/elements/pin_element.dart';
import 'package:ping_notes/pin/merge/three_way.dart';
import 'package:ping_notes/pin/model/manifest.dart';

/// The state of a notebook on the server, `head.json`: its manifest, and what
/// the other devices need to know about it.
@immutable
final class SyncHead {
  const new({
    required this.manifest,
    required this.device,
    required this.time,
    this.folder = '',
  });

  final Manifest manifest;

  /// Who sent it, and when (UTC).
  final String device;
  final DateTime time;

  /// The folder of the library it is in, with `/`; empty for the first one.
  final String folder;

  Json toJson() => {
    'manifest': manifest.toJson(),
    'device': device,
    'time': time.toUtc().toIso8601String(),
    'folder': folder,
  };

  List<int> encode() => utf8.encode(jsonEncode(toJson()));

  /// Throws [FormatException] if it is damaged, or names files that a
  /// notebook cannot have.
  factory decode(List<int> bytes) {
    try {
      return SyncHead.fromJson(jsonDecode(utf8.decode(bytes)) as Json);
    } on FormatException {
      rethrow;
    } on Object catch (e) {
      throw FormatException('Not a notebook: $e');
    }
  }

  factory fromJson(Json json) {
    final manifest = Manifest.fromJson(json['manifest']! as Json);
    for (final file in manifest.pageFiles) {
      if (!isSafeName(file)) throw FormatException('Bad file name', file);
    }
    return SyncHead(
      manifest: manifest,
      device: json['device']! as String,
      time: DateTime.parse(json['time']! as String).toUtc(),
      folder: switch (json['folder']) {
        final String folder when folder.split('/').every(_isSafeFolder) =>
          folder,
        _ => '',
      },
    );
  }

  /// What comes from outside becomes the name of a file: it must not lead
  /// out of the notebook.
  static bool isSafeName(String name) =>
      RegExp(r'^[A-Za-z0-9_-][A-Za-z0-9._-]*$').hasMatch(name);

  static bool _isSafeFolder(String name) =>
      name != '.' && name != '..' && !name.contains(RegExp(r'[\\\x00-\x1f]'));
}

/// Whether two manifests say the same, whoever saved them and when.
bool sameContent(Manifest a, Manifest b) {
  Json content(Manifest manifest) => manifest.toJson()
    ..remove('revision')
    ..remove('parentRevisionHash')
    ..remove('savedAt')
    ..remove('format');
  return sameJson(content(a), content(b));
}

final _asset = RegExp(r'^[0-9a-f]{64}\.[a-z0-9]{1,8}$');

/// The PDFs and images that a page uses, by looking everywhere in it: also
/// those of elements that only a newer Ping knows.
Set<String> assetsIn(List<int> pageFile) {
  final found = <String>{};
  void look(Object? value) {
    switch (value) {
      case final String text when _asset.hasMatch(text):
        found.add(text);
      case final List<Object?> list:
        list.forEach(look);
      case final Map<String, Object?> map:
        map.values.forEach(look);
      default:
    }
  }

  look(jsonDecode(utf8.decode(pageFile)));
  return found;
}

/// Files are named after their content: whether [bytes] are those of [name].
bool matchesName(String name, List<int> bytes) {
  final hash = sha256.convert(bytes).toString();
  if (_asset.hasMatch(name)) return name.startsWith(hash);
  final parts = name.split('.');
  return parts.length >= 3 &&
      parts.last == 'json' &&
      parts[parts.length - 2] == hash.substring(0, 16);
}
