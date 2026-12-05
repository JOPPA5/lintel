import Foundation

/// Plain POSIX file access for the poll loop. The Foundation calls it replaces
/// (`attributesOfItem`, `contentsOfDirectory`, `Data(contentsOf:)`) each cost several
/// extra syscalls per file (extended attributes, resource values); at ~20 files every
/// 2 s that was most of the app's idle CPU.
enum FastFile {
    /// Size in bytes, or nil if the path cannot be stat'ed.
    static func size(_ path: String) -> UInt64? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return UInt64(max(0, st.st_size))
    }

    /// Identity of the file behind a path (changes when the file is replaced).
    static func identity(_ path: String) -> (dev: dev_t, ino: ino_t)? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return (st.st_dev, st.st_ino)
    }

    /// Entry names of a directory (without "." and ".."), or nil if it cannot be opened.
    static func names(in dir: String) -> [String]? {
        guard let d = opendir(dir) else { return nil }
        defer { closedir(d) }
        var out: [String] = []
        while let e = readdir(d) {
            let name = withUnsafePointer(to: &e.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { out.append(name) }
        }
        return out
    }

    /// The bytes of a file from `offset` to its end (the whole file by default).
    static func read(_ path: String, from offset: UInt64 = 0) -> Data? {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return nil }
        var off = off_t(offset)
        var data = Data(count: max(0, Int(st.st_size) - Int(offset)) + 4096)   // room for growth while reading
        var filled = 0
        while true {
            if filled == data.count { data.count += 64 * 1024 }
            let n = data.withUnsafeMutableBytes { buf in
                pread(fd, buf.baseAddress! + filled, buf.count - filled, off)
            }
            if n < 0 { if errno == EINTR { continue }; return nil }
            if n == 0 { break }
            filled += n
            off += off_t(n)
        }
        data.count = filled
        return data
    }
}
