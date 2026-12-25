package com.srbmaury.freeedit

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.activity.result.contract.ActivityResultContracts
import com.srbmaury.freeedit.media.Exports
import com.srbmaury.freeedit.media.MediaHost
import com.srbmaury.freeedit.media.MediaHostImpl
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterFragmentActivity() {
    private lateinit var pickers: MediaPickers
    private var host: MediaHostImpl? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        Exports.init(this)
        pickers = MediaPickers(this) // Launchers must be registered before the activity starts.
        super.onCreate(savedInstanceState)
    }

    override fun onStart() {
        super.onStart()
        Exports.appVisible = true
    }

    override fun onStop() {
        Exports.appVisible = false
        super.onStop()
    }

    // The export runs whatever the answer is; it only decides if progress is shown.
    private val notificationPermission =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) {}

    /** Asks when the first export starts, and not again after a refusal. */
    private fun askToNotify() {
        if (Build.VERSION.SDK_INT < 33) return
        val permission = Manifest.permission.POST_NOTIFICATIONS
        if (checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED &&
            !shouldShowRequestPermissionRationale(permission)
        ) {
            notificationPermission.launch(permission)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        host = MediaHostImpl(this, pickers, flutterEngine, ::askToNotify).also {
            MediaHost.setUp(flutterEngine.dartExecutor.binaryMessenger, it)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        MediaHost.setUp(flutterEngine.dartExecutor.binaryMessenger, null)
        host?.release()
        host = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
