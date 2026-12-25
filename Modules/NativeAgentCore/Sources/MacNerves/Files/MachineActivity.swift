import AppKit
import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MachineActivity.swift` | Workspace front app and on-demand resource use by live process, attributed through the process tree |

enum MachineActivity {
    static func front() -> JSONValue {
        guard let app = NSWorkspace.shared.frontmostApplication, !app.isTerminated, app.pid > 0 else {
            return FileSystemActions.errResult("I couldn't identify the front app.", code: "front_unavailable")
        }
        let front = SystemInfo.Front(name: app.localizedName, bundleId: app.bundleIdentifier, pid: app.pid)
        return FileSystemActions.told(SystemInfo(front: front))
    }

    private struct Reading {
        let identity: ProcessTreeIdentity
        let parent: pid_t
        let name: String
        let usage: rusage_info_v2?
        let ticks: UInt64

        init?(_ pid: pid_t) {
            let observed = mach_absolute_time()
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard unsafe proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                  Int32(bitPattern: info.pbi_pid) == pid else { return nil }
            guard info.pbi_status != UInt32(SZOMB) else {
                errno = ESRCH
                return nil
            }
            identity = ProcessTreeIdentity(pid: pid, startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec)
            parent = Int32(bitPattern: info.pbi_ppid)
            name = info.pbi_name.0 == 0 ? Self.text(info.pbi_comm) : Self.text(info.pbi_name)
            var counters = rusage_info_v2()
            ticks = observed
            let status = withUnsafeMutablePointer(to: &counters) {
                unsafe $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    unsafe proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
                }
            }
            usage = status == 0 && counters.ri_proc_start_abstime <= observed ? counters : nil
        }

        private static func text<T>(_ bytes: T) -> String {
            withUnsafeBytes(of: bytes) { raw in
                unsafe String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
        }

        func addChange(since old: Reading, to row: inout SystemInfo.Usage) -> Bool {
            guard let a = old.usage, let b = usage, a.ri_proc_start_abstime == b.ri_proc_start_abstime,
                  b.ri_user_time >= a.ri_user_time, b.ri_system_time >= a.ri_system_time, ticks > old.ticks,
                  b.ri_diskio_bytesread >= a.ri_diskio_bytesread, b.ri_diskio_byteswritten >= a.ri_diskio_byteswritten else { return false }
            let cpu = Double(b.ri_user_time - a.ri_user_time) + Double(b.ri_system_time - a.ri_system_time)
            row.cpuPercent = (row.cpuPercent ?? 0) + 100 * cpu / Double(ticks - old.ticks)
            row.readBytes = (row.readBytes ?? 0) + (b.ri_diskio_bytesread - a.ri_diskio_bytesread)
            row.writtenBytes = (row.writtenBytes ?? 0) + (b.ri_diskio_byteswritten - a.ri_diskio_byteswritten)
            return true
        }

        var start: Date {
            Date(timeIntervalSince1970: Double(identity.startSeconds) + Double(identity.startMicroseconds) / 1_000_000)
        }
    }

    private static func readings(failures: inout [String]) -> [pid_t: Reading] {
        let list = ProcessDescriptors.running()
        if !list.complete { failures.append("Incomplete process list") }
        var result: [pid_t: Reading] = [:]
        var unknown = 0
        for pid in list.pids where pid > 0 {
            errno = 0
            if let reading = Reading(pid) { result[pid] = reading }
            else if errno != ESRCH { unknown += 1 }
        }
        if unknown > 0 { failures.append("Unreadable processes: \(unknown)") }
        return result
    }

    private struct Transfer {
        let name: String
        let received: UInt64
        let sent: UInt64

        func add(to row: inout SystemInfo.Usage) {
            row.receivedBytes = (row.receivedBytes ?? 0) + received
            row.sentBytes = (row.sentBytes ?? 0) + sent
        }
    }

    private static func transfers(turn: Turn?, failures: inout [String]) -> [pid_t: Transfer] {
        let run = runProcess("/usr/bin/nettop", ["-n", "-P", "-x", "-t", "external", "-d", "-L", "2", "-s", "1", "-J", "bytes_in,bytes_out"],
                             timeout: nil, life: turn?.enclosingCall)
        guard run.launched, run.status == 0, !run.captureReadFailed else {
            failures.append("Network counters unavailable (nettop status \(run.status))")
            return [:]
        }
        var sample = 0
        var missed = 0
        var result: [pid_t: Transfer] = [:]
        for line in run.stdout.split(whereSeparator: \.isNewline) {
            var columns = line.split(separator: ",", omittingEmptySubsequences: false)
            if columns.last == "" { columns.removeLast() }
            if columns == ["", "bytes_in", "bytes_out"] {
                sample += 1
                continue
            }
            guard sample == 2 else { continue }
            guard columns.count >= 3, let sent = UInt64(columns.removeLast()), let received = UInt64(columns.removeLast()),
                  Int64(exactly: sent) != nil, Int64(exactly: received) != nil,
                  let last = columns.last, let dot = last.lastIndex(of: "."),
                  let pid = pid_t(last[last.index(after: dot)...]), result[pid] == nil else {
                missed += 1
                continue
            }
            columns[columns.count - 1] = last[..<dot]
            result[pid] = Transfer(name: columns.joined(separator: ","), received: received, sent: sent)
        }
        guard sample == 2 else {
            failures.append("Network sample incomplete")
            return [:]
        }
        if result.isEmpty { failures.append("No external network counters observed") }
        if missed > 0 || !run.stderr.isEmpty { failures.append("Partial network sample (unreadable rows: \(missed))") }
        return result
    }

    static func sample(matching query: String?, turn: Turn?) -> JSONValue {
        var failures: [String] = []
        let clock = SystemActivityClock()
        let opened = clock.monotonicNow()
        let before = readings(failures: &failures)
        let start = (opened + clock.monotonicNow()) / 2
        var network = transfers(turn: turn, failures: &failures)
        let sampled = clock.monotonicNow()
        let after = readings(failures: &failures)
        let elapsed = (sampled + clock.monotonicNow()) / 2 - start
        var apps: [pid_t: String] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated && app.activationPolicy == .regular {
            apps[app.pid] = app.localizedName
        }
        var groups: [pid_t: SystemInfo.Usage] = [:]
        var missing = 0
        var changed = false
        for (pid, process) in after {
            let (owner, mine) = attribution(process, in: after, apps: apps)
            let root = query == nil ? owner : pid
            guard let leader = after[root] else { continue }
            let app = apps[owner]
            if let query, !matches(query, pid: pid, name: process.name, app: app) {
                network[pid] = nil
                continue
            }
            var row = groups[root] ?? SystemInfo.Usage(pid: root, name: leader.name, app: app == leader.name ? nil : app,
                                                      mine: mine ? true : nil)
            row.processes = (row.processes ?? 0) + 1
            if let value = process.usage {
                row.footprintMb = (row.footprintMb ?? 0) + Double(value.ri_phys_footprint) / 1_048_576
            } else {
                missing += 1
                row.incomplete = true
            }
            if let old = before[pid], old.identity == process.identity, old.name == process.name {
                if let transfer = network.removeValue(forKey: pid) {
                    transfer.add(to: &row)
                }
                if process.usage != nil && !process.addChange(since: old, to: &row) {
                    missing += 1
                    row.incomplete = true
                }
            } else {
                changed = true
                row.incomplete = true
            }
            groups[root] = row
        }
        if missing > 0 { failures.append("Incomplete resource counters for \(missing) processes") }
        var rows = Array(groups.values)
        if query == nil { rows = leaders(rows) }
        for index in rows.indices {
            if let process = after[rows[index].pid], process.identity.startSeconds > 0 {
                rows[index].startedAt = NativeTimestampFormat.zoned(process.start, in: .current)
            }
            if rows[index].processes == 1 { rows[index].processes = nil }
            rows[index].cpuPercent = rows[index].cpuPercent.map { ($0 * 10).rounded() / 10 }
            rows[index].footprintMb = rows[index].footprintMb.map { ($0 * 10).rounded() / 10 }
        }
        for (pid, transfer) in network where transfer.received > 0 || transfer.sent > 0 {
            if let query, !matches(query, pid: pid, name: transfer.name, app: nil) { continue }
            var row = SystemInfo.Usage(pid: pid, name: transfer.name)
            transfer.add(to: &row)
            rows.append(row)
            changed = true
        }
        if changed { failures.append("Processes changed or unavailable. Unpaired transfers stand alone.") }
        rows.sort { left, right in
            let a = max(left.sentBytes ?? 0, left.receivedBytes ?? 0)
            let b = max(right.sentBytes ?? 0, right.receivedBytes ?? 0)
            if a != b { return a > b }
            return (left.cpuPercent ?? 0, left.pid) > (right.cpuPercent ?? 0, right.pid)
        }
        let scope = query == nil ? "App and process leaders, external transfers and my tree." : "Matching processes."
        let note = scope + " CPU 100% per core. Disk bytes over sample, network bytes over ~1s. Start is launch."
            + " Missing counters unknown. Backup checks do not prove upload."
        var info = SystemInfo(busy: rows, sampleSeconds: (elapsed * 1000).rounded() / 1000, note: note)
        if !failures.isEmpty { info.partialFailures = failures }
        return FileSystemActions.told(info, status: failures.isEmpty ? "completed" : "partial")
    }

    private static func attribution(_ process: Reading, in table: [pid_t: Reading], apps: [pid_t: String]) -> (pid_t, Bool) {
        var current = process
        var app: pid_t?
        var visited = Set<pid_t>()
        while visited.insert(current.identity.pid).inserted {
            let pid = current.identity.pid
            if PersonOnlyWindows.isOwnProcess(pid) { return (pid, true) }
            if app == nil, apps[pid] != nil { app = pid }
            guard let parent = table[current.parent], parent.start <= current.start else { break }
            current = parent
        }
        return (app ?? process.identity.pid, false)
    }

    private static func matches(_ query: String, pid: pid_t, name: String, app: String?) -> Bool {
        if let number = pid_t(query) { return number == pid }
        return query == "*" || name.localizedCaseInsensitiveContains(query) || app?.localizedCaseInsensitiveContains(query) == true
    }

    private static func leaders(_ rows: [SystemInfo.Usage]) -> [SystemInfo.Usage] {
        let cpu = rows.compactMap(\.cpuPercent).max()
        let memory = rows.compactMap(\.footprintMb).max()
        let read = rows.compactMap(\.readBytes).max()
        let written = rows.compactMap(\.writtenBytes).max()
        return rows.filter { row in
            if row.mine == true || (row.receivedBytes ?? 0) > 0 || (row.sentBytes ?? 0) > 0 { return true }
            if let cpu, cpu > 0, row.cpuPercent == cpu { return true }
            if let memory, memory > 0, row.footprintMb == memory { return true }
            if let read, read > 0, row.readBytes == read { return true }
            return (written ?? 0) > 0 && row.writtenBytes == written
        }
    }
}
