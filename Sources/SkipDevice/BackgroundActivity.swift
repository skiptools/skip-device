// Copyright 2025-2026 Skip
// SPDX-License-Identifier: MPL-2.0
#if !SKIP_BRIDGE
import Foundation
#if canImport(OSLog)
import OSLog
#endif
#if !SKIP
#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif
#else
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import java.util.concurrent.ConcurrentHashMap
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
#endif

private let backgroundActivityLogger: Logger = Logger(subsystem: "skip.device", category: "BackgroundActivity") // adb logcat '*:S' 'skip.device.BackgroundActivity:V'

/// Starts and ends finite user-visible background work.
public final class BackgroundActivity {
    private init() {
    }

    /// Begins a finite background activity and returns its identifier.
    public static func begin(_ request: BackgroundActivityRequest) async throws -> String {
        #if SKIP
        return try await BackgroundActivityAndroidHost.begin(request)
        #elseif canImport(UIKit) && !os(watchOS)
        return try await MainActor.run {
            let identifier = UUID().uuidString
            let task = UIApplication.shared.beginBackgroundTask(withName: request.name) {
                Task { @MainActor in
                    BackgroundActivityDarwinRegistry.shared.expire(identifier)
                }
            }
            guard task != .invalid else {
                throw BackgroundActivityError(errorDescription: "Unable to begin background activity.")
            }
            BackgroundActivityDarwinRegistry.shared.store(identifier: identifier, task: task)
            return identifier
        }
        #else
        throw BackgroundActivityError(errorDescription: "Background activity is not available on this platform.")
        #endif
    }

    /// Ends a background activity previously returned by `begin(_:)`.
    public static func end(_ identifier: String) async {
        #if SKIP
        BackgroundActivityAndroidHost.end(identifier)
        #elseif canImport(UIKit) && !os(watchOS)
        await MainActor.run {
            BackgroundActivityDarwinRegistry.shared.end(identifier)
        }
        #endif
    }

    /// Returns the Android service status for the identifier returned by `begin(_:)`.
    /// Unknown or ended identifiers return "ended" on Android. Apple platforms return "unavailable".
    public static func androidStatus(for identifier: String) -> String {
        #if SKIP
        return BackgroundActivityAndroidHost.states.get(identifier) ?? "ended"
        #else
        return "unavailable"
        #endif
    }

    #if SKIP
    static func serviceType(for reason: BackgroundActivityReason) -> Int {
        switch reason {
        case BackgroundActivityReason.localNetworkTransfer:
            return ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
        case BackgroundActivityReason.mediaProcessing:
            if Build.VERSION.SDK_INT >= 35 {
                return ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING
            }
            return ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
        case BackgroundActivityReason.connectedDeviceTransfer:
            return ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
        case BackgroundActivityReason.shortCriticalWork:
            if Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE {
                return ServiceInfo.FOREGROUND_SERVICE_TYPE_SHORT_SERVICE
            }
            return ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
        }
    }
    #endif
}

/// Describes a finite background activity.
public struct BackgroundActivityRequest: Hashable, Sendable {
    /// User-visible activity name.
    public var name: String
    /// The platform reason used to choose an Android foreground-service type.
    public var reason: BackgroundActivityReason
    /// Optional user-visible detail for the Android foreground notification.
    public var detail: String
    /// Android notification channel identifier.
    public var notificationChannelID: String
    /// Android foreground notification identifier.
    public var notificationID: Int
    /// Android drawable resource name for the foreground notification icon.
    public var notificationIconResourceName: String
    /// Keeps the CPU awake on Android while the activity runs. Requires android.permission.WAKE_LOCK.
    public var requiresAndroidWakeLock: Bool

    public init(
        name: String,
        reason: BackgroundActivityReason = BackgroundActivityReason.shortCriticalWork,
        detail: String = "",
        notificationChannelID: String = "tools.skip.device.background_activity",
        notificationID: Int = 41_001,
        notificationIconResourceName: String = "ic_notification",
        requiresAndroidWakeLock: Bool = false
    ) {
        self.name = name
        self.reason = reason
        self.detail = detail
        self.notificationChannelID = notificationChannelID
        self.notificationID = notificationID
        self.notificationIconResourceName = notificationIconResourceName
        self.requiresAndroidWakeLock = requiresAndroidWakeLock
    }
}

/// The reason a background activity needs additional runtime.
public enum BackgroundActivityReason: String, Hashable, Sendable {
    case localNetworkTransfer
    case mediaProcessing
    case connectedDeviceTransfer
    case shortCriticalWork
}

/// An error starting or managing a background activity.
public struct BackgroundActivityError: LocalizedError {
    public var errorDescription: String?

    public init(errorDescription: String?) {
        self.errorDescription = errorDescription
    }
}

#if !SKIP && canImport(UIKit) && !os(watchOS)
@MainActor
private final class BackgroundActivityDarwinRegistry: @unchecked Sendable {
    static let shared = BackgroundActivityDarwinRegistry()

    private let lock = NSLock()
    private var tasks: [String: UIBackgroundTaskIdentifier] = [:]

    private init() {
    }

    func store(identifier: String, task: UIBackgroundTaskIdentifier) {
        lock.lock()
        tasks[identifier] = task
        lock.unlock()
    }

    func end(_ identifier: String) {
        lock.lock()
        let task = tasks.removeValue(forKey: identifier)
        lock.unlock()
        if let task {
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    func expire(_ identifier: String) {
        end(identifier)
    }
}
#endif

#if SKIP
private enum BackgroundActivityAndroidHost {
    static let states: ConcurrentHashMap<String, String> = ConcurrentHashMap<String, String>()

    static func begin(_ request: BackgroundActivityRequest) async throws -> String {
        guard !request.name.isEmpty, request.notificationID != 0 else {
            throw BackgroundActivityError(errorDescription: "A foreground activity needs a name and a nonzero notification ID.")
        }
        let identifier = UUID().uuidString
        let context = ProcessInfo.processInfo.androidContext.applicationContext
        let intent = BackgroundActivityService.intent(context: context)
        intent.setAction(BackgroundActivityService.actionBegin)
        intent.putExtra(BackgroundActivityService.extraIdentifier, identifier)
        intent.putExtra(BackgroundActivityService.extraName, request.name)
        intent.putExtra(BackgroundActivityService.extraReason, request.reason.rawValue)
        intent.putExtra(BackgroundActivityService.extraDetail, request.detail)
        intent.putExtra(BackgroundActivityService.extraChannelID, request.notificationChannelID)
        intent.putExtra(BackgroundActivityService.extraNotificationID, request.notificationID)
        intent.putExtra(BackgroundActivityService.extraIconResourceName, request.notificationIconResourceName)
        intent.putExtra(BackgroundActivityService.extraWakeLock, request.requiresAndroidWakeLock)
        states.put(identifier, "starting")
        var dispatched = false
        do {
            // Channel registration can involve package lookups and Binder calls. Do it before the promotion deadline starts.
            BackgroundActivityService.createNotificationChannel(request.notificationChannelID, context: context)
            intent.putExtra(BackgroundActivityService.extraChannelPrepared, true)
            ContextCompat.startForegroundService(context, intent)
            dispatched = true
            // Wait for the service to enter the foreground before returning.
            for _ in 0..<100 {
                try await Task.sleep(nanoseconds: 100_000_000)
                let state = states.get(identifier) ?? "ended"
                if state == "running" { return identifier }
                if state != "starting" {
                    throw BackgroundActivityError(errorDescription: state)
                }
            }
            throw BackgroundActivityError(errorDescription: "Foreground service startup timed out")
        } catch {
            if dispatched {
                if !states.replace(identifier, "starting", "cancelled") {
                    states.replace(identifier, "running", "cancelled")
                }
                end(identifier)
            } else {
                states.remove(identifier)
            }
            throw BackgroundActivityError(errorDescription: "Unable to begin background activity: \(error)")
        }
    }

    static func end(_ identifier: String) {
        let context = ProcessInfo.processInfo.androidContext.applicationContext
        let intent = BackgroundActivityService.intent(context: context)
        intent.setAction(BackgroundActivityService.actionEnd)
        intent.putExtra(BackgroundActivityService.extraIdentifier, identifier)
        // Failed/destroyed activities no longer own service resources.
        guard let state = states.get(identifier) else { return }
        if state.hasPrefix("failed:") {
            states.remove(identifier)
            return
        }
        if (try? context.startService(intent)) == nil {
            BackgroundActivityService.endLocally(identifier)
        }
    }
}

/// Generic foreground service backing Android background activities.
class BackgroundActivityService: Service {
    static let actionBegin = "tools.skip.device.background_activity.BEGIN"
    static let actionEnd = "tools.skip.device.background_activity.END"
    static let extraWakeLock = "tools.skip.device.background_activity.wake_lock"
    static let extraIdentifier = "tools.skip.device.background_activity.identifier"
    static let extraName = "tools.skip.device.background_activity.name"
    static let extraReason = "tools.skip.device.background_activity.reason"
    static let extraDetail = "tools.skip.device.background_activity.detail"
    static let extraChannelID = "tools.skip.device.background_activity.channel_id"
    static let extraChannelPrepared = "tools.skip.device.background_activity.channel_prepared"
    static let extraNotificationID = "tools.skip.device.background_activity.notification_id"
    static let extraIconResourceName = "tools.skip.device.background_activity.icon_resource_name"

    // Accessed only on the service's main thread.
    private static var current: BackgroundActivityService?
    private var lastStartId = 0
    private var activeRequests: [String: BackgroundActivityRequest] = [:]
    private var wakeLock: PowerManager.WakeLock?

    override init() {
        super.init()
    }

    static func intent(context: Context) -> Intent {
        let intent = Intent()
        intent.setClassName(context, "skip.device.BackgroundActivityService")
        return intent
    }

    override func onBind(intent: Intent?) -> IBinder? {
        return nil
    }

    override func onStartCommand(intent: Intent?, flags: Int, startId: Int) -> Int {
        lastStartId = startId
        guard let intent else {
            return Service.START_NOT_STICKY
        }

        let action = intent.getAction()
        let identifier = intent.getStringExtra(Self.extraIdentifier) ?? ""
        if action == Self.actionBegin {
            beginActivity(identifier, intent: intent, startId: startId)
        } else if action == Self.actionEnd {
            BackgroundActivityAndroidHost.states.remove(identifier)
            finishActivity(identifier, startId: startId)
        }

        return Service.START_NOT_STICKY
    }

    /// An undelivered END has no start ID. Use the latest delivered ID so a queued BEGIN survives.
    static func endLocally(_ identifier: String) {
        Handler(Looper.getMainLooper()).post {
            if let service = Self.current, service.activeRequests[identifier] != nil {
                service.finishActivity(identifier, startId: service.lastStartId)
            }
            BackgroundActivityAndroidHost.states.remove(identifier)
        }
    }

    /// Honor the foreground start even when the caller cancelled or its process died before delivery.
    private func beginActivity(_ identifier: String, intent: Intent, startId: Int) {
        let request = request(from: intent)
        let needsPromotion = activeRequests.isEmpty
        let states = BackgroundActivityAndroidHost.states
        do {
            // A pending intent from an older caller may predate channel registration at dispatch.
            if !intent.getBooleanExtra(Self.extraChannelPrepared, false) {
                Self.createNotificationChannel(request.notificationChannelID, context: self)
            }
            if needsPromotion {
                let notification = NotificationCompat.Builder(self, request.notificationChannelID)
                    .setSmallIcon(android.R.drawable.stat_sys_upload)
                    .setContentTitle(request.name)
                    .setOngoing(true)
                    .build()
                promote(request.notificationID, notification, BackgroundActivity.serviceType(for: request.reason))
            }
            guard states.get(identifier) == "starting" else {
                if needsPromotion { stopSelf(startId) }
                return
            }
            activeRequests[identifier] = request
            if !needsPromotion {
                try startForeground(for: preferredRequest(fallback: request))
            }
            updateWakeLock()
            guard states.replace(identifier, "starting", "running") else {
                finishActivity(identifier, startId: startId)
                return
            }
            if needsPromotion {
                // Add the launch intent, app icon and optional custom controls after promotion.
                Handler(Looper.getMainLooper()).post {
                    if self.activeRequests.count == 1 && self.activeRequests[identifier] != nil {
                        try? self.startForeground(for: request)
                    }
                }
            }
        } catch {
            states.replace(identifier, "starting", "failed: \(error)")
            finishActivity(identifier, startId: startId)
        }
    }

    /// Release this request without stopping a newer start already queued by Android.
    private func finishActivity(_ identifier: String, startId: Int) {
        activeRequests[identifier] = nil
        updateWakeLock()
        if let request = activeRequests.values.first {
            try? startForeground(for: preferredRequest(fallback: request))
        } else {
            stopSelf(startId)
        }
    }

    override func onTimeout(startId: Int) {
        terminateActivities("Foreground service timed out")
        stopSelf(startId)
    }

    override func onTimeout(startId: Int, fgsType: Int) {
        terminateActivities("Foreground service timed out")
        stopSelf(startId)
    }

    private func request(from intent: Intent) -> BackgroundActivityRequest {
        let name = intent.getStringExtra(Self.extraName) ?? getPackageName()
        let reasonRawValue = intent.getStringExtra(Self.extraReason) ?? BackgroundActivityReason.shortCriticalWork.rawValue
        let reason = BackgroundActivityReason(rawValue: reasonRawValue) ?? BackgroundActivityReason.shortCriticalWork
        let detail = intent.getStringExtra(Self.extraDetail) ?? ""
        let channelID = intent.getStringExtra(Self.extraChannelID) ?? "tools.skip.device.background_activity"
        let notificationID = intent.getIntExtra(Self.extraNotificationID, 41_001)
        let iconResourceName = intent.getStringExtra(Self.extraIconResourceName) ?? "ic_notification"
        return BackgroundActivityRequest(
            name: name,
            reason: reason,
            detail: detail,
            notificationChannelID: channelID,
            notificationID: notificationID,
            notificationIconResourceName: iconResourceName,
            requiresAndroidWakeLock: intent.getBooleanExtra(Self.extraWakeLock, false)
        )
    }

    override func onCreate() {
        super.onCreate()
        Self.current = self
        AndroidBackgroundActivityNotifications.onRefresh = { id in
            if let request = self.activeRequests.values.first(where: { $0.notificationID == id }) {
                try? self.startForeground(for: self.preferredRequest(fallback: request))
            }
        }
    }

    override func onDestroy() {
        Self.current = nil
        AndroidBackgroundActivityNotifications.onRefresh = nil
        terminateActivities("Foreground service destroyed")
        super.onDestroy()
    }

    private func terminateActivities(_ reason: String) {
        for identifier in activeRequests.keys {
            BackgroundActivityAndroidHost.states.put(identifier, "failed: \(reason)")
        }
        activeRequests.removeAll()
        updateWakeLock()
    }

    private func updateWakeLock() {
        if activeRequests.values.contains(where: { $0.requiresAndroidWakeLock }) {
            if wakeLock == nil {
                let manager = getSystemService(Context.POWER_SERVICE) as PowerManager
                let lock = manager.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "skip.device:BackgroundActivity")
                lock.setReferenceCounted(false)
                lock.acquire()
                wakeLock = lock
            }
        } else if let lock = wakeLock {
            if lock.isHeld() { lock.release() }
            wakeLock = nil
        }
    }

    /// Keep an active customized notification visible when another activity starts or ends.
    private func preferredRequest(fallback: BackgroundActivityRequest) -> BackgroundActivityRequest {
        return activeRequests.values.first(where: { AndroidBackgroundActivityNotifications.isCustomized($0.notificationID) }) ?? fallback
    }

    private func startForeground(for request: BackgroundActivityRequest) throws {
        let notification = AndroidBackgroundActivityNotifications.build(request.notificationID, notificationBuilder(for: request))
        var serviceType = 0
        for active in activeRequests.values {
            serviceType = serviceType | BackgroundActivity.serviceType(for: active.reason)
        }
        promote(request.notificationID, notification, serviceType)
    }

    private func promote(_ id: Int, _ notification: android.app.Notification, _ serviceType: Int) {
        if Build.VERSION.SDK_INT >= 35 {
            // ServiceCompat masks out Android 15's mediaProcessing flag.
            startForeground(id, notification, serviceType)
        } else {
            ServiceCompat.startForeground(self, id, notification, serviceType)
        }
    }

    /// Register the persistent notification channel before asking Android to start the service.
    static func createNotificationChannel(_ channelID: String, context: Context) {
        if Build.VERSION.SDK_INT >= Build.VERSION_CODES.O {
            let notificationManager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            let appName = context.getApplicationInfo().loadLabel(context.getPackageManager()).toString()
            notificationManager.createNotificationChannel(NotificationChannel(channelID, appName, NotificationManager.IMPORTANCE_LOW))
        }
    }

    private func notificationBuilder(for request: BackgroundActivityRequest) -> NotificationCompat.Builder {
        let builder = NotificationCompat.Builder(self, request.notificationChannelID)
        builder.setContentTitle(request.name)
        builder.setOngoing(true)
        builder.setSmallIcon(notificationIconResourceID(named: request.notificationIconResourceName))

        if !request.detail.isEmpty {
            builder.setContentText(request.detail)
        }
        if let launchIntent = getPackageManager().getLaunchIntentForPackage(getPackageName()) {
            let flags = PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT
            let pendingIntent = PendingIntent.getActivity(self, request.notificationID, launchIntent, flags)
            builder.setContentIntent(pendingIntent)
        }
        return builder
    }

    private func notificationIconResourceID(named name: String) -> Int {
        var resourceID = getResources().getIdentifier(name, "drawable", getPackageName())
        if resourceID == 0 {
            resourceID = getResources().getIdentifier("ic_notification", "drawable", getPackageName())
        }
        if resourceID == 0 {
            resourceID = getResources().getIdentifier("ic_launcher", "mipmap", getPackageName())
        }
        if resourceID == 0 {
            resourceID = android.R.drawable.stat_sys_upload
        }
        return resourceID
    }
}
#endif

#endif
