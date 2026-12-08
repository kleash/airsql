import Compression
import Foundation

/// What a mongodump archive holds, read from its prelude at the file's start (the magic number, a header document, one
/// document per namespace, then -1), gzip-compressed or not: no server and no tool needed, and the rest of the file
/// isn't read.
public enum MongoArchive {
    /// The archive's namespaces ("shop.orders"), in its order. File work.
    public static func namespaces(in url: URL) throws -> [String] {
        guard let file = FileHandle(forReadingAtPath: url.path) else {
            throw AirSQLError(.other, "Can't read \(url.lastPathComponent).")
        }
        defer { try? file.close() }
        var plain: [UInt8] = []
        var inflater: Inflater?
        var first = true
        while plain.count < 64 << 20 {  // a prelude is a few hundred bytes per collection
            guard let chunk = try file.read(upToCount: 1 << 16), !chunk.isEmpty else { break }
            var bytes = [UInt8](chunk)
            if first {
                first = false
                if bytes.starts(with: [0x1F, 0x8B]) {
                    guard let header = gzipHeader(bytes) else { break }
                    bytes.removeFirst(header)
                    inflater = try Inflater()
                }
            }
            plain += try inflater.map { try $0.inflate(bytes) } ?? bytes
            if let names = try prelude(plain, name: url.lastPathComponent) { return names }
        }
        throw notArchive(url.lastPathComponent)
    }

    /// The namespaces once `bytes` (the archive's start, uncompressed) hold the whole prelude; nil before that.
    static func prelude(_ bytes: [UInt8], name: String) throws -> [String]? {
        func int32(_ at: Int) -> Int32? {
            at + 4 <= bytes.count ? Int32(bitPattern: UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
                                         | UInt32(bytes[at + 3]) << 24) : nil
        }
        guard let magic = int32(0) else { return nil }
        guard UInt32(bitPattern: magic) == 0x8199_E26D else { throw notArchive(name) }
        var at = 4, names: [String] = [], header = true
        while let length = int32(at) {
            if length == -1 { return names }
            guard length >= 5 else { throw notArchive(name) }
            guard at + Int(length) <= bytes.count else { return nil }
            if header {
                header = false
            } else {
                let document = try BSONDocument(bytes: bytes[at..<(at + Int(length))])
                guard case .string(let database)? = document["db"], case .string(let collection)? = document["collection"] else {
                    throw notArchive(name)
                }
                names.append(database + "." + collection)
            }
            at += Int(length)
        }
        return nil
    }

    private static func notArchive(_ name: String) -> AirSQLError {
        AirSQLError(.other, "\(name) isn't an archive mongodump wrote (--archive): AirSQL can't read which collections it holds.")
    }

    /// The length of a gzip member's header (RFC 1952), nil when the chunk doesn't hold it all.
    static func gzipHeader(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 10, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var at = 10
        if flags & 4 != 0 {  // FEXTRA
            guard at + 2 <= bytes.count else { return nil }
            at += 2 + Int(bytes[at]) + Int(bytes[at + 1]) << 8
        }
        for flag in [UInt8(8), 16] where flags & flag != 0 {  // FNAME, FCOMMENT: zero-terminated
            guard let end = bytes[min(at, bytes.count)...].firstIndex(of: 0) else { return nil }
            at = end + 1
        }
        if flags & 2 != 0 { at += 2 }  // FHCRC
        return at <= bytes.count ? at : nil
    }

    /// Raw DEFLATE, a chunk at a time (COMPRESSION_ZLIB is raw DEFLATE: the gzip header is skipped first).
    final class Inflater {
        private let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        private var ended = false

        init() throws {
            guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
                stream.deallocate()
                throw AirSQLError(.other, "Can't decompress the archive.")
            }
        }

        deinit {
            compression_stream_destroy(stream)
            stream.deallocate()
        }

        func inflate(_ input: [UInt8]) throws -> [UInt8] {
            guard !ended else { return [] }
            var output: [UInt8] = []
            var buffer = [UInt8](repeating: 0, count: 1 << 16)
            try input.withUnsafeBufferPointer { source in
                stream.pointee.src_ptr = source.baseAddress!
                stream.pointee.src_size = source.count
                repeat {
                    let status = buffer.withUnsafeMutableBufferPointer { target -> compression_status in
                        stream.pointee.dst_ptr = target.baseAddress!
                        stream.pointee.dst_size = target.count
                        return compression_stream_process(stream, 0)
                    }
                    guard status != COMPRESSION_STATUS_ERROR else { throw AirSQLError(.other, "The archive's compression is damaged.") }
                    output += buffer[0..<(buffer.count - stream.pointee.dst_size)]
                    if status == COMPRESSION_STATUS_END { ended = true }
                } while !ended && (stream.pointee.src_size > 0 || stream.pointee.dst_size == 0)
            }
            return output
        }
    }
}
