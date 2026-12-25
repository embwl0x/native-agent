import CoreFoundation
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import CoreWLAN
import SystemConfiguration
import IOKit.ps
import Darwin
// Blueprint: | `FileSystemActions+MachineFacts.swift` | `FileSystemActions.systemInfo`: OS memory, power and process readings; per-field gaps |

extension FileSystemActions {

    static func systemInfo(_ input: [String: JSONValue], turn: Turn?) -> JSONValue {
        let busy = input["busy"] == .bool(true) || (input["process"] ?? .null) != .null
        let front = input["front"] == .bool(true)
        if busy || front {
            let separate = ["person", "app", "listening", "port", "check_updates", "speed_test"]
            guard !(busy && front), separate.allSatisfy({ (input[$0] ?? .null) == .null || input[$0] == .bool(false) }) else {
                return errResult("Ask for front or busy/process separately from other system reads.", code: "bad_input")
            }
            if front { return MachineActivity.front() }
            let query = input["process"]?.trimmedString
            guard (input["process"] ?? .null) == .null || query != nil else {
                return errResult("Give a process or app name, a PID as text or * for all processes.", code: "bad_input")
            }
            return MachineActivity.sample(matching: query, turn: turn)
        }
        if input["person"] == .bool(true) {
            let person = MacPersonInput.personNow
            return told(SystemInfo(here: person.here, idleSeconds: person.idleSeconds))
        }
        if input["listening"] == .bool(true) || (input["port"] ?? .null) != .null {
            guard ["app", "check_updates", "speed_test"].allSatisfy({ (input[$0] ?? .null) == .null || input[$0] == .bool(false) }) else {
                return errResult("listening and port read local listeners only; ask for app, check_updates or speed_test separately.", code: "bad_input")
            }
            guard (input["port"] ?? .null) != .null else { return localListeners(port: nil) }
            guard let port = safeInt(input["port"], default: 0), (1...65_535).contains(port) else {
                return errResult("port must be a whole number from 1 through 65535.", code: "bad_input")
            }
            return localListeners(port: port)
        }
        if let speed = input["speed_test"], speed != .null {
            guard case .bool = speed else { return errResult("speed_test must be true or false.", code: "bad_input") }
            guard speed != .bool(true) || ((input["app"] == nil || input["app"] == .null) && input["check_updates"] != .bool(true)) else {
                return errResult("speed_test must be true or false and cannot combine with app or check_updates.", code: "bad_input")
            }
        }
        if case .string(let name)? = input["app"] {
            let app = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard input["check_updates"] != .bool(true) else {
                return errResult("Use app for an installed app version or check_updates for macOS updates, separately.", code: "bad_input")
            }
            let installedURL: URL?
            do { installedURL = try MacApplications.versionURL(named: app) }
            catch { return errResult(error.localizedDescription, code: "app_index_unavailable") }
            guard !app.isEmpty, let url = installedURL else {
                return errResult("No installed app matched. Supply its exact name or full .app path.", code: "app_name_unmatched")
            }
            guard let info = CFBundleCopyInfoDictionaryInDirectory(url as CFURL) as NSDictionary?,
                  let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty else {
                return errResult("No readable version at \(url.path).", code: "app_version_unavailable")
            }
            return told(SystemInfo(app: url.deletingPathExtension().lastPathComponent, version: version,
                build: info["CFBundleVersion"] as? String, path: url.path))
        }
        if input["check_updates"] == .bool(true) {
            let run = runProcess("/usr/sbin/softwareupdate", ["--list"], timeout: 30, captureByteLimit: 64 * 1024)
            guard run.launched, !run.timedOut, run.status == 0, !run.captureReadFailed,
                  !run.stdoutTruncated, !run.stderrTruncated else {
                return errResult(
                    run.timedOut ? "macOS update check exceeded 30 seconds; no update status is known. Check System Settings → General → Software Update."
                    : "macOS update check failed: \(run.stderr). Check System Settings → General → Software Update.", code: "software_update_unavailable")
            }
            return told(SystemInfo(updates: run.stdout + run.stderr, note: """
                macOS and software offered by Software Update. NativeAgent and App Store app updates are separate; check App Store → Updates \
                for App Store apps.
                """))
        }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var info = SystemInfo(macosVersion: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)")
        var failures: [String] = []

        for (key, path, name) in [(\SystemInfo.disk, "/System/Volumes/Data", "Data"), (\SystemInfo.systemDisk, "/", "System")] {
            var st = statfs()
            if statfs(path, &st) == 0 {
                let blockSize = UInt64(st.f_bsize)
                let total = UInt64(st.f_blocks) * blockSize
                let free = UInt64(st.f_bavail) * blockSize
                let used = UInt64(st.f_blocks >= st.f_bfree ? st.f_blocks - st.f_bfree : 0) * blockSize
                func gb(_ v: UInt64) -> Double { round2(Double(v) / 1_073_741_824.0) }
                let pct = total > 0 ? round1(Double(used) / Double(total) * 100.0) : 0.0
                info[keyPath: key] = SystemInfo.Volume(name: name, path: path, totalGb: gb(total), usedGb: gb(used), freeGb: gb(free), percentUsed: pct)
            } else {
                failures.append("\(name) volume (\(path)): statfs failed")
            }
        }

        info.memory = memorySnapshot(failures: &failures)

        let processes = runProcess("/bin/ps", ["-axo", "pid=,pcpu=,rss=,comm="],
            timeout: 5, captureByteLimit: 256 * 1024)
        if processes.launched, processes.status == 0, !processes.timedOut,
           !processes.stdoutTruncated, !processes.captureReadFailed {
            let rows: [(cpu: Double, memory: Int64, row: SystemInfo.Process)] = processes.stdout.split(separator: "\n").compactMap { line in
                let parts = line.split(maxSplits: 3, whereSeparator: { $0.isWhitespace })
                guard parts.count == 4, let pid = Int64(parts[0]),
                      let cpu = Double(parts[1]), cpu.isFinite, let rss = Int64(parts[2]) else { return nil }
                return (cpu, rss, SystemInfo.Process(pid: pid, name: String(parts[3]), cpuPercent: cpu, residentMemoryMb: Double(rss) / 1024))
            }
            info.topProcesses = SystemInfo.TopProcesses(
                byCpu: rows.sorted { $0.cpu > $1.cpu }.prefix(5).map(\.row),
                byMemory: rows.sorted { $0.memory > $1.memory }.prefix(5).map(\.row),
                note: """
                    Top five processes per ranking from one ps read. CPU is ps's scheduler estimate; memory is resident MB. Process arguments \
                    are not read.
                    """)
        } else { failures.append("top_processes: ps did not return a complete bounded snapshot") }

        var network = SystemInfo.Network()
        if let store = SCDynamicStoreCreate(nil, "NativeAgent system info" as CFString, nil, nil),
           let primary = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any] {
            network.primaryInterface = primary["PrimaryInterface"] as? String
            network.router = primary["Router"] as? String
            if let interface = primary["PrimaryInterface"] as? String {
                let addresses = ["IPv4", "IPv6"].flatMap { family -> [String] in
                    let state = SCDynamicStoreCopyValue(store, "State:/Network/Interface/\(interface)/\(family)" as CFString) as? [String: Any]
                    return state?["Addresses"] as? [String] ?? []
                }
                network.localIp = addresses
            }
        }
        let vpn = runProcess("/usr/sbin/scutil", ["--nc", "list"], timeout: 3, captureByteLimit: 16 * 1024)
        if vpn.launched, vpn.status == 0, !vpn.timedOut, !vpn.stdoutTruncated, !vpn.captureReadFailed {
            let connected = vpn.stdout.split(separator: "\n").filter { $0.contains("(Connected)") }.map(String.init)
            network.vpn = SystemInfo.Vpn(connected: !connected.isEmpty, services: connected, note: """
                Connected macOS VPN services. VPN apps that do not register a network connection service may not appear; this does not prove \
                all traffic uses a VPN.
                """)
        } else { failures.append("vpn: macOS network connection services could not be read") }
        if input["speed_test"] == .bool(true) {
            let speed = runProcess("/usr/bin/networkQuality", ["-s", "-c", "-M", "20"], timeout: 25, captureByteLimit: 64 * 1024)
            if speed.launched, speed.status == 0, !speed.timedOut, !speed.stdoutTruncated, !speed.captureReadFailed,
               let measured = try? JSONValue.parse(Data(speed.stdout.utf8)), case .object = measured {
                network.speedTest = SystemInfo.SpeedTest(measurement: measured, note: """
                    Requested sequential upload/download measurement, limited to 20 seconds. Throughput is bits per second; responsiveness is \
                    round trips per minute. This uses internet bandwidth.
                    """)
            } else { failures.append("speed_test: no complete networkQuality measurement; request a new measurement when the connection is available") }
        }
        if let wifi = CWWiFiClient.shared().interface() {
            let ssid = wifi.ssid()
            network.wifi = SystemInfo.Wifi(ssid: ssid, interface: wifi.interfaceName, powerOn: wifi.powerOn(), note: ssid == nil
                ? """
                    Wi-Fi SSID is unavailable: Wi-Fi may be disconnected or macOS may withhold it without Location Services access. No \
                    permission was requested.
                    """
                : "Current Wi-Fi SSID from CoreWLAN; primary_interface identifies the Mac's active IPv4 route.")
        } else { network.wifiNote = "No Wi-Fi interface is available." }
        info.network = network
        var boot = timeval(), size = MemoryLayout<timeval>.stride
        if unsafe sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, boot.tv_sec > 0 {
            let booted = Date(timeIntervalSince1970: TimeInterval(boot.tv_sec))
            info.uptimeSeconds = Int64(Date().timeIntervalSince(booted))
            info.bootedAt = NativeTimestampFormat.zoned(booted, in: .current)
        }

        if let locked = MacScreenLock.observedLock() { info.screenLock = SystemInfo.ScreenLock(locked: locked) }
        else { failures.append("screen_lock: the macOS console session could not be read") }
        info.person = MacPersonInput.personNow
        info.battery = powerSnapshot(failures: &failures)
        guard !failures.isEmpty else { return told(info) }
        info.partialFailures = failures
        return told(info, status: "partial")
    }
}

private func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
private func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

private func memorySnapshot(failures: inout [String]) -> SystemInfo.Memory {
    var memory = SystemInfo.Memory(totalMb: Int64(ProcessInfo.processInfo.physicalMemory / 1_048_576))
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, host) }
    var stats = vm_statistics64()
    let capacity = MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size
    var count = mach_msg_type_number_t(capacity)
    let result = withUnsafeMutablePointer(to: &stats) {
        unsafe $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
            unsafe host_statistics64(host, HOST_VM_INFO64, $0, &count)
        }
    }
    var pageSize: vm_size_t = 0
    guard result == KERN_SUCCESS, let offset = MemoryLayout<vm_statistics64>.offset(of: \.compressor_page_count),
          Int(count) * MemoryLayout<integer_t>.size >= offset + MemoryLayout<natural_t>.size,
          host_page_size(host, &pageSize) == KERN_SUCCESS, pageSize > 0 else {
        failures.append("memory: macOS page counters unavailable")
        return memory
    }
    func mb(_ pages: natural_t) -> Int64 { Int64((Double(pages) * Double(pageSize) / 1_048_576).rounded()) }
    if stats.free_count >= stats.speculative_count {
        memory.freeMb = mb(stats.free_count - stats.speculative_count)
    } else { failures.append("memory: inconsistent free and speculative page counts") }
    memory.activeMb = mb(stats.active_count)
    memory.inactiveMb = mb(stats.inactive_count)
    memory.wiredMb = mb(stats.wire_count)
    memory.speculativeMb = mb(stats.speculative_count)
    memory.compressorMb = mb(stats.compressor_page_count)
    return memory
}

private func powerSnapshot(failures: inout [String]) -> SystemInfo.Battery {
    var battery = SystemInfo.Battery()
    guard let snapshot = unsafe IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
        failures.append("battery: IOKit power-source snapshot unavailable")
        return battery
    }
    if let source = unsafe IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() {
        battery.source = source as String
    } else { failures.append("battery.source: IOKit supplying source unavailable") }
    guard let sources = unsafe IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
        failures.append("battery: IOKit power-source list unavailable")
        return battery
    }
    var complete = true
    for source in sources {
        guard let info = unsafe IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
              let type = info[kIOPSTypeKey] as? String else {
            complete = false
            failures.append("battery: IOKit power-source description unavailable")
            continue
        }
        guard type == kIOPSInternalBatteryType else { continue }
        guard let present = info[kIOPSIsPresentKey] as? Bool else {
            failures.append("battery.present: IOKit presence unavailable")
            return battery
        }
        battery.present = present
        guard present else { return battery }
        if let current = info[kIOPSCurrentCapacityKey] as? Int,
           let maximum = info[kIOPSMaxCapacityKey] as? Int,
           maximum > 0, current >= 0, current <= maximum {
            battery.percent = Int((Double(current) / Double(maximum) * 100).rounded())
        } else { failures.append("battery.percent: IOKit capacity unavailable") }
        if let charging = info[kIOPSIsChargingKey] as? Bool { battery.charging = charging }
        else { failures.append("battery.charging: IOKit charging state unavailable") }
        return battery
    }
    if complete { battery.present = false }
    return battery
}
