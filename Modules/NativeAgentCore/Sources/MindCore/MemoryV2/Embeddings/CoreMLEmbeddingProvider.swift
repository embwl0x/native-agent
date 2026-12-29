import NativeAgentShared
import Foundation
import Synchronization
import Darwin
import NativeAgentCore
import PersistenceCore
import Accelerate
import CoreML
// Blueprint: | `CoreMLEmbeddingProvider.swift` | Loads checked Core ML assets, keeps the model's digest across launches while its files are unchanged, and serves corpus and query embeddings |

public final class CoreMLEmbeddingProvider: EmbeddingProvider, @unchecked Sendable {
    public static let allowedModelExtensions: Set<String> = ["mlpackage", "mlmodelc", "mlmodel"]
    private static let cachedExtrasEpoch = Mutex<(fingerprint: String, digest: String, epoch: MemoryEmbeddingEpoch?)?>(nil)

    private static func extrasFingerprint(_ installed: InstalledExtrasModel) throws -> String {
        let fm = FileManager.default
        func stamp(_ url: URL, relativeTo base: URL) throws -> String {
            var info = stat()
            guard unsafe lstat(url.path, &info) == 0, let print = SnapshotTailOpLog.FileStamp(info).print else {
                throw EmbeddingError.invalidModelURL(reason: "Artifact size or modification time unavailable: \(url.path)")
            }
            let rel = NativeAgentWorkspaceRoot.relativePath(url.path, under: base.path).map { $0.isEmpty || base.path == "/" ? $0 : "/" + $0 } ?? url.path
            return "\(rel)|\(print)"
        }
        var lines: [String] = [try stamp(installed.vocabURL, relativeTo: installed.modelURL.deletingLastPathComponent()),
                               try stamp(installed.modelURL.deletingLastPathComponent().appendingPathComponent("embedding.json"),
                                     relativeTo: installed.modelURL.deletingLastPathComponent())]
        let attrs = try fm.attributesOfItem(atPath: installed.modelURL.path)
        if attrs[.type] as? FileAttributeType == .typeDirectory {
            for path in try fm.subpathsOfDirectory(atPath: installed.modelURL.path) {
                lines.append(try stamp(installed.modelURL.appendingPathComponent(path), relativeTo: installed.modelURL))
            }
        } else {
            lines.append(try stamp(installed.modelURL, relativeTo: installed.modelURL))
        }
        return installed.modelURL.path + "\n" + lines.sorted().joined(separator: "\n")
    }

    public let dimensions: Int
    public let modelId: String
    public let embeddingEpoch: MemoryEmbeddingEpoch
    private let modelURL: URL
    private let tokenizer: WordPieceTokenizer
    private let maxSeqLength: Int
    public static let bundledModelID = "bge-large-en-v1.5"
    public static let bundledDimensions = 1024
    private let mlModel: MLModel

    public static func modelConfiguration() -> MLModelConfiguration {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        return configuration
    }

    public init(
        modelURL: URL,
        vocabURL: URL? = nil,
        dimensions: Int = CoreMLEmbeddingProvider.bundledDimensions,
        modelId: String = CoreMLEmbeddingProvider.bundledModelID,
        maxSeqLength: Int = 128
    ) throws {
        self.modelURL = modelURL
        self.dimensions = dimensions
        self.modelId = modelId
        self.maxSeqLength = maxSeqLength
        guard modelURL.isFileURL else {
            throw EmbeddingError.invalidModelURL(reason: "modelURL must be a file URL, got \(modelURL.absoluteString)")
        }
        let ext = modelURL.pathExtension.lowercased()
        guard Self.allowedModelExtensions.contains(ext) else {
            throw EmbeddingError.invalidModelURL(reason: "unsupported model extension \".\(ext)\" — expected one of \(Self.allowedModelExtensions.sorted())")
        }
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw EmbeddingError.modelNotFound(path: modelURL.path)
        }
        let modelArtifactDigest: String
        let installed = vocabURL.map { InstalledExtrasModel(modelURL: modelURL, vocabURL: $0, modelID: modelId, dimensions: dimensions) }
        let fingerprint = try installed.map(Self.extrasFingerprint)
        let cachedDigest = Self.cachedExtrasEpoch.withLock { $0.flatMap { $0.fingerprint == fingerprint ? $0.digest : nil } }
        if let cachedDigest {
            modelArtifactDigest = cachedDigest
        } else if let installed, let fingerprint {
            modelArtifactDigest = try Self.keptArtifactDigest(installed, fingerprint: fingerprint)
            Self.cachedExtrasEpoch.withLock { $0 = (fingerprint, modelArtifactDigest, nil) }
        } else {
            modelArtifactDigest = try Self.modelArtifactDigest(modelURL: modelURL)
        }
        self.embeddingEpoch = try Self.epoch(
            vocabURL: vocabURL,
            dimensions: dimensions,
            modelID: modelId,
            maximumSequenceLength: maxSeqLength,
            modelArtifactDigest: modelArtifactDigest
        )

        let configuration = Self.modelConfiguration()
        do {
            if ext == "mlpackage" {
                self.mlModel = try Self.loadCompiledModel(
                    packageURL: modelURL,
                    artifactDigest: modelArtifactDigest,
                    configuration: configuration
                )
            } else {
                self.mlModel = try MLModel(contentsOf: modelURL, configuration: configuration)
            }
        } catch {
            throw EmbeddingError.modelNotLoaded(reason: "\(modelURL.path): \(error)")
        }
        guard let vocabURL else {
            throw EmbeddingError.modelNotLoaded(reason: "WordPiece vocabulary was not configured for \(modelURL.path).")
        }
        do { self.tokenizer = try WordPieceTokenizer(vocabURL: vocabURL) }
        catch {
            throw EmbeddingError.modelNotLoaded(reason: "WordPiece vocabulary \(vocabURL.path): \(error)")
        }
    }

    private static func epoch(
        vocabURL: URL?,
        dimensions: Int,
        modelID: String,
        maximumSequenceLength: Int,
        modelArtifactDigest: String
    ) throws -> MemoryEmbeddingEpoch {
        let tokenizerDigest: String
        if let vocabURL {
            tokenizerDigest = try MemoryEmbeddingEpoch.sha256(file: vocabURL)
        } else {
            tokenizerDigest = "missing"
        }
        return MemoryEmbeddingEpoch(
            backend: "coreml",
            modelID: modelID,
            modelArtifactDigest: modelArtifactDigest,
            tokenizerArtifactDigest: tokenizerDigest,
            preprocessing: "wordpiece-v4;lowercase=true;unicode=nfc;accents=nfd-strip-mn;whitespace=space;"
                + "controls=bert;units=scalars;punctuation=split;cjk=split",
            pooling: "attention-mask-mean-or-model-pooled",
            normalization: "l2",
            dimensions: dimensions,
            maximumSequenceLength: maximumSequenceLength
        )
    }

    private static func keptArtifactDigest(_ installed: InstalledExtrasModel, fingerprint: String) throws -> String {
        let kept = try KeptReadings(compileCacheRoot().appendingPathComponent("artifact-digests.json"), form: "1")
        let print = SHA256Hex.of(Data(fingerprint.utf8))
        if let digest = kept.read()[print] { return digest }
        let digest = try modelArtifactDigest(modelURL: installed.modelURL)
        if try extrasFingerprint(installed) == fingerprint { kept.keep([print: digest]) }
        return digest
    }

    private static func modelArtifactDigest(modelURL: URL) throws -> String {
        var isDirectory: ObjCBool = false
        _ = unsafe FileManager.default.fileExists(atPath: modelURL.path, isDirectory: &isDirectory)
        return try isDirectory.boolValue
            ? MemoryEmbeddingEpoch.sha256(directory: modelURL)
            : MemoryEmbeddingEpoch.sha256(file: modelURL)
    }

    public static func wipeCompileCache(packageURL: URL) throws {
        let root = try compileCacheRoot()
        let cached = try compileCacheDirectory(packageURL: packageURL,
            artifactDigest: modelArtifactDigest(modelURL: packageURL))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try withCompileCacheLock(cacheRoot: root) {
            if FileManager.default.fileExists(atPath: cached.path) {
                try FileManager.default.removeItem(at: cached)
            }
        }
    }

    static func loadCompiledModel(
        packageURL: URL,
        artifactDigest: String,
        configuration: MLModelConfiguration
    ) throws -> MLModel {
        let fm = FileManager.default
        let root = try compileCacheRoot()
        let cacheDir = try compileCacheDirectory(
            packageURL: packageURL,
            artifactDigest: artifactDigest
        ).deletingLastPathComponent()
        let cached = try compileCacheDirectory(
            packageURL: packageURL,
            artifactDigest: artifactDigest
        )

        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        return try withCompileCacheLock(cacheRoot: root) {
            try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: cached.path) {
                do { return try MLModel(contentsOf: cached, configuration: configuration) }
                catch {
                    throw EmbeddingError.modelNotLoaded(
                        reason: "Compiled artifact \(cached.path) failed to load: \(error). Repair this artifact through Doctor.")
                }
            }

            let compiled = try MLModel.compileModel(at: packageURL)
            let staging = cacheDir.appendingPathComponent(
                ".\(UUID().uuidString).mlmodelc",
                isDirectory: true
            )
            defer { try? fm.removeItem(at: staging) }
            try fm.moveItem(at: compiled, to: staging)
            try fm.moveItem(at: staging, to: cached)
            let model: MLModel
            do { model = try MLModel(contentsOf: cached, configuration: configuration) }
            catch {
                throw EmbeddingError.modelNotLoaded(reason: "Compiled artifact \(cached.path) failed to load: \(error). Repair this artifact through Doctor.")
            }
            retainCurrentAndNewest(in: cacheDir, keeping: cached, maximumEntries: 2) { $0.pathExtension == "mlmodelc" }
            retainCurrentAndNewest(in: cacheDir.deletingLastPathComponent(), keeping: cacheDir, maximumEntries: 1) {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            return model
        }
    }

    static func compileCacheDirectory(
        packageURL: URL,
        artifactDigest: String
    ) throws -> URL {
        let base = packageURL.deletingPathExtension().lastPathComponent
        let osKey = sanitizedCacheComponent(operatingSystemCacheKey())
        let digest = sanitizedCacheComponent(artifactDigest)
        return try compileCacheRoot()
            .appendingPathComponent(base, isDirectory: true)
            .appendingPathComponent(osKey, isDirectory: true)
            .appendingPathComponent("\(digest).mlmodelc", isDirectory: true)
    }

    static func compileCacheRoot() throws -> URL {
        let base = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return base
            .appendingPathComponent(InstallPaths.current.name("NativeAgent"), isDirectory: true)
            .appendingPathComponent("coreml-compiled-v2", isDirectory: true)
    }

    static func operatingSystemCacheKey() -> String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let build = systemBuildVersion() ?? "unknown-build"
        return "macos-\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)-\(build)"
    }

    private static func systemBuildVersion() -> String? {
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/SystemVersion.plist")
        guard let data = try? Data(contentsOf: url),
              let plist = try? unsafe PropertyListSerialization.propertyList(from: data, format: nil),
              let dictionary = plist as? [String: Any]
        else { return nil }
        return dictionary["ProductBuildVersion"] as? String
    }

    private static func sanitizedCacheComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let scalars = value.unicodeScalars.map { allowed.contains($0) ? Character(String($0)) : "-" }
        return String(scalars)
    }

    static func retainCurrentAndNewest(
        in directory: URL,
        keeping current: URL,
        maximumEntries: Int,
        fileManager fm: FileManager = .default,
        matching predicate: (URL) -> Bool
    ) {
        guard maximumEntries > 0,
              let entries = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
              )
        else { return }
        let candidates = entries.filter(predicate)
            .sorted {
                if $0.standardizedFileURL == current.standardizedFileURL { return true }
                if $1.standardizedFileURL == current.standardizedFileURL { return false }
                let lhs = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rhs = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lhs > rhs
            }
        for stale in candidates.dropFirst(maximumEntries) {
            try? fm.removeItem(at: stale)
        }
    }

    private static func withCompileCacheLock<T>(cacheRoot: URL, body: () throws -> T) throws -> T {
        let lockPath = cacheRoot.appendingPathComponent(".compile.lock").path
        let descriptor = unsafe open(lockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else {
            throw CocoaError(.fileLocking)
        }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }

    public static func bundled(extrasRoot: URL? = nil) throws -> CoreMLEmbeddingProvider {
        let installed = try installedExtrasModel(root: extrasRoot)
        return try CoreMLEmbeddingProvider(
            modelURL: installed.modelURL,
            vocabURL: installed.vocabURL,
            dimensions: installed.dimensions,
            modelId: installed.modelID
        )
    }

    public struct InstalledExtrasModel: Sendable, Equatable {
        public let modelURL: URL
        public let vocabURL: URL
        public let modelID: String
        public let dimensions: Int
    }

    public static func installedExtrasModel(root: URL?) throws -> InstalledExtrasModel {
        _ = try EmbeddingModelDownload.configuredDescriptor()
        if let root,
           let installed = try extrasModel(inDirectory: root
               .appendingPathComponent("extras", isDirectory: true)
               .appendingPathComponent("coreml", isDirectory: true)) {
            return installed
        }
        if let resources = Bundle.main.resourceURL,
           let shipped = try extrasModel(inDirectory: resources.appendingPathComponent("embedding", isDirectory: true)) {
            return shipped
        }
        let shippedManifest = (Bundle.main.resourceURL ?? Bundle.main.bundleURL)
            .appendingPathComponent("embedding/embedding.json")
        let dataLocation = root.map { " Also checked \($0.appendingPathComponent("extras/coreml/embedding.json").path)." } ?? ""
        throw EmbeddingError.installedModelUnusable(
            manifest: shippedManifest.path,
            reason: "\(bundledModelID) is missing: embedding.json, embedding.mlpackage and vocab.txt are required.\(dataLocation)"
        )
    }

    static func extrasModel(inDirectory dir: URL) throws -> InstalledExtrasModel? {
        let manifest = dir.appendingPathComponent("embedding.json")
        func unusable(_ reason: String) -> EmbeddingError {
            .installedModelUnusable(manifest: manifest.path, reason: reason)
        }
        var info = stat()
        if unsafe lstat(manifest.path, &info) != 0 {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw unusable("embedding.json cannot be checked: \(unsafe String(cString: strerror(errno)))")
        }
        guard let data = try? Data(contentsOf: manifest),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw unusable("embedding.json is not readable JSON") }
        guard let model = object["model"] as? String, !model.isEmpty,
              let vocab = object["vocab"] as? String, !vocab.isEmpty,
              let modelID = object["model_id"] as? String, !modelID.isEmpty,
              let dimensions = object["dimensions"] as? Int, dimensions > 0
        else { throw unusable("embedding.json needs model, vocab, model_id and dimensions") }
        guard modelID == bundledModelID, dimensions == bundledDimensions
        else { throw unusable("embedding.json must select \(bundledModelID), \(bundledDimensions) dimensions; found \(modelID), \(dimensions) dimensions") }
        guard !model.contains("/"), !vocab.contains("/")
        else { throw unusable("model and vocab must be file names beside embedding.json") }
        let modelURL = dir.appendingPathComponent(model)
        let vocabURL = dir.appendingPathComponent(vocab)
        guard allowedModelExtensions.contains(modelURL.pathExtension.lowercased())
        else { throw unusable("\(model) is not a Core ML model package") }
        guard FileManager.default.fileExists(atPath: modelURL.path)
        else { throw unusable("\(model) is missing") }
        guard FileManager.default.fileExists(atPath: vocabURL.path)
        else { throw unusable("\(vocab) is missing") }
        let base = dir.resolvingSymlinksInPath().path
        guard [modelURL, vocabURL].allSatisfy({ NativeAgentWorkspaceRoot.relativePath($0.resolvingSymlinksInPath().path, under: base)?.isEmpty == false })
        else { throw unusable("\(model) or \(vocab) resolves outside \(dir.path)") }
        return InstalledExtrasModel(modelURL: modelURL, vocabURL: vocabURL, modelID: modelID, dimensions: dimensions)
    }

    public static func bundledEmbeddingEpoch(extrasRoot: URL? = nil) throws -> MemoryEmbeddingEpoch {
        let installed = try installedExtrasModel(root: extrasRoot)
        let fingerprint = try extrasFingerprint(installed)
        let cached = cachedExtrasEpoch.withLock { $0.flatMap { $0.fingerprint == fingerprint ? $0 : nil } }
        if let epoch = cached?.epoch { return epoch }
        let digest = try cached?.digest ?? keptArtifactDigest(installed, fingerprint: fingerprint)
        let resolvedEpoch = try epoch(
            vocabURL: installed.vocabURL,
            dimensions: installed.dimensions,
            modelID: installed.modelID,
            maximumSequenceLength: 128,
            modelArtifactDigest: digest
        )
        cachedExtrasEpoch.withLock { $0 = (fingerprint, digest, resolvedEpoch) }
        return resolvedEpoch
    }

    @concurrent public func embed(_ texts: [String]) async throws -> [[Float]] {
        try await embed(texts.map { tokenizer.encode($0, maxLength: maxSeqLength) })
    }

    public func passages(of text: String) -> MemoryPassageSplit? {
        tokenizer.passages(of: text, maxLength: maxSeqLength).map { MemoryPassageSplit(epoch: embeddingEpoch, ranges: $0) }
    }

    func passages(of text: String, behind instruction: String) -> [Range<String.Index>] {
        tokenizer.passages(of: text, maxLength: maxSeqLength - tokenizer.length(of: instruction, maxLength: maxSeqLength)) ?? []
    }

    private func embed(_ encoded: [(inputIds: [Int], attentionMask: [Int])]) async throws -> [[Float]] {
        var inputs: [MLFeatureProvider] = []
        var masks: [[Int]] = []
        inputs.reserveCapacity(encoded.count)
        for (ids, mask) in encoded {
            let inputArr = try Self.inputTensor(ids, length: maxSeqLength)
            let maskArr = try Self.inputTensor(mask, length: maxSeqLength)
            do {
                inputs.append(try MLDictionaryFeatureProvider(dictionary: [
                    "input_ids": MLFeatureValue(multiArray: inputArr),
                    "attention_mask": MLFeatureValue(multiArray: maskArr),
                ]))
            } catch {
                throw EmbeddingError.modelNotLoaded(reason: "could not build input feature provider: \(error)")
            }
            masks.append(mask)
        }
        guard !inputs.isEmpty else { return [] }
        let outputs: MLBatchProvider
        do {
            outputs = try mlModel.predictions(
                from: MLArrayBatchProvider(array: inputs), options: MLPredictionOptions()
            )
        } catch {
            throw EmbeddingError.modelNotLoaded(reason: "CoreML prediction failed: \(error)")
        }
        guard outputs.count == inputs.count else {
            throw EmbeddingError.modelNotLoaded(reason: "CoreML returned \(outputs.count) predictions for \(inputs.count) inputs")
        }
        var results: [[Float]] = []
        results.reserveCapacity(encoded.count)
        for index in 0..<outputs.count {
            let out = outputs.features(at: index)
            let mask = masks[index]
            guard let arr = out.featureValue(for: "embedding")?.multiArrayValue,
                  let vec = try Self.meanPoolAndNormalize(arr, mask: mask, dim: dimensions) else {
                throw EmbeddingError.modelNotLoaded(reason: "CoreML output embedding is missing or has an unexpected shape (dim=\(dimensions))")
            }
            results.append(vec)
        }
        return results
    }

    private static func inputTensor(_ values: [Int], length: Int) throws -> MLMultiArray {
        guard length > 0, values.count == length else {
            throw EmbeddingError.modelNotLoaded(reason: "tokenizer returned an unexpected input length")
        }
        let array = try MLMultiArray(shape: [1, NSNumber(value: length)], dataType: .int32)
        try unsafe array.withUnsafeMutableBytes { bytes, strides in
            guard array.dataType == .int32, strides.count == 2, strides[1] == 1,
                  bytes.count / MemoryLayout<Int32>.stride >= length else {
                throw EmbeddingError.modelNotLoaded(reason: "expected a contiguous Int32 input tensor")
            }
            let elements = unsafe bytes.bindMemory(to: Int32.self)
            for index in values.indices {
                guard let value = Int32(exactly: values[index]) else {
                    throw EmbeddingError.modelNotLoaded(reason: "tokenizer value exceeds Int32")
                }
                unsafe elements[index] = value
            }
        }
        return array
    }

    private static func meanPoolAndNormalize(_ array: MLMultiArray, mask: [Int], dim: Int) throws -> [Float]? {
        let shape = array.shape.map(\.intValue)
        let pooled = shape == [1, dim] || shape == [dim]
        guard dim > 0, pooled || shape == [1, mask.count, dim] else { return nil }
        let tokens = pooled ? 1 : mask.count
        return try unsafe array.withUnsafeBytes { bytes in
            let strides = array.strides.map(\.intValue)
            guard tokens > 0, strides.count == shape.count, strides.last == 1,
                  pooled || strides[1] == dim else {
                throw EmbeddingError.modelNotLoaded(reason: "expected contiguous embedding output rows")
            }
            let elementSize: Int
            switch array.dataType {
            case .float16: elementSize = 2
            case .float32: elementSize = MemoryLayout<Float>.stride
            case .double: elementSize = MemoryLayout<Double>.stride
            default: throw EmbeddingError.modelNotLoaded(reason: "expected a floating-point embedding output")
            }
            guard bytes.count / elementSize / dim >= tokens, let base = bytes.baseAddress else {
                throw EmbeddingError.modelNotLoaded(reason: "embedding output buffer is too short for its shape")
            }
            func pool(_ elements: UnsafeBufferPointer<Float>) throws -> [Float] {
                if pooled { return try unsafe l2norm(Array(elements.prefix(dim))) }
                var sum = [Float](repeating: 0, count: dim)
                var count: Float = 0
                sum.withUnsafeMutableBufferPointer { result in
                    for token in mask.indices where mask[token] != 0 {
                        let row = unsafe elements.baseAddress! + token * dim
                        unsafe vDSP_vadd(result.baseAddress!, 1, row, 1, result.baseAddress!, 1, vDSP_Length(dim))
                        count += 1
                    }
                }
                if count > 0 {
                    for component in sum.indices { sum[component] /= count }
                }
                return try l2norm(sum)
            }
            if array.dataType == .float32 { return try unsafe pool(bytes.bindMemory(to: Float.self)) }
            var floats = [Float](repeating: 0, count: dim * tokens)
            if array.dataType == .float16 {
                let status = floats.withUnsafeMutableBytes { dest in
                    var input = unsafe vImage_Buffer(data: UnsafeMutableRawPointer(mutating: base), height: vImagePixelCount(tokens),
                                              width: vImagePixelCount(dim), rowBytes: dim * elementSize)
                    var output = unsafe vImage_Buffer(data: dest.baseAddress, height: input.height, width: input.width,
                                               rowBytes: dim * MemoryLayout<Float>.stride)
                    return unsafe vImageConvert_Planar16FtoPlanarF(&input, &output, vImage_Flags(kvImageNoFlags))
                }
                guard status == kvImageNoError else {
                    throw EmbeddingError.modelNotLoaded(reason: "Float16 embedding conversion failed (\(status))")
                }
            } else {
                unsafe vDSP_vdpsp(bytes.bindMemory(to: Double.self).baseAddress!, 1, &floats, 1, vDSP_Length(dim * tokens))
            }
            return try floats.withUnsafeBufferPointer { try unsafe pool($0) }
        }
    }

    private static func l2norm(_ v: [Float]) throws -> [Float] {
        let wide = vDSP.floatToDouble(v)
        let normalized = vDSP.doubleToFloat(vDSP.divide(wide, vDSP.sumOfSquares(wide).squareRoot()))
        do { try VectorMath.requireUsable(normalized) } catch {
            throw EmbeddingError.modelNotLoaded(reason: "CoreML returned numbers that are not an embedding: \(error.localizedDescription)")
        }
        return normalized
    }
}
