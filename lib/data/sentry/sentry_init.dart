import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ping_notes/data/is_this_a_test.dart';
import 'package:ping_notes/data/prefs.dart';
import 'package:ping_notes/data/sentry/sentry_filter.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:sentry_logging/sentry_logging.dart';

export 'package:sentry_flutter/sentry_flutter.dart' show SentryWidget;

/// Whether the Sentry SDK is available for use.
/// Also see [isSentryEnabled].
///
/// This flag will be:
/// - false if the foss patches were applied before this build
/// - true in tests
/// - false otherwise. Ping: errors are not sent to anyone. Saber sends them to
///   its author, who has nothing to do with the problems of this app.
bool get isSentryAvailable => isThisATest;

/// Whether Sentry was initialized when the app started.
///
/// This flag does not change after initialization. Changes to the user's consent
/// (mostly*) take place after restarting the app.
/// (*When revoked, [SentryFilter.beforeSend] discards all further events.)
bool get isSentryEnabled => _isSentryEnabled;
late bool _isSentryEnabled;

FutureOr<void> initSentry(FutureOr<void> Function() appRunner) async {
  SentryWidgetsFlutterBinding.ensureInitialized();
  Stows.markAsOnMainIsolate();
  await stows.sentryConsent.waitUntilRead();
  // Ping: a consent given to Saber must not turn off the logs (see main.dart).
  _isSentryEnabled = isSentryAvailable && stows.sentryConsent.value == .granted;

  if (!isSentryEnabled) {
    return appRunner();
  }

  await SentryFlutter.init(populateSentryOptions, appRunner: appRunner);
}

@visibleForTesting
void populateSentryOptions(SentryFlutterOptions options) {
  options.dsn = '';
  options.addIntegration(LoggingIntegration());
  options.environment = kDebugMode ? 'debug' : 'release';
  // Filter data before sending
  options.beforeSend = SentryFilter.beforeSend;
  // Reduce data collection
  options.sendDefaultPii = false;
  options.enableAutoPerformanceTracing = false;
  options.enableUserInteractionTracing = false;
  options.reportViewHierarchyIdentifiers = false;
  options.useFlutterBreadcrumbTracking(); // disable native breadcrumbs
  options.enableAppLifecycleBreadcrumbs = false;
  options.enableBrightnessChangeBreadcrumbs = false;
  options.enableUserInteractionBreadcrumbs = false;
}

/// Tests typically don't use [initSentry] so this just sets the flag
/// so we don't get late initialization errors.
@visibleForTesting
void disableSentryForTesting() {
  _isSentryEnabled = false;
}
