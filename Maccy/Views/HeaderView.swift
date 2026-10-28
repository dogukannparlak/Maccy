import Defaults
import SwiftUI

struct HeaderView: View {
  @State private var appState = AppState.shared

  let controller: SlideoutController
  @FocusState.Binding var searchFocused: Bool

  var previewPlacement: SlideoutPlacement {
    return controller.placement
  }

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      HStack(alignment: .center, spacing: 0) {
        ListHeaderView(
          searchFocused: $searchFocused,
          searchQuery: $appState.history.searchQuery
        )
        .padding(.leading, Popup.horizontalPadding)

        SearchFilterMenu(query: $appState.history.searchQuery)
          .padding(.horizontal, Popup.horizontalPadding)

        ToolbarButton {
          controller.togglePreview()
        } label: {
          Image(
            systemName: previewPlacement == .right
              ? "sidebar.left" : "sidebar.right"
          )
        }
        .shortcutKeyHelp(
          name: .togglePreview,
          key: controller.state.isOpen ? "ClosePreview" : "OpenPreview",
          tableName: "PreviewItemView",
          replacementKey: "previewKey"
        )
        .padding(.trailing, Popup.horizontalPadding)
      }
      .opacity(appState.searchVisible ? 1 : 0)
      .accessibilityHidden(!appState.searchVisible)
      .layoutPriority(1)
    }
    .padding(.top, Popup.verticalPadding)
    .padding(.horizontal, 10)
    .animation(.default.speed(3), value: appState.navigator.leadSelection)
    .background(.clear)
    .frame(maxHeight: !appState.searchVisible ? 0 : nil, alignment: .top)
    .readHeight(appState, into: \.popup.headerHeight)
  }
}

// Toggles the same "type:" and "app:" words that can be typed into the search
// field, so filtering by keyboard and by mouse stay in sync.
struct SearchFilterMenu: View {
  @Binding var query: String

  @Environment(AppState.self) private var appState

  private var isFiltering: Bool { !Search.filters(in: query).isEmpty }

  var body: some View {
    Menu {
      ForEach(HistoryItem.Kind.allCases, id: \.self) { kind in
        Toggle(kind.description, isOn: binding(for: Search.word(for: kind)))
      }

      let applications = appState.history.applications
      if !applications.isEmpty {
        Divider()

        Section(String(localized: "filter_applications")) {
          ForEach(applications, id: \.self) { application in
            Toggle(application, isOn: binding(for: Search.word(forApplication: application)))
          }
        }
      }

      Divider()

      Button(String(localized: "filter_clear")) {
        query = Search.removingFilters(from: query)
      }
      .disabled(!isFiltering)
    } label: {
      Image(
        systemName: isFiltering
          ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
      )
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .frame(height: 23)
    .excludeFromWindowMovableByBackground()
    .help(Text("filter_menu"))
    .accessibilityLabel(Text("filter_menu"))
  }

  private func binding(for word: String) -> Binding<Bool> {
    return Binding(
      get: { Search.contains(word, in: query) },
      set: { _ in query = Search.toggling(word, in: query) }
    )
  }
}
