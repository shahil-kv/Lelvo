package app.lelvo.android.onboarding

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.Settings
import android.view.HapticFeedbackConstants
import androidx.activity.compose.PredictiveBackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withLink
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.lelvo.android.R
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.android.ui.theme.MotionTier
import app.lelvo.android.ui.theme.rememberMotionTier
import app.lelvo.core.onboarding.FeatureTileCopy
import app.lelvo.core.onboarding.IntroStep
import app.lelvo.core.onboarding.OnboardingCopy
import app.lelvo.data.media.PhotoAccess
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.math.roundToInt

private sealed interface IntroSheet {
    data object Independence : IntroSheet
    data object FullComparison : IntroSheet
    data class FeatureDetail(val index: Int) : IntroSheet
    data object Everything : IntroSheet
    data object Questions : IntroSheet
}

/**
 * Five-page Material 3 welcome flow (docs/phase2/phase-1-onboarding.md).
 * Ends on the local phone timeline with no sign-in required.
 */
@Composable
fun IntroScreen(
    photos: PhotoAccess,
    start: Int,
    copy: OnboardingCopy = OnboardingCopy.release,
    onPage: (Int) -> Unit,
    onFinish: () -> Unit,
) {
    val motion = rememberMotionTier()
    var status by remember { mutableStateOf(photos.status()) }
    val view = LocalView.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    // Re-check permission status when returning from Android Settings (e.g. after tapping "Open Settings" on page 5).
    DisposableEffect(lifecycle, photos) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                val updated = photos.status()
                if (updated != status) {
                    status = updated
                    if (updated == PhotoAccess.Status.Full || updated == PhotoAccess.Status.Partial) {
                        view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                    }
                }
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        status = photos.markAsked()
        if (status == PhotoAccess.Status.Full || status == PhotoAccess.Status.Partial) {
            view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
        }
    }
    IntroScreenContent(
        copy = copy,
        start = start,
        status = status,
        motion = motion,
        loadStats = { photos.stats() },
        loadRecent = { photos.recent(3, 300) },
        onAskPermission = { ask.launch(photos.permissions) },
        onPage = onPage,
        onFinish = onFinish,
    )
}

@Composable
internal fun IntroScreenContent(
    copy: OnboardingCopy,
    start: Int,
    status: PhotoAccess.Status,
    motion: MotionTier,
    loadStats: suspend () -> PhotoAccess.Stats,
    loadRecent: suspend () -> List<Bitmap>,
    onAskPermission: () -> Unit,
    onPage: (Int) -> Unit,
    onFinish: () -> Unit,
) {
    val steps = copy.steps
    val clampedStart = start.coerceIn(0, steps.lastIndex)
    val pager = rememberPagerState(initialPage = clampedStart) { steps.size }
    val scope = rememberCoroutineScope()
    val view = LocalView.current
    val context = LocalContext.current

    // Decode small demo thumbnails once off the main thread for Page 1 wall, Page 4 seal, and Page 5 cover fallback.
    val demoThumbs by produceState(emptyList<ImageBitmap>()) {
        value = withContext(Dispatchers.IO) {
            (1..18).mapNotNull { n ->
                runCatching { decodeAssetThumbnail(context, "photo%02d.jpg".format(n), targetPx = 280) }.getOrNull()
            }
        }
    }

    var sheetKey by rememberSaveable { mutableStateOf<String?>(null) }
    val activeSheet = remember(sheetKey) { parseSheetKey(sheetKey) }
    var backProgress by remember { mutableFloatStateOf(0f) }

    LaunchedEffect(pager.currentPage) { onPage(pager.currentPage) }

    val go: (Int) -> Unit = { target ->
        scope.launch {
            val safe = target.coerceIn(0, steps.lastIndex)
            if (motion == MotionTier.Off) pager.scrollToPage(safe) else pager.animateScrollToPage(safe)
        }
    }

    // System back and Android 14+ predictive back gesture on pages 2-5.
    PredictiveBackHandler(enabled = pager.currentPage > 0) { progressFlow ->
        try {
            progressFlow.collect { event ->
                backProgress = event.progress
            }
            backProgress = 0f
            go(pager.currentPage - 1)
        } catch (_: CancellationException) {
            backProgress = 0f
        }
    }

    val page = pager.currentPage
    val currentStep = steps[page]
    val buttonTitle = when (currentStep) {
        IntroStep.Hook -> copy.hookButton
        IntroStep.Compare, IntroStep.Features, IntroStep.Privacy -> "Continue"
        IntroStep.Memories -> if (status == PhotoAccess.Status.NotAsked) copy.numbersAskButton else copy.numbersFinishButton
    }

    Surface(
        modifier = Modifier
            .fillMaxSize()
            .testTag("intro_root"),
        color = MaterialTheme.colorScheme.surface,
    ) {
        Column(
            Modifier
                .fillMaxSize()
                .navigationBarsPadding(),
        ) {
            HorizontalPager(
                state = pager,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .graphicsLayer {
                        if (backProgress > 0f) {
                            val scale = 1f - 0.04f * backProgress
                            scaleX = scale
                            scaleY = scale
                            translationX = 24.dp.toPx() * backProgress
                        }
                    },
                beyondViewportPageCount = 1,
            ) { p ->
                Box(
                    Modifier
                        .fillMaxSize()
                        .widthIn(max = 560.dp),
                    contentAlignment = Alignment.TopCenter,
                ) {
                    when (steps[p]) {
                        IntroStep.Hook -> HookPage(
                            copy = copy,
                            thumbs = demoThumbs,
                            active = page == p,
                            motion = motion,
                        )
                        IntroStep.Compare -> ComparePage(
                            copy = copy,
                            active = page == p,
                            motion = motion,
                            onFullComparison = { sheetKey = "cmp" },
                        )
                        IntroStep.Features -> FeaturesPage(
                            copy = copy,
                            active = page == p,
                            motion = motion,
                            onTile = { index -> sheetKey = "f$index" },
                            onSeeAll = { sheetKey = "all" },
                        )
                        IntroStep.Privacy -> PrivacyPage(
                            copy = copy,
                            samplePhoto = demoThumbs.firstOrNull(),
                            active = page == p,
                            motion = motion,
                            onQuestions = { sheetKey = "faq" },
                        )
                        IntroStep.Memories -> MemoriesPage(
                            copy = copy,
                            status = status,
                            fallbackThumbs = demoThumbs,
                            active = page == p,
                            motion = motion,
                            loadStats = loadStats,
                            loadRecent = loadRecent,
                        )
                    }
                }
            }

            // Centred bottom controls: page dots -> 16 dp -> 56 dp filled accent button -> 12 dp -> fine print (page 1).
            Column(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 24.dp)
                    .padding(top = 12.dp, bottom = 16.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                PageDots(current = page, total = steps.size)
                Spacer(Modifier.height(16.dp))
                Button(
                    onClick = {
                        when {
                            currentStep == IntroStep.Hook -> {
                                view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                                go(page + 1)
                            }
                            page < steps.lastIndex -> go(page + 1)
                            status == PhotoAccess.Status.NotAsked -> onAskPermission()
                            else -> onFinish()
                        }
                    },
                    shape = CircleShape,
                    colors = ButtonDefaults.buttonColors(
                        // Deepen the dark-mode fill (#7B5CFF, 4.9:1 with white text) to meet WCAG AA while keeping light #4E01F1.
                        containerColor = if (isSystemInDarkTheme()) Color(0xFF7B5CFF) else Lelvo.colors.accent,
                        contentColor = Color.White,
                    ),
                    contentPadding = PaddingValues(horizontal = 24.dp, vertical = 14.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .widthIn(max = 520.dp)
                        .heightIn(min = 56.dp)
                        .testTag("intro_primary_button"),
                ) {
                    Text(
                        buttonTitle,
                        style = MaterialTheme.typography.titleMedium.copy(
                            fontSize = 17.sp,
                            fontWeight = FontWeight.SemiBold,
                        ),
                    )
                }
                if (currentStep == IntroStep.Hook) {
                    Spacer(Modifier.height(12.dp))
                    HookFinePrint(
                        lead = copy.hookFootnoteLead,
                        learnMore = copy.hookLearnMoreLabel,
                        onLearnMore = { sheetKey = "ind" },
                    )
                }
            }
        }
    }

    when (activeSheet) {
        IntroSheet.Independence -> IndependenceSheet(copy = copy, onDismiss = { sheetKey = null })
        IntroSheet.FullComparison -> FullComparisonSheet(copy = copy, onDismiss = { sheetKey = null })
        is IntroSheet.FeatureDetail -> {
            val tile = copy.featureTiles.getOrNull(activeSheet.index)
            if (tile != null) {
                FeatureDetailSheet(
                    tile = tile,
                    copy = copy,
                    onSeeAll = { sheetKey = "all" },
                    onDismiss = { sheetKey = null },
                )
            }
        }
        IntroSheet.Everything -> EverythingSheet(copy = copy, onDismiss = { sheetKey = null })
        IntroSheet.Questions -> QuestionsSheet(copy = copy, onDismiss = { sheetKey = null })
        null -> Unit
    }
}

private fun parseSheetKey(key: String?): IntroSheet? = when {
    key == null -> null
    key == "ind" -> IntroSheet.Independence
    key == "cmp" -> IntroSheet.FullComparison
    key == "all" -> IntroSheet.Everything
    key == "faq" -> IntroSheet.Questions
    key.startsWith("f") -> key.drop(1).toIntOrNull()?.let { IntroSheet.FeatureDetail(it) }
    else -> null
}

@Composable
private fun PageDots(current: Int, total: Int) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .clearAndSetSemantics { contentDescription = "Page ${current + 1} of $total" }
            .testTag("intro_dots"),
    ) {
        val activeColor = Lelvo.colors.accent
        val inactiveColor = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.28f)
        repeat(total) { i ->
            val selected = i == current
            val color by animateColorAsState(
                targetValue = if (selected) activeColor else inactiveColor,
                label = "dotColor",
            )
            val width by androidx.compose.animation.core.animateDpAsState(
                targetValue = if (selected) 20.dp else 6.dp,
                label = "dotWidth",
            )
            Box(
                Modifier
                    .width(width)
                    .height(6.dp)
                    .clip(CircleShape)
                    .background(color),
            )
        }
    }
}

@Composable
private fun HookFinePrint(
    lead: String,
    learnMore: String,
    onLearnMore: () -> Unit,
) {
    val accent = Lelvo.colors.accent
    val nonBreakingLearnMore = remember(learnMore) { learnMore.replace(' ', '\u00A0') }
    val annotated = remember(lead, nonBreakingLearnMore, accent) {
        buildAnnotatedString {
            append(lead)
            append(' ')
            withLink(
                LinkAnnotation.Clickable(
                    tag = "learn_more",
                    styles = TextLinkStyles(
                        style = SpanStyle(color = accent, fontWeight = FontWeight.SemiBold),
                    ),
                    linkInteractionListener = { onLearnMore() },
                ),
            ) {
                append(nonBreakingLearnMore)
            }
        }
    }
    Text(
        text = annotated,
        style = MaterialTheme.typography.bodySmall.copy(
            fontSize = 11.5.sp,
            lineHeight = 15.5.sp,
        ),
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        textAlign = TextAlign.Center,
        modifier = Modifier
            .fillMaxWidth()
            .testTag("intro_hook_fineprint"),
    )
}

@Composable
private fun PageTitle(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.headlineLarge.copy(
            fontSize = 34.sp,
            lineHeight = 38.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = (-0.4).sp,
        ),
        color = MaterialTheme.colorScheme.onSurface,
        modifier = Modifier.semantics { heading() },
    )
}

@Composable
private fun PageBody(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.bodyLarge.copy(
            fontSize = 17.sp,
            lineHeight = 22.sp,
        ),
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

// =================================================================================================
// Page 1 — One app for every photo (60% photo wall, 40% left-aligned text)
// =================================================================================================

@Composable
private fun HookPage(
    copy: OnboardingCopy,
    thumbs: List<ImageBitmap>,
    active: Boolean,
    motion: MotionTier,
) {
    val drift = remember { Animatable(if (motion == MotionTier.Off) 1f else 0f) }
    val fade = remember { Animatable(if (motion == MotionTier.Off) 1f else 0f) }

    LaunchedEffect(active, motion) {
        if (!active) return@LaunchedEffect
        when (motion) {
            MotionTier.Off -> {
                drift.snapTo(1f)
                fade.snapTo(1f)
            }
            MotionTier.Reduced -> {
                drift.snapTo(0.5f)
                if (fade.value < 1f) fade.animateTo(1f, tween(300))
            }
            MotionTier.Full -> {
                fade.snapTo(1f)
                if (drift.value < 1f) {
                    drift.animateTo(1f, tween(durationMillis = 9_000, easing = FastOutSlowInEasing))
                }
            }
        }
    }

    val surfaceColor = MaterialTheme.colorScheme.surface
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wallHeight = maxHeight * 0.60f

        // Top 60%: tilted 3-column photo wall fading seamlessly into surface.
        Box(
            Modifier
                .fillMaxWidth()
                .height(wallHeight)
                .clipToBounds()
                .graphicsLayer { alpha = fade.value },
        ) {
            PhotoWallColumns(thumbs = thumbs, drift = { drift.value })
            Box(
                Modifier
                    .fillMaxSize()
                    .background(
                        Brush.verticalGradient(
                            0.0f to Color.Transparent,
                            0.62f to Color.Transparent,
                            0.94f to surfaceColor,
                            1.0f to surfaceColor,
                        ),
                    ),
            )
        }

        // Bottom 40%: left-aligned title, body, trust line; scrolls if font scale is very large.
        Column(
            Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 24.dp),
            verticalArrangement = Arrangement.Bottom,
        ) {
            Spacer(Modifier.height((wallHeight - 36.dp).coerceAtLeast(180.dp)))
            Text(
                text = copy.hookTitle,
                style = MaterialTheme.typography.displaySmall.copy(
                    fontSize = 40.sp,
                    lineHeight = 43.sp,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = (-0.6).sp,
                ),
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.semantics { heading() },
            )
            Spacer(Modifier.height(8.dp))
            PageBody(copy.hookBody)
            Spacer(Modifier.height(14.dp))
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Icon(
                    painterResource(R.drawable.ic_lock),
                    contentDescription = null,
                    modifier = Modifier.size(13.dp),
                    tint = Lelvo.colors.accent,
                )
                Text(
                    copy.hookTrustLine,
                    style = MaterialTheme.typography.bodySmall.copy(
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Medium,
                    ),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Spacer(Modifier.height(8.dp))
        }
    }
}

@Composable
private fun PhotoWallColumns(thumbs: List<ImageBitmap>, drift: () -> Float) {
    val palettes = remember {
        listOf(
            Color(0xFFF37D6B) to Color(0xFF3B2A4D),
            Color(0xFF4A90C8) to Color(0xFF1F4A3E),
            Color(0xFFF7A072) to Color(0xFF34465F),
            Color(0xFF7D6BD1) to Color(0xFF2A2350),
            Color(0xFFA9C6D6) to Color(0xFF3E5868),
            Color(0xFFF6B04E) to Color(0xFF4A3826),
        )
    }
    val ratios = remember { floatArrayOf(0.95f, 0.78f, 1.15f, 0.85f, 1.05f, 0.82f) }

    // One rotated container; each of the 3 columns translates once via graphicsLayer (no recomposition/relayout per frame).
    Row(
        Modifier
            .fillMaxSize()
            .graphicsLayer {
                rotationZ = -8f
                scaleX = 1.18f
                scaleY = 1.18f
            },
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        for (col in 0 until 3) {
            Column(
                Modifier
                    .weight(1f)
                    .graphicsLayer {
                        val d = drift()
                        val travelPx = 56.dp.toPx()
                        translationY = if (col == 1) {
                            -travelPx * (1f - d)
                        } else {
                            -travelPx * d
                        }
                    },
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                for (row in 0 until 6) {
                    val idx = col * 6 + row
                    val bmp = thumbs.getOrNull(idx)
                    val pal = palettes[idx % palettes.size]
                    Box(
                        Modifier
                            .fillMaxWidth()
                            .aspectRatio(ratios[(idx + col) % ratios.size])
                            .clip(RoundedCornerShape(14.dp))
                            .background(Brush.verticalGradient(listOf(pal.first, pal.second))),
                    ) {
                        if (bmp != null) {
                            Image(
                                bitmap = bmp,
                                contentDescription = null,
                                contentScale = ContentScale.Crop,
                                modifier = Modifier.fillMaxSize(),
                            )
                        }
                    }
                }
            }
        }
    }
}

// =================================================================================================
// Page 2 — How Lelvo compares (8 rows + "See the full comparison")
// =================================================================================================

@Composable
private fun ComparePage(
    copy: OnboardingCopy,
    active: Boolean,
    motion: MotionTier,
    onFullComparison: () -> Unit,
) {
    val rows = copy.compareSummaryRows
    val popProgress = remember(rows.size) {
        List(rows.size) { Animatable(if (motion == MotionTier.Off) 1f else 0f) }
    }
    var played by remember { mutableStateOf(motion == MotionTier.Off) }

    LaunchedEffect(active, motion) {
        if (!active || played) return@LaunchedEffect
        played = true
        when (motion) {
            MotionTier.Off -> popProgress.forEach { it.snapTo(1f) }
            MotionTier.Reduced -> popProgress.forEachIndexed { index, anim ->
                launch {
                    delay(40L * index)
                    anim.animateTo(1f, tween(200))
                }
            }
            MotionTier.Full -> popProgress.forEachIndexed { index, anim ->
                launch {
                    delay(180L + 90L * index)
                    anim.animateTo(1f, spring(dampingRatio = 0.62f, stiffness = 420f))
                }
            }
        }
    }

    Column(
        Modifier
            .fillMaxSize()
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 24.dp)
            .padding(top = 24.dp, bottom = 8.dp),
    ) {
        PageTitle(copy.compareTitle)
        Spacer(Modifier.height(8.dp))
        PageBody(copy.compareBody)
        Spacer(Modifier.height(16.dp))

        Surface(
            shape = RoundedCornerShape(16.dp),
            color = MaterialTheme.colorScheme.surfaceContainer,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Spacer(Modifier.weight(1f))
                    Text(
                        copy.compareLelvoColumn,
                        style = MaterialTheme.typography.labelSmall.copy(
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold,
                        ),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.width(56.dp),
                    )
                    Text(
                        copy.compareOthersColumn,
                        style = MaterialTheme.typography.labelSmall.copy(
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold,
                        ),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.width(80.dp),
                    )
                }
                rows.forEachIndexed { index, row ->
                    HorizontalDivider(
                        color = MaterialTheme.colorScheme.outlineVariant,
                        thickness = 0.5.dp,
                    )
                    val anim = popProgress[index]
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 14.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            row.label,
                            style = MaterialTheme.typography.bodyMedium.copy(fontSize = 15.sp, lineHeight = 19.sp),
                            color = MaterialTheme.colorScheme.onSurface,
                            modifier = Modifier.weight(1f),
                        )
                        Box(Modifier.width(56.dp), contentAlignment = Alignment.Center) {
                            Box(
                                Modifier
                                    .size(22.dp)
                                    .graphicsLayer {
                                        val p = anim.value
                                        val s = 0.5f + 0.5f * p
                                        scaleX = s
                                        scaleY = s
                                        alpha = p.coerceIn(0f, 1f)
                                    }
                                    .clip(CircleShape)
                                    .background(Lelvo.colors.accent),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    painterResource(R.drawable.ic_check),
                                    contentDescription = "Included in Lelvo",
                                    modifier = Modifier.size(13.dp),
                                    tint = Color.White,
                                )
                            }
                        }
                        Text(
                            row.others,
                            style = MaterialTheme.typography.bodySmall.copy(fontSize = 13.sp),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = TextAlign.Center,
                            modifier = Modifier.width(80.dp),
                        )
                    }
                }
            }
        }

        Spacer(Modifier.height(12.dp))
        AccentChevronLink(
            label = copy.compareLinkLabel,
            onClick = onFullComparison,
            modifier = Modifier.testTag("intro_compare_full_link"),
        )
    }
}

// =================================================================================================
// Page 3 — Everything in one app (8 tappable tiles + "See everything Lelvo does")
// =================================================================================================

@Composable
private fun FeaturesPage(
    copy: OnboardingCopy,
    active: Boolean,
    motion: MotionTier,
    onTile: (Int) -> Unit,
    onSeeAll: () -> Unit,
) {
    val tiles = copy.featureTiles
    val riseProgress = remember(tiles.size) {
        List(tiles.size) { Animatable(if (motion == MotionTier.Off) 1f else 0f) }
    }
    var played by remember { mutableStateOf(motion == MotionTier.Off) }

    LaunchedEffect(active, motion) {
        if (!active || played) return@LaunchedEffect
        played = true
        when (motion) {
            MotionTier.Off -> riseProgress.forEach { it.snapTo(1f) }
            MotionTier.Reduced -> riseProgress.forEachIndexed { index, anim ->
                launch {
                    delay(35L * index)
                    anim.animateTo(1f, tween(200))
                }
            }
            MotionTier.Full -> riseProgress.forEachIndexed { index, anim ->
                launch {
                    delay(120L + 60L * index)
                    anim.animateTo(1f, tween(420, easing = LinearOutSlowInEasing))
                }
            }
        }
    }

    Column(
        Modifier
            .fillMaxSize()
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 24.dp)
            .padding(top = 24.dp, bottom = 8.dp),
    ) {
        PageTitle(copy.featuresTitle)
        Spacer(Modifier.height(8.dp))
        PageBody(copy.featuresBody)
        Spacer(Modifier.height(16.dp))

        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            for (rowIndex in 0 until tiles.size step 2) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .height(androidx.compose.foundation.layout.IntrinsicSize.Max),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    for (col in 0..1) {
                        val idx = rowIndex + col
                        val tile = tiles.getOrNull(idx)
                        if (tile != null) {
                            FeatureTileCard(
                                tile = tile,
                                progress = { riseProgress[idx].value },
                                onClick = { onTile(idx) },
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxHeight()
                                    .testTag("intro_feature_tile_$idx"),
                            )
                        } else {
                            Spacer(Modifier.weight(1f))
                        }
                    }
                }
            }
        }

        Spacer(Modifier.height(12.dp))
        AccentChevronLink(
            label = copy.featuresLinkLabel,
            onClick = onSeeAll,
            modifier = Modifier.testTag("intro_features_all_link"),
        )
    }
}

@Composable
private fun FeatureTileCard(
    tile: FeatureTileCopy,
    progress: () -> Float,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        modifier = modifier
            .graphicsLayer {
                val p = progress()
                alpha = p
                translationY = (1f - p) * 12.dp.toPx()
            }
            .clip(RoundedCornerShape(16.dp))
            .clickable(onClick = onClick)
            .semantics(mergeDescendants = true) { role = Role.Button },
    ) {
        Box(
            Modifier
                .fillMaxWidth()
                .padding(12.dp),
        ) {
            Icon(
                painterResource(R.drawable.ic_chevron_right),
                contentDescription = null,
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .size(16.dp),
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Column(
                Modifier
                    .fillMaxWidth()
                    .padding(end = 14.dp),
            ) {
                Box(
                    Modifier
                        .size(30.dp)
                        .clip(RoundedCornerShape(8.dp))
                        .background(featureIconColor(tile.icon)),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        painterResource(featureIconDrawable(tile.icon)),
                        contentDescription = null,
                        modifier = Modifier.size(17.dp),
                        tint = Color.White,
                    )
                }
                Spacer(Modifier.height(8.dp))
                Text(
                    tile.title,
                    style = MaterialTheme.typography.titleSmall.copy(
                        fontSize = 15.sp,
                        lineHeight = 19.sp,
                        fontWeight = FontWeight.SemiBold,
                    ),
                    color = MaterialTheme.colorScheme.onSurface,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                Spacer(Modifier.height(3.dp))
                Text(
                    tile.subtitle,
                    style = MaterialTheme.typography.bodySmall.copy(
                        fontSize = 13.sp,
                        lineHeight = 16.sp,
                    ),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

// =================================================================================================
// Page 4 — End-to-end encrypted. Always. (Lock & seal, storage choices, Questions?)
// =================================================================================================

@Composable
private fun PrivacyPage(
    copy: OnboardingCopy,
    samplePhoto: ImageBitmap?,
    active: Boolean,
    motion: MotionTier,
    onQuestions: () -> Unit,
) {
    val view = LocalView.current
    val lockScale = remember { Animatable(if (motion == MotionTier.Off) 1f else 0f) }
    val sealProgress = remember { Animatable(if (motion == MotionTier.Off) 1f else 0f) }
    var played by remember { mutableStateOf(motion == MotionTier.Off) }

    LaunchedEffect(active, motion) {
        if (!active || played) return@LaunchedEffect
        played = true
        when (motion) {
            MotionTier.Off -> {
                lockScale.snapTo(1f)
                sealProgress.snapTo(1f)
            }
            MotionTier.Reduced -> {
                delay(120)
                view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                launch { lockScale.animateTo(1f, tween(200)) }
                delay(140)
                sealProgress.animateTo(1f, tween(200))
            }
            MotionTier.Full -> {
                delay(240)
                view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                launch { lockScale.animateTo(1f, spring(dampingRatio = 0.58f, stiffness = 360f)) }
                delay(260)
                sealProgress.animateTo(1f, tween(420, easing = FastOutSlowInEasing))
            }
        }
    }

    Column(
        Modifier
            .fillMaxSize()
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 24.dp)
            .padding(top = 24.dp, bottom = 8.dp),
    ) {
        LockAndSealPicture(
            samplePhoto = samplePhoto,
            lockScale = { lockScale.value },
            sealProgress = { sealProgress.value },
        )
        Spacer(Modifier.height(16.dp))
        PageTitle(copy.privacyTitle)
        Spacer(Modifier.height(8.dp))
        PageBody(copy.privacyBody)
        Spacer(Modifier.height(20.dp))

        // Storage choices: only shipped kinds from OnboardingCopy.
        Surface(
            shape = RoundedCornerShape(16.dp),
            color = MaterialTheme.colorScheme.surfaceContainer,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column {
                copy.storageCards.forEachIndexed { index, card ->
                    if (index > 0) {
                        HorizontalDivider(
                            color = MaterialTheme.colorScheme.outlineVariant,
                            thickness = 0.5.dp,
                        )
                    }
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 14.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Icon(
                            painterResource(R.drawable.ic_lock),
                            contentDescription = null,
                            modifier = Modifier.size(16.dp),
                            tint = Lelvo.colors.accent,
                        )
                        Text(
                            card.title,
                            style = MaterialTheme.typography.bodyMedium.copy(fontSize = 15.sp),
                            color = MaterialTheme.colorScheme.onSurface,
                            modifier = Modifier.weight(1f),
                        )
                        Text(
                            card.badge,
                            style = MaterialTheme.typography.labelSmall.copy(
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                            ),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }

        Spacer(Modifier.height(12.dp))
        AccentChevronLink(
            label = copy.privacyQuestionsLabel,
            onClick = onQuestions,
            modifier = Modifier.testTag("intro_privacy_questions_link"),
        )
    }
}

@Composable
private fun LockAndSealPicture(
    samplePhoto: ImageBitmap?,
    lockScale: () -> Float,
    sealProgress: () -> Float,
) {
    Box(
        Modifier
            .fillMaxWidth()
            .height(164.dp)
            .clearAndSetSemantics {
                contentDescription = "A photo locks and becomes an encrypted file that only you can open."
            },
        contentAlignment = Alignment.Center,
    ) {
        // Original photo card fading out as it seals.
        Box(
            Modifier
                .size(128.dp, 158.dp)
                .graphicsLayer {
                    val p = sealProgress()
                    alpha = (1f - p).coerceIn(0f, 1f)
                    val s = 1f - 0.08f * p
                    scaleX = s
                    scaleY = s
                }
                .clip(RoundedCornerShape(18.dp))
                .background(Brush.verticalGradient(listOf(Color(0xFF4A90C8), Color(0xFF1F4A3E)))),
        ) {
            if (samplePhoto != null) {
                Image(
                    bitmap = samplePhoto,
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize(),
                )
            }
        }

        // Sealed .cge file card fading in.
        Surface(
            shape = RoundedCornerShape(18.dp),
            color = MaterialTheme.colorScheme.surfaceContainer,
            modifier = Modifier
                .size(128.dp, 158.dp)
                .graphicsLayer { alpha = sealProgress().coerceIn(0f, 1f) }
                .border(1.dp, MaterialTheme.colorScheme.outlineVariant, RoundedCornerShape(18.dp)),
        ) {
            Column(
                Modifier
                    .fillMaxSize()
                    .padding(horizontal = 10.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.SpaceBetween,
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(
                    "094f94fb.cge",
                    style = MaterialTheme.typography.labelSmall.copy(fontSize = 11.sp),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                )
                Text(
                    "CG1E:mvOrfa5vpbolKpiUJQy4f5UvnWUk7KLmQnt2Fdpe",
                    fontFamily = FontFamily.Monospace,
                    fontSize = 9.sp,
                    lineHeight = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center,
                    maxLines = 3,
                )
                Text(
                    "Only you can open it",
                    style = MaterialTheme.typography.labelSmall.copy(fontSize = 11.sp),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center,
                    maxLines = 1,
                )
            }
        }

        // Round accent lock badge snapping on.
        Box(
            Modifier
                .size(54.dp)
                .graphicsLayer {
                    val s = lockScale()
                    scaleX = s
                    scaleY = s
                    alpha = s.coerceIn(0f, 1f)
                }
                .clip(CircleShape)
                .background(Lelvo.colors.accent)
                .border(4.dp, MaterialTheme.colorScheme.surface, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                painterResource(R.drawable.ic_lock),
                contentDescription = null,
                modifier = Modifier.size(24.dp),
                tint = Color.White,
            )
        }
    }
}

// =================================================================================================
// Page 5 — Memories & Numbers (Permission first, then Memories cover, counts, and space bar)
// =================================================================================================

@Composable
private fun MemoriesPage(
    copy: OnboardingCopy,
    status: PhotoAccess.Status,
    fallbackThumbs: List<ImageBitmap>,
    active: Boolean,
    motion: MotionTier,
    loadStats: suspend () -> PhotoAccess.Stats,
    loadRecent: suspend () -> List<Bitmap>,
) {
    val context = LocalContext.current
    Column(
        Modifier
            .fillMaxSize()
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 24.dp)
            .padding(top = 24.dp, bottom = 8.dp),
    ) {
        when (status) {
            PhotoAccess.Status.NotAsked -> {
                Box(
                    Modifier
                        .size(56.dp)
                        .clip(RoundedCornerShape(16.dp))
                        .background(Lelvo.colors.accentSoft),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        painterResource(R.drawable.ic_photo_library),
                        contentDescription = null,
                        modifier = Modifier.size(30.dp),
                        tint = Lelvo.colors.accent,
                    )
                }
                Spacer(Modifier.height(16.dp))
                PageTitle(copy.numbersTitle)
                Spacer(Modifier.height(8.dp))
                PageBody(copy.numbersSubtitle)
                Spacer(Modifier.height(20.dp))
                Surface(
                    shape = RoundedCornerShape(16.dp),
                    color = MaterialTheme.colorScheme.surfaceContainer,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        Modifier.padding(14.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.Top,
                    ) {
                        Icon(
                            painterResource(R.drawable.ic_info),
                            contentDescription = null,
                            modifier = Modifier.size(20.dp),
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Text(
                            copy.numbersPermissionNote,
                            style = MaterialTheme.typography.bodyMedium.copy(fontSize = 15.sp, lineHeight = 20.sp),
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                    }
                }
            }
            PhotoAccess.Status.Denied -> {
                Box(
                    Modifier
                        .size(56.dp)
                        .clip(RoundedCornerShape(16.dp))
                        .background(Lelvo.colors.orange.copy(alpha = 0.14f)),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        painterResource(R.drawable.ic_photo_library),
                        contentDescription = null,
                        modifier = Modifier.size(30.dp),
                        tint = Lelvo.colors.orange,
                    )
                }
                Spacer(Modifier.height(16.dp))
                PageTitle(copy.numbersDeniedTitle)
                Spacer(Modifier.height(8.dp))
                PageBody(copy.numbersDeniedBody)
                Spacer(Modifier.height(12.dp))
                AccentChevronLink(
                    label = "Open Settings",
                    onClick = { context.startActivity(appSettings(context.packageName)) },
                )
            }
            PhotoAccess.Status.Full, PhotoAccess.Status.Partial -> {
                MemoriesGrantedContent(
                    copy = copy,
                    partial = status == PhotoAccess.Status.Partial,
                    fallbackThumbs = fallbackThumbs,
                    active = active,
                    motion = motion,
                    loadStats = loadStats,
                    loadRecent = loadRecent,
                )
            }
        }
    }
}

@Composable
private fun MemoriesGrantedContent(
    copy: OnboardingCopy,
    partial: Boolean,
    fallbackThumbs: List<ImageBitmap>,
    active: Boolean,
    motion: MotionTier,
    loadStats: suspend () -> PhotoAccess.Stats,
    loadRecent: suspend () -> List<Bitmap>,
) {
    val context = LocalContext.current
    val stats by produceState<PhotoAccess.Stats?>(null) {
        value = loadStats()
    }
    val userThumbs by produceState(emptyList<ImageBitmap>()) {
        value = loadRecent().map { it.asImageBitmap() }
    }

    // Use user's real thumbnails once loaded, falling back to pre-decoded demo images so we never show a spinner.
    val coverImages = remember(userThumbs, fallbackThumbs) {
        List(3) { i -> userThumbs.getOrNull(i) ?: fallbackThumbs.getOrNull(i) }
    }

    // ~10-step count-up animation, played once when stats arrive.
    var shownItems by remember { mutableIntStateOf(0) }
    var shownPhotos by remember { mutableIntStateOf(0) }
    var shownVideos by remember { mutableIntStateOf(0) }
    var shownYears by remember { mutableIntStateOf(0) }
    val barFill = remember { Animatable(if (motion == MotionTier.Off) 1f else 0f) }
    var counted by remember { mutableStateOf(false) }

    LaunchedEffect(stats, active, motion) {
        val s = stats ?: return@LaunchedEffect
        if (!active || counted) return@LaunchedEffect
        counted = true
        if (motion == MotionTier.Off) {
            shownItems = s.items
            shownPhotos = s.photos
            shownVideos = s.videos
            shownYears = s.years
            barFill.snapTo(1f)
        } else {
            launch {
                delay(350)
                barFill.animateTo(1f, tween(900, easing = LinearOutSlowInEasing))
            }
            val steps = 10
            for (step in 1..steps) {
                val p = step.toFloat() / steps
                val eased = 1f - (1f - p) * (1f - p) * (1f - p)
                shownItems = (s.items * eased).roundToInt()
                shownPhotos = (s.photos * eased).roundToInt()
                shownVideos = (s.videos * eased).roundToInt()
                shownYears = (s.years * eased).roundToInt()
                if (step < steps) delay(75)
            }
            shownItems = s.items
            shownPhotos = s.photos
            shownVideos = s.videos
            shownYears = s.years
        }
    }

    val yearRangeTitle = remember(stats) {
        val oldest = stats?.oldestYear
        val newest = stats?.newestYear
        when {
            stats == null -> ""
            oldest != null && newest != null && oldest < newest -> "$oldest – $newest"
            newest != null -> "$newest"
            else -> "Your library"
        }
    }
    val yearRangeSubtitle = remember(stats) {
        val years = stats?.years ?: 0
        when {
            years > 1 -> "$years years of memories"
            years == 1 -> "1 year of memories"
            else -> "Ready to keep safe"
        }
    }

    MemoriesCoverStack(
        images = coverImages,
        yearRangeTitle = yearRangeTitle,
        yearRangeSubtitle = yearRangeSubtitle,
        active = active,
        motion = motion,
    )

    Spacer(Modifier.height(8.dp))

    Text(
        text = if (stats != null) "%,d".format(shownItems) else "—",
        style = MaterialTheme.typography.displayLarge.copy(
            fontSize = 62.sp,
            lineHeight = 64.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = (-1.2).sp,
            fontFeatureSettings = "tnum",
        ),
        color = MaterialTheme.colorScheme.onSurface,
        modifier = Modifier.semantics { heading() },
    )
    Spacer(Modifier.height(4.dp))
    Text(
        text = copy.memoriesHeadline,
        style = MaterialTheme.typography.titleLarge.copy(
            fontSize = 20.sp,
            lineHeight = 25.sp,
            fontWeight = FontWeight.SemiBold,
        ),
        color = MaterialTheme.colorScheme.onSurface,
    )

    if (partial) {
        Spacer(Modifier.height(4.dp))
        AccentChevronLink(
            label = "Allow all photos in Settings",
            onClick = { context.startActivity(appSettings(context.packageName)) },
        )
    }

    Spacer(Modifier.height(16.dp))

    // Row of three: Photos · Videos · Years
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            Modifier
                .fillMaxWidth()
                .padding(vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            TrioCell(
                value = if (stats != null) "%,d".format(shownPhotos) else "—",
                label = "Photos",
                modifier = Modifier.weight(1f),
            )
            Box(
                Modifier
                    .width(0.5.dp)
                    .height(34.dp)
                    .background(MaterialTheme.colorScheme.outlineVariant),
            )
            TrioCell(
                value = if (stats != null) "%,d".format(shownVideos) else "—",
                label = "Videos",
                modifier = Modifier.weight(1f),
            )
            Box(
                Modifier
                    .width(0.5.dp)
                    .height(34.dp)
                    .background(MaterialTheme.colorScheme.outlineVariant),
            )
            TrioCell(
                value = if (stats != null) "%,d".format(shownYears) else "—",
                label = "Years",
                modifier = Modifier.weight(1f),
            )
        }
    }

    Spacer(Modifier.height(16.dp))

    // Space bar: device used space and "about X to free"
    val s = stats
    val usedBytes = if (s != null) (s.totalDeviceBytes - s.free).coerceAtLeast(s.bytes) else 0L
    val freeableBytes = s?.bytes ?: 0L
    val targetFraction = if (usedBytes > 0L && freeableBytes > 0L) {
        (freeableBytes.toFloat() / usedBytes.toFloat()).coerceIn(0.06f, 1f)
    } else 0f

    Row(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = if (s != null) "${formatSize(usedBytes)} on this ${copy.deviceName}" else "Counting storage",
            style = MaterialTheme.typography.bodySmall.copy(fontSize = 13.sp),
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        if (s != null) {
            Text(
                text = "about ${formatSize(freeableBytes)} to free",
                style = MaterialTheme.typography.bodySmall.copy(
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                ),
                color = Lelvo.colors.accent,
            )
        }
    }
    Spacer(Modifier.height(8.dp))
    Box(
        Modifier
            .fillMaxWidth()
            .height(8.dp)
            .clip(CircleShape)
            .background(MaterialTheme.colorScheme.surfaceContainerHighest),
    ) {
        Box(
            Modifier
                .fillMaxHeight()
                .fillMaxWidth(targetFraction)
                .graphicsLayer {
                    transformOrigin = TransformOrigin(0f, 0.5f)
                    scaleX = barFill.value
                }
                .clip(CircleShape)
                .background(Lelvo.colors.accent),
        )
    }
    Spacer(Modifier.height(8.dp))
    Text(
        text = copy.numbersSpaceNote,
        style = MaterialTheme.typography.bodySmall.copy(fontSize = 12.sp, lineHeight = 16.sp),
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

@Composable
private fun TrioCell(value: String, label: String, modifier: Modifier = Modifier) {
    Column(
        modifier.semantics(mergeDescendants = true) {},
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            text = value,
            style = MaterialTheme.typography.titleLarge.copy(
                fontSize = 21.sp,
                fontWeight = FontWeight.Bold,
                fontFeatureSettings = "tnum",
            ),
            color = MaterialTheme.colorScheme.onSurface,
        )
        Spacer(Modifier.height(2.dp))
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall.copy(fontSize = 12.sp),
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
private fun MemoriesCoverStack(
    images: List<ImageBitmap?>,
    yearRangeTitle: String,
    yearRangeSubtitle: String,
    active: Boolean,
    motion: MotionTier,
) {
    val dealLeft = remember { Animatable(if (motion == MotionTier.Off) 1f else 0f) }
    val dealRight = remember { Animatable(if (motion == MotionTier.Off) 1f else 0f) }
    val dealFront = remember { Animatable(if (motion == MotionTier.Off) 1f else 0f) }
    val frontZoom = remember { Animatable(if (motion == MotionTier.Full) 1.12f else 1f) }
    var played by remember { mutableStateOf(motion == MotionTier.Off) }

    LaunchedEffect(active, motion) {
        if (!active || played) return@LaunchedEffect
        played = true
        when (motion) {
            MotionTier.Off -> {
                dealLeft.snapTo(1f)
                dealRight.snapTo(1f)
                dealFront.snapTo(1f)
                frontZoom.snapTo(1f)
            }
            MotionTier.Reduced -> {
                frontZoom.snapTo(1f)
                launch { delay(60); dealLeft.animateTo(1f, tween(250)) }
                launch { delay(120); dealRight.animateTo(1f, tween(250)) }
                launch { delay(180); dealFront.animateTo(1f, tween(250)) }
            }
            MotionTier.Full -> {
                launch { delay(80); dealLeft.animateTo(1f, tween(550, easing = LinearOutSlowInEasing)) }
                launch { delay(180); dealRight.animateTo(1f, tween(550, easing = LinearOutSlowInEasing)) }
                launch { delay(300); dealFront.animateTo(1f, tween(550, easing = LinearOutSlowInEasing)) }
                launch { delay(300); frontZoom.animateTo(1f, tween(7_000, easing = LinearOutSlowInEasing)) }
            }
        }
    }

    Box(
        Modifier
            .fillMaxWidth()
            .height(220.dp)
            .clearAndSetSemantics {
                contentDescription = if (yearRangeTitle.isNotEmpty()) "$yearRangeTitle, $yearRangeSubtitle" else "Your memories"
            },
        contentAlignment = Alignment.Center,
    ) {
        MemoryCard(
            image = images.getOrNull(1),
            progress = { dealLeft.value },
            targetOffsetX = (-72).dp,
            targetRotation = -9f,
            targetScale = 0.86f,
            modifier = Modifier.zIndex(0f),
        )
        MemoryCard(
            image = images.getOrNull(2),
            progress = { dealRight.value },
            targetOffsetX = 72.dp,
            targetRotation = 9f,
            targetScale = 0.86f,
            modifier = Modifier.zIndex(1f),
        )
        MemoryCard(
            image = images.getOrNull(0),
            progress = { dealFront.value },
            targetOffsetX = 0.dp,
            targetRotation = 0f,
            targetScale = 1f,
            imageZoom = { frontZoom.value },
            title = yearRangeTitle,
            subtitle = yearRangeSubtitle,
            modifier = Modifier.zIndex(2f),
        )
    }
}

@Composable
private fun MemoryCard(
    image: ImageBitmap?,
    progress: () -> Float,
    targetOffsetX: androidx.compose.ui.unit.Dp,
    targetRotation: Float,
    targetScale: Float,
    imageZoom: () -> Float = { 1f },
    title: String? = null,
    subtitle: String? = null,
    modifier: Modifier = Modifier,
) {
    Box(
        modifier
            .size(146.dp, 200.dp)
            .graphicsLayer {
                val p = progress()
                alpha = p.coerceIn(0f, 1f)
                translationX = targetOffsetX.toPx()
                translationY = (1f - p) * 36.dp.toPx()
                rotationZ = targetRotation
                scaleX = targetScale
                scaleY = targetScale
                shape = RoundedCornerShape(18.dp)
                clip = true
            }
            .background(Brush.verticalGradient(listOf(Color(0xFF4A90C8), Color(0xFF1F4A3E)))),
    ) {
        if (image != null) {
            Image(
                bitmap = image,
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer {
                        val z = imageZoom()
                        scaleX = z
                        scaleY = z
                    },
            )
        }
        if (!title.isNullOrEmpty() || !subtitle.isNullOrEmpty()) {
            // Text over photos stays white on a dark gradient in both light and dark themes.
            Column(
                Modifier
                    .align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .background(
                        Brush.verticalGradient(
                            listOf(Color.Transparent, Color.Black.copy(alpha = 0.72f)),
                        ),
                    )
                    .padding(horizontal = 10.dp, vertical = 14.dp)
                    .padding(top = 28.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                if (!title.isNullOrEmpty()) {
                    Text(
                        text = title,
                        style = MaterialTheme.typography.titleMedium.copy(
                            fontSize = 19.sp,
                            lineHeight = 22.sp,
                            fontWeight = FontWeight.Bold,
                        ),
                        color = Color.White,
                        textAlign = TextAlign.Center,
                        maxLines = 1,
                    )
                }
                if (!subtitle.isNullOrEmpty()) {
                    Spacer(Modifier.height(2.dp))
                    Text(
                        text = subtitle,
                        style = MaterialTheme.typography.bodySmall.copy(fontSize = 12.sp),
                        color = Color.White.copy(alpha = 0.85f),
                        textAlign = TextAlign.Center,
                        maxLines = 1,
                    )
                }
            }
        }
    }
}

internal fun appSettings(pkg: String) =
    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", pkg, null))
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

/** Decodes a bundled demo asset downsampled to display size (~[targetPx]) off the main thread. */
private fun decodeAssetThumbnail(context: android.content.Context, name: String, targetPx: Int): ImageBitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    context.assets.open(name).use { BitmapFactory.decodeStream(it, null, bounds) }
    var sample = 1
    val minDim = minOf(bounds.outWidth, bounds.outHeight)
    while (minDim > 0 && minDim / (sample * 2) >= targetPx) {
        sample *= 2
    }
    val opts = BitmapFactory.Options().apply {
        inSampleSize = sample
        inPreferredConfig = Bitmap.Config.RGB_565
    }
    return context.assets.open(name).use { BitmapFactory.decodeStream(it, null, opts)?.asImageBitmap() }
}

/** Decimal units, matching Android's storage screens and iOS ByteCountFormatter (.file). */
private fun formatSize(bytes: Long): String = when {
    bytes >= 1_000_000_000L -> "%.1f GB".format(bytes / 1e9)
    bytes >= 1_000_000L -> "%.0f MB".format(bytes / 1e6)
    bytes > 0L -> "%.0f KB".format(bytes / 1e3)
    else -> "0 MB"
}
