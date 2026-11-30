package app.lelvo.android.ui.theme

import android.app.ActivityManager
import android.content.Context
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext

/**
 * Motion tier for onboarding and decorative transitions (phase-1-onboarding.md):
 * - [Full]: normal phones with animations enabled.
 * - [Reduced]: low-RAM devices, Battery Saver, or low media performance class with < 4 GB RAM.
 * - [Off]: system "Remove animations" (ANIMATOR_DURATION_SCALE == 0) — show final frame immediately.
 */
enum class MotionTier {
    Full,
    Reduced,
    Off,
}

/** Android's Remove animations (Settings → Accessibility), the counterpart of iOS Reduce Motion. */
@Composable
fun rememberReduceMotion(): Boolean {
    val context = LocalContext.current
    return remember { isAnimationsRemoved(context) }
}

@Composable
fun rememberMotionTier(): MotionTier {
    val context = LocalContext.current
    return remember { computeMotionTier(context) }
}

internal fun isAnimationsRemoved(context: Context): Boolean =
    Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f

internal fun computeMotionTier(context: Context): MotionTier {
    if (isAnimationsRemoved(context)) return MotionTier.Off
    val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
    if (am?.isLowRamDevice == true) return MotionTier.Reduced
    val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
    if (pm?.isPowerSaveMode == true) return MotionTier.Reduced
    val totalMem = if (am != null) {
        ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }.totalMem
    } else Long.MAX_VALUE
    val lowPerfClass = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        Build.VERSION.MEDIA_PERFORMANCE_CLASS < 31
    } else {
        true
    }
    if (lowPerfClass && totalMem < 4L * 1024 * 1024 * 1024) return MotionTier.Reduced
    return MotionTier.Full
}
