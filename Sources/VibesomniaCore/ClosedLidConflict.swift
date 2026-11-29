// Copyright © 2026 Angelo De Leon. SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Unprivileged, user-owned note that a closed-lid acquisition was attempted in a
/// given boot. `/private/var/run` (and the guard record in it) is cleared at boot,
/// while macOS keeps `SleepDisabled` across restarts, so this is the only evidence
/// left when a session is interrupted by a restart or power loss. It is never used
/// to change power state.
public struct ClosedLidSessionMarker: Codable, Sendable, Equatable {
    public var nonce: String
    public var bootSession: String
    public var startedAt: Date
    public init(nonce: String, bootSession: String, startedAt: Date = Date()) {
        self.nonce = nonce; self.bootSession = bootSession; self.startedAt = startedAt
    }
    public static let filename = "lid-session.json"
}

/// Why closed-lid mode cannot start. Classification only reports evidence; it never
/// adopts, resets or interferes with an override that Vibesomnia does not own.
public enum ClosedLidConflict: Equatable, Sendable {
    /// Nothing blocks acquisition from normal state.
    case clear
    /// This user's guard record remains but its worker is gone.
    case ownRecoveryNeeded
    /// The root-owned lock directory exists without a readable record.
    case incompleteRecord
    /// A guard record with a live worker exists (another session or app copy).
    case anotherGuardActive
    /// A guard record belongs to another user account.
    case otherUserGuard
    /// `SleepDisabled=1`, no guard record, and this app's last acquisition began in
    /// an earlier boot without a confirmed stop.
    case interruptedByRestart
    /// `SleepDisabled=1` and nothing shows who set it.
    case unownedOverride

    public static func classify(sleepDisabled: Bool, lockExists: Bool, recordUID: UInt32?,
                                recordWorkerAlive: Bool, currentUID: UInt32,
                                marker: ClosedLidSessionMarker?, currentBootSession: String?) -> ClosedLidConflict {
        if lockExists {
            guard let recordUID else { return .incompleteRecord }
            if recordUID != currentUID { return .otherUserGuard }
            return recordWorkerAlive ? .anotherGuardActive : .ownRecoveryNeeded
        }
        guard sleepDisabled else { return .clear }
        if let marker, let currentBootSession, !marker.bootSession.isEmpty,
           marker.bootSession != currentBootSession {
            return .interruptedByRestart
        }
        return .unownedOverride
    }

    static let manualRestore = "To restore normal sleep yourself, open the lid and run “sudo pmset -a disablesleep 0” in Terminal, then try again."

    public func message(otherRunningCopies: Int = 0) -> String {
        let base: String
        switch self {
        case .clear:
            return ""
        case .ownRecoveryNeeded:
            base = "A previous Vibesomnia closed-lid session stopped without finishing cleanup. Use Recover session on the dashboard to restore normal sleep with administrator approval."
        case .incompleteRecord:
            base = "A Vibesomnia closed-lid guard folder exists without a readable record. Use Recover session on the dashboard. If recovery refuses because system sleep is still disabled, open the lid, run “sudo pmset -a disablesleep 0” in Terminal, then use Recover session again."
        case .anotherGuardActive:
            base = "Another Vibesomnia closed-lid guard is still running, possibly from another copy of the app. End that session or quit the other copy, then try again."
        case .otherUserGuard:
            base = "A closed-lid session from another user account on this Mac is active. End it from that account."
        case .interruptedByRestart:
            base = "System sleep is still disabled, most likely left over from Vibesomnia's last closed-lid session, which was still running when the Mac restarted or lost power. macOS keeps this setting across restarts, and Vibesomnia won't change it on its own. " + Self.manualRestore
        case .unownedOverride:
            base = "System sleep is already disabled, and Vibesomnia has no record of turning it on. Another power utility, a manual pmset setting, or an interrupted session from an older Vibesomnia build may own it. Vibesomnia won't change it. End the other tool's session if one is running. " + Self.manualRestore
        }
        guard otherRunningCopies > 0 else { return base }
        let copies = otherRunningCopies == 1 ? "Another copy of Vibesomnia is" : "\(otherRunningCopies) other copies of Vibesomnia are"
        return base + " \(copies) also running; quit copies you don't use."
    }
}
