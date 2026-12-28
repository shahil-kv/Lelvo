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
        ExifInterface.TAG_GPS_IMG_DIRECTION,
        ExifInterface.TAG_GPS_IMG_DIRECTION_REF,
        ExifInterface.TAG_GPS_SPEED,
        ExifInterface.TAG_GPS_SPEED_REF,
        ExifInterface.TAG_GPS_AREA_INFORMATION,
        ExifInterface.TAG_DATETIME,
        ExifInterface.TAG_DATETIME_ORIGINAL,
        ExifInterface.TAG_DATETIME_DIGITIZED,
        ExifInterface.TAG_OFFSET_TIME,
        ExifInterface.TAG_OFFSET_TIME_ORIGINAL,
        ExifInterface.TAG_OFFSET_TIME_DIGITIZED,
        ExifInterface.TAG_SUBSEC_TIME,
        ExifInterface.TAG_SUBSEC_TIME_ORIGINAL,
        ExifInterface.TAG_SUBSEC_TIME_DIGITIZED,
        ExifInterface.TAG_MAKE,
        ExifInterface.TAG_MODEL,
        ExifInterface.TAG_MAKER_NOTE,
        "LensMake",
        "LensModel",
        "LensSerialNumber",
        "BodySerialNumber",
        "CameraOwnerName",
        ExifInterface.TAG_SOFTWARE,
        ExifInterface.TAG_USER_COMMENT,
        ExifInterface.TAG_IMAGE_DESCRIPTION,
        ExifInterface.TAG_ARTIST,
        ExifInterface.TAG_COPYRIGHT,
    )

    /**
     * Copies [source] to [destination] and strips sensitive GPS, camera, lens, and timestamp EXIF tags.
     * Returns the actual written file (may have a `.jpg` extension if JPEG fallback was required for HEIC/RAW).
     */
    fun stripMetadata(source: File, destination: File): File {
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
        if (savedInPlace) return destination

        // Fallback for formats ExifInterface cannot rewrite in place (e.g. HEIC): re-encode pixels cleanly as JPEG
        // with zero EXIF, using a .jpg extension so receiving apps don't choke on JPEG bytes inside a .heic name.
        val jpegDest = if (destination.extension.equals("jpg", ignoreCase = true) ||
            destination.extension.equals("jpeg", ignoreCase = true)
        ) {
            destination
        } else {
            destination.delete()
            File(destination.parentFile, "${destination.nameWithoutExtension}.jpg")
        }
        val decoded = BitmapFactory.decodeFile(source.absolutePath)
            ?: throw IllegalStateException("Couldn't read this photo to remove location and camera info.")
        val oriented = applyOrientation(decoded, orientation)
        try {
            FileOutputStream(jpegDest).use { out ->
                if (!oriented.compress(Bitmap.CompressFormat.JPEG, 95, out)) {
                    jpegDest.delete()
                    throw IllegalStateException("Couldn't create a clean copy to share.")
                }
            }
        } finally {
            if (oriented !== decoded) oriented.recycle()
            decoded.recycle()
        }
        return jpegDest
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
