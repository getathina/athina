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
  }

  @ObservableState
  struct State: Equatable {
    var toast = ToastFeature.State()
    var talkBack = TalkBackFeature.State()
  }

  enum Action {
    case toast(ToastFeature.Action)
    case talkBack(TalkBackFeature.Action)
  }

  let parent: HostedParent<Delegate>

  var body: some ReducerOf<Self> {
    Scope(\.toast, action: \.toast) {
      ToastFeature()
    }
    Scope(\.talkBack, action: \.talkBack) {
      TalkBackFeature()
    }
    Reduce { _, action in
      switch action {
      case .toast(.delegate(let delegate)):
        return parent.forward(.toast(delegate))
      case .talkBack(.delegate(let delegate)):
        return parent.forward(.talkBack(delegate))
      case .toast, .talkBack:
        return .none
      }
    }
  }
}
