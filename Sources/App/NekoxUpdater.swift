import Foundation
import Sparkle

/// Has Sparkle look for a new Nekox, load it and put it in the place of this one, without any of its windows. Sparkle itself never
/// looks and never loads: that is up to `Updates` and the user.
@MainActor
final class NekoxUpdater: NSObject, AppUpdating {
    private(set) var phase = AppUpdatePhase.idle { didSet { if phase != oldValue { onChange() } } }
    var onChange: () -> Void = {}
    let version: String
    let build: String

    private let bundle: Bundle
    private lazy var updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: self, delegate: self)
    private var hasStarted = false
    private var asked: CheckedContinuation<AppRelease?, any Error>?
    /// The user has clicked while it was still looking.
    private var isWanted = false
    private var found: AppRelease?
    private var expected: UInt64 = 0
    private var loaded: UInt64 = 0
    private var answer: ((SPUUserUpdateChoice) -> Void)?
    private var quitAgain: (() -> Void)?

    init(bundle: Bundle = .main) {
        self.bundle = bundle
        version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }

    /// Xcode gives every build the number 1. Only `release.sh` counts.
    var canUpdate: Bool { (Int(build) ?? 0) > 1 }

    private func begin() throws {
        guard !hasStarted else { return }
        updater.automaticallyChecksForUpdates = false
        updater.automaticallyDownloadsUpdates = false
        updater.sendsSystemProfile = false
        try updater.start()
        hasStarted = true
    }

    func newest() async throws -> AppRelease? {
        try begin()
        // While one is being installed there is nothing to look for.
        guard asked == nil, !updater.sessionInProgress else { return found }
        found = nil
        return try await withCheckedThrowingContinuation {
            asked = $0
            updater.checkForUpdateInformation()
        }
    }

    func install() {
        do { try begin() } catch {
            phase = .failed(Self.failure(error))
            return
        }
        guard asked == nil else {
            isWanted = true
            phase = .downloading(0)
            return
        }
        guard !updater.sessionInProgress else { return }
        phase = .downloading(0)
        updater.checkForUpdates()
    }

    func reopen() {
        if let answer {
            self.answer = nil
            answer(.install)
        } else {
            quitAgain?()
        }
    }

    static func failure(_ error: any Error) -> UpdateFailure {
        var next: NSError? = error as NSError
        var reason = UpdateFailure.Reason.other
        while let error = next {
            switch (error.domain, error.code) {
            case (SUSparkleErrorDomain, Int(SUError.signatureError.rawValue)), (SUSparkleErrorDomain, Int(SUError.validationError.rawValue)): reason = .signature
            case (SUSparkleErrorDomain, Int(SUError.downloadError.rawValue)), (NSURLErrorDomain, _): if reason == .other { reason = .network }
            case (NSPOSIXErrorDomain, Int(ENOSPC)), (NSCocoaErrorDomain, CocoaError.fileWriteOutOfSpace.rawValue): reason = .noSpace
            case (NSPOSIXErrorDomain, Int(EACCES)), (NSCocoaErrorDomain, CocoaError.fileWriteNoPermission.rawValue),
                 (SUSparkleErrorDomain, Int(SUError.installationCanceledError.rawValue)),
                 (SUSparkleErrorDomain, Int(SUError.installationWriteNoPermissionError.rawValue)): reason = .noPermission
            default: break
            }
            next = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return UpdateFailure(reason, detail: error.localizedDescription)
    }
}

extension NekoxUpdater: SPUUpdaterDelegate {
    /// Not that of the settings of the user, which Sparkle would take first.
    func feedURLString(for _: SPUUpdater) -> String? { bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String }

    func updater(_: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        found = AppRelease(version: item.displayVersionString, build: item.versionString)
    }

    func updater(_: SPUUpdater, didFinishUpdateCycleFor _: SPUUpdateCheck, error: (any Error)?) {
        guard let asked else { return }
        self.asked = nil
        let error = error as NSError?
        let isNothingNew = error?.domain == SUSparkleErrorDomain && error?.code == Int(SUError.noUpdateError.rawValue)
        if let error, !isNothingNew, found == nil { asked.resume(throwing: error) } else {
            // It can be tried again, and a newer version may do better.
            if case .failed = phase { phase = .idle }
            asked.resume(returning: found)
        }
        guard isWanted else { return }
        isWanted = false
        Task {
            // Sparkle takes nothing new before it has put this one away.
            for _ in 0 ..< 100 where updater.sessionInProgress { try? await Task.sleep(for: .milliseconds(50)) }
            phase = .idle
            install()
        }
    }

    /// Both lists have the same key, so one could be in the place of the other. A package for the other processor may not even start.
    static func isForThisMac(_ package: String) -> Bool {
        #if arch(arm64)
            !package.hasSuffix("-x86_64.dmg")
        #else
            !package.hasSuffix("-arm64.dmg")
        #endif
    }
}

extension NekoxUpdater: SPUUserDriver {
    func show(_: SPUUpdatePermissionRequest) async -> SUUpdatePermissionResponse {
        SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false)
    }

    func showUserInitiatedUpdateCheck(cancellation _: @escaping () -> Void) {}

    /// The user has clicked already.
    func showUpdateFound(with item: SUAppcastItem, state _: SPUUserUpdateState) async -> SPUUserUpdateChoice {
        guard !item.isInformationOnlyUpdate, let package = item.fileURL?.lastPathComponent, Self.isForThisMac(package) else {
            phase = .failed(UpdateFailure(.other, detail: item.fileURL?.lastPathComponent ?? ""))
            return .dismiss
        }
        return .install
    }

    func showUpdateReleaseNotes(with _: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_: any Error) {}

    func showUpdateNotFoundWithError(_: any Error, acknowledgement: @escaping () -> Void) {
        phase = .idle
        acknowledgement()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        phase = .failed(Self.failure(error))
        acknowledgement()
    }

    func showDownloadInitiated(cancellation _: @escaping () -> Void) {
        (expected, loaded) = (0, 0)
        phase = .downloading(0)
    }

    func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) { expected = length }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        loaded += length
        guard expected > 0 else { return }
        // Every hundredth part is enough.
        phase = .downloading((min(1, Double(loaded) / Double(expected)) * 100).rounded(.down) / 100)
    }

    func showDownloadDidStartExtractingUpdate() { phase = .installing }
    func showExtractionReceivedProgress(_: Double) {}

    /// Local terminals end with Nekox, so it is the user who says when. If they quit before that, the new version is there next time.
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        answer = reply
        phase = .ready
    }

    /// A document that is not saved can keep Nekox from quitting. Then the button works once more.
    func showInstallingUpdate(withApplicationTerminated isDone: Bool, retryTerminatingApplication: @escaping () -> Void) {
        quitAgain = isDone ? nil : retryTerminatingApplication
    }

    func showUpdateInstalledAndRelaunched(_: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }

    func dismissUpdateInstallation() {
        (answer, quitAgain) = (nil, nil)
        if case .failed = phase { return }
        phase = .idle
    }
}
