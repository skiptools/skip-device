# SkipDevice

The SkipDevice module is a dual-platform [Skip](https://skip.dev) framework that provides access to
network reachability, Wi-Fi and VPN status, device identity, location services, app runtime events, finite background activity,
and device sensor data (accelerometer, gyroscope, magnetometer, and barometer).

On Apple platforms, the module wraps platform APIs such as
[UIKit](https://developer.apple.com/documentation/uikit),
[CoreMotion](https://developer.apple.com/documentation/coremotion),
[CoreLocation](https://developer.apple.com/documentation/corelocation), and
[SystemConfiguration](https://developer.apple.com/documentation/systemconfiguration).
On Android, it wraps platform APIs such as
[`Build`](https://developer.android.com/reference/android/os/Build),
[`Application`](https://developer.android.com/reference/android/app/Application),
[`Service`](https://developer.android.com/reference/android/app/Service),
[`SensorManager`](https://developer.android.com/reference/android/hardware/SensorManager),
[`LocationManager`](https://developer.android.com/reference/android/location/LocationManager), and
[`ConnectivityManager`](https://developer.android.com/reference/android/net/ConnectivityManager).

All sensor providers expose a unified `AsyncThrowingStream` interface that works identically on both platforms.

## Setup

To include this framework in your project, add the following
dependency to your `Package.swift` file:

```swift
let package = Package(
    name: "my-package",
    products: [
        .library(name: "MyProduct", targets: ["MyTarget"]),
    ],
    dependencies: [
        .package(url: "https://source.skip.dev/skip-device.git", "0.0.0"..<"2.0.0"),
    ],
    targets: [
        .target(name: "MyTarget", dependencies: [
            .product(name: "SkipDevice", package: "skip-device")
        ])
    ]
)
```

## Sensor Usage Pattern

All sensor providers follow the same pattern:

1. Create a provider instance (retain it for the lifetime of the monitoring session)
2. Optionally set `updateInterval` before calling `monitor()`
3. Iterate the `AsyncThrowingStream` returned by `monitor()`
4. The stream automatically stops when the task is cancelled or the provider is deallocated

```swift
let provider = SomeProvider()
provider.updateInterval = 0.1 // optional, in seconds
do {
    for try await event in provider.monitor() {
        // process event
    }
} catch {
    // handle error
}
```

Check `provider.isAvailable` before starting to determine if the hardware is present on the device.

## Network Reachability

Check whether the device currently has network access.

| | iOS | Android |
|---|---|---|
| API | [SCNetworkReachability](https://developer.apple.com/documentation/systemconfiguration/scnetworkreachability-g7d) | [ConnectivityManager](https://developer.android.com/reference/android/net/ConnectivityManager) |

```swift
import SkipDevice

let isReachable = NetworkReachability.isNetworkReachable
```

## Wi-Fi and VPN Status

Use these independent snapshots when you need to check the current network.
A device can be on Wi-Fi while a VPN carries the app's traffic.

```swift
let onWiFi = await NetworkStatus.isWiFiConnected()
let vpn = await NetworkStatus.vpnStatus()
```

`vpnStatus()` returns `.detected` when it finds evidence of a VPN on the
app's default network. The strength of that evidence varies by platform.

- On **Android (API 23 and later)**, the check returns `.detected` when the OS
  explicitly reports [`TRANSPORT_VPN`](https://developer.android.com/reference/android/net/NetworkCapabilities#TRANSPORT_VPN)
  on the app's default network.
- On **Apple platforms**, the check returns `.detected` when the preferred
  interface has type [`.other`](https://developer.apple.com/documentation/network/nwinterface/interfacetype),
  which includes both virtual and unrecognized interfaces. This can produce
  a positive result even when no VPN is active.

`.notDetected` means the check found no VPN evidence. With split tunneling,
some destinations may still use a VPN. Neither check determines the route to
a specific destination or identifies installed VPN apps.

`.unknown` means the app could not assess its default network. On Android,
this includes API levels below 23. Without `ACCESS_NETWORK_STATE`,
`vpnStatus()` returns `.unknown` and `isWiFiConnected()` returns `false`.

### Network Permissions

| Platform | Requirement |
|---|---|
| iOS | No permission required |
| Android | Declare `ACCESS_NETWORK_STATE` in `AndroidManifest.xml` |

Android manifest entry:

```xml
<uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />
```

## Device Identity

Read low-level device identity fields from the current platform.

| | iOS / tvOS | Android |
|---|---|---|
| API | `UIDevice` | `Build`, `Settings.Global`, `Settings.Secure` |

```swift
import SkipDevice

let identity = DeviceIdentity.current
print(identity.name ?? "Unnamed device")
print(identity.model ?? "Unknown model")
```

`vendorIdentifier` maps to `UIDevice.identifierForVendor` on Apple platforms and `Settings.Secure.ANDROID_ID` on Android. Treat it as privacy-sensitive app data; app-specific policy, disclosure, and storage choices remain app-owned.

### DeviceIdentity Properties

| Property | Description |
|---|---|
| `name` | User-visible device name when the platform exposes one |
| `model` | Platform model string |
| `localizedModel` | Localized Apple model string when available |
| `systemName` | Platform operating system name |
| `systemVersion` | Platform operating system version |
| `vendorIdentifier` | App/vendor-scoped stable identifier when available |
| `manufacturer` | Device manufacturer, such as `Apple`, `Google`, or `Samsung` |
| `brand` | Android `Build.BRAND` when available |
| `device` | Android `Build.DEVICE` when available |
| `product` | Android `Build.PRODUCT` when available |

## Language Preferences

Read the user's preferred languages in priority order as BCP-47 tags.

```swift
import SkipDevice

let languages = DeviceLanguagePreferences.current
// For example: ["en-US", "fr-CA"]
```

## Location

Access the device's geographic location via GPS, network, and fused providers. Provides latitude, longitude, altitude, speed, course, and accuracy information.

| | iOS | Android |
|---|---|---|
| API | [CLLocationManager](https://developer.apple.com/documentation/corelocation/cllocationmanager) | [LocationManager](https://developer.android.com/reference/android/location/LocationManager) (FUSED_PROVIDER) |

### Single Location Request

```swift
import SkipDevice

let provider = LocationProvider()
let location = try await provider.fetchCurrentLocation()
print("lat: \(location.latitude), lon: \(location.longitude), alt: \(location.altitude)")
```

### Continuous Location Updates

```swift
import SwiftUI
import SkipKit // for PermissionManager
import SkipDevice

struct LocationView: View {
    @State var event: LocationEvent?
    @State var errorMessage: String?

    var body: some View {
        VStack {
            if let event = event {
                Text("Latitude: \(event.latitude)")
                Text("Longitude: \(event.longitude)")
                Text("Altitude: \(event.altitude) m")
                Text("Speed: \(event.speed) m/s")
                Text("Course: \(event.course)")
                Text("Accuracy: \(event.horizontalAccuracy) m")
            } else if let errorMessage = errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            } else {
                ProgressView()
            }
        }
        .task {
            let status = await PermissionManager.requestLocationPermission(precise: true, always: false)
            guard status.isAuthorized == true else {
                errorMessage = "Location permission denied"
                return
            }

            let provider = LocationProvider()
            do {
                for try await event in provider.monitor() {
                    self.event = event
                }
            } catch {
                errorMessage = "\(error)"
            }
        }
    }
}
```

### LocationEvent Properties

| Property | Type | Description |
|---|---|---|
| `latitude` | `Double` | Latitude in degrees |
| `longitude` | `Double` | Longitude in degrees |
| `horizontalAccuracy` | `Double` | Horizontal accuracy in meters |
| `altitude` | `Double` | Altitude (Mean Sea Level) in meters |
| `ellipsoidalAltitude` | `Double` | Ellipsoidal altitude in meters |
| `verticalAccuracy` | `Double` | Vertical accuracy in meters |
| `speed` | `Double` | Speed in meters per second |
| `speedAccuracy` | `Double` | Speed accuracy in meters per second |
| `course` | `Double` | Course/bearing in degrees |
| `courseAccuracy` | `Double` | Course accuracy in degrees |
| `timestamp` | `TimeInterval` | Event timestamp |

### Location Permissions

Location requires both a metadata declaration and a runtime permission request on both platforms. Use [SkipKit](https://github.com/skiptools/skip-kit)'s `PermissionManager` for cross-platform runtime permission handling.

| Platform | Requirement |
|---|---|
| iOS | Declare `NSLocationWhenInUseUsageDescription` in `Darwin/AppName.xcconfig` |
| Android | Declare `ACCESS_FINE_LOCATION` and/or `ACCESS_COARSE_LOCATION` in `AndroidManifest.xml` |
| Both | Request permission at runtime via `PermissionManager.requestLocationPermission()` |

iOS xcconfig entry:

```
INFOPLIST_KEY_NSLocationWhenInUseUsageDescription = "This app uses your location to …"
```

Android manifest entries:

```xml
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>
<uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION"/>
```

## Geocoding

Convert coordinates into place names and addresses (reverse geocoding), and place names or addresses into coordinates (forward geocoding).

| | iOS | Android |
|---|---|---|
| API | [MKReverseGeocodingRequest](https://developer.apple.com/documentation/mapkit/mkreversegeocodingrequest) / [MKGeocodingRequest](https://developer.apple.com/documentation/mapkit/mkgeocodingrequest) on iOS 26+, [CLGeocoder](https://developer.apple.com/documentation/corelocation/clgeocoder) on earlier versions | [Geocoder](https://developer.android.com/reference/android/location/Geocoder) (listener API on API 33+, blocking API on a background thread below that) |

`CLGeocoder` is deprecated from iOS 26 in favor of MapKit, so it is only used on earlier versions.
The MapKit path is compiled only with Xcode 26 or later (Swift 6.2); older Xcode versions build the `CLGeocoder` path alone.

### Reverse Geocoding

```swift
import SkipDevice

let location = try await LocationProvider().fetchCurrentLocation()
let places = try await GeocodingProvider().reverseGeocode(latitude: location.latitude, longitude: location.longitude, maxResults: 1)
if let place = places.first {
    print("\(place.subLocality ?? ""), \(place.locality ?? "")")
}
```

### Forward Geocoding

```swift
import SkipDevice

let places = try await GeocodingProvider().geocode(address: "Koramangala, Bengaluru", maxResults: 5)
for place in places {
    print("\(place.formattedAddress ?? ""): \(place.latitude), \(place.longitude)")
}
```

Both methods take a `maxResults` (default 5) and return an empty array when nothing matches.
iOS usually returns a single place for a reverse lookup, and returns a named place (such as "North Atlantic Ocean") where Android returns nothing.
Geocoding services are rate-limited on both platforms, so debounce lookups made while the user is typing.
`isAvailable` is `false` on Android devices without a geocoding backend (such as devices without Google Play services).

### Geocoding Errors

Every failed lookup throws a `GeocodingError` on both platforms; cancelling the task still throws a cancellation error.
Its `code` says what went wrong:

| Code | Meaning | iOS source | Android source |
|---|---|---|---|
| `.network` | The service could not be reached | `CLError.network`, `MKError.serverFailure`, `URLError` | `IOException`, `GeocodeListener.onError` |
| `.throttled` | Too many requests; try again later | `MKError.loadingThrottled` (iOS 26+) | – |
| `.invalidInput` | The request was invalid, such as a coordinate out of range | checked before the lookup | `IllegalArgumentException` |
| `.unavailable` | The device has no geocoding service | – | `Geocoder.isPresent()` is `false` |
| `.unknown` | Any other failure | other `CLError` / `MKError` | other exceptions |

Before iOS 26, `CLGeocoder` reports rate limiting and rejected requests as `CLError.network`, so they surface as `.network`.

```swift
do {
    let places = try await GeocodingProvider().geocode(address: query)
} catch let error as GeocodingError where error.code == .network {
    // offline: try again later
}
```

### GeocodedPlace Properties

Apart from the coordinate, every property is optional, and which ones are set depends on the place.

| Property | Type | Description |
|---|---|---|
| `latitude` | `Double` | Latitude in degrees |
| `longitude` | `Double` | Longitude in degrees |
| `name` | `String?` | Name of the place, landmark, or street address |
| `formattedAddress` | `String?` | Full address on a single line |
| `subLocality` | `String?` | Neighborhood or district |
| `locality` | `String?` | City |
| `administrativeArea` | `String?` | State or province |
| `postalCode` | `String?` | Postal or ZIP code |
| `country` | `String?` | Localized country name |
| `countryCode` | `String?` | ISO 3166-1 alpha-2 country code |

Platform differences:

- `administrativeArea` is the full name on Android (`"Karnataka"`), but usually the abbreviation on iOS (`"KA"`).
- On iOS 26+, MapKit's new address types have no separate neighborhood, state, or postal code. These three fields are read from `MKMapItem.placemark`, which is deprecated in iOS 26 but still provided; they will be `nil` if a future iOS stops providing it.
- Android's `Address.featureName` is often only a house number or postal code. In that case `name` is the house number and street (`"221 80 Feet Road"`), or the start of the first address line when there is no street.

### Geocoding Permissions

Geocoding does not require location permission. It does require network access, so Android apps must declare:

```xml
<uses-permission android:name="android.permission.INTERNET"/>
```

## Application Runtime Events

Monitor app lifecycle and memory pressure events through a single API on both platforms.

| | iOS / tvOS | Android |
|---|---|---|
| Lifecycle API | `UIApplication` notifications | `Application.ActivityLifecycleCallbacks` |
| Memory API | `UIApplication.didReceiveMemoryWarningNotification` | `ComponentCallbacks2` |

```swift
import SkipDevice

let provider = ApplicationRuntimeProvider()

Task {
    for await event in provider.monitorLifecycle() {
        print("event: \(event.kind.rawValue), phase: \(event.phase.rawValue)")
    }
}

Task {
    for await event in provider.monitorMemoryPressure() {
        print("memory pressure: \(event.level.rawValue)")
    }
}
```

`event.kind` preserves an iOS-style lifecycle event name where possible, while `event.phase` gives callers a normalized foreground/background phase. Call `provider.stop()` when the owning feature no longer needs runtime events. Unsupported Apple platforms compile and report `.unknown` lifecycle phase with no platform callbacks.

Android memory pressure maps `onLowMemory`, `TRIM_MEMORY_RUNNING_CRITICAL`, and `TRIM_MEMORY_COMPLETE` to `.critical`; other trim-memory pressure callbacks map to `.warning`.

### Runtime Event Values

| Type | Values |
|---|---|
| `ApplicationLifecyclePhase` | `active`, `inactive`, `background`, `terminated`, `unknown` |
| `ApplicationLifecycleEventKind` | `didBecomeActive`, `willResignActive`, `didEnterBackground`, `willTerminate`, `unknown` |
| `MemoryPressureLevel` | `warning`, `critical` |

`monitorLifecycle()` immediately yields the most recently known lifecycle event. On Android this is initially `.unknown` until an activity lifecycle callback is observed. On Apple platforms, the initial phase is read from `UIApplication.shared.applicationState` when available on the main thread; otherwise it starts as `.unknown`.

## Background Activity

Begin and end finite user-visible background work. This is not a guarantee of indefinite execution: the app still owns completing work promptly and ending the activity.

```swift
import SkipDevice

let identifier = try await BackgroundActivity.begin(BackgroundActivityRequest(
    name: "Syncing media",
    reason: BackgroundActivityReason.localNetworkTransfer,
    detail: "Keeping the transfer active"
))

await performTransfer()
await BackgroundActivity.end(identifier)
```

Use `do` / `catch` or task cancellation handling in app code so `BackgroundActivity.end(_:)` runs on success, failure, and cancellation.

### BackgroundActivityRequest Properties

| Property | Default | Description |
|---|---|---|
| `name` | Required | User-visible activity name |
| `reason` | `shortCriticalWork` | Platform reason used to choose the Android foreground-service type |
| `detail` | Empty string | Optional user-visible detail for the Android foreground notification |
| `notificationChannelID` | `tools.skip.device.background_activity` | Android notification channel identifier |
| `notificationID` | `41001` | Android foreground notification identifier |
| `notificationIconResourceName` | `ic_notification` | Android drawable resource name for the foreground notification icon |
| `requiresAndroidWakeLock` | `false` | Keeps the CPU awake on Android while this activity runs. Requires `android.permission.WAKE_LOCK`. |

### Background Activity Reasons

| Reason | Android foreground service type |
|---|---|
| `localNetworkTransfer` | `dataSync` |
| `mediaProcessing` | `mediaProcessing` on Android 15+, `dataSync` on older Android versions |
| `connectedDeviceTransfer` | `connectedDevice` |
| `shortCriticalWork` | `shortService` when available, `dataSync` on older Android versions |

On iOS and tvOS, `BackgroundActivity` wraps `UIApplication.beginBackgroundTask(withName:expirationHandler:)` and `UIApplication.endBackgroundTask(_:)`.

On Android, `BackgroundActivity` starts `skip.device.BackgroundActivityService` as a foreground service. Android 15 limits `dataSync` and `mediaProcessing` foreground services to 6 hours per 24 hours; the service implements `Service.onTimeout(int, int)` and stops promptly when Android reports a timeout.

### Android wake locks and activity status

Set `requiresAndroidWakeLock: true` when a transfer needs the CPU to stay awake. On Android,
`begin` returns the activity identifier after the service enters the foreground and acquires
any requested lock. It throws on startup failure or a ten-second acknowledgement timeout.
Overlapping requests combine their service types and share one lock until the last request
that needs it ends.

```swift
let request = BackgroundActivityRequest(name: "Transfer", reason: .localNetworkTransfer,
                                        notificationID: 42, requiresAndroidWakeLock: true)
let activityID = try await BackgroundActivity.begin(request)
let status = BackgroundActivity.androidStatus(for: activityID)
// End the activity when the transfer finishes, including on error or cancellation.
await BackgroundActivity.end(activityID)
```

For an identifier returned by `begin`, `androidStatus(for:)` reports `"running"`, `"ended"`,
or a diagnostic beginning with `"failed:"` if the service timed out or was destroyed.
An unknown identifier returns `"ended"` on Android. Apple platforms return `"unavailable"`.

### Android foreground notifications

Call `skip.device.AndroidBackgroundActivityNotifications` on the Android main thread. Use
the integer `notificationID` from the request (42 above). The string `activityID` returned
by `begin` identifies the activity for `androidStatus(for:)` and `end(_:)`.

| Method | Effect |
|---|---|
| `register(id, customize)` | Installs or replaces the callback and refreshes an active notification. The callback takes a `NotificationCompat.Builder` and returns an Android `Notification`. |
| `refresh(id)` | Rebuilds the notification after its content changes. An inactive ID does not start the service. |
| `remove(id)` | Removes the callback and restores default rendering for that ID. |

An active customized notification takes priority over ordinary requests sharing the service.
For lock-screen media controls, the app owns the media session, its playback state, and its
playback actions. A Kotlin host or transpiled Swift code can attach that session to the
foreground notification. For example, call this Swift helper on the Android main thread:

```swift
#if SKIP
import android.app.Notification
import android.content.Context
import android.media.session.MediaSession
import skip.device.AndroidBackgroundActivityNotifications

func registerMediaNotification(_ id: Int, context: Context, token: MediaSession.Token) {
    AndroidBackgroundActivityNotifications.register(id) { base in
        let builder = Notification.Builder.recoverBuilder(context, base.build())
        return builder.setStyle(Notification.MediaStyle().setMediaSession(token)).build()
    }
}
#endif
```

In a Skip Fuse app, native Swift can call a bridged helper that owns this Android code.

### Background Activity Android Manifest

Apps using `BackgroundActivity` must declare the foreground service and the service-type permissions needed by their chosen reasons:

```xml
<!-- Include when a request uses requiresAndroidWakeLock. -->
<uses-permission android:name="android.permission.WAKE_LOCK" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_DATA_SYNC" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_CONNECTED_DEVICE" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PROCESSING" />

<application>
    <service
        android:name="skip.device.BackgroundActivityService"
        android:exported="false"
        android:foregroundServiceType="dataSync|mediaProcessing|connectedDevice|shortService" />
</application>
```

`shortService` does not have a type-specific permission, but it still requires `FOREGROUND_SERVICE`. `connectedDevice` has additional Android runtime prerequisites depending on the device transport, such as Bluetooth, NFC, USB, or network-change capabilities. The app owns any extra runtime permissions required for its use case.

The default Android notification icon resource is `ic_notification`. Apps can provide a different drawable resource through `BackgroundActivityRequest.notificationIconResourceName`. Notification text, icon design, Android notification permission flow, and Google Play foreground-service policy justification remain app-owned.

## Motion Sensors

The accelerometer, gyroscope, magnetometer, and barometer share a common iOS permission requirement and usage pattern. On Android, motion sensors do not require any runtime permissions.

### Motion Permissions

| Platform | Requirement |
|---|---|
| iOS | Declare `NSMotionUsageDescription` in `Darwin/AppName.xcconfig` (no runtime request needed) |
| Android | No permission required for accelerometer, gyroscope, or magnetometer. Barometer requires a `<uses-feature>` declaration. |

iOS xcconfig entry:

```
INFOPLIST_KEY_NSMotionUsageDescription = "This app uses motion sensors to …"
```

## Accelerometer

Measures acceleration force on three axes in G's (gravitational force units, where 1G = 9.81 m/s). At rest face-up, the device reports approximately (0, 0, -1) G.

| | iOS | Android |
|---|---|---|
| API | [CMMotionManager.startAccelerometerUpdates](https://developer.apple.com/documentation/coremotion/cmmotionmanager/startaccelerometerupdates(to:withhandler:)) | [Sensor.TYPE_ACCELEROMETER](https://developer.android.com/reference/android/hardware/SensorEvent#sensor.type_accelerometer:) |
| Units | G's | m/s (converted to G's by SkipDevice) |

```swift
import SwiftUI
import SkipDevice

struct AccelerometerView: View {
    @State var event: AccelerometerEvent?

    var body: some View {
        VStack {
            if let event = event {
                Text("X: \(event.x) G")
                Text("Y: \(event.y) G")
                Text("Z: \(event.z) G")
            }
        }
        .task {
            let provider = AccelerometerProvider()
            guard provider.isAvailable else { return }
            provider.updateInterval = 0.1
            do {
                for try await event in provider.monitor() {
                    self.event = event
                }
            } catch {
                logger.error("accelerometer error: \(error)")
            }
        }
    }
}
```

### AccelerometerEvent Properties

| Property | Type | Description |
|---|---|---|
| `x` | `Double` | X-axis acceleration in G's |
| `y` | `Double` | Y-axis acceleration in G's |
| `z` | `Double` | Z-axis acceleration in G's |
| `timestamp` | `TimeInterval` | Event timestamp (seconds since boot) |

## Gyroscope

Measures angular rotation rate on three axes in radians per second.

| | iOS | Android |
|---|---|---|
| API | [CMMotionManager.startGyroUpdates](https://developer.apple.com/documentation/coremotion/cmmotionmanager/startgyroupdates(to:withhandler:)) | [Sensor.TYPE_GYROSCOPE](https://developer.android.com/reference/android/hardware/SensorEvent#sensor.type_gyroscope:) |
| Units | rad/s | rad/s |

```swift
import SwiftUI
import SkipDevice

struct GyroscopeView: View {
    @State var event: GyroscopeEvent?

    var body: some View {
        VStack {
            if let event = event {
                Text("X: \(event.x) rad/s")
                Text("Y: \(event.y) rad/s")
                Text("Z: \(event.z) rad/s")
            }
        }
        .task {
            let provider = GyroscopeProvider()
            guard provider.isAvailable else { return }
            provider.updateInterval = 0.1
            do {
                for try await event in provider.monitor() {
                    self.event = event
                }
            } catch {
                logger.error("gyroscope error: \(error)")
            }
        }
    }
}
```

### GyroscopeEvent Properties

| Property | Type | Description |
|---|---|---|
| `x` | `Double` | Angular speed around the x-axis in rad/s |
| `y` | `Double` | Angular speed around the y-axis in rad/s |
| `z` | `Double` | Angular speed around the z-axis in rad/s |
| `timestamp` | `TimeInterval` | Event timestamp (seconds since boot) |

## Magnetometer

Measures the ambient magnetic field on three axes in microteslas. Returns calibrated values with device bias removed on both platforms. Useful for compass headings and magnetic field detection.

| | iOS | Android |
|---|---|---|
| API | [CMDeviceMotion.magneticField](https://developer.apple.com/documentation/coremotion/cmdevicemotion/magneticfield) (calibrated) | [Sensor.TYPE_MAGNETIC_FIELD](https://developer.android.com/reference/android/hardware/SensorEvent#sensor.type_magnetic_field:) (calibrated) |
| Units | microteslas | microteslas |

Earth's magnetic field strength is typically 25-65 microteslas. Both platforms return calibrated geomagnetic field values with the device's own magnetic bias (hard iron distortion) removed.

```swift
import SwiftUI
import SkipDevice

struct MagnetometerView: View {
    @State var event: MagnetometerEvent?

    var heading: Double {
        guard let event = event else { return 0 }
        let angle = atan2(event.y, event.x) * 180.0 / .pi
        return angle < 0 ? angle + 360 : angle
    }

    var body: some View {
        VStack {
            if let event = event {
                Text("X: \(event.x) uT")
                Text("Y: \(event.y) uT")
                Text("Z: \(event.z) uT")
                Text("Heading: \(heading)")
            }
        }
        .task {
            let provider = MagnetometerProvider()
            guard provider.isAvailable else { return }
            provider.updateInterval = 0.1
            do {
                for try await event in provider.monitor() {
                    self.event = event
                }
            } catch {
                logger.error("magnetometer error: \(error)")
            }
        }
    }
}
```

### MagnetometerEvent Properties

| Property | Type | Description |
|---|---|---|
| `x` | `Double` | X-axis magnetic field in microteslas |
| `y` | `Double` | Y-axis magnetic field in microteslas |
| `z` | `Double` | Z-axis magnetic field in microteslas |
| `timestamp` | `TimeInterval` | Event timestamp (seconds since boot) |

## Barometer

Measures atmospheric pressure in kilopascals (kPa) and tracks relative altitude changes in meters since monitoring began.

| | iOS | Android |
|---|---|---|
| API | [CMAltimeter](https://developer.apple.com/documentation/coremotion/cmaltimeter) | [Sensor.TYPE_PRESSURE](https://developer.android.com/reference/android/hardware/SensorEvent#sensor.type_pressure:) |
| Pressure units | kPa | hPa (converted to kPa by SkipDevice) |
| Altitude | Relative meters since start | Computed via [SensorManager.getAltitude](https://developer.android.com/reference/android/hardware/SensorManager#getAltitude(float,%20float)) |

Standard atmospheric pressure at sea level is approximately 101.325 kPa.

```swift
import SwiftUI
import SkipDevice

struct BarometerView: View {
    @State var event: BarometerEvent?

    var body: some View {
        VStack {
            if let event = event {
                Text("Pressure: \(event.pressure) kPa")
                Text("Relative altitude: \(event.relativeAltitude) m")
            }
        }
        .task {
            let provider = BarometerProvider()
            guard provider.isAvailable else { return }
            provider.updateInterval = 0.5
            do {
                for try await event in provider.monitor() {
                    self.event = event
                }
            } catch {
                logger.error("barometer error: \(error)")
            }
        }
    }
}
```

### BarometerEvent Properties

| Property | Type | Description |
|---|---|---|
| `pressure` | `Double` | Atmospheric pressure in kilopascals (kPa) |
| `relativeAltitude` | `Double` | Altitude change in meters since monitoring started |
| `timestamp` | `TimeInterval` | Event timestamp |

### Barometer Permissions

| Platform | Requirement |
|---|---|
| iOS | `NSMotionUsageDescription` (same as other motion sensors) |
| Android | Declare sensor feature in `AndroidManifest.xml` |

Android manifest entry:

```xml
<uses-feature android:name="android.hardware.sensor.barometer" android:required="false" />
```

Set `android:required="false"` so the app can still be installed on devices without a barometer.

## Permissions Summary

| Capability | iOS Declaration | iOS Runtime | Android Declaration | Android Runtime |
|---|---|---|---|---|
| Network Reachability, Wi-Fi and VPN Status | None | None | `ACCESS_NETWORK_STATE` | None |
| Device Identity | None | None | None | None |
| Location | `NSLocationWhenInUseUsageDescription` | Yes (via `PermissionManager`) | `ACCESS_FINE_LOCATION` / `ACCESS_COARSE_LOCATION` | Yes (via `PermissionManager`) |
| Geocoding | None | None | `INTERNET` | None |
| Application Runtime Events | None | None | None | None |
| Background Activity | None | None | `FOREGROUND_SERVICE` plus selected service-type permissions, and `WAKE_LOCK` when requesting a wake lock | App-owned by use case |
| Accelerometer | `NSMotionUsageDescription` | None | None | None |
| Gyroscope | `NSMotionUsageDescription` | None | None | None |
| Magnetometer | `NSMotionUsageDescription` | None | None | None |
| Barometer | `NSMotionUsageDescription` | None | `uses-feature` (barometer) | None |

## API Reference

| API | Event / Value Type | Key Properties | `isAvailable` | `updateInterval` |
|---|---|---|---|---|
| `NetworkReachability` | -- | `.isNetworkReachable: Bool` (static) | -- | -- |
| `NetworkStatus` | `VPNStatus`, `Bool` | `vpnStatus()`, `isWiFiConnected()` (static, async) | -- | -- |
| `DeviceIdentity` | `DeviceIdentity` | `.current`, name, model, system, vendor, Android build fields | -- | -- |
| `LocationProvider` | `LocationEvent` | latitude, longitude, altitude, speed, course, accuracy | Yes | No (1s default) |
| `GeocodingProvider` | `GeocodedPlace` | `reverseGeocode(latitude:longitude:)`, `geocode(address:maxResults:)` | Yes | -- |
| `ApplicationRuntimeProvider` | `ApplicationLifecycleEvent`, `MemoryPressureEvent` | lifecycle phase/kind, memory pressure level | -- | -- |
| `BackgroundActivity` | `BackgroundActivityRequest` | `begin(_:)`, `end(_:)`, `androidStatus(for:)`, `requiresAndroidWakeLock` | -- | -- |
| `AndroidBackgroundActivityNotifications` | Android notification | `register`, `refresh`, `remove` by notification ID | -- | -- |
| `AccelerometerProvider` | `AccelerometerEvent` | x, y, z (G's) | Yes | Yes |
| `GyroscopeProvider` | `GyroscopeEvent` | x, y, z (rad/s) | Yes | Yes |
| `MagnetometerProvider` | `MagnetometerEvent` | x, y, z (microteslas) | Yes | Yes |
| `BarometerProvider` | `BarometerEvent` | pressure (kPa), relativeAltitude (m) | Yes | Yes |

Sensor providers share the same interface:

| Method / Property | Description |
|---|---|
| `init()` | Create a provider instance |
| `isAvailable: Bool` | Whether the sensor hardware is present |
| `updateInterval: TimeInterval?` | Set before calling `monitor()` |
| `monitor() -> AsyncThrowingStream` | Start streaming sensor events |
| `stop()` | Stop monitoring (also called automatically on `deinit` and task cancellation) |

## Building

This project is a Swift Package Manager module that uses the
[Skip](https://skip.dev) plugin to build the package for both iOS and Android.

## Testing

The module can be tested using the standard `swift test` command
or by running the test target for the macOS destination in Xcode,
which will run the Swift tests as well as the transpiled
Kotlin JUnit tests in the Robolectric Android simulation environment.

Parity testing can be performed with `skip test`,
which will output a table of the test results for both platforms.

## Contributing

We welcome contributions to this package in the form of enhancements and bug fixes.

The general flow for contributing to this and any other Skip package is:

1. Fork this repository and enable actions from the "Actions" tab
2. Check out your fork locally
3. When developing alongside a Skip app, add the package to a [shared workspace](https://skip.dev/docs/contributing) to see your changes incorporated in the app
4. Push your changes to your fork and ensure the CI checks all pass in the Actions tab
5. Add your name to the Skip [Contributor Agreement](https://github.com/skiptools/clabot-config)
6. Open a Pull Request from your fork with a description of your changes
