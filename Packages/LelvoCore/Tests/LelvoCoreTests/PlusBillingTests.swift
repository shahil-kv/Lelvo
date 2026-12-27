import Foundation
import Testing
import LelvoCore

/// Mirrors Android `PlusStoreTest` so StoreKit and Play Billing obey the exact same rules.
@Suite struct PlusBillingTests {
    @Test func productIdsMatchContract() {
        #expect(PlusBilling.monthlyId == "lelvo_plus_monthly")
        #expect(PlusBilling.yearlyId == "lelvo_plus_yearly")
        #expect(PlusBilling.productIds == ["lelvo_plus_monthly", "lelvo_plus_yearly"])
    }

    @Test func resolveActiveProductPrefersYearlyOverMonthly() {
        #expect(PlusBilling.resolveActiveProduct([]) == nil)
        #expect(PlusBilling.resolveActiveProduct(["unknown_sku"]) == nil)
        #expect(PlusBilling.resolveActiveProduct([PlusBilling.monthlyId]) == PlusBilling.monthlyId)
        #expect(
            PlusBilling.resolveActiveProduct([PlusBilling.monthlyId, PlusBilling.yearlyId]) == PlusBilling.yearlyId
        )
    }

    @Test func planLabelMapsIdsAndDebug() {
        #expect(PlusBilling.planLabel(productId: PlusBilling.yearlyId, debugUnlocked: false) == "Yearly")
        #expect(PlusBilling.planLabel(productId: PlusBilling.monthlyId, debugUnlocked: false) == "Monthly")
        #expect(PlusBilling.planLabel(productId: nil, debugUnlocked: true) == "Debug")
        #expect(PlusBilling.planLabel(productId: nil, debugUnlocked: false) == nil)
        // Store entitlement label wins over Debug when both are true.
        #expect(PlusBilling.planLabel(productId: PlusBilling.yearlyId, debugUnlocked: true) == "Yearly")
    }

    @Test func offerSortOrderIsYearlyThenMonthly() {
        let sorted = [PlusBilling.monthlyId, "other", PlusBilling.yearlyId]
            .sorted { PlusBilling.offerSortOrder($0) < PlusBilling.offerSortOrder($1) }
        #expect(sorted == [PlusBilling.yearlyId, PlusBilling.monthlyId, "other"])
    }

    @Test func savingsPercentComputesDynamicallyAndRejectsInvalidInputs() {
        // $19.99/yr vs $2.99/mo ($35.88/yr) -> 44%
        #expect(PlusBilling.savingsPercent(yearlyPrice: Decimal(string: "19.99")!, monthlyPrice: Decimal(string: "2.99")!) == 44)
        // INR 1499/yr vs 199/mo (2388/yr) -> 37%
        #expect(PlusBilling.savingsPercent(yearlyPrice: 1499, monthlyPrice: 199) == 37)
        // Savings under 5% or inverted / zero prices return nil
        #expect(PlusBilling.savingsPercent(yearlyPrice: 35, monthlyPrice: 3) == nil)
        #expect(PlusBilling.savingsPercent(yearlyPrice: 40, monthlyPrice: Decimal(string: "2.99")!) == nil)
        #expect(PlusBilling.savingsPercent(yearlyPrice: 0, monthlyPrice: Decimal(string: "2.99")!) == nil)
        #expect(PlusBilling.savingsPercent(yearlyPrice: Decimal(string: "19.99")!, monthlyPrice: 0) == nil)
    }

    @Test func trialDurationAndCtaGrammar() {
        #expect(PlusBilling.trialDurationText(unit: .day, value: 1) == "1 day")
        #expect(PlusBilling.trialDurationText(unit: .day, value: 7) == "7 days")
        #expect(PlusBilling.trialDurationText(unit: .week, value: 1) == "7 days")
        #expect(PlusBilling.trialDurationText(unit: .week, value: 2) == "14 days")
        #expect(PlusBilling.trialDurationText(unit: .month, value: 1) == "1 month")
        #expect(PlusBilling.trialDurationText(unit: .month, value: 3) == "3 months")
        #expect(PlusBilling.trialDurationText(unit: .year, value: 1) == "1 year")
        #expect(PlusBilling.trialDurationText(unit: .day, value: 0) == nil)
        #expect(PlusBilling.trialDurationText(unit: .week, value: -1) == nil)

        #expect(PlusBilling.trialCtaLabel(unit: .day, value: 1) == "1-day")
        #expect(PlusBilling.trialCtaLabel(unit: .week, value: 1) == "7-day")
        #expect(PlusBilling.trialCtaLabel(unit: .week, value: 2) == "14-day")
        #expect(PlusBilling.trialCtaLabel(unit: .month, value: 1) == "1-month")
        #expect(PlusBilling.trialCtaLabel(unit: .year, value: 1) == "1-year")
        #expect(PlusBilling.trialCtaLabel(unit: .month, value: 0) == nil)
    }

    @Test func reconciledSelectionNeverMismatchesAvailableProducts() {
        #expect(PlusBilling.reconciledSelection(current: PlusBilling.yearlyId, availableIds: []) == PlusBilling.yearlyId)
        #expect(
            PlusBilling.reconciledSelection(current: PlusBilling.monthlyId, availableIds: [PlusBilling.yearlyId, PlusBilling.monthlyId])
                == PlusBilling.monthlyId
        )
        #expect(
            PlusBilling.reconciledSelection(current: PlusBilling.yearlyId, availableIds: [PlusBilling.monthlyId])
                == PlusBilling.monthlyId
        )
        #expect(
            PlusBilling.reconciledSelection(current: PlusBilling.monthlyId, availableIds: [PlusBilling.yearlyId])
                == PlusBilling.yearlyId
        )
    }
}
