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

    var centerLat: Double { (minLat + maxLat) / 2.0 }
    var centerLon: Double { (minLon + maxLon) / 2.0 }

    var geofenceRadiusM: CLLocationDistance {
      let c = CLLocation(latitude: centerLat, longitude: centerLon)
      let corner = CLLocation(latitude: maxLat, longitude: maxLon)
      let halfDiag = c.distance(from: corner)
      return min(5000.0, max(1200.0, halfDiag + 350.0))
    }

    func distanceMeters(to loc: CLLocation) -> CLLocationDistance {
      let cLat = min(maxLat, max(minLat, loc.coordinate.latitude))
      let cLon = min(maxLon, max(minLon, loc.coordinate.longitude))
      if cLat == loc.coordinate.latitude && cLon == loc.coordinate.longitude {
        return 0.0
      }
      return loc.distance(from: CLLocation(latitude: cLat, longitude: cLon))
    }

    func contains(lat: Double, lon: Double, extraMarginDeg: Double = 0.0) -> Bool {
      return lat >= (minLat - extraMarginDeg) &&
        lat <= (maxLat + extraMarginDeg) &&
        lon >= (minLon - extraMarginDeg) &&
        lon <= (maxLon + extraMarginDeg)
    }

    func containsApproach(loc: CLLocation) -> Bool {
      return distanceMeters(to: loc) <= (geofenceRadiusM + 350.0)
    }
  }

  private static let bgRefreshTaskId = "com.cota.snow.refresh"
  private static let bgCfgDefaultsKey = "cota_ios_friend_bg_cfg_v1"
  private static let bgBoundsDefaultsKey = "cota_ios_friend_bounds_v1"
  private static let motionWakeRegionId = "cota_motion_wake"
  private static let resortRegionPrefix = "cota_resort_"
  private static let inMapMarginDeg: Double = 0.0045 // ~500 m alrededor del plano 3D (parking/base/pistas)

  private var nativeChannel: FlutterMethodChannel?
  private var locationManager: CLLocationManager?
  private var coarseLocationManager: CLLocationManager?
  private var monitorLocationManager: CLLocationManager?
  private var pendingLocationResult: FlutterResult?
  private var pendingSingleLocationResult: FlutterResult?
  private var pendingBackgroundPermResult: FlutterResult?
  private var pendingSingleTimeout: DispatchWorkItem?
  private var ipaDownloadSession: URLSession?
  private var ipaDownloadTask: URLSessionDownloadTask?
  private var pendingIpaResult: FlutterResult?
  private var pendingIpaFileName: String = "cota-ios.ipa"
  private var lastIpaProgressEmitAt: TimeInterval = 0

  // Background friend-group config (persisted in UserDefaults so iOS background relaunches work)
  private var bgEnabled: Bool = false
  private var bgDbUrl: String = ""
  private var bgGroupCode: String = ""
  private var bgMemberId: String = ""
  private var bgMemberName: String = "Esquiador"
  private var bgColorHex: String = "#06B6D4"
  private var bgInResort: Bool = false
  private var bgInApproachZone: Bool = false
  private var bgIsResting: Bool = false
  private var bgCurrentResortId: String = ""
  private var bgCurrentResortName: String = ""
  private var bgResortBounds: [IosResortBound] = []
  private var bgLastUploadAt: Date?
  private var bgLastUploadLoc: CLLocation?
  private var bgUploadInFlight: Bool = false
  private var bgLastFailedUploadAt: Date?
  private var bgLastMotionWakeAnchor: CLLocation?
  private var bgLastMotionWakeAt: Date?
  private var bgStationaryAnchor: CLLocation?
  private var bgStationarySince: Date?
  private var bgOutsideStreak: Int = 0
  private var bgHeartbeatTimer: DispatchSourceTimer?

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

    // Restaura la configuración del grupo de amigos antes de que CoreLocation entregue
    // eventos de geofence, visitas o ubicación tras relanzar la app en segundo plano.
    restoreFriendBackgroundState()
    let launchedForLocation = launchOptions?[.location] != nil
    if bgEnabled && !bgDbUrl.isEmpty && !bgGroupCode.isEmpty {
      let mon = ensureMonitorLocationManager()
      let status = mon.authorizationStatus
      if status == .authorizedAlways {
        refreshResortGeofences(near: mon.location, requestStates: true)
        mon.startMonitoringVisits()
      }
      if (bgInResort || bgInApproachZone || launchedForLocation) && !isOvernightNow() &&
          (status == .authorizedAlways || status == .authorizedWhenInUse) {
        if bgInResort {
          startInResortTracking(resting: bgIsResting)
          if let loc = locationManager?.location ?? mon.location,
             abs(loc.timestamp.timeIntervalSinceNow) < 180 {
            handleBackgroundLocationUpload(loc)
          }
        } else if let loc = mon.location, abs(loc.timestamp.timeIntervalSinceNow) < 300 {
          handleBackgroundWakeLocation(loc)
        } else if bgInApproachZone || launchedForLocation {
          startApproachZoneWatch()
        }
      }
    }

    // Observa paso a segundo plano de forma compatible con UIScene (SceneDelegate) y legacy AppDelegate
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleAppDidEnterBackgroundNotification),
      name: UIApplication.didEnterBackgroundNotification,
      object: nil
    )

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  @objc private func handleAppDidEnterBackgroundNotification() {
    guard bgEnabled, !bgDbUrl.isEmpty, !bgGroupCode.isEmpty else { return }
    let mgr = ensureLocationManager()
    let status = mgr.authorizationStatus
    guard status == .authorizedWhenInUse || status == .authorizedAlways else { return }

    if bgInResort && !isOvernightNow() {
      // Asegura que CoreLocation mantenga la sesión viva en segundo plano sin distancia mínima
      // que congele los callbacks al estar en cola de remonte o cafetería.
      mgr.allowsBackgroundLocationUpdates = true
      mgr.showsBackgroundLocationIndicator = true
      mgr.pausesLocationUpdatesAutomatically = false
      applyInResortAccuracy(resting: bgIsResting)
      mgr.startUpdatingLocation()
      startBackgroundHeartbeatTimer()
      if let loc = bgLastUploadLoc ?? mgr.location {
        armMotionWakeGeofence(around: loc)
      }
    } else if bgInApproachZone && !isOvernightNow() {
      startApproachZoneWatch()
    } else if status == .authorizedAlways {
      let mon = ensureMonitorLocationManager()
      refreshResortGeofences(near: mgr.location ?? mon.location, requestStates: true)
      mon.startMonitoringSignificantLocationChanges()
      mon.startMonitoringVisits()
    }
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
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.4.17"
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
    mgr.pausesLocationUpdatesAutomatically = false
    locationManager = mgr
    return mgr
  }

  private func ensureMonitorLocationManager() -> CLLocationManager {
    if let existing = monitorLocationManager {
      return existing
    }
    let mgr = CLLocationManager()
    mgr.delegate = self
    mgr.desiredAccuracy = kCLLocationAccuracyHundredMeters
    monitorLocationManager = mgr
    return mgr
  }

  private func isOvernightNow() -> Bool {
    let hour = Calendar.current.component(.hour, from: Date())
    return hour >= 22 || hour < 7
  }

  private func isAfterLiftsCloseNow() -> Bool {
    let hour = Calendar.current.component(.hour, from: Date())
    return hour >= 19 || hour < 7
  }

  private func saveFriendBackgroundState(boundsJson: String? = nil) {
    let defaults = UserDefaults.standard
    let payload: [String: Any] = [
      "enabled": bgEnabled,
      "dbUrl": bgDbUrl,
      "groupCode": bgGroupCode,
      "memberId": bgMemberId,
      "memberName": bgMemberName,
      "colorHex": bgColorHex,
      "inResort": bgInResort,
      "inApproachZone": bgInApproachZone,
      "isResting": bgIsResting,
      "currentResortId": bgCurrentResortId,
      "currentResortName": bgCurrentResortName
    ]
    defaults.set(payload, forKey: Self.bgCfgDefaultsKey)
    if let raw = boundsJson, !raw.isEmpty {
      defaults.set(raw, forKey: Self.bgBoundsDefaultsKey)
    }
  }

  private func restoreFriendBackgroundState() {
    let defaults = UserDefaults.standard
    if let cfg = defaults.dictionary(forKey: Self.bgCfgDefaultsKey) {
      bgEnabled = (cfg["enabled"] as? Bool) ?? false
      bgDbUrl = (cfg["dbUrl"] as? String) ?? ""
      bgGroupCode = (cfg["groupCode"] as? String) ?? ""
      bgMemberId = (cfg["memberId"] as? String) ?? ""
      let name = (cfg["memberName"] as? String) ?? "Esquiador"
      bgMemberName = name.isEmpty ? "Esquiador" : name
      let color = (cfg["colorHex"] as? String) ?? "#06B6D4"
      bgColorHex = color.isEmpty ? "#06B6D4" : color
      bgInResort = (cfg["inResort"] as? Bool) ?? false
      bgInApproachZone = (cfg["inApproachZone"] as? Bool) ?? false
      bgIsResting = (cfg["isResting"] as? Bool) ?? false
      bgCurrentResortId = (cfg["currentResortId"] as? String) ?? ""
      bgCurrentResortName = (cfg["currentResortName"] as? String) ?? ""
    }
    if let rawBounds = defaults.string(forKey: Self.bgBoundsDefaultsKey), !rawBounds.isEmpty {
      bgResortBounds = parseBoundsJson(rawBounds)
    }
  }

  private func requestBackgroundLocationPermission(result: @escaping FlutterResult) {
    let manager = ensureLocationManager()
    let status = manager.authorizationStatus
    let defaults = UserDefaults.standard
    let alreadyRequestedAlways = defaults.bool(forKey: "cota_ios_requested_always")
    switch status {
    case .authorizedAlways:
      result(true)
    case .notDetermined:
      defaults.set(true, forKey: "cota_ios_requested_always")
      pendingBackgroundPermResult = result
      manager.requestAlwaysAuthorization()
    case .authorizedWhenInUse:
      if !alreadyRequestedAlways {
        defaults.set(true, forKey: "cota_ios_requested_always")
        pendingBackgroundPermResult = result
        manager.requestAlwaysAuthorization()
      } else {
        // iOS solo muestra el diálogo de "Cambiar a Siempre" una vez; abre Ajustes directo
        if let settingsUrl = URL(string: UIApplication.openSettingsURLString) {
          DispatchQueue.main.async {
            UIApplication.shared.open(settingsUrl, options: [:], completionHandler: nil)
          }
        }
        result(false)
      }
    case .denied, .restricted:
      if let settingsUrl = URL(string: UIApplication.openSettingsURLString) {
        DispatchQueue.main.async {
          UIApplication.shared.open(settingsUrl, options: [:], completionHandler: nil)
        }
      }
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

  private func refreshResortGeofences(near referenceLoc: CLLocation?, requestStates: Bool = false) {
    guard bgEnabled, !bgResortBounds.isEmpty,
          CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else {
      return
    }
    let mon = ensureMonitorLocationManager()
    guard mon.authorizationStatus == .authorizedAlways else { return }

    // iOS permite hasta 20 geofences simultáneos: reservamos 18 para las estaciones más cercanas
    // (0% consumo GPS; despierta la app incluso si se deslizó para cerrarla) y 1 para cota_motion_wake.
    let sorted: [IosResortBound]
    if let loc = referenceLoc {
      sorted = bgResortBounds.sorted { $0.distanceMeters(to: loc) < $1.distanceMeters(to: loc) }
    } else {
      sorted = bgResortBounds
    }
    let chosen = Array(sorted.prefix(18))
    let desiredIds = Set(chosen.map { "\(Self.resortRegionPrefix)\($0.id)" })

    var existingRegionsById: [String: CLRegion] = [:]
    for region in mon.monitoredRegions where region.identifier.hasPrefix(Self.resortRegionPrefix) {
      if desiredIds.contains(region.identifier) {
        existingRegionsById[region.identifier] = region
      } else {
        mon.stopMonitoring(for: region)
      }
    }

    for r in chosen {
      let regionId = "\(Self.resortRegionPrefix)\(r.id)"
      if let existing = existingRegionsById[regionId] {
        if requestStates && !bgInResort {
          mon.requestState(for: existing)
        }
        continue
      }
      let region = CLCircularRegion(
        center: CLLocationCoordinate2D(latitude: r.centerLat, longitude: r.centerLon),
        radius: r.geofenceRadiusM,
        identifier: regionId
      )
      region.notifyOnEntry = true
      region.notifyOnExit = true
      mon.startMonitoring(for: region)
      // requestState detecta de inmediato si el iPhone YA está dentro de la estación sin esperar a cruzar el borde
      mon.requestState(for: region)
    }
  }

  private func armMotionWakeGeofence(around loc: CLLocation, force: Bool = false) {
    guard bgEnabled,
          CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else {
      return
    }
    let mon = ensureMonitorLocationManager()
    guard mon.authorizationStatus == .authorizedAlways else { return }

    let now = Date()
    if !force,
       let prevAnchor = bgLastMotionWakeAnchor,
       let prevAt = bgLastMotionWakeAt,
       loc.distance(from: prevAnchor) < 120.0,
       now.timeIntervalSince(prevAt) < 60.0 {
      return
    }

    for region in mon.monitoredRegions where region.identifier == Self.motionWakeRegionId {
      mon.stopMonitoring(for: region)
    }
    let wakeRegion = CLCircularRegion(
      center: loc.coordinate,
      radius: 80.0,
      identifier: Self.motionWakeRegionId
    )
    wakeRegion.notifyOnEntry = false
    wakeRegion.notifyOnExit = true
    mon.startMonitoring(for: wakeRegion)
    bgLastMotionWakeAnchor = loc
    bgLastMotionWakeAt = now
  }

  private func clearMotionWakeGeofence() {
    guard let mon = monitorLocationManager else { return }
    for region in mon.monitoredRegions where region.identifier == Self.motionWakeRegionId {
      mon.stopMonitoring(for: region)
    }
    bgLastMotionWakeAnchor = nil
    bgLastMotionWakeAt = nil
  }

  private func clearAllFriendGeofences() {
    guard let mon = monitorLocationManager else { return }
    for region in mon.monitoredRegions {
      if region.identifier.hasPrefix(Self.resortRegionPrefix) || region.identifier == Self.motionWakeRegionId {
        mon.stopMonitoring(for: region)
      }
    }
    mon.stopMonitoringSignificantLocationChanges()
    mon.stopMonitoringVisits()
    bgLastMotionWakeAnchor = nil
    bgLastMotionWakeAt = nil
  }

  private func startBackgroundHeartbeatTimer() {
    if bgHeartbeatTimer != nil { return }
    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
    timer.schedule(deadline: .now() + 75.0, repeating: 75.0, leeway: .seconds(5))
    timer.setEventHandler { [weak self] in
      self?.onBackgroundHeartbeatTick()
    }
    bgHeartbeatTimer = timer
    timer.resume()
  }

  private func stopBackgroundHeartbeatTimer() {
    bgHeartbeatTimer?.cancel()
    bgHeartbeatTimer = nil
  }

  private func onBackgroundHeartbeatTick() {
    guard bgEnabled, bgInResort, !bgDbUrl.isEmpty, !bgGroupCode.isEmpty else {
      stopBackgroundHeartbeatTimer()
      return
    }
    // En primer plano gestiona Flutter; este latido refuerza las subidas en segundo plano
    guard UIApplication.shared.applicationState != .active else { return }

    let now = Date()
    let stillSec = bgStationarySince != nil ? now.timeIntervalSince(bgStationarySince!) : 0.0
    if isOvernightNow() || (isAfterLiftsCloseNow() && stillSec >= 2100.0) {
      exitResortToLowPowerSleep(near: bgLastUploadLoc ?? locationManager?.location, keepMotionWake: true)
      return
    }

    // Si llevamos >= 4 min sin movernos en cafetería, baja la precisión GPS automáticamente
    if !bgIsResting && stillSec >= 240.0 {
      bgIsResting = true
      applyInResortAccuracy(resting: true)
      saveFriendBackgroundState()
    }

    // Latido de seguridad: mantiene "EN DIRECTO" (ventana 240 s) mientras estás en cafetería/cola
    let elapsed = bgLastUploadAt != nil ? now.timeIntervalSince(bgLastUploadAt!) : 999.0
    if elapsed >= 70.0,
       let loc = bgLastUploadLoc ?? locationManager?.location {
      let matched = bgResortBounds.first(where: {
        $0.contains(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude, extraMarginDeg: Self.inMapMarginDeg)
      })
      let rId = matched?.id ?? bgCurrentResortId
      let rName = matched?.name ?? bgCurrentResortName
      if !rId.isEmpty {
        uploadLocationToFirebase(loc: loc, resortId: rId, resortName: rName, clearStalePiste: false)
      }
    }
  }

  private func applyInResortAccuracy(resting: Bool) {
    let mgr = ensureLocationManager()
    // CLAVE iOS: mantener distanceFilter = kCLDistanceFilterNone dentro de la estación evita
    // que iOS suspenda el proceso al quedarte parado en colas/cafetería (lo que congelaba el latido
    // y hacía pasar el marcador a "Última ubicación"). En descanso bajamos la precisión a 100 m
    // y filtramos por software las subidas a Firebase (3 s esquiando / 30 s pausa / 75 s descanso).
    let targetAccuracy = resting ? kCLLocationAccuracyHundredMeters : kCLLocationAccuracyBest
    let targetFilter: CLLocationDistance = kCLDistanceFilterNone
    if mgr.desiredAccuracy != targetAccuracy {
      mgr.desiredAccuracy = targetAccuracy
    }
    if mgr.distanceFilter != targetFilter {
      mgr.distanceFilter = targetFilter
    }
  }

  /// Zona de aproximación: el iPhone ya entró en el geofence circular exterior de la estación
  /// (parking/carretera de acceso), pero todavía no cruzó al perímetro estricto del plano 3D.
  /// Mantiene vigilancia de bajo consumo SIN dormir el GPS y SIN subir todavía a Firebase,
  /// para pasar a directo al instante en cuanto pise pistas sin abrir la app.
  private func startApproachZoneWatch() {
    let mgr = ensureLocationManager()
    let status = mgr.authorizationStatus
    guard status == .authorizedWhenInUse || status == .authorizedAlways else { return }

    bgOutsideStreak = 0
    bgInResort = false
    bgInApproachZone = true
    bgIsResting = false
    stopBackgroundHeartbeatTimer()

    mgr.allowsBackgroundLocationUpdates = true
    mgr.showsBackgroundLocationIndicator = false
    mgr.pausesLocationUpdatesAutomatically = false
    mgr.activityType = .otherNavigation
    mgr.desiredAccuracy = kCLLocationAccuracyHundredMeters
    mgr.distanceFilter = 35
    mgr.startUpdatingLocation()

    if status == .authorizedAlways {
      refreshResortGeofences(near: mgr.location, requestStates: false)
    }
    saveFriendBackgroundState()
  }

  private func startInResortTracking(resting: Bool) {
    let mgr = ensureLocationManager()
    let status = mgr.authorizationStatus
    guard status == .authorizedWhenInUse || status == .authorizedAlways else { return }

    bgOutsideStreak = 0
    bgInResort = true
    bgInApproachZone = false
    bgIsResting = resting
    monitorLocationManager?.stopMonitoringSignificantLocationChanges()

    mgr.allowsBackgroundLocationUpdates = true
    mgr.showsBackgroundLocationIndicator = true
    mgr.pausesLocationUpdatesAutomatically = false
    mgr.activityType = .otherNavigation
    applyInResortAccuracy(resting: resting)
    mgr.startUpdatingLocation()
    startBackgroundHeartbeatTimer()

    if let loc = bgLastUploadLoc ?? mgr.location {
      armMotionWakeGeofence(around: loc)
    }
    if status == .authorizedAlways {
      refreshResortGeofences(near: bgLastUploadLoc ?? mgr.location, requestStates: false)
    }
    saveFriendBackgroundState()
  }

  private func exitResortToLowPowerSleep(near refLoc: CLLocation?, keepMotionWake: Bool = false) {
    bgInResort = false
    bgInApproachZone = false
    bgIsResting = false
    bgOutsideStreak = 0
    bgStationaryAnchor = nil
    bgStationarySince = nil
    stopBackgroundHeartbeatTimer()

    let anchorLoc = refLoc ?? bgLastUploadLoc ?? locationManager?.location
    if keepMotionWake, let anchor = anchorLoc {
      // Hotel/apartamento a pie de pistas: conserva geofence de 80 m para despertar al salir
      // hacia pistas la mañana siguiente aunque no cruce el borde exterior de la estación.
      armMotionWakeGeofence(around: anchor, force: true)
    } else {
      clearMotionWakeGeofence()
    }

    if let mgr = locationManager {
      mgr.stopUpdatingLocation()
      mgr.allowsBackgroundLocationUpdates = false
      mgr.showsBackgroundLocationIndicator = false
    }

    let mon = ensureMonitorLocationManager()
    if bgEnabled && !bgDbUrl.isEmpty && !bgGroupCode.isEmpty && mon.authorizationStatus == .authorizedAlways {
      refreshResortGeofences(near: anchorLoc ?? mon.location, requestStates: !keepMotionWake)
      mon.startMonitoringSignificantLocationChanges()
      mon.startMonitoringVisits()
    }
    saveFriendBackgroundState()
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
    let requestedInResort = (args["inResort"] as? Bool) ?? false
    bgIsResting = (args["isRestingInResort"] as? Bool) ?? false
    if let rId = args["currentResortId"] as? String {
      bgCurrentResortId = rId.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if let rName = args["currentResortName"] as? String {
      bgCurrentResortName = rName.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let boundsJson = args["resortBoundsJson"] as? String
    if let raw = boundsJson, !raw.isEmpty {
      bgResortBounds = parseBoundsJson(raw)
    }

    let mgr = ensureLocationManager()
    let status = mgr.authorizationStatus
    let canTrack = status == .authorizedWhenInUse || status == .authorizedAlways

    if !bgEnabled || bgDbUrl.isEmpty || bgGroupCode.isEmpty || !canTrack {
      bgInResort = false
      bgInApproachZone = false
      stopBackgroundHeartbeatTimer()
      clearAllFriendGeofences()
      mgr.stopUpdatingLocation()
      mgr.allowsBackgroundLocationUpdates = false
      mgr.showsBackgroundLocationIndicator = false
      saveFriendBackgroundState(boundsJson: boundsJson)
      return
    }

    // Si Flutter envía inResort = false (p. ej. al bloquear la app antes de terminar el chequeo),
    // comprobamos la última fijación nativa reciente para no apagar nunca una sesión dentro de pistas.
    let latestLoc = mgr.location ?? monitorLocationManager?.location
    let freshLoc: CLLocation?
    if let loc = latestLoc, abs(loc.timestamp.timeIntervalSinceNow) < 600 {
      freshLoc = loc
    } else {
      freshLoc = nil
    }
    let matchedInside = freshLoc.flatMap { loc in
      bgResortBounds.first(where: {
        $0.contains(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude, extraMarginDeg: Self.inMapMarginDeg)
      })
    }
    let matchedApproach = (matchedInside == nil) ? freshLoc.flatMap { loc in
      bgResortBounds.first(where: { $0.containsApproach(loc: loc) })
    } : nil

    if requestedInResort || (matchedInside != nil && !isOvernightNow()) {
      if let m = matchedInside {
        bgCurrentResortId = m.id
        bgCurrentResortName = m.name
      }
      saveFriendBackgroundState(boundsJson: boundsJson)
      startInResortTracking(resting: bgIsResting)
      if UIApplication.shared.applicationState != .active, let loc = freshLoc {
        handleBackgroundLocationUpload(loc)
      }
    } else if matchedApproach != nil && !isOvernightNow() {
      saveFriendBackgroundState(boundsJson: boundsJson)
      startApproachZoneWatch()
    } else {
      saveFriendBackgroundState(boundsJson: boundsJson)
      exitResortToLowPowerSleep(near: latestLoc, keepMotionWake: matchedInside != nil)
    }
  }

  private func startLocationUpdates(result: @escaping FlutterResult) {
    let manager = ensureLocationManager()
    if bgEnabled && bgInResort {
      applyInResortAccuracy(resting: bgIsResting)
    } else {
      manager.desiredAccuracy = kCLLocationAccuracyBest
      manager.distanceFilter = 4
    }
    manager.pausesLocationUpdatesAutomatically = false

    let status = manager.authorizationStatus
    switch status {
    case .authorizedWhenInUse, .authorizedAlways:
      if bgEnabled && bgInResort {
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        startBackgroundHeartbeatTimer()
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
    // Si seguimos en una estación o aproximación compartiendo con el grupo, NO apagamos la sesión
    // en segundo plano al cerrar la vista del mapa 3D.
    if bgEnabled && (bgInResort || bgInApproachZone) {
      pendingLocationResult = nil
      return
    }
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
    if status == .authorizedAlways && bgEnabled && !bgResortBounds.isEmpty {
      let mon = ensureMonitorLocationManager()
      refreshResortGeofences(near: manager.location ?? mon.location, requestStates: !bgInResort)
      mon.startMonitoringVisits()
      if !bgInResort && !bgInApproachZone {
        mon.startMonitoringSignificantLocationChanges()
      }
    }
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
        if bgEnabled && bgInResort {
          manager.allowsBackgroundLocationUpdates = true
          manager.showsBackgroundLocationIndicator = true
          applyInResortAccuracy(resting: bgIsResting)
          startBackgroundHeartbeatTimer()
        }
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

  func locationManager(_ manager: CLLocationManager, didDetermineState state: CLRegionState, for region: CLRegion) {
    guard state == .inside,
          bgEnabled,
          !bgDbUrl.isEmpty,
          !bgGroupCode.isEmpty,
          region.identifier.hasPrefix(Self.resortRegionPrefix),
          !isOvernightNow() else {
      return
    }
    let resortId = String(region.identifier.dropFirst(Self.resortRegionPrefix.count))
    if let matched = bgResortBounds.first(where: { $0.id == resortId }) {
      bgCurrentResortId = matched.id
      bgCurrentResortName = matched.name
    }
    if let loc = locationManager?.location ?? manager.location,
       abs(loc.timestamp.timeIntervalSinceNow) < 180 {
      handleBackgroundWakeLocation(loc)
    } else if !bgInResort && !bgInApproachZone {
      startApproachZoneWatch()
    }
  }

  func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
    guard bgEnabled, !bgDbUrl.isEmpty, !bgGroupCode.isEmpty else { return }
    guard region.identifier.hasPrefix(Self.resortRegionPrefix), !isOvernightNow() else { return }
    let resortId = String(region.identifier.dropFirst(Self.resortRegionPrefix.count))
    if let matched = bgResortBounds.first(where: { $0.id == resortId }) {
      bgCurrentResortId = matched.id
      bgCurrentResortName = matched.name
    }
    // Al entrar en el círculo exterior de la estación, entramos en vigilancia de aproximación
    // (o directo si ya estamos dentro del plano 3D) para NO volver a dormir antes de llegar a pistas.
    if let loc = locationManager?.location ?? manager.location,
       abs(loc.timestamp.timeIntervalSinceNow) < 180 {
      handleBackgroundWakeLocation(loc)
    } else {
      startApproachZoneWatch()
    }
  }

  func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
    guard bgEnabled, !bgDbUrl.isEmpty, !bgGroupCode.isEmpty else { return }
    if region.identifier == Self.motionWakeRegionId {
      // El usuario se ha movido >80 m tras estar en cafetería, hotel o deslizar la app: reanuda directo
      if !isOvernightNow() {
        if let loc = locationManager?.location ?? manager.location,
           abs(loc.timestamp.timeIntervalSinceNow) < 180 {
          handleBackgroundWakeLocation(loc)
        } else {
          startApproachZoneWatch()
        }
      }
      return
    }
    if region.identifier.hasPrefix(Self.resortRegionPrefix) {
      if let loc = locationManager?.location ?? manager.location {
        let stillNearAny = bgResortBounds.contains {
          $0.contains(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude, extraMarginDeg: Self.inMapMarginDeg) ||
            $0.containsApproach(loc: loc)
        }
        if !stillNearAny {
          exitResortToLowPowerSleep(near: loc, keepMotionWake: false)
        }
      } else {
        exitResortToLowPowerSleep(near: nil, keepMotionWake: false)
      }
    }
  }

  func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
    guard bgEnabled, !bgDbUrl.isEmpty, !bgGroupCode.isEmpty, !isOvernightNow() else { return }
    guard visit.departureDate == Date.distantFuture else { return }
    guard CLLocationCoordinate2DIsValid(visit.coordinate) else { return }
    let visitLoc = CLLocation(latitude: visit.coordinate.latitude, longitude: visit.coordinate.longitude)
    handleBackgroundWakeLocation(visitLoc)
  }

  func locationManagerDidPauseLocationUpdates(_ manager: CLLocationManager) {
    // Red de seguridad: si iOS llegara a pausar la ubicación, arma el geofence de movimiento
    if bgEnabled && (bgInResort || bgInApproachZone), let loc = bgLastUploadLoc ?? manager.location {
      armMotionWakeGeofence(around: loc, force: true)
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

    if manager === monitorLocationManager {
      handleBackgroundWakeLocation(loc)
      return
    }

    emitLocation(loc)

    // Si el móvil está bloqueado o la app en segundo plano, subimos directamente a Firebase;
    // en primer plano guardamos la última fijación válida para el latido inmediato al bloquear.
    if bgEnabled {
      if UIApplication.shared.applicationState != .active {
        handleBackgroundLocationUpload(loc)
      } else if bgInResort && loc.horizontalAccuracy >= 0 && loc.horizontalAccuracy <= 45.0 {
        bgLastUploadLoc = loc
        if bgStationaryAnchor == nil {
          bgStationaryAnchor = loc
          bgStationarySince = Date()
        }
        armMotionWakeGeofence(around: loc)
      }
    }
  }

  private func handleBackgroundWakeLocation(_ loc: CLLocation) {
    guard bgEnabled, !bgDbUrl.isEmpty, !bgGroupCode.isEmpty else { return }
    refreshResortGeofences(near: loc, requestStates: false)
    if isOvernightNow() { return }
    let lat = loc.coordinate.latitude
    let lon = loc.coordinate.longitude
    if let matched = bgResortBounds.first(where: {
      $0.contains(lat: lat, lon: lon, extraMarginDeg: Self.inMapMarginDeg)
    }) {
      bgCurrentResortId = matched.id
      bgCurrentResortName = matched.name
      startInResortTracking(resting: false)
      bgLastUploadLoc = loc
      bgStationaryAnchor = loc
      bgStationarySince = Date()
      uploadLocationToFirebase(loc: loc, resortId: matched.id, resortName: matched.name, clearStalePiste: true)
    } else if bgResortBounds.contains(where: { $0.containsApproach(loc: loc) }) {
      // Dentro del radio de aproximación de la estación: mantener despierto hasta cruzar al plano 3D
      if !bgInResort {
        startApproachZoneWatch()
      }
    }
  }

  private func handleBackgroundLocationUpload(_ loc: CLLocation) {
    guard bgEnabled, !bgDbUrl.isEmpty, !bgGroupCode.isEmpty else { return }
    guard loc.horizontalAccuracy >= 0 else { return }
    let now = Date()
    // Descarta picos GPS muy ruidosos (>65 m) si ya tuvimos un fix reciente
    if loc.horizontalAccuracy > 65.0, let lastAt = bgLastUploadAt, now.timeIntervalSince(lastAt) < 30.0 {
      return
    }

    let lat = loc.coordinate.latitude
    let lon = loc.coordinate.longitude
    let matched = bgResortBounds.first(where: {
      $0.contains(lat: lat, lon: lon, extraMarginDeg: Self.inMapMarginDeg)
    })

    if isOvernightNow() {
      exitResortToLowPowerSleep(near: loc, keepMotionWake: matched != nil)
      return
    }

    if matched == nil {
      // Comprueba si seguimos dentro de la zona de aproximación (geofence circular exterior):
      // NO apagar el GPS ni dormir todavía, así al llegar a pistas entra en directo sin abrir la app.
      let inApproach = bgResortBounds.contains(where: { $0.containsApproach(loc: loc) })
      if inApproach {
        bgOutsideStreak = 0
        if bgInResort || !bgInApproachZone {
          startApproachZoneWatch()
        }
        return
      }
      bgOutsideStreak += 1
      if bgOutsideStreak >= 3 {
        exitResortToLowPowerSleep(near: loc, keepMotionWake: false)
      }
      return
    }

    guard let resort = matched else { return }
    bgOutsideStreak = 0

    // Si veníamos de la zona de aproximación o dormidos, promociona de inmediato a tracking en directo
    let justEnteredResort = !bgInResort
    if justEnteredResort {
      bgCurrentResortId = resort.id
      bgCurrentResortName = resort.name
      startInResortTracking(resting: false)
    }

    // Modo ahorro cafetería / parado (>= 4 min en < 20 m): precisión 100 m pero manteniendo
    // distanceFilter = kCLDistanceFilterNone para que iOS no congele los latidos cada 75 s.
    var stillSec: TimeInterval = 0
    if let anchor = bgStationaryAnchor, let since = bgStationarySince {
      if loc.distance(from: anchor) >= 20.0 {
        bgStationaryAnchor = loc
        bgStationarySince = now
        bgIsResting = false
        stillSec = 0
      } else {
        stillSec = now.timeIntervalSince(since)
        if isAfterLiftsCloseNow() && stillSec >= 2100.0 {
          exitResortToLowPowerSleep(near: loc, keepMotionWake: true)
          return
        }
      }
    } else {
      bgStationaryAnchor = loc
      bgStationarySince = now
    }

    let nextResting = bgIsResting || stillSec >= 240.0
    if nextResting != bgIsResting {
      bgIsResting = nextResting
      saveFriendBackgroundState()
    }
    applyInResortAccuracy(resting: nextResting)

    let elapsed = bgLastUploadAt != nil ? now.timeIntervalSince(bgLastUploadAt!) : 999.0
    let movedM = bgLastUploadLoc != nil ? loc.distance(from: bgLastUploadLoc!) : 999.0
    let requiredSec: TimeInterval
    if justEnteredResort || bgLastUploadAt == nil {
      requiredSec = 0.0
    } else if nextResting {
      requiredSec = movedM >= 20.0 ? 3.0 : 75.0
    } else if movedM >= 5.0 {
      requiredSec = 3.0
    } else {
      requiredSec = 30.0
    }
    guard elapsed >= requiredSec else { return }

    // Si acaba de fallar una subida por cobertura débil, espera solo 8 s antes de reintentar
    if let lastFail = bgLastFailedUploadAt, now.timeIntervalSince(lastFail) < 8.0 {
      return
    }

    bgCurrentResortId = resort.id
    bgCurrentResortName = resort.name
    armMotionWakeGeofence(around: loc)
    uploadLocationToFirebase(
      loc: loc,
      resortId: resort.id,
      resortName: resort.name,
      clearStalePiste: movedM >= 80.0
    )
  }

  private func uploadLocationToFirebase(
    loc: CLLocation,
    resortId: String,
    resortName: String,
    clearStalePiste: Bool
  ) {
    if bgUploadInFlight { return }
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
    if clearStalePiste {
      body["pisteOrLift"] = NSNull()
    }
    guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("PATCH", forHTTPHeaderField: "X-HTTP-Method-Override")
    req.httpBody = data
    req.timeoutInterval = 8

    bgUploadInFlight = true

    // beginBackgroundTask evita que iOS congele la petición HTTPS a mitad al estar bloqueado
    var bgTaskId: UIBackgroundTaskIdentifier = .invalid
    bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "cota_friend_loc_upload") {
      if bgTaskId != .invalid {
        UIApplication.shared.endBackgroundTask(bgTaskId)
        bgTaskId = .invalid
      }
    }

    URLSession.shared.dataTask(with: req) { [weak self] _, response, error in
      let ok = error == nil && ((response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false)
      DispatchQueue.main.async {
        if let self = self {
          self.bgUploadInFlight = false
          if ok {
            self.bgLastUploadAt = Date()
            self.bgLastUploadLoc = loc
            self.bgLastFailedUploadAt = nil
          } else {
            self.bgLastFailedUploadAt = Date()
          }
        }
        if bgTaskId != .invalid {
          UIApplication.shared.endBackgroundTask(bgTaskId)
          bgTaskId = .invalid
        }
      }
    }.resume()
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
    req.setValue("COTA-Snow-App/1.4.17", forHTTPHeaderField: "User-Agent")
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
    let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.4.17"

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
