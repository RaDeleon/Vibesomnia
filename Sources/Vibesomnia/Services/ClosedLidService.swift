// Copyright © 2026 Angelo De Leon. SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Foundation
import Darwin
import VibeSystem
import VibesomniaCore

@MainActor
final class ClosedLidService {
    private let transport: ControlTransport
    private var nonce: String?
    private var sequence: UInt64 = 0
    private var stopping = false
    var ownsSession: Bool { nonce != nil }
    var record: GuardRecord? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: GuardRecord.path)) else { return nil }
        return try? JSONDecoder().decode(GuardRecord.self, from: data)
    }
    var needsRecovery: Bool {
        guard let record else { return FileManager.default.fileExists(atPath: GuardRecord.directory) }
        guard record.uid == getuid() else { return false }
        return !workerAlive(record)
    }
    private var helper: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/VibesomniaPowerGuard") }
    init(transport: ControlTransport) { self.transport = transport }
    private func leaseURL(_ nonce: String) -> URL { transport.root.appendingPathComponent("lid-\(nonce).lease") }
    private var markerURL: URL { transport.root.appendingPathComponent(ClosedLidSessionMarker.filename) }
    private var marker: ClosedLidSessionMarker? { try? transport.read(ClosedLidSessionMarker.self, from: markerURL) }
    private func workerAlive(_ record: GuardRecord) -> Bool {
        kill(record.workerPID, 0) == 0 || errno == EPERM
    }

    func start() async throws {
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { throw VibeError.message("The bundled closed-lid guard is missing. Rebuild Vibesomnia.") }
        let flag = try await ProcessRunner.run(helper.path, ["--check"])
        let conflict = observeConflict(sleepDisabled: flag != "normal")
        guard conflict == .clear else {
            throw VibeError.message(conflict.message(otherRunningCopies: otherRunningCopies()))
        }
        let token = UUID().uuidString
        nonce = token; sequence = 1; stopping = false
        // Written from verified normal state only, so a later boot can tell an
        // interrupted Vibesomnia session apart from an override with no known owner.
        if let boot = Self.bootSession() {
            try? transport.write(ClosedLidSessionMarker(nonce: token, bootSession: boot), to: markerURL)
        }
        try transport.write(ClosedLidLease(nonce: token, sequence: sequence), to: leaseURL(token))
        let args = ["--launch", String(getuid()), String(getpid()), String(vibe_process_stamp(getpid(), nil)), token]
        do {
            let response = try await authorize(args)
            guard response == "active", record?.nonce == token, record?.active == true else {
                throw VibeError.message("Closed-lid guard did not confirm activation.")
            }
            _ = try await heartbeat()
        } catch {
            // A delayed authorization reply cannot leave an unleased override alive.
            try? transport.write(ClosedLidLease(nonce: token, sequence: sequence, stop: true), to: leaseURL(token))
            nonce = nil
            await clearMarkerIfRestored(token)
            throw error
        }
    }

    /// A live worker alone is not evidence that macOS still prevents lid sleep.
    /// Returns false if an overlapping stop superseded this observation.
    func heartbeat() async throws -> Bool {
        guard let token = nonce, !stopping else { return false }
        let flag = try await ProcessRunner.run(helper.path, ["--check"])
        guard nonce == token, !stopping else { return false }
        let current = record
        try ClosedLidHealth.validate(powerCheck: flag, record: current, nonce: token,
                                     workerAlive: current.map(workerAlive) ?? false)
        sequence += 1
        try transport.write(ClosedLidLease(nonce: token, sequence: sequence), to: leaseURL(token))
        return true
    }

    func stop() async throws {
        guard let token = nonce else { return }
        stopping = true
        try transport.write(ClosedLidLease(nonce: token, sequence: sequence, stop: true), to: leaseURL(token))
        for _ in 0..<40 {
            if record?.nonce != token {
                nonce = nil
                try? FileManager.default.removeItem(at: leaseURL(token))
                await clearMarkerIfRestored(token)
                return
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        // Keep ownership for retry/recovery, without renewing the stopping lease.
        throw VibeError.message("Sleep restoration is not confirmed. Wait for the guard lease to expire, then use Recover if needed.")
    }

    func recover() async throws {
        guard needsRecovery else { throw VibeError.message("No stopped Vibesomnia power guard needs recovery.") }
        _ = try await authorize(["--recover", String(getuid())])
    }

    /// Evidence for the start refusal message. Read-only; never changes power state.
    private func observeConflict(sleepDisabled: Bool) -> ClosedLidConflict {
        let current = record
        return ClosedLidConflict.classify(
            sleepDisabled: sleepDisabled,
            lockExists: FileManager.default.fileExists(atPath: GuardRecord.directory),
            recordUID: current?.uid, recordWorkerAlive: current.map(workerAlive) ?? false,
            currentUID: getuid(), marker: marker, currentBootSession: Self.bootSession())
    }

    /// Drop the marker only once macOS confirms normal sleep and no guard state remains.
    private func clearMarkerIfRestored(_ token: String) async {
        guard marker?.nonce == token, record == nil,
              !FileManager.default.fileExists(atPath: GuardRecord.directory),
              (try? await ProcessRunner.run(helper.path, ["--check"])) == "normal" else { return }
        try? FileManager.default.removeItem(at: markerURL)
    }

    /// Other running Vibesomnia processes, such as an older preview copy. Context
    /// for the user only; their presence does not show that they own an override.
    private func otherRunningCopies() -> Int {
        guard let id = Bundle.main.bundleIdentifier else { return 0 }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .filter { $0.processIdentifier != getpid() }.count
    }

    /// Changes on every boot; `/private/var/run` is cleared at the same point.
    static func bootSession() -> String? {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
        let value = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return value.isEmpty ? nil : value
    }

    private func authorize(_ arguments: [String]) async throws -> String {
        // Shell arguments are quoted individually; the elevated helper accepts only fixed operations.
        let command = ([helper.path] + arguments).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        let literal = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return try await ProcessRunner.appleScript("do shell script \"\(literal)\" with administrator privileges")
    }
}
