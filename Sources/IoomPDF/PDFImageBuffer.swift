import CoreGraphics
import Darwin
import Foundation

enum PDFImageBuffer {
    private static let mappingThreshold = 1 << 20
    private static let headerSize = MemoryLayout<max_align_t>.stride

    private static let allocator: CFAllocator? = {
        var context = CFAllocatorContext()
        context.allocate = { size, _, _ in allocate(size) }
        context.reallocate = { pointer, size, _, _ in resize(pointer, to: size) }
        context.deallocate = { pointer, _ in deallocate(pointer) }
        return CFAllocatorCreate(kCFAllocatorSystemDefault, &context)?.takeRetainedValue()
    }()

    static func copy(_ stream: CGPDFStreamRef, format: inout CGPDFDataFormat, estimatedSize: Int) -> CFData? {
        guard estimatedSize >= mappingThreshold, let allocator else {
            return CGPDFStreamCopyData(stream, &format)
        }
        // This Quartz API has no allocator argument. Scope the override to this call and
        // thread so large decoded buffers can return their pages when CFData releases them.
        let previous = CFAllocatorGetDefault().takeUnretainedValue()
        CFAllocatorSetDefault(allocator)
        defer { CFAllocatorSetDefault(previous) }
        return CGPDFStreamCopyData(stream, &format)
    }

    private static func allocate(_ size: Int) -> UnsafeMutableRawPointer? {
        guard size > 0, size <= Int.max - headerSize else { return nil }
        let length = size + headerSize
        let storage = size >= mappingThreshold
            ? mmap(nil, length, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0)
            : malloc(length)
        guard let storage, storage != MAP_FAILED else { return nil }
        storage.storeBytes(of: size, as: Int.self)
        return storage.advanced(by: headerSize)
    }

    private static func resize(_ pointer: UnsafeMutableRawPointer?, to size: Int) -> UnsafeMutableRawPointer? {
        guard let pointer else { return allocate(size) }
        if size == 0 {
            deallocate(pointer)
            return nil
        }
        let oldSize = pointer.advanced(by: -headerSize).load(as: Int.self)
        guard let new = allocate(size) else { return nil }
        new.copyMemory(from: UnsafeRawPointer(pointer), byteCount: min(size, oldSize))
        deallocate(pointer)
        return new
    }

    private static func deallocate(_ pointer: UnsafeMutableRawPointer?) {
        guard let pointer else { return }
        let storage = pointer.advanced(by: -headerSize)
        let size = storage.load(as: Int.self)
        if size >= mappingThreshold {
            munmap(storage, size + headerSize)
        } else {
            free(storage)
        }
    }
}
