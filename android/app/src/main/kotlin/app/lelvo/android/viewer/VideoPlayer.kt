package app.lelvo.android.viewer

import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import android.net.Uri
import androidx.annotation.OptIn
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.material3.TextButton
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.Canvas
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.SeekParameters
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.media.CloudDataSource
import app.lelvo.android.media.VideoDecoders
import app.lelvo.core.index.LibraryItem
import app.lelvo.core.support.AppLog
import app.lelvo.android.shell.Messages
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.video.StreamingCopyPolicy
import app.lelvo.core.video.VideoLabels
import app.lelvo.core.video.VideoNavigation
import app.lelvo.core.video.VideoPreference
import app.lelvo.core.video.VideoQualityPolicy
import app.lelvo.core.video.VideoVersion
import app.lelvo.core.video.hasFastVersion
import app.lelvo.data.DemoMode
import app.lelvo.data.Prefs
import app.lelvo.data.media.MediaException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * One video in the viewer: its player, what the controls show, and for a cloud video which version plays (iOS
 * `CloudVideoSession` and `PlaybackState`). With Automatic quality, a stall of a few seconds on the original switches
 * to the fast version, never against the user's own pick.
 */
/** Videos whose fast version was found to show the wrong picture in this run: they open on the original at once. */
private val brokenFast: MutableSet<String> = java.util.concurrent.ConcurrentHashMap.newKeySet()

@OptIn(UnstableApi::class)
@Stable
internal class VideoSession(
    val player: ExoPlayer,
    private val app: LelvoApp,
    /** Null for a phone or demo video: it has one version. */
    private val item0: LibraryItem?,
    private val scope: CoroutineScope,
) {
    /** The item as the library has it now: a remade fast version changes its parts, and the old ones are gone. */
    var item: LibraryItem? = item0
        private set
    var playing by mutableStateOf(false)
    /** Play was asked for (it may still be loading): the button then offers Pause. */
    var wantsPlay by mutableStateOf(true)
    var ended by mutableStateOf(false)
    var buffering by mutableStateOf(true)
    var firstFrame by mutableStateOf(false)
    /** The picture is on screen in its real shape; stays true through a quality switch (the last frame shows on). */
    var shown by mutableStateOf(false)
    var position by mutableFloatStateOf(0f)
    /** How far the video is loaded, in seconds: drawn lighter on the scrubber, like Google Photos. */
    var buffered by mutableFloatStateOf(0f)
    var duration by mutableFloatStateOf(item?.duration?.toFloat() ?: 0f)
    var muted by mutableStateOf(false)
    var speed by mutableFloatStateOf(1f)
    var error by mutableStateOf<String?>(null)
    var version by mutableStateOf(VideoVersion.Original)
    var switching by mutableStateOf(false)
    private var userChose = false
    private var stall: Job? = null
    /** When the version on screen was asked for: opening, or the last quality switch. */
    private var opened = System.currentTimeMillis()
    private val preference = when (app.prefs.videoQuality) {
        Prefs.VideoQuality.Original -> VideoPreference.Original
        Prefs.VideoQuality.Fast -> VideoPreference.Fast
        Prefs.VideoQuality.Automatic -> VideoPreference.Automatic
    }

    val hasFast: Boolean get() = item?.hasFastVersion == true

    /** The fast version shows the wrong picture (stretched or with bars: an older build wrote some): the original plays and the menu offers a remake. */
    var fastBroken by mutableStateOf(item0?.id?.let(brokenFast::contains) == true)
    /** The fast version failed to load/play in this session: stay on the original instead of bouncing back after a stall. */
    private var fastFailed = false

    /** "Make fast version" is running, or just failed (shown briefly in the pill), as on iOS. */
    var making by mutableStateOf(false)
    var makeFailed by mutableStateOf(false)

    /** A backed-up cloud video with no fast version: the pill offers to make one. */
    val canMakeFast: Boolean get() = item?.let { !hasFast && it.status == ItemStatus.BackedUp } == true

    /** [remake]: replaces a fast version that plays wrong (the original is untouched). */
    fun makeFastVersion(remake: Boolean = false) {
        val id = item?.id ?: return
        if (making) return
        making = true
        makeFailed = false
        scope.launch {
            // The old fast version is deleted from Telegram first: play the original meanwhile, and come back to the new one.
            val wasFast = remake && version == VideoVersion.Fast
            if (wasFast) switchTo(VideoVersion.Original, whileMaking = true)
            try {
                app.backup.makeFastVersion(id, remake)
                app.store.item(id)?.let { item = it }
                if (remake) { brokenFast.remove(id); fastBroken = false }
                if (wasFast) switchTo(VideoVersion.Fast, whileMaking = true)
                else Messages.show(Messages.Style.Success, "Fast version ready", "It plays from the next time you open this video.")
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                AppLog.warn("Make fast version failed: ${e::class.simpleName}")
                app.store.item(id)?.let { item = it }
                makeFailed = true
                Messages.show(Messages.Style.Failure, "Couldn't make a fast version", e.message)
                kotlinx.coroutines.delay(3_000)
                makeFailed = false
            } finally {
                making = false
            }
        }
    }

    /** This phone can decode the original smoothly (`VideoDecoders.canPlay`); asked once per video. */
    val originalPlayable: Boolean = item0 == null || VideoDecoders.canPlay(
        item0.codec,
        item0.width,
        item0.height,
        // Captions don't store fps; 4K originals above 35 Mbit/s are typically 60 fps and stutter on 4K30 chips.
        fps = if (maxOf(item0.width, item0.height) >= 3840 && (StreamingCopyPolicy.bitsPerSecond(item0) ?: 0.0) > 35_000_000.0) 60.0 else 30.0,
    )

    /** Frames for the scrubber, made the first time it's dragged. */
    val strip = FrameStrip(scope)
    private var localUri: Uri? = null

    /** Loads the strip, from the fast version where there is one: smaller, so its keyframes cost less to reach. */
    fun loadStrip() {
        val source = localUri?.let { FrameStrip.Source.Local(it) }
            ?: item?.let { FrameStrip.Source.Cloud(app.reader, it, if (hasFast) "sp" else app.media.displayedRole(it)) }
            ?: return
        strip.load(app, source, duration.toDouble())
    }

    fun start(phone: Uri?) {
        val demo = item?.let(DemoMode::assetUri)
        localUri = phone ?: demo?.let(Uri::parse)
        when {
            phone != null -> player.setMediaItem(MediaItem.fromUri(phone))
            demo != null -> player.setMediaItem(MediaItem.fromUri(demo))
            item0 != null -> {
                version = if (fastBroken) VideoVersion.Original else VideoQualityPolicy.initial(preference, hasFast, originalPlayable)
                player.setMediaSource(source(item0, version))
                VideoNavigation.resumePosition(app.positions.position(item0.id), item0.duration ?: 0.0)?.let { player.seekTo((it * 1000).toLong()) }
            }
        }
        player.addListener(object : Player.Listener {
            override fun onRenderedFirstFrame() {
                if (firstFrame) return
                AppLog.info("Video timing: ${source()}, first frame after ${System.currentTimeMillis() - opened} ms")
                // The first frame can arrive before the view has taken the video's shape, and then showed stretched
                // across the whole screen for a moment. Two frames later the layout has caught up.
                firstFrame = true
                scope.launch {
                    delay(34)
                    shown = true
                }
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) { playing = isPlaying }

            override fun onVideoSizeChanged(size: androidx.media3.common.VideoSize) {
                val now = item ?: return
                if (version != VideoVersion.Fast || now.hasEdit || size.width <= 0 || size.height <= 0 || DemoMode.assetUri(now) != null) return
                val shownWidth = Math.round(size.width * size.pixelWidthHeightRatio)
                if (!VideoQualityPolicy.fastVersionMatches(now.width, now.height, shownWidth, size.height, allowTurned = true)) {
                    AppLog.warn("Video quality: the fast version is ${shownWidth}×${size.height} for a ${now.width}×${now.height} video, playing the original")
                    brokenFast.add(now.id)
                    fastBroken = true
                    switchTo(VideoVersion.Original)
                }
            }

            override fun onPlaybackStateChanged(state: Int) {
                buffering = state == Player.STATE_BUFFERING || state == Player.STATE_IDLE
                ended = state == Player.STATE_ENDED
                if (player.duration > 0) duration = player.duration / 1000f
                watchStall()
            }

            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                wantsPlay = playWhenReady
                watchStall()
            }

            override fun onPlayerError(e: PlaybackException) {
                if (!fellBackAfterError && fallbackAfterFailure()) {
                    fellBackAfterError = true
                    return
                }
                error = (generateSequence<Throwable>(e) { it.cause }.firstOrNull { it is MediaException } as? MediaException)?.message
                    ?: "This video can't play right now. Check your connection and try again."
                AppLog.warn("Video: ${source()} failed: ${e.errorCodeName}")
            }
        })
        // "Loop videos" in Backup options: start again instead of stopping on the last frame.
        player.repeatMode = if (app.prefs.loopVideos) Player.REPEAT_MODE_ONE else Player.REPEAT_MODE_OFF
        player.prepare()
        player.playWhenReady = true
    }

    private var fellBackAfterError = false

    /** Tries the other stored version when the current one fails to play (iOS `fallbackAfterFailure`). */
    private fun fallbackAfterFailure(): Boolean {
        val currentItem = item ?: return false
        if (DemoMode.assetUri(currentItem) != null) return false
        val alt = if (version == VideoVersion.Original) VideoVersion.Fast else VideoVersion.Original
        if (alt == VideoVersion.Fast && (!hasFast || fastBroken || fastFailed || making)) return false
        if (version == VideoVersion.Fast) fastFailed = true
        AppLog.warn("Video quality: ${source()} failed, falling back to ${if (alt == VideoVersion.Fast) "fast version" else "original"}")
        switchTo(alt)
        return true
    }

    /** "Try again" after an error: ExoPlayer stays failed until it is prepared again, with the same source. */
    fun retry() {
        fellBackAfterError = false
        fastFailed = false
        error = null
        wantsPlay = true
        player.prepare()
        player.playWhenReady = true
    }

    fun describe(): String = source()

    private fun source(): String = when {
        item0 == null -> "phone video"
        DemoMode.assetUri(item0) != null -> "demo"
        version == VideoVersion.Fast -> "fast version"
        else -> "original"
    }

    private fun source(item: LibraryItem, v: VideoVersion): MediaSource {
        val role = if (v == VideoVersion.Fast) "sp" else app.media.displayedRole(item)
        return ProgressiveMediaSource.Factory(CloudDataSource.Factory(app.reader, item, role))
            .createMediaSource(MediaItem.fromUri("lelvo://item/${item.id}/$role"))
    }

    /** The original waiting for data while it should play: after a few seconds, the fast version takes over. */
    private fun watchStall() {
        stall?.cancel()
        val waiting = player.playWhenReady && player.playbackState == Player.STATE_BUFFERING
        if (!waiting || switching || fastBroken || fastFailed || !VideoQualityPolicy.fallsBackOnStall(version, preference, hasFast, userChose)) return
        stall = scope.launch {
            delay((VideoQualityPolicy.STALL_SECONDS_BEFORE_FALLBACK * 1000).toLong())
            if (player.playbackState != Player.STATE_BUFFERING) return@launch
            AppLog.info("Video quality: stalled for ${VideoQualityPolicy.STALL_SECONDS_BEFORE_FALLBACK.toInt()} s on the original")
            switchTo(VideoVersion.Fast)
        }
    }

    /** From the quality menu: never switch on our own after that. */
    fun choose(v: VideoVersion) {
        userChose = true
        if (v == VideoVersion.Fast) fastFailed = false
        switchTo(v)
    }

    /** Swaps the version at the same moment, playing on if it was playing. */
    private fun switchTo(v: VideoVersion, whileMaking: Boolean = false) {
        val item = item ?: return
        // While a fast version is being remade the old one no longer exists in Telegram.
        if (v == version || switching || (v == VideoVersion.Fast && (!hasFast || (making && !whileMaking)))) return
        switching = true
        stall?.cancel()
        val at = player.currentPosition
        version = v
        firstFrame = false
        opened = System.currentTimeMillis()
        player.setMediaSource(source(item, v), at)
        player.prepare()
        AppLog.info("Video quality: switched to the ${if (v == VideoVersion.Fast) "fast version" else "original"} at ${"%.1f".format(at / 1000.0)} s")
        scope.launch {
            // Done once the new version shows a picture or can play.
            while (!firstFrame && player.playbackState == Player.STATE_BUFFERING) delay(100)
            switching = false
        }
    }

    /** At the end, Play starts again from the beginning (it used to pause there). */
    fun togglePlay() {
        if (player.playbackState == Player.STATE_ENDED) {
            player.seekTo(0)
            player.playWhenReady = true
            return
        }
        player.playWhenReady = !player.playWhenReady
    }

    fun toggleMute() {
        muted = !muted
        player.volume = if (muted) 0f else 1f
    }

    fun setRate(s: Float) {
        speed = s
        player.setPlaybackSpeed(s)
    }

    fun skip(by: Double) {
        val to = VideoNavigation.skipTarget(player.currentPosition / 1000.0, duration.toDouble(), by)
        player.seekTo((to * 1000).toLong())
        position = to.toFloat()
    }

    var isScrubbing by mutableStateOf(false)
        private set
    private var resumeAfterScrub by mutableStateOf(false)
    private var lastScrubMs = 0L
    private var lastScrubSec = Float.NaN

    /** Keeps the play/pause button showing Pause while scrubbing a playing video (no Play/Pause flicker). */
    val showsPauseIcon: Boolean get() = (wantsPlay && !ended) || (isScrubbing && resumeAfterScrub)

    /** Pauses playback while dragging so audio and frames don't fight the thumb (iOS `beginScrub`). */
    fun beginScrub() {
        if (isScrubbing) return
        isScrubbing = true
        resumeAfterScrub = player.playWhenReady && player.playbackState != Player.STATE_ENDED
        player.pause()
        lastScrubMs = 0L
        lastScrubSec = Float.NaN
    }

    /** While the scrubber moves: throttled keyframe preview, skipping tiny jitters (especially at 0 s). */
    fun scrub(seconds: Float) {
        val clamped = seconds.coerceIn(0f, maxOf(duration, seconds))
        val now = android.os.SystemClock.uptimeMillis()
        if (!lastScrubSec.isNaN() && kotlin.math.abs(clamped - lastScrubSec) < 0.04f) return
        if (now - lastScrubMs < 60L && clamped > 0.05f) return
        lastScrubMs = now
        lastScrubSec = clamped
        player.setSeekParameters(if (clamped <= 0.05f) SeekParameters.EXACT else SeekParameters.CLOSEST_SYNC)
        player.seekTo((clamped * 1000).toLong())
    }

    /**
     * Where the scrubber was let go. Landing up to half a second early on a keyframe shows the picture at once; an
     * exact frame would first need everything from the keyframe before it, which may still be downloading (iOS seek).
     */
    fun seekEnded(seconds: Float) {
        val clamped = seconds.coerceIn(0f, maxOf(duration, seconds))
        val shouldResume = resumeAfterScrub
        resumeAfterScrub = false
        isScrubbing = false
        lastScrubSec = Float.NaN
        player.setSeekParameters(if (clamped <= 0.05f) SeekParameters.EXACT else SeekParameters(500_000, 0))
        player.seekTo((clamped * 1000).toLong())
        position = clamped
        if (shouldResume) player.play()
    }

    fun release() {
        stall?.cancel()
        strip.cancel()
        val item = item
        if (item != null && DemoMode.assetUri(item) == null) {
            val d = if (player.duration > 0) player.duration / 1000.0 else item.duration ?: 0.0
            app.positions.record(item.id, player.currentPosition / 1000.0, d)
        }
        player.release()
    }
}

/**
 * A video page: the picture, see-through until its first frame; the controls (play, scrubber, times, speed, sound)
 * sit in the viewer's bottom panel ([VideoControls]). A tap shows or hides the bars; a double tap on either side
 * skips 10 seconds, in the middle it plays or pauses.
 * The sound stops when the page or the viewer goes away (iOS #115) and when the app leaves the screen.
 */
@OptIn(UnstableApi::class)
@Composable
internal fun VideoPage(
    key: String, phone: Uri?, item: LibraryItem?, chrome: Boolean, onTap: () -> Unit, onSession: (VideoSession?) -> Unit,
) {
    val context = LocalContext.current
    val app = context.applicationContext as LelvoApp
    val scope = rememberCoroutineScope()
    val session = remember(key) {
        val player = ExoPlayer.Builder(context, VideoDecoders.renderers(context))
            // Another app's sound pauses it, and so do headphones coming out, like any Android player.
            .setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(), true)
            .setHandleAudioBecomingNoisy(true)
            // Start once half a second is buffered, not Media3's 2.5 s: Telegram delivers a fast version two to four
            // times faster than it plays, so it keeps ahead (iOS `startSoon`). A stall later waits for 1.5 s.
            .setLoadControl(
                DefaultLoadControl.Builder()
                    .setBufferDurationsMs(15_000, 50_000, 500, 1_500)
                    .setTargetBufferBytes(16 * 1024 * 1024)
                    .build(),
            )
            .build()
        VideoSession(player, app, item, scope).also {
            player.addAnalyticsListener(VideoDecoders.logging { it.describe() })
            it.start(phone)
        }
    }
    DisposableEffect(session) {
        onSession(session)
        onDispose { onSession(null); session.release() }
    }
    // Without this the screen dimmed and locked in the middle of a film.
    val view = androidx.compose.ui.platform.LocalView.current
    DisposableEffect(view, session.playing) {
        view.keepScreenOn = session.playing
        onDispose { view.keepScreenOn = false }
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, session) {
        val observer = LifecycleEventObserver { _, e ->
            when (e) {
                Lifecycle.Event.ON_STOP -> session.player.pause()
                // Back on screen the surface is new and empty: a paused video showed black until played. Seeking to
                // where it is draws that frame again.
                Lifecycle.Event.ON_START -> if (!session.player.playWhenReady) session.player.seekTo(session.player.currentPosition)
                else -> Unit
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    LaunchedEffect(session, session.playing, chrome) {
        if (!session.playing && !chrome) return@LaunchedEffect
        while (true) {
            if (!session.isScrubbing) session.position = session.player.currentPosition / 1000f
            session.buffered = session.player.bufferedPosition / 1000f
            delay(250)
        }
    }
    var skipped by remember { mutableStateOf<Pair<Int, Long>?>(null) }

    Box(Modifier.fillMaxSize()) {
        AndroidView(
            factory = {
                (android.view.LayoutInflater.from(it).inflate(R.layout.video_surface, null) as PlayerView).apply {
                    // The backup knows the video's shape: the view takes it before any frame arrives.
                    if (item != null && item.width > 0 && item.height > 0) {
                        findViewById<AspectRatioFrameLayout>(androidx.media3.ui.R.id.exo_content_frame)?.setAspectRatio(item.width.toFloat() / item.height)
                    }
                    this.player = session.player
                }
            },
            // Hidden until its first frame has its real shape; the poster under it ([VideoSlot]) shows meanwhile (it
            // leaves see-through bars around a portrait or landscape picture, where a stretched frame showed through).
            update = { it.alpha = if (session.shown) 1f else 0f },
            modifier = Modifier.fillMaxSize(),
        )
        // Taps over the whole picture: one shows or hides the bars, two on a side skip.
        Box(
            Modifier.fillMaxSize().pointerInput(session) {
                detectTapGestures(
                    onTap = { onTap() },
                    onDoubleTap = { p ->
                        val side = when {
                            p.x < size.width / 3f -> -1
                            p.x > size.width * 2 / 3f -> 1
                            else -> 0
                        }
                        if (side == 0) session.togglePlay() else {
                            session.skip(side * VideoNavigation.SKIP)
                            skipped = side to System.nanoTime()
                        }
                    },
                )
            }.semantics { contentDescription = "Video" },
        )
        if ((session.buffering || session.switching) && session.error == null &&
            (session.switching || (session.wantsPlay && !session.playing) || !session.firstFrame)
        ) {
            // Download ring: determinate when ExoPlayer reports buffered end, else quiet spin (iOS `VideoDownloadRing`).
            val loaded = session.buffered.takeIf { it > 0f && session.duration > 0f }
                ?.let { (it / session.duration).coerceIn(0f, 1f) }
            VideoDownloadRing(progress = loaded, modifier = Modifier.align(Alignment.Center))
        } else if (chrome && session.error == null && (!session.wantsPlay || session.ended)) {
            // Only while paused, like Google Photos: a playing video keeps its picture clear.
            IconButton(
                onClick = session::togglePlay,
                modifier = Modifier.align(Alignment.Center).size(72.dp).background(Color.Black.copy(alpha = 0.45f), CircleShape),
            ) {
                Icon(painterResource(R.drawable.ic_play), "Play", tint = Color.White, modifier = Modifier.size(40.dp))
            }
        }
        skipped?.let { (side, id) ->
            LaunchedEffect(id) { delay(600); skipped = null }
            SkipFeedback(side, Modifier.align(if (side < 0) Alignment.CenterStart else Alignment.CenterEnd))
        }
        session.error?.let { ViewerNotice(it, Modifier.align(Alignment.Center), onRetry = session::retry) }
    }
}

/** Thin ring while a cloud video buffers (iOS `VideoDownloadRing`). */
@Composable
private fun VideoDownloadRing(progress: Float?, modifier: Modifier = Modifier) {
    Box(
        modifier.size(64.dp).background(Color.Black.copy(alpha = 0.35f), CircleShape),
        contentAlignment = Alignment.Center,
    ) {
        if (progress != null) {
            CircularProgressIndicator(
                progress = { progress },
                color = Color.White,
                trackColor = Color.White.copy(alpha = 0.18f),
                strokeWidth = 3.dp,
                modifier = Modifier.size(44.dp),
            )
            Text(
                "${(progress * 100).toInt().coerceIn(0, 100)}%",
                color = Color.White,
                style = MaterialTheme.typography.labelSmall,
            )
        } else {
            CircularProgressIndicator(color = Color.White, strokeWidth = 3.dp, modifier = Modifier.size(44.dp))
        }
    }
}

@Composable
private fun SkipFeedback(side: Int, modifier: Modifier) {
    Box(modifier.padding(horizontal = 40.dp).size(72.dp).background(Color.Black.copy(alpha = 0.35f), CircleShape), contentAlignment = Alignment.Center) {
        Icon(
            painterResource(if (side < 0) R.drawable.ic_replay_10 else R.drawable.ic_forward_10),
            if (side < 0) "Back 10 seconds" else "Forward 10 seconds", tint = Color.White, modifier = Modifier.size(36.dp),
        )
    }
}

/**
 * The video controls in the viewer's bottom panel, above the actions, the way Google Photos lays them out: a thin
 * scrubber across the width (what's loaded drawn lighter), then play or pause, the times, speed and sound.
 */
@kotlin.OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun VideoControls(session: VideoSession, modifier: Modifier = Modifier) {
    var scrubbing by remember { mutableStateOf<Float?>(null) }
    var menu by remember { mutableStateOf(false) }
    val shown = scrubbing ?: session.position
    val total = maxOf(session.duration, 0.1f)
    Column(modifier.fillMaxWidth().padding(horizontal = 8.dp)) {
        androidx.compose.animation.AnimatedVisibility(
            visible = scrubbing != null && session.strip.frames.isNotEmpty(),
            enter = androidx.compose.animation.fadeIn(androidx.compose.animation.core.tween(150)),
            exit = androidx.compose.animation.fadeOut(androidx.compose.animation.core.tween(150)),
        ) {
            FrameStripView(session.strip.frames, shown / total, Modifier.padding(horizontal = 16.dp).padding(bottom = 6.dp))
        }
        Slider(
            value = shown.coerceIn(0f, total), valueRange = 0f..total,
            onValueChange = {
                if (scrubbing == null) {
                    session.loadStrip()
                    session.beginScrub()
                }
                scrubbing = it
                session.scrub(it)
            },
            onValueChangeFinished = { scrubbing?.let(session::seekEnded); scrubbing = null },
            thumb = { Box(Modifier.size(if (scrubbing != null) 18.dp else 14.dp).background(Color.White, CircleShape)) },
            track = { state ->
                val range = state.valueRange.endInclusive - state.valueRange.start
                val played = if (range > 0) (state.value - state.valueRange.start) / range else 0f
                val loaded = (session.buffered / total).coerceIn(played, 1f)
                Canvas(Modifier.fillMaxWidth().height(4.dp)) {
                    val r = CornerRadius(size.height / 2)
                    drawRoundRect(Color.White.copy(alpha = 0.25f), cornerRadius = r)
                    drawRoundRect(Color.White.copy(alpha = 0.45f), size = Size(size.width * loaded, size.height), cornerRadius = r)
                    drawRoundRect(Color.White, size = Size(size.width * played, size.height), cornerRadius = r)
                }
            },
            modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp).height(32.dp).semantics {
                contentDescription = "Position"
                stateDescription = "${VideoLabels.time(shown.toDouble())} of ${VideoLabels.time(total.toDouble())}"
            },
        )
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            val pause = session.showsPauseIcon
            IconButton(onClick = session::togglePlay) {
                Icon(painterResource(if (pause) R.drawable.ic_pause else R.drawable.ic_play), if (pause) "Pause" else "Play", tint = Color.White)
            }
            Text(
                "${VideoLabels.time(shown.toDouble())} / ${VideoLabels.time(total.toDouble())}",
                color = Color.White, style = MaterialTheme.typography.labelLarge,
            )
            Spacer(Modifier.weight(1f))
            Box {
                TextButton(onClick = { menu = true }) {
                    Text(if (session.speed == 1f) "1×" else VideoLabels.speed(session.speed), color = Color.White, style = MaterialTheme.typography.labelLarge)
                }
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    Text("Playback speed", style = MaterialTheme.typography.labelMedium, modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp))
                    for (s in VideoLabels.speeds) DropdownMenuItem(
                        text = { Text(VideoLabels.speed(s)) },
                        trailingIcon = { if (s == session.speed) Icon(painterResource(R.drawable.ic_check), null) },
                        onClick = { menu = false; session.setRate(s) },
                    )
                }
            }
            IconButton(onClick = session::toggleMute) {
                Icon(painterResource(if (session.muted) R.drawable.ic_volume_off else R.drawable.ic_volume_up), if (session.muted) "Unmute" else "Mute", tint = Color.White)
            }
        }
    }
}

/**
 * The quality pill on a cloud video with a fast version, in the top bar: says what plays and switches to the other
 * version at any time (iOS `VideoQualityMenu`).
 */
/** For a video without a fast version (iOS: the pill offers "Make Fast Version"). */
@Composable
internal fun MakeFastPill(session: VideoSession) {
    Row(
        Modifier.background(Color.White.copy(alpha = 0.18f), RoundedCornerShape(50))
            .pointerInput(Unit) { detectTapGestures { session.makeFastVersion() } }
            .padding(horizontal = 12.dp, vertical = 6.dp)
            .semantics { contentDescription = if (session.making) "Making a fast version" else "Make fast version" },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (session.making) CircularProgressIndicator(color = Color.White, strokeWidth = 2.dp, modifier = Modifier.size(14.dp))
        Text(
            when { session.making -> "Making fast version…"; session.makeFailed -> "Couldn't make it"; else -> "Make fast version" },
            color = Color.White, style = MaterialTheme.typography.labelLarge,
        )
    }
}

@Composable
internal fun QualityPill(session: VideoSession) {
    var menu by remember { mutableStateOf(false) }
    val title = if (session.version == VideoVersion.Original) "Original" else "Fast"
    Box {
        Row(
            Modifier.background(Color.White.copy(alpha = 0.18f), RoundedCornerShape(50))
                .pointerInput(Unit) { detectTapGestures { menu = true } }
                .padding(horizontal = 12.dp, vertical = 6.dp)
                .semantics {
                    contentDescription = "Video quality"
                    stateDescription = if (session.version == VideoVersion.Original) "Original" else "Fast version"
                },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            if (session.switching) CircularProgressIndicator(color = Color.White, strokeWidth = 2.dp, modifier = Modifier.size(14.dp))
            Text(title, color = Color.White, style = MaterialTheme.typography.labelLarge)
            Icon(painterResource(R.drawable.ic_expand_more), null, tint = Color.White, modifier = Modifier.size(18.dp))
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            Text("Video quality", style = MaterialTheme.typography.labelMedium, modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp))
            for (v in listOf(VideoVersion.Original, VideoVersion.Fast)) {
                val name = if (v == VideoVersion.Original) "Original" else "Fast"
                // Offered only when this phone can play it; otherwise it would stutter or show broken colours.
                val usable = if (v == VideoVersion.Fast) !session.making && !session.fastBroken else session.originalPlayable
                DropdownMenuItem(
                    text = {
                        Column {
                            Text(name)
                            if (!usable && v == VideoVersion.Original) Text("This phone can't play it smoothly", style = MaterialTheme.typography.bodySmall)
                        }
                    },
                    enabled = usable,
                    // The check column is the same width on every row, so choosing a row never shifts the others.
                    leadingIcon = {
                        if (session.version == v) Icon(painterResource(R.drawable.ic_check), null, modifier = Modifier.size(24.dp))
                        else Spacer(Modifier.size(24.dp))
                    },
                    onClick = { menu = false; session.choose(v) },
                )
            }
            // Only when the fast version was found to play wrong: a rebuild is not a quality a viewer should pick.
            if (session.fastBroken) {
                HorizontalDivider()
                DropdownMenuItem(
                    text = {
                        Column {
                            Text(if (session.making) "Repairing…" else "Repair fast version")
                            Text("The fast version of this video doesn't play right", style = MaterialTheme.typography.bodySmall)
                        }
                    },
                    enabled = !session.making,
                    onClick = { menu = false; session.makeFastVersion(remake = true) },
                )
            }
        }
    }
}
