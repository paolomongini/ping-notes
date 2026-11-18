import 'package:logging/logging.dart';

typedef Json = Map<String, Object?>;

/// Something placed on a page: a stroke, an image, a Markdown block, …
///
/// Elements are immutable values. Every element has a stable [id], a [type]
/// that selects its module in the [ElementRegistry], and a per-type
/// [version] so a single type can evolve without a notebook-wide format bump.
abstract class PinElement {
  const new({required this.id, this.extra = const {}});

  final String id;

  String get type;
  int get version;

  /// Fields found on disk that this version of Pin does not know about.
  /// They are written back unchanged, so a newer Pin's data survives
  /// a round trip through an older Pin.
  final Json extra;

  /// The type-specific fields, without `id`, `type` and `v`.
  Json fieldsToJson();

  Json toJson() => {
    ...extra,
    'id': id,
    'type': type,
    'v': version,
    ...fieldsToJson(),
  };
}

/// An element whose type (or type version) this Pin does not understand.
/// It keeps the raw JSON and writes it back as is.
final class UnknownElement extends PinElement {
  new(Json json)
    : _json = Map.unmodifiable(json),
      super(id: json['id']! as String);

  final Json _json;

  @override
  String get type => _json['type']! as String;

  @override
  int get version => _json['v']! as int;

  @override
  Json fieldsToJson() => const {};

  @override
  Json toJson() => _json;
}

typedef ElementDecoder = PinElement Function(Json json);

/// Maps an element `type` to the code that reads it.
class ElementRegistry {
  new(Map<String, ({int version, ElementDecoder decode})> types)
    : _types = Map.unmodifiable(types);

  final Map<String, ({int version, ElementDecoder decode})> _types;

  bool knows(String type) => _types.containsKey(type);

  static final log = Logger('ElementRegistry');

  /// Decodes [json]. Unknown types, versions newer than this Pin supports,
  /// and elements its decoder cannot read (e.g. a shape kind added later)
  /// become an [UnknownElement]: one unreadable element never makes the rest
  /// of the page unreadable, and its data is written back unchanged.
  ///
  /// Throws [FormatException] if `id`, `type` or `v` are missing.
  PinElement decode(Json json) {
    final id = json['id'];
    final type = json['type'];
    final version = json['v'];
    if (id is! String || type is! String || version is! int) {
      throw FormatException('Element without id, type or v: $json');
    }
    final entry = _types[type];
    if (entry == null || version > entry.version) return UnknownElement(json);
    try {
      return entry.decode(json);
    } on Object catch (e) {
      // FormatException for bad values, TypeError for wrong field types.
      log.warning('Keeping unreadable $type element $id as is: $e');
      return UnknownElement(json);
    }
  }
}

/// Returns the entries of [json] whose keys are not in [known].
Json extraFields(Json json, Set<String> known) => {
  for (final MapEntry(:key, :value) in json.entries)
    if (!known.contains(key)) key: value,
};

/// An ARGB color as stored in files: `#aarrggbb`.
String colorToJson(int argb) => '#${argb.toRadixString(16).padLeft(8, '0')}';

final _colorPattern = RegExp(r'^#[0-9a-fA-F]{8}$');

/// Reads [colorToJson]'s format; throws [FormatException] otherwise.
int colorFromJson(Object? json) {
  if (json is! String || !_colorPattern.hasMatch(json)) {
    throw FormatException('Invalid color: $json');
  }
  return int.parse(json.substring(1), radix: 16);
}

/// Keys every element has.
const commonElementKeys = {'id', 'type', 'v'};
