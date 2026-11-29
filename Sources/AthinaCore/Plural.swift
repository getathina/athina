/// A count followed by its noun, singular only for exactly one: "0 calls", "1 call",
/// "1,284 calls".
public enum Plural {
  /// Returns the count, grouped as the person's locale groups it, followed
  /// by `singular` when it is exactly one, and by `plural` otherwise.
  public static func count(_ count: Int, _ singular: String, _ plural: String) -> String {
    "\(count.formatted()) \(count == 1 ? singular : plural)"
  }
}
