import SwiftUI

@main
struct LoomPlayApp: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  private let library = MusicLibrary.shared

  var body: some Scene {
    WindowGroup {
      RootView(library: library)
        .tint(.brand)
        .task { await library.open() }
    }
  }
}

private final class AppDelegate: NSObject, UIApplicationDelegate {
  /// iOS reopens the app in the background when downloads finish.
  func application(
    _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {
    let library = MusicLibrary.shared
    library.downloads.finishBackgroundEvents(completionHandler)
    Task { await library.open() }
  }
}
