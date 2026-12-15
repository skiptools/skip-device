// Copyright 2025–2026 Skip
import XCTest
import OSLog
import Foundation
@testable import SkipDevice
#if !SKIP
import Contacts
import CoreLocation
#if canImport(MapKit)
import MapKit
#endif
#else
import android.location.LocationManager
import kotlinx.coroutines.suspendCancellableCoroutine
#endif

let logger: Logger = Logger(subsystem: "SkipDevice", category: "Tests")

@available(macOS 13, macCatalyst 16, iOS 16, tvOS 16, watchOS 8, *)
final class SkipDeviceTests: XCTestCase {
    func testNetworkReachability() async throws {
        let isReachable = NetworkReachability.isNetworkReachable
        XCTAssertTrue(isReachable, "expected the network to be reachable")
    }

    func testDeviceIdentityValueConstructionTrimsEmptyStrings() {
        let identity = DeviceIdentity(
            name: "  Pixel  ",
            model: "  ",
            systemName: "Android",
            manufacturer: "Google"
        )

        XCTAssertEqual(identity.name, "Pixel")
        XCTAssertNil(identity.model)
        XCTAssertEqual(identity.systemName, "Android")
        XCTAssertEqual(identity.manufacturer, "Google")
    }

    func testDeviceIdentityCurrentHasPlatformName() {
        let identity = DeviceIdentity.current

        XCTAssertNotNil(identity.systemName)
    }

    func testDeviceLanguagePreferencesAreAvailable() {
        let languages = DeviceLanguagePreferences.current

        XCTAssertFalse(languages.isEmpty)
        XCTAssertEqual(languages, Locale.preferredLanguages)
    }

    func testBackgroundActivityRequestDefaults() {
        let request = BackgroundActivityRequest(name: "Sync")
        XCTAssertEqual(request.name, "Sync")
        XCTAssertEqual(request.reason, BackgroundActivityReason.shortCriticalWork)
        XCTAssertEqual(request.detail, "")
        XCTAssertEqual(request.notificationChannelID, "tools.skip.device.background_activity")
        XCTAssertEqual(request.notificationID, 41_001)
        XCTAssertEqual(request.notificationIconResourceName, "ic_notification")
        XCTAssertFalse(request.requiresAndroidWakeLock)
    }

    func testAndroidStatusForUnknownActivity() {
        let status = BackgroundActivity.androidStatus(for: "unknown-activity")
        #if os(Android) || SKIP
        XCTAssertEqual(status, "ended")
        #else
        XCTAssertEqual(status, "unavailable")
        #endif
    }

    func testBackgroundActivityRequestCustomValues() {
        let request = BackgroundActivityRequest(
            name: "Proxy media",
            reason: BackgroundActivityReason.localNetworkTransfer,
            detail: "Streaming to a receiver",
            notificationChannelID: "custom.channel",
            notificationID: 7,
            notificationIconResourceName: "custom_icon",
            requiresAndroidWakeLock: true
        )
        XCTAssertEqual(request.name, "Proxy media")
        XCTAssertEqual(request.reason, BackgroundActivityReason.localNetworkTransfer)
        XCTAssertEqual(request.detail, "Streaming to a receiver")
        XCTAssertEqual(request.notificationChannelID, "custom.channel")
        XCTAssertEqual(request.notificationID, 7)
        XCTAssertEqual(request.notificationIconResourceName, "custom_icon")
        XCTAssertTrue(request.requiresAndroidWakeLock)
    }

    func testApplicationRuntimeProviderPublishesLifecycleEvents() async {
        let provider = ApplicationRuntimeProvider()
        var iterator = provider.monitorLifecycle().makeAsyncIterator()
        _ = await iterator.next()

        provider.publishLifecycle(ApplicationLifecycleEventKind.didEnterBackground)

        let event = await iterator.next()
        XCTAssertEqual(event?.kind, ApplicationLifecycleEventKind.didEnterBackground)
        XCTAssertEqual(event?.phase, ApplicationLifecyclePhase.background)
        provider.stop()
    }

    func testApplicationLifecycleEventPhaseInitializerSetsMatchingKind() {
        let event = ApplicationLifecycleEvent(phase: ApplicationLifecyclePhase.active)

        XCTAssertEqual(event.kind, ApplicationLifecycleEventKind.didBecomeActive)
        XCTAssertEqual(event.phase, ApplicationLifecyclePhase.active)
    }

    func testApplicationRuntimeProviderPublishesMemoryPressureEvents() async {
        let provider = ApplicationRuntimeProvider()
        var iterator = provider.monitorMemoryPressure().makeAsyncIterator()

        provider.publishMemoryPressure(MemoryPressureLevel.critical)

        let event = await iterator.next()
        XCTAssertEqual(event?.level, MemoryPressureLevel.critical)
        provider.stop()
    }

    #if SKIP
    func testBackgroundActivityReasonServiceTypeMapping() {
        XCTAssertEqual(BackgroundActivity.serviceType(for: BackgroundActivityReason.localNetworkTransfer), android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        XCTAssertEqual(BackgroundActivity.serviceType(for: BackgroundActivityReason.connectedDeviceTransfer), android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        if android.os.Build.VERSION.SDK_INT >= 35 {
            XCTAssertEqual(BackgroundActivity.serviceType(for: BackgroundActivityReason.mediaProcessing), android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING)
        } else {
            XCTAssertEqual(BackgroundActivity.serviceType(for: BackgroundActivityReason.mediaProcessing), android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        }
        if android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.UPSIDE_DOWN_CAKE {
            XCTAssertEqual(BackgroundActivity.serviceType(for: BackgroundActivityReason.shortCriticalWork), android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_SHORT_SERVICE)
        } else {
            XCTAssertEqual(BackgroundActivity.serviceType(for: BackgroundActivityReason.shortCriticalWork), android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        }
    }
    #endif

    func testGeocodedPlaceNormalizesBlankFields() {
        let place = GeocodedPlace(latitude: 12.9352, longitude: 77.6245, name: "  ", locality: " Bengaluru ", country: "")

        XCTAssertNil(place.name)
        XCTAssertEqual(place.locality, "Bengaluru")
        XCTAssertNil(place.country)
        XCTAssertNil(place.postalCode)
    }

    func testGeocodedPlaceJoinedSkipsBlankAndRepeatedParts() {
        let parts: [String?] = ["Koramangala", nil, " ", "Koramangala", "Bengaluru"]
        XCTAssertEqual(parts.joinedNonEmpty, "Koramangala, Bengaluru")
        let blank: [String?] = [nil, ""]
        XCTAssertNil(blank.joinedNonEmpty)
    }

    func testGeocodeBlankQueryReturnsNoResults() async throws {
        let provider = GeocodingProvider()
        let places = try await provider.geocode(address: "   ")
        XCTAssertEqual(places.count, 0)
        let none = try await provider.geocode(address: "Bengaluru", maxResults: 0)
        XCTAssertEqual(none.count, 0)
        let noReverse = try await provider.reverseGeocode(latitude: 12.9352, longitude: 77.6245, maxResults: 0)
        XCTAssertEqual(noReverse.count, 0)
    }

    func testReverseGeocodeRejectsOutOfRangeCoordinates() async throws {
        let provider = GeocodingProvider()
        for (latitude, longitude) in [(200.0, 0.0), (-91.0, 0.0), (0.0, 181.0), (Double.nan, 0.0)] {
            do {
                _ = try await provider.reverseGeocode(latitude: latitude, longitude: longitude)
                XCTFail("expected an invalidInput error for \(latitude), \(longitude)")
            } catch let error as GeocodingError {
                XCTAssertEqual(error.code, GeocodingError.Code.invalidInput)
            }
        }
    }

    func testGeocodingErrorWrapping() {
        #if SKIP
        // A Kotlin exception caught in Swift is wrapped in SkipLib's ErrorException.
        let network = GeocodingError.wrapping(ErrorException(java.io.IOException("Service not available"))) as? GeocodingError
        XCTAssertEqual(network?.code, GeocodingError.Code.network)
        XCTAssertEqual(network?.errorDescription, "Service not available")
        let invalid = GeocodingError.wrapping(ErrorException(java.lang.IllegalArgumentException("latitude is out of range"))) as? GeocodingError
        XCTAssertEqual(invalid?.code, GeocodingError.Code.invalidInput)
        let coroutineCancellation = GeocodingError.wrapping(ErrorException(kotlin.coroutines.cancellation.CancellationException("cancelled")))
        XCTAssertFalse(coroutineCancellation is GeocodingError)
        #else
        XCTAssertEqual((GeocodingError.wrapping(CLError(CLError.Code.network)) as? GeocodingError)?.code, GeocodingError.Code.network)
        XCTAssertTrue(GeocodingError.wrapping(CLError(CLError.Code.geocodeCanceled)) is CancellationError)
        XCTAssertEqual((GeocodingError.wrapping(CLError(CLError.Code.denied)) as? GeocodingError)?.code, GeocodingError.Code.unknown)
        #if canImport(MapKit)
        XCTAssertEqual((GeocodingError.wrapping(MKError(MKError.Code.loadingThrottled)) as? GeocodingError)?.code, GeocodingError.Code.throttled)
        XCTAssertEqual((GeocodingError.wrapping(MKError(MKError.Code.serverFailure)) as? GeocodingError)?.code, GeocodingError.Code.network)
        #endif
        XCTAssertEqual((GeocodingError.wrapping(URLError(URLError.Code.notConnectedToInternet)) as? GeocodingError)?.code, GeocodingError.Code.network)
        #endif

        let original = GeocodingError(code: GeocodingError.Code.throttled, errorDescription: "slow down")
        let same = GeocodingError.wrapping(original) as? GeocodingError
        XCTAssertEqual(same?.code, GeocodingError.Code.throttled)
        XCTAssertEqual(same?.errorDescription, "slow down")
        XCTAssertTrue(GeocodingError.wrapping(CancellationError()) is CancellationError)
    }

    #if !SKIP && canImport(MapKit)
    func testGeocodedPlaceFromPlacemark() throws {
        let postalAddress = CNMutablePostalAddress()
        postalAddress.street = "1 Apple Park Way"
        postalAddress.subLocality = "Apple Park"
        postalAddress.city = "Cupertino"
        postalAddress.state = "CA"
        postalAddress.postalCode = "95014"
        postalAddress.country = "United States"
        postalAddress.isoCountryCode = "US"
        let placemark = MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 37.3349, longitude: -122.009), postalAddress: postalAddress)

        let place = try XCTUnwrap(GeocodedPlace(placemark: placemark))
        XCTAssertEqual(place.latitude, 37.3349, accuracy: 0.0001)
        XCTAssertEqual(place.longitude, -122.009, accuracy: 0.0001)
        XCTAssertEqual(place.subLocality, "Apple Park")
        XCTAssertEqual(place.locality, "Cupertino")
        XCTAssertEqual(place.administrativeArea, "CA")
        XCTAssertEqual(place.postalCode, "95014")
        XCTAssertEqual(place.country, "United States")
        XCTAssertEqual(place.countryCode, "US")
        XCTAssertEqual(place.formattedAddress, "1 Apple Park Way, Apple Park, Cupertino, CA 95014, United States")
    }
    #endif

    #if !SKIP && compiler(>=6.2) && canImport(MapKit)
    func testGeocodedPlaceFromMapItem() throws {
        guard #available(iOS 26, macOS 26, tvOS 26, watchOS 26, *) else {
            throw XCTSkip("MKMapItem(location:address:) needs OS 26")
        }
        let address = try XCTUnwrap(MKAddress(fullAddress: "1 Apple Park Way, Cupertino, CA 95014, United States", shortAddress: "1 Apple Park Way"))
        let mapItem = MKMapItem(location: CLLocation(latitude: 37.3349, longitude: -122.009), address: address)
        mapItem.name = "Apple Park"

        let place = GeocodedPlace(mapItem: mapItem)
        XCTAssertEqual(place.latitude, 37.3349, accuracy: 0.0001)
        XCTAssertEqual(place.longitude, -122.009, accuracy: 0.0001)
        XCTAssertEqual(place.name, "Apple Park")
        XCTAssertEqual(place.formattedAddress, "1 Apple Park Way, Cupertino, CA 95014, United States")
    }
    #endif

    #if SKIP
    func testGeocodeCallbackErrorResumesWithError() async throws {
        do {
            let _: kotlin.collections.List<android.location.Address> = suspendCancellableCoroutine { continuation in
                GeocodeCallback(continuation: continuation).onError(errorMessage: "boom")
            }
            XCTFail("expected onError to resume with an error")
        } catch let error as GeocodingError {
            XCTAssertEqual(error.code, GeocodingError.Code.network)
            XCTAssertEqual(error.errorDescription, "boom")
        }
    }

    func testGeocodeCallbackResultResumesWithAddresses() async throws {
        let address = android.location.Address(java.util.Locale.US)
        address.setLatitude(12.9352)
        address.setLongitude(77.6245)
        let addresses: kotlin.collections.List<android.location.Address> = suspendCancellableCoroutine { continuation in
            GeocodeCallback(continuation: continuation).onGeocode(addresses: mutableListOf(address))
        }
        XCTAssertEqual(addresses.size, 1)
    }

    func testGeocodedPlaceNameFromHouseNumberOrPostalCode() {
        let address = android.location.Address(java.util.Locale.US)
        address.setLatitude(12.9352)
        address.setLongitude(77.6245)
        address.setFeatureName("221")
        address.setSubThoroughfare("221")
        address.setThoroughfare("80 Feet Road")
        XCTAssertEqual(GeocodedPlace(address: address).name, "221 80 Feet Road")

        // A house number with no street falls back to the start of the first address line.
        let noStreet = android.location.Address(java.util.Locale.US)
        noStreet.setLatitude(12.9352)
        noStreet.setLongitude(77.6245)
        noStreet.setFeatureName("163")
        noStreet.setSubThoroughfare("163")
        noStreet.setAddressLine(0, "163, KHB Colony, J block, Koramangala, Bengaluru")
        XCTAssertEqual(GeocodedPlace(address: noStreet).name, "163, KHB Colony")

        // Seen on a real device: a bare house number with no subThoroughfare at all.
        let bareNumber = android.location.Address(java.util.Locale.US)
        bareNumber.setLatitude(12.9352)
        bareNumber.setLongitude(77.6245)
        bareNumber.setFeatureName("163")
        bareNumber.setAddressLine(0, "163, KHB Colony, J block, Koramangala, Bengaluru")
        XCTAssertEqual(GeocodedPlace(address: bareNumber).name, "163, KHB Colony")

        let postal = android.location.Address(java.util.Locale.US)
        postal.setLatitude(37.37)
        postal.setLongitude(-122.03)
        postal.setFeatureName("94087")
        postal.setPostalCode("94087")
        postal.setAddressLine(0, "Sunnyvale, CA 94087, USA")
        XCTAssertEqual(GeocodedPlace(address: postal).name, "Sunnyvale, CA 94087")

        address.setFeatureName("Apple Park")
        XCTAssertEqual(GeocodedPlace(address: address).name, "Apple Park")
    }
    #endif

    #if SKIP
    func testGeocodedPlaceFromAndroidAddress() {
        let address = android.location.Address(java.util.Locale.US)
        address.setLatitude(37.3349)
        address.setLongitude(-122.009)
        address.setFeatureName("Apple Park")
        address.setAddressLine(0, "1 Apple Park Way")
        address.setAddressLine(1, "Cupertino, CA 95014")
        address.setSubLocality("")
        address.setLocality("Cupertino")
        address.setAdminArea("California")
        address.setPostalCode("95014")
        address.setCountryName("United States")
        address.setCountryCode("US")

        let place = GeocodedPlace(address: address)
        XCTAssertEqual(place.latitude, 37.3349)
        XCTAssertEqual(place.longitude, -122.009)
        XCTAssertEqual(place.name, "Apple Park")
        XCTAssertEqual(place.formattedAddress, "1 Apple Park Way, Cupertino, CA 95014")
        XCTAssertNil(place.subLocality)
        XCTAssertEqual(place.locality, "Cupertino")
        XCTAssertEqual(place.administrativeArea, "California")
        XCTAssertEqual(place.postalCode, "95014")
        XCTAssertEqual(place.country, "United States")
        XCTAssertEqual(place.countryCode, "US")
    }
    #endif

    func testGeocodingProviderLiveLookup() async throws {
        // Live geocoding needs the network and a platform geocoder, and is rate-limited,
        // so it only runs when explicitly requested.
        if ProcessInfo.processInfo.environment["SKIP_DEVICE_LIVE_GEOCODING"] == nil {
            throw XCTSkip("Set SKIP_DEVICE_LIVE_GEOCODING=1 to run live geocoding lookups")
        }
        let provider = GeocodingProvider(locale: Locale(identifier: "en_US"))
        if !provider.isAvailable {
            throw XCTSkip("No geocoder available on this device")
        }

        let places = try await provider.geocode(address: "Cupertino, CA")
        let place = try XCTUnwrap(places.first)
        XCTAssertEqual(place.latitude, 37.32, accuracy: 0.1)
        XCTAssertEqual(place.longitude, -122.03, accuracy: 0.1)

        let reverse = try await provider.reverseGeocode(latitude: place.latitude, longitude: place.longitude)
        XCTAssertEqual(reverse.first?.locality, "Cupertino")
        // Filled in on every path, including MapKit on OS 26+ (from the legacy placemark).
        XCTAssertNotNil(reverse.first?.administrativeArea)
        XCTAssertNotNil(reverse.first?.postalCode)
    }

    func testLocationProvier() async throws {
        let lp = LocationProvider()

        throw XCTSkip("Skipping fetchCurrentLocation due to hang")

        let location = try await lp.fetchCurrentLocation()
        XCTAssertNotEqual(0.0, location.latitude)
    }

    #if SKIP
    func testRequestingUpdatesWorksAtEveryQualityOnThisAPILevel() throws {
        let context = ProcessInfo.processInfo.androidContext
        let automation = androidx.test.platform.app.InstrumentationRegistry.getInstrumentation().getUiAutomation()
        automation.grantRuntimePermission(context.getPackageName(), android.Manifest.permission.ACCESS_FINE_LOCATION)
        automation.grantRuntimePermission(context.getPackageName(), android.Manifest.permission.ACCESS_COARSE_LOCATION)
        let locationManager = context.getSystemService(android.content.Context.LOCATION_SERVICE) as! LocationManager
        for quality in [LocationQuality.platformDefault, LocationQuality.lowPower, LocationQuality.balanced, LocationQuality.highAccuracy, LocationQuality.navigation] {
            let listener = LocListener()
            LocationProvider.requestLocationUpdates(locationManager, quality: quality, interval: 1.0, minimumInterval: 0.0, listener: listener)
            locationManager.removeUpdates(listener)
        }
    }

    func testLegacyProviderIsOneThisDeviceHas() throws {
        let locationManager = ProcessInfo.processInfo.androidContext.getSystemService(android.content.Context.LOCATION_SERVICE) as! LocationManager
        let providers = locationManager.getAllProviders()
        for quality in [LocationQuality.platformDefault, LocationQuality.lowPower, LocationQuality.balanced, LocationQuality.highAccuracy, LocationQuality.navigation] {
            XCTAssertTrue(providers.contains(LocationProvider.legacyProvider(for: quality, in: locationManager)))
        }
    }

    // No assertions: a regression guard for API 28 and 29, where these callbacks have no default
    // body and the call throws AbstractMethodError if LocListener does not override them.
    func testListenerSurvivesTheProviderSwitchingOffAndOn() {
        let listener = LocListener()
        listener.onProviderDisabled(LocationManager.GPS_PROVIDER)
        listener.onProviderEnabled(LocationManager.GPS_PROVIDER)
        listener.onProviderDisabled(LocationManager.NETWORK_PROVIDER)
        listener.onProviderEnabled(LocationManager.NETWORK_PROVIDER)
    }
    #endif
}
