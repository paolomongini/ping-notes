/// Someone else replaced a file since it was last seen: read it again.
class RemoteChangedException implements Exception {
  new(this.path);
  final String path;
  @override
  String toString() => 'RemoteChangedException: $path';
}

/// What an online service must be able to do to keep notebooks. Paths are
/// relative to the folder of the app, with `/`.
abstract interface class RemoteStore {
  /// The names in [folder], each with a tag that changes when it does, or
  /// anything inside it. None if the folder is not there.
  Future<Map<String, String>> list(String folder);

  /// A file, and a tag that changes whenever it is replaced. Null if it is
  /// not there.
  Future<({List<int> bytes, String tag})?> read(String path);

  /// Writes a file, whatever was there, with the folders it needs. Nobody may
  /// see it half written.
  Future<void> write(String path, List<int> bytes);

  /// Deletes a file, or a folder with all it holds, if it is there.
  Future<void> delete(String path);

  /// Replaces a file only if its tag is still [tag] (null: only if it is not
  /// there), in one step, and returns the new tag. Throws
  /// [RemoteChangedException] otherwise.
  Future<String> replace(String path, List<int> bytes, {required String? tag});
}
