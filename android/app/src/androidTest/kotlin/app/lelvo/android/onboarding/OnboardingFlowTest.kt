package app.lelvo.android.onboarding

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lelvo.android.ui.theme.LelvoTheme
import app.lelvo.android.ui.theme.MotionTier
import app.lelvo.core.onboarding.OnboardingCopy
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.data.media.PhotoAccess
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class OnboardingFlowTest {
    @get:Rule
    val compose = createComposeRule()

    private val sampleStats = PhotoAccess.Stats(
        items = 12_408,
        bytes = 38_000_000_000L,
        free = 42_000_000_000L,
        photos = 10_962,
        videos = 1_446,
        oldestYear = 2019,
        newestYear = 2026,
        totalDeviceBytes = 128_000_000_000L,
    )

    @Test
    fun walkthroughFivePagesFinishesWithoutSignIn() {
        var permissionAsked = false
        var finished = false
        var status by mutableStateOf(PhotoAccess.Status.NotAsked)

        compose.setContent {
            LelvoTheme {
                IntroScreenContent(
                    copy = OnboardingCopy.release,
                    start = 0,
                    status = status,
                    motion = MotionTier.Off,
                    loadStats = { sampleStats },
                    loadRecent = { emptyList() },
                    onAskPermission = {
                        permissionAsked = true
                        status = PhotoAccess.Status.Full
                    },
                    onPage = {},
                    onFinish = { finished = true },
                )
            }
        }

        // Page 1: Hook + Telegram disclosure visible
        compose.onNodeWithText("One app for\nevery photo.").assertIsDisplayed()
        compose.onNodeWithTag("intro_hook_fineprint").assertIsDisplayed()
        compose.onNodeWithText("Get started").performClick()

        // Page 2: Compare
        compose.onNodeWithText("How Lelvo compares").assertIsDisplayed()
        compose.onNodeWithText("Keep a second copy on a drive (on Mac)").assertIsDisplayed()
        compose.onNodeWithTag("intro_primary_button").performClick()

        // Page 3: Features
        compose.onNodeWithText("Everything in one app").assertIsDisplayed()
        compose.onNodeWithText("Every original, backed up").assertIsDisplayed()
        compose.onNodeWithTag("intro_primary_button").performClick()

        // Page 4: Privacy
        compose.onNodeWithText("End-to-end encrypted.\nAlways.").assertIsDisplayed()
        compose.onNodeWithText("An account you already have").assertIsDisplayed()
        compose.onNodeWithTag("intro_primary_button").performClick()

        // Page 5: Permission prompt first ("Continue"), then Memories cover & counts ("Start using Lelvo")
        compose.onNodeWithText("Your library in numbers").assertIsDisplayed()
        compose.onNodeWithText("Continue").performClick()
        assertTrue("Permission prompt should be requested on page 5", permissionAsked)

        compose.waitForIdle()
        compose.onNodeWithText("12,408").assertIsDisplayed()
        compose.onNodeWithText("memories. Let's keep them safe.").assertIsDisplayed()
        compose.onNodeWithText("10,962").assertIsDisplayed()
        compose.onNodeWithText("1,446").assertIsDisplayed()
        compose.onNodeWithText("Start using Lelvo").performClick()
        assertTrue("Intro should finish directly into the app without sign-in", finished)
    }

    @Test
    fun page2FullComparisonSheetShowsAllGroups() {
        compose.setContent {
            LelvoTheme {
                IntroScreenContent(
                    copy = OnboardingCopy.release,
                    start = 1,
                    status = PhotoAccess.Status.NotAsked,
                    motion = MotionTier.Off,
                    loadStats = { sampleStats },
                    loadRecent = { emptyList() },
                    onAskPermission = {},
                    onPage = {},
                    onFinish = {},
                )
            }
        }

        compose.onNodeWithTag("intro_compare_full_link").performScrollTo().performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Lelvo and other photo clouds").assertIsDisplayed()
        compose.onNodeWithText("Privacy").assertIsDisplayed()
        compose.onNodeWithText("Storage").assertIsDisplayed()
        compose.onNodeWithText("Where others are ahead").performScrollTo()
        compose.waitForIdle()
        compose.onNodeWithText("Where others are ahead").assertExists()
    }

    @Test
    fun page3TileOpensDetailAndEverythingSheets() {
        compose.setContent {
            LelvoTheme {
                IntroScreenContent(
                    copy = OnboardingCopy.release,
                    start = 2,
                    status = PhotoAccess.Status.NotAsked,
                    motion = MotionTier.Off,
                    loadStats = { sampleStats },
                    loadRecent = { emptyList() },
                    onAskPermission = {},
                    onPage = {},
                    onFinish = {},
                )
            }
        }

        compose.onNodeWithTag("intro_feature_tile_0").performClick()
        compose.onNodeWithText("The same files you took, at full quality, with their dates, places, albums, favorites and Motion Photos. Big videos are split automatically.")
            .assertIsDisplayed()
        compose.onAllNodesWithText("See everything Lelvo does").onLast().performClick()
        compose.onNodeWithText("Everything Lelvo does").assertIsDisplayed()
        compose.onNodeWithText("Backup").assertIsDisplayed()
    }

    @Test
    fun page4QuestionsSheetExpandsFaqAnswer() {
        compose.setContent {
            LelvoTheme {
                IntroScreenContent(
                    copy = OnboardingCopy.release,
                    start = 3,
                    status = PhotoAccess.Status.NotAsked,
                    motion = MotionTier.Off,
                    loadStats = { sampleStats },
                    loadRecent = { emptyList() },
                    onAskPermission = {},
                    onPage = {},
                    onFinish = {},
                )
            }
        }

        compose.onNodeWithTag("intro_privacy_questions_link").performScrollTo().performClick()
        compose.onNodeWithText("Questions").assertIsDisplayed()
        compose.onNodeWithText("Can Lelvo see my photos?").performClick()
        compose.onNodeWithText("No. Every photo is locked on your phone before upload, and only your passphrase opens it. We have no way to see your library.")
            .assertIsDisplayed()
    }

    @Test
    fun page5DeniedStateStillAllowsEnteringApp() {
        var finished = false
        compose.setContent {
            LelvoTheme {
                IntroScreenContent(
                    copy = OnboardingCopy.release,
                    start = 4,
                    status = PhotoAccess.Status.Denied,
                    motion = MotionTier.Off,
                    loadStats = { sampleStats },
                    loadRecent = { emptyList() },
                    onAskPermission = {},
                    onPage = {},
                    onFinish = { finished = true },
                )
            }
        }

        compose.onNodeWithText("No access to photos").assertIsDisplayed()
        compose.onNodeWithText("Open Settings").assertIsDisplayed()
        compose.onNodeWithText("Start using Lelvo").performClick()
        assertTrue(finished)
    }

    @Test
    fun turnOnBackupCardAndStorageChooserStayWorking() {
        var showChooser by mutableStateOf(false)
        var selected: StorageKind? = null

        compose.setContent {
            LelvoTheme {
                TurnOnBackupCard(
                    copy = OnboardingCopy.release,
                    onTurnOn = { showChooser = true },
                )
                if (showChooser) {
                    StorageChooserSheet(
                        copy = OnboardingCopy.release,
                        onSelect = {
                            selected = it
                            showChooser = false
                        },
                        onDismiss = { showChooser = false },
                    )
                }
            }
        }

        compose.onNodeWithText("Back up your photos").assertIsDisplayed()
        compose.onNodeWithText("Turn on backup").performClick()
        compose.onNodeWithText("Choose where to back up").assertIsDisplayed()
        compose.onNodeWithText("Telegram").performClick()
        assertEquals(StorageKind.Telegram, selected)
    }
}
