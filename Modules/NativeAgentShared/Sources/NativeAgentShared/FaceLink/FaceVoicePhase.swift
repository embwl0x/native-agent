// Blueprint: | `FaceVoicePhase.swift` | Voice operation phases |

public enum FaceVoicePhase: String, Codable, Sendable { case idle, listening, recognizing, speaking, finished, cancelled }
