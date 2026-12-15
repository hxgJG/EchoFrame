import Cocoa
import FlutterMacOS

@MainActor
enum LumioMacOSPlugins {
  private static var retainedPlugins: [AnyObject] = []
  static var subtitleWorkbench: LumioSubtitleWorkbenchPlugin?
  static var appUpdate: LumioAppUpdatePlugin?

  static func register(with registry: FlutterPluginRegistry, window: NSWindow) {
    let registrar = registry.registrar(forPlugin: "LumioMacOSPlugins")
    let bookmarkStore = SecurityScopedBookmarkStore()
    let storage = LumioAppStoragePlugin(registrar: registrar)
    let appUpdate = LumioAppUpdatePlugin(registrar: registrar)
    self.appUpdate = appUpdate
    let transfer = LumioDeviceTransferPlugin(registrar: registrar, bookmarks: bookmarkStore, window: window)
    let mediaLibrary = LumioMediaLibraryPlugin(
      registrar: registrar,
      bookmarkStore: bookmarkStore,
      window: window
    )
    let playback = LumioPlaybackPlugin(
      registrar: registrar,
      bookmarkStore: bookmarkStore,
      window: window
    )
    let desktopLyrics = LumioDesktopLyricsPlugin(registrar: registrar, spectrum: playback.spectrum)
    let workbench = LumioSubtitleWorkbenchPlugin(registrar: registrar, window: window, bookmarks: bookmarkStore)
    let attachments = LumioAttachmentPlugin(registrar: registrar, window: window)
    let textConvert = LumioTextConvertPlugin(registrar: registrar)
    subtitleWorkbench = workbench
    retainedPlugins = [
      storage, appUpdate, transfer, mediaLibrary, playback, desktopLyrics, workbench,
      attachments, textConvert,
    ]
  }
}
