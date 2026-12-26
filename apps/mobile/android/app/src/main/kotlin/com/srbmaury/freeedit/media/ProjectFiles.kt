package com.srbmaury.freeedit.media

import android.content.Context
import android.net.Uri
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID

/**
 * A project and copies of its media in one file, the same on iPhones: "FREEEDIT",
 * a version, the header, then every file as a type and parts that end with an
 * empty one. Texts and parts start with their length. Numbers have four bytes.
 */
object ProjectFiles {
    private val MARK = "FREEEDIT".toByteArray()
    private const val VERSION = 1
    private const val PART = 1 shl 20
    private const val MAX_HEADER = 32 shl 20
    private const val MAX_FILES = 1000
    private const val RESERVE = 50_000_000L

    fun write(context: Context, out: OutputStream, header: String, uris: List<String>) {
        val data = DataOutputStream(out.buffered(PART))
        fun text(value: String) = value.toByteArray().let {
            data.writeInt(it.size)
            data.write(it)
        }
        data.write(MARK)
        data.writeInt(VERSION)
        text(header)
        data.writeInt(uris.size)
        val part = ByteArray(PART)
        for (uri in uris.map(Uri::parse)) {
            text(MediaFiles.name(context, uri).substringAfterLast('.', "").filter { it.isLetterOrDigit() }.take(5))
            (context.contentResolver.openInputStream(uri) ?: throw IOException("Unable to open media.")).use { input ->
                while (true) {
                    val count = input.read(part)
                    if (count < 0) break
                    if (count == 0) continue
                    data.writeInt(count)
                    data.write(part, 0, count)
                }
            }
            data.writeInt(0)
        }
        data.flush()
    }

    /** Copies the files into [folder]. Nothing is kept if any part is wrong. */
    fun read(input: InputStream, folder: File): OpenedProject {
        val data = DataInputStream(input.buffered(PART))
        val files = mutableListOf<File>()
        fun bytes(most: Int): ByteArray {
            val size = data.readInt()
            if (size < 0 || size > most) throw damaged()
            return ByteArray(size).also(data::readFully)
        }
        try {
            val mark = ByteArray(MARK.size).also(data::readFully)
            if (!mark.contentEquals(MARK)) throw IOException("This isn’t a FreeEdit project file.")
            if (data.readInt() != VERSION) throw IOException("This project was saved by a newer version of FreeEdit.")
            val header = String(bytes(MAX_HEADER))
            val count = data.readInt()
            if (count < 0 || count > MAX_FILES) throw damaged()
            if (!folder.mkdirs() && !folder.isDirectory) throw IOException("Media storage unavailable.")
            repeat(count) {
                val type = String(bytes(20)).filter { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' }
                val file = File(folder, UUID.randomUUID().toString() + if (type.isEmpty()) "" else ".$type")
                files += file
                file.outputStream().use { output ->
                    while (true) {
                        val part = bytes(PART)
                        if (part.isEmpty()) break
                        if (folder.usableSpace < RESERVE) throw IOException("Not enough storage to open this project.")
                        output.write(part)
                    }
                }
            }
            return OpenedProject(header, files.map { Uri.fromFile(it).toString() })
        } catch (e: Exception) {
            files.forEach { it.delete() }
            throw if (e is EOFException) damaged() else e
        }
    }

    private fun damaged() = IOException("This project file is damaged or incomplete.")
}
