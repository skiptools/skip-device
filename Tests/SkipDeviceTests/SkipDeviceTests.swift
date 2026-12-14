// Copyright 2025–2026 Skip
import XCTest
import OSLog
import Foundation
@testable import SkipDevice
#if SKIP
import android.location.LocationManager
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
