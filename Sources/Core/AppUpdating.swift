import Foundation

struct UpdateFailure: Error, Equatable {
    enum Reason: String { case network, signature, noSpace, noPermission, start, interrupted, other }
    var reason: Reason
    /// What went wrong in the words of whoever found it. For the tooltip.
    var detail = ""

    init(_ reason: Reason, detail: String = "") { (self.reason, self.detail) = (reason, detail) }

    @MainActor func text(running version: String) -> String {
        switch reason {
        case .network: L10n.s("下载中断", "Download failed")
        case .signature: L10n.s("签名不对，没有安装", "Wrong signature, not installed")
        case .noSpace: L10n.s("磁盘空间不够", "Not enough disk space")
        case .noPermission: L10n.s("没有写入权限", "No permission to write")
        case .start: L10n.s("没有启动，已退回 \(version)", "Did not start, back to \(version)")
        case .interrupted: L10n.s("更新中断", "Update interrupted")
        case .other: L10n.s("没有更新", "Not updated")
        }
    }
}

/// Nekox itself. Sparkle does the work.
@MainActor
protocol AppUpdating: AnyObject {
    var version: String { get }
    /// Of builds, which count up. Two of them can have the same version.
    var build: String { get }
    /// False in a build that was not made for others: it has no number to compare.
    var canUpdate: Bool { get }
    var phase: AppUpdatePhase { get }
    var onChange: () -> Void { get set }
    func newest() async throws -> AppRelease?
    func install()
    func reopen()
}

struct AppRelease: Equatable, Sendable {
    var version: String
    var build: String
}

enum AppUpdatePhase: Equatable {
    case idle
    case downloading(Double)
    case installing
    case ready
    case failed(UpdateFailure)
}
