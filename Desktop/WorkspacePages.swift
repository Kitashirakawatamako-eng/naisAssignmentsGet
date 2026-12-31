import AppKit
import SwiftUI

/// Keep navigation changes out of the shared account model's update stream.
@MainActor final class DeskNavigation: ObservableObject {
    @Published fileprivate(set) var current: DeskPage = .assignments
    func select(_ page: DeskPage) { current = page }
}

struct WorkspacePages: View {
    let store: AssignmentStore
    @Binding var planning: SemesterSelection
    @ObservedObject private var navigation: DeskNavigation

    init(store: AssignmentStore, planning: Binding<SemesterSelection>) {
        self.store = store
        _planning = planning
        navigation = store.navigation
    }

    var body: some View {
        RetainedPages(selection: navigation.current, revision: navigation.current == .planner ? planning : nil) { page in
            switch page {
            case .assignments: AssignmentWindow(store: store)
            case .timetable: TimetableWindow(store: store)
            case .grades: GPAWindow(store: store)
            case .planner: SemesterPlannerWindow(store: store, selection: $planning)
            }
        }
        .frame(minWidth: navigation.current == .grades ? 960 : 850, maxWidth: .infinity, minHeight: 570, maxHeight: .infinity)
    }
}

/// SwiftUI owns each page. AppKit only switches visibility, so scrolling, text
/// fields and the layout graph survive a round trip. Build a page on first use.
struct RetainedPages<Key: Hashable, Revision: Equatable, Page: View>: NSViewRepresentable {
    let selection: Key
    let revision: Revision
    @ViewBuilder var content: (Key) -> Page
    @Environment(\.deskTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale

    init(selection: Key, revision: Revision, @ViewBuilder content: @escaping (Key) -> Page) {
        self.selection = selection
        self.revision = revision
        self.content = content
    }

    struct Stamp: Equatable {
        let theme: DeskTheme
        let scheme: ColorScheme
        let locale: Locale
        let revision: Revision
    }

    final class Container: NSView {
        var hosts: [Key: (view: NSHostingView<AnyView>, stamp: Stamp)] = [:]
        var visible: NSHostingView<AnyView>?

        override func resizeSubviews(withOldSize oldSize: NSSize) {
            visible?.frame = bounds
        }

        func show(_ key: Key, stamp: Stamp, make: () -> AnyView) {
            let next: NSHostingView<AnyView>
            if let entry = hosts[key] {
                next = entry.view
                if entry.stamp != stamp {
                    next.rootView = make()
                    hosts[key] = (next, stamp)
                }
            } else {
                next = NSHostingView(rootView: make())
                next.sizingOptions = []
                next.wantsLayer = true
                next.frame = bounds
                addSubview(next)
                hosts[key] = (next, stamp)
            }
            guard next !== visible else { return }
            if let visible, let view = window?.firstResponder as? NSView, view.isDescendant(of: visible) {
                window?.makeFirstResponder(nil)
            }
            visible?.isHidden = true
            visible = next
            if next.frame != bounds { next.frame = bounds }
            next.isHidden = false
        }
    }

    func makeNSView(context: Context) -> Container { Container() }

    // Both decks fill the space left by their navigation. Asking Auto Layout
    // for fittingSize recursively measures every retained control, even hidden ones.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Container, context: Context) -> CGSize? {
        let size = proposal.replacingUnspecifiedDimensions(by: .zero)
        return CGSize(width: size.width.isFinite ? size.width : 0, height: size.height.isFinite ? size.height : 0)
    }

    func updateNSView(_ view: Container, context: Context) {
        let stamp = Stamp(theme: theme, scheme: scheme, locale: locale, revision: revision)
        view.show(selection, stamp: stamp) {
            AnyView(content(selection).environment(\.deskTheme, theme)
                .environment(\.locale, locale).environment(\.colorScheme, scheme).tint(theme.primary))
        }
    }
}
