// Blueprint: | `DataRootLife+Stamp.swift` | Resolve data root life from its stored stamp |

extension DataRootLife {
    public static func life(of stamp: JSONValue?) -> String {
        if case .string(let id)? = stamp { return id }
        return first
    }
}
