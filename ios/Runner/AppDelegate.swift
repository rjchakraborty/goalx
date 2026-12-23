import Flutter
import Foundation
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
#if DEBUG
    // Maestro must clear Keychain to prove real email login, which also clears
    // Firebase's generated App Check token. A registered token is passed as an
    // iOS launch argument on every QA relaunch and exposed only to the debug
    // provider's process environment. Release builds cannot enter this path.
    let defaults = UserDefaults.standard
    if let token = defaults.string(forKey: "GoalXAppCheckDebugToken"),
       UUID(uuidString: token) != nil {
      setenv("AppCheckDebugToken", token, 1)
    }
#endif
    UNUserNotificationCenter.current().delegate = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
