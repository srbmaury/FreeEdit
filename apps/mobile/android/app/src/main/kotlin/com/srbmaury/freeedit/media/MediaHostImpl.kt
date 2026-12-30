package com.srbmaury.freeedit.media

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.provider.DocumentsContract
import android.webkit.MimeTypeMap
import com.srbmaury.freeedit.MediaPickers
import io.flutter.embedding.engine.FlutterEngine
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors
import kotlin.coroutines.resume
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext

class MediaHostImpl(
    private val activity: Activity,
    private val pickers: MediaPickers,
    private val engine: FlutterEngine,
    private val askToNotify: () -> Unit,
) : MediaHost {
    private val scope = MainScope()
    private val io = Executors.newFixedThreadPool(3)
    private val dispatcher = io.asCoroutineDispatcher()
    private val events = MediaEvents(engine.dartExecutor.binaryMessenger)
    private val onExport: (ExportEvent) -> Unit = { send { events.onExport(it) } }
    private var preview: PreviewEngine? = null
    private val speech = SpeechEngine(activity)

    init {
        Exports.listener = onExport
    }

    private val copies = File(activity.filesDir, "media")

    private suspend fun <T> background(work: () -> T): T = withContext(dispatcher) {
        try {
            work()
        } catch (e: Throwable) {
            throw error(e)
        }
    }

    private fun send(event: suspend () -> Unit) = scope.launch {
        try {
            event()
        } catch (e: FlutterError) {
            // Flutter is no longer listening.
        }
    }

    private fun error(e: Throwable) = when (e) {
        is FileNotFoundException, is SecurityException ->
            FlutterError("missing", "FreeEdit can no longer open this file.")
        is IOException -> FlutterError("unreadable", e.message ?: "This file could not be read.")
        is OutOfMemoryError -> FlutterError("memory", "There isn’t enough memory for this file.")
        else -> FlutterError("unsupported", "This file can’t be opened on this phone.")
    }

    override suspend fun pick(kind: PickKind, multiple: Boolean): List<PickedFile> {
        val uris = try {
            suspendCancellableCoroutine<List<Uri>> { result -> pickers.pick(kind, multiple) { result.resume(it) } }
        } catch (e: RuntimeException) {
            throw FlutterError("picker", "No app on this phone can pick this kind of file.")
        }
        return background {
            uris.map {
                val name = MediaFiles.name(activity, it)
                when (kind) {
                    PickKind.SUBTITLES, PickKind.PROJECT -> PickedFile(it.toString(), name)
                    PickKind.IMAGE -> picture(it, name)
                    else -> PickedFile(keep(it).toString(), name)
                }
            }
        }
    }

    /** Saves an upright copy that is no larger than a video can use. */
    private fun picture(uri: Uri, name: String): PickedFile {
        val bitmap = Pictures.decode(activity, uri)
        if (!copies.mkdirs() && !copies.isDirectory) throw IOException("Media storage unavailable.")
        val file = File(copies, "$PICTURE${UUID.randomUUID()}.png")
        try {
            file.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        } catch (e: Exception) {
            file.delete()
            throw e
        }
        return PickedFile(Uri.fromFile(file).toString(), name, bitmap.width.toLong(), bitmap.height.toLong())
    }

    /** Keeps access after a restart, copying the file only when the provider won't allow that. */
    private fun keep(uri: Uri): Uri = try {
        activity.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        uri
    } catch (e: SecurityException) {
        if (!copies.mkdirs() && !copies.isDirectory) throw IOException("Media storage unavailable.")
        val length = activity.contentResolver.openAssetFileDescriptor(uri, "r")?.use { it.length } ?: -1L
        val reserve = 50_000_000L
        if (length >= 0 && length > copies.usableSpace - reserve) throw IOException("Not enough storage to import this file.")
        val file = File(copies, UUID.randomUUID().toString())
        try {
            activity.contentResolver.openInputStream(uri)?.use { input ->
                file.outputStream().use { output ->
                    val buffer = ByteArray(256 * 1024)
                    var sinceCheck = 0L
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        if (sinceCheck == 0L || sinceCheck >= 16L * 1024 * 1024) {
                            if (copies.usableSpace < reserve + count) throw IOException("Not enough storage to import this file.")
                            sinceCheck = 0
                        }
                        output.write(buffer, 0, count)
                        sinceCheck += count
                    }
                }
            } ?: throw IOException("Unable to open media.")
            if (length >= 0 && file.length() != length) throw IOException("Media copy was incomplete.")
        } catch (e: Exception) {
            file.delete()
            throw e
        }
        Uri.fromFile(file)
    }

    override suspend fun probe(uri: String): ProbeResult =
        background { MediaFiles.probe(activity, Uri.parse(uri)) }

    override fun canRead(uri: String): Boolean = try {
        activity.contentResolver.openAssetFileDescriptor(Uri.parse(uri), "r")?.use { true } ?: false
    } catch (e: Exception) {
        false
    }

    override suspend fun readText(uri: String, maxBytes: Long): String =
        background {
            activity.contentResolver.openInputStream(Uri.parse(uri))!!.use { input ->
                val buffer = ByteArray(maxBytes.toInt() + 1)
                var n = 0
                while (n < buffer.size) {
                    val r = input.read(buffer, n, buffer.size - n)
                    if (r < 0) break
                    n += r
                }
                if (n > maxBytes) throw IOException("This file is too large to be a subtitle file.")
                String(buffer, 0, n, Charsets.UTF_8)
            }
        }

    override suspend fun saveProject(fileName: String, header: String, uris: List<String>, target: String?): Boolean {
        val place = target?.let(Uri::parse) ?: try {
            suspendCancellableCoroutine<List<Uri>> { result -> pickers.create(fileName) { result.resume(it) } }
        } catch (e: RuntimeException) {
            throw FlutterError("picker", "No app on this phone can save files.")
        }.firstOrNull() ?: return false
        background {
            try {
                activity.contentResolver.openOutputStream(place, "wt")!!.use {
                    ProjectFiles.write(activity, it, header, uris)
                }
            } catch (e: Exception) {
                // Half a file would only look like a project.
                try {
                    if (target == null) DocumentsContract.deleteDocument(activity.contentResolver, place)
                } catch (_: Exception) {
                }
                throw if (e is IOException && e !is FileNotFoundException) {
                    IOException("The project could not be saved. Check that there is enough free storage.")
                } else e
            }
        }
        return true
    }

    override suspend fun openProject(uri: String): OpenedProject = background {
        activity.contentResolver.openInputStream(Uri.parse(uri))!!.use { ProjectFiles.read(it, copies) }
    }

    override suspend fun thumbnails(uri: String, timesUs: List<Long>, heightPx: Long): List<String> =
        background { MediaFiles.thumbnails(activity, Uri.parse(uri), timesUs, heightPx.toInt()) }

    override suspend fun loudness(uri: String, windowUs: Long): DoubleArray =
        background { MediaFiles.loudness(activity, Uri.parse(uri), windowUs) }

    override fun createPreview(): PreviewTextures {
        preview?.release()
        return PreviewEngine(activity, engine.renderer) { send { events.onPreview(it) } }.also { preview = it }.textures
    }

    override fun setPreview(plan: EditPlan, positionUs: Long) {
        preview?.set(plan, positionUs)
    }

    override fun play() {
        preview?.play()
    }

    override fun pause() {
        preview?.pause()
    }

    override fun seek(positionUs: Long) {
        preview?.seek(positionUs)
    }

    override fun releasePreview() {
        preview?.release()
        preview = null
    }

    override suspend fun voices(): List<SpeechVoice> = speech.voices()

    override suspend fun speak(text: String, voice: String, rate: Double): SpeechResult {
        copies.mkdirs()
        val file = File(copies, "$NARRATION${UUID.randomUUID()}.wav")
        try {
            speech.generate(text, voice, rate, file)
        } catch (e: IOException) {
            throw FlutterError("speech", e.message)
        }
        return background {
            val uri = Uri.fromFile(file)
            try {
                SpeechResult(uri.toString(), MediaFiles.probe(activity, uri).durationUs)
            } catch (e: Exception) {
                file.delete()
                throw IOException("This voice made no sound. Try another voice.")
            }
        }
    }

    override suspend fun saveSpeech(uri: String, fileName: String): String = background {
        val file = File(Uri.parse(uri).path ?: throw FileNotFoundException())
        // Phones disagree on the type of a WAV file, and add an ending if it is not theirs.
        val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension) ?: "audio/x-wav"
        try {
            ExportEngine.save(activity, file, fileName, mime, audio = true).toString()
        } catch (e: FileNotFoundException) {
            throw e
        } catch (e: Exception) {
            throw IOException("The audio could not be saved to your phone.")
        }
    }

    override fun stopSpeaking() = speech.stop()

    override fun openVoiceSettings() = launch(Intent("com.android.settings.TTS_SETTINGS"))

    override fun keepExtras(uris: List<String>) {
        val keep = uris.mapNotNull { Uri.parse(it).path }.toSet()
        val old = System.currentTimeMillis() - 60 * 60 * 1000
        io.execute {
            copies.listFiles { f ->
                (f.name.startsWith(NARRATION) || f.name.startsWith(PICTURE)) && f.lastModified() < old && f.path !in keep
            }?.forEach { it.delete() }
        }
    }

    override fun startExport(request: ExportRequest) {
        preview?.suspend()
        askToNotify()
        Exports.start(request)
    }

    override fun cancelExport(jobId: String) = Exports.cancel(jobId)

    override fun exportStatus(): ExportStatus? = Exports.status

    override fun clearExport() = Exports.clear()

    override fun share(uri: String, mimeType: String) {
        val parsed = Uri.parse(uri)
        val send = Intent(Intent.ACTION_SEND).apply {
            type = mimeType
            putExtra(Intent.EXTRA_STREAM, parsed)
            clipData = ClipData.newRawUri(null, parsed)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        launch(Intent.createChooser(send, null))
    }

    override fun shareText(text: String) {
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, text)
        }
        launch(Intent.createChooser(send, null))
    }

    override fun open(uri: String, mimeType: String) = launch(
        Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(Uri.parse(uri), mimeType)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
    )

    private fun launch(intent: Intent) {
        try {
            activity.startActivity(intent)
        } catch (e: RuntimeException) {
            throw FlutterError("open", "No app on this phone can open this.")
        }
    }

    override fun freeBytes(): Long = activity.filesDir.usableSpace

    override fun appVersion(): String =
        activity.packageManager.getPackageInfo(activity.packageName, 0).let { "${it.versionName} (${it.longVersionCode})" }

    override suspend fun cacheBytes(): Long = background {
        cacheFolders().sumOf { dir -> dir.walkTopDown().filter { it.isFile }.sumOf { it.length() } }
    }

    override suspend fun clearCache() = background {
        cacheFolders().forEach { it.deleteRecursively() }
    }

    /** Only folders this app fills with files it can make again. */
    private fun cacheFolders() = listOf("thumbs", "loudness").map { File(activity.cacheDir, it) }

    override fun releaseUris(uris: List<String>) = uris.map(Uri::parse).forEach {
        if (it.scheme == "file") {
            val file = File(it.path ?: return@forEach)
            if (file.canonicalFile.parentFile == copies.canonicalFile) file.delete()
        } else {
            try {
                activity.contentResolver.releasePersistableUriPermission(it, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            } catch (e: SecurityException) {
                // Access had already gone.
            }
        }
    }

    fun release() {
        scope.cancel()
        // The export goes on. A newer screen may already be listening to it.
        if (Exports.listener === onExport) Exports.listener = null
        preview?.release()
        preview = null
        speech.release()
        io.shutdown()
    }

    private companion object {
        const val NARRATION = "narration-"
        const val PICTURE = "picture-"
    }
}
