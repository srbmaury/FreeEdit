package com.srbmaury.freeedit.media

import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/** Keeps the process and processor awake while [Exports] works. It does no work itself. */
class ExportService : Service() {
    private lateinit var wakeLock: PowerManager.WakeLock

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        current = this
        wakeLock = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "freeedit:export")
        wakeLock.acquire(MAX_MS)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Android requires this call after every start, even if the export has just ended.
        startForeground(
            Exports.PROGRESS_ID, Exports.progress(),
            if (Build.VERSION.SDK_INT >= 35) ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING
            else ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
        )
        if (intent?.action == CANCEL) Exports.cancelCurrent()
        if (!Exports.busy) stop()
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        Exports.stopForTimeLimit()
        stop()
    }

    private fun stop() {
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        current = null
        if (wakeLock.isHeld) wakeLock.release()
        super.onDestroy()
    }

    companion object {
        const val CANCEL = "com.srbmaury.freeedit.CANCEL_EXPORT"
        private const val MAX_MS = 6 * 60 * 60 * 1000L // Android's own limit for this kind of work.
        private var current: ExportService? = null
        val running get() = current != null

        /** Does nothing before the service has started: it then stops itself. */
        fun finish() {
            current?.stop()
        }
    }
}
