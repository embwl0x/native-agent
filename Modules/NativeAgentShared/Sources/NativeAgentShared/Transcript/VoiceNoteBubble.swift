import Foundation
import SwiftUI
import Observation
@unsafe @preconcurrency import AVFoundation
// Blueprint: | `VoiceNoteBubble.swift` | `VoiceNotePlayback`, `VoiceNoteBubble`: Mac/phone voice-note face; original audio, playback that lives as long as its holder and yields to an open microphone, and expandable transcript |

@MainActor @Observable
public final class VoiceNotePlayback: NSObject, AVAudioPlayerDelegate {
    private struct StopPlayback: NotificationCenter.MainActorMessage {
        typealias Subject = NSObject
    }
    @ObservationIgnored private var stopObserver: NotificationCenter.ObservationToken?
    @ObservationIgnored private var note: String?
    fileprivate var player: AVAudioPlayer?
    fileprivate var peaks: [Float] = []
    fileprivate var isPlaying = false
    fileprivate var error: String?

    public override init() { super.init() }

    fileprivate static func stopAll() { NotificationCenter.default.post(StopPlayback()) }

    fileprivate func load(_ id: String, from resolveAudio: @Sendable () async throws -> URL) async {
        guard note != id || player == nil else { return }
        stop()
        player = nil
        error = nil
        note = id
        do {
            let url = try await resolveAudio()
            try Task.checkCancellation()
            let peaks = try await Self.peaks(url)
            try Task.checkCancellation()
            guard note == id else { return }
            let player = try AVAudioPlayer(contentsOf: url)
            player.delegate = self
            player.prepareToPlay()
            self.player = player
            self.peaks = peaks
        } catch { if note == id, !Task.isCancelled { self.error = error.localizedDescription } }
    }

    @concurrent nonisolated private static func peaks(_ url: URL) async throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try (0..<48).map { index -> Float in
            try Task.checkCancellation()
            file.framePosition = AVAudioFramePosition(Double(file.length - 1) * Double(index) / 48)
            guard let count = AVAudioFrameCount(exactly: min(1024, file.length - file.framePosition)), count > 0 else { throw CocoaError(.fileReadCorruptFile) }
            try file.read(into: buffer, frameCount: count)
            guard let samples = unsafe buffer.floatChannelData?.pointee else { throw CocoaError(.fileReadCorruptFile) }
            return (0..<Int(buffer.frameLength)).reduce(Float(0)) { max($0, unsafe abs(samples[$1])) }
        }
    }

    fileprivate func toggle() {
        guard let player else { return }
        if isPlaying { player.pause(); isPlaying = false }
        else {
            guard !VoiceNoteBubble.microphoneIsHeld else { return error = "the microphone is open." }
            Self.stopAll()
            if stopObserver == nil {
                stopObserver = NotificationCenter.default.addObserver(of: nil, for: StopPlayback.self) { [weak self] _ in self?.stop() }
            }
            isPlaying = player.play()
            error = isPlaying ? nil : "Audio playback could not start."
        }
    }

    public func stop() { player?.stop(); isPlaying = false }

    fileprivate func unload() { stop(); player = nil }

    public nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == id else { return }
            isPlaying = false
            if !flag { error = "Audio playback was interrupted." }
        }
    }
}

private enum VoiceNoteType {
#if canImport(AppKit)
    static let label = TranscriptLook.Mac.scaledFont(TranscriptLook.Mac.captionSize, weight: .semibold)
    static let caption = TranscriptLook.Mac.scaledFont(TranscriptLook.Mac.captionSize)
    static let time = caption.monospacedDigit()
    static let words = TranscriptLook.Mac.scaledFont(TranscriptLook.Mac.bodySize)
#else
    static let label = Font.caption.weight(.semibold)
    static let caption = Font.caption
    static let time = caption.monospacedDigit()
    static let words = Font.body
#endif
}

public struct VoiceNoteBubble: View {
    public static var microphoneIsHeld = false {
        didSet { if microphoneIsHeld { stopPlayback() } }
    }
    public static func stopPlayback() { VoiceNotePlayback.stopAll() }
    private let id: String
    private let transcript: String
    private let isOwn: Bool
    private let speaker: String
    private let resolveAudio: @Sendable () async throws -> URL
    private let held: VoiceNotePlayback?
    @State private var own = VoiceNotePlayback()
    private var playback: VoiceNotePlayback { held ?? own }
    @State private var expanded = false
    @Environment(\.findMarks) private var found

    public init(id: String, transcript: String, isOwn: Bool, speaker: String, playback: VoiceNotePlayback? = nil,
                resolveAudio: @escaping @Sendable () async throws -> URL) {
        self.id = id; self.transcript = transcript; self.isOwn = isOwn
        self.speaker = speaker; held = playback; self.resolveAudio = resolveAudio
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            Text(isOwn ? "Your voice note" : "\(speaker)’s voice note")
                .font(VoiceNoteType.label).foregroundStyle(.secondary)
            HStack(spacing: NativeAgentSpacing.sm) {
                Button { playback.toggle() } label: {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .foregroundStyle(.primary)
                        .frame(width: 40, height: 40)
                        .background(HierarchicalShapeStyle.primary.opacity(0.1), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(playback.player == nil)
                .accessibilityLabel(playback.isPlaying ? "Pause voice note" : "Play voice note")
                if playback.player != nil {
                    TimelineView(.animation(minimumInterval: 0.25, paused: !playback.isPlaying)) { _ in
                        let progress = (playback.player?.currentTime ?? 0) / max(0.01, playback.player?.duration ?? 0)
                        HStack(spacing: NativeAgentSpacing.sm) {
                            HStack(spacing: 2) {
                                ForEach(Array(playback.peaks.enumerated()), id: \.offset) { index, peak in
                                    Capsule().fill(index < Int(progress * 48) ? AnyShapeStyle(HierarchicalShapeStyle.primary)
                                                                              : AnyShapeStyle(HierarchicalShapeStyle.secondary.opacity(0.4)))
                                        .frame(maxWidth: .infinity)
                                        .frame(height: max(3, CGFloat(sqrt(peak)) * 30))
                                }
                            }.frame(height: 32).accessibilityHidden(true)
                            Text(Self.duration(playback.isPlaying ? playback.player?.currentTime ?? 0 : playback.player?.duration ?? 0))
                                .font(VoiceNoteType.time)
                        }
                    }
                } else if playback.error == nil {
                    ProgressView().controlSize(.small)
                    Text("Preparing audio…").font(VoiceNoteType.caption)
                } else {
                    Image(systemName: "waveform").foregroundStyle(.secondary)
                }
            }
            if let error = playback.error {
                Text("Audio unavailable: \(error)").font(VoiceNoteType.caption).foregroundStyle(.secondary)
            }
            Button { expanded.toggle() } label: {
                Text(transcript.isEmpty ? "Transcript unavailable" : transcript, found: found)
                    .landsFound(found)
                    .font(VoiceNoteType.words).foregroundStyle(.primary)
                    .lineLimit(expanded ? nil : 2)
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Transcript: \(transcript)")
            .accessibilityHint(expanded ? "Collapse transcript" : "Expand transcript")
        }
        .padding(NativeAgentSpacing.md).frame(maxWidth: 360, alignment: .leading)
        .background(HierarchicalShapeStyle.primary.opacity(isOwn ? 0.08 : 0.05),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onChange(of: found?.landing() != nil, initial: true) { _, holds in if holds { expanded = true } }
        .task(id: id) { await playback.load(id, from: resolveAudio) }
        .onDisappear { if held == nil { own.unload() } }
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds))
        return unsafe String(format: "%d:%02d", value / 60, value % 60)
    }
}
