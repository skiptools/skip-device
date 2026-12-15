// Copyright 2026-2026 Skip
// SPDX-License-Identifier: MPL-2.0
#if !SKIP_BRIDGE
import Foundation
#if SKIP
import android.content.Context
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import androidx.core.content.ContextCompat
#else
import Network
#endif

/// Evidence of a VPN on the app's default network at the time of a check.
public enum VPNStatus: String, Sendable {
    /// The check found evidence of a VPN. Android explicitly reports a VPN transport.
    /// On Apple platforms, the preferred interface has type `.other`, which can
    /// indicate a virtual or unrecognized interface even when no VPN is active.
    case detected
    /// The check found no VPN evidence. Individual destinations may still use a VPN.
    case notDetected
    /// The app could not inspect its default network.
    case unknown
}

/// One-time network checks. Each call reads the current state independently.
public final class NetworkStatus {
    private init() {}

    /// Checks the app's default network for evidence of a VPN.
    /// On Apple platforms, `.detected` is a best guess based on the preferred interface.
    /// On Android, the check returns `.unknown` below API 23 or without `ACCESS_NETWORK_STATE`.
    /// With split tunneling, a specific destination may use a different route.
    public static func vpnStatus() async -> VPNStatus {
        #if SKIP
        guard Build.VERSION.SDK_INT >= Build.VERSION_CODES.M,
              let manager = connectivityManager(),
              let capabilities = manager.getNetworkCapabilities(manager.activeNetwork) else {
            return .unknown
        }
        return capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN) ? .detected : .notDetected
        #else
        let path = await firstPath(NWPathMonitor())
        return vpnStatus(for: path.availableInterfaces.first?.type)
        #endif
    }

    /// Checks for an available Wi-Fi connection even when another network is preferred.
    /// Returns false if Wi-Fi is unavailable or Android lacks ACCESS_NETWORK_STATE.
    public static func isWiFiConnected() async -> Bool {
        #if SKIP
        guard let manager = connectivityManager() else { return false }
        // This is a snapshot, not continuous monitoring. A non-default network can carry Wi-Fi.
        for network in manager.getAllNetworks() {
            if manager.getNetworkCapabilities(network)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true {
                return true
            }
        }
        return false
        #else
        let path = await firstPath(NWPathMonitor(requiredInterfaceType: .wifi))
        return path.status == .satisfied
        #endif
    }

    #if SKIP
    private static func connectivityManager() -> ConnectivityManager? {
        let context = ProcessInfo.processInfo.androidContext
        guard ContextCompat.checkSelfPermission(context, android.Manifest.permission.ACCESS_NETWORK_STATE) == PackageManager.PERMISSION_GRANTED else {
            return nil
        }
        return context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
    }
    #else
    /// An absent interface is different from a known, non-virtual interface.
    static func vpnStatus(for preferredInterface: NWInterface.InterfaceType?) -> VPNStatus {
        guard let preferredInterface else { return .unknown }
        return preferredInterface == .other ? .detected : .notDetected
    }

    /// Stop monitoring after the first path, including when no path is available.
    private static func firstPath(_ monitor: NWPathMonitor) async -> NWPath {
        return await withCheckedContinuation { continuation in
            monitor.pathUpdateHandler = { path in
                monitor.pathUpdateHandler = nil
                monitor.cancel()
                continuation.resume(returning: path)
            }
            monitor.start(queue: DispatchQueue(label: "skip.device.network-status"))
        }
    }
    #endif
}
#endif
