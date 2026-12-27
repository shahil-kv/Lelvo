package app.lelvo.data

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import java.io.File
import java.io.FileOutputStream

/**
 * Safe Share privacy stripper on Android (zero extra dependencies — framework `ExifInterface`).
 * Mirrors Apple `SafeShareService.swift`: creates a temporary copy of an image with GPS coordinates,
 * timestamps, camera make/model, lens, and software tags removed while preserving display orientation.
 * Falls back to clean JPEG re-encoding when `ExifInterface.saveAttributes()` does not support a format (e.g. HEIC).
 */
object SafeShareService {
    private val STRIPPED_TAGS = listOf(
        ExifInterface.TAG_GPS_LATITUDE,
        ExifInterface.TAG_GPS_LATITUDE_REF,
        ExifInterface.TAG_GPS_LONGITUDE,
        ExifInterface.TAG_GPS_LONGITUDE_REF,
        ExifInterface.TAG_GPS_ALTITUDE,
        ExifInterface.TAG_GPS_ALTITUDE_REF,
        ExifInterface.TAG_GPS_TIMESTAMP,
        ExifInterface.TAG_GPS_DATESTAMP,
        ExifInterface.TAG_GPS_PROCESSING_METHOD,
        ExifInterface.TAG_GPS_DEST_LATITUDE,
        ExifInterface.TAG_GPS_DEST_LATITUDE_REF,
        ExifInterface.TAG_GPS_DEST_LONGITUDE,
        ExifInterface.TAG_GPS_DEST_LONGITUDE_REF,
        ExifInterface.TAG_DATETIME,
        ExifInterface.TAG_DATETIME_ORIGINAL,
        ExifInterface.TAG_DATETIME_DIGITIZED,
        ExifInterface.TAG_MAKE,
        ExifInterface.TAG_MODEL,
        ExifInterface.TAG_SOFTWARE,
        ExifInterface.TAG_USER_COMMENT,
        ExifInterface.TAG_IMAGE_DESCRIPTION,
        ExifInterface.TAG_ARTIST,
        ExifInterface.TAG_COPYRIGHT,
    )

    /** Copies [source] to [destination] and strips sensitive GPS, camera, and timestamp EXIF tags. */
    fun stripMetadata(source: File, destination: File) {
        source.copyTo(destination, overwrite = true)
        val orientation = runCatching {
            ExifInterface(source.absolutePath).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            )
        }.getOrDefault(ExifInterface.ORIENTATION_NORMAL)

        val savedInPlace = runCatching {
            val exif = ExifInterface(destination.absolutePath)
            for (tag in STRIPPED_TAGS) {
                exif.setAttribute(tag, null)
            }
            exif.saveAttributes()
        }.isSuccess
        if (savedInPlace) return

        // Fallback for formats ExifInterface cannot rewrite in place (e.g. HEIC): re-encode pixels cleanly with zero EXIF.
        val decoded = BitmapFactory.decodeFile(source.absolutePath)
            ?: throw IllegalStateException("Couldn't read this photo to remove location and camera info.")
        val oriented = applyOrientation(decoded, orientation)
        try {
            FileOutputStream(destination).use { out ->
                if (!oriented.compress(Bitmap.CompressFormat.JPEG, 95, out)) {
                    throw IllegalStateException("Couldn't create a clean copy to share.")
                }
            }
        } finally {
            if (oriented !== decoded) oriented.recycle()
            decoded.recycle()
        }
    }

    private fun applyOrientation(bitmap: Bitmap, orientation: Int): Bitmap {
        val m = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> m.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> m.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> m.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> m.preScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> m.preScale(1f, -1f)
            else -> return bitmap
        }
        return Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, m, true)
    }
}
