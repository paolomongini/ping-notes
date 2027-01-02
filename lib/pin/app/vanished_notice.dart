import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/pin/app/pin_files.dart';
import 'package:ping_notes/pin/app/pin_library.dart';

/// Above the library when the files of several notebooks vanished together:
/// it may be a disk that is not connected, so nothing is deleted until the
/// user says so.
class const VanishedNotice({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: pinFiles,
    builder: (context, _) {
      if (pinFiles.unwritten.firstOrNull case final file?) {
        return MaterialBanner(
          leading: const Icon(Icons.error_outline),
          content: Text(
            'Your changes are safe in Ping, but they could not be written in '
            '$file.',
          ),
          actions: [
            TextButton(
              onPressed: pinFiles.writeAgain,
              child: const Text('Try again'),
            ),
          ],
        );
      }
      final paths = pinFiles.vanished;
      if (paths.isEmpty) return const SizedBox.shrink();
      final names = paths.take(3).map(PinLibrary.displayName).join(', ');
      final color = ColorScheme.of(context).onSurface;
      return MaterialBanner(
        leading: const Icon(Icons.help_outline),
        content: Text(
          '${paths.length == 1 ? 'A file is' : '${paths.length} files are'} '
          'no longer in your library folder: $names'
          '${paths.length > 3 ? '…' : ''}. Nothing was deleted in Ping.',
        ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(foregroundColor: color),
            onPressed: () => unawaited(pinFiles.settleVanished(delete: false)),
            child: const Text('Put back'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: color),
            onPressed: () => unawaited(pinFiles.settleVanished(delete: true)),
            child: const Text('Move to trash'),
          ),
        ],
      );
    },
  );
}
