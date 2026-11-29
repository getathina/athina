import Testing

@testable import AthinaE2E

@Suite struct BarLookTests {
  @Test func countsTheAppsItemsAndEveryAppsItems() {
    let look = BarLook(ours: .items(0), others: [.items(3), .items(0), .items(1)])
    #expect(!look.failed)
    #expect(look.ours == 0)
    #expect(look.all == 4)
    #expect(look.logged == "0 4")
  }

  @Test func aBarWithNothingInItIsALookThatReadZero() {
    let look = BarLook(ours: .items(0), others: [.items(0), .items(0)])
    #expect(!look.failed)
    #expect(look.logged == "0 0")
  }

  @Test func everyReadRefusedFailsTheLookRatherThanReadingZero() {
    let look = BarLook(ours: .refused, others: [.refused, .refused])
    #expect(look.failed)
    #expect(look.logged == "failed")
  }

  @Test func oneAppRefusingDoesNotBlindTheLook() {
    let look = BarLook(ours: .items(0), others: [.items(4), .refused])
    #expect(!look.failed)
    #expect(look.all == 4)
    #expect(look.logged == "0 4")
    #expect(!BarLook(ours: .refused, others: [.items(4)]).failed)
  }
}
