import 'dart:io';

import 'package:ping_notes/pin/model/pin_id.dart';

/// Suffix of temporary files left behind if the app dies mid-write.
const tempFileSuffix = '.tmp';

/// Writes [bytes] to [target] so that readers see either the old content or
/// the complete new content, never a partial file.
///
/// The data goes to a temporary file in the same directory, is flushed to
/// disk, and is then renamed over [target]. Renaming within one directory is
/// atomic on the platforms Pin supports.
Future<void> writeFileAtomically(File target, List<int> bytes) async {
  final temp = File('${target.path}.${PinId.generate('w')}$tempFileSuffix');
  try {
    final handle = await temp.open(mode: FileMode.writeOnly);
    try {
      await handle.writeFrom(bytes);
      await handle.flush();
    } finally {
      await handle.close();
    }
    await temp.rename(target.path);
  } catch (_) {
    if (temp.existsSync()) await temp.delete();
    rethrow;
  }
}
