import CoreFoundation
import Darwin
import Foundation
import JavaScriptCore
import SenseCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `JavaScriptProgramRuntime.swift` | JavaScriptCore context lifetime, source leases, bounded execution and the view of what a script returned, its calls closed first and only its own fields taken into the ending written here: the whole text behind a piece cut in the middle of a sentence, the value behind a field read in the wrong place |

@safe final class JavaScriptProgramRuntime {
    private typealias ShouldTerminate = @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool
    private typealias SetTimeLimit = @convention(c) (JSContextGroupRef, Double, ShouldTerminate?, UnsafeMutableRawPointer?) -> Void
    private typealias ClearTimeLimit = @convention(c) (JSContextGroupRef) -> Void
    private static let setTimeLimit = unsafe dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupSetExecutionTimeLimit")
        .map { unsafe unsafeBitCast($0, to: SetTimeLimit.self) }
    private static let clearTimeLimit = unsafe dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupClearExecutionTimeLimit")
        .map { unsafe unsafeBitCast($0, to: ClearTimeLimit.self) }
    private static let expired: ShouldTerminate = { context, cell in
        guard let context = unsafe context, let cell = unsafe cell, let setTimeLimit = unsafe JavaScriptProgramRuntime.setTimeLimit,
              let group = unsafe JSContextGetGroup(JSContextGetGlobalContext(context)) else { return true }
        let progress = unsafe Unmanaged<ProgressWindow>.fromOpaque(cell).takeUnretainedValue()
        if let failure = JavaScriptProgramRuntime.memoryFailure() { progress.io.fatal(id: progress.id, failure) }
        if progress.expired { return true }
        unsafe setTimeLimit(group, 0.25, JavaScriptProgramRuntime.expired, cell)
        return false
    }

    final class ProgressWindow {
        let io: PlugIO
        var id = 0
        var window: ProgramProgressWindow?
        var kind = OwnedProgram.Kind.sense
        private var replyStarted: ContinuousClock.Instant?
        var expired: Bool {
            guard let window, replyStarted == nil else { return false }
            return ContinuousClock.now >= window.deadline
        }
        init(io: PlugIO) { self.io = io }
        func begin(id: Int, seconds: Double?, kind: OwnedProgram.Kind) {
            self.id = id; self.kind = kind; window = seconds.map(ProgramProgressWindow.init(seconds:))
            replyStarted = nil
        }
        func suspendForReply() { replyStarted = .now }
        func resumeAfterReply() {
            if let replyStarted { window?.resume(after: replyStarted) }
            replyStarted = nil
        }
        func record(mark: Double? = nil) throws {
            window?.renew()
            if let mark { try io.send(["id": id, "type": "progress", "n": mark]) }
        }
    }

    static let memoryLimit: UInt64? = {
        guard let i = CommandLine.arguments.firstIndex(of: "--memory-bytes"),
              i + 1 < CommandLine.arguments.count else { return nil }
        return UInt64(CommandLine.arguments[i + 1])
    }()

    static func memoryFailure() -> SenseFailure? {
        var info = task_vm_info_data_t()
        info.phys_footprint = .max
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let capacity = Int(count)
        let result = withUnsafeMutablePointer(to: &info) {
            unsafe $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                unsafe task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS, info.phys_footprint != .max, let memoryLimit else {
            return SenseFailure(code: "resource_unavailable", message: "Helper footprint is unavailable.")
        }
        guard info.phys_footprint <= memoryLimit else {
            return SenseFailure(code: "resource_limit", message: "Helper exceeded its memory cap.")
        }
        return nil
    }

    static let callback: JSObjectCallAsFunctionCallback = { ctx, _, owner, count, args, exception in
        guard let ctx = unsafe ctx, let owner = unsafe owner, let pointer = unsafe JSObjectGetPrivate(owner) else { return nil }
        let runtime = unsafe Unmanaged<JavaScriptProgramRuntime>.fromOpaque(pointer).takeUnretainedValue()
        guard let context = runtime.context,
              let args, count >= 1, let type = unsafe JSValue(jsValueRef: args[0], in: context)?.toString() else { return nil }
        do {
            guard runtime.acceptingCalls, count >= 2 else { throw runtime.failure("bad_input", "Missing bridge argument.") }
            return try unsafe runtime.invoke(type, count: count, args: args, in: context)
        } catch {
            let failed = SenseFailure(error, code: "bad_output")
            if !["utf8", "text", "inflate", "crc32"].contains(type) || ["resource_unavailable", "resource_limit"].contains(failed.code) {
                runtime.latched = failed
            }
            let fault = JSValue(newErrorFromMessage: failed.message, in: context)
            fault?.setValue(failed.code, forProperty: "code")
            fault?.setValue(failed.code, forProperty: "reason")
            unsafe exception?.pointee = fault?.jsValueRef
            return unsafe JSValueMakeUndefined(ctx)
        }
    }

    private var acceptingCalls = false
    var admittedNames: [String: [String]] = [:]

    final class Namespace {
        weak var runtime: JavaScriptProgramRuntime?
        let path: String
        init(_ runtime: JavaScriptProgramRuntime, _ path: String) { self.runtime = runtime; self.path = path }
    }

    var bindingFactory: JSValue?
    var bindings: [String: JSValue] = [:]
    var builtinNames: Set<String> = []
    private(set) lazy var namespaceClass: JSClassRef = {
        var definition = kJSClassDefinitionEmpty
        definition.finalize = { object in
            if let ptr = unsafe JSObjectGetPrivate(object) { unsafe Unmanaged<Namespace>.fromOpaque(ptr).release() }
        }
        definition.getProperty = { ctx, object, property, exception in
            guard let ctx = unsafe ctx, let object = unsafe object, let ptr = unsafe JSObjectGetPrivate(object), let property,
                  let name = unsafe JSStringCopyCFString(nil, property) else { return nil }
            let namespace = unsafe Unmanaged<Namespace>.fromOpaque(ptr).takeUnretainedValue()
            guard let runtime = namespace.runtime, runtime.acceptingCalls, let context = runtime.context else { return nil }
            do { return try unsafe runtime.member(in: namespace.path, named: name as String, context: context)?.jsValueRef }
            catch {
                let failed = SenseFailure(error)
                runtime.latched = failed
                unsafe exception?.pointee = JSValue(newErrorFromMessage: failed.message, in: context)?.jsValueRef
                return unsafe JSValueMakeUndefined(ctx)
            }
        }
        return unsafe JSClassCreate(&definition)
    }()

    let io: PlugIO
    private struct Binding {
        let id: String
        let program: OwnedProgram
        let fresh: Bool
        let source: String
        let kit: String
        let callLines: [String: Int]

        init(id: String, program: OwnedProgram, fresh: Bool) throws {
            self.id = id
            self.program = program
            self.fresh = fresh
            source = program.entry == .functionBody ? "(function () {" + program.source + "\n})" : program.source
            kit = try JavaScriptProgramRuntime.resource(SenseSandboxProfile.partLibrary)
            if let sealed = program.analysis?.callLines {
                callLines = sealed
            } else {
                let analyzer = try ProgramAnalyzer().function()
                let locations = analyzer.invokeMethod("locations", withArguments: [source])
                guard analyzer.context.exception == nil, let lines = locations?.toDictionary() as? [String: Int] else {
                    throw SenseFailure(code: "analysis_failed", message: "Could not read program call locations.")
                }
                callLines = lines
            }
        }
    }
    private var binding: Binding?
    private var syntaxPassed = false
    private var sense: OwnedProgram?
    var program: OwnedProgram? { binding?.program ?? sense }
    var callLines: [String: Int]? { binding?.callLines }
    let progress: ProgressWindow
    private var progressCell: UnsafeMutableRawPointer { unsafe Unmanaged.passUnretained(progress).toOpaque() }
    private var context: JSContext?
    private var body: JSValue?
    private var callProgram: JSValue?
    private var updateInput: JSValue?
    private var view: JSValue?
    private var written: JSValue?
    private var record: SenseRecord?
    var id = 0
    var callID = 0
    private var entryProgress = SenseEntryProgress()
    private var entryType = ""
    private var address: String?
    private struct Material {
        let json: Data
        let isFile: Bool
        var bytes: NSMutableData?
    }
    private var initialMaterial: Material?
    private var published = false
    private var subscribed = false
    var logBytes = 0
    private var thrown: JSValue?
    private var latched: SenseFailure?

    init(io: PlugIO) {
        self.io = io; progress = ProgressWindow(io: io)
    }

    deinit {
        unsafe JSClassRelease(namespaceClass)
        if let context, let group = unsafe JSContextGetGroup(context.jsGlobalContextRef) { unsafe Self.clearTimeLimit?(group) }
    }

    func run(_ message: [String: Any]) throws {
        acceptingCalls = true
        defer { acceptingCalls = false }
        if let failure = Self.memoryFailure() { throw failure }
        switch message["type"] as? String {
        case "bind":
            guard program == nil, let id = message["binding"] as? String, !id.isEmpty,
                  let fresh = message["freshContext"] as? Bool else {
                throw failure("bad_input", "A program binds once on an unused helper.")
            }
            let decoded = try definition(message)
            guard decoded.kind != .sense, fresh || decoded.isResident && decoded.kind != .turn else {
                throw failure("bad_input", "Invalid program or realm for this binding.")
            }
            let bound = try autoreleasepool { try Binding(id: id, program: decoded, fresh: fresh) }
            binding = bound
            try runProgram(bound, message: message)
        case "step":
            guard let binding, syntaxPassed, message["binding"] as? String == binding.id,
                  message["program"] == nil, message["freshContext"] == nil else {
                throw failure("bad_input", "A step requires its existing program binding.")
            }
            try runProgram(binding, message: message)
        case "run":
            let decoded = try definition(message)
            guard binding == nil, decoded.kind == .sense, sense == nil || sense == decoded else {
                throw failure("bad_input", "A sense helper cannot switch its program identity or source.")
            }
            sense = decoded
            try runSense(message)
        case "changed": try runSense(message)
        default: throw failure("bad_input", "Unknown program request.")
        }
    }

    private func definition(_ message: [String: Any]) throws -> OwnedProgram {
        guard let raw = message["program"] as? [String: Any] else {
            throw failure("bad_input", "JavaScript run requires its exact owned program.")
        }
        let decoded = try JSONDecoder().decode(OwnedProgram.self, from: JSONValue(fromFoundation: raw).serializedData(pretty: false))
        try decoded.validate()
        return decoded
    }

    private func runSense(_ message: [String: Any]) throws {
        guard let program, program.kind == .sense, let runID = message["id"] as? Int else {
            throw failure("bad_input", "Sense run requires its owned program and an integer id.")
        }
        id = runID; callID = 0; published = false; logBytes = 0; thrown = nil; latched = nil
        progress.begin(id: id, seconds: nil, kind: .sense)
        entryProgress = SenseEntryProgress()
        if message["type"] as? String == "changed" {
            guard subscribed, context != nil, let material = message["material"] as? [String: Any] else {
                throw failure("bad_input", "Sense change requires an active source subscription and material.")
            }
            entryType = "changed"; address = nil; initialMaterial = try checkedMaterial(material)
        } else {
            guard let rawRecord = message["sense"] as? [String: Any],
                  let request = message["request"] as? [String: Any],
                  let kind = request["type"] as? String, ["read", "act", "watch", "event"].contains(kind) else {
                throw failure("bad_input", "Sense run requires sense and request.")
            }
            let decoded = try JSONDecoder().decode(SenseRecord.self, from: JSONValue(fromFoundation: rawRecord).serializedData(pretty: false))
            guard decoded.language == .javascript else { throw failure("unsupported", "JSC requires a JavaScript sense.") }
            guard program.id == decoded.id, Int(program.version) == decoded.version, program.reach == decoded.reach else {
                throw failure("bad_input", "Sense program does not match its record.")
            }
            if let record {
                guard record.id == decoded.id, record.version == decoded.version,
                      record.corner == decoded.corner, record.mode == decoded.mode,
                      record.reach == decoded.reach else {
                    throw failure("bad_input", "A helper cannot switch its sense identity.")
                }
            } else { record = decoded }
            entryType = kind; address = request["address"] as? String
            if kind == "act" {
                guard request["verb"] is String, address != nil else { throw failure("bad_input", "Sense act requires verb and address.") }
            }
            if kind == "watch", decoded.mode != .live { throw failure("bad_input", "Only live senses can watch.") }
            initialMaterial = try (message["material"] as? [String: Any]).map(checkedMaterial)
        }
        if context == nil {
            let created = try createContext(program: program, inputJSON: nil)
            if thrown == nil { created.evaluateScript(program.source, withSourceURL: URL(string: "sense-entry.js")) }
            if thrown == nil, entry("read", in: created).map({ isFunction($0, in: created) }) != true {
                throw failure("bad_output", "Sense must define read(request).")
            }
        }
        guard let context else { throw failure("unsupported", "JavaScript context is unavailable.") }
        try checkException()
        var entryFailure: SenseFailure?
        do throws(SenseFailure) { try callSenseEntry(in: context, request: message["request"] as? [String: Any] ?? [:]) }
        catch let failure {
            if failure.code == "resource_limit" || failure.code == "resource_unavailable" { throw failure }
            entryFailure = failure
        }
        acceptingCalls = false
        _ = CFRunLoopRunInMode(.defaultMode, 0, false)
        initialMaterial = nil
        JSGarbageCollect(context.jsGlobalContextRef)
        if let failure = Self.memoryFailure() { throw failure }
        if let entryFailure { io.fail(id: id, entryFailure, entry: true) }
        else { try io.send(["id": id, "type": "done"]) }
    }

    private func entry(_ name: String, in context: JSContext) -> JSValue? {
        if context.globalObject.hasProperty(name) { return context.objectForKeyedSubscript(name) }
        return context.evaluateScript("typeof \(name) === 'undefined' ? undefined : \(name)")
    }

    private func callSenseEntry(in context: JSContext, request: [String: Any]) throws(SenseFailure) {
        guard let function = entry(entryType, in: context), !function.isUndefined,
              isFunction(function, in: context) else {
            throw failure("unsupported", "Sense does not define \(entryType)(request).")
        }
        if entryType == "changed" {
            let converted = context.evaluateScript("sense.source.read()")
            try checkException()
            guard let converted else { throw failure("bad_input", "Missing changed material.") }
            let result = function.call(withArguments: [converted])
            try finish(result)
            return
        }
        let result = function.call(withArguments: [request])
        try finish(result)
    }

    static func resource(_ name: String) throws -> String {
        let installed = SenseSandboxProfile.resources(for: URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL)
        #if SWIFT_PACKAGE
        let root = FileManager.default.fileExists(atPath: installed.path) ? installed : Bundle.module.bundleURL.appendingPathComponent("Senses")
        #else
        let root = installed
        #endif
        return try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
    }

    private func createContext(
        program: OwnedProgram,
        inputJSON: String?,
        home: String? = nil,
        workspace: String? = nil,
        dataRoot: String? = nil,
        measurementSystem: String? = nil,
        locale: String? = nil
    ) throws -> JSContext {
        guard let created = JSContext(virtualMachine: JSVirtualMachine()),
              let group = unsafe JSContextGetGroup(created.jsGlobalContextRef) else {
            throw failure("unsupported", "JavaScriptCore did not start.")
        }
        context = created
        created.exceptionHandler = { [weak self] _, exception in self?.thrown = exception }
        let kind = program.kind
        if kind != .sense {
            guard let setTimeLimit = unsafe Self.setTimeLimit, Self.clearTimeLimit != nil else {
                throw failure("unsupported", "JavaScript execution time limits are unavailable.")
            }
            unsafe setTimeLimit(group, 0.25, Self.expired, progressCell)
        }
        let call = try installBridge(in: created)
        if kind == .sense {
            created.setObject(call, forKeyedSubscript: "__senseCall" as NSString)
            created.evaluateScript(try Self.resource("sense.js"), withSourceURL: URL(string: "sense-sdk.js"))
            created.globalObject.deleteProperty("__senseCall")
        } else {
            var settings: [String: Any] = ["part": program.isPart, "strict": program.isStrict, "turn": kind == .turn,
                "follows": kind == .script && program.entry == .functionBody && !program.isPart,
                "optionKeys": OwnedProgram.Calls.optionKeys, "requestKeys": OwnedProgram.Calls.requestKeys,
                "files": OwnedProgramRunner.hostFilePrimitives.sorted(), "pastAction": OwnedProgramRunner.pastCallsAction]
            if program.isPart {
                guard let home, let workspace, let dataRoot, let measurementSystem, let locale else {
                    throw failure("bad_input", "An ability requires its home, workspace, data paths, measurement system and locale from the app.")
                }
                settings["home"] = home; settings["workspace"] = workspace
                settings["dataRoot"] = dataRoot; settings["measurementSystem"] = measurementSystem
                settings["locale"] = locale
            }
            if let inputJSON { settings["input"] = inputJSON }
            guard let binding else { throw failure("bad_input", "Missing program binding.") }
            let installer = created.evaluateScript(binding.kit, withSourceURL: URL(string: "part-kit.js"))
            if thrown == nil {
                let installed = installer?.call(withArguments: [namespace("", created), call, settings])
                guard let names = installed?.objectForKeyedSubscript("names")?.toArray() as? [String],
                      let factory = installed?.objectForKeyedSubscript("member"), isFunction(factory, in: created) else {
                    throw failure("engine_start_failed", "Could not install program bindings: \(thrown?.toString() ?? "missing member factory").")
                }
                builtinNames = Set(names)
                bindingFactory = factory
                view = installed?.objectForKeyedSubscript("view")
                written = installed?.objectForKeyedSubscript("written")
                if inputJSON != nil { updateInput = installed?.objectForKeyedSubscript("update") }
                if program.isPart, let host = try member(in: "", named: "host", context: created) {
                    created.globalObject.defineProperty("host", descriptor: ["value": host])
                }
            }
        }
        if thrown == nil, kind == .sense {
            let libraries = try SenseSandboxProfile.senseLibraries.map { try Self.resource($0) }.joined(separator: "\n")
            created.evaluateScript("""
                (() => {
                \(libraries)
                for (const [name, library] of Object.entries({NativeKit, SenseZip, SenseXML, SenseXml: SenseXML, SenseDocuments, SenseIWork, SenseRTF})) {
                    globalThis[name] = Object.freeze(library);
                }
                })()
                """)
        }
        if kind != .sense, thrown == nil {
            callProgram = created.evaluateScript("""
                (function (resolve) {
                  return function (entry, args) {
                    var state = {status: 0};
                    try {
                      var out = entry.apply(undefined, args);
                      if (out === null || (typeof out !== "object" && typeof out !== "function") || typeof out.then !== "function") {
                        state.value = out; state.status = 1;
                      } else {
                        resolve(out).then(function (value) {
                          state.value = value; state.status = 1;
                        }, function (error) {
                          state.error = error; state.status = 2;
                        });
                      }
                    } catch (error) { state.error = error; state.status = 2; }
                    return state;
                  };
                })(Promise.resolve.bind(Promise))
                """)
        }
        return created
    }

    private func runProgram(_ bound: Binding, message: [String: Any]) throws {
        let fresh = bound.fresh
        guard !fresh || context == nil else {
            throw failure("bad_input", "A pooled run requires an empty realm.")
        }
        weak var retired: JSContext?
        weak var retiredVM: JSVirtualMachine?
        let done = try autoreleasepool {
            let result = try evaluate(bound, message: message)
            acceptingCalls = false
            _ = CFRunLoopRunInMode(.defaultMode, 0, false)
            if fresh {
                retired = context
                retiredVM = context?.virtualMachine
                body = nil; callProgram = nil; updateInput = nil; view = nil; written = nil; thrown = nil; latched = nil
                bindings.removeAll(); bindingFactory = nil
                admittedNames.removeAll()
            }
            if let context { unsafe JSGarbageCollect(context.jsGlobalContextRef) }
            if fresh {
                context = nil
                id = 0; callID = 0; logBytes = 0
                progress.begin(id: 0, seconds: nil, kind: bound.program.kind)
            }
            return result
        }
        guard retired == nil, retiredVM == nil else { throw failure("realm_retained", "A pooled JavaScript realm survived its run.") }
        if let failure = Self.memoryFailure() { throw failure }
        try io.send(done)
    }

    private func evaluate(_ bound: Binding, message: [String: Any]) throws -> [String: Any] {
        let program = bound.program
        guard (context == nil || program.isResident), let runID = message["id"] as? Int else {
            throw failure("bad_input", "Program requires an available helper and an integer id.")
        }
        id = runID; callID = 0; logBytes = 0; thrown = nil; latched = nil
        progress.begin(id: id, seconds: program.seconds, kind: program.kind)
        let inputJSON: String?
        if let payload = message["payload"] {
            guard let data = payload as? Data, data.count <= program.inputLimit, data.first == UInt8(ascii: "{"),
                  let text = String(data: data, encoding: .utf8) else {
                throw failure("invalid_input", "Program input requires a bounded JSON object.")
            }
            inputJSON = text
        } else {
            guard program.kind != .turn else { throw failure("invalid_input", "A turn step requires input.") }
            inputJSON = [.run, .verbs, .face].contains(program.entry) ? "{}" : nil
        }
        let fresh = context == nil
        if fresh {
            _ = try createContext(
                program: program,
                inputJSON: inputJSON,
                home: message["home"] as? String,
                workspace: message["workspace"] as? String,
                dataRoot: message["dataRoot"] as? String,
                measurementSystem: message["measurementSystem"] as? String,
                locale: message["locale"] as? String
            )
        }
        guard let context, let group = unsafe JSContextGetGroup(context.jsGlobalContextRef), let setTimeLimit = unsafe Self.setTimeLimit else {
            throw failure("unsupported", "JavaScript context is unavailable.")
        }
        unsafe setTimeLimit(group, 0.25, Self.expired, progressCell)
        defer { unsafe Self.clearTimeLimit?(group) }
        if !fresh, let inputJSON { updateInput?.call(withArguments: [inputJSON]) }
        try checkExecution()
        if let thrown {
            throw failure("engine_start_failed", "The script engine did not start: \(thrown)")
        }
        let reused = syntaxPassed
        if !syntaxPassed { syntaxPassed = try parses(bound.source) }
        if body == nil, program.entry == .functionBody {
            body = context.evaluateScript(bound.source, withSourceURL: URL(string: "app-script.js"))
        } else if body == nil {
            context.evaluateScript(bound.source, withSourceURL: URL(string: "app-script.js"))
            let entry = program.entry == .face ? "face" : "run"
            if program.entry == .verbs {
                body = context.evaluateScript("""
                    input => {
                        if (!Object.hasOwn(verbs, input.verb) || typeof verbs[input.verb] !== "function")
                            throw new TypeError("No handler for " + input.verb);
                        return verbs[input.verb](input);
                    }
                    """)
            } else if thrown == nil {
                body = self.entry(entry, in: context)
            }
            if thrown == nil, body.map({ isFunction($0, in: context) }) != true {
                throw failure("bad_output", "Owned program must define \(entry)(input).")
            }
        }
        let settled: JSValue?
        if thrown == nil, let body, let callProgram {
            let arguments: [Any] = [.run, .verbs, .face].contains(program.entry) ? [context.objectForKeyedSubscript("input")!] : []
            settled = callProgram.call(withArguments: [body, arguments])
        } else { settled = nil }
        try checkExecution()
        var done: [String: Any] = ["id": id, "type": "program_done"]
        if program.kind == .turn { done["programReused"] = reused }
        if thrown == nil, settled?.objectForKeyedSubscript("status")?.toInt32() == 2 {
            thrown = settled?.objectForKeyedSubscript("error")
        }
        if let thrown {
            done.merge(viewed(nil)) { _, shown in shown }
            var report = exception(thrown)
            if !syntaxPassed { report["syntax"] = true }
            done["exception"] = report
            return done
        }
        guard let settled else { throw failure("bad_output", "The program entry returned no settlement state.") }
        guard settled.objectForKeyedSubscript("status")?.toInt32() == 1 else {
            done["unreadableReturn"] = "Its Promise never settled: only app and host calls, which answer at once, can be awaited here."
            return done
        }
        let value = settled.objectForKeyedSubscript("value")
        var returned: String?
        if let value, !value.isUndefined {
            let json = context.objectForKeyedSubscript("JSON")?.invokeMethod("stringify", withArguments: [value, written].compactMap { $0 })
            try checkExecution()
            if thrown != nil || json?.isString != true {
                let detail = thrown != nil ? "The returned value could not be read: \((thrown?.toString() ?? "").prefix(300))"
                    : "The returned value has no JSON form (a function or a symbol)."
                done["unreadableReturn"] = detail
                return done
            }
            if let json, json.isString, let text = json.toString() {
                done["returned"] = try JSONValue.parse(Data(text.utf8)).foundationObject
                returned = text
            }
        }
        done.merge(viewed(returned)) { _, shown in shown }
        return done
    }

    private func viewed(_ returned: String?) -> [String: Any] {
        let cause = thrown
        acceptingCalls = false
        defer { thrown = cause }
        let sent: Any = returned.map { $0 as Any } ?? NSNull()
        guard let shown = view?.call(withArguments: [sent, cause ?? NSNull()]), shown.isString,
              let text = shown.toString(), case .object(let fields)? = try? JSONValue.parse(Data(text.utf8)) else { return [:] }
        let own: Set<String> = returned == nil ? ["more", "found", "holding"] : ["returned", "more", "found"]
        return fields.filter { own.contains($0.key) }.mapValues(\.foundationObject)
    }

    private func parses(_ source: String) throws -> Bool {
        guard let context, let script = unsafe JSStringCreateWithCFString(source as CFString) else {
            throw failure("engine_start_failed", "Could not check program syntax.")
        }
        defer { unsafe JSStringRelease(script) }
        return unsafe JSCheckScriptSyntax(context.jsGlobalContextRef, script, nil, 1, nil)
    }

    private func exception(_ value: JSValue) -> [String: Any] {
        var report: [String: Any] = ["message": String((value.toString() ?? "error").prefix(400))]
        for key in ["name", "reason"] {
            if let item = value.objectForKeyedSubscript(key), item.isString { report[key] = item.toString() }
        }
        let line = value.objectForKeyedSubscript("scriptLine").flatMap { $0.isNumber && $0.toInt32() > 0 ? Int($0.toInt32()) : nil }
            ?? scriptLine(in: value)
            ?? value.objectForKeyedSubscript("line").flatMap { $0.isNumber ? Int($0.toInt32()) : nil }
        if let line, line > 0 { report["line"] = line }
        if let n = value.objectForKeyedSubscript("callNumber"), n.isNumber { report["n"] = Int(n.toInt32()) }
        return report
    }

    private func scriptLine(in error: JSValue) -> Int? {
        guard let stack = error.objectForKeyedSubscript("stack"), stack.isString, let text = stack.toString(),
              let marker = text.range(of: "app-script.js:") else { return nil }
        return Int(text[marker.upperBound...].prefix(while: { $0.isASCII && $0.isNumber }))
    }

    func callerLine(in context: JSContext) -> Int {
        let location = JSValue(newErrorFromMessage: "", in: context)
        return location.flatMap { scriptLine(in: $0) } ?? 0
    }

    private func finish(_ result: JSValue?) throws(SenseFailure) {
        try checkException()
        if let result, result.isObject, let then = result.objectForKeyedSubscript("then"),
           let context, isFunction(then, in: context) {
            throw failure("bad_output", "Sense entry points must finish synchronously.")
        }
        if entryType == "read", !published { throw failure("bad_output", "Sense read returned without publishing a page.") }
    }

    func checkExecution() throws(SenseFailure) {
        if let latched { throw latched }
        if progress.expired { throw failure("timeout", "Owned program stalled without progress.") }
    }

    private func checkException() throws(SenseFailure) {
        try checkExecution()
        if let thrown {
            let message = String((thrown.toString() ?? "Sense threw an error.").prefix(1000))
            throw failure(message.contains("execution terminated") ? "timeout" : "javascript", message)
        }
    }

    func replyJSON(_ reply: [String: Any], in context: JSContext) throws(SenseFailure) -> JSValue {
        guard let data = reply["payload"] as? NSData else { throw failure("bad_frame", "Missing JSON reply payload.") }
        return try jsonValue(data as Data, in: context)
    }

    private func jsonValue(_ data: Data, in context: JSContext) throws(SenseFailure) -> JSValue {
        guard let text = String(data: data, encoding: .utf8),
              let string = unsafe JSStringCreateWithCFString(text as CFString) else { throw failure("bad_frame", "Invalid JSON reply payload.") }
        defer { unsafe JSStringRelease(string) }
        guard let value = unsafe JSValueMakeFromJSONString(context.jsGlobalContextRef, string) else { throw failure("bad_frame", "Invalid reply JSON.") }
        return unsafe JSValue(jsValueRef: value, in: context)
    }

    func senseCall(_ type: String, fields: JSValue, in context: JSContext) throws -> JSValueRef? {
        func payload() throws -> Data {
            let data = try unsafe jsonBytes(fields.jsValueRef, context: context)
            guard data.count <= 2 * 1024 * 1024 else { throw failure("output_limit", "Sense API call exceeds the 2 MiB JSON limit.") }
            return data
        }
        func header() -> [String: Any] {
            callID += 1
            return ["id": id, "callID": callID, "type": type]
        }
        guard let record else { throw failure("bad_output", "Sense call has no bound record.") }
        switch type {
        case "app_read", "act", "state_get", "state_set", "state_delete", "state_list", "state_cas":
            let data = try payload()
            guard type != "act" || entryType == "act" else {
                throw failure("bad_output", "Sense actions are allowed only while answering an act request.")
            }
            let response = type == "app_read" ? "app_reply" : type == "act" ? "act_reply" : "state_reply"
            return try unsafe replyJSON(exchange(header(), replyType: response, payload: data), in: context).jsValueRef
        case "publish", "notify", "present":
            let data = try payload()
            _ = try exchange(header(), replyType: type + "_reply", payload: data)
            if type == "publish" { published = true }
            if type != "present" { try progress.record() }
        case "source_watch":
            guard record.mode == .live else { throw failure("bad_output", "Only live senses can subscribe.") }
            var body = header()
            body["corner"] = record.corner.key
            guard try exchange(body, replyType: "source_reply")["subscribed"] as? Bool == true else {
                throw failure("source_unavailable", "Sense source subscription was not acknowledged.")
            }
            subscribed = true
        case "source_read":
            let target = fields.objectForKeyedSubscript("address")
            let requested: String?
            if target?.isNull == true { requested = address }
            else if target?.isString == true, let text = target?.toString() {
                _ = try payload()
                requested = text
            } else {
                let value = try JSONValue.parse(payload()).objectValue?["address"]
                guard value == .null || value?.stringValue != nil else { throw failure("bad_output", "Sense source address must be a string or null.") }
                requested = value?.stringValue ?? address
            }
            var body = header()
            let value: JSValue
            if let supplied = initialMaterial, requested == address {
                if supplied.isFile, supplied.bytes == nil {
                    body["type"] = "source_copy"
                    value = try sourceReply(body, in: context)
                } else {
                    value = try materialValue(supplied, in: context)
                    initialMaterial?.bytes = nil
                }
                if entryProgress.read(address: requested) {
                    try io.send(["id": id, "type": "progress", "readAddress": requested.map { $0 as Any } ?? NSNull()])
                    try progress.record()
                }
            } else {
                body["corner"] = record.corner.key
                body["address"] = requested.map { $0 as Any } ?? NSNull()
                value = try sourceReply(body, in: context)
                if entryProgress.read(address: requested) { try progress.record() }
            }
            return unsafe value.jsValueRef
        case "progress":
            let field = fields.objectForKeyedSubscript("n")
            let n: Double? = field?.isNull == true ? nil : (field?.isNumber == true ? field?.toDouble() : .nan)
            callID += 1
            if let mark = try entryProgress.advance(to: n) { try progress.record(mark: mark) }
        case "log":
            guard let field = fields.objectForKeyedSubscript("text"), field.isString, let text = field.toString() else {
                throw failure("bad_output", "Sense log requires text.")
            }
            guard logBytes + text.utf8.count <= 2048 else {
                _ = try payload()
                throw failure("bad_output", "Sense logs exceed 2 KiB.")
            }
            var body = header()
            body["text"] = text
            logBytes += text.utf8.count
            try io.send(body)
        default: throw failure("bad_output", "Unknown sense API call.")
        }
        return unsafe JSValueMakeNull(context.jsGlobalContextRef)
    }

    private func sourceReply(_ body: [String: Any], in context: JSContext) throws -> JSValue {
        let reply = try exchange(body, replyType: "source_reply")
        if let material = reply["material"] as? [String: Any], material["kind"] as? String == "file" {
            return try materialValue(checkedMaterial(material), in: context)
        }
        let result = try replyJSON(reply, in: context)
        switch result.objectForKeyedSubscript("kind")?.toString() {
        case "text" where result.objectForKeyedSubscript("text")?.isString == true,
             "accessibility" where result.hasProperty("tree"), "page" where result.hasProperty("snapshot"):
            return result
        default: throw failure("bad_input", "Invalid sense material.")
        }
    }

    private func materialValue(_ material: Material, in context: JSContext) throws -> JSValue {
        let result = try jsonValue(material.json, in: context)
        if let bytes = material.bytes {
            let array = try unsafe typed(bytes, context.jsGlobalContextRef)
            result.setValue(unsafe JSValue(jsValueRef: array, in: context), forProperty: "data")
        }
        return result
    }

    func exchange(_ body: [String: Any], replyType: String, payload: Data? = nil) throws(SenseFailure) -> [String: Any] {
        progress.suspendForReply()
        defer { progress.resumeAfterReply() }
        let reply: [String: Any]
        let rejected: SenseFailure?
        do {
            try io.send(body, payload: payload)
            guard let response = try io.receive() else { throw failure("source_unavailable", "Sense plug closed before replying.") }
            if response["type"] as? String == "stop" { exit(0) }
            guard response["type"] as? String == replyType, response["id"] as? Int == id, response["callID"] as? Int == callID else {
                throw failure("bad_input", "Sense plug reply has the wrong type, id or callID.")
            }
            reply = response
            rejected = try response["failure"].map {
                let data = try JSONValue(fromFoundation: $0).serializedData(pretty: false)
                return try JSONDecoder().decode(SenseFailure.self, from: data)
            }
        } catch { io.fatal(id: id, error) }
        if let rejected { throw rejected }
        return reply
    }

    private func checkedMaterial(_ material: [String: Any]) throws -> Material {
        switch material["kind"] as? String {
        case "file":
            guard material["path"] is String, let count = material["bytes"] as? Int, count >= 0, count <= 16 * 1024 * 1024,
                  let bytes = material["data"] as? NSMutableData, bytes.length == count else {
                throw failure("bad_input", "File material requires its binary attachment (at most 16 MiB).")
            }
        case "text": guard material["text"] is String else { throw failure("bad_input", "Text material requires text.") }
        case "accessibility": guard material["tree"] != nil else { throw failure("bad_input", "Accessibility material requires tree.") }
        case "page": guard material["snapshot"] != nil else { throw failure("bad_input", "Page material requires snapshot.") }
        default: throw failure("bad_input", "Unknown sense material kind.")
        }
        var fields = material
        let bytes = fields["data"] as? NSMutableData
        if bytes != nil { fields["data"] = NSNull() }
        return Material(json: try PlugFrame.json(JSONValue(fromFoundation: fields)), isFile: bytes != nil, bytes: bytes)
    }

    private func isFunction(_ value: JSValue, in context: JSContext) -> Bool {
        guard value.isObject, let object = unsafe JSValueToObject(context.jsGlobalContextRef, value.jsValueRef, nil) else { return false }
        return unsafe JSObjectIsFunction(context.jsGlobalContextRef, object)
    }
    func failure(_ code: String, _ message: String) -> SenseFailure { SenseFailure(code: code, message: message) }
}
