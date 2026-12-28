// Copyright 2025–2026 Skip
// SPDX-License-Identifier: MPL-2.0
#if !SKIP_BRIDGE
import Foundation
#if canImport(OSLog)
import OSLog
#endif
#if !SKIP
import CoreLocation
#if canImport(MapKit)
import MapKit
#endif
#else
import android.location.Address
import android.location.Geocoder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
#endif

private let logger: Logger = Logger(subsystem: "skip.device", category: "GeocodingProvider") // adb logcat '*:S' 'skip.device.GeocodingProvider:V'

/// Converts between coordinates and human-readable places.
///
/// Geocoding is a network service on both platforms: it needs no location permission, but it does
/// need network access (`android.permission.INTERNET` on Android). Requests are rate-limited by the
/// platform, so callers that geocode as the user types should debounce their queries.
///
/// On Darwin this uses `MKReverseGeocodingRequest`/`MKGeocodingRequest` on OS 26 and later, where
/// `CLGeocoder` is deprecated, and `CLGeocoder` on earlier versions. Both paths fill in the same
/// ``GeocodedPlace`` fields. On Android it uses
/// [`Geocoder`](https://developer.android.com/reference/android/location/Geocoder), whose
/// listener-based API is used on API 33+ and the blocking API (on a background dispatcher) below that.
///
/// Every failed lookup throws a ``GeocodingError`` whose ``GeocodingError/code`` says what went wrong.
/// Cancelling the calling task still throws the platform's cancellation error.
public final class GeocodingProvider: @unchecked Sendable {
    private let locale: Locale

    /// Creates a provider whose results are localized for `locale`.
    public init(locale: Locale = Locale.current) {
        self.locale = locale
    }

    /// Returns `true` if a geocoding service is available on this device.
    ///
    /// This is always `true` on Darwin. On Android it reflects `Geocoder.isPresent()`, which is
    /// `false` on devices without a geocoding backend (e.g. those without Google Play services).
    public var isAvailable: Bool {
        #if SKIP
        return Geocoder.isPresent()
        #else
        return true
        #endif
    }

    /// Looks up the places at the given coordinate, most relevant first.
    ///
    /// - Parameters:
    ///   - latitude: latitude in degrees, from -90 to 90.
    ///   - longitude: longitude in degrees, from -180 to 180.
    ///   - maxResults: the most results to return. Darwin usually returns a single place.
    /// - Returns: the places at that coordinate, or an empty array when the service finds nothing there.
    /// - Throws: ``GeocodingError`` with code ``GeocodingError/Code/invalidInput`` for a coordinate
    ///   out of range, or another code when the lookup fails.
    public func reverseGeocode(latitude: Double, longitude: Double, maxResults: Int = 5) async throws -> [GeocodedPlace] {
        logger.debug("reverseGeocode latitude=\(latitude) longitude=\(longitude) maxResults=\(maxResults)")
        // Written so that NaN fails the check too.
        if !(latitude >= -90.0 && latitude <= 90.0 && longitude >= -180.0 && longitude <= 180.0) {
            throw GeocodingError(code: GeocodingError.Code.invalidInput, errorDescription: "Coordinate out of range: \(latitude), \(longitude)")
        }
        if maxResults <= 0 {
            return []
        }
        do {
            #if SKIP
            return try await androidReverseGeocode(latitude: latitude, longitude: longitude, maxResults: maxResults)
            #else
            let location = CLLocation(latitude: latitude, longitude: longitude)
            var places: [GeocodedPlace]
            #if compiler(>=6.2) && canImport(MapKit)
            if #available(iOS 26, macOS 26, tvOS 26, watchOS 26, *) {
                places = try await Self.mapKitReverseGeocode(location: location, locale: locale)
            } else {
                places = try await Self.clReverseGeocode(location: location, locale: locale)
            }
            #else
            places = try await Self.clReverseGeocode(location: location, locale: locale)
            #endif
            return Self.limit(places, to: maxResults)
            #endif
        } catch {
            throw GeocodingError.wrapping(error)
        }
    }

    /// Looks up the places matching a free-form address or place name, most relevant first.
    ///
    /// - Parameters:
    ///   - address: the text to search for, such as `"Koramangala, Bengaluru"` or `"1 Infinite Loop"`.
    ///   - maxResults: the most results to return. Darwin may return fewer than Android for the same query.
    /// - Returns: the matching places, or an empty array when nothing matches.
    /// - Throws: ``GeocodingError`` when the lookup fails.
    public func geocode(address: String, maxResults: Int = 5) async throws -> [GeocodedPlace] {
        logger.debug("geocode address=\(address) maxResults=\(maxResults)")
        let query = address.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        if query.isEmpty || maxResults <= 0 {
            return []
        }
        do {
            #if SKIP
            return try await androidGeocode(address: query, maxResults: maxResults)
            #else
            var places: [GeocodedPlace]
            #if compiler(>=6.2) && canImport(MapKit)
            if #available(iOS 26, macOS 26, tvOS 26, watchOS 26, *) {
                places = try await Self.mapKitGeocode(address: query, locale: locale)
            } else {
                places = try await Self.clGeocode(address: query, locale: locale)
            }
            #else
            places = try await Self.clGeocode(address: query, locale: locale)
            #endif
            return Self.limit(places, to: maxResults)
            #endif
        } catch {
            throw GeocodingError.wrapping(error)
        }
    }

    #if SKIP
    private func androidGeocoder() throws -> Geocoder {
        guard Geocoder.isPresent() else {
            throw GeocodingError(code: GeocodingError.Code.unavailable, errorDescription: "No geocoding service is available on this device")
        }
        return Geocoder(ProcessInfo.processInfo.androidContext, locale.kotlin())
    }

    private func androidReverseGeocode(latitude: Double, longitude: Double, maxResults: Int) async throws -> [GeocodedPlace] {
        let geocoder = try androidGeocoder()
        let addresses: kotlin.collections.List<Address>
        if android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU {
            addresses = suspendCancellableCoroutine { continuation in
                geocoder.getFromLocation(latitude, longitude, maxResults, GeocodeCallback(continuation: continuation))
            }
        } else {
            // SKIP NOWARN
            addresses = withContext(Dispatchers.IO) {
                geocoder.getFromLocation(latitude, longitude, maxResults) ?? listOf()
            }
        }
        return Self.places(from: addresses)
    }

    private func androidGeocode(address: String, maxResults: Int) async throws -> [GeocodedPlace] {
        let geocoder = try androidGeocoder()
        let addresses: kotlin.collections.List<Address>
        if android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU {
            addresses = suspendCancellableCoroutine { continuation in
                geocoder.getFromLocationName(address, maxResults, GeocodeCallback(continuation: continuation))
            }
        } else {
            // SKIP NOWARN
            addresses = withContext(Dispatchers.IO) {
                geocoder.getFromLocationName(address, maxResults) ?? listOf()
            }
        }
        return Self.places(from: addresses)
    }

    private static func places(from addresses: kotlin.collections.List<Address>) -> [GeocodedPlace] {
        var places: [GeocodedPlace] = []
        for address in addresses {
            // An Address without a coordinate is of no use to callers of either method.
            guard address.hasLatitude() && address.hasLongitude() else { continue }
            places.append(GeocodedPlace(address: address))
        }
        return places
    }
    #else
    private static func limit(_ places: [GeocodedPlace], to maxResults: Int) -> [GeocodedPlace] {
        return places.count > maxResults ? Array(places.prefix(maxResults)) : places
    }

    /// `CLGeocoder` is deprecated from OS 26, so it is only called on earlier versions.
    private static func clReverseGeocode(location: CLLocation, locale: Locale) async throws -> [GeocodedPlace] {
        do {
            let placemarks = try await CLGeocoder().reverseGeocodeLocation(location, preferredLocale: locale)
            return placemarks.compactMap { GeocodedPlace(placemark: $0) }
        } catch let error as CLError where error.code == CLError.Code.geocodeFoundNoResult {
            return []
        }
    }

    /// `CLGeocoder` is deprecated from OS 26, so it is only called on earlier versions.
    private static func clGeocode(address: String, locale: Locale) async throws -> [GeocodedPlace] {
        do {
            let placemarks = try await CLGeocoder().geocodeAddressString(address, in: nil, preferredLocale: locale)
            return placemarks.compactMap { GeocodedPlace(placemark: $0) }
        } catch let error as CLError where error.code == CLError.Code.geocodeFoundNoResult {
            return []
        }
    }

    // The OS 26 MapKit types only exist in the Xcode 26 SDKs, which ship Swift 6.2: an `#available`
    // check alone would still fail to compile with Xcode 16.
    #if compiler(>=6.2) && canImport(MapKit)
    /// MapKit reports "nothing matched" as `placemarkNotFound`, or, as observed from
    /// `MKGeocodingRequest` on iOS 27.2 for a query that matches nothing, `directionsNotFound`.
    private static func isNoResult(_ error: MKError) -> Bool {
        return error.code == MKError.Code.placemarkNotFound || error.code == MKError.Code.directionsNotFound
    }

    @available(iOS 26, macOS 26, tvOS 26, watchOS 26, *)
    @MainActor
    private static func mapKitReverseGeocode(location: CLLocation, locale: Locale) async throws -> [GeocodedPlace] {
        guard let request = MKReverseGeocodingRequest(location: location) else {
            return []
        }
        request.preferredLocale = locale
        do {
            return try await request.mapItems.map { GeocodedPlace(mapItem: $0) }
        } catch let error as MKError where Self.isNoResult(error) {
            return []
        }
    }

    @available(iOS 26, macOS 26, tvOS 26, watchOS 26, *)
    @MainActor
    private static func mapKitGeocode(address: String, locale: Locale) async throws -> [GeocodedPlace] {
        guard let request = MKGeocodingRequest(addressString: address) else {
            return []
        }
        request.preferredLocale = locale
        do {
            return try await request.mapItems.map { GeocodedPlace(mapItem: $0) }
        } catch let error as MKError where Self.isNoResult(error) {
            return []
        }
    }
    #endif
    #endif
}

#if SKIP
/// Bridges `Geocoder`'s API 33 listener onto a coroutine, resuming it exactly once with either result.
///
/// `onError` has a default no-op implementation in `GeocodeListener`; overriding it is what keeps a
/// failed lookup from leaving the caller suspended forever.
final class GeocodeCallback: Geocoder.GeocodeListener {
    let continuation: kotlinx.coroutines.CancellableContinuation<kotlin.collections.List<Address>>

    init(continuation: kotlinx.coroutines.CancellableContinuation<kotlin.collections.List<Address>>) {
        self.continuation = continuation
    }

    override func onGeocode(addresses: kotlin.collections.MutableList<Address>) {
        if continuation.isActive {
            continuation.resume(addresses)
        }
    }

    /// The listener API's counterpart of the `IOException` thrown by the blocking API below API 33
    /// (e.g. "UNAVAILABLE" when the device is offline), so it maps to the same code.
    override func onError(errorMessage: String?) {
        logger.error("geocoding failed: \(errorMessage ?? "unknown error")")
        if continuation.isActive {
            continuation.resumeWithException(GeocodingError(code: GeocodingError.Code.network, errorDescription: errorMessage ?? "Geocoding failed"))
        }
    }
}
#endif

/// The error thrown by ``GeocodingProvider`` when a lookup fails, on every platform.
///
/// A lookup that succeeds but finds nothing is not an error: it returns an empty array.
public struct GeocodingError: LocalizedError {
    /// What kind of failure occurred.
    public enum Code: Int, Sendable {
        /// Any failure not covered by the other codes.
        case unknown = 0
        /// The geocoding service could not be reached (no network, or the service failed).
        case network = 1
        /// The platform rate-limited the app's requests; try again later.
        case throttled = 2
        /// The request itself was invalid, such as a coordinate out of range.
        case invalidInput = 3
        /// The device has no geocoding service (Android without a geocoding backend).
        case unavailable = 4
    }

    /// What kind of failure occurred.
    public var code: Code
    /// A description of the failure, taken from the platform error where there was one.
    public var errorDescription: String?

    public init(code: Code = Code.unknown, errorDescription: String?) {
        self.code = code
        self.errorDescription = errorDescription
    }

    /// Returns `error` as a `GeocodingError` with the matching ``Code``, leaving cancellation
    /// errors untouched so that a cancelled task still sees its cancellation.
    static func wrapping(_ error: Error) -> Error {
        if error is GeocodingError || error is CancellationError {
            return error
        }
        let wrapped = mapped(error)
        if wrapped is GeocodingError {
            logger.error("geocoding failed: \(wrapped.localizedDescription)")
        }
        return wrapped
    }

    private static func mapped(_ error: Error) -> Error {
        #if SKIP
        // Kotlin exceptions caught in Swift arrive wrapped in SkipLib's ErrorException.
        guard let cause = (error as? ErrorException)?.cause else {
            return GeocodingError(code: Code.unknown, errorDescription: error.localizedDescription)
        }
        if cause is kotlin.coroutines.cancellation.CancellationException {
            return error
        }
        let message = cause.localizedMessage ?? cause.toString()
        if cause is java.io.IOException {
            return GeocodingError(code: Code.network, errorDescription: message)
        }
        if cause is java.lang.IllegalArgumentException {
            return GeocodingError(code: Code.invalidInput, errorDescription: message)
        }
        return GeocodingError(code: Code.unknown, errorDescription: message)
        #else
        let description = error.localizedDescription
        if let clError = error as? CLError {
            switch clError.code {
            case CLError.Code.network:
                return GeocodingError(code: Code.network, errorDescription: description)
            case CLError.Code.geocodeCanceled:
                return CancellationError()
            default:
                return GeocodingError(code: Code.unknown, errorDescription: description)
            }
        }
        #if canImport(MapKit)
        if let mkError = error as? MKError {
            switch mkError.code {
            case MKError.Code.loadingThrottled:
                return GeocodingError(code: Code.throttled, errorDescription: description)
            case MKError.Code.serverFailure:
                return GeocodingError(code: Code.network, errorDescription: description)
            default:
                return GeocodingError(code: Code.unknown, errorDescription: description)
            }
        }
        #endif
        if (error as NSError).domain == NSURLErrorDomain {
            return GeocodingError(code: Code.network, errorDescription: description)
        }
        return GeocodingError(code: Code.unknown, errorDescription: description)
        #endif
    }
}

/// A place returned by ``GeocodingProvider``.
///
/// Apart from the coordinate, every field is optional, and which ones are filled in depends on the
/// place:
///
/// | Field | Android `Address` | Darwin before 26 (`CLPlacemark`) | Darwin 26+ (`MKMapItem`) |
/// |---|---|---|---|
/// | `name` | `featureName` | `name` | `name` |
/// | `formattedAddress` | address lines | joined components | `addressRepresentations.fullAddress` |
/// | `subLocality` | `subLocality` | `subLocality` | `placemark.subLocality`* |
/// | `locality` | `locality` | `locality` | `addressRepresentations.cityName` |
/// | `administrativeArea` | `adminArea` | `administrativeArea` | `placemark.administrativeArea`* |
/// | `postalCode` | `postalCode` | `postalCode` | `placemark.postalCode`* |
/// | `country` | `countryName` | `country` | `addressRepresentations.regionName` |
/// | `countryCode` | `countryCode` | `isoCountryCode` | `addressRepresentations.region` |
///
/// \* MapKit's OS 26 types have no separate neighbourhood, state or postal code, so these come from
/// `MKMapItem.placemark`, which is deprecated in OS 26 but still filled in. They are `nil` if a
/// future OS stops providing it.
public struct GeocodedPlace: Hashable, Sendable {
    /// Latitude in degrees.
    public var latitude: Double
    /// Longitude in degrees.
    public var longitude: Double
    /// The name of the place, such as a landmark, business or street address.
    ///
    /// On Android, `Address.featureName` is often only the house number or postal code; in that
    /// case this is the house number and street (`"221 80 Feet Road"`), or the start of the first
    /// address line when there is no street, which is closer to what Darwin returns.
    public var name: String?
    /// The full address on a single line, comma-separated.
    public var formattedAddress: String?
    /// The neighborhood or district, such as `"Mission District"`.
    public var subLocality: String?
    /// The city, such as `"San Francisco"`.
    public var locality: String?
    /// The state or province.
    ///
    /// The form differs by platform: Android gives the full name (`"California"`, `"Karnataka"`),
    /// while Darwin usually gives the abbreviation (`"CA"`, `"KA"`) where one exists.
    public var administrativeArea: String?
    /// The postal or ZIP code.
    public var postalCode: String?
    /// The localized country name.
    public var country: String?
    /// The ISO 3166-1 alpha-2 country code, such as `"US"`.
    public var countryCode: String?

    public init(latitude: Double, longitude: Double, name: String? = nil, formattedAddress: String? = nil, subLocality: String? = nil, locality: String? = nil, administrativeArea: String? = nil, postalCode: String? = nil, country: String? = nil, countryCode: String? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.name = name?.nonEmpty
        self.formattedAddress = formattedAddress?.nonEmpty
        self.subLocality = subLocality?.nonEmpty
        self.locality = locality?.nonEmpty
        self.administrativeArea = administrativeArea?.nonEmpty
        self.postalCode = postalCode?.nonEmpty
        self.country = country?.nonEmpty
        self.countryCode = countryCode?.nonEmpty
    }

    #if SKIP
    /// https://developer.android.com/reference/android/location/Address
    init(address: Address) {
        self.init(
            latitude: address.getLatitude(),
            longitude: address.getLongitude(),
            name: Self.name(address),
            formattedAddress: Self.addressLines(address),
            subLocality: address.getSubLocality(),
            locality: address.getLocality(),
            administrativeArea: address.getAdminArea(),
            postalCode: address.getPostalCode(),
            country: address.getCountryName(),
            countryCode: address.getCountryCode()
        )
    }

    /// `Address.featureName` is often just the house number or the postal code. Name those places by
    /// house number and street as Darwin does, or by the start of the first address line.
    private static func name(_ address: Address) -> String? {
        let feature: String? = address.getFeatureName()?.nonEmpty
        guard let feature else {
            return nil
        }
        let number: String? = address.getSubThoroughfare()?.nonEmpty
        let postalCode: String? = address.getPostalCode()?.nonEmpty
        // A bare number is a house number even when Android leaves subThoroughfare empty.
        let isHouseNumber = feature == number || Int(feature) != nil
        if !isHouseNumber && feature != postalCode {
            return feature
        }
        if let number, let street = address.getThoroughfare()?.nonEmpty {
            return number + " " + street
        }
        if address.getMaxAddressLineIndex() >= 0, let line = address.getAddressLine(0)?.nonEmpty {
            let parts = line.split(separator: ",").map { String($0).trimmingCharacters(in: CharacterSet.whitespaces) }
            if parts.count > 1 {
                return parts[0] + ", " + parts[1]
            }
        }
        return feature
    }

    private static func addressLines(_ address: Address) -> String? {
        var lines: [String?] = []
        if address.getMaxAddressLineIndex() >= 0 {
            for index in 0...address.getMaxAddressLineIndex() {
                lines.append(address.getAddressLine(index))
            }
        }
        return lines.joinedNonEmpty
    }
    #else
    /// https://developer.apple.com/documentation/corelocation/clplacemark
    init?(placemark: CLPlacemark) {
        guard let coordinate = placemark.location?.coordinate else {
            return nil
        }
        let street = [placemark.subThoroughfare, placemark.thoroughfare].joinedNonEmpty?.replacingOccurrences(of: ", ", with: " ")
        self.init(
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            name: placemark.name,
            formattedAddress: [street, placemark.subLocality, placemark.locality, [placemark.administrativeArea, placemark.postalCode].joinedNonEmpty?.replacingOccurrences(of: ", ", with: " "), placemark.country].joinedNonEmpty,
            subLocality: placemark.subLocality,
            locality: placemark.locality,
            administrativeArea: placemark.administrativeArea,
            postalCode: placemark.postalCode,
            country: placemark.country,
            countryCode: placemark.isoCountryCode
        )
    }

    #if compiler(>=6.2) && canImport(MapKit)
    /// https://developer.apple.com/documentation/mapkit/mkmapitem
    @available(iOS 26, macOS 26, tvOS 26, watchOS 26, *)
    init(mapItem: MKMapItem) {
        let representations = mapItem.addressRepresentations
        let legacy = (mapItem as LegacyPlacemarkProviding).placemark
        self.init(
            latitude: mapItem.location.coordinate.latitude,
            longitude: mapItem.location.coordinate.longitude,
            name: mapItem.name,
            formattedAddress: representations?.fullAddress(includingRegion: true, singleLine: true) ?? mapItem.address?.fullAddress,
            subLocality: legacy.subLocality,
            locality: representations?.cityName ?? legacy.locality,
            administrativeArea: legacy.administrativeArea,
            postalCode: legacy.postalCode,
            country: representations?.regionName ?? legacy.country,
            countryCode: representations?.region?.identifier ?? legacy.isoCountryCode
        )
    }
    #endif
    #endif
}

#if !SKIP && compiler(>=6.2) && canImport(MapKit)
/// MapKit's OS 26 types (`MKAddress`, `MKAddressRepresentations`) have no separate neighbourhood,
/// state or postal code. `MKMapItem.placemark`, deprecated in OS 26, still carries them, so they are
/// read through this protocol: the deprecation stays in this one place, and those fields become `nil`
/// if a future OS stops filling the placemark in.
private protocol LegacyPlacemarkProviding {
    var placemark: MKPlacemark { get }
}

extension MKMapItem: LegacyPlacemarkProviding {
}
#endif

extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension [String?] {
    /// Joins the non-empty values with `", "`, dropping consecutive duplicates (e.g. a `name` that repeats the street).
    var joinedNonEmpty: String? {
        let result: [String] = reduce(into: []) {
            guard let value = $1?.nonEmpty, $0.last != value else { return }
            $0.append(value)
        }
        return result.isEmpty ? nil : result.joined(separator: ", ")
    }
}

#endif
