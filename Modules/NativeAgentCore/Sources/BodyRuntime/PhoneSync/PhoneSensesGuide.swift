import Foundation
import NativeAgentShared
import PersistenceCore

// Blueprint: | `PhoneSensesGuide.swift` | Pairing guide reads canonical phone evidence and per-organ setup |
public enum PhoneSensesGuide {
    static func read(dataRoot: URL) throws -> JSONValue {
        let lines = try PhoneSenseHistory.setupLines(dataRoot)
        return .object(["status": .string("ok"), "page": .string("pairing"), "item": .string("phone-senses"),
            "title": .string("Phone senses"),
            "content": .array(lines.map(JSONValue.string)), "guide": .string(steps)])
    }

    public static let steps = """
    Guide for any agent helping its user. These are optional. Read the setup lines above first: they say what the phone last reported, not what silence \
    proves. If setup has not arrived, ask the user to open the paired NativeAgent phone app with the Mac awake and NativeAgent running. Check again once; if \
    still absent, inspect pairing rather than guessing permissions. An off switch, denied permission, unsupported device or no saved place each has its own \
    remedy. A grant is the user's choice.

    In NativeAgent on iPhone, open Control. Places and Phone senses are below the Mac settings. Every sense starts off; each \
    switch explains its summary, paired iCloud delivery and use by the AI provider selected on the Mac. Turning it off stops new observations and shares \
    disabled; previously accepted evidence stays historical. Setup state is shared to help with guidance, including when a sense is off. After a change in \
    iPhone Settings, reopen NativeAgent to refresh setup. iOS may defer a background wake indefinitely; foreground is the direct way to request a reading. \
    There is no promise of continuous sensing.

    Two senses are about where the phone is, and they are different. Places are arrival and departure: the phone tells the Mac when it enters or leaves a \
    place the user saved. Location is the phone's last known position, which the agent can look up when wanted. A one-time look at where the phone is now \
    is neither: it is a phone request (phone.location) the user answers on the phone, so do not send them to turn on Places for it.

    Places: stand at the place. NativeAgent → Settings → Places → Place name → Home, Work or Custom (enter Place name) → Save this location. Turn on \
    the saved place's own switch. No Home place is assumed or created for someone. Allow location when asked, then iPhone Settings → Apps → NativeAgent \
    → Location → Always; turn Precise Location on. If global location is off: Settings → Privacy & Security → Location Services → on. Enabled place \
    names and transition times leave the phone; a requested phone settings inspection also shares saved names and switches, including disabled places. \
    Coordinates stay on the phone. 'No place added yet' means save one, not that the user is away.

    The user may ask their agent to change an existing phone switch. setting.get with setting phone.settings reads the current phone-owned directory; its \
    ids use setting.get and setting.set. These requests go one at a time and only while the phone app is open: with it closed, ask the user to open \
    NativeAgent on the phone first. An ask for a photo or a place needs no open app; it alerts and waits. Enabling a sense or saved place asks on the existing phone request sheet before any \
    permission acquisition; disabling uses the same owner without a card. No answer remains unconfirmed after the bounded wait. New current-location capture \
    and place deletion remain the phone's Places actions.

    Location: NativeAgent → Settings → Phone senses → Location → on; allow Location Always (iPhone Settings → Apps → NativeAgent → Location → \
    Always, Precise on). The phone sends its last known position when iOS wakes the app or it moves about 500 m; this page holds the latest one with \
    its time. It is for looking up when wanted, not live tracking; an old time means where the phone was then. A one-time fresh fix is the phone request phone.location.

    Motion: NativeAgent → Settings → Phone senses → Motion → on; allow Motion & Fitness when asked. To repair denial: iPhone Settings → Privacy & \
    Security → Motion & Fitness → Fitness Tracking on and NativeAgent on (also exposed under Settings → Apps → NativeAgent → Motion & Fitness). \
    Unsupported hardware, including the simulator, cannot produce activity; permission alone does not fix that. Running, walking, cycling, being in a vehicle and \
    stationary flags can overlap. Report them with confidence and activity time; low confidence is an estimate, never enough to establish absence or sleep.

    Focus: NativeAgent → Settings → Phone senses → Focus → on; allow Focus Status. In iPhone Settings → Focus → Focus Status, turn Share Focus \
    Status on and enable the desired Focus; allow NativeAgent's Focus access under Settings → Apps → NativeAgent. iOS exposes a Boolean, not the Focus \
    name. Nil means unavailable, never off.

    Sleep clues: NativeAgent → Settings → Phone senses → Sleep clues → on. No extra iOS permission. Shares charging and whether it is night on the \
    phone. Probably asleep is an inference requiring fresh stationary Motion and no positive Mac-here input; it is never a HealthKit sleep reading.

    Battery: NativeAgent → Settings → Phone senses → Battery → on. No extra iOS permission. Shares percentage on a wake or battery notification while \
    the app can run; an unavailable battery reading stays unknown.

    Headphones: NativeAgent → Settings → Phone senses → Headphones → on. No Bluetooth or microphone permission is requested for this read. Shares this \
    app's current audio route without device names. A Bluetooth route could be a speaker or car; another route is not proof of disconnected headphones. It \
    never activates an audio session to sense.

    Connection: NativeAgent → Settings → Phone senses → Connection → on. No extra iOS permission. Shares Wi-Fi/cellular/wired/other or an explicitly \
    unavailable path, without SSID, carrier, IP address or network names. Missing path callback becomes unknown after five seconds. A satisfied path is not \
    proof of Internet reachability or Mac delivery.

    Apple Music: NativeAgent → Settings → Phone senses → Apple Music → on; allow Media & Apple Music. To repair denial: iPhone Settings → Privacy & \
    Security → Media & Apple Music → NativeAgent on (also exposed under Settings → Apps → NativeAgent). Open Music and play a song, then reopen \
    NativeAgent. Shares the Music app's reported playback state and available title/artist; other music apps are outside this API. Missing now-playing \
    metadata does not prove nothing is playing. No playback commands, audio or history are sent.

    Photos today: NativeAgent → Settings → Phone senses → Photos today → on. Choose Limited Access or Full Access when Photos asks. To repair/change \
    selection: iPhone Settings → Apps → NativeAgent → Photos → Limited Access → Edit Selected Photos, or Full Access. Limited Access is enough; \
    never ask for Full Access just to remove a warning. Shares only the number of visible non-hidden image assets dated today and the phone-local date/time \
    zone, including imported/synced images. Limited Access is always labelled partial, including zero. This is not proof of photos captured here; no images, \
    filenames, identifiers, locations or individual asset dates leave the phone. If the count does not answer in five seconds it is unknown; a late result \
    cannot replace that query's outcome.

    The phone reads its senses when it opens, when the user sends from it, when iOS wakes it for a saved place or, with an existing Always grant, for \
    a move of about 500 m, and when something there rings it. The newest reading of each then stands on the Mac with its time. Nothing wakes the phone \
    just to read again, so a reading can be hours old: say when it was, never that it is so now. None of these senses keep the app running. No reading means unobserved; observations older than fifteen minutes are historical, with current state \
    unknown. Setup is last reported too; reopen the app to refresh changed permissions.

    Excluded in this transport: daily pedometer fitness totals and HealthKit sleep/workouts. The CloudKit-to-model route has not established a compliant \
    boundary for health/fitness information under App Store 5.1.3; a summary alone does not establish that. WeatherKit is not offered: this app has no \
    WeatherKit signing entitlement or required Apple Weather attribution surface. No disabled controls pretend those sources exist.
    """
}
