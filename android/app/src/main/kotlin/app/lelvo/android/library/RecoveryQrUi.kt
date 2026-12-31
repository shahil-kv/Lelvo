package app.lelvo.android.library

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import android.view.WindowManager
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Matrix
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.platform.LocalContext
import app.lelvo.android.ui.theme.LaunchColor
import app.lelvo.android.ui.theme.LelvoMark
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.lelvo.android.R
import app.lelvo.core.crypto.QrCode
import app.lelvo.core.crypto.RecoveryKey
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

/**
 * Confirms the user's screen lock (biometric or PIN/pattern/password) before reading or displaying a saved recovery
 * key. Fails closed when no screen lock is set.
 */
internal suspend fun confirmDeviceLock(context: Context, title: String, subtitle: String): Boolean {
    val keyguard = context.getSystemService(KeyguardManager::class.java)
    if (keyguard?.isDeviceSecure != true) return false
    return suspendCancellableCoroutine { cont ->
        val builder = BiometricPrompt.Builder(context)
            .setTitle(title)
            .setSubtitle(subtitle)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            builder.setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL,
            )
        } else {
            @Suppress("DEPRECATION")
            builder.setDeviceCredentialAllowed(true)
        }
        val signal = CancellationSignal()
        cont.invokeOnCancellation { signal.cancel() }
        builder.build().authenticate(
            signal,
            context.mainExecutor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult?) {
                    if (cont.isActive) cont.resume(true)
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                    if (cont.isActive) cont.resume(false)
                }
            },
        )
    }
}

/**
 * Launches Google Play Services Code Scanner (zero CAMERA permission required in our manifest) to scan a Lelvo
 * recovery QR code from another phone, Mac, or Recovery Sheet PDF.
 */
internal fun launchRecoveryQrScanner(
    context: Context,
    expectedShortId: String? = null,
    allowedShortIds: Set<String> = emptySet(),
    providerName: String? = null,
    onScanned: (RecoveryKey.QrPayload) -> Unit,
    onError: (String) -> Unit,
) {
    try {
        val options = GmsBarcodeScannerOptions.Builder()
            .setBarcodeFormats(Barcode.FORMAT_QR_CODE)
            .enableAutoZoom()
            .build()
        val scanner = GmsBarcodeScanning.getClient(context, options)
        scanner.startScan()
            .addOnSuccessListener { barcode ->
                val raw = barcode.rawValue.orEmpty()
                val parsed = RecoveryKey.parseQr(raw)
                if (parsed == null) {
                    onError("That QR code isn't a Lelvo recovery key.")
                    return@addOnSuccessListener
                }
                val scannedId = parsed.shortId?.lowercase()
                if (!scannedId.isNullOrEmpty()) {
                    val allowed = allowedShortIds.map { it.lowercase() }.toSet()
                    if (allowed.isNotEmpty()) {
                        if (scannedId !in allowed) {
                            val place = providerName?.let { "this $it account" } ?: "this account"
                            onError("No library #$scannedId was found in $place. Make sure you signed into the same account as your other device.")
                            return@addOnSuccessListener
                        }
                    } else if (!parsed.matchesLibrary(expectedShortId) && expectedShortId != null) {
                        onError("This QR code is for library #$scannedId, not #$expectedShortId.")
                        return@addOnSuccessListener
                    }
                }
                onScanned(parsed)
            }
            .addOnFailureListener {
                onError("QR scanner isn't available on this phone. Enter your recovery key manually instead.")
            }
    } catch (_: Exception) {
        onError("QR scanner isn't available on this phone. Enter your recovery key manually instead.")
    }
}

/**
 * Displays a scannable QR code for the active library's recovery key so another iPhone, Mac, or Android phone can
 * unlock in one second without typing 52 characters. Blocks screenshots (`FLAG_SECURE`) and auto-closes on background.
 */
@Composable
internal fun LinkDeviceQrDialog(
    payload: String,
    libraryTitle: String,
    shortId: String?,
    providerName: String,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(context) {
        val window = (context as? Activity)?.window
        window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        onDispose { window?.clearFlags(WindowManager.LayoutParams.FLAG_SECURE) }
    }
    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) onDismiss()
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }

    val qr = remember(payload) { QrCode.encode(payload) }
    val libraryLabel = if (!shortId.isNullOrEmpty()) "$libraryTitle · #$shortId" else libraryTitle

    AlertDialog(
        onDismissRequest = onDismiss,
        title = {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text("Link another device")
                Text(
                    libraryLabel,
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        },
        text = {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                Column(
                    Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(
                        "1. Sign in to the same $providerName account on your other phone or Mac.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Text(
                        "2. Tap “Scan recovery QR” on Welcome back or Unlock.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Box(
                    Modifier
                        .size(220.dp)
                        .clip(RoundedCornerShape(16.dp))
                        .background(Color.White)
                        .border(1.dp, MaterialTheme.colorScheme.outlineVariant, RoundedCornerShape(16.dp))
                        .padding(14.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    QrCodeCanvas(qr = qr, modifier = Modifier.fillMaxWidth().aspectRatio(1f))
                }
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(
                        painterResource(R.drawable.ic_lock),
                        null,
                        Modifier.size(16.dp),
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Text(
                        "Only scan this with your own device.",
                        style = MaterialTheme.typography.bodySmall.copy(fontWeight = FontWeight.Medium),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) { Text("Done") }
        },
    )
}

@Composable
private fun QrCodeCanvas(qr: QrCode, modifier: Modifier = Modifier) {
    val markPath = remember {
        Path().apply {
            fillType = PathFillType.EvenOdd
            addPath(PathParser().parsePathString(LelvoMark.CAMEL).toPath())
            addPath(PathParser().parsePathString(LelvoMark.CLOUD).toPath())
        }
    }
    Canvas(modifier = modifier) {
        val n = qr.size
        val quiet = 2
        val total = n + quiet * 2
        val cell = size.minDimension / total
        val deepViolet = Color(0xFF24066E)
        val brandViolet = LaunchColor

        drawRect(color = Color.White, size = size)

        fun isFinderZone(x: Int, y: Int): Boolean =
            (x < 7 && y < 7) || (x >= n - 7 && y < 7) || (x < 7 && y >= n - 7)

        val centerModules = (maxOf(5, kotlin.math.round(n * 0.18f).toInt())) or 1
        val badgeStart = (n - centerModules) / 2
        val badgeEnd = badgeStart + centerModules

        // 1. Rounded deep-violet data modules (high >14:1 contrast on white).
        val dotInset = cell * 0.05f
        val dotSize = cell - dotInset * 2f
        val dotCorner = CornerRadius(dotSize * 0.28f, dotSize * 0.28f)
        for (y in 0 until n) {
            for (x in 0 until n) {
                if (!qr[x, y] || isFinderZone(x, y)) continue
                if (x in badgeStart until badgeEnd && y in badgeStart until badgeEnd) continue
                drawRoundRect(
                    color = deepViolet,
                    topLeft = Offset((x + quiet) * cell + dotInset, (y + quiet) * cell + dotInset),
                    size = Size(dotSize, dotSize),
                    cornerRadius = dotCorner,
                )
            }
        }

        // 2. Styled rounded finder eyes (deep violet ring + vibrant brand violet center).
        fun drawFinder(ox: Int, oy: Int) {
            val x0 = (ox + quiet) * cell
            val y0 = (oy + quiet) * cell
            drawRoundRect(
                color = deepViolet,
                topLeft = Offset(x0, y0),
                size = Size(7f * cell, 7f * cell),
                cornerRadius = CornerRadius(cell * 1.7f, cell * 1.7f),
            )
            drawRoundRect(
                color = Color.White,
                topLeft = Offset(x0 + cell, y0 + cell),
                size = Size(5f * cell, 5f * cell),
                cornerRadius = CornerRadius(cell * 1.1f, cell * 1.1f),
            )
            drawRoundRect(
                color = brandViolet,
                topLeft = Offset(x0 + 2f * cell, y0 + 2f * cell),
                size = Size(3f * cell, 3f * cell),
                cornerRadius = CornerRadius(cell * 0.85f, cell * 0.85f),
            )
        }
        drawFinder(0, 0)
        drawFinder(n - 7, 0)
        drawFinder(0, n - 7)

        // 3. Centered Lelvo camel-cloud emblem inside a white knockout squircle (within Level H 30% tolerance).
        val badgeX = (badgeStart + quiet) * cell
        val badgeY = (badgeStart + quiet) * cell
        val badgeSide = centerModules * cell
        drawRoundRect(
            color = Color.White,
            topLeft = Offset(badgeX, badgeY),
            size = Size(badgeSide, badgeSide),
            cornerRadius = CornerRadius(badgeSide * 0.28f, badgeSide * 0.28f),
        )
        val pad = cell * 0.45f
        val pillSide = badgeSide - pad * 2f
        val pillX = badgeX + pad
        val pillY = badgeY + pad
        drawRoundRect(
            color = brandViolet,
            topLeft = Offset(pillX, pillY),
            size = Size(pillSide, pillSide),
            cornerRadius = CornerRadius(pillSide * 0.27f, pillSide * 0.27f),
        )
        val markW = pillSide * 0.72f
        val scale = markW / LelvoMark.WIDTH
        val markH = LelvoMark.HEIGHT * scale
        val transformed = Path().apply {
            addPath(markPath)
            transform(
                Matrix().apply {
                    scale(scale, scale)
                    translate(
                        (pillX + (pillSide - markW) / 2f) / scale,
                        (pillY + (pillSide - markH) / 2f) / scale,
                    )
                },
            )
        }
        drawPath(path = transformed, color = Color.White)
    }
}
