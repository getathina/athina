import Testing

@testable import AthinaCore

@Suite struct PluralTests {
  @Test func onlyExactlyOneTakesTheSingular() {
    #expect(Plural.count(0, "call", "calls") == "0 calls")
    #expect(Plural.count(1, "call", "calls") == "1 call")
    #expect(Plural.count(2, "call", "calls") == "2 calls")
  }

  /// A large count is grouped as the person's locale groups it: "1,284,512
  /// screens read" in English.
  @Test func aLargeCountIsGroupedForThePersonsLocale() {
    let count = 1_284_512
    #expect(Plural.count(count, "entry", "entries") == "\(count.formatted()) entries")
    #expect(Plural.count(count, "entry", "entries") != "1284512 entries")
  }
}
