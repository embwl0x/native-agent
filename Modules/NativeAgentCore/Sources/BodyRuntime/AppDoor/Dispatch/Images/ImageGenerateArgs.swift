import PersistenceCore
// Blueprint: | `ImageGenerateArgs.swift` | Declared arguments for `ImageGenerateArgs` |

struct ImageGenerateArgs: DoorArgs {
    static let promptField = DoorFieldDescriptor.string("prompt", """
        Describe the image or the edits, identifying what each reference supplies and what must stay unchanged.
        """, required: true)
    static let sizeField = DoorFieldDescriptor.string("size", """
        Codex: prompt preference, e.g. 16:9 or auto; inspect actual dimensions. OpenAI API: forwarded as size, subject to its \
        model’s limits.
        """)
    static let qualityField = DoorFieldDescriptor.string("quality", """
        low, medium, high or auto; visual quality, not thinking effort. Codex: prompt preference, fulfillment unknown unless \
        reported. OpenAI API: forwarded as quality.
        """)
    static let outputFormatField = DoorFieldDescriptor.string("output_format", """
        png (default), jpeg or webp. Codex: prompt preference; decoded bytes determine extension. OpenAI API: forwarded as \
        output_format.
        """)
    static let backgroundField = DoorFieldDescriptor.string("background", """
        Codex only: auto, opaque or transparent prompt preference; transparency requires PNG/WebP. Inspect alpha. Omit on \
        OpenAI API.
        """)
    static let nField = DoorFieldDescriptor.int("n", """
        Codex requests are independent. Count defaults to \(CodexImageGenerationRequest.defaultImageCount) and is clamped to \
        \(CodexImageGenerationRequest.imageCounts.lowerBound)–\(CodexImageGenerationRequest.imageCounts.upperBound). OpenAI API receives n.
        """)
    static let timeoutSecondsField = DoorFieldDescriptor.int("timeout_seconds", """
        Codex only: whole run timeout, \
        \(CodexImageGenerationRequest.timeoutRange.lowerBound)–\(CodexImageGenerationRequest.timeoutRange.upperBound) seconds, \
        default \(CodexImageGenerationRequest.defaultTimeoutSeconds). OpenAI API uses a fixed 180-second request timeout.
        """)
    static let referencedImagePathsField = DoorFieldDescriptor.strings("referenced_image_paths", """
        Codex only: up to four authorized local PNG/JPEG/WebP files, 8 MiB each, 20 MiB total; copied and attached to the run. \
        Resupply for each edit. Omit or [] on OpenAI API.
        """)
    static let actionField = DoorFieldDescriptor.string("action", "Codex only: auto (default), generate or edit; edit requires references. Omit on OpenAI API.")
    static let doorFields = [
        promptField, sizeField, qualityField, outputFormatField, backgroundField, nField, timeoutSecondsField,
        referencedImagePathsField, actionField,
    ]
    let prompt: String
    let size: String?
    let quality: String?
    let outputFormat: String?
    let background: String?
    let n: Int?
    let timeoutSeconds: Int?
    let referencedImagePaths: [String]?
    let action: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        prompt = try door.requiredString(Self.promptField)
        size = try door.string(Self.sizeField)
        quality = try door.string(Self.qualityField)
        outputFormat = try door.string(Self.outputFormatField)
        background = try door.string(Self.backgroundField)
        n = try door.int(Self.nField)
        timeoutSeconds = try door.int(Self.timeoutSecondsField)
        referencedImagePaths = try door.strings(Self.referencedImagePathsField)
        action = try door.string(Self.actionField)
    }
}
