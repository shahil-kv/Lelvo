package app.lelvo.data

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.os.Build
import java.io.File
import java.io.FileOutputStream

/**
 * Safe Share privacy stripper on Android (zero extra dependencies — framework `BitmapFactory` + `ExifInterface`).
 * Mirrors Apple `SafeShareService.swift`: decodes pixels, bakes in EXIF display orientation, and re-encodes
 * cleanly to a fresh file so GPS, EXIF, XMP, IPTC, COM comments, PNG text chunks, and embedded thumbnails
 * are completely stripped.
 */
object SafeShareService {
    /**
     * Decodes [source] pixels, applies display orientation, and writes a metadata-free copy to [destination]
     * (preserving PNG/WebP/JPEG formats and converting other formats such as HEIC to JPEG with a `.jpg` extension).
     * Returns the actual written file.
     */
    fun stripMetadata(source: File, destination: File): File {
        val orientation = runCatching {
            ExifInterface(source.absolutePath).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            )
        }.getOrDefault(ExifInterface.ORIENTATION_NORMAL)

        val ext = destination.extension.lowercase()
        val (format, quality, target) = when (ext) {
            "png" -> Triple(Bitmap.CompressFormat.PNG, 100, destination)
            "webp" -> {
                val webpFormat = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    Bitmap.CompressFormat.WEBP_LOSSY
                } else {
                    @Suppress("DEPRECATION")
                    Bitmap.CompressFormat.WEBP
                }
                Triple(webpFormat, 95, destination)
            }
            "jpg", "jpeg" -> Triple(Bitmap.CompressFormat.JPEG, 95, destination)
            else -> {
                if (destination.exists()) destination.delete()
                Triple(
                    Bitmap.CompressFormat.JPEG,
                    95,
                    File(destination.parentFile, "${destination.nameWithoutExtension}.jpg"),
                )
            }
        }

        val decoded = BitmapFactory.decodeFile(source.absolutePath)
            ?: throw IllegalStateException("Couldn't read this photo to remove location and camera info.")
        val oriented = applyOrientation(decoded, orientation)
        try {
            FileOutputStream(target).use { out ->
                if (!oriented.compress(format, quality, out)) {
                    target.delete()
                    throw IllegalStateException("Couldn't create a clean copy to share.")
                }
            }
        } finally {
            if (oriented !== decoded) oriented.recycle()
            decoded.recycle()
        }
        return target
    }

    private fun applyOrientation(bitmap: Bitmap, orientation: Int): Bitmap {
        val m = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> m.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> m.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> m.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> m.preScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> m.preScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                m.postRotate(90f)
                m.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                m.postRotate(270f)
                m.postScale(-1f, 1f)
            }
            else -> return bitmap
        }
        return Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, m, true)
    }
}
