import CoreAudio
import Foundation
import os

@MainActor
final class AudioOutputMonitor {
    private var observation: DefaultAudioOutputObservation?

    var hasConfirmedSilence: Bool { observation?.hasConfirmedSilence == true }

    func setActive(_ active: Bool) {
        if active, observation == nil {
            let observation = DefaultAudioOutputObservation()
            self.observation = observation
            observation.start()
        } else if !active {
            observation?.stop()
            observation = nil
        }
    }
}

enum AudioOutputSilence {
    static func confirmed(mutes: [UInt32?], volumes: [Float32?]) -> Bool {
        (!mutes.isEmpty && mutes.allSatisfy { $0 == 1 }) ||
        (!volumes.isEmpty && volumes.allSatisfy { $0 == 0 })
    }
}

private final class DefaultAudioOutputObservation: @unchecked Sendable {
    // Core Audio reads and listener bookkeeping are confined to this queue.
    private let queue = DispatchQueue(label: "SlowQuitGuard.AudioOutput", qos: .userInitiated)
    private let silence = OSAllocatedUnfairLock<Bool?>(initialState: false)
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private let defaultOutput = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private let streamConfiguration = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    private var observingDefault = false
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var deviceListeners: [AudioObjectPropertyAddress] = []
    private var muteControls: [AudioObjectPropertyAddress] = []
    private var volumeControls: [AudioObjectPropertyAddress] = []

    private lazy var listener: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
        guard let self else { return }
        let changed = UnsafeBufferPointer(start: addresses, count: Int(count))
        if changed.contains(where: {
            $0.mSelector == kAudioHardwarePropertyDefaultOutputDevice ||
            $0.mSelector == kAudioDevicePropertyStreamConfiguration
        }) {
            self.bindDefaultDevice()
        } else {
            self.refresh()
        }
    }

    var hasConfirmedSilence: Bool { silence.withLock { $0 == true } }

    func start() {
        queue.async {
            guard self.silence.withLock({ $0 != nil }) else { return }
            self.observingDefault = self.addListener(self.defaultOutput, on: self.system)
            if self.observingDefault { self.bindDefaultDevice() }
        }
    }

    func stop() {
        silence.withLock { $0 = nil }
        queue.async {
            self.removeDeviceListeners()
            if self.observingDefault {
                self.removeListener(self.defaultOutput, from: self.system)
                self.observingDefault = false
            }
        }
    }

    private func bindDefaultDevice() {
        silence.withLock { if $0 != nil { $0 = false } }
        removeDeviceListeners()
        guard silence.withLock({ $0 != nil }),
              let output = read(defaultOutput, from: system, initial: AudioObjectID(kAudioObjectUnknown)),
              output != kAudioObjectUnknown else { return }
        device = output
        let observesChannels = observeDeviceProperty(streamConfiguration)
        let channelCount = observesChannels ? outputChannelCount() : 0
        muteControls = observeControls(kAudioDevicePropertyMute, channelCount: channelCount)
        volumeControls = observeControls(kAudioDevicePropertyVolumeScalar, channelCount: channelCount)
        refresh()
    }

    private func refresh() {
        guard device != kAudioObjectUnknown, silence.withLock({ state in
            guard state != nil else { return false }
            state = false
            return true
        }) else { return }
        let mutes = muteControls.map { read($0, from: device, initial: UInt32(0)) }
        let volumes = volumeControls.map { read($0, from: device, initial: Float32(0)) }
        let matchesOutput = read(defaultOutput, from: system, initial: AudioObjectID(kAudioObjectUnknown)) == device
        let confirmed = matchesOutput && AudioOutputSilence.confirmed(mutes: mutes, volumes: volumes)
        silence.withLock { if $0 != nil { $0 = confirmed } }
    }

    private func observeControls(_ selector: AudioObjectPropertySelector, channelCount: UInt32) -> [AudioObjectPropertyAddress] {
        let main = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        if observeDeviceProperty(main) { return [main] }
        guard channelCount > 0 else { return [] }
        var controls: [AudioObjectPropertyAddress] = []
        for channel in 1...channelCount {
            var property = main
            property.mElement = channel
            guard observeDeviceProperty(property) else { return [] }
            controls.append(property)
        }
        return controls
    }

    private func outputChannelCount() -> UInt32 {
        var address = streamConfiguration
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioBufferList>.size else { return 0 }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { storage.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, storage) == noErr else { return 0 }
        let buffers = UnsafeMutableAudioBufferListPointer(storage.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.reduce(0) { $0 + $1.mNumberChannels }
    }

    private func observeDeviceProperty(_ property: AudioObjectPropertyAddress) -> Bool {
        guard addListener(property, on: device) else { return false }
        deviceListeners.append(property)
        return true
    }

    private func removeDeviceListeners() {
        for property in deviceListeners { removeListener(property, from: device) }
        deviceListeners.removeAll()
        muteControls.removeAll()
        volumeControls.removeAll()
        device = kAudioObjectUnknown
    }

    private func addListener(_ property: AudioObjectPropertyAddress, on object: AudioObjectID) -> Bool {
        var property = property
        return AudioObjectHasProperty(object, &property) &&
            AudioObjectAddPropertyListenerBlock(object, &property, queue, listener) == noErr
    }

    private func removeListener(_ property: AudioObjectPropertyAddress, from object: AudioObjectID) {
        var property = property
        AudioObjectRemovePropertyListenerBlock(object, &property, queue, listener)
    }

    private func read<T: BitwiseCopyable>(_ property: AudioObjectPropertyAddress,
                                           from object: AudioObjectID, initial: T) -> T? {
        var property = property
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &property, 0, nil, &size, &value) == noErr &&
            size == MemoryLayout<T>.size ? value : nil
    }
}
