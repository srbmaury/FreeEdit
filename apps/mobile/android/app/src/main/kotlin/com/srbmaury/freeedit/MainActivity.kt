package com.srbmaury.freeedit

import android.os.Bundle
import com.srbmaury.freeedit.media.MediaHost
import com.srbmaury.freeedit.media.MediaHostImpl
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterFragmentActivity() {
    private lateinit var pickers: MediaPickers
    private var host: MediaHostImpl? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        pickers = MediaPickers(this) // Launchers must be registered before the activity starts.
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        host = MediaHostImpl(this, pickers, flutterEngine).also {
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
