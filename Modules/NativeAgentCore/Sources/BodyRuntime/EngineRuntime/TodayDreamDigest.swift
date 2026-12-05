// Blueprint: | `TodayDreamDigest.swift` | Read the latest dream title and mood |

public enum TodayDreamDigest {
    public static func parse(_ markdown: String) -> (title: String, mood: String)? {
        guard let dream = DreamNight(markdown).latest, let title = dream.title else { return nil }
        return (title, dream.mood ?? "")
    }
}
