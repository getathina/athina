import Foundation
import Testing

@testable import Athina

/// What the interface writes for times and amounts.
struct FormattingTests {
  private let afternoon: Date = {
    var components = DateComponents()
    components.year = 2026
    components.month = 9
    components.day = 14
    components.hour = 15
    components.minute = 23
    components.second = 6
    return Calendar.current.date(from: components)!
  }()

  /// Suggestions and Settings write a time in the person's own clock, as the
  /// system does, while the prompt keeps its fixed 24-hour one.
  @Test func timesFollowThePersonsOwnClock() {
    #expect(
      Formatting.hourAndMinute(afternoon) == afternoon.formatted(date: .omitted, time: .shortened)
    )
    #expect(
      Formatting.dayAndTime(afternoon)
        == afternoon.formatted(date: .abbreviated, time: .shortened)
    )
  }

  /// Dollars keep their precision for small amounts and are written as the
  /// person's locale writes US dollars, grouping included.
  @Test func dollarsAreWrittenAsTheLocaleWritesThem() {
    func dollars(_ amount: Double, places: Int) -> String {
      amount.formatted(.currency(code: "USD").precision(.fractionLength(places)))
    }
    #expect(Formatting.dollars(0) == dollars(0, places: 2))
    #expect(Formatting.dollars(0.0042) == dollars(0.0042, places: 4))
    #expect(Formatting.dollars(0.13) == dollars(0.13, places: 3))
    #expect(Formatting.dollars(1234.5) == dollars(1234.5, places: 2))
    #expect(Formatting.dollars(1234.5) != "$1234.50")
  }
}
