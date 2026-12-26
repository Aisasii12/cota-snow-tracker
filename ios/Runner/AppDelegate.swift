import BackgroundTasks
import CoreLocation
import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, CLLocationManagerDelegate, URLSessionDownloadDelegate {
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

  private static let bgRefreshTaskId = "com.cota.snow.refresh"

  private var nativeChannel: FlutterMethodChannel?
  private var locationManager: CLLocationManager?
  private var coarseLocationManager: CLLocationManager?
  private var significantLocationManager: CLLocationManager?
  private var pendingLocationResult: FlutterResult?
  private var pendingSingleLocationResult: FlutterResult?
  private var pendingBackgroundPermResult: FlutterResult?
  private var pendingSingleTimeout: DispatchWorkItem?
  private var ipaDownloadSession: URLSession?
  private var ipaDownloadTask: URLSessionDownloadTask?
  private var pendingIpaResult: FlutterResult?
  private var pendingIpaFileName: String = "cota-ios.ipa"
  private var lastIpaProgressEmitAt: TimeInterval = 0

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
    BGTaskScheduler.shared.register(
      forTaskWithIdentifier: Self.bgRefreshTaskId,
      using: nil
    ) { [weak self] task in
      guard let refreshTask = task as? BGAppRefreshTask else {
        task.setTaskCompleted(success: false)
        return
      }
      self?.handleBackgroundUpdateRefresh(task: refreshTask)
    }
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
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.4.14"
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
      case "downloadAndShareIpa":
        guard
          let args = call.arguments as? [String: Any],
          let urlStr = args["url"] as? String,
          !urlStr.isEmpty
        else {
          result(FlutterError(code: "INVALID_URL", message: "Enlace del archivo .ipa no válido", details: nil))
          return
        }
        let fileName = (args["fileName"] as? String) ?? "cota-ios.ipa"
        let token = (args["token"] as? String) ?? ""
        self.downloadAndShareIpa(urlString: urlStr, fileName: fileName, token: token, result: result)
      case "scheduleBackgroundSync":
        let args = call.arguments as? [String: Any] ?? [:]
        self.configureBackgroundUpdateSync(args: args)
        result(true)
      case "vibrate":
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

  // MARK: - iOS Easy Updates (.ipa Download + Share Sheet & Background Update Checks)

  private func downloadAndShareIpa(
    urlString: String,
    fileName: String,
    token: String,
    result: @escaping FlutterResult
  ) {
    guard let url = URL(string: urlString) else {
      result(FlutterError(code: "INVALID_URL", message: "URL de descarga no válida", details: nil))
      return
    }

    ipaDownloadTask?.cancel()
    ipaDownloadSession?.invalidateAndCancel()
    ipaDownloadTask = nil
    ipaDownloadSession = nil
    if let oldPending = pendingIpaResult {
      pendingIpaResult = nil
      oldPending(FlutterError(code: "CANCELLED", message: "Descarga anterior cancelada", details: nil))
    }

    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
    let sanitized = String(fileName.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    pendingIpaFileName = sanitized.lowercased().hasSuffix(".ipa") ? sanitized : "\(sanitized).ipa"
    pendingIpaResult = result
    lastIpaProgressEmitAt = 0

    var req = URLRequest(url: url)
    req.timeoutInterval = 180
    req.setValue("COTA-Snow-App/1.4.14", forHTTPHeaderField: "User-Agent")
    if url.host?.contains("api.github.com") == true {
      req.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
    }
    let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
    if !cleanToken.isEmpty {
      req.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")
    }

    let config = URLSessionConfiguration.default
    config.waitsForConnectivity = true
    let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    ipaDownloadSession = session
    let task = session.downloadTask(with: req)
    ipaDownloadTask = task
    task.resume()
  }

  func urlSession(
    _ session: URLSession,
    downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64,
    totalBytesExpectedToWrite: Int64
  ) {
    guard session === self.ipaDownloadSession, totalBytesExpectedToWrite > 0 else { return }
    let now = Date().timeIntervalSince1970
    let pct = min(0.99, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    if now - lastIpaProgressEmitAt >= 0.12 || pct >= 0.99 {
      lastIpaProgressEmitAt = now
      DispatchQueue.main.async {
        self.nativeChannel?.invokeMethod("onUpdateProgress", arguments: pct)
      }
    }
  }

  func urlSession(
    _ session: URLSession,
    downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    guard session === self.ipaDownloadSession else { return }
    if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      let code = http.statusCode
      DispatchQueue.main.async {
        self.resolvePendingIpa(
          FlutterError(code: "HTTP_\(code)", message: "Error al descargar .ipa (HTTP \(code))", details: nil)
        )
      }
      return
    }

    let fm = FileManager.default
    let tempDir = fm.temporaryDirectory
    if let existing = try? fm.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil) {
      for item in existing where item.pathExtension.lowercased() == "ipa" {
        try? fm.removeItem(at: item)
      }
    }

    let destUrl = tempDir.appendingPathComponent(pendingIpaFileName)
    do {
      if fm.fileExists(atPath: destUrl.path) {
        try fm.removeItem(at: destUrl)
      }
      try fm.moveItem(at: location, to: destUrl)
    } catch {
      DispatchQueue.main.async {
        self.resolvePendingIpa(
          FlutterError(code: "IO_ERROR", message: error.localizedDescription, details: nil)
        )
      }
      return
    }

    DispatchQueue.main.async {
      self.nativeChannel?.invokeMethod("onUpdateProgress", arguments: 1.0)
      let activityVC = UIActivityViewController(activityItems: [destUrl], applicationActivities: nil)
      guard let rootVC = self.topViewController() else {
        self.resolvePendingIpa(
          FlutterError(code: "NO_VIEW", message: "No se encontró ventana activa para compartir el .ipa", details: nil)
        )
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
        self.resolvePendingIpa(true)
      }
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    session.finishTasksAndInvalidate()
    let isCurrent = (session === self.ipaDownloadSession)
    if isCurrent, let err = error {
      DispatchQueue.main.async {
        self.resolvePendingIpa(
          FlutterError(code: "DOWNLOAD_ERROR", message: err.localizedDescription, details: nil)
        )
      }
    }
    DispatchQueue.main.async {
      if self.ipaDownloadSession === session {
        self.ipaDownloadSession = nil
        self.ipaDownloadTask = nil
      }
    }
  }

  private func resolvePendingIpa(_ value: Any?) {
    guard let pending = pendingIpaResult else { return }
    pendingIpaResult = nil
    pending(value)
  }

  private func configureBackgroundUpdateSync(args: [String: Any]) {
    let enabled = (args["enabled"] as? Bool) ?? false
    let autoUpdates = (args["autoCheckUpdates"] as? Bool) ?? true
    let repo = ((args["githubRepo"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let token = ((args["githubToken"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

    let defaults = UserDefaults.standard
    defaults.set(enabled, forKey: "cota_ios_bg_enabled")
    defaults.set(autoUpdates, forKey: "cota_ios_bg_auto_updates")
    if !repo.isEmpty {
      defaults.set(repo, forKey: "cota_ios_bg_repo")
    }
    defaults.set(token, forKey: "cota_ios_bg_token")

    if enabled && autoUpdates {
      scheduleNextBackgroundRefresh()
    } else {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.bgRefreshTaskId)
    }
  }

  private func scheduleNextBackgroundRefresh() {
    let req = BGAppRefreshTaskRequest(identifier: Self.bgRefreshTaskId)
    req.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 3600)
    do {
      try BGTaskScheduler.shared.submit(req)
    } catch {}
  }

  private func isVersion(_ latest: String, newerThan current: String) -> Bool {
    func parseParts(_ raw: String) -> [Int] {
      let cleaned = raw
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
        .split(separator: "+").first.map(String.init)?
        .split(separator: "-").first.map(String.init) ?? ""
      return cleaned.split(separator: ".").map { Int($0) ?? 0 }
    }
    let lParts = parseParts(latest)
    let cParts = parseParts(current)
    let count = max(lParts.count, cParts.count)
    for i in 0..<count {
      let lv = i < lParts.count ? lParts[i] : 0
      let cv = i < cParts.count ? cParts[i] : 0
      if lv > cv { return true }
      if lv < cv { return false }
    }
    return false
  }

  private func handleBackgroundUpdateRefresh(task: BGAppRefreshTask) {
    let defaults = UserDefaults.standard
    let enabled = defaults.bool(forKey: "cota_ios_bg_enabled")
    let autoUpdates = defaults.object(forKey: "cota_ios_bg_auto_updates") as? Bool ?? true
    guard enabled && autoUpdates else {
      task.setTaskCompleted(success: true)
      return
    }

    scheduleNextBackgroundRefresh()

    let repo = (defaults.string(forKey: "cota_ios_bg_repo") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let slug = repo.isEmpty ? "Aisasii12/cota-snow-tracker" : repo
    let token = (defaults.string(forKey: "cota_ios_bg_token") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.4.14"

    guard let url = URL(string: "https://api.github.com/repos/\(slug)/releases/latest") else {
      task.setTaskCompleted(success: false)
      return
    }

    var req = URLRequest(url: url)
    req.timeoutInterval = 12
    req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    req.setValue("COTA-Snow-App/\(currentVersion)", forHTTPHeaderField: "User-Agent")
    if !token.isEmpty {
      req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    }

    let dataTask = URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
      guard let self = self,
            error == nil,
            let http = response as? HTTPURLResponse,
            http.statusCode == 200,
            let data = data,
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        task.setTaskCompleted(success: false)
        return
      }

      let tagName = ((json["tag_name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let assets = (json["assets"] as? [[String: Any]]) ?? []
      let hasIpa = assets.contains { item in
        ((item["name"] as? String) ?? "").lowercased().hasSuffix(".ipa")
      }

      guard !tagName.isEmpty, hasIpa, self.isVersion(tagName, newerThan: currentVersion) else {
        task.setTaskCompleted(success: true)
        return
      }

      let lastNotified = defaults.string(forKey: "cota_ios_last_notified_tag") ?? ""
      if lastNotified == tagName {
        task.setTaskCompleted(success: true)
        return
      }

      defaults.set(tagName, forKey: "cota_ios_last_notified_tag")
      let cleanVer = tagName.replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
      let content = UNMutableNotificationContent()
      content.title = "Nueva versión de COTA (v\(cleanVer))"
      content.body = "Abre COTA para actualizar en 1 toque con SideStore o AltStore."
      content.sound = .default

      let notifReq = UNNotificationRequest(
        identifier: "cota_ios_update_\(tagName)",
        content: content,
        trigger: nil
      )
      UNUserNotificationCenter.current().add(notifReq) { _ in
        task.setTaskCompleted(success: true)
      }
    }

    task.expirationHandler = {
      dataTask.cancel()
    }
    dataTask.resume()
  }
}
