package app.lelvo.data

import android.media.ExifInterface
import java.io.File

/**
 * Step 12 (Plus): Safe Share privacy stripper on Android (zero extra dependencies — framework `ExifInterface`).
 * Mirrors Apple `SafeShareService.swift`: creates a temporary copy of an image with GPS coordinates,
 * timestamps, camera make/model, and software tags removed while preserving display orientation.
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
        val exif = ExifInterface(destination.absolutePath)
        for (tag in STRIPPED_TAGS) {
            exif.setAttribute(tag, null)
        }
        exif.saveAttributes()
    }
}
