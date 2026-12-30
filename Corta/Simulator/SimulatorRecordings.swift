// Copyright 2026 Noah Qin
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//
// SPDX-License-Identifier: Apache-2.0

import AVFoundation
import CortaIPC
import Darwin
import Foundation
import Observation

/// One native recorder per device. A failed export keeps its original and can
/// be retried by the owner without starting another capture.
@Observable @MainActor
final class SimulatorRecordings {
    static let shared = SimulatorRecordings()

    final class Session {
        let owner: String
        let process = Process()
        let exit = AsyncStream<Void>.makeStream()
        let local: URL
        let remote: String
        var android: (AndroidSDKPaths, String)?
        var androidReady: SuspendingClock.Instant?
        var androidElapsed: Duration?
        var pulled = false
        var stopRequested = false
        var retired = false
        var failure: CortaIPCError?
        var retryID: UUID?
        var destination: URL
        var state = "starting"
        var timer: Task<Void, Never>?
        var completion: ((Result<URL, Error>) -> Void)?

        init(owner: String, destination: URL) throws {
            self.owner = owner
            self.destination = destination
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("corta-video-" + UUID().uuidString)
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            local = folder.appendingPathComponent("capture.mp4")
            // External storage may still be unmounted after sys.boot_completed.
            remote = "/data/local/tmp/corta_" + UUID().uuidString + ".mp4"
        }
    }

    private var sessions: [String: Session] = [:]
    private var saved: [String: (String, URL)] = [:]
    private var quitting = false
    private(set) var managing = Set<String>()
    private var changingDisplays: Set<String> = []
    private var nativeChanges: [String: Task<Void, Never>] = [:]

    func isBusy(_ id: String) -> Bool { sessions[id.simulatorKey] != nil || managing.contains(id.simulatorKey) }

    func state(_ udid: String, owner: String) -> String {
        let udid = udid.simulatorKey
        if managing.contains(udid) { return "busy" }
        guard let entry = sessions[udid] else { return saved[udid]?.0 == owner ? "saved" : "idle" }
        return entry.owner == owner ? entry.state : "busy"
    }

    func output(_ udid: String, owner: String) -> String? {
        let udid = udid.simulatorKey
        guard saved[udid]?.0 == owner else { return nil }
        return saved[udid]?.1.path
    }

    func retryID(_ udid: String, owner: String) -> UUID? {
        guard state(udid, owner: owner) == "failed", let entry = sessions[udid.simulatorKey],
            !entry.process.isRunning else { return nil }
        return entry.retryID
    }

    func cancelRetry(_ udid: String, owner: String, id: UUID) -> Bool {
        // A confirmation can outlive both the capture and a later failed retry.
        // Release just this reservation. Neither recovery copy belongs in cleanup.
        guard retryID(udid, owner: owner) == id else { return false }
        sessions[udid.simulatorKey] = nil
        return true
    }

    func start(
        _ udid: String, owner: String, out: String?, completion: ((Result<URL, Error>) -> Void)? = nil
    ) async throws {
        let udid = udid.simulatorKey
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        let path = out ?? desktop.appendingPathComponent("Corta-\(UUID().uuidString.prefix(12)).mp4").path
        let destination = try SimulatorTempStorage.validateOutputPath(path, fileExtension: "mp4")
        let entry = try reserve(udid, owner: owner, destination: destination)
        do {
            try await launch(entry, udid: udid)
        } catch {
            abandonStartup(entry, id: udid)
            throw error
        }
        let process = entry.process
        saved[udid] = nil
        entry.completion = completion
        try await waitForStartup(entry, udid: udid)
        guard process.isRunning else {
            abandonStartup(entry, id: udid)
            throw CortaIPCError(code: "RECORD_FAILED", message: "Recorder exited during startup.")
        }
        entry.state = "recording"
        entry.timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(170)) } catch { return }
            guard self?.sessions[udid]?.process === process else { return }
            _ = try? await self?.finish(udid, owner: owner)
        }
        if Task.isCancelled || quitting || entry.stopRequested {
            _ = try? await finish(udid, owner: owner)
            throw CancellationError()
        }
    }

    func reserve(_ udid: String, owner: String, destination: URL) throws -> Session {
        let udid = udid.simulatorKey
        try Task.checkCancellation()
        guard !changingDisplays.contains(udid), nativeChanges[udid] == nil else {
            throw CortaIPCError(code: "DEVICE_BUSY", message: "Wait for the display change to finish.")
        }
        guard !quitting, !isBusy(udid), sessions.count < 8 else {
            throw CortaIPCError(code: "RECORD_BUSY", message: "Recording busy or pending retry.")
        }
        // Register before the first suspension so closing a pane or revoking
        // capture during device discovery also cancels this request.
        let entry = try Session(owner: owner, destination: destination)
        sessions[udid] = entry
        return entry
    }

    func abandonStartup(_ entry: Session, id: String) {
        guard sessions[id.simulatorKey] === entry, entry.state == "starting" else { return }
        // A shutdown waiter can still hold this session after removal.
        entry.state = "failed"
        sessions[id.simulatorKey] = nil
        if !FileManager.default.fileExists(atPath: entry.local.path) {
            try? FileManager.default.removeItem(at: entry.local.deletingLastPathComponent())
        }
    }

    private func waitForStartup(_ entry: Session, udid: String) async throws {
        if let (sdk, serial) = entry.android {
            // A pane may disappear during launch. Still wait for a signalable
            // recorder before finalizing it, even if the caller was cancelled.
            let remote = entry.remote
            let ready = Task { try await AndroidRecording.waitForOutput(sdk: sdk, serial: serial, remote: remote) }
            if (try? await ready.value) != nil {
                entry.androidReady = .now
            } else if entry.process.isRunning {
                entry.state = "recording"
                _ = try await finish(udid, owner: entry.owner)
                throw CortaIPCError(code: "RECORD_FAILED", message: "Android recorder did not become ready.")
            }
        } else {
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    private func launch(_ entry: Session, udid: String) async throws {
        entry.android = try await androidTarget(udid)
        let display = try await displayArguments(udid: udid, androidSerial: entry.android?.1)
        try Task.checkCancellation()
        guard !quitting, !entry.stopRequested else { throw CancellationError() }
        try configureRecorder(entry, udid: udid, display: display)
        let signal = entry.exit.continuation
        entry.process.terminationHandler = { [weak self] stopped in
            signal.finish()
            Task { @MainActor [weak self] in
                guard let self, let live = self.sessions[udid], live.process === stopped else { return }
                // An export can time out before the recorder actually exits.
                if live.state == "failed" { self.sessions[udid] = live }
                self.releaseIfRetired(live, id: udid)
                guard live.state == "recording" else { return }
                _ = try? await self.finish(udid, owner: live.owner)
            }
        }
        try entry.process.run()
    }

    private func displayArguments(udid: String, androidSerial: String?) async throws -> [String] {
        guard let serial = androidSerial else {
            return try await SimulatorIntegratedPanel.confirmed(udid: udid).displayArguments
        }
        let id = try await AndroidEmulatorManager.captureDisplayID(udid: udid, serial: serial)
        return id.map { ["--display-id", String($0)] } ?? []
    }

    private func configureRecorder(_ entry: Session, udid: String, display: [String]) throws {
        let process = entry.process
        if let (sdk, serial) = entry.android {
            process.executableURL = URL(fileURLWithPath: sdk.adbPath)
            process.arguments = ["-s", serial, "shell", "screenrecord", "--bit-rate", "8000000"]
                + display + [entry.remote]
            process.environment = sdk.environment
        } else {
            guard let helper = SimulatorAutomation.accessibilityHelper else {
                throw CortaIPCError(code: "RECORD_FAILED", message: "Simulator helper missing.")
            }
            let folder = entry.local.deletingLastPathComponent().lastPathComponent
            process.executableURL = helper
            process.arguments = ["--record-video", udid, String(folder.dropFirst("corta-video-".count))] + display
            process.environment = SimulatorAutomation.helperEnvironment
        }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
    }

    private func androidTarget(_ udid: String) async throws -> (AndroidSDKPaths, String)? {
        var target: (AndroidSDKPaths, String)?
        if AndroidEmulatorManager.isAndroidUDID(udid) {
            guard let sdk = AndroidSDKLocator.locate(),
                  let serial = await AndroidEmulatorManager.resolvedSerial(for: udid)
            else { throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator unavailable.") }
            target = (sdk, serial)
        }
        return target
    }

    func finish(_ udid: String, owner: String, retry: Bool = false, out: String? = nil) async throws -> URL {
        let udid = udid.simulatorKey
        guard let entry = sessions[udid], entry.owner == owner, entry.state == (retry ? "failed" : "recording") else {
            throw CortaIPCError(code: "RECORD_STATE",
                message: "No matching recording in this pane. Check record status.")
        }
        if retry, let out { entry.destination = try SimulatorTempStorage.validateOutputPath(out, fileExtension: "mp4") }
        entry.state = "saving"
        entry.timer?.cancel()
        entry.timer = nil
        do {
            // Once finalization begins it must outlive cancellation of the IPC request.
            let export = Task { try await self.export(entry) }
            try await export.value
            complete(entry, id: udid, failure: nil)
            return entry.destination
        } catch {
            let location = entry.android == nil || entry.pulled ? entry.local.path : entry.remote
            let reason = (error as? CortaIPCError)?.message ?? error.localizedDescription
            let failure = CortaIPCError(code: "RECORD_EXPORT_FAILED", message:
                "Export failed. Retry recording export. Recovery location: \(location). \(reason)")
            complete(entry, id: udid, failure: failure)
            throw failure
        }
    }
}

extension SimulatorRecordings {
    private static func waitForExit(_ signal: AsyncStream<Void>) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { for await _ in signal {} }
            group.addTask { try? await Task.sleep(for: .seconds(10)) }
            await group.next()
            group.cancelAll()
        }
    }

    private func export(_ entry: Session) async throws {
        let process = entry.process
        func adb(_ arguments: [String], timeout: Double) async throws {
            guard let (sdk, serial) = entry.android else { return }
            let result = try await AndroidEmulatorManager.runProcess(
                executable: sdk.adbPath, arguments: ["-s", serial] + arguments,
                environment: sdk.environment, timeoutSeconds: timeout)
            guard result.status == 0 else {
                throw CortaIPCError(code: "ADB_RECORD_FAILED",
                    message: "ADB recording step failed (exit \(result.status)).")
            }
        }
        if process.isRunning {
            if entry.android != nil {
                // The only interpolated value is generated by Session from a UUID.
                // Signal one PID whose argv contains this exact output path.
                let stop = """
                    for pid in $(pidof screenrecord); do
                        if tr '\\000' '\\n' < /proc/$pid/cmdline | grep -Fxq '\(entry.remote)'; then
                            kill -2 "$pid"
                            exit $?
                        fi
                    done
                    exit 1
                    """
                let elapsed = entry.androidReady?.duration(to: .now)
                try await adb(["shell", stop], timeout: 5)
                if entry.androidElapsed == nil { entry.androidElapsed = elapsed }
            } else {
                kill(process.processIdentifier, SIGINT)
            }
            await Self.waitForExit(entry.exit.stream)
            guard !process.isRunning else { throw CocoaError(.fileWriteUnknown) }
        }
        if entry.android != nil, !entry.pulled {
            try await adb(["pull", entry.remote, entry.local.path], timeout: 30)
            entry.pulled = true
        }
        // An unexpected exit gives no evidence for a static tail.
        let elapsed = process.terminationStatus == 0 ? entry.androidElapsed : nil
        try await Self.validateAndPublish(entry.local, to: entry.destination, androidElapsed: elapsed)
        if entry.android != nil {
            try? await adb(["shell", "rm", "-f", entry.remote], timeout: 4)
        }
        try? FileManager.default.removeItem(at: entry.local.deletingLastPathComponent())
    }

    @concurrent nonisolated static func validateAndPublish(
        _ url: URL, to destination: URL, androidElapsed: Duration? = nil
    ) async throws {
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard bytes > 0, bytes <= 1_073_741_824 else { throw CocoaError(.fileReadTooLarge) }
        let asset = AVURLAsset(url: url)
        guard try await asset.load(.isPlayable) else { throw CocoaError(.fileReadCorruptFile) }
        if let androidElapsed {
            let output = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
            defer { try? FileManager.default.removeItem(at: output) }
            if try await AndroidRecording.finalize(asset, elapsed: androidElapsed, to: output) {
                try await validateAndPublish(output, to: destination)
                return
            }
        }
        guard try await asset.load(.duration).seconds > 0,
            try await !asset.loadTracks(withMediaType: .video).isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        try SimulatorTempStorage.publish(Data(contentsOf: url, options: .mappedIfSafe), to: destination)
    }

    func complete(_ entry: Session, id: String, failure: CortaIPCError?) {
        let id = id.simulatorKey
        guard sessions[id] === entry, entry.state == "saving" else { return }
        if let failure {
            entry.state = "failed"
            entry.failure = failure
            entry.retryID = UUID()
            releaseIfRetired(entry, id: id)
            entry.completion?(.failure(failure))
        } else {
            entry.state = "saved"
            saved[id] = (entry.owner, entry.destination)
            sessions[id] = nil
            entry.completion?(.success(entry.destination))
        }
    }

    // Only permanent token removal retires a pane. A temporary revoke,
    // sidebar switch or hidden panel must keep the owner's retry available.
    func retirePane(_ pane: String) {
        for (id, entry) in sessions where entry.owner == pane {
            entry.retired = true
            releaseIfRetired(entry, id: id)
        }
        stopAll(pane: pane)
    }

    private func releaseIfRetired(_ entry: Session, id: String) {
        guard entry.retired, entry.state == "failed", !entry.process.isRunning,
            sessions[id] === entry else { return }
        // Leave the recovery file untouched, including an unpulled Android copy.
        sessions[id] = nil
    }

    func stopAll(pane: String? = nil, includeSidebar: Bool = false) {
        for (id, entry) in sessions {
            if let pane, entry.owner != pane { continue }
            if pane == nil && !includeSidebar && entry.owner.hasPrefix("ui:") { continue }
            if entry.state == "starting" { entry.stopRequested = true }
            guard entry.state == "recording" else { continue }
            Task {
                guard sessions[id] === entry else { return }
                _ = try? await finish(id, owner: entry.owner)
            }
        }
    }

    var hasPending: Bool { sessions.values.contains { $0.state != "failed" } }

    func withDeviceChange(_ id: String, perform: @MainActor () async throws -> Void) async throws {
        let key = id.simulatorKey
        guard managing.insert(key).inserted else {
            throw CortaIPCError(code: "DEVICE_BUSY", message: "Device management already in progress.")
        }
        defer { managing.remove(key) }
        try await finalizeBeforeShutdown(key, retry: false)
        try Task.checkCancellation()
        try await perform()
    }

    func finalizeBeforeShutdown(_ id: String, retry: Bool = true) async throws {
        let id = id.simulatorKey
        guard let session = sessions[id] else { return }
        while session.state == "starting" || session.state == "saving" {
            try await Task.sleep(for: .milliseconds(100))
        }
        if session.state == "failed" {
            guard let failure = session.failure else {
                throw CortaIPCError(code: "RECORD_FAILED", message: "Recorder exited during startup.")
            }
            if !retry || session.retired { throw failure }
        }
        guard sessions[id] === session else { return }
        _ = try await finish(id, owner: session.owner, retry: session.state == "failed")
    }

    func prepareToQuit() async {
        quitting = true
        while hasPending {
            stopAll(includeSidebar: true)
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}

extension SimulatorRecordings {
    /// The UI and IPC can request a change on the same device concurrently.
    /// Claim it before either path suspends to query the current display.
    func beginDisplayChange(_ id: String) throws {
        let id = id.simulatorKey
        guard !isBusy(id) else {
            throw CortaIPCError(code: "RECORD_BUSY", message: "Stop recording before switching panels.")
        }
        guard nativeChanges[id] == nil, changingDisplays.insert(id).inserted else {
            throw CortaIPCError(code: "DEVICE_BUSY", message: "Hinge is moving.")
        }
    }

    func blocksPose(_ id: String) -> Bool {
        isBusy(id) || changingDisplays.contains(id.simulatorKey)
    }

    /// The native control has no public "settled" callback. Protect only
    /// concurrent capture and CLI requests, never block the next native tap.
    func nativeInteraction(_ id: String, recovery: SimulatorPoseRecovery? = nil) {
        let id = id.simulatorKey
        guard !blocksPose(id) else { return }
        nativeChanges[id]?.cancel()
        nativeChanges[id] = Task { [weak self] in
            let deadline = ContinuousClock.now + .milliseconds(1600)
            if let recovery {
                do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
                await recovery.check(udid: id)
            }
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            self?.nativeChanges[id] = nil
        }
    }

    func endDisplayChange(_ id: String) {
        changingDisplays.remove(id.simulatorKey)
    }
}
