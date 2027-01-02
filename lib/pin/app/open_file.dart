import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:ping_notes/pin/app/pin_app.dart';
import 'package:ping_notes/pin/app/pin_files.dart';
import 'package:ping_notes/pin/storage/notebook_directory.dart';
import 'package:ping_notes/pin/storage/ping_file.dart';

/// Opens the `.ping` files the user clicks on outside of the app.
abstract final class OpenFile {
  static final _log = Logger('OpenFile');

  /// The system tells here which files were clicked while the app is open.
  static const channel = MethodChannel('pingnotes/open_files');

  static bool isNotebook(String path) =>
      p.extension(path) == NotebookDirectory.extension;

  /// Calls [open] with every file clicked from now on.
  /// On tablets and on a Mac also with those clicked to start the app, which
  /// wait there until they are asked for.
  static Future<void> listen(void Function(String path) open) async {
    channel.setMethodCallHandler((call) async {
      if (call.method != 'open') return;
      (call.arguments as List).cast<String>().forEach(open);
    });
    if (!Platform.isIOS && !Platform.isMacOS && !Platform.isAndroid) return;
    try {
      (await channel.invokeListMethod<String>('ready'))?.forEach(open);
    } on Exception catch (e) {
      _log.warning('The files clicked to start the app are not known', e);
    }
  }

  /// Shows the notebook in the file at [path]. Never throws.
  static Future<void> open(GoRouter router, String path) async {
    try {
      final file = File(p.absolute(path));
      final twin = await pinFiles.twinOf(file);
      var shown = twin?.path;
      if (twin != null && !twin.isSame) {
        final context = router.routerDelegate.navigatorKey.currentContext;
        if (context == null || !context.mounted) return;
        final useLibrary = await _ask(context, p.basename(path));
        if (useLibrary == null) return;
        if (!useLibrary) shown = null;
      }
      shown ??= await pinFiles.open(file);
      unawaited(router.push<void>(PinRoutes.notebookPath(shown)));
    } on Object catch (e, st) {
      _log.warning('Cannot open $path', e, st);
      final context = router.routerDelegate.navigatorKey.currentContext;
      if (context == null || !context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('“${p.basename(path)}” cannot be opened'),
          content: Text(switch (e) {
            NewerPingFileException() =>
              'It was written by a newer Ping. Update the app.',
            PingFileException() => 'It is not a notebook, or it is damaged.',
            FileSystemException(:final message) => '$message.',
            _ => '$e',
          }),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    }
  }

  /// True for the one in the library, false for the file; null for neither.
  static Future<bool?> _ask(BuildContext context, String name) =>
      showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('This notebook is also in your library'),
          content: Text(
            '“$name” and the one in your library are two versions of the '
            'same notebook, and they are different. Which one do you want to '
            'open? The other stays as it is.'
            '${PinFiles.savesInPlace ? '' : ' This file is added to the '
                      'library as another notebook.'}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('This file'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('The one in the library'),
            ),
          ],
        ),
      );
}
