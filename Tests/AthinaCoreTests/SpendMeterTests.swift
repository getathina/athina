import Foundation
import Testing

@testable import AthinaCore

@Suite struct SpendMeterTests {
  private let t0: Date = {
    var components = DateComponents()
    components.year = 2026
    components.month = 9
    components.day = 13
    components.hour = 14
    components.minute = 10
    return Calendar.current.date(from: components)!
  }()

  @Test func totalsAreBucketedByClockHour() {
    var meter = SpendMeter(cap: 1)
    meter.record(cost: 0.2, at: t0)
    meter.record(cost: 0.3, at: t0 + 600)
    #expect(meter.spent(now: t0 + 900) == 0.5)
    #expect(meter.callCount(now: t0 + 900) == 2)
    // 14:10 plus 50 minutes is 15:00: a new bucket.
    let nextHour = t0 + 3000
    #expect(meter.spent(now: nextHour) == 0)
    meter.prune(now: nextHour)
    #expect(meter.entries.isEmpty)
    #expect(SpendMeter.nextHourStart(after: t0) == t0 + 3000)
  }

  @Test func multiplierGrowsTowardTheCap() {
    #expect(SpendMeter.multiplier(forFraction: 0) == 1)
    #expect(SpendMeter.multiplier(forFraction: 0.5) == 2)
    #expect(SpendMeter.multiplier(forFraction: 0.75) == 4)
    #expect(SpendMeter.multiplier(forFraction: 0.95) == SpendMeter.maximumMultiplier)
    #expect(SpendMeter.multiplier(forFraction: 1) == SpendMeter.maximumMultiplier)
    #expect(SpendMeter.multiplier(forFraction: 3) == SpendMeter.maximumMultiplier)
  }

  @Test func meterSlowsThenStops() {
    var meter = SpendMeter(cap: 1)
    #expect(meter.cadenceMultiplier(now: t0) == 1)
    meter.record(cost: 0.5, at: t0)
    #expect(meter.cadenceMultiplier(now: t0) == 2)
    #expect(!meter.isCapped(now: t0))
    meter.record(cost: 0.5, at: t0 + 1)
    #expect(meter.isCapped(now: t0 + 1))
    #expect(meter.fraction(now: t0 + 1) == 1)
    // The cap releases when the hour rolls over.
    #expect(!meter.isCapped(now: t0 + 3000))
    #expect(meter.cadenceMultiplier(now: t0 + 3000) == 1)
  }

  /// What an hour spent before a read that failed is unknown, so the cap
  /// counts as reached until that hour ends, and with no cap nothing holds.
  @Test func anHourWhoseEarlierSpendIsUnknownIsCappedUntilItEnds() {
    var meter = SpendMeter(cap: 1)
    meter.noteUnknownSpend(before: t0)
    #expect(meter.isCapped(now: t0))
    #expect(meter.cadenceMultiplier(now: t0) == SpendMeter.maximumMultiplier)
    #expect(meter.spent(now: t0) == 0)
    // 14:10 plus 50 minutes is 15:00, when the hour it could not read is over.
    #expect(meter.isCapped(now: t0 + 2999))
    #expect(!meter.isCapped(now: t0 + 3000))
    #expect(meter.fraction(now: t0 + 3000) == 0)

    var uncapped = SpendMeter(cap: 0)
    uncapped.noteUnknownSpend(before: t0)
    #expect(!uncapped.isCapped(now: t0))
  }

  // The multiplier leaves 1 with the first cheap call of the hour, so a
  // readout that says "slowed" at any multiplier above 1 says it for almost
  // the whole life of a session, and rounds it to "slowed 1.0x". The status
  // decides when the word is earned, and every surface that says it asks.
  @Test func oneCheapCallStretchesTheCadenceWithoutCallingItSlowed() {
    var meter = SpendMeter(cap: MentorSettings().hourlySpendCap)
    meter.record(cost: 0.0014, at: t0)
    let afterOneTriage = meter.cadenceMultiplier(now: t0)
    #expect(afterOneTriage > 1)
    #expect(!MentorStatus(cadenceMultiplier: afterOneTriage).isCadenceSlowed)

    // A twentieth of the cap is where the word is earned; just under it it is not.
    #expect(
      !MentorStatus(cadenceMultiplier: SpendMeter.multiplier(forFraction: 0.047)).isCadenceSlowed
    )
    #expect(
      MentorStatus(cadenceMultiplier: SpendMeter.multiplier(forFraction: 0.05)).isCadenceSlowed
    )

    meter.record(cost: meter.cap / 2, at: t0 + 1)
    #expect(MentorStatus(cadenceMultiplier: meter.cadenceMultiplier(now: t0 + 1)).isCadenceSlowed)
  }

  @Test func negativeCostsAndZeroCapAreHarmless() {
    var meter = SpendMeter(cap: 0)
    meter.record(cost: -5, at: t0)
    #expect(meter.spent(now: t0) == 0)
    #expect(meter.fraction(now: t0) == 0)
    #expect(!meter.isCapped(now: t0))
  }

  @Test func priceTableEstimatesFromUsageFields() {
    let table = PriceTable.defaults
    let usage = Usage(
      inputTokens: 1_000_000,
      outputTokens: 100_000,
      cacheCreationInputTokens: 200_000,
      cacheReadInputTokens: 500_000
    )
    let haiku = try! #require(table.cost(of: usage, model: ModelCatalog.haiku45.id))
    // 1 + 0.5 + 0.25 + 0.05
    #expect(abs(haiku - 1.80) < 1e-9)
    let fable = try! #require(table.cost(of: usage, model: ModelCatalog.fable51.id))
    // 10 + 5 + 2.5 + 0.125
    #expect(abs(fable - 17.625) < 1e-9)
    let opus55 = try! #require(table.cost(of: usage, model: ModelCatalog.opus55.id))
    // 4 + 2 + 1 + 0.1
    #expect(abs(opus55 - 7.10) < 1e-9)
    #expect(table.cost(of: usage, model: "unknown-model") == nil)
    #expect(table.checkedOn == PriceTable.defaultCheckedOn)
  }

  @Test func everyCatalogModelHasADefaultPriceRow() {
    for model in ModelCatalog.all {
      #expect(PriceTable.defaults.price(for: model.id) != nil, "\(model.id)")
    }
  }

  @Test func priceTableValidationRestoresMissingRowsAndClampsNegatives() {
    var table = PriceTable(
      checkedOn: "2026-01-01",
      prices: [
        ModelCatalog.opus5.id: ModelPrice(
          inputPerMillion: -1,
          outputPerMillion: 25,
          cacheWritePerMillion: 6.25,
          cacheReadPerMillion: 0.5
        )
      ]
    )
    table = table.validated()
    #expect(table.prices[ModelCatalog.opus5.id]?.inputPerMillion == 0)
    #expect(
      table.prices[ModelCatalog.haiku45.id] == PriceTable.defaults.prices[ModelCatalog.haiku45.id]
    )
    #expect(table.checkedOn == "2026-01-01")
  }
}
