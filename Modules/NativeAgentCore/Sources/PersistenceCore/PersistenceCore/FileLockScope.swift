// Blueprint: | `FileLockScope.swift` | Track exact held file locks along a call stack |

/// Task-local held paths let nested acquisitions reuse the same nonrecursive flock.
public enum FileLockScope {
    @TaskLocal public static var heldLockPaths: Set<String> = []
}
