package app.lelvo.android.timeline

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.changedToUpIgnoreConsumed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import app.lelvo.android.R
import app.lelvo.core.index.ScrubberMark
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.math.abs

/** One section for the scrubber: its title and the grid index of its header. */
internal class ScrubSection(val title: String, val index: Int)

/**
 * The date scrubber (iOS `DateScrubber`): a slim pill tucked against the trailing edge while scrolling so stray
 * right-edge touches never hijack the grid. Hold the handle briefly to expand it and scrub smoothly through the
 * timeline.
 */
@Composable
internal fun DateScrubber(
    state: LazyGridState,
    sections: List<ScrubSection>,
    modifier: Modifier = Modifier,
    libraryStart: Int = 0,
    libraryCount: Int = 0,
    loadedCount: Int = 1,
    title: String = "",
    /** Where each year starts along the track, by index in the date list (newest first). Empty draws no marks. */
    yearMarks: List<ScrubberMark> = emptyList(),
    /** Fraction along the whole library. When set, the grid is not asked to scroll: that jump is what stuck the handle. */
    onFraction: ((fraction: Float, dragging: Boolean) -> Unit)? = null,
    /** Long-press the handle opens Jump to date (iOS scrubber long-press). */
    onJumpToDate: (() -> Unit)? = null,
) {
    if (onFraction == null && sections.size < 2) return
    val haptics = LocalHapticFeedback.current
    var visible by remember { mutableStateOf(false) }
    var dragging by remember { mutableStateOf(false) }
    var dragFraction by remember { mutableFloatStateOf(0f) }
    var current by remember { mutableIntStateOf(-1) }
    var thumbCoords by remember { mutableStateOf<LayoutCoordinates?>(null) }
    val latest by rememberUpdatedState(sections)
    val grid by rememberUpdatedState(state)
    val jump by rememberUpdatedState(onFraction)
    val libStart by rememberUpdatedState(libraryStart)
    val libCount by rememberUpdatedState(libraryCount)
    val loaded by rememberUpdatedState(loadedCount)

    fun liveFraction(): Float {
        val scrolled = scrollFraction(grid)
        return if (libCount <= 0) scrolled else ((libStart + scrolled * loaded) / libCount).coerceIn(0f, 1f)
    }

    LaunchedEffect(state.isScrollInProgress, dragging) {
        if (state.isScrollInProgress || dragging) visible = true else { delay(1_200); visible = false }
    }
    val alpha by animateFloatAsState(if (visible || dragging) 1f else 0f, tween(150), label = "scrubber")
    val thumbWidth by animateDpAsState(if (dragging) 28.dp else 8.dp, tween(160), label = "scrubberWidth")
    val thumbHeight by animateDpAsState(if (dragging) 48.dp else 34.dp, tween(160), label = "scrubberHeight")
    val open = visible || dragging

    BoxWithConstraints(
        modifier
            .width(44.dp)
            .fillMaxHeight()
            .semantics { contentDescription = "Date scrubber. Hold and drag to jump to a date" },
    ) {
        val density = LocalDensity.current
        val activeThumb = 48.dp
        val track = with(density) { (maxHeight - activeThumb).toPx().coerceAtLeast(1f) }
        val trackPx by rememberUpdatedState(track)
        // Read scrollFraction inside the layout-phase offset lambda so scrolling doesn't recompose DateScrubber every frame.
        fun currentFraction(): Float = if (dragging) dragFraction else liveFraction()

        fun applyFraction(fraction: Float, draggingNow: Boolean) {
            dragFraction = fraction.coerceIn(0f, 1f)
            val report = jump
            if (report != null) {
                report(dragFraction, draggingNow)
                return
            }
            val list = latest
            if (list.isEmpty()) return
            val i = (dragFraction * list.size).toInt().coerceIn(0, list.lastIndex)
            if (i == current) return
            current = i
            haptics.performHapticFeedback(HapticFeedbackType.SegmentTick)
            grid.requestScrollToItem(list[i].index)
        }

        Row(
            Modifier
                .align(Alignment.TopEnd)
                .wrapContentWidth(Alignment.End, unbounded = true)
                .offset { IntOffset(0, (currentFraction() * track).toInt()) }
                .alpha(alpha),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            AnimatedVisibility(dragging, enter = fadeIn(tween(150)), exit = fadeOut(tween(150))) {
                Surface(shape = CircleShape, tonalElevation = 6.dp, shadowElevation = 3.dp, modifier = Modifier.padding(end = 8.dp)) {
                    Text(
                        if (onFraction != null) title else latest.getOrNull(current.coerceAtLeast(0))?.title.orEmpty(),
                        style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.SemiBold),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                    )
                }
            }
            // Hit target lives only on the handle itself (never the full rail) so normal grid scrolling along the
            // right edge is never interrupted. Hold briefly (140 ms) to expand and scrub.
            Box(
                contentAlignment = Alignment.CenterEnd,
                modifier = Modifier
                    .padding(end = if (dragging) 6.dp else 3.dp)
                    .size(width = if (dragging) 36.dp else 26.dp, height = activeThumb)
                    .onGloballyPositioned { thumbCoords = it }
                    .then(
                        if (open) Modifier.pointerInput(Unit) {
                            awaitEachGesture {
                                val down = awaitFirstDown(requireUnconsumed = false)
                                val downRootY = thumbCoords?.localToRoot(down.position)?.y ?: down.position.y
                                var cancelled = false
                                withTimeoutOrNull(140L) {
                                    while (true) {
                                        val event = awaitPointerEvent()
                                        val change = event.changes.firstOrNull { it.id == down.id }
                                        if (change == null || change.changedToUpIgnoreConsumed()) {
                                            cancelled = true
                                            return@withTimeoutOrNull
                                        }
                                        val nowRootY = thumbCoords?.localToRoot(change.position)?.y ?: change.position.y
                                        if (abs(nowRootY - downRootY) > viewConfiguration.touchSlop) {
                                            cancelled = true
                                            return@withTimeoutOrNull
                                        }
                                    }
                                }
                                if (cancelled) return@awaitEachGesture
                                val startFraction = liveFraction()
                                val startRootY = downRootY
                                dragging = true
                                haptics.performHapticFeedback(HapticFeedbackType.SegmentTick)
                                applyFraction(startFraction, true)
                                try {
                                    while (true) {
                                        val event = awaitPointerEvent()
                                        val change = event.changes.firstOrNull { it.id == down.id }
                                        if (change == null || change.changedToUpIgnoreConsumed()) break
                                        change.consume()
                                        val nowRootY = thumbCoords?.localToRoot(change.position)?.y ?: change.position.y
                                        val delta = (nowRootY - startRootY) / trackPx
                                        applyFraction(startFraction + delta, true)
                                    }
                                } finally {
                                    jump?.invoke(dragFraction, false)
                                    dragging = false
                                    current = -1
                                }
                            }
                        } else Modifier,
                    ),
            ) {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    tonalElevation = 6.dp,
                    shadowElevation = if (dragging) 4.dp else 2.dp,
                    modifier = Modifier.size(width = thumbWidth, height = thumbHeight),
                ) {
                    if (dragging) {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            Icon(painterResource(R.drawable.ic_unfold), contentDescription = null, modifier = Modifier.size(16.dp))
                        }
                    }
                }
            }
        }
    }
}

/** How far down the loaded grid the viewport is, from item sizes rather than item counts. */
internal fun scrollFraction(state: LazyGridState): Float {
    val info = state.layoutInfo
    val visible = info.visibleItemsInfo
    if (info.totalItemsCount <= visible.size || visible.isEmpty()) return 0f
    val average = visible.sumOf { it.size.height }.toFloat() / visible.size
    if (average <= 0f) return 0f
    val scrolled = state.firstVisibleItemIndex * average + state.firstVisibleItemScrollOffset
    val total = info.totalItemsCount * average - info.viewportSize.height
    if (total <= 0f) return 0f
    return (scrolled / total).coerceIn(0f, 1f)
}
