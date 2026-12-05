import Foundation
import PersistenceCore
// Blueprint: | `BotCadenceFields.swift` | Declared arguments for `BotCadenceFields` |

struct BotCadenceFields: DoorObjectSchema {
    static let manualField = DoorFieldDescriptor.emptyObject("manual", declaresRequired: true)
    static let cronField = DoorFieldDescriptor.object("cron", BotCronFields.self)
    static func intervalField(_ minimum: TimeInterval?) -> DoorFieldDescriptor {
        let seconds = BotIntervalFields.secondsField(minimum: minimum)
        let schema = DoorArgsContract(fields: [seconds], constraints: BotIntervalFields.constraints).schema
        return DoorFieldDescriptor("interval", schema, required: false)
    }
    static let doorFields = NonEmptyFields(manualField, intervalField(nil), cronField)
    let value: BotCadence
    let omittedNullBranches: [String]

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        omittedNullBranches = door.omit { _, value in value == .null }
        let manual = try door.emptyObject(Self.manualField)
        let interval = try door.object(door.declaredField("interval"), as: BotIntervalFields.self)
        let cron = try door.object(Self.cronField, as: BotCronFields.self)
        switch (manual, interval, cron) {
        case (true, nil, nil): value = .manual
        case (false, let interval?, nil): value = .interval(seconds: interval.seconds)
        case (false, nil, let cron?): value = .cron(expression: cron.expression)
        default: throw DoorDecodeError(path: door.path, accepted: "exactly one of manual, interval or cron")
        }
    }
}
