import PersistenceCore
// Blueprint: | `RecipeEntry.swift` | One host's connection recipe as reading and writing it answer, and the shelf of them |

struct RecipeEntry: DoorThing {
    static let kind = "recipe"
    static let identity = "host"

    let host: String
    let recipeVersion: Int
    var name: String? = nil
    var route: String? = nil
    var source: String? = nil
    var detail: String? = nil
    var changed: Bool? = nil
    var fieldsChanged: [String]? = nil
    var restoredVersion: Int? = nil
    var hostDigest: String? = nil
    var path: String? = nil
    var previousPath: String? = nil
    var undoUnavailable: String? = nil
}

struct RecipeRead: DoorAnswer {
    var host: String? = nil
    var recipe: JSONValue? = nil
    var previous: JSONValue? = nil
    var path: String? = nil
    var recipes: [RecipeEntry]? = nil
    var problems: [String: String]? = nil
    var folder: String? = nil
}
