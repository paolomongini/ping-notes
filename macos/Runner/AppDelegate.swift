import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    let files = urls.filter { $0.isFileURL && $0.pathExtension == "ping" }
    if files.isEmpty {
      super.application(application, open: urls)
    } else {
      files.forEach(OpenFiles.shared.open)
    }
  }
}

/// Gives Dart the .ping files opened from the Finder: a copy, because next to
/// them the app, which is in a sandbox, cannot write.
class OpenFiles {
  static let shared = OpenFiles()

  private var channel: FlutterMethodChannel?
  /// What came before Dart asked. Only used on the main thread.
  private var waiting: [String] = []
  private var isReady = false

  private let copies = FileManager.default.temporaryDirectory
    .appendingPathComponent("opened", isDirectory: true)

  private init() {
    // Of the last time: the library has its own by now.
    try? FileManager.default.removeItem(at: copies)
  }

  func attach(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "pingnotes/open_files", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self, call.method == "ready" else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.isReady = true
      result(self.waiting)
      self.waiting = []
    }
    self.channel = channel
  }

  func open(_ url: URL) {
    if let path = pathInDocuments(url) {
      give(path)
      return
    }
    DispatchQueue.global(qos: .userInitiated).async {
      let folder = self.copies.appendingPathComponent(UUID().uuidString, isDirectory: true)
      let target = folder.appendingPathComponent(url.lastPathComponent)
      do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: target)
        DispatchQueue.main.async { self.give(target.path) }
      } catch {
        NSLog("Cannot copy the opened file: \(error)")
      }
    }
  }

  private func give(_ path: String) {
    if isReady, let channel = channel {
      channel.invokeMethod("open", arguments: [path])
    } else {
      waiting.append(path)
    }
  }

  /// Nil if it is not in the folder the library is in.
  private func pathInDocuments(_ url: URL) -> String? {
    guard
      let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    else { return nil }
    let root = documents.resolvingSymlinksInPath().path + "/"
    let path = url.resolvingSymlinksInPath().path
    guard path.hasPrefix(root) else { return nil }
    return documents.path + "/" + String(path.dropFirst(root.count))
  }
}
