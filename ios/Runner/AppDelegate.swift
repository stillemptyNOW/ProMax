import Flutter
import UIKit

final class ProMaxStreamHandler: NSObject, FlutterStreamHandler {
  private let onSink: (FlutterEventSink?) -> Void

  init(onSink: @escaping (FlutterEventSink?) -> Void) {
    self.onSink = onSink
  }

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    onSink(events)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    onSink(nil)
    return nil
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var channels: [FlutterMethodChannel] = []
  private var eventChannels: [FlutterEventChannel] = []
  private var streamHandlers: [ProMaxStreamHandler] = []
  private var videoNote: ProMaxVideoNote?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    ProMaxNotifications.shared.start()
    ProMaxLiveConnection.shared.start()

    if let controller = window?.rootViewController as? FlutterViewController {
      let messenger = controller.binaryMessenger
      method("io.github.stillemptynow.promax/update_signing", messenger) { call, result in
        ProMaxUpdateSigner.shared.handle(call, result: result)
      }
      registerAppIcon(messenger)
      registerVideo(messenger)
      registerMediaExport(messenger)
      registerVideoNote(messenger)
      registerNotifications(messenger)
      registerScreen(messenger)
      registerClipboard(messenger)
      registerOnDeviceML(messenger)
      registerCallKit(messenger)
      registerCallPip(messenger, view: controller.view)
      registerNativeGlass(messenger)
      registerNativeUi(messenger)
      method("io.github.stillemptynow.promax/fkm", messenger) { call, result in
        ProMaxLiveConnection.shared.handle(call, result: result)
      }
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  private func method(_ name: String, _ messenger: FlutterBinaryMessenger,
                      _ handler: @escaping FlutterMethodCallHandler) {
    let channel = FlutterMethodChannel(name: name, binaryMessenger: messenger)
    channel.setMethodCallHandler(handler)
    channels.append(channel)
  }

  override func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    ProMaxNotifications.shared.registeredForPush(deviceToken)
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  override func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    ProMaxNotifications.shared.failedPushRegistration(error)
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
  }

  private func events(_ name: String, _ messenger: FlutterBinaryMessenger,
                      _ onSink: @escaping (FlutterEventSink?) -> Void) {
    let handler = ProMaxStreamHandler(onSink: onSink)
    let channel = FlutterEventChannel(name: name, binaryMessenger: messenger)
    channel.setStreamHandler(handler)
    streamHandlers.append(handler)
    eventChannels.append(channel)
  }

  private func registerAppIcon(_ messenger: FlutterBinaryMessenger) {
    method("io.github.stillemptynow.promax/app_icon", messenger) { call, result in
      switch call.method {
      case "getAppIcon":
        result(UIApplication.shared.alternateIconName)
      case "setAppIcon":
        let requested = (call.arguments as? [String: Any])?["name"] as? String
        let iconName: String? = (requested?.isEmpty ?? true) ? nil : requested
        guard UIApplication.shared.supportsAlternateIcons else {
          result(FlutterError(code: "UNSUPPORTED",
                              message: "Alternate icons are not supported",
                              details: nil))
          return
        }
        guard UIApplication.shared.alternateIconName != iconName else {
          result(nil)
          return
        }
        UIApplication.shared.setAlternateIconName(iconName) { error in
          DispatchQueue.main.async {
            if let error = error {
              result(FlutterError(code: "APPLY_FAILED",
                                  message: error.localizedDescription,
                                  details: nil))
            } else {
              result(nil)
            }
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func registerVideo(_ messenger: FlutterBinaryMessenger) {
    method("io.github.stillemptynow.promax/video", messenger) { call, result in
      ProMaxVideo.shared.handle(call, result: result)
    }
  }

  private func registerMediaExport(_ messenger: FlutterBinaryMessenger) {
    method("io.github.stillemptynow.promax/media_export", messenger) { call, result in
      switch call.method {
      case "saveAs":
        ProMaxVideo.shared.saveAs(call.arguments, result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func registerVideoNote(_ messenger: FlutterBinaryMessenger) {
    guard let textures = registrar(forPlugin: "ProMaxVideoNote")?.textures() else { return }

    method("io.github.stillemptynow.promax/video_note", messenger) { [weak self] call, result in
      guard let self = self else { return }
      switch call.method {
      case "permission":
        ProMaxVideoNote.requestPermission(result)
      case "init":
        let args = call.arguments as? [String: Any] ?? [:]
        self.videoNote?.dispose()
        let recorder = ProMaxVideoNote(registry: textures)
        self.videoNote = recorder
        recorder.initialize(
          front: (args["front"] as? NSNumber)?.boolValue ?? true,
          cameraId: args["cameraId"] as? String,
          edge: (args["size"] as? NSNumber)?.intValue ?? 480,
          fps: (args["fps"] as? NSNumber)?.intValue ?? 30,
          result: result)
      case "start":
        self.withRecorder(result) { $0.start(result: result) }
      case "switch":
        self.withRecorder(result) { $0.switchCamera(result: result) }
      case "torch":
        let on = ((call.arguments as? [String: Any])?["on"] as? NSNumber)?.boolValue ?? false
        self.withRecorder(result) { $0.setTorch(on: on, result: result) }
      case "stop":
        self.withRecorder(result) { $0.stop(result: result) }
      case "dispose":
        self.videoNote?.dispose()
        self.videoNote = nil
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func withRecorder(_ result: @escaping FlutterResult,
                            _ body: (ProMaxVideoNote) -> Void) {
    guard let recorder = videoNote else {
      result(FlutterError(code: "NOT_READY", message: "recorder not initialized", details: nil))
      return
    }
    body(recorder)
  }

  private func registerScreen(_ messenger: FlutterBinaryMessenger) {
    method("io.github.stillemptynow.promax/screen", messenger) { call, result in
      switch call.method {
      case "setKeepAwake":
        let enabled = ((call.arguments as? [String: Any])?["enabled"] as? NSNumber)?.boolValue ?? false
        DispatchQueue.main.async {
          UIApplication.shared.isIdleTimerDisabled = enabled
          result(nil)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func registerClipboard(_ messenger: FlutterBinaryMessenger) {
    method("io.github.stillemptynow.promax/clipboard", messenger) { call, result in
      ProMaxClipboard.handle(call, result: result)
    }
  }

  private func registerOnDeviceML(_ messenger: FlutterBinaryMessenger) {
    method("io.github.stillemptynow.promax/translate", messenger) { call, result in
      ProMaxTranslation.handle(call, result: result)
    }
    method("io.github.stillemptynow.promax/sticker", messenger) { call, result in
      ProMaxSubjectLift.handle(call, result: result)
    }
  }

  private func registerCallKit(_ messenger: FlutterBinaryMessenger) {
    method("io.github.stillemptynow.promax/callkit", messenger) { call, result in
      ProMaxCallKit.shared.handle(call, result: result)
    }
    events("io.github.stillemptynow.promax/callkit_events", messenger) { sink in
      ProMaxCallKit.shared.attach(sink)
    }
  }

  private func registerCallPip(_ messenger: FlutterBinaryMessenger, view: UIView) {
    ProMaxCallPip.shared.parentView = view
    method("io.github.stillemptynow.promax/call_pip", messenger) { call, result in
      ProMaxCallPip.shared.handle(call, result: result)
    }
  }

  private func registerNativeGlass(_ messenger: FlutterBinaryMessenger) {
    if let registrar = registrar(forPlugin: "ProMaxNativeGlass") {
      ProMaxNativeGlass.register(with: registrar)
    }
    method(ProMaxNativeGlass.supportChannel, messenger) { call, result in
      ProMaxNativeGlass.handleSupport(call, result: result)
    }
  }

  private func registerNativeUi(_ messenger: FlutterBinaryMessenger) {
    if let registrar = registrar(forPlugin: "ProMaxNativeChatList") {
      ProMaxNativeUi.register(with: registrar)
    }
    method(ProMaxNativeUi.supportChannel, messenger) { call, result in
      ProMaxNativeUi.handleSupport(call, result: result)
    }
  }

  private func registerNotifications(_ messenger: FlutterBinaryMessenger) {
    method("io.github.stillemptynow.promax/notifications", messenger) { call, result in
      ProMaxNotifications.shared.handle(call, result: result)
    }
    events("io.github.stillemptynow.promax/notification_events", messenger) { sink in
      ProMaxNotifications.shared.attach(sink)
    }
  }
}
