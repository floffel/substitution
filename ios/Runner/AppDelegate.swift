import Flutter
import UIKit
import UserNotifications
import workmanager_apple

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterStreamHandler {
  private static let apnsChannelName = "art.substitution/apns"
  private static let apnsEventsChannelName = "art.substitution/apns/events"

  /// The token Apple handed out, hex-encoded. That is the shape the Matrix pusher
  /// spec wants in `pushkey` and the shape a gateway's APNs client wants to sign
  /// with, so it never leaves here in any other form.
  private var apnsToken: String?

  /// Why registration failed, kept so a Dart side that starts after the failure can
  /// still find out what happened.
  private var apnsFailure: String?

  private var apnsEvents: FlutterEventSink?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    // Register the workmanager background task for periodic sync.
    WorkmanagerPlugin.registerPeriodicTask(withIdentifier: "be.tramckrijte.workmanagerExample.iOSBackgroundAppRefresh", frequency: nil)

    // Apple hands out the device token once per install and no push gateway can be
    // told about this device without it, so ask as early as the process is alive
    // rather than waiting for the Dart side to finish initializing its client. A
    // build whose provisioning profile lacks the Push capability lands in
    // didFailToRegisterForRemoteNotificationsWithError; the Dart side reports that
    // and keeps polling.
    application.registerForRemoteNotifications()

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func configureFlutterEngine(_ flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)

    FlutterMethodChannel(
      name: AppDelegate.apnsChannelName,
      binaryMessenger: flutterEngine.binaryMessenger
    ).setMethodCallHandler { call, result in
      switch call.method {
      case "status":
        // Query only: the user gets asked when they turn push on, not on startup.
        UNUserNotificationCenter.current().getNotificationSettings { settings in
          DispatchQueue.main.async {
            result(AppDelegate.authorizationName(settings.authorizationStatus))
          }
        }
      case "request":
        self.requestPushAuthorization(result)
      case "token":
        result(self.apnsToken)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    FlutterEventChannel(
      name: AppDelegate.apnsEventsChannelName,
      binaryMessenger: flutterEngine.binaryMessenger
    ).setStreamHandler(self)
  }

  // MARK: - FlutterStreamHandler

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    apnsEvents = events
    // Registration happens at launch and the Dart service starts once the client has
    // initialized, so the token has usually arrived first. Replay it to the new
    // listener instead of leaving the pusher unpublished until the next restart.
    if let token = apnsToken {
      events(["type": "token", "token": token])
    } else if let failure = apnsFailure {
      events(["type": "error", "message": failure])
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    apnsEvents = nil
    return nil
  }

  // MARK: - APNs

  private func requestPushAuthorization(_ result: @escaping FlutterResult) {
    UNUserNotificationCenter.current()
      .requestAuthorization(options: [.alert, .badge, .sound]) { granted, error in
        DispatchQueue.main.async {
          if error != nil {
            result("error")
            return
          }
          // Registering again is cheap and is the repair for a token that rotated.
          UIApplication.shared.registerForRemoteNotifications()
          result(granted ? "authorized" : "denied")
        }
      }
  }

  private static func authorizationName(_ status: UNAuthorizationStatus) -> String {
    switch status {
    case .authorized: return "authorized"
    case .provisional: return "provisional"
    case .ephemeral: return "ephemeral"
    case .denied: return "denied"
    case .notDetermined: return "not_determined"
    @unknown default: return "unknown"
    }
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    let token = deviceToken.map { String(format: "%02x", $0) }.joined()
    apnsToken = token
    apnsFailure = nil
    apnsEvents?(["type": "token", "token": token])
    super.application(
      application,
      didRegisterForRemoteNotificationsWithDeviceToken: deviceToken
    )
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    apnsFailure = error.localizedDescription
    NSLog("[Push] APNs registration failed: %@", error.localizedDescription)
    apnsEvents?(["type": "error", "message": error.localizedDescription])
    super.application(
      application,
      didFailToRegisterForRemoteNotificationsWithError: error
    )
  }

  override func application(
    _ application: UIApplication,
    didReceiveRemoteNotification userInfo: [AnyHashable: Any],
    fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
  ) {
    // The payload is `event_id_only`, so there is nothing readable here and no
    // notification to draw: the useful thing is to hand the wake-up to Dart, which
    // syncs and lets the SDK's push rules decide what the user is told about.
    apnsEvents?(["type": "push"])
    super.application(
      application,
      didReceiveRemoteNotification: userInfo,
      fetchCompletionHandler: completionHandler
    )
  }
}
