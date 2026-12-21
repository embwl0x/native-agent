import Foundation
import SwiftUI
import Observation
@unsafe @preconcurrency import AVFoundation
// Blueprint: | `VoiceNoteBubble.swift` | Mac/phone voice-note face; original audio, playback and expandable transcript |

@MainActor @Observable
private final class VoiceNotePlayback: NSObject, AVAudioPlayerDelegate {
    var player: AVAudioPlayer?
    var peaks: [Float] = []
    var isPlaying = false
    var error: String?

    func prepare(url: URL) async throws {
        let peaks = try await Task.detached(priority: .utility) {
            let file = try AVAudioFile(forReading: url)
            guard file.length > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return try (0..<48).map { index -> Float in
                file.framePosition = AVAudioFramePosition(Double(file.length - 1) * Double(index) / 48)
                try file.read(into: buffer, frameCount: min(1024, AVAudioFrameCount(file.length - file.framePosition)))
                guard let samples = unsafe buffer.floatChannelData?.pointee else { return 0 }
                return (0..<Int(buffer.frameLength)).reduce(Float(0)) { max($0, unsafe abs(samples[$1])) }
            }
        }.value
        try Task.checkCancellation()
        let player = try AVAudioPlayer(contentsOf: url)
        player.delegate = self
        player.prepareToPlay()
        self.player = player
        self.peaks = peaks
    }

    func toggle() {
        guard let player else { return }
        if isPlaying { player.pause(); isPlaying = false }
        else {
            isPlaying = player.play()
            if !isPlaying { error = "Audio playback could not start." }
        }
    }

    func stop() { player?.stop(); isPlaying = false }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.isPlaying = false
            if !flag { self?.error = "Audio playback was interrupted." }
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
    private struct StopPlayback: NotificationCenter.MainActorMessage {
        typealias Subject = NSObject
    }
    @State private var stopObserver: NotificationCenter.ObservationToken?
    public static func stopPlayback() { NotificationCenter.default.post(StopPlayback()) }
    private let id: String
    private let transcript: String
    private let isOwn: Bool
    private let speaker: String
    private let resolveAudio: @Sendable () async throws -> URL
    @State private var playback = VoiceNotePlayback()
    @State private var expanded = false

    public init(id: String, transcript: String, isOwn: Bool, speaker: String,
                resolveAudio: @escaping @Sendable () async throws -> URL) {
        self.id = id; self.transcript = transcript; self.isOwn = isOwn
        self.speaker = speaker; self.resolveAudio = resolveAudio
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            Text(isOwn ? "Your voice note" : "\(speaker)’s voice note")
                .font(VoiceNoteType.label).foregroundStyle(.secondary)
            HStack(spacing: NativeAgentSpacing.sm) {
                Button {
                    if !playback.isPlaying { Self.stopPlayback() }
                    playback.toggle()
                } label: {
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
                Text(transcript.isEmpty ? "Transcript unavailable" : transcript)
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
        .task(id: id) {
            playback.stop()
            do {
                let url = try await resolveAudio()
                try await playback.prepare(url: url)
            }
            catch { if !Task.isCancelled { playback.error = error.localizedDescription } }
        }
        .onAppear {
            stopObserver = NotificationCenter.default.addObserver(of: nil, for: StopPlayback.self) { [playback] _ in playback.stop() }
        }
        .onDisappear {
            stopObserver = nil
            playback.stop()
        }
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds))
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}
