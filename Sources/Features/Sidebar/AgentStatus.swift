import AppKit
import SwiftUI

/// What there is to see of an agent. The one place for the sidebar, the tabs, the menu, the lists and the graph.
///
/// On its icon: a ring while it works, and no color while it has nothing to do. A cat comes only when there is something for the user.
/// None of it moves. Whatever moves in a window, however small, makes macOS put the whole screen together again for every frame.
public enum AgentStatus: Equatable, Sendable, CaseIterable {
    case running, waiting, done, failed, idle

    init(_ state: AgentState, unreadDone: Bool = false, hasFailed: Bool = false) {
        self = switch state {
        case _ where hasFailed: .failed
        case .waiting: .waiting
        case .running: .running
        case .done: .done
        case .idle: unreadDone ? .done : .idle
        }
    }

    /// Nil for a terminal, which has no state and looks as it always does.
    init?(_ item: AgentItem) {
        guard item.provider.isAgent else { return nil }
        self.init(item.state, unreadDone: item.unreadDone, hasFailed: item.hasFailed)
    }

    var hasCat: Bool { self == .waiting || self == .done || self == .failed }

    @MainActor var title: String {
        switch self {
        case .waiting: AgentState.waiting.title
        case .running: AgentState.running.title
        case .done: AgentState.done.title
        case .failed: L10n.s("失败", "Failed")
        case .idle: AgentState.idle.title
        }
    }
}

extension NekoxThemePalette {
    func color(of status: AgentStatus) -> ThemeColorHex {
        switch status {
        case .waiting: color(of: AgentState.waiting)
        case .running: color(of: AgentState.running)
        case .done: color(of: AgentState.done)
        case .failed: readable(stateWaiting)
        case .idle: color(of: AgentState.idle)
        }
    }
}

extension SidebarIconKind {
    /// Nil for what is no agent.
    var agentName: String? { AxonHistoryProvider(rawValue: rawValue)?.displayName }

    /// Which agent it is and what it does, for a hint and for VoiceOver. Empty for a terminal.
    @MainActor func label(_ status: AgentStatus?) -> String {
        [agentName, status?.title].compactMap(\.self).joined(separator: L10n.s("，", ", "))
    }
}

/// The icon of an agent with what it does, on the ground that `content` draws around it.
struct AgentStatusRing: ViewModifier {
    let status: AgentStatus?
    let palette: NekoxThemePalette
    let cornerRadius: CGFloat
    /// An agent without a window has an outline of dashes.
    var isWorker = false

    func body(content: Content) -> some View {
        content.overlay {
            if status == .running {
                RoundedRectangle(cornerRadius: cornerRadius + 1.5, style: .continuous)
                    .strokeBorder(palette.color(of: .running as AgentStatus).swiftUIColor, style: StrokeStyle(lineWidth: 1.6, dash: isWorker ? [3, 2.2] : []))
                    .padding(-1.5)
            }
        }
    }
}

extension View {
    func ring(of status: AgentStatus?, _ palette: NekoxThemePalette, cornerRadius: CGFloat, isWorker: Bool = false) -> some View {
        modifier(AgentStatusRing(status: status, palette: palette, cornerRadius: cornerRadius, isWorker: isWorker))
    }
}

/// The head of a cat: with a red dot while the agent waits, glad when it is done, with its ears down when it has failed.
/// Nothing in the other states.
struct AgentStatusCat: View {
    let status: AgentStatus?
    let palette: NekoxThemePalette
    var size: CGFloat = 14

    var body: some View {
        if let status, status.hasCat {
            let fur = (status == .waiting ? palette.textPrimary : palette.color(of: status)).swiftUIColor, dot = palette.color(of: status).swiftUIColor
            Canvas { context, _ in
                // Drawn in a square of 14.
                context.scaleBy(x: size / 14, y: size / 14)
                context.drawLayer { Self.draw(status, fur: fur, in: &$0) }
                if status == .waiting { context.fill(Path(ellipseIn: CGRect(x: 9.4, y: 0.1, width: 4.5, height: 4.5)), with: .color(dot)) }
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
        }
    }

    private static func draw(_ status: AgentStatus, fur: Color, in context: inout GraphicsContext) {
        context.fill(Path(ellipseIn: CGRect(x: 1.3, y: 3.6, width: 11.4, height: 9.7)), with: .color(fur))
        let ear = status == .failed
            ? [CGPoint(x: 5.4, y: 3.8), CGPoint(x: 0.1, y: 3.9), CGPoint(x: -0.1, y: 4.3), CGPoint(x: 1.7, y: 8.2)]
            : [CGPoint(x: 1.5, y: 8), CGPoint(x: 1.7, y: 0.7), CGPoint(x: 2.5, y: 0.5), CGPoint(x: 6.4, y: 4.2)]
        for points in [ear, ear.map { CGPoint(x: 14 - $0.x, y: $0.y) }] {
            context.fill(Path { $0.addLines(points); $0.closeSubpath() }, with: .color(fur))
        }
        // What is below shows through the eyes, and around the dot.
        context.blendMode = .destinationOut
        func hole(_ rect: CGRect) { context.fill(Path(ellipseIn: rect), with: .color(.black)) }
        switch status {
        case .done:
            for x in [4.1, 9.9] {
                let eye = Path {
                    $0.move(to: CGPoint(x: x - 1.45, y: 9.5))
                    $0.addQuadCurve(to: CGPoint(x: x + 1.45, y: 9.5), control: CGPoint(x: x, y: 5.3))
                }
                context.stroke(eye, with: .color(.black), style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
            }
        case .failed: for x in [4.5, 9.5] { hole(CGRect(x: x - 0.8, y: 8, width: 1.6, height: 1.6)) }
        default: for x in [4.5, 9.5] { hole(CGRect(x: x - 1.25, y: 6.7, width: 2.5, height: 3.1)) }
        }
        if status == .waiting { hole(CGRect(x: 8.3, y: -0.9, width: 6.6, height: 6.6)) }
    }
}
