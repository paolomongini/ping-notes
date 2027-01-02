import Flutter
import UIKit
import workmanager_apple

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// Registers all pubspec-referenced Flutter plugins in the given registry
  static func registerPlugins(with registry: FlutterPluginRegistry) {
    GeneratedPluginRegistrant.register(with: registry)
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    WorkmanagerPlugin.setPluginRegistrantCallback { registry in
      // The following code will be called upon WorkmanagerPlugin's registration.
      AppDelegate.registerPlugins(with: registry)
    }

    // At least 12 hours between background fetches
    UIApplication.shared.setMinimumBackgroundFetchInterval(TimeInterval(12 * 60 * 60))

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    AppDelegate.registerPlugins(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "OpenFiles") {
      OpenFiles.register(with: registrar)
    }
  }
}

/// Gives Dart the .ping files opened from Files or from another app.
///
/// Those of the library are given as they are. Of the others a copy, because
/// the right to read them ends here.
class OpenFiles: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  private let channel: FlutterMethodChannel
  /// What came before Dart asked. Only used on the main thread.
  private var waiting: [String] = []
  private var isReady = false

  private static var copies: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("opened", isDirectory: true)
  }

  init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    // Of the last time: the library has its own by now.
    try? FileManager.default.removeItem(at: copies)
    let channel = FlutterMethodChannel(
      name: "pingnotes/open_files", binaryMessenger: registrar.messenger())
    let instance = OpenFiles(channel: channel)
    registrar.addMethodCallDelegate(instance, channel: channel)
    registrar.addSceneDelegate(instance)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "ready" else {
      result(FlutterMethodNotImplemented)
      return
    }
    isReady = true
    result(waiting)
    waiting = []
  }

  func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    return open(connectionOptions?.urlContexts ?? [])
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    return open(URLContexts)
  }

  private func open(_ contexts: Set<UIOpenURLContext>) -> Bool {
    let urls = contexts.map { $0.url }.filter { $0.isFileURL && $0.pathExtension == "ping" }
    for url in urls {
      if let path = OpenFiles.pathInDocuments(url) {
        give(path)
        continue
      }
      let hasAccess = url.startAccessingSecurityScopedResource()
      DispatchQueue.global(qos: .userInitiated).async {
        let path = OpenFiles.copy(url)
        if hasAccess { url.stopAccessingSecurityScopedResource() }
        guard let path = path else { return }
        DispatchQueue.main.async { self.give(path) }
      }
    }
    return !urls.isEmpty
  }

  private func give(_ path: String) {
    if isReady {
      channel.invokeMethod("open", arguments: [path])
    } else {
      waiting.append(path)
    }
  }

  /// Written as Dart writes the paths of the library; nil if it is elsewhere, or
  /// in the folder where the system puts copies.
  private static func pathInDocuments(_ url: URL) -> String? {
    guard
      let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    else { return nil }
    let root = documents.resolvingSymlinksInPath().path + "/"
    let path = url.resolvingSymlinksInPath().path
    guard path.hasPrefix(root) else { return nil }
    let inside = String(path.dropFirst(root.count))
    return inside.hasPrefix("Inbox/") ? nil : documents.path + "/" + inside
  }

  /// Waits for a file that is still in the cloud.
  private static func copy(_ url: URL) -> String? {
    let folder = copies.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let target = folder.appendingPathComponent(url.lastPathComponent)
    var isCopied = false
    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: nil) { source in
      do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: target)
        isCopied = true
      } catch {
        NSLog("Cannot copy the opened file: \(error)")
      }
    }
    return isCopied ? target.path : nil
  }
}
