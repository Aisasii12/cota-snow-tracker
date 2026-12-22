import CoreLocation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, CLLocationManagerDelegate {
  private var nativeChannel: FlutterMethodChannel?
  private var locationManager: CLLocationManager?
  private var pendingLocationResult: FlutterResult?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let channel = FlutterMethodChannel(
      name: "com.cota.snow/native",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    nativeChannel = channel

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "UNAVAILABLE", message: "AppDelegate released", details: nil))
        return
      }
      switch call.method {
      case "getAppVersion":
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.3.12"
        result(version)
      case "getStorageDir":
        if let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
          try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
          result(dir.path)
        } else {
          result(NSTemporaryDirectory())
        }
      case "shareImage":
        guard
          let args = call.arguments as? [String: Any],
          let typedBytes = args["bytes"] as? FlutterStandardTypedData
        else {
          result(FlutterError(code: "INVALID_IMAGE", message: "Imagen vacía", details: nil))
          return
        }
        let fileName = (args["fileName"] as? String) ?? "cota-parte.png"
        let caption = (args["caption"] as? String) ?? ""
        self.shareImage(data: typedBytes.data, fileName: fileName, caption: caption, result: result)
      case "startLocationUpdates":
        self.startLocationUpdates(result: result)
      case "stopLocationUpdates":
        self.stopLocationUpdates()
        result(true)
      case "vibrate", "scheduleBackgroundSync":
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func shareImage(
    data: Data,
    fileName: String,
    caption: String,
    result: @escaping FlutterResult
  ) {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
    let safeName = String(fileName.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    let tempUrl = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
    do {
      try data.write(to: tempUrl, options: .atomic)
    } catch {
      result(FlutterError(code: "SHARE_ERROR", message: error.localizedDescription, details: nil))
      return
    }

    DispatchQueue.main.async {
      var items: [Any] = [tempUrl]
      if !caption.isEmpty {
        items.append(caption)
      }
      let activityVC = UIActivityViewController(activityItems: items, applicationActivities: nil)
      guard let rootVC = self.topViewController() else {
        result(FlutterError(code: "SHARE_ERROR", message: "No se encontró ventana activa", details: nil))
        return
      }
      if let popover = activityVC.popoverPresentationController {
        popover.sourceView = rootVC.view
        popover.sourceRect = CGRect(
          x: rootVC.view.bounds.midX,
          y: rootVC.view.bounds.midY,
          width: 1,
          height: 1
        )
        popover.permittedArrowDirections = []
      }
      rootVC.present(activityVC, animated: true) {
        result(true)
      }
    }
  }

  private func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let keyWindow = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
    var top = keyWindow?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }

  private func startLocationUpdates(result: @escaping FlutterResult) {
    let manager = locationManager ?? CLLocationManager()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyBest
    manager.distanceFilter = 5
    locationManager = manager

    let status = manager.authorizationStatus
    switch status {
    case .authorizedWhenInUse, .authorizedAlways:
      manager.startUpdatingLocation()
      if let loc = manager.location {
        emitLocation(loc)
      }
      result(true)
    case .notDetermined:
      pendingLocationResult = result
      manager.requestWhenInUseAuthorization()
    case .denied, .restricted:
      result(false)
      nativeChannel?.invokeMethod("onLocationError", arguments: "PERMISSION_DENIED")
    @unknown default:
      result(false)
    }
  }

  private func stopLocationUpdates() {
    locationManager?.stopUpdatingLocation()
    pendingLocationResult = nil
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    let status = manager.authorizationStatus
    guard let pending = pendingLocationResult else { return }
    switch status {
    case .authorizedWhenInUse, .authorizedAlways:
      pendingLocationResult = nil
      manager.startUpdatingLocation()
      if let loc = manager.location {
        emitLocation(loc)
      }
      pending(true)
    case .denied, .restricted:
      pendingLocationResult = nil
      pending(false)
      nativeChannel?.invokeMethod("onLocationError", arguments: "PERMISSION_DENIED")
    default:
      break
    }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let loc = locations.last else { return }
    emitLocation(loc)
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    DispatchQueue.main.async {
      self.nativeChannel?.invokeMethod("onLocationError", arguments: "ERROR")
    }
  }

  private func emitLocation(_ loc: CLLocation) {
    var payload: [String: Any] = [
      "lat": loc.coordinate.latitude,
      "lon": loc.coordinate.longitude,
      "accuracy": max(loc.horizontalAccuracy, 0),
      "speedKmh": max(loc.speed, 0) * 3.6
    ]
    if loc.verticalAccuracy >= 0 {
      payload["altitude"] = loc.altitude
    }
    DispatchQueue.main.async {
      self.nativeChannel?.invokeMethod("onLocationUpdate", arguments: payload)
    }
  }
}
