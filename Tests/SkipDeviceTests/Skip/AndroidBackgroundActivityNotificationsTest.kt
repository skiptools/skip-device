// Copyright 2026 Skip
// SPDX-License-Identifier: MPL-2.0
package skip.device

import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.app.Service
import android.content.ComponentName
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Looper
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ServiceController
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.annotation.LooperMode
import org.robolectric.shadows.ShadowPowerManager
import org.robolectric.shadows.ShadowService
import skip.lib.Task

/** Exercises notification promotion, teardown and replacement through the service's intent queue. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35, 36], shadows = [StopOrderShadow::class])
@LooperMode(LooperMode.Mode.PAUSED)
class AndroidBackgroundActivityNotificationsTest {
    private lateinit var app: Application
    private lateinit var controller: ServiceController<BackgroundActivityService>
    private val service get() = controller.get()
    private val shadow get() = shadowOf(service)
    private val notifications get() = requireNotNull(app.getSystemService(NotificationManager::class.java))
    private var startId = 0

    @Before fun createService() {
        app = RuntimeEnvironment.getApplication()
        controller = Robolectric.buildService(BackgroundActivityService::class.java).create()
    }

    @After fun destroyService() {
        controller.destroy()
        AndroidBackgroundActivityNotifications.remove(10)
    }

    @Test fun beginWithoutOwnerPromotesBeforeStopping() {
        // Android retained the BEGIN intent, but the new process has no matching owner.
        val intent = Intent(app, BackgroundActivityService::class.java).apply {
            action = BackgroundActivityService.actionBegin
            putExtra(BackgroundActivityService.extraIdentifier, "previous-process")
            putExtra(BackgroundActivityService.extraName, "Casting")
            putExtra(BackgroundActivityService.extraChannelID, "old.activity")
            putExtra(BackgroundActivityService.extraReason, BackgroundActivityReason.connectedDeviceTransfer.rawValue)
            putExtra(BackgroundActivityService.extraNotificationID, 10)
            putExtra(BackgroundActivityService.extraWakeLock, true)
        }
        deliver(intent)
        assertOrphanStopped()
        assertNotNull(notifications.getNotificationChannel("old.activity"))
    }

    @Test fun cancelledBeginPromotesBeforeStopping() = runBlocking {
        val pending = Task { BackgroundActivity.begin(request(custom = true)) }
        val intent = nextIntent()
        pending.cancel()
        assertTrue(runCatching { pending.value() }.isFailure)

        deliver(intent)
        assertOrphanStopped()
        deliver(nextIntent()) // END queued by cancellation.
    }

    private fun assertOrphanStopped() {
        assertEquals(10, (shadow as StopOrderShadow).notificationIdWhenStopped)
        assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE, service.foregroundServiceType)
        assertEquals(startId, shadow.stopSelfId)
        assertNull(ShadowPowerManager.getLatestWakeLock())
    }

    @Test fun firstPromotionPrecedesMediaControls() = runBlocking {
        var builds = 0
        AndroidBackgroundActivityNotifications.register(10) {
            builds++
            it.setContentTitle("Media controls").build()
        }
        val id = begin(custom = true)
        assertEquals(10, shadow.lastForegroundNotificationId)
        assertEquals("Custom", shadow.lastForegroundNotification.extras.getString(Notification.EXTRA_TITLE))
        assertEquals(0, builds)

        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(1, builds)
        assertEquals("Media controls", shadow.lastForegroundNotification.extras.getString(Notification.EXTRA_TITLE))
        end(id)
    }

    @Test fun endingBeforeDeferredUpdateSkipsMediaControls() = runBlocking {
        var builds = 0
        AndroidBackgroundActivityNotifications.register(10) {
            builds++
            it.build()
        }
        val id = begin(custom = true)
        end(id)
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(0, builds)
        assertEquals(startId, shadow.stopSelfId)
        assertEquals("ended", BackgroundActivity.androidStatus(id))
    }

    @Test fun endKeepsForegroundWhileNextBeginIsQueued() = runBlocking {
        val first = begin(custom = true)
        BackgroundActivity.end(first)
        val second = async(Dispatchers.IO) { BackgroundActivity.begin(request(custom = false)) }
        val ending = nextIntent()
        val starting = nextIntent()

        deliver(ending)
        assertEquals(startId, shadow.stopSelfId)
        assertFalse(shadow.isForegroundStopped)
        deliver(starting)
        val id = second.await()
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("running", BackgroundActivity.androidStatus(id))
        assertEquals(11, shadow.lastForegroundNotificationId)
        assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC, service.foregroundServiceType)
        end(id)
    }

    @Test fun mediaProcessingSurvivesInitialAndDeferredPromotion() = runBlocking {
        val media = begin(BackgroundActivityRequest(name = "Encoding", reason = BackgroundActivityReason.mediaProcessing))
        assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING, service.foregroundServiceType)
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING, service.foregroundServiceType)
        end(media)
    }

    @Test fun endingDataSyncKeepsMediaProcessingInForeground() = runBlocking {
        val sync = begin(custom = false)
        val media = begin(BackgroundActivityRequest(name = "Encoding", reason = BackgroundActivityReason.mediaProcessing))
        assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING,
            service.foregroundServiceType)
        end(sync)
        assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING, service.foregroundServiceType)
        assertEquals("running", BackgroundActivity.androidStatus(media))
        end(media)
    }

    @Test @Config(application = RejectEndApplication::class)
    fun rejectedEndReleasesWakeLockAndStopsService() = runBlocking {
        val id = begin(custom = true)
        val lock = ShadowPowerManager.getLatestWakeLock()
        assertTrue(lock.isHeld)
        BackgroundActivity.end(id)
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse(lock.isHeld)
        assertEquals("ended", BackgroundActivity.androidStatus(id))
        assertEquals(startId, shadow.stopSelfId)
    }

    @Test @Config(application = RejectEndApplication::class)
    fun undeliveredEndKeepsOtherActivityRunning() = runBlocking {
        val first = begin(custom = true)
        val second = begin(custom = false)
        (app as RejectEndApplication).returnNull = true
        BackgroundActivity.end(first)
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse(ShadowPowerManager.getLatestWakeLock().isHeld)
        assertEquals("ended", BackgroundActivity.androidStatus(first))
        assertEquals("running", BackgroundActivity.androidStatus(second))
        assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC, service.foregroundServiceType)
        assertFalse(shadow.isStoppedBySelf)
        BackgroundActivity.end(second)
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(startId, shadow.stopSelfId)
    }

    @Test fun customizedActivityStartsFirstAndEndsFirst() = exercise(customFirst = true)
    @Test fun customizedActivityStartsLastAndEndsLast() = exercise(customFirst = false)

    private fun exercise(customFirst: Boolean) = runBlocking {
        var title = "First"
        AndroidBackgroundActivityNotifications.register(10) { it.setContentTitle(title).build() }
        val first = begin(customFirst)
        val second = begin(!customFirst)
        shadowOf(Looper.getMainLooper()).idle()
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
    }

    private fun request(custom: Boolean) = BackgroundActivityRequest(
        name = if (custom) "Custom" else "Ordinary",
        notificationID = if (custom) 10 else 11,
        requiresAndroidWakeLock = custom,
        reason = if (custom) BackgroundActivityReason.connectedDeviceTransfer else BackgroundActivityReason.localNetworkTransfer,
    )

    private suspend fun begin(custom: Boolean) = begin(request(custom))

    private suspend fun begin(request: BackgroundActivityRequest): String = coroutineScope {
        val result = async(Dispatchers.IO) { BackgroundActivity.begin(request) }
        val intent = nextIntent()
        assertNotNull(notifications.getNotificationChannel(request.notificationChannelID))
        deliver(intent)
        result.await()
    }

    private suspend fun end(id: String) {
        BackgroundActivity.end(id)
        deliver(nextIntent())
    }

    private suspend fun nextIntent(): Intent = withTimeout(3000) {
        var next = shadowOf(app).nextStartedService
        while (next == null) {
            delay(10)
            next = shadowOf(app).nextStartedService
        }
        next
    }

    private fun deliver(intent: Intent) {
        service.onStartCommand(intent, 0, ++startId)
    }
}

class RejectEndApplication : Application() {
    var returnNull = false

    override fun startService(service: Intent): ComponentName? {
        if (service.action != BackgroundActivityService.actionEnd) return super.startService(service)
        if (returnNull) return null
        throw IllegalStateException("Service start denied")
    }
}

/** Android checks whether the service has been promoted at the point it stops. */
@Implements(Service::class)
class StopOrderShadow : ShadowService() {
    var notificationIdWhenStopped: Int = 0
        private set

    @Implementation override fun stopSelf(startId: Int) {
        notificationIdWhenStopped = lastForegroundNotificationId
        super.stopSelf(startId)
    }
}
