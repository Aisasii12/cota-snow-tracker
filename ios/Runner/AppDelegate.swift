import CoreLocation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, CLLocationManagerDelegate {
  private struct IosResortBound {
    let id: String
    let name: String
    let minLat: Double
    let maxLat: Double
    let minLon: Double
    let maxLon: Double

    func contains(lat: Double, lon: Double, extraMarginDeg: Double = 0.0) -> Bool {
      return lat >= (minLat - extraMarginDeg) &&
        lat <= (maxLat + extraMarginDeg) &&
        lon >= (minLon - extraMarginDeg) &&
        lon <= (maxLon + extraMarginDeg)
    }
  }

  private var nativeChannel: FlutterMethodChannel?
  private var locationManager: CLLocationManager?
  private var coarseLocationManager: CLLocationManager?
  private var significantLocationManager: CLLocationManager?
  private var pendingLocationResult: FlutterResult?
  private var pendingSingleLocationResult: FlutterResult?
  private var pendingBackgroundPermResult: FlutterResult?
  private var pendingSingleTimeout: DispatchWorkItem?

  // Background friend-group config (only active while inside a resort 3D map)
  private var bgEnabled: Bool = false
  private var bgDbUrl: String = ""
  private var bgGroupCode: String = ""
  private var bgMemberId: String = ""
  private var bgMemberName: String = "Esquiador"
  private var bgColorHex: String = "#06B6D4"
  private var bgInResort: Bool = false
  private var bgIsResting: Bool = false
  private var bgResortBounds: [IosResortBound] = []
  private var bgLastUploadAt: Date?
  private var bgLastUploadLoc: CLLocation?
  private var bgStationaryAnchor: CLLocation?
  private var bgStationarySince: Date?
  private var bgOutsideStreak: Int = 0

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
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.4.12"
        result(version)
      case "hasLocationPermission":
        let mgr = self.locationManager ?? CLLocationManager()
        let status = mgr.authorizationStatus
        result(status == .authorizedWhenInUse || status == .authorizedAlways)
      case "hasBackgroundLocationPermission":
        let mgr = self.locationManager ?? CLLocationManager()
        result(mgr.authorizationStatus == .authorizedAlways)
      case "requestBackgroundLocationPermission":
        self.requestBackgroundLocationPermission(result: result)
      case "configureFriendBackgroundTracking":
        let args = call.arguments as? [String: Any] ?? [:]
        self.configureFriendBackgroundTracking(args: args)
        result(true)
      case "getSingleCoarseLocation":
        let args = call.arguments as? [String: Any]
        let reqPerm = (args?["requestPermission"] as? Bool) ?? false
        self.getSingleCoarseLocation(requestPermission: reqPerm, result: result)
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

  private func ensureLocationManager() -> CLLocationManager {
    if let existing = locationManager {
      return existing
    }
    let mgr = CLLocationManager()
    mgr.delegate = self
    mgr.desiredAccuracy = kCLLocationAccuracyBest
    mgr.distanceFilter = 4
    mgr.activityType = .otherNavigation
    mgr.pausesLocationUpdatesAutomatically = true
    locationManager = mgr
    return mgr
  }

  private func requestBackgroundLocationPermission(result: @escaping FlutterResult) {
    let manager = ensureLocationManager()
    let status = manager.authorizationStatus
    switch status {
    case .authorizedAlways:
      result(true)
    case .notDetermined, .authorizedWhenInUse:
      pendingBackgroundPermResult = result
      manager.requestAlwaysAuthorization()
    case .denied, .restricted:
      result(false)
    @unknown default:
      result(false)
    }
  }

  private func parseBoundsJson(_ raw: String) -> [IosResortBound] {
    guard let data = raw.data(using: .utf8),
          let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
      return []
    }
    var parsed: [IosResortBound] = []
    for item in arr {
      guard let id = item["id"] as? String, !id.isEmpty,
            let minLat = item["minLat"] as? Double,
            let maxLat = item["maxLat"] as? Double,
            let minLon = item["minLon"] as? Double,
            let maxLon = item["maxLon"] as? Double else {
        continue
      }
      let name = (item["name"] as? String) ?? id
      parsed.append(
        IosResortBound(id: id, name: name, minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
      )
    }
    return parsed
  }

  private func configureFriendBackgroundTracking(args: [String: Any]) {
    bgEnabled = (args["enabled"] as? Bool) ?? false
    bgDbUrl = ((args["dbUrl"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    bgGroupCode = ((args["groupCode"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    bgMemberId = ((args["memberId"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let rawName = ((args["memberName"] as? String) ?? "Esquiador").trimmingCharacters(in: .whitespacesAndNewlines)
    bgMemberName = rawName.isEmpty ? "Esquiador" : rawName
    let rawColor = ((args["colorHex"] as? String) ?? "#06B6D4").trimmingCharacters(in: .whitespacesAndNewlines)
    bgColorHex = rawColor.isEmpty ? "#06B6D4" : rawColor
    bgInResort = (args["inResort"] as? Bool) ?? false
    bgIsResting = (args["isRestingInResort"] as? Bool) ?? false
    if let boundsJson = args["resortBoundsJson"] as? String, !boundsJson.isEmpty {
      bgResortBounds = parseBoundsJson(boundsJson)
    }

    let mgr = ensureLocationManager()
    let status = mgr.authorizationStatus
    let canTrack = status == .authorizedWhenInUse || status == .authorizedAlways
    let canAlways = status == .authorizedAlways

    if !bgEnabled || bgDbUrl.isEmpty || bgGroupCode.isEmpty || !canTrack {
      mgr.allowsBackgroundLocationUpdates = false
      mgr.showsBackgroundLocationIndicator = false
      significantLocationManager?.stopMonitoringSignificantLocationChanges()
      return
    }

    if bgInResort {
      bgOutsideStreak = 0
      significantLocationManager?.stopMonitoringSignificantLocationChanges()
      mgr.allowsBackgroundLocationUpdates = true
      mgr.showsBackgroundLocationIndicator = true
      mgr.pausesLocationUpdatesAutomatically = true
      mgr.desiredAccuracy = bgIsResting ? kCLLocationAccuracyNearestTenMeters : kCLLocationAccuracyBest
      mgr.distanceFilter = bgIsResting ? 15 : 3
      mgr.startUpdatingLocation()
    } else {
      mgr.allowsBackgroundLocationUpdates = false
      mgr.showsBackgroundLocationIndicator = false
      if canAlways {
        let sigMgr = significantLocationManager ?? CLLocationManager()
        sigMgr.delegate = self
        significantLocationManager = sigMgr
        sigMgr.startMonitoringSignificantLocationChanges()
      }
    }
  }

  private func startLocationUpdates(result: @escaping FlutterResult) {
    let manager = ensureLocationManager()
    manager.desiredAccuracy = kCLLocationAccuracyBest
    manager.distanceFilter = 4

    let status = manager.authorizationStatus
    switch status {
    case .authorizedWhenInUse, .authorizedAlways:
      if bgEnabled && bgInResort {
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
      }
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
    if let mgr = locationManager {
      mgr.stopUpdatingLocation()
      mgr.allowsBackgroundLocationUpdates = false
      mgr.showsBackgroundLocationIndicator = false
    }
    pendingLocationResult = nil
  }

  private func getSingleCoarseLocation(requestPermission: Bool, result: @escaping FlutterResult) {
    let manager = coarseLocationManager ?? CLLocationManager()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    coarseLocationManager = manager

    let status = manager.authorizationStatus
    switch status {
    case .authorizedWhenInUse, .authorizedAlways:
      if let cached = manager.location, abs(cached.timestamp.timeIntervalSinceNow) < 600 {
        result(self.locationToPayload(cached))
        return
      }
      self.startOneShotCoarseRequest(manager: manager, result: result)
    case .notDetermined:
      if !requestPermission {
        result(nil)
        return
      }
      pendingSingleLocationResult = result
      manager.requestWhenInUseAuthorization()
    case .denied, .restricted:
      result(nil)
    @unknown default:
      result(nil)
    }
  }

  private func startOneShotCoarseRequest(manager: CLLocationManager, result: @escaping FlutterResult) {
    pendingSingleTimeout?.cancel()
    pendingSingleLocationResult = result
    let timeout = DispatchWorkItem { [weak self] in
      guard let self = self, let pending = self.pendingSingleLocationResult else { return }
      self.pendingSingleLocationResult = nil
      pending(nil)
    }
    pendingSingleTimeout = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 6.0, execute: timeout)
    manager.requestLocation()
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    let status = manager.authorizationStatus
    if let pendingBg = pendingBackgroundPermResult {
      if status != .notDetermined {
        pendingBackgroundPermResult = nil
        pendingBg(status == .authorizedAlways)
      }
    }
    if let pending = pendingLocationResult {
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
    if manager === coarseLocationManager, let pendingSingle = pendingSingleLocationResult {
      switch status {
      case .authorizedWhenInUse, .authorizedAlways:
        startOneShotCoarseRequest(manager: manager, result: pendingSingle)
      case .denied, .restricted:
        pendingSingleLocationResult = nil
        pendingSingle(nil)
      default:
        break
      }
    }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let loc = locations.last else { return }
    if manager === coarseLocationManager {
      pendingSingleTimeout?.cancel()
      pendingSingleTimeout = nil
      if let pending = pendingSingleLocationResult {
        pendingSingleLocationResult = nil
        pending(locationToPayload(loc))
      }
      return
    }

    if manager === significantLocationManager {
      handleSignificantLocationWake(loc)
      return
    }

    emitLocation(loc)

    // Si el móvil está bloqueado o la app en segundo plano, subimos directamente a Firebase
    if bgEnabled && UIApplication.shared.applicationState != .active {
      handleBackgroundLocationUpload(loc)
    }
  }

  private func handleSignificantLocationWake(_ loc: CLLocation) {
    guard bgEnabled, !bgDbUrl.isEmpty, !bgGroupCode.isEmpty else { return }
    let hour = Calendar.current.component(.hour, from: Date())
    if hour >= 20 || hour < 7 { return }
    let lat = loc.coordinate.latitude
    let lon = loc.coordinate.longitude
    if let matched = bgResortBounds.first(where: { $0.contains(lat: lat, lon: lon) }) {
      bgInResort = true
      bgOutsideStreak = 0
      let mgr = ensureLocationManager()
      mgr.allowsBackgroundLocationUpdates = true
      mgr.showsBackgroundLocationIndicator = true
      mgr.startUpdatingLocation()
      uploadLocationToFirebase(loc: loc, resortId: matched.id, resortName: matched.name)
    }
  }

  private func handleBackgroundLocationUpload(_ loc: CLLocation) {
    guard bgEnabled, !bgDbUrl.isEmpty, !bgGroupCode.isEmpty else { return }
    let hour = Calendar.current.component(.hour, from: Date())
    let lat = loc.coordinate.latitude
    let lon = loc.coordinate.longitude

    let matched = bgResortBounds.first(where: { $0.contains(lat: lat, lon: lon, extraMarginDeg: 0.0032) })
    if matched == nil || hour >= 20 || hour < 7 {
      bgOutsideStreak += 1
      if bgOutsideStreak >= 3 || hour >= 20 || hour < 7 {
        bgInResort = false
        stopLocationUpdates()
        if (locationManager?.authorizationStatus == .authorizedAlways) {
          let sigMgr = significantLocationManager ?? CLLocationManager()
          sigMgr.delegate = self
          significantLocationManager = sigMgr
          sigMgr.startMonitoringSignificantLocationChanges()
        }
      }
      return
    }

    bgOutsideStreak = 0
    let now = Date()

    // Modo ahorro cafetería / parado (>= 4 min en < 20 m): GPS relajado y latido cada 90 s
    var stillSec: TimeInterval = 0
    if let anchor = bgStationaryAnchor, let since = bgStationarySince {
      if loc.distance(from: anchor) >= 20.0 {
        bgStationaryAnchor = loc
        bgStationarySince = now
        bgIsResting = false
        stillSec = 0
      } else {
        stillSec = now.timeIntervalSince(since)
      }
    } else {
      bgStationaryAnchor = loc
      bgStationarySince = now
    }

    let nextResting = bgIsResting || stillSec >= 240.0
    if let mgr = locationManager {
      let targetFilter: CLLocationDistance = nextResting ? 15 : 3
      if mgr.distanceFilter != targetFilter {
        mgr.desiredAccuracy = nextResting ? kCLLocationAccuracyNearestTenMeters : kCLLocationAccuracyBest
        mgr.distanceFilter = targetFilter
      }
    }

    let elapsed = bgLastUploadAt != nil ? now.timeIntervalSince(bgLastUploadAt!) : 999.0
    let movedM = bgLastUploadLoc != nil ? loc.distance(from: bgLastUploadLoc!) : 999.0
    let requiredSec: TimeInterval
    if nextResting {
      requiredSec = movedM >= 20.0 ? 3.0 : 90.0
    } else if movedM >= 5.0 {
      requiredSec = 3.0
    } else {
      requiredSec = 30.0
    }
    guard bgLastUploadAt == nil || elapsed >= requiredSec, let resort = matched else { return }

    bgLastUploadAt = now
    bgLastUploadLoc = loc
    uploadLocationToFirebase(loc: loc, resortId: resort.id, resortName: resort.name)
  }

  private func uploadLocationToFirebase(loc: CLLocation, resortId: String, resortName: String) {
    let cleanBase = bgDbUrl.hasSuffix("/") ? String(bgDbUrl.dropLast()) : bgDbUrl
    guard let url = URL(string: "\(cleanBase)/groups/\(bgGroupCode)/members/\(bgMemberId).json") else {
      return
    }
    var body: [String: Any] = [
      "name": bgMemberName,
      "colorHex": bgColorHex,
      "lat": loc.coordinate.latitude,
      "lon": loc.coordinate.longitude,
      "accuracyM": max(loc.horizontalAccuracy, 0),
      "resortId": resortId,
      "resortName": resortName,
      "updatedAtMs": Int64(Date().timeIntervalSince1970 * 1000.0)
    ]
    if loc.verticalAccuracy >= 0 {
      body["altitudeM"] = loc.altitude
    }
    guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("PATCH", forHTTPHeaderField: "X-HTTP-Method-Override")
    req.httpBody = data
    req.timeoutInterval = 8
    URLSession.shared.dataTask(with: req).resume()
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    if manager === coarseLocationManager {
      pendingSingleTimeout?.cancel()
      pendingSingleTimeout = nil
      if let pending = pendingSingleLocationResult {
        pendingSingleLocationResult = nil
        pending(nil)
      }
      return
    }
    DispatchQueue.main.async {
      self.nativeChannel?.invokeMethod("onLocationError", arguments: "ERROR")
    }
  }

  private func locationToPayload(_ loc: CLLocation) -> [String: Any] {
    var payload: [String: Any] = [
      "lat": loc.coordinate.latitude,
      "lon": loc.coordinate.longitude,
      "accuracy": max(loc.horizontalAccuracy, 0),
      "speedKmh": max(loc.speed, 0) * 3.6
    ]
    if loc.verticalAccuracy >= 0 {
      payload["altitude"] = loc.altitude
    }
    return payload
  }

  private func emitLocation(_ loc: CLLocation) {
    let payload = locationToPayload(loc)
    DispatchQueue.main.async {
      self.nativeChannel?.invokeMethod("onLocationUpdate", arguments: payload)
    }
  }
}
