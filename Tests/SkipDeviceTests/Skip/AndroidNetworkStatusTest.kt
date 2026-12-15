// Copyright 2026-2026 Skip
// SPDX-License-Identifier: MPL-2.0
package skip.device

import android.Manifest.permission.ACCESS_NETWORK_STATE
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowNetworkCapabilities

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class AndroidNetworkStatusTest {
    @Test fun missingPermissionReturnsUnavailable() = runBlocking {
        val app = RuntimeEnvironment.getApplication()
        shadowOf(app).denyPermissions(ACCESS_NETWORK_STATE)
        assertEquals(VPNStatus.unknown, NetworkStatus.vpnStatus())
        assertFalse(NetworkStatus.isWiFiConnected())
    }

    @Test fun vpnCanChangeWhileWifiStaysConnected() = runBlocking {
        val app = RuntimeEnvironment.getApplication()
        shadowOf(app).grantPermissions(ACCESS_NETWORK_STATE)
        val manager = app.getSystemService(ConnectivityManager::class.java)!!
        val network = manager.activeNetwork!!
        val wifi = ShadowNetworkCapabilities.newInstance()
        shadowOf(wifi).addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
        shadowOf(manager).setNetworkCapabilities(network, wifi)
        assertEquals(VPNStatus.notDetected, NetworkStatus.vpnStatus())
        assertTrue(NetworkStatus.isWiFiConnected())

        val vpn = ShadowNetworkCapabilities.newInstance()
        shadowOf(vpn).addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
        shadowOf(vpn).addTransportType(NetworkCapabilities.TRANSPORT_VPN)
        shadowOf(manager).setNetworkCapabilities(network, vpn)
        assertEquals(VPNStatus.detected, NetworkStatus.vpnStatus())
        assertTrue(NetworkStatus.isWiFiConnected())

        shadowOf(manager).setNetworkCapabilities(network, wifi)
        assertEquals(VPNStatus.notDetected, NetworkStatus.vpnStatus())
        shadowOf(manager).setActiveNetworkInfo(null)
        assertEquals(VPNStatus.unknown, NetworkStatus.vpnStatus())
    }
}
