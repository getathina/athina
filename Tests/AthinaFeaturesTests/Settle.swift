/// How many turns of the main actor `settle()` gives a step's work: enough for
/// every effect it started, and the sends those make, to run.
let turnsToSettle = 100

/// Lets whatever a step started on the main actor run, in `turnsToSettle`
/// turns.
@MainActor
func settle() async {
  for _ in 0..<turnsToSettle { await Task.yield() }
}
