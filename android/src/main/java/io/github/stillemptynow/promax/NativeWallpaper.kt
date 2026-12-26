package io.github.stillemptynow.promax

import android.content.ContentResolver
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Rect
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.file.Files
import java.security.KeyStore
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

/** Only a sanitized JPEG can be saved; the original picker URI is not retained. */
internal class NativeWallpaperImage private constructor(
    private val jpeg: ByteArray,
    val width: Int,
    val height: Int
) {
    fun preview(): Bitmap? = BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size)
    internal fun bytesForStore() = jpeg.copyOf()

    companion object {
        private val formats = setOf("image/jpeg", "image/png", "image/webp", "image/heif", "image/heic", "image/avif")

        /** Call this only for the transient content URI returned by Photo Picker. */
        fun prepareSelectedImage(resolver: ContentResolver, uri: Uri): NativeWallpaperImage {
            require(uri.scheme == ContentResolver.SCHEME_CONTENT)
            val bytes = requireNotNull(resolver.openInputStream(uri)).use { NativeWallpaperLimits.read(it) }
            return prepare(bytes)
        }

        fun prepare(input: ByteArray): NativeWallpaperImage {
            require(input.isNotEmpty() && input.size <= NativeWallpaperLimits.maxInputBytes)
            // Bound dimensions before allocating pixels. On API 28+, ImageDecoder
            // also applies EXIF orientation and rejects animated inputs.
            val decoded = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) modern(input) else legacy(input)
            try {
                val (width, height) = NativeWallpaperLimits.fittedSize(decoded.width, decoded.height)
                val clean = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                try {
                    val canvas = Canvas(clean)
                    canvas.drawColor(Color.rgb(19, 19, 23))
                    canvas.drawBitmap(decoded, null, Rect(0, 0, width, height), Paint(Paint.FILTER_BITMAP_FLAG))
                    clean.setHasAlpha(false)
                    for (quality in intArrayOf(86, 72, 60)) {
                        val bytes = ByteArrayOutputStream()
                        check(clean.compress(Bitmap.CompressFormat.JPEG, quality, bytes))
                        if (bytes.size() <= NativeWallpaperLimits.maxStoredBytes) {
                            // JPEG is generated from fresh pixels. No source URI,
                            // location, EXIF, filenames, or other metadata copied.
                            return NativeWallpaperImage(bytes.toByteArray(), width, height)
                        }
                    }
                    throw IllegalArgumentException("Wallpaper JPEG exceeds size limit")
                } finally {
                    clean.recycle()
                }
            } finally {
                decoded.recycle()
            }
        }

        @android.annotation.TargetApi(28)
        private fun modern(input: ByteArray): Bitmap {
            val source = ImageDecoder.createSource(ByteBuffer.wrap(input))
            return ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                require(!info.isAnimated && info.mimeType in formats) { "Unsupported image" }
                val (width, height) = NativeWallpaperLimits.fittedSize(info.size.width, info.size.height)
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
                decoder.setTargetSize(width, height)
                decoder.setOnPartialImageListener { false }
            }
        }

        private fun legacy(input: ByteArray): Bitmap {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(input, 0, input.size, bounds)
            // API 26/27: only JPEG/PNG. Deliberately do not decode animated GIF/WebP.
            require(bounds.outMimeType in setOf("image/jpeg", "image/png"))
            NativeWallpaperLimits.fittedSize(bounds.outWidth, bounds.outHeight)
            var sample = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / sample > NativeWallpaperLimits.maxSide) sample *= 2
            val bitmap = requireNotNull(BitmapFactory.decodeByteArray(input, 0, input.size,
                BitmapFactory.Options().apply { inSampleSize = sample; inPreferredConfig = Bitmap.Config.ARGB_8888 }))
            try {
                val orientation = if (bounds.outMimeType == "image/jpeg") {
                    ExifInterface(ByteArrayInputStream(input)).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
                } else ExifInterface.ORIENTATION_NORMAL
                val matrix = Matrix()
                when (orientation) {
                    ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.setScale(-1f, 1f)
                    ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.setScale(1f, -1f)
                    ExifInterface.ORIENTATION_ROTATE_180 -> matrix.setRotate(180f)
                    ExifInterface.ORIENTATION_ROTATE_90 -> matrix.setRotate(90f)
                    ExifInterface.ORIENTATION_ROTATE_270 -> matrix.setRotate(270f)
                    ExifInterface.ORIENTATION_TRANSPOSE -> { matrix.setRotate(90f); matrix.postScale(-1f, 1f) }
                    ExifInterface.ORIENTATION_TRANSVERSE -> { matrix.setRotate(-90f); matrix.postScale(-1f, 1f) }
                }
                if (matrix.isIdentity) return bitmap
                val rotated = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
                if (rotated !== bitmap) bitmap.recycle()
                return rotated
            } catch (error: Exception) {
                bitmap.recycle()
                throw error
            }
        }

        internal fun fromStored(bytes: ByteArray): NativeWallpaperImage {
            require(bytes.isNotEmpty() && bytes.size <= NativeWallpaperLimits.maxStoredBytes)
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            require(bounds.outMimeType == "image/jpeg" &&
                bounds.outWidth in 1..NativeWallpaperLimits.maxSide && bounds.outHeight in 1..NativeWallpaperLimits.maxSide)
            val verified = requireNotNull(BitmapFactory.decodeByteArray(bytes, 0, bytes.size))
            verified.recycle()
            return NativeWallpaperImage(bytes.copyOf(), bounds.outWidth, bounds.outHeight)
        }
    }
}

internal data class NativeWallpaperResolved(val source: NativeWallpaperScope, val image: NativeWallpaperImage)

/** Private, no-backup, account-scoped store; no arbitrary image paths. All writes
 * are atomic and encrypted using a distinct non-exportable AndroidKeyStore key.
 * Invoke disk methods off the UI thread, and re-check verified account/lock state
 * before rendering or writing anything after asynchronous picker completion.
 */
internal class NativeWallpaperStore(context: Context) {
    private val directory = context.applicationContext.noBackupFilesDir.resolve("native-wallpapers-v1")

    companion object {
        private const val alias = "ProMax.NativeWallpaper.v1"
        // Serialize file/keystore work across view instances in the app process.
        private val lock = Any()
    }

    private fun ensureFolder(create: Boolean): Boolean {
        require(!Files.isSymbolicLink(directory.toPath()))
        if (!directory.exists()) {
            if (!create) return false
            check(directory.mkdirs() || directory.isDirectory)
        }
        check(directory.isDirectory && directory.canonicalFile.parentFile == directory.parentFile?.canonicalFile)
        return true
    }

    private fun target(scope: NativeWallpaperScope): File {
        val file = directory.resolve(scope.storageName)
        check(file.absoluteFile.parentFile == directory.absoluteFile)
        // AtomicFile uses adjacent .bak and .new paths. None may be a symlink.
        for (f in listOf(file, File(file.path + ".bak"), File(file.path + ".new"))) {
            check(!Files.isSymbolicLink(f.toPath()) && (!f.exists() || f.isFile))
        }
        return file
    }

    private fun key(create: Boolean): SecretKey? {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = store.getKey(alias, null) as? SecretKey
        if (existing != null || !create) return existing
        // Never silently generate a replacement key over existing encrypted files.
        check(directory.listFiles()?.none { it.isFile } == true) { "Wallpaper key unavailable" }
        val generator = KeyGenerator.getInstance("AES", "AndroidKeyStore")
        generator.init(KeyGenParameterSpec.Builder(alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256).build())
        return generator.generateKey()
    }

    fun save(scope: NativeWallpaperScope, image: NativeWallpaperImage) = synchronized(lock) {
        check(ensureFolder(create = true))
        val file = AtomicFile(target(scope))
        val encrypted = NativeWallpaperCipher.seal(checkNotNull(key(create = true)), scope, image.bytesForStore())
        val stream = file.startWrite()
        try {
            stream.write(encrypted)
            file.finishWrite(stream)
        } catch (error: Exception) {
            file.failWrite(stream)
            throw error
        }
    }

    fun clear(scope: NativeWallpaperScope) = synchronized(lock) {
        if (ensureFolder(create = false)) {
            val file = target(scope)
            AtomicFile(file).delete()
            check(listOf(file, File(file.path + ".bak"), File(file.path + ".new")).none { it.exists() }) {
                "Could not remove wallpaper"
            }
        }
    }

    private fun read(scope: NativeWallpaperScope): NativeWallpaperImage? = try {
        if (!ensureFolder(create = false)) null
        else {
            val existingKey = key(create = false)
            if (existingKey == null) null
            else {
                val bytes = AtomicFile(target(scope)).openRead().use {
                    NativeWallpaperLimits.read(it, NativeWallpaperLimits.maxStoredBytes + 28)
                }
                NativeWallpaperImage.fromStored(NativeWallpaperCipher.open(existingKey, scope, bytes))
            }
        }
    } catch (_: Exception) { null }

    fun resolve(scope: NativeWallpaperScope): NativeWallpaperResolved? = synchronized(lock) {
        read(scope)?.let { NativeWallpaperResolved(scope, it) }
            ?: if (scope.chatId != null) read(scope.global)?.let { NativeWallpaperResolved(scope.global, it) } else null
    }
}
