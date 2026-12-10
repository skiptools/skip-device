// Copyright 2025–2026 Skip
#if !SKIP_BRIDGE
import Foundation
#if canImport(OSLog)
import OSLog
#endif
#if !SKIP
import CoreLocation
#else
import android.content.Context
import android.location.LocationManager
import android.location.LocationRequest
import android.location.LocationListener
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

typealias NSObject = AnyObject
#endif

private let logger: Logger = Logger(subsystem: "skip.device", category: "LocationProvider") // adb logcat '*:S' 'skip.device.LocationProvider:V'

/// The desired quality of location updates, trading power consumption against accuracy.
///
/// Maps onto [`LocationRequest.QUALITY_*`](https://developer.android.com/reference/android/location/LocationRequest)
/// on Android and `CLLocationManager.desiredAccuracy` on Darwin. The two platforms have
/// different out-of-the-box defaults — Android's `LocationRequest` defaults to
/// `QUALITY_BALANCED_POWER_ACCURACY` while `CLLocationManager` defaults to
/// `kCLLocationAccuracyBest` — so `platformDefault` leaves each side untouched rather
/// than trying to unify them.
public enum LocationQuality: Int, Hashable, Sendable {
    /// Leave the platform's own default in place (the behaviour before this parameter existed).
    case platformDefault = 0
    /// Prefer power savings over accuracy; fixes are typically resolved from cell/wifi.
    case lowPower = 1
    /// Balance power against accuracy.
    case balanced = 2
    /// Prefer accuracy over power, requesting GNSS where it is available.
    case highAccuracy = 3
    /// The highest available accuracy, tuned for turn-by-turn navigation.
    case navigation = 4

    #if SKIP
    /// The `LocationRequest.QUALITY_*` constant to request, or `nil` to leave the builder's default.
    var androidQuality: Int? {
        switch self {
        case .platformDefault: return nil
        case .lowPower: return LocationRequest.QUALITY_LOW_POWER
        case .balanced: return LocationRequest.QUALITY_BALANCED_POWER_ACCURACY
        // Android has no separate navigation tier; `QUALITY_HIGH_ACCURACY` is the top of the scale.
        case .highAccuracy, .navigation: return LocationRequest.QUALITY_HIGH_ACCURACY
        }
    }
    #else
    /// The `CLLocationManager.desiredAccuracy` to set, or `nil` to leave CoreLocation's default.
    var desiredAccuracy: CLLocationAccuracy? {
        switch self {
        case .platformDefault: return nil
        case .lowPower: return kCLLocationAccuracyHundredMeters
        case .balanced: return kCLLocationAccuracyNearestTenMeters
        case .highAccuracy: return kCLLocationAccuracyBest
        case .navigation: return kCLLocationAccuracyBestForNavigation
        }
    }
    #endif
}

/// A current location fetcher.
///
/// Requires `INFOPLIST_KEY_NSLocationWhenInUseUsageDescription` in `App.xcconfig` and
/// `<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>` in `AndroidManifest.xml`.
public final class LocationProvider: NSObject, @unchecked Sendable {
    #if SKIP
    private let locationManager = ProcessInfo.processInfo.androidContext.getSystemService(Context.LOCATION_SERVICE) as LocationManager
    private var listener: LocListener?
    #else
    private var locationManager: CLLocationManager?
    private var monitorContinuation: AsyncThrowingStream<LocationEvent, Error>.Continuation?
    private var pendingFetchContinuations: [UUID: CheckedContinuation<LocationEvent, Error>] = [:]
    private var isFetchingCurrentLocation = false
    #endif

    // SKIP @nooverride
    public override init() {
        super.init()
    }

    deinit {
        #if SKIP
        stop()
        #else
        locationManager?.delegate = nil
        locationManager?.stopUpdatingLocation()
        #endif
    }

    /// Returns `true` if the location is available on this device
    public var isAvailable: Bool {
        #if SKIP
        return locationManager.isProviderEnabled(LocationManager.FUSED_PROVIDER) || locationManager.isProviderEnabled(LocationManager.GPS_PROVIDER) || locationManager.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
        #else
        return CLLocationManager.locationServicesEnabled()
        #endif
    }

    public func stop() {
        #if SKIP
        if listener != nil {
            locationManager.removeUpdates(listener!)
            listener = nil
        }
        #else
        Task { @MainActor [weak self] in
            self?.stopMonitoring()
        }
        #endif
    }

    #if SKIP
    /// The `LocationRequest` shared by ``monitor(quality:interval:minimumInterval:)`` and
    /// ``fetchCurrentLocation(quality:)``, so both paths honour `quality` identically.
    ///
    /// `LocationRequest.Builder`, `setQuality`, `setMinUpdateIntervalMillis` and
    /// `LocationManager.FUSED_PROVIDER` are all API 31, so only call this behind the
    /// API check in ``requestLocationUpdates(_:quality:interval:minimumInterval:listener:)``.
    /// https://developer.android.com/reference/android/location/LocationRequest.Builder
    private static func locationRequest(quality: LocationQuality, interval: TimeInterval, minimumInterval: TimeInterval) -> LocationRequest {
        let builder = LocationRequest.Builder(Int64(interval * 1_000.0))
        if let androidQuality = quality.androidQuality {
            builder.setQuality(androidQuality)
        }
        if minimumInterval > 0.0 {
            builder.setMinUpdateIntervalMillis(Int64(minimumInterval * 1_000.0))
        }
        return builder.build()
    }

    /// Starts location updates to `listener`, on every API level the package supports.
    ///
    /// On API 31 and later this uses the fused provider with a ``locationRequest(quality:interval:minimumInterval:)``.
    /// Below API 31, `LocationRequest.Builder` does not exist: touching it throws
    /// `NoClassDefFoundError`, which the bridge turns into a crash. There the pre-31
    /// `requestLocationUpdates(provider, minTimeMs, minDistanceM, listener, looper)` is used instead,
    /// with the GPS provider for ``LocationQuality/highAccuracy`` and ``LocationQuality/navigation``
    /// and the network provider for the other qualities, falling back to whichever of the two is
    /// switched on (see ``legacyProvider(for:in:)``). That overload has no quality setting and no
    /// separate minimum interval, so `minimumInterval` is ignored there.
    static func requestLocationUpdates(_ locationManager: LocationManager, quality: LocationQuality, interval: TimeInterval, minimumInterval: TimeInterval, listener: LocListener) {
        if android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.S {
            let request = locationRequest(quality: quality, interval: interval, minimumInterval: minimumInterval)
            locationManager.requestLocationUpdates(LocationManager.FUSED_PROVIDER, request, ProcessInfo.processInfo.androidContext.mainExecutor, listener)
        } else {
            let provider = legacyProvider(for: quality, in: locationManager)
            logger.info("requestLocationUpdates legacy provider=\(provider) sdk=\(android.os.Build.VERSION.SDK_INT)")
            locationManager.requestLocationUpdates(provider, Int64(interval * 1_000.0), Float(0.0), listener, android.os.Looper.getMainLooper())
        }
    }

    /// The provider the pre-API 31 path registers with for `quality`.
    ///
    /// ``LocationQuality/highAccuracy`` and ``LocationQuality/navigation`` prefer GPS; the other
    /// qualities, ``LocationQuality/platformDefault`` included, prefer the network provider, as the
    /// fused provider's default `QUALITY_BALANCED_POWER_ACCURACY` does on API 31 and later. If the
    /// preferred provider is missing or switched off and the other one is on, the other one is
    /// used, so a request never sits on a provider that cannot deliver while another one could.
    /// With neither on, the preferred provider is returned (GPS if the device has no network
    /// provider), so updates start once location comes back on.
    static func legacyProvider(for quality: LocationQuality, in locationManager: LocationManager) -> String {
        let providers = locationManager.getAllProviders()
        let hasNetwork = providers.contains(LocationManager.NETWORK_PROVIDER)
        let hasGPS = providers.contains(LocationManager.GPS_PROVIDER)
        let prefersGPS = quality == LocationQuality.highAccuracy || quality == LocationQuality.navigation
        let preferred = (prefersGPS && hasGPS) || hasNetwork == false ? LocationManager.GPS_PROVIDER : LocationManager.NETWORK_PROVIDER
        let other = preferred == LocationManager.GPS_PROVIDER ? LocationManager.NETWORK_PROVIDER : LocationManager.GPS_PROVIDER
        let otherExists = other == LocationManager.GPS_PROVIDER ? hasGPS : hasNetwork
        if locationManager.isProviderEnabled(preferred) == false && otherExists && locationManager.isProviderEnabled(other) {
            return other
        }
        return preferred
    }
    #endif

    /// Begins monitoring the device location, yielding a ``LocationEvent`` per fix.
    ///
    /// - Parameters:
    ///   - quality: the accuracy/power trade-off to request. Defaults to
    ///     ``LocationQuality/platformDefault``, which leaves each platform's own default in place.
    ///   - interval: the *desired* interval between fixes, defaulting to one second. This is a
    ///     request, not a guarantee — the platform may deliver less often, and at
    ///     ``LocationQuality/balanced`` it demonstrably does. `quality` is the lever that
    ///     changes that; `interval` alone will not.
    ///   - minimumInterval: the fastest rate at which the caller can accept fixes — Android will
    ///     not deliver two updates closer together than this. Note this bounds delivery from the
    ///     *fast* side only: it is a rate limiter, and does not stop the platform delivering more
    ///     slowly than `interval`. Pass `0` (the default) to leave the platform's own default (a
    ///     sixth of `interval`) in place. Ignored on Darwin, which has no equivalent knob.
    ///
    /// Below Android 12 (API 31) there is no fused `LocationRequest`: `quality` only chooses
    /// between the GPS and network providers, and `minimumInterval` is ignored.
    public func monitor(quality: LocationQuality = .platformDefault, interval: TimeInterval = 1.0, minimumInterval: TimeInterval = 0.0) -> AsyncThrowingStream<LocationEvent, Error> {
        logger.debug("starting location monitor quality=\(quality.rawValue) interval=\(interval) minimumInterval=\(minimumInterval)")
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: LocationEvent.self)

        #if SKIP
        listener = LocListener(callback: { location in
            logger.info("location update: \(location.latitude) \(location.longitude)")
            continuation.yield(with: .success(location))
        })
        do {
            Self.requestLocationUpdates(locationManager, quality: quality, interval: interval, minimumInterval: minimumInterval, listener: listener!)
        } catch {
            logger.error("error requesting location updates: \(error) ")
            continuation.yield(with: .failure(error))
        }
        #else
        Task { @MainActor [weak self] in
            guard let self else {
                continuation.finish()
                return
            }

            let manager = self.configuredLocationManager()
            if let desiredAccuracy = quality.desiredAccuracy {
                manager.desiredAccuracy = desiredAccuracy
            }
            self.monitorContinuation = continuation
            manager.startUpdatingLocation()
        }
        #endif

        continuation.onTermination = { [weak self] _ in
            logger.debug("cancelling location monitor")
            self?.stop()
        }

        return stream
    }

    /// Issues a single-shot request for the current location.
    ///
    /// With ``LocationQuality/platformDefault`` this returns the newest last-known location when the
    /// platform has one, and only asks for a fresh fix when it has none. Any other `quality` always
    /// asks for a fresh fix: a last-known location can be minutes old and resolved from wifi or cell,
    /// which is not what a caller asking for a particular quality wants.
    ///
    /// - Parameter quality: the accuracy/power trade-off to request, as for ``monitor(quality:interval:minimumInterval:)``.
    ///   Defaults to ``LocationQuality/platformDefault``, which leaves each platform's own default in place.
    public func fetchCurrentLocation(quality: LocationQuality = .platformDefault) async throws -> LocationEvent {
        logger.info("fetchCurrentLocation quality=\(quality.rawValue)")
        #if !SKIP
        @MainActor
        func requestCurrentLocation() async throws -> LocationEvent {
            let manager = configuredLocationManager()

            if quality == .platformDefault, let location = manager.location {
                logger.info("using last known location")
                return LocationEvent(location: location)
            }

            let requestID = UUID()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    pendingFetchContinuations[requestID] = continuation
                    manager.desiredAccuracy = quality.desiredAccuracy ?? kCLLocationAccuracyNearestTenMeters

                    if !isFetchingCurrentLocation {
                        isFetchingCurrentLocation = true
                        manager.requestLocation()
                    }
                }
            } onCancel: { [weak self] in
                Task { @MainActor in
                    self?.cancelPendingFetch(id: requestID)
                }
            }
        }

        return try await requestCurrentLocation()
        #else
        let context = ProcessInfo.processInfo.androidContext
        let locationManager = context.getSystemService(Context.LOCATION_SERVICE) as android.location.LocationManager
        let providers = [
            android.location.LocationManager.FUSED_PROVIDER,
            android.location.LocationManager.GPS_PROVIDER,
            android.location.LocationManager.NETWORK_PROVIDER,
        ]

        if quality == .platformDefault {
            var newestCachedLocation: android.location.Location?
            for provider in providers {
                guard let location = locationManager.getLastKnownLocation(provider) else {
                    continue
                }

                if let newest = newestCachedLocation {
                    if location.getElapsedRealtimeNanos() > newest.getElapsedRealtimeNanos() {
                        newestCachedLocation = location
                    }
                } else {
                    newestCachedLocation = location
                }
            }

            if let newestCachedLocation {
                logger.info("using newest last known location")
                return LocationEvent(location: newestCachedLocation)
            }
        }

        let locationListener = LocListener()
        // Single-shot via `requestLocationUpdates` + a listener that removes itself on the
        // first fix, rather than `requestSingleUpdate`. The latter is deprecated (API 30) and
        // takes no `LocationRequest` at all, so there is nowhere to put `quality` — this is
        // the same call shape `monitor()` uses, which is what buys the quality control.
        // The interval is 0 (as fast as the platform will supply one); we stop after the
        // first fix regardless, so it only governs how quickly that first fix arrives.
        let location = suspendCancellableCoroutine { continuation in
            locationListener.callback = {
                locationListener.callback = { _ in }
                locationManager.removeUpdates(locationListener)
                continuation.resume($0)
            }

            continuation.invokeOnCancellation { _ in
                locationManager.removeUpdates(locationListener)
                continuation.cancel()
            }

            logger.info("locationManager.requestLocationUpdates (single-shot)")
            Self.requestLocationUpdates(locationManager, quality: quality, interval: 0.0, minimumInterval: 0.0, listener: locationListener)
        }
        let _ = locationListener // need to hold the reference so it doesn't get gc'd
        return location
        #endif
    }

    #if !SKIP
    @MainActor
    private func configuredLocationManager() -> CLLocationManager {
        if let locationManager {
            locationManager.delegate = self
            return locationManager
        }

        let locationManager = CLLocationManager()
        locationManager.delegate = self
        self.locationManager = locationManager
        return locationManager
    }

    @MainActor
    private func stopMonitoring() {
        locationManager?.stopUpdatingLocation()
        monitorContinuation = nil
    }

    @MainActor
    private func cancelPendingFetch(id: UUID) {
        guard let continuation = pendingFetchContinuations.removeValue(forKey: id) else {
            return
        }

        continuation.resume(throwing: CancellationError())
        if pendingFetchContinuations.isEmpty {
            isFetchingCurrentLocation = false
        }
    }

    @MainActor
    private func completePendingFetches(with result: Result<LocationEvent, Error>) {
        guard !pendingFetchContinuations.isEmpty else {
            isFetchingCurrentLocation = false
            return
        }

        let continuations = pendingFetchContinuations.values
        pendingFetchContinuations.removeAll()
        isFetchingCurrentLocation = false

        for continuation in continuations {
            switch result {
            case .success(let location):
                continuation.resume(returning: location)
            case .failure(let error):
                continuation.resume(throwing: error)
            }
        }
    }
    #endif
}

#if SKIP
class LocListener : LocationListener {
    var callback: (LocationEvent) -> Void = { _ in }

    init() {}

    init(callback: @escaping (LocationEvent) -> Void) {
        self.callback = callback
    }

    override func onLocationChanged(location: android.location.Location) {
        callback(LocationEvent(location: location))
    }

    override func onStatusChanged(provider: String?, status: Int, extras: android.os.Bundle?) {}

    // Android 9 and 10 declare these two without a default body, so a listener that
    // leaves them out crashes the app the moment its provider is switched off or on.
    override func onProviderEnabled(provider: String) {}
    override func onProviderDisabled(provider: String) {}
}
#else
extension LocationProvider: CLLocationManagerDelegate {
    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            logger.info("LocationProvider.didUpdateLocations: \(locations)")

            for location in locations {
                monitorContinuation?.yield(with: .success(LocationEvent(location: location)))
            }

            if let location = locations.last {
                completePendingFetches(with: .success(LocationEvent(location: location)))
            }
        }
    }

    public func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            logger.error("LocationProvider.didFailWithError: \(error)")
            monitorContinuation?.yield(with: .failure(error))
            monitorContinuation = nil
            completePendingFetches(with: .failure(error))
        }
    }

    #if !os(watchOS)
    public func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: any Error) {
        MainActor.assumeIsolated {
            logger.error("LocationProvider.monitoringDidFailFor: \(error)")
            monitorContinuation?.yield(with: .failure(error))
            monitorContinuation = nil
            completePendingFetches(with: .failure(error))
        }
    }
    #endif

    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        logger.info("LocationProvider.locationManagerDidChangeAuthorization: \(manager.authorizationStatus.rawValue)")
    }
}
#endif

public struct LocationError : LocalizedError {
    public var errorDescription: String?
}

/// A lat/lon location (in degrees).
public struct LocationEvent: Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var horizontalAccuracy: Double
    /// `true` if the underlying fix actually carried a horizontal accuracy.
    ///
    /// See ``hasSpeed`` for why this matters: `horizontalAccuracy` is `0.0` when absent on
    /// Android and negative when absent on Darwin, and `0.0` is otherwise the *best*
    /// possible reading.
    public var hasHorizontalAccuracy: Bool

    public var altitude: Double
    public var ellipsoidalAltitude: Double
    public var verticalAccuracy: Double

    public var speed: Double
    /// `true` if the underlying fix actually carried a speed.
    ///
    /// Absent values are flattened to `0.0`, which is indistinguishable from a genuinely
    /// stationary device — so any speed-based logic needs this flag to tell "not moving"
    /// from "this fix has no speed in it". The distinction is not academic: on Android a
    /// fix resolved from wifi/cell rather than GNSS routinely reports
    /// `Location.hasSpeed() == false`, so a `QUALITY_BALANCED_POWER_ACCURACY` stream can
    /// report `speed == 0.0` continuously while the device is moving at road speed.
    ///
    /// This also normalises a real cross-platform difference: Android signals "absent" with
    /// `hasSpeed() == false` while CoreLocation signals it with a negative `speed`.
    public var hasSpeed: Bool
    public var speedAccuracy: Double
    /// `true` if the underlying fix actually carried a speed accuracy. See ``hasSpeed``.
    public var hasSpeedAccuracy: Bool

    public var course: Double
    public var courseAccuracy: Double

    public var timestamp: TimeInterval

    #if SKIP
    /// https://developer.android.com/reference/android/location/Location
    init(location: android.location.Location) {
        self.latitude = location.getLatitude()
        self.longitude = location.getLongitude()
        // some accessors may fail with precondition exceptions like `java.lang.IllegalStateException: The Mean Sea Level altitude of this location is not set.`, so we defensively check whether the property is set and fallback to empty values
        self.horizontalAccuracy = location.hasAccuracy() ? location.getAccuracy().toDouble() : 0.0
        self.hasHorizontalAccuracy = location.hasAccuracy()
        // https://developer.android.com/reference/android/location/Location#getMslAltitudeMeters()
        // `hasMslAltitude()`/`getMslAltitudeMeters()` were added in API 34 (Android 14); calling them on older devices throws NoSuchMethodError
        if android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.UPSIDE_DOWN_CAKE, location.hasMslAltitude() {
            self.altitude = location.getMslAltitudeMeters()
        } else {
            self.altitude = 0.0
        }
        self.ellipsoidalAltitude = location.hasAltitude() ? location.getAltitude() : 0.0
        self.verticalAccuracy = location.hasVerticalAccuracy() ? location.getVerticalAccuracyMeters().toDouble() : 0.0
        self.speed = location.hasSpeed() ? location.getSpeed().toDouble() : 0.0
        self.hasSpeed = location.hasSpeed()
        self.speedAccuracy = location.hasSpeedAccuracy() ? location.getSpeedAccuracyMetersPerSecond().toDouble() : 0.0
        self.hasSpeedAccuracy = location.hasSpeedAccuracy()
        self.course = location.hasBearing() ? location.getBearing().toDouble() : 0.0
        self.courseAccuracy = location.hasBearingAccuracy() ? location.getBearingAccuracyDegrees().toDouble() : 0.0
        self.timestamp = location.getTime().toDouble() / 1_000.0
    }
    #else
    /// https://developer.apple.com/documentation/corelocation/cllocation
    init(location: CLLocation) {
        self.latitude = location.coordinate.latitude
        self.longitude = location.coordinate.longitude
        self.horizontalAccuracy = location.horizontalAccuracy
        // CoreLocation signals an absent reading with a negative value, where Android
        // signals it with `hasAccuracy()`/`hasSpeed()`/`hasSpeedAccuracy()` returning false.
        self.hasHorizontalAccuracy = location.horizontalAccuracy >= 0
        self.altitude = location.altitude
        self.ellipsoidalAltitude = location.ellipsoidalAltitude
        self.verticalAccuracy = location.verticalAccuracy
        self.speed = location.speed
        self.hasSpeed = location.speed >= 0
        self.speedAccuracy = location.speedAccuracy
        self.hasSpeedAccuracy = location.speedAccuracy >= 0
        self.course = location.course
        self.courseAccuracy = location.courseAccuracy
        self.timestamp = location.timestamp.timeIntervalSince1970
    }
    #endif
}
#endif
