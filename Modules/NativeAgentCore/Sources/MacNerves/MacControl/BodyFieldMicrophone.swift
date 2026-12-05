import CoreAudio
import CoreFoundation
import Dispatch
import Foundation

// Blueprint: | `BodyFieldMicrophone.swift` | CoreAudio observations of default microphone use and processes running audio output |

// The microphone queue owns the Core Audio listener registrations.
package final class BodyFieldMicrophone: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.nativeagent.body.microphone")
    private let updates = AsyncStream<Bool?>.makeStream(bufferingPolicy: .bufferingNewest(1))
    package var changes: AsyncStream<Bool?> { updates.stream }
    private let outputs = AsyncStream<[String]?>.makeStream(bufferingPolicy: .bufferingNewest(1))
    package var playing: AsyncStream<[String]?> { outputs.stream }
    private var defaultInput: Listener?
    private var running: Listener?
    private var processList: Listener?
    private var defaultOutput: Listener?
    private var outputRunning: Listener?
    private var processes: [AudioObjectID: Listener] = [:]

    package init() {
        queue.async { [self] in
            defaultInput = Listener(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, queue: queue) { [weak self] in
                self?.bindDevice()
            }
            bindDevice()
            processList = Listener(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, queue: queue) { [weak self] in
                self?.bindProcesses()
            }
            defaultOutput = Listener(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, queue: queue) { [weak self] in
                self?.bindOutput()
            }
            bindOutput()
            bindProcesses()
        }
    }

    // Core Audio announces a process's own output state only when the process list changes; the output device announces each start and stop.
    private func bindOutput() {
        let device = defaultOutput?.read()
        guard device != outputRunning?.object else { return readPlaying() }
        outputRunning?.remove()
        outputRunning = nil
        if let device, device != kAudioObjectUnknown {
            outputRunning = Listener(device, kAudioDevicePropertyDeviceIsRunningSomewhere, queue: queue) { [weak self] in
                self?.readPlaying()
            }
        }
        readPlaying()
    }

    private func bindDevice() {
        let device = defaultInput?.read()
        if device != running?.object {
            running?.remove()
            running = nil
            if let device, device != kAudioObjectUnknown {
                running = Listener(device, kAudioDevicePropertyDeviceIsRunningSomewhere, queue: queue) { [weak self] in
                    self?.readRunning()
                }
            }
        }
        readRunning()
    }

    private func readRunning() {
        let value = running?.read()
        updates.continuation.yield(value.map { $0 != 0 })
    }

    private func bindProcesses() {
        guard let objects = processList?.objects() else { outputs.continuation.yield(nil); return }
        let ids = Set(objects)
        for id in processes.keys where !ids.contains(id) {
            processes.removeValue(forKey: id)?.remove()
        }
        for id in ids where processes[id] == nil {
            processes[id] = Listener(id, kAudioProcessPropertyIsRunningOutput, queue: queue) { [weak self] in
                self?.readPlaying()
            }
        }
        readPlaying(objects)
    }

    private func readPlaying(_ objects: [AudioObjectID]? = nil) {
        guard let ids = objects ?? processList?.objects() else { outputs.continuation.yield(nil); return }
        var playing = Set<String>()
        for id in ids {
            guard let listener = processes[id], let running = listener.read() else { continue }
            if running == 1, let bundle = listener.bundleID, !bundle.isEmpty { playing.insert(bundle) }
        }
        outputs.continuation.yield(playing.sorted())
    }

    package func stop() {
        queue.sync {
            defaultInput?.remove()
            running?.remove()
            processList?.remove()
            defaultOutput?.remove()
            outputRunning?.remove()
            defaultOutput = nil
            outputRunning = nil
            for listener in processes.values { listener.remove() }
            processes.removeAll()
            processList = nil
            defaultInput = nil
            running = nil
            updates.continuation.finish()
            outputs.continuation.finish()
        }
    }

    private final class Listener {
        let object: AudioObjectID
        private var address: AudioObjectPropertyAddress
        private let queue: DispatchQueue
        private let block: AudioObjectPropertyListenerBlock

        init?(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, queue: DispatchQueue,
              changed: @escaping @Sendable () -> Void) {
            self.object = object
            self.queue = queue
            address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
            block = { _, _ in changed() }
            let status = AudioObjectAddPropertyListenerBlock(object, &address, queue, block)
            guard status == noErr else {
                NSLog("Microphone observation unavailable for object %u property %u: %d", object, selector, status)
                return nil
            }
        }

        func read() -> UInt32? {
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout.size(ofValue: value))
            let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
            guard status == noErr, size == MemoryLayout<UInt32>.size else {
                NSLog("Microphone read unavailable for object %u property %u: %d (%u bytes)", object, address.mSelector, status, size)
                return nil
            }
            return value
        }

        func objects() -> [AudioObjectID]? {
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return nil }
            let stride = MemoryLayout<AudioObjectID>.stride
            guard size > 0 else { return [] }
            guard Int(size).isMultiple(of: stride) else { return nil }
            var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
            let status = ids.withUnsafeMutableBytes { buffer in
                unsafe AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer.baseAddress!)
            }
            guard status == noErr else { return nil }
            return Array(ids.prefix(Int(size) / stride))
        }

        var bundleID: String? {
            var property = address
            property.mSelector = kAudioProcessPropertyBundleID
            var value: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout.size(ofValue: value))
            guard AudioObjectGetPropertyData(object, &property, 0, nil, &size, &value) == noErr else { return nil }
            return unsafe value?.takeRetainedValue() as String?
        }

        func remove() {
            let status = AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
            if status != noErr {
                NSLog("Microphone listener removal for object %u property %u: %d", object, address.mSelector, status)
            }
        }
    }
}
