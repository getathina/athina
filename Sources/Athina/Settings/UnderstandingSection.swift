import AthinaCore
import SwiftUI

/// Settings for the standing understanding: how often it is rewritten by a call
/// of its own, how large it may grow, how long it survives, and how to forget it.
struct UnderstandingSection: View {
  @Environment(AppState.self)
  private var state

  var body: some View {
    @Bindable var state = state
    Section(
      content: {
        // A goal is a sentence, so it reads as the row's subtitle, leading
        // and wrapping, rather than as a ragged value against the trailing edge.
        if let record = state.mentorStatus.understanding, let goal = record.content.primaryGoal {
          LabeledContent(
            content: {
              Text(record.revision == 1 ? "Written once" : "Written \(record.revision) times")
            },
            label: {
              Text("Current goal")
              Text(goal.goal)
              Text(
                """
                \(Formatting.words(forTokens: record.content.estimatedTokens)), \
                \(Formatting.dollars(record.cumulativeCost)) spent refreshing it
                """
              )
            }
          )
          .accessibilityElement(children: .combine)
        } else {
          LabeledContent("Current goal") {
            Text("Not worked out yet")
          }
          .accessibilityElement(children: .combine)
        }
        DurationRow(
          "Refresh at most every",
          value: $state.settings.mentor.understandingRefreshInterval,
          range: MentorSettings.refreshIntervalRange,
          help:
            """
            Whenever the mentor model looks closer it also rewrites the understanding, at no \
            extra cost. After at least this much active use without that, Athina asks for a \
            refresh of its own.
            """,
          identifier: "understanding.refreshInterval"
        )
        IntRow(
          "Size limit",
          value: $state.settings.mentor.understandingTokenBudget,
          range: MentorSettings.understandingTokenBudgetRange,
          step: 100,
          unit: .tokens,
          help:
            """
            \(Formatting.words(forTokens: state.settings.mentor.understandingTokenBudget)). \
            When the understanding grows past this, its oldest entries are dropped first and \
            its strongest goal is always kept.
            """
        )
        DurationRow(
          "Forget after no activity for",
          value: $state.settings.mentor.understandingIdleGap,
          range: MentorSettings.idleGapRange,
          help: "It is also forgotten when a new day starts.",
          identifier: "understanding.idleGap"
        )
        HStack {
          Spacer()
          ResetUnderstandingButton()
        }
      },
      header: {
        Text("Understanding")
      },
      footer: {
        // The link opens the Privacy pane in place rather than describing where it is.
        Text(
          settingsMarkdown:
            """
            Athina keeps a short written record of what you appear to be working toward and \
            what has happened so far, so it can judge what you do against that goal rather \
            than recent screens alone. The model writes it, and once it is forgotten Athina \
            starts a fresh one. Earlier versions stay on this Mac until they are reset here, \
            age out, or are cleared with everything else Athina keeps in \
            \(SettingsPane.privacy.link("Privacy settings")).
            """
        )
        .settingsPaneLinks()
      }
    )
  }
}

/// Reset Understanding, in Settings and in the debug panel.
///
/// It forgets every revision at once and nothing brings them back, so it asks
/// first.
struct ResetUnderstandingButton: View {
  @Environment(AppState.self)
  private var state

  @State private var confirming = false
  @State private var resetting = false

  var body: some View {
    Button("Reset Understanding…", role: .destructive) {
      confirming = true
    }
    .accessibilityIdentifier("understanding.reset")
    .disabled(state.mentorStatus.understanding == nil || resetting)
    // Resetting is what the person just chose, so the confirming button
    // is the plain default and Cancel stays available, as for Delete Everything.
    .confirmationDialog(
      "Reset the understanding?",
      isPresented: $confirming,
      titleVisibility: .visible,
      actions: {
        Button("Reset Understanding") {
          resetting = true
          Task {
            await state.resetUnderstanding()
            resetting = false
          }
        }
        Button("Cancel", role: .cancel) {}
      },
      message: {
        Text(
          """
          Athina forgets the goals, history, and concerns it has worked out, and starts a new \
          understanding from what you do next. You can't undo this action.
          """
        )
      }
    )
  }
}
