// Copyright 2026 Skip
// SPDX-License-Identifier: MPL-2.0
package skip.device

import android.app.Notification
import android.os.Looper
import androidx.annotation.MainThread
import androidx.core.app.NotificationCompat

/** Android foreground notification customization. All operations run on the service's main thread. */
object AndroidBackgroundActivityNotifications {
    private val customizers = mutableMapOf<Int, (NotificationCompat.Builder) -> Notification>()
    internal var onRefresh: ((Int) -> Unit)? = null

    /** Install or replace a builder for an ID. An active customized request takes display priority. */
    @MainThread fun register(id: Int, customize: (NotificationCompat.Builder) -> Notification) {
        check(Looper.myLooper() == Looper.getMainLooper())
        customizers[id] = customize
        refresh(id)
    }

    /** Rebuild an active request without starting a service or changing activity ownership. */
    @MainThread fun refresh(id: Int) {
        check(Looper.myLooper() == Looper.getMainLooper())
        onRefresh?.invoke(id)
    }

    /** Restore default notification rendering for this ID. */
    @MainThread fun remove(id: Int) {
        check(Looper.myLooper() == Looper.getMainLooper())
        customizers.remove(id)
        refresh(id)
    }

    internal fun isCustomized(id: Int) = id in customizers
    internal fun build(id: Int, builder: NotificationCompat.Builder): Notification =
        customizers[id]?.invoke(builder) ?: builder.build()
}
