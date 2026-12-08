// Copyright 2026 Skip
// SPDX-License-Identifier: MPL-2.0
package skip.device

import android.app.Application
import android.app.Notification
import android.content.Intent
import android.content.pm.ServiceInfo
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowPowerManager
import skip.foundation.ProcessInfo

/** Runs the real service transitions with one customized and one ordinary foreground activity. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class AndroidBackgroundActivityNotificationsTest {
    @Test fun customizedActivityStartsFirstAndEndsFirst() = exercise(customFirst = true)
    @Test fun customizedActivityStartsLastAndEndsLast() = exercise(customFirst = false)

    private fun exercise(customFirst: Boolean) = runBlocking {
        val app: Application = RuntimeEnvironment.getApplication()
        ProcessInfo.launch(app)
        val controller = Robolectric.buildService(BackgroundActivityService::class.java).create()
        val service = controller.get()
        val shadow = shadowOf(service)
        var starts = 0
        suspend fun deliver() {
            val intent = withTimeout(3000) {
                var next: Intent? = shadowOf(app).nextStartedService
                while (next == null) { delay(10); next = shadowOf(app).nextStartedService }
                next
            }
            service.onStartCommand(intent, 0, ++starts)
        }
        suspend fun begin(custom: Boolean): String {
            val request = BackgroundActivityRequest(name = if (custom) "Custom" else "Ordinary",
                notificationID = if (custom) 10 else 11, requiresAndroidWakeLock = custom,
                reason = if (custom) BackgroundActivityReason.connectedDeviceTransfer else BackgroundActivityReason.localNetworkTransfer)
            val result = async(Dispatchers.IO) { BackgroundActivity.begin(request) }
            deliver()
            return result.await()
        }
        suspend fun end(id: String) { BackgroundActivity.end(id); deliver() }
        var title = "First"
        try {
            AndroidBackgroundActivityNotifications.register(10) { it.setContentTitle(title).build() }
            val first = begin(customFirst)
            val second = begin(!customFirst)
            assertEquals("running", BackgroundActivity.androidStatus(first))
            assertEquals("running", BackgroundActivity.androidStatus(second))
            assertEquals(10, shadow.lastForegroundNotificationId)
            assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE or ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                service.foregroundServiceType)
            val wakeLock = ShadowPowerManager.getLatestWakeLock()
            assertTrue(wakeLock.isHeld)
            title = "Updated"
            AndroidBackgroundActivityNotifications.refresh(10)
            assertEquals(title, shadow.lastForegroundNotification.extras.getString(Notification.EXTRA_TITLE))
            end(first)
            assertEquals("ended", BackgroundActivity.androidStatus(first))
            assertEquals("running", BackgroundActivity.androidStatus(second))
            assertEquals(if (customFirst) 11 else 10, shadow.lastForegroundNotificationId)
            assertEquals(!customFirst, wakeLock.isHeld)
            assertEquals(if (customFirst) ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC else ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE,
                service.foregroundServiceType)
            AndroidBackgroundActivityNotifications.remove(10)
            assertEquals(if (customFirst) "Ordinary" else "Custom",
                shadow.lastForegroundNotification.extras.getString(Notification.EXTRA_TITLE))
            end(second)
            assertEquals("ended", BackgroundActivity.androidStatus(second))
            AndroidBackgroundActivityNotifications.refresh(10)
            assertNull(shadowOf(app).nextStartedService)
            assertFalse(wakeLock.isHeld)
        } finally {
            AndroidBackgroundActivityNotifications.remove(10)
            controller.destroy()
        }
    }
}
