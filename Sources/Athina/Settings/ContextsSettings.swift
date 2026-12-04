import AthinaCore
import SwiftUI

/// The kinds of work the user wants mentoring in, and the switch that makes
/// them a hard boundary, as a section of the Little Owl pane.
///
/// The editor works on a local copy and commits on save, because
/// `MentorSettings.validated()` runs on each change and would trim and drop
/// values while they are still being typed. It also refuses exactly what
/// `ContextRules.normalized` would drop - a name past the cap, or one another
/// context already uses - so saved work never disappears silently.
struct MentorshipContextsSection: View {
  @Environment(AppState.self)
  private var state

  @Environment(\.undoManager)
  private var undoManager

  @State private var editing: MentorshipContext?
  @State private var removals = RemovalUndo<MentorshipContext>()

  private var contexts: [MentorshipContext] { state.settings.mentor.contexts }
  private var enforcing: Bool { state.settings.mentor.onlyMentorInsideContexts }
  private var atCap: Bool { contexts.count >= ContextRules.maxContexts }

  var body: some View {
    @Bindable var state = state
    Section(
      content: {
        Toggle(isOn: $state.settings.mentor.onlyMentorInsideContexts) {
          Text("Use Little Owl only inside these contexts")
          Text(
            """
            Athina stays silent unless it can place what you are doing in one of the \
            contexts below.
            """
          )
        }
        if enforcing, contexts.isEmpty {
          StatusLabel(
            "No context is declared, so Little Owl stays quiet everywhere. Add a context, or turn this off.",
            kind: .warning
          )
        }
        if contexts.isEmpty {
          Text("None yet. Add a context to say where you want Little Owl's help.")
            .foregroundStyle(.secondary)
        } else {
          ForEach(contexts) { context in
            ContextRow(
              context: context,
              onEdit: { editing = context },
              onRemove: {
                guard let index = contexts.firstIndex(where: { $0.id == context.id }) else {
                  return
                }
                removals.remove(
                  at: index,
                  named: context.name,
                  from: $state.settings.mentor.contexts,
                  clock: state.clock,
                  undoManager: undoManager
                )
              }
            )
          }
        }
        UndoRemovalRow(
          undo: removals,
          list: $state.settings.mentor.contexts,
          identifier: "contexts.undoRemove"
        )
        LabeledContent(
          content: {
            Button("Add Context…") {
              editing = MentorshipContext(name: "")
            }
            .disabled(atCap)
            .accessibilityIdentifier("contexts.addContext")
          },
          label: {
            if atCap {
              Text("That is all \(ContextRules.maxContexts) contexts. Remove one to add another.")
                .foregroundStyle(.secondary)
            }
          }
        )
      },
      header: {
        Text("Contexts")
      },
      footer: {
        // The link opens the Privacy pane in place rather than describing where it is.
        Text(
          settingsMarkdown:
            """
            Each moment is placed in one of your contexts as part of the quick look Athina \
            already takes, at no extra cost. To keep an app from being looked at at all, \
            exclude it in \(SettingsPane.privacy.link("Privacy settings")).
            """
        )
        .settingsPaneLinks()
      }
    )
    .sheet(item: $editing) { context in
      ContextEditor(context: context, existing: contexts) { edited in
        commit(edited)
      }
    }
  }

  private func commit(_ edited: MentorshipContext) {
    var all = state.settings.mentor.contexts
    if let index = all.firstIndex(where: { $0.id == edited.id }) {
      all[index] = edited
    } else {
      all.append(edited)
    }
    state.settings.mentor.contexts = all
  }
}

/// One declared context: its name and what it covers, with Edit and Remove.
private struct ContextRow: View {
  let context: MentorshipContext
  let onEdit: () -> Void
  let onRemove: () -> Void

  var body: some View {
    LabeledContent(
      content: {
        HStack(spacing: 8) {
          Button("Edit…", action: onEdit)
            .accessibilityLabel("Edit \(context.name)")
          RemoveButton(itemName: context.name, action: onRemove)
        }
      },
      label: {
        Label(
          title: {
            Text(context.name)
            if !context.detail.isEmpty {
              Text(context.detail)
            }
          },
          icon: {
            // In the column the pane's other list icons take (the kind tile
            // in Never for This, an excluded app's icon), so the rows' words
            // share one edge.
            Image(systemName: "target")
              .foregroundStyle(.tint)
              .frame(width: 20, height: 20)
              .accessibilityHidden(true)
          }
        )
      }
    )
  }
}

// MARK: - Context editor

/// Edits one context on a local copy: the sheet's Save is what writes it back.
///
/// A context is new when the declared list does not hold its id yet, so the
/// sheet's copy comes from the same data it validates against rather than a
/// flag set beside the presented item.
struct ContextEditor: View {
  @Environment(\.dismiss)
  private var dismiss

  @State private var draft: MentorshipContext
  private let existing: [MentorshipContext]
  private let onSave: (MentorshipContext) -> Void

  init(
    context: MentorshipContext,
    existing: [MentorshipContext],
    onSave: @escaping (MentorshipContext) -> Void
  ) {
    _draft = State(initialValue: context)
    self.existing = existing
    self.onSave = onSave
  }

  private var isNew: Bool { !existing.contains { $0.id == draft.id } }

  private var trimmedName: String {
    draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var isDuplicate: Bool {
    ContextRules.isDuplicateName(draft.name, in: existing, excluding: draft.id)
  }

  private var duplicateWarning: String {
    "Another context is already called “\(trimmedName)”. Choose a different name."
  }

  private var nameAtLimit: Bool { trimmedName.count >= MentorshipContext.maxNameLength }

  private var detailAtLimit: Bool {
    draft.detail.trimmingCharacters(in: .whitespacesAndNewlines).count
      >= MentorshipContext.maxDetailLength
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Form {
        Section(
          content: {
            TextField("Name", text: $draft.name, prompt: Text("building web apps"))
              .accessibilityIdentifier("contextEditor.name")
              .onSubmit(save)
              .onChange(of: draft.name) { _, typed in
                draft.name = ContextRules.capped(typed, to: MentorshipContext.maxNameLength)
              }
              // The warning appears beside the field as the name is typed;
              // VoiceOver hears it then too.
              .onChange(of: isDuplicate) { _, duplicate in
                if duplicate { Announce.post(duplicateWarning) }
              }
            if isDuplicate {
              StatusLabel(duplicateWarning, kind: .warning)
            } else if nameAtLimit {
              Text("A name can be at most \(MentorshipContext.maxNameLength) characters.")
                .foregroundStyle(.secondary)
            }
            // Its lines wrap, so they keep to the leading edge. A form sets a
            // titled field's text at the trailing edge whatever it is told,
            // so the title is the row's label and the field draws none.
            LabeledContent("What it covers") {
              TextField(
                "What it covers",
                text: $draft.detail,
                prompt: Text(
                  "Optional. React and TypeScript work in the editor and the browser."
                ),
                axis: .vertical
              )
              .labelsHidden()
              .lineLimit(2...4)
              .multilineTextAlignment(.leading)
              .onChange(of: draft.detail) { _, typed in
                draft.detail = ContextRules.capped(typed, to: MentorshipContext.maxDetailLength)
              }
            }
            if detailAtLimit {
              Text("A description can be at most \(MentorshipContext.maxDetailLength) characters.")
                .foregroundStyle(.secondary)
            }
          },
          header: {
            Text(isNew ? "New Context" : "Edit Context")
              .font(.headline)
              .foregroundStyle(.primary)
          },
          footer: {
            Text(
              """
              A short name in your own words, and optionally a sentence saying what counts. \
              Both are sent with each quick look at your screen, and this name comes back when \
              it places you here.
              """
            )
          }
        )
      }
      .formStyle(.grouped)
      .scrollDisabled(true)
      .fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("contextEditor.cancel")
        Button(isNew ? "Add" : "Save", action: save)
          .keyboardShortcut(.defaultAction)
          .disabled(trimmedName.isEmpty || isDuplicate)
      }
      .padding([.horizontal, .bottom], 20)
    }
    .frame(width: 520)
  }

  private func save() {
    guard !trimmedName.isEmpty, !isDuplicate else { return }
    var edited = draft
    edited.name = trimmedName
    edited.detail = draft.detail.trimmingCharacters(in: .whitespacesAndNewlines)
    onSave(edited)
    dismiss()
  }
}
