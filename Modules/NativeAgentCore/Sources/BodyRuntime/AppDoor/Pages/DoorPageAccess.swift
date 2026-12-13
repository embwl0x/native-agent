import NativeAgentShared
// Blueprint: | `DoorPageAccess.swift` | Declare page read access |

public enum DoorPageAccess {
    case trust(PartFaceSnapshot?)
    case notOnTrust
}
