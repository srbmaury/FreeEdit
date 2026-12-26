package com.srbmaury.freeedit

import android.net.Uri
import androidx.activity.ComponentActivity
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.result.contract.ActivityResultContracts.PickVisualMedia
import com.srbmaury.freeedit.media.PickKind

/** System pickers, which need no media permission. */
class MediaPickers(activity: ComponentActivity) {
    private var pending: ((List<Uri>) -> Unit)? = null

    private fun deliver(uris: List<Uri>) {
        val callback = pending
        pending = null
        callback?.invoke(uris)
    }

    private val one = activity.registerForActivityResult(PickVisualMedia()) { deliver(listOfNotNull(it)) }
    private val many = activity.registerForActivityResult(
        ActivityResultContracts.PickMultipleVisualMedia(MAX_CLIPS)
    ) { deliver(it) }
    private val document = activity.registerForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { deliver(listOfNotNull(it)) }
    private val documents = activity.registerForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments()
    ) { deliver(it) }

    private val created = activity.registerForActivityResult(
        ActivityResultContracts.CreateDocument("application/octet-stream")
    ) { deliver(listOfNotNull(it)) }

    /** Asks where to save a new file. */
    fun create(name: String, callback: (List<Uri>) -> Unit) {
        deliver(emptyList())
        pending = callback
        created.launch(name)
    }

    fun pick(kind: PickKind, multiple: Boolean, callback: (List<Uri>) -> Unit) {
        deliver(emptyList()) // A second request replaces an unanswered one.
        pending = callback
        when (kind) {
            PickKind.VIDEO -> {
                val request = PickVisualMediaRequest.Builder()
                    .setMediaType(PickVisualMedia.VideoOnly)
                    .setOrderedSelection(true)
                    .build()
                if (multiple) many.launch(request) else one.launch(request)
            }
            PickKind.IMAGE -> one.launch(
                PickVisualMediaRequest.Builder().setMediaType(PickVisualMedia.ImageOnly).build()
            )
            PickKind.AUDIO -> arrayOf("audio/*").let { if (multiple) documents.launch(it) else document.launch(it) }
            // No file manager knows this type, so the content is checked after opening.
            PickKind.PROJECT -> document.launch(arrayOf("*/*"))
            // Few file managers know the subtitle type, so the content is checked after opening.
            PickKind.SUBTITLES -> document.launch(arrayOf("application/x-subrip", "text/*", "application/octet-stream"))
        }
    }

    private companion object {
        const val MAX_CLIPS = 20
    }
}
