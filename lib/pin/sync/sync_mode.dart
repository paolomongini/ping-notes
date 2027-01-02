/// When a notebook that is open is synchronized.
enum SyncMode {
  /// A few seconds after every change; what others change comes in meanwhile.
  live,

  /// Once it is closed.
  onClose,
}
