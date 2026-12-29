import Darwin
import Foundation
// Blueprint: | `ProcessDescriptors.swift` | What the processes this user may read hold open: the local ports they listen on and which process has each named file open for writing, asked of every process or only of those named |

package enum ProcessDescriptors {
    private struct FileID: Hashable {
        let device: UInt32
        let node: UInt64
    }

    package static func listeningPorts() -> Set<Int> {
        var ports: Set<Int> = []
        _ = each(PROX_FDTYPE_SOCKET) { pid, fd in
            var info = socket_fdinfo()
            let length = Int32(MemoryLayout<socket_fdinfo>.stride)
            guard unsafe proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, &info, length) == length,
                  info.psi.soi_kind == Int32(SOCKINFO_TCP), unsafe info.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { return }
            unsafe ports.insert(Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport))))
        }
        return ports
    }

    package static func writers(_ paths: [String], among pids: [pid_t]? = nil) -> (held: [String: pid_t], complete: Bool) {
        var files: [FileID: [String]] = [:]
        for path in Set(paths) {
            var info = stat()
            guard unsafe stat(path, &info) == 0 else { continue }
            files[FileID(device: UInt32(bitPattern: info.st_dev), node: info.st_ino), default: []].append(path)
        }
        guard !files.isEmpty else { return ([:], true) }
        var held: [String: pid_t] = [:]
        let complete = each(PROX_FDTYPE_VNODE, among: pids) { pid, fd in
            var info = vnode_fdinfo()
            let length = Int32(MemoryLayout<vnode_fdinfo>.stride)
            guard unsafe proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEINFO, &info, length) == length,
                  info.pfi.fi_openflags & UInt32(FWRITE) != 0 else { return }
            for path in files[FileID(device: info.pvi.vi_stat.vst_dev, node: info.pvi.vi_stat.vst_ino)] ?? [] { held[path] = pid }
        }
        return (held, complete)
    }

    static func running() -> (pids: [pid_t], complete: Bool) {
        var pids = [pid_t](repeating: 0, count: Int(max(0, proc_listallpids(nil, 0))) + 64)
        let count = unsafe Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        return (Array(pids.prefix(max(0, count))), count > 0 && count < pids.count)
    }

    private static func each(_ kind: Int32, among named: [pid_t]? = nil, _ visit: (pid_t, Int32) -> Void) -> Bool {
        let pids = named ?? running().pids
        var complete = !pids.isEmpty
        for pid in pids where pid != getpid() {
            errno = 0
            let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard size > 0 else {
                if ![0, ESRCH, EPERM].contains(errno) { complete = false }
                continue
            }
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
            let listed = Int(unsafe proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, size)) / MemoryLayout<proc_fdinfo>.stride
            for fd in fds.prefix(max(0, listed)) where fd.proc_fdtype == UInt32(kind) { visit(pid, fd.proc_fd) }
        }
        return complete
    }
}
