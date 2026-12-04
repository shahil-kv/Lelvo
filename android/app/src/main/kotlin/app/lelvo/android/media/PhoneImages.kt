package app.lelvo.android.media

import android.content.Context
import android.net.Uri
import android.util.Size
import coil3.ImageLoader
import coil3.asImage
import coil3.decode.DataSource
import coil3.fetch.FetchResult
import coil3.fetch.Fetcher
import coil3.fetch.ImageFetchResult
import coil3.key.Keyer
import coil3.request.Options
import coil3.size.pxOrElse
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext

/** A photo or video on this phone, as a grid tile: Android's own thumbnail, which it makes once and keeps. */
data class PhoneThumbnail(val uri: Uri)

class PhoneThumbnailFetcher(
    private val context: Context,
    private val data: PhoneThumbnail,
    private val targetPx: Int,
) : Fetcher {
    override suspend fun fetch(): FetchResult = gate.withPermit {
        withContext(Dispatchers.IO) {
            val bitmap = context.contentResolver.loadThumbnail(data.uri, Size(targetPx, targetPx), null)
            ImageFetchResult(bitmap.asImage(), isSampled = true, dataSource = DataSource.DISK)
        }
    }

    class Factory(private val context: Context) : Fetcher.Factory<PhoneThumbnail> {
        override fun create(data: PhoneThumbnail, options: Options, imageLoader: ImageLoader): Fetcher =
            PhoneThumbnailFetcher(context, data, bucketSize(options))
    }

    internal companion object {
        const val SIZE = 512
        private val gate = Semaphore(8)

        /** Bucket to 128 px steps (128..512) so 5- and 8-column grids don't allocate 1 MB 512×512 bitmaps per tile. */
        fun bucketSize(options: Options): Int {
            val req = maxOf(options.size.width.pxOrElse { SIZE }, options.size.height.pxOrElse { SIZE })
            return (((req + 127) / 128) * 128).coerceIn(128, SIZE)
        }
    }
}

class PhoneThumbnailKeyer : Keyer<PhoneThumbnail> {
    override fun key(data: PhoneThumbnail, options: Options) = "pt_${data.uri}_${PhoneThumbnailFetcher.bucketSize(options)}"
}
