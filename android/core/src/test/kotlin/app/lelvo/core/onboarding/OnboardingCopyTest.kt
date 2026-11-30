package app.lelvo.core.onboarding

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class OnboardingCopyTest {
    private val bannedPhrases = listOf(
        "unlimited",
        "free storage",
        "never lose",
        "coming soon",
        "!",
        "google photos",
        "icloud",
        "airplay",
        "beta",
        "— free",
    )
    private val bannedWords = listOf(Regex("\\bente\\b", RegexOption.IGNORE_CASE))

    private fun allText(copy: OnboardingCopy): List<String> = buildList {
        add(copy.hookTitle)
        add(copy.hookBody)
        add(copy.hookTrustLine)
        add(copy.hookButton)
        add(copy.hookFootnoteLead)
        add(copy.hookLearnMoreLabel)
        add(copy.independenceTitle)
        add(copy.independenceBody)
        add(copy.independenceSectionTitle)
        for (p in copy.independenceProviders) {
            add(p.name)
            add(p.detail)
        }
        add(copy.compareTitle)
        add(copy.compareBody)
        add(copy.compareLelvoColumn)
        add(copy.compareOthersColumn)
        add(copy.compareLinkLabel)
        add(copy.fullCompareTitle)
        for (row in copy.compareSummaryRows) {
            add(row.label)
            add(row.others)
        }
        for (group in copy.fullCompareGroups) {
            add(group.title)
            for (row in group.rows) {
                add(row.title)
                row.detail?.let(::add)
                if (row.others is ComparisonCell.Label) add(row.others.text)
            }
        }
        add(copy.featuresTitle)
        add(copy.featuresBody)
        add(copy.featuresLinkLabel)
        add(copy.everythingTitle)
        add(copy.everythingFootnote)
        for (tile in copy.featureTiles) {
            add(tile.title)
            add(tile.subtitle)
            add(tile.detailTitle)
            add(tile.detailBody)
        }
        for (group in copy.everythingGroups) {
            add(group.title)
            for (item in group.items) {
                add(item.title)
                add(item.detail)
            }
        }
        add(copy.privacyTitle)
        add(copy.privacyBody)
        add(copy.privacyQuestionsLabel)
        add(copy.privacyQuestionsTitle)
        add(copy.privacyQuestionsSubtitle)
        for (card in copy.storageCards) {
            add(card.title)
            add(card.detail)
            add(card.badge)
            add(card.chooserTitle)
        }
        for (faq in copy.faqs) {
            add(faq.question)
            add(faq.answer)
        }
        add(copy.numbersTitle)
        add(copy.numbersSubtitle)
        add(copy.numbersPermissionNote)
        add(copy.numbersDeniedTitle)
        add(copy.numbersDeniedBody)
        add(copy.numbersAskButton)
        add(copy.numbersFinishButton)
        add(copy.memoriesHeadline)
        add(copy.numbersSpaceNote)
        add(copy.backupCardTitle)
        add(copy.backupCardBody)
        add(copy.backupCardButton)
        add(copy.chooserTitle)
        add(copy.chooserSubtitle)
    }

    @Test fun alwaysHasFiveStepsAndExactCounts() {
        val copy = OnboardingCopy.release
        assertEquals(
            listOf(IntroStep.Hook, IntroStep.Compare, IntroStep.Features, IntroStep.Privacy, IntroStep.Memories),
            copy.steps,
        )
        assertEquals(8, copy.compareSummaryRows.size)
        assertEquals(4, copy.fullCompareGroups.size)
        assertEquals(23, copy.fullCompareGroups.sumOf { it.rows.size })
        assertEquals(8, copy.featureTiles.size)
        assertEquals(17, copy.everythingGroups.sumOf { it.items.size })
        assertEquals(8, copy.faqs.size)
    }

    @Test fun releaseNamesOnlyTelegram() {
        val copy = OnboardingCopy.release
        assertEquals(listOf(StorageKind.Telegram), copy.distinctEnabled)
        assertEquals(1, copy.storageCards.size)
        assertEquals(StorageKind.Telegram, copy.storageCards.single().kind)
        assertEquals(1, copy.independenceProviders.size)
        assertTrue(copy.hookFootnoteLead.contains("Telegram API"))
        val all = allText(copy).joinToString("\n").lowercase()
        assertFalse(all.contains("lelvo cloud"), "Release copy must not mention Lelvo Cloud")
        assertFalse(all.contains("your own cloud"), "Release copy must not mention Your own cloud")
        assertFalse(all.contains("google"), "Release copy must not mention Google")
    }

    @Test fun multiProviderIncludesOwnCloudEverywhere() {
        val copy = OnboardingCopy(listOf(StorageKind.Telegram, StorageKind.OwnCloud))
        assertEquals(listOf(StorageKind.Telegram, StorageKind.OwnCloud), copy.storageCards.map { it.kind })
        assertEquals(listOf(StorageKind.Telegram, StorageKind.OwnCloud), copy.independenceProviders.map { it.kind })
        val chooseRow = copy.fullCompareGroups
            .flatMap { it.rows }
            .first { it.title == "Choose where it's stored" }
        assertEquals("An account you already have or your own cloud", chooseRow.detail)
        val costFaq = copy.faqs.first { it.question == "What does storage cost?" }
        assertTrue(costFaq.answer.contains("your own cloud"))
        assertFalse(costFaq.answer.contains("Lelvo Cloud"))
    }

    @Test fun nonTelegramBuildOmitsTelegramDisclosureAndFaq() {
        val copy = OnboardingCopy(listOf(StorageKind.OwnCloud, StorageKind.LelvoCloud))
        assertFalse(copy.hookFootnoteLead.contains("Telegram"))
        assertFalse(copy.faqs.any { it.question.contains("Telegram", ignoreCase = true) })
        assertEquals(7, copy.faqs.size)
    }

    @Test fun androidCopyMarksSecondCopyOnMacAndUsesPhone() {
        val copy = OnboardingCopy.release
        assertTrue(copy.compareSummaryRows.any { it.label == "Keep a second copy on a drive (on Mac)" })
        val secondCopyFull = copy.fullCompareGroups.flatMap { it.rows }.first { it.title.contains("second copy") }
        assertTrue(secondCopyFull.title.contains("(on Mac)"))
        assertTrue(copy.privacyBody.contains("your phone"))
        assertFalse(copy.privacyBody.contains("iPhone"))
    }

    @Test fun storeSafeCopyContainsNoBannedWordsOrCompetitors() {
        val variants = listOf(
            OnboardingCopy.release,
            OnboardingCopy(listOf(StorageKind.Telegram), thingsSearch = false),
            OnboardingCopy(listOf(StorageKind.Telegram, StorageKind.OwnCloud)),
            OnboardingCopy(listOf(StorageKind.Telegram, StorageKind.OwnCloud, StorageKind.LelvoCloud)),
        )
        for (copy in variants) {
            for (line in allText(copy)) {
                val lower = line.lowercase()
                for (banned in bannedPhrases) {
                    assertFalse(lower.contains(banned), "Found banned '$banned' in: $line")
                }
                for (word in bannedWords) {
                    assertFalse(word.containsMatchIn(line), "Found banned word '${word.pattern}' in: $line")
                }
                assertFalse(line.trim().equals("free", ignoreCase = true), "Found standalone 'Free' badge (F4) in: $line")
            }
        }
    }

    @Test fun storePolicyFixesF2ToF4() {
        val release = OnboardingCopy.release
        // F4: Telegram badge on page 4 says "No storage bill", never "Free".
        val telegramCard = release.storageCards.single { it.kind == StorageKind.Telegram }
        assertEquals("No storage bill", telegramCard.badge)

        // F3: Android Release ships free ML Kit + synonym search ("beach" -> shore, ocean, sand);
        // disabling thingsSearch hides that sentence for parity with Swift.
        val searchTileOn = release.featureTiles.single { it.icon == FeatureIcon.Search }
        assertTrue(searchTileOn.detailBody.contains("also finds shore, ocean and sand"))
        val searchTileOff = OnboardingCopy(listOf(StorageKind.Telegram), thingsSearch = false)
            .featureTiles.single { it.icon == FeatureIcon.Search }
        assertFalse(searchTileOff.detailBody.contains("beach", ignoreCase = true))
    }

    @Test fun debugSpecParsesAndFallsBackToRelease() {
        assertEquals(OnboardingCopy.release, OnboardingCopy.fromDebugSpec(null))
        assertEquals(OnboardingCopy.release, OnboardingCopy.fromDebugSpec("unknown"))
        val multi = OnboardingCopy.fromDebugSpec("telegram, drive, pro")
        assertEquals(
            listOf(StorageKind.Telegram, StorageKind.OwnCloud, StorageKind.LelvoCloud),
            multi.distinctEnabled,
        )
    }
}
