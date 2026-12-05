import Darwin

/// 64 KB blocks allocated with mmap and returned to macOS with munmap.
///
/// Design rule DL-002: in the 2026-12-05 benchmark `free()` returned 0 MB of a
/// 93 MB block to macOS while `madvise`/`munmap` returned 91.5 MB, so scrollback
/// blocks never go through malloc/free. SC-009-d measures the footprint drop
/// immediately after release, which is why release munmaps instead of only
/// marking pages reusable.
public enum BlockAllocator {
    public static let blockBytes = 65_536

    /// A fresh zero-filled 64 KB block.
    public static func allocate() -> UnsafeMutableRawPointer {
        allocate(blockBytes)
    }

    /// A fresh zero-filled block of `bytes`.
    public static func allocate(_ bytes: Int) -> UnsafeMutableRawPointer {
        let pointer = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0)
        guard let pointer, pointer != MAP_FAILED else {
            fatalError("BlockAllocator: mmap(\(bytes)) failed: \(String(cString: strerror(errno)))")
        }
        return pointer
    }

    /// Returns a 64 KB block to macOS.
    public static func release(_ block: UnsafeMutableRawPointer) {
        release(block, bytes: blockBytes)
    }

    /// Returns a block of `bytes` to macOS.
    public static func release(_ block: UnsafeMutableRawPointer, bytes: Int) {
        munmap(block, bytes)
    }
}
