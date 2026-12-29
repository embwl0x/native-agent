@unsafe @preconcurrency import AVFoundation
import Foundation
// Blueprint: | `MicrophoneConverter.swift` | `MicrophoneConverter`: microphone audio in one fixed format, whichever device it comes from |

struct MicrophoneConverter {
    private let format: AVAudioFormat
    private var converter: AVAudioConverter?

    init(to format: AVAudioFormat) { self.format = format }

    mutating func convert(_ source: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer? {
        if converter?.inputFormat != source.format { converter = AVAudioConverter(from: source.format, to: format) }
        guard let converter else { throw SpeechListener.Failure("The microphone's format cannot be used for on-device speech.") }
        let capacity = AVAudioFrameCount(ceil(Double(source.frameLength) * format.sampleRate / source.format.sampleRate) + 32)
        guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { throw CocoaError(.coderInvalidValue) }
        var supplied = false
        var failure: NSError?
        let status = unsafe converter.convert(to: converted, error: &failure) { _, state in
            if supplied { unsafe state.pointee = .noDataNow; return nil }
            supplied = true
            unsafe state.pointee = .haveData
            return source
        }
        if let failure { throw failure }
        guard status != .error else { throw CocoaError(.coderInvalidValue) }
        return converted.frameLength > 0 ? converted : nil
    }
}
