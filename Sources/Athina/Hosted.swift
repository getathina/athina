import AthinaFeatures
import ComposableArchitecture

/// The features' parent while `AppState` is still the app's root.
///
/// It scopes each ported feature and forwards what a feature delegates to
/// `AppState`, which calls the actors and changes the settings, so no feature
/// does, as the send that brought it returns (`HostedParent`). The root store
/// replaces it.
@Reducer
struct Hosted {
  /// What the features delegate to `AppState`.
  enum Delegate: Sendable {
    case toast(ToastFeature.Action.Delegate)
    case talkBack(TalkBackFeature.Action.Delegate)
    case callout(CalloutFeature.Action.Delegate)
  }

  @ObservableState
  struct State: Equatable {
    var toast: ToastFeature.State
    var talkBack = TalkBackFeature.State()
    var callout: CalloutFeature.State

    /// Creates the features' state, talk-back and the callout reading the
    /// toast's suggestion.
    init(
      toast: ToastFeature.State = ToastFeature.State(),
      callout: CalloutFeature.State = CalloutFeature.State()
    ) {
      self.toast = toast
      self.callout = callout
      talkBack.toastSuggestionID = toast.suggestion?.id
      self.callout.toastSuggestionID = toast.suggestion?.id
      self.callout.toastRegion = toast.suggestion?.region
    }
  }

  enum Action {
    case toast(ToastFeature.Action)
    case talkBack(TalkBackFeature.Action)
    case callout(CalloutFeature.Action)
  }

  let parent: HostedParent<Delegate>

  var body: some ReducerOf<Self> {
    Scope(\.toast, action: \.toast) {
      ToastFeature()
    }
    // Talk-back and the callout hear of the toast's suggestion as the toast
    // changes it, before the send that changed it returns.
    .onChange(of: \.toast.suggestion?.id) { _, state in
      .merge(
        .send(.talkBack(.toastChanged(suggestionID: state.toast.suggestion?.id))),
        .send(.callout(.toastChanged(state.toast.suggestion)))
      )
    }
    Scope(\.talkBack, action: \.talkBack) {
      TalkBackFeature()
    }
    Scope(\.callout, action: \.callout) {
      CalloutFeature()
    }
    Reduce { _, action in
      switch action {
      case .toast(.delegate(let delegate)):
        return parent.forward(.toast(delegate))
      case .talkBack(.delegate(let delegate)):
        return parent.forward(.talkBack(delegate))
      case .callout(.delegate(let delegate)):
        return parent.forward(.callout(delegate))
      case .toast, .talkBack, .callout:
        return .none
      }
    }
  }
}
