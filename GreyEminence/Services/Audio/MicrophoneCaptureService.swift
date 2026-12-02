import AVFoundation
import CoreAudio
import os

/// Captures the microphone with a Core Audio IOProc on the device itself.
///
/// Until v0.56 this used `AVAudioEngine` with `CurrentDevice` set on the input
/// node. That never delivered a buffer from the Logitech C920 webcam mic
/// (16 kHz hardware): after switching device the input node still reported
/// the previous device's 48 kHz format, the tap was installed in it, and the
/// input side of the engine does no rate conversion — so every recording in
/// which Teams used the C920 (2026-10-22 onwards) lost the user's voice.
/// Tapping in the hardware format fixed the format but still failed to start
/// about one time in three; a plain IOProc started 10 of 10 times, first
/// audio inside 0.1 s. Measured 2026-11-06 with scratch harnesses.
///
/// Buffers are mono Float32 at the device's own rate, in ~100 ms chunks, so
/// downstream (writer, ASR, diarization) sees the same shape for every mic.
actor MicrophoneCaptureService {
    private var isCapturing = false
    private var continuation: AsyncStream<TaggedAudioBuffer>.Continuation?

    /// The running device and IOProc. `kAudioObjectUnknown` / nil when torn down.
    private var deviceID: AudioDeviceID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var accumulator: MicChunkAccumulator?
    private var deviceListeners: [MicPropertyListener] = []
    private var defaultDeviceListener: MicPropertyListener?
    private let listenerQueue = DispatchQueue(label: "com.greyeminence.mic.listeners")

    /// Last buffer delivery timestamp, updated from the IOProc on the audio
    /// thread. The watchdog reads this synchronously to detect a stuck
    /// capture without hopping actors per buffer.
    private let lastBufferAt = OSAllocatedUnfairLock<Date?>(initialState: nil)
    /// Buffers handed to the stream; see `SystemAudioCaptureService`.
    private let delivered = OSAllocatedUnfairLock<Int>(initialState: 0)

    nonisolated var deliveredBufferCount: Int {
        delivered.withLock { $0 }
    }

    /// Uptime at which this capture began. Preserved across rebuilds so
    /// buffer timestamps stay on one continuous timeline — a recovery must not
    /// restart segment times at zero.
    private var captureStartUptime: Double = 0
    /// The device the recording asked for (the call app's mic), else nil for
    /// the Settings preference / system default.
    private var requestedDeviceUID: String?
    /// Recovery bookkeeping; reset whenever a capture starts.
    private struct RecoveryState {
        /// Restart attempts since audio last flowed.
        var attempts = 0
        var lastAt: Date = .distantPast
        /// True while running on the system default because the requested
        /// device stopped delivering; see `recoverCapture`.
        var onFallback = false
    }
    private var recovery = RecoveryState()
    /// Fast attempts before the watchdog reports failure to the user. After
    /// that, retries continue every `slowRetryInterval` for the rest of the
    /// recording — a mic that comes back after a minute is still recorded.
    private static let maxRecoveryAttempts = 5
    /// From this attempt on, recovery moves to the system default input when
    /// the requested device keeps failing.
    private static let fallbackFromAttempt = 3
    private static let slowRetryInterval: TimeInterval = 30

    /// When the device was last (re)started; device notifications right
    /// after a start are our own doing and must not trigger a rebuild.
    private var lastDeviceStartAt: Date = .distantPast
    private static let buildSettleWindow: TimeInterval = 3
    /// True between `suspendCapture` and `resumeCapture`, so a device rebuilt
    /// while the recording is paused stays paused.
    private var isSuspended = false

    /// Timestamp of the most recent buffer delivered from the IOProc.
    /// `nil` until the first buffer of this capture arrives.
    nonisolated var lastBufferTimestamp: Date? {
        lastBufferAt.withLock { $0 }
    }

    /// Start capturing microphone audio, returning an AsyncStream of tagged
    /// buffers. If `deviceUID` is nil, falls back to the persisted user
    /// preference (`audio.preferredInputDeviceUID`), then the system default.
    func startCapture(deviceUID: String? = nil) throws -> AsyncStream<TaggedAudioBuffer> {
        guard !isCapturing else {
            throw MicCaptureError.alreadyCapturing
        }

        // Tell the Settings mic-level monitor to release the input device.
        MicCaptureGate.set(true)
        NotificationCenter.default.post(name: .geMicCaptureWillStart, object: nil)
        // Brief yield so observers process the notification before we claim the device.
        Thread.sleep(forTimeInterval: 0.05)

        self.requestedDeviceUID = deviceUID
        self.captureStartUptime = ProcessInfo.processInfo.systemUptime
        self.recovery = RecoveryState()
        self.isSuspended = false
        delivered.withLock { $0 = 0 }
        // A stale timestamp from the previous recording made the watchdog
        // report "no mic buffer for 147733s" and rebuild 5 s into every
        // recording (2026-11-05).
        lastBufferAt.withLock { $0 = nil }

        let stream = AsyncStream<TaggedAudioBuffer> { continuation in
            self.continuation = continuation

            continuation.onTermination = { @Sendable _ in
                Task { await self.stopCapture() }
            }
        }

        do {
            try startDevice(useSystemDefault: false)
        } catch {
            continuation?.finish()
            continuation = nil
            MicCaptureGate.set(false)
            throw error
        }
        self.isCapturing = true

        LogManager.send("Microphone capture started", category: .audio)
        return stream
    }

    // MARK: - Device lifecycle

    /// Resolves the device, creates the IOProc into the *existing*
    /// continuation, and starts it (unless suspended). Shared by
    /// `startCapture`, recovery and device switching so every rebuild is
    /// configured identically.
    private func startDevice(useSystemDefault: Bool) throws {
        let resolvedUID = useSystemDefault
            ? nil
            : (requestedDeviceUID ?? UserDefaults.standard.string(forKey: AudioSessionManager.preferredUIDKey))

        var chosen: AudioDeviceID?
        if let resolvedUID, !resolvedUID.isEmpty {
            chosen = MicDeviceQuery.deviceID(forUID: resolvedUID)
            if chosen != nil {
                LogManager.send("Mic capture using device UID \(resolvedUID)", category: .audio)
            } else {
                LogManager.send("Mic device \(resolvedUID) not available — using the system default input", category: .audio, level: .warning)
            }
        }
        let followsDefault = chosen == nil
        guard let device = chosen ?? MicDeviceQuery.defaultInputDevice() else {
            throw MicCaptureError.noInputDevice
        }
        guard let input = MicDeviceQuery.inputFormat(of: device) else {
            throw MicCaptureError.unsupportedFormat(AudioDeviceInfo.name(of: device) ?? "device \(device)")
        }

        // Name + mute/volume so silent recordings are diagnosable: Yeti's
        // hardware mute or an input volume of 0 deliver zero-amplitude
        // buffers without any other sign of failure.
        let probe = Self.probeInputDevice(device)
        LogManager.send(
            "Mic device: \(probe.name ?? "unknown") · \(Int(input.sampleRate)) Hz \(input.channels)ch · volume \(probe.volumeDescription) · \(probe.muteDescription)",
            category: .audio,
            level: probe.isLikelySilent ? .warning : .info
        )

        guard let accumulator = MicChunkAccumulator(
            sampleRate: input.sampleRate,
            startUptime: captureStartUptime,
            continuation: continuation,
            lastBufferAt: lastBufferAt,
            delivered: delivered
        ) else {
            throw MicCaptureError.unsupportedFormat(probe.name ?? "device \(device)")
        }

        var procID: AudioDeviceIOProcID?
        let createStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, device, nil) { _, inInputData, _, _, _ in
            accumulator.consume(inInputData)
        }
        guard createStatus == noErr, let procID else {
            throw MicCaptureError.ioProcFailed(createStatus)
        }
        if !isSuspended {
            let startStatus = AudioDeviceStart(device, procID)
            guard startStatus == noErr else {
                AudioDeviceDestroyIOProcID(device, procID)
                throw MicCaptureError.deviceStartFailed(startStatus)
            }
        }

        self.deviceID = device
        self.ioProcID = procID
        self.accumulator = accumulator
        self.lastDeviceStartAt = Date()
        observeDevice(device, followsDefault: followsDefault)
    }

    /// Stops and destroys the IOProc and flushes the partial chunk. After
    /// `AudioDeviceDestroyIOProcID` returns the block is never called again,
    /// so the flush cannot race the audio thread.
    private func tearDownDevice() {
        deviceListeners.removeAll()
        defaultDeviceListener = nil
        if let ioProcID, deviceID != kAudioObjectUnknown {
            AudioDeviceStop(deviceID, ioProcID)
            AudioDeviceDestroyIOProcID(deviceID, ioProcID)
        }
        accumulator?.flush()
        accumulator = nil
        ioProcID = nil
        deviceID = kAudioObjectUnknown
    }

    /// Tears down and starts again, feeding the same continuation so
    /// consumers never see the interruption.
    @discardableResult
    private func rebuildDevice(useSystemDefault: Bool, success: String, failure: String) -> Bool {
        tearDownDevice()
        do {
            try startDevice(useSystemDefault: useSystemDefault)
            LogManager.send(success, category: .audio)
            return true
        } catch {
            LogManager.send("\(failure): \(error.localizedDescription)", category: .audio, level: .warning)
            return false
        }
    }

    // MARK: - Device notifications

    /// Rebuild when the device dies, changes rate or channel layout, or —
    /// when no specific device was asked for — when the system default input
    /// changes. An IOProc keeps running through a format change, so the
    /// chunker would mislabel the audio if it were not rebuilt.
    private func observeDevice(_ device: AudioDeviceID, followsDefault: Bool) {
        let selectors: [(AudioObjectPropertySelector, AudioObjectPropertyScope, String)] = [
            (kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal, "device disappeared"),
            (kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, "sample rate changed"),
            (kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput, "channel layout changed"),
        ]
        for (selector, scope, reason) in selectors {
            if let listener = MicPropertyListener(object: device, selector: selector, scope: scope, queue: listenerQueue, handler: { [weak self] in
                Task { await self?.deviceChanged(device, reason: reason) }
            }) {
                deviceListeners.append(listener)
            }
        }
        if followsDefault {
            defaultDeviceListener = MicPropertyListener(
                object: AudioObjectID(kAudioObjectSystemObject),
                selector: kAudioHardwarePropertyDefaultInputDevice,
                scope: kAudioObjectPropertyScopeGlobal,
                queue: listenerQueue,
                handler: { [weak self] in
                    Task { await self?.defaultInputChanged() }
                }
            )
        }
    }

    private func deviceChanged(_ device: AudioDeviceID, reason: String) {
        guard isCapturing, device == deviceID else { return }
        if !MicDeviceQuery.isAlive(device) {
            rebuildDevice(
                useSystemDefault: true,
                success: "Mic capture moved to the system default input (\(reason))",
                failure: "Mic capture could not move to the system default input (\(reason))"
            )
            recovery.onFallback = requestedDeviceUID != nil
            return
        }
        let current = accumulator?.sampleRate
        let now = MicDeviceQuery.inputFormat(of: device)
        // Starting an IOProc can itself post these; only a real change counts.
        guard let now, now.sampleRate != current else { return }
        rebuildDevice(
            useSystemDefault: recovery.onFallback,
            success: "Mic capture restarted at \(Int(now.sampleRate)) Hz (\(reason))",
            failure: "Mic capture could not restart (\(reason))"
        )
    }

    private func defaultInputChanged() {
        guard isCapturing, defaultDeviceListener != nil,
              let newDefault = MicDeviceQuery.defaultInputDevice(), newDefault != deviceID else { return }
        rebuildDevice(
            useSystemDefault: true,
            success: "Mic capture followed the system default input to \(AudioDeviceInfo.name(of: newDefault) ?? "device \(newDefault)")",
            failure: "Mic capture could not follow the system default input"
        )
    }

    // MARK: - Recovery

    enum RecoveryOutcome {
        /// Nothing was wrong, or it is too soon to try again.
        case notNeeded
        case recovered
        /// Tried and could not restart, or the fast attempt budget is spent.
        case failed
    }

    /// Restarts only when the IOProc has genuinely stopped delivering. The
    /// single entry point for the watchdog, so the stall threshold, settle
    /// window and retry cadence are defined once, next to the attempt budget.
    @discardableResult
    func recoverIfStalled(reason: String) -> RecoveryOutcome {
        guard isCapturing, !isSuspended else { return .notNeeded }
        guard Self.shouldRestartStalledCapture(
            now: Date(),
            lastDeviceStartAt: lastDeviceStartAt,
            lastBufferAt: lastBufferTimestamp
        ) else { return .notNeeded }
        if recovery.attempts >= Self.maxRecoveryAttempts {
            // Budget spent: the user has been told. Keep trying slowly.
            guard Date().timeIntervalSince(recovery.lastAt) >= Self.slowRetryInterval else { return .failed }
        }
        return recoverCapture(reason: reason) ? .recovered : .failed
    }

    /// Whether a stall warrants rebuilding.
    ///
    /// Pure so the two ways this can go wrong are covered by tests: rebuilding
    /// in response to our own start (an infinite loop — observed 2026-08-05,
    /// five rebuilds in under a second) and rebuilding while audio is still
    /// flowing (a needless gap in the recording).
    static func shouldRestartStalledCapture(
        now: Date,
        lastDeviceStartAt: Date,
        lastBufferAt: Date?,
        settleWindow: TimeInterval = buildSettleWindow,
        bufferStaleAfter: TimeInterval = 3
    ) -> Bool {
        guard now.timeIntervalSince(lastDeviceStartAt) >= settleWindow else { return false }
        guard let lastBufferAt else { return true }   // never delivered — rebuild
        return now.timeIntervalSince(lastBufferAt) >= bufferStaleAfter
    }

    /// Which device a recovery attempt should use. The requested device gets
    /// the first attempts; after that, alternate with the system default so
    /// a mic that never delivers still leaves the user's voice on record,
    /// and a requested mic that comes back is picked up again.
    static func recoveryUsesSystemDefault(attempt: Int, hasRequestedDevice: Bool) -> Bool {
        guard hasRequestedDevice, attempt >= fallbackFromAttempt else { return false }
        return (attempt - fallbackFromAttempt) % 2 == 0
    }

    /// Rebuilds the device and IOProc, feeding the same continuation.
    /// Returns true when capture was restarted — not that audio flows; the
    /// watchdog judges that from `lastBufferTimestamp`.
    @discardableResult
    private func recoverCapture(reason: String) -> Bool {
        guard isCapturing else { return false }
        recovery.attempts += 1
        recovery.lastAt = Date()
        let hasRequested = requestedDeviceUID != nil
            || UserDefaults.standard.string(forKey: AudioSessionManager.preferredUIDKey) != nil
        let useDefault = Self.recoveryUsesSystemDefault(attempt: recovery.attempts, hasRequestedDevice: hasRequested)
        let target = useDefault ? "the system default input" : "the same device"
        let restarted = rebuildDevice(
            useSystemDefault: useDefault,
            success: "Mic capture restarted on \(target) (\(reason)) — attempt \(recovery.attempts)",
            failure: "Mic capture restart on \(target) failed (\(reason)) — attempt \(recovery.attempts)"
        )
        if restarted { recovery.onFallback = useDefault }
        return restarted
    }

    /// Move a live capture to another microphone. The call app this recording
    /// follows changed its input — Teams opens the built-in mic and moves to
    /// the chosen one a few seconds later — so the recording moves with it.
    /// Same continuation and timeline. Returns false when nothing needed
    /// doing or the switch failed.
    @discardableResult
    func switchDevice(to uid: String, reason: String) -> Bool {
        guard isCapturing else { return false }
        guard uid != requestedDeviceUID || recovery.onFallback else { return false }
        let previous = requestedDeviceUID
        let wasOnFallback = recovery.onFallback
        requestedDeviceUID = uid
        recovery.onFallback = false
        recovery.attempts = 0
        let switched = rebuildDevice(
            useSystemDefault: false,
            success: "Mic capture moved to \(uid) (\(reason))",
            failure: "Mic capture could not move to \(uid) (\(reason))"
        )
        if !switched {
            // Stay on the device that was delivering rather than one that
            // refused to start.
            requestedDeviceUID = previous
            recovery.onFallback = wasOnFallback
            rebuildDevice(
                useSystemDefault: wasOnFallback,
                success: "Mic capture back on \(previous ?? "the default device")",
                failure: "Mic capture could not return to \(previous ?? "the default device")"
            )
        }
        return switched
    }

    /// Cleared by the watchdog once buffers are flowing again, so a later
    /// unrelated stall gets a fresh budget.
    func noteHealthy() {
        if recovery.attempts > 0 {
            let name = AudioDeviceInfo.name(of: deviceID) ?? "device \(deviceID)"
            LogManager.send("Mic audio flowing again from \(name) after \(recovery.attempts) restart(s)", category: .audio)
        }
        recovery.attempts = 0
    }

    func suspendCapture() {
        guard isCapturing else { return }
        isSuspended = true
        if let ioProcID, deviceID != kAudioObjectUnknown {
            AudioDeviceStop(deviceID, ioProcID)
        }
        accumulator?.flush()
        LogManager.send("Microphone capture suspended", category: .audio)
    }

    func resumeCapture() {
        guard isCapturing else { return }
        isSuspended = false
        if let ioProcID, deviceID != kAudioObjectUnknown {
            AudioDeviceStart(deviceID, ioProcID)
            lastDeviceStartAt = Date()
        }
        LogManager.send("Microphone capture resumed", category: .audio)
    }

    func stopCapture() {
        guard isCapturing else { return }
        tearDownDevice()
        continuation?.finish()
        continuation = nil
        isCapturing = false
        MicCaptureGate.set(false)
        NotificationCenter.default.post(name: .geMicCaptureDidEnd, object: nil)
        LogManager.send("Microphone capture stopped", category: .audio)
    }

    var capturing: Bool {
        isCapturing
    }

    // MARK: - Device probe

    struct DeviceProbe {
        var name: String?
        var inputVolume: Float?  // 0.0–1.0 if the device exposes the property
        var isMuted: Bool?

        var volumeDescription: String {
            guard let v = inputVolume else { return "vol n/a" }
            return "vol \(String(format: "%.2f", v))"
        }
        var muteDescription: String {
            switch isMuted {
            case .some(true): return "MUTED"
            case .some(false): return "unmuted"
            case .none: return "mute n/a"
            }
        }
        var isLikelySilent: Bool {
            (isMuted == true) || (inputVolume == 0)
        }
    }

    nonisolated private static func probeInputDevice(_ deviceID: AudioDeviceID) -> DeviceProbe {
        var probe = DeviceProbe()
        probe.name = AudioDeviceInfo.name(of: deviceID)

        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var muteVal: UInt32 = 0
        var muteSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(deviceID, &muteAddr, 0, nil, &muteSize, &muteVal) == noErr {
            probe.isMuted = muteVal != 0
        }

        // Volume — try the main element first, then channel 1.
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var vol: Float32 = 0
        var volSize = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectGetPropertyData(deviceID, &volAddr, 0, nil, &volSize, &vol) == noErr {
            probe.inputVolume = vol
        } else {
            volAddr.mElement = 1
            if AudioObjectGetPropertyData(deviceID, &volAddr, 0, nil, &volSize, &vol) == noErr {
                probe.inputVolume = vol
            }
        }
        return probe
    }
}

// MARK: - Chunking

/// Turns IOProc callbacks (device-native interleaved Float32, any channel
/// count, a few hundred frames each) into mono Float32 buffers of ~100 ms at
/// the device rate. Touched only on the Core Audio I/O thread, except
/// `flush`, which runs after the IOProc is stopped and destroyed.
final class MicChunkAccumulator: @unchecked Sendable {
    let sampleRate: Double
    private let format: AVAudioFormat
    private let chunkFrames: AVAudioFrameCount
    private let startUptime: Double
    private let continuation: AsyncStream<TaggedAudioBuffer>.Continuation?
    private let lastBufferAt: OSAllocatedUnfairLock<Date?>
    private let delivered: OSAllocatedUnfairLock<Int>
    private var current: AVAudioPCMBuffer?
    /// Stereo mix target, allocated once so the I/O thread never mallocs.
    private var scratch = [Float](repeating: 0, count: 8192)
    /// The next chunk's buffer, allocated off the I/O thread after each emit.
    private struct Spare: @unchecked Sendable { var buffer: AVAudioPCMBuffer? }
    private let spare = OSAllocatedUnfairLock<Spare>(initialState: Spare())
    private static let spareQueue = DispatchQueue(label: "com.greyeminence.mic.spare-buffer", qos: .userInitiated)

    init?(
        sampleRate: Double,
        startUptime: Double,
        continuation: AsyncStream<TaggedAudioBuffer>.Continuation?,
        lastBufferAt: OSAllocatedUnfairLock<Date?>,
        delivered: OSAllocatedUnfairLock<Int>
    ) {
        guard sampleRate > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)
        else { return nil }
        self.sampleRate = sampleRate
        self.format = format
        self.chunkFrames = AVAudioFrameCount(max(sampleRate / 10, 256))
        self.startUptime = startUptime
        self.continuation = continuation
        self.lastBufferAt = lastBufferAt
        self.delivered = delivered
    }

    /// Mixes the first stream's channels (at most two — a stereo mic carries
    /// the same voice on both) down to mono and appends it to the chunk.
    func consume(_ input: UnsafePointer<AudioBufferList>) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = list.first(where: { $0.mNumberChannels > 0 && $0.mData != nil }),
              let raw = first.mData else { return }
        let channels = Int(first.mNumberChannels)
        let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        guard frames > 0 else { return }
        let source = raw.assumingMemoryBound(to: Float.self)
        if channels == 1 {
            append(source, count: frames)
        } else if frames <= scratch.count {
            scratch.withUnsafeMutableBufferPointer { mono in
                Self.mix(source: source, frames: frames, channels: channels, into: mono.baseAddress!)
                append(UnsafePointer(mono.baseAddress!), count: frames)
            }
        } else {
            Self.mixToMono(source: source, frames: frames, channels: channels) { mono, count in
                self.append(mono, count: count)
            }
        }
    }

    /// Averages the first two channels of interleaved `source` into `mono`.
    private static func mix(source: UnsafePointer<Float>, frames: Int, channels: Int, into mono: UnsafeMutablePointer<Float>) {
        let used = min(channels, 2)
        let scale = 1 / Float(used)
        for f in 0..<frames {
            var sum: Float = 0
            for c in 0..<used { sum += source[f * channels + c] }
            mono[f] = sum * scale
        }
    }

    /// Pure: interleaved `channels`-wide samples → mono (average of the first
    /// two channels). Hands the result over in one call.
    static func mixToMono(
        source: UnsafePointer<Float>,
        frames: Int,
        channels: Int,
        into body: (UnsafePointer<Float>, Int) -> Void
    ) {
        if channels == 1 {
            body(source, frames)
            return
        }
        withUnsafeTemporaryAllocation(of: Float.self, capacity: frames) { mono in
            mix(source: source, frames: frames, channels: channels, into: mono.baseAddress!)
            body(UnsafePointer(mono.baseAddress!), frames)
        }
    }

    private func append(_ samples: UnsafePointer<Float>, count: Int) {
        var offset = 0
        while offset < count {
            if current == nil {
                let ready = spare.withLock { spare in
                    defer { spare = Spare() }
                    return spare
                }
                current = ready.buffer ?? AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames)
                current?.frameLength = 0
            }
            guard let buffer = current, let dst = buffer.floatChannelData?[0] else { return }
            let filled = Int(buffer.frameLength)
            let take = min(Int(buffer.frameCapacity) - filled, count - offset)
            (dst + filled).update(from: samples + offset, count: take)
            buffer.frameLength += AVAudioFrameCount(take)
            offset += take
            if buffer.frameLength == buffer.frameCapacity {
                emit(buffer)
                current = nil
                prepareNextChunk()
            }
        }
    }

    private func prepareNextChunk() {
        let format = self.format, frames = chunkFrames, spare = self.spare
        Self.spareQueue.async {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)
            // Unchecked: the buffer isn't Sendable, but it's built here and
            // handed over once, and only the audio queue takes it back out.
            // (The macOS 15 SDK CI builds with declares `withLock`'s closure
            // @Sendable; the macOS 26 one doesn't.)
            spare.withLockUnchecked { $0.buffer = buffer }
        }
    }

    /// Hands over a partial chunk — on suspend, rebuild and stop.
    func flush() {
        if let buffer = current, buffer.frameLength > 0 {
            emit(buffer)
        }
        current = nil
    }

    private func emit(_ buffer: AVAudioPCMBuffer) {
        let elapsed = ProcessInfo.processInfo.systemUptime - startUptime
        lastBufferAt.withLock { $0 = Date() }
        delivered.withLock { $0 += 1 }
        continuation?.yield(TaggedAudioBuffer(buffer: buffer, source: .microphone, timestamp: elapsed))
    }
}

// MARK: - Core Audio helpers

/// A registered `AudioObjectAddPropertyListenerBlock`, removed on deinit.
final class MicPropertyListener: @unchecked Sendable {
    private let object: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock

    init?(object: AudioObjectID, selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope, queue: DispatchQueue, handler: @escaping @Sendable () -> Void) {
        self.object = object
        self.address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        self.queue = queue
        self.block = { _, _ in handler() }
        guard AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr else { return nil }
    }

    deinit {
        AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
    }
}

enum MicDeviceQuery {
    struct InputFormat: Equatable {
        let sampleRate: Double
        let channels: Int
    }

    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        guard let deviceID = AudioDeviceInfo.deviceID(forUID: uid), inputChannels(of: deviceID) > 0 else { return nil }
        return deviceID
    }

    static func defaultInputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    static func isAlive(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &alive) == noErr else { return false }
        return alive != 0
    }

    static func inputChannels(of deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// The device's input rate and channel count, provided its first input
    /// stream delivers linear-PCM Float32 to an IOProc — true of every
    /// microphone seen so far; anything else is refused rather than misread.
    static func inputFormat(of deviceID: AudioDeviceID) -> InputFormat? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &asbd) == noErr,
              asbd.mFormatID == kAudioFormatLinearPCM,
              asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              asbd.mBitsPerChannel == 32,
              asbd.mSampleRate > 0,
              asbd.mChannelsPerFrame > 0 else { return nil }
        return InputFormat(sampleRate: asbd.mSampleRate, channels: Int(asbd.mChannelsPerFrame))
    }
}

enum MicCaptureError: Error, LocalizedError {
    case alreadyCapturing
    case noInputDevice
    case unsupportedFormat(String)
    case ioProcFailed(OSStatus)
    case deviceStartFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .alreadyCapturing: "Microphone capture is already active"
        case .noInputDevice: "No microphone input device available"
        case .unsupportedFormat(let name): "\(name) does not deliver a format the recorder can read"
        case .ioProcFailed(let status): "Could not attach to the microphone (\(status))"
        case .deviceStartFailed(let status): "Could not start the microphone (\(status))"
        }
    }
}
