package com.srbmaury.freeedit.media

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import com.srbmaury.freeedit.R
import java.util.concurrent.Executors

/**
 * The one export of this process. It outlives the screen that started it, so
 * leaving or closing the app doesn't stop it. Use on the main thread.
 */
@SuppressLint("StaticFieldLeak") // Only ever holds the application context.
object Exports {
    const val PROGRESS_ID = 1
    private const val RESULT_ID = 2
    private const val CHANNEL = "exports"

    private lateinit var context: Context
    private val engine by lazy { ExportEngine(context, Executors.newSingleThreadExecutor(), ::onEvent) }
    private val notifications get() = context.getSystemService(NotificationManager::class.java)
    private var title = ""
    private var shownPercent: Int? = null

    /** The running export, or a finished one the app hasn't cleared yet. */
    var status: ExportStatus? = null
        private set
    var listener: ((ExportEvent) -> Unit)? = null
    val busy get() = engine.busy

    /** Whether the user can see the app, and so needs no result notification. */
    var appVisible = false
        set(value) {
            field = value
            if (value) notifications.cancel(RESULT_ID)
        }

    fun init(context: Context) {
        this.context = context.applicationContext
        notifications.createNotificationChannel(
            NotificationChannel(CHANNEL, "Exports", NotificationManager.IMPORTANCE_LOW)
        )
    }

    fun start(request: ExportRequest) {
        if (!busy) {
            title = request.title
            shownPercent = null
            status = ExportStatus(
                request.projectId, request.audioOnly, request.wav,
                ExportEvent(jobId = request.jobId, phase = ExportPhase.ENCODING),
            )
        }
        engine.start(request)
        if (!busy) return
        try {
            context.startForegroundService(Intent(context, ExportService::class.java))
        } catch (e: RuntimeException) {
            // Without the service the export still works while the app is open.
        }
    }

    fun cancel(jobId: String) = engine.cancel(jobId)

    fun cancelCurrent() {
        status?.let { engine.cancel(it.event.jobId) }
    }

    fun stopForTimeLimit() = engine.abort(
        "time", "Android stopped this export because it ran too long. Keep FreeEdit open, or choose a smaller size."
    )

    fun clear() {
        if (!busy) status = null
    }

    private fun onEvent(event: ExportEvent) {
        val current = status
        if (current != null && current.event.jobId == event.jobId) {
            status = if (event.phase == ExportPhase.CANCELLED) null else current.copy(event = event)
            when (event.phase) {
                ExportPhase.ENCODING, ExportPhase.SAVING -> {
                    val percent = event.progress?.let { (it * 100).toInt() }
                    if (ExportService.running && (percent != shownPercent || event.phase == ExportPhase.SAVING)) {
                        shownPercent = percent
                        notifications.notify(PROGRESS_ID, progress())
                    }
                }
                else -> {
                    ExportService.finish()
                    if (!appVisible && event.phase != ExportPhase.CANCELLED) {
                        notifications.notify(RESULT_ID, result(event.phase == ExportPhase.DONE))
                    }
                }
            }
        }
        listener?.invoke(event)
    }

    fun progress(): Notification {
        val event = status?.event
        val percent = event?.progress?.let { (it * 100).toInt() }
        val saving = event?.phase == ExportPhase.SAVING
        return builder()
            .setContentTitle("Exporting $title")
            .setContentText(if (saving) "Saving…" else percent?.let { "$it%" } ?: "Preparing…")
            .setProgress(100, percent ?: 0, saving || percent == null)
            .setOngoing(true)
            .addAction(
                Notification.Action.Builder(
                    null, "Cancel",
                    PendingIntent.getService(
                        context, 0,
                        Intent(context, ExportService::class.java).setAction(ExportService.CANCEL),
                        PendingIntent.FLAG_IMMUTABLE,
                    ),
                ).build()
            )
            .apply {
                if (Build.VERSION.SDK_INT >= 31) {
                    setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
                }
            }
            .build()
    }

    private fun result(done: Boolean) = builder()
        .setContentTitle(if (done) "Export complete" else "The export didn’t finish")
        .setContentText(if (done) "$title is saved to your phone." else "$title is safe. Open FreeEdit to try again.")
        .setAutoCancel(true)
        .build()

    private fun builder() = Notification.Builder(context, CHANNEL)
        .setSmallIcon(R.drawable.ic_notification)
        .setColor(context.getColor(R.color.brand))
        .setOnlyAlertOnce(true)
        .setContentIntent(
            PendingIntent.getActivity(
                context, 0,
                context.packageManager.getLaunchIntentForPackage(context.packageName),
                PendingIntent.FLAG_IMMUTABLE,
            )
        )
}
