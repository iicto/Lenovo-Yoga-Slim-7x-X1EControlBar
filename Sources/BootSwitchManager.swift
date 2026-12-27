import AppKit
import ApplicationServices
import CoreServices
import Foundation
import Security

// MARK: - UniXNU iSC Boot Mailbox (X1EMBOX1) 二进制编解码器
// 严格对齐 UniXNU patches/efi/unixnu-isc-boot-mailbox.patch（152B 头 / 4096B 块 / 4x 16KiB 副本 / IEEE CRC32）
// 纯应用层对接：只读写 iSC 卷 .x1e-ota/.x1e-ota-mailbox.bin，绝不触碰 ESP 分区或 unixnu.toml

struct BootMailboxHeader: Equatable {
    static let magicString = "X1EMBOX1"
    static let versionValue: UInt32 = 1
    static let headerSize = 152
    static let blockSize = 4096
    static let replicationCount = 4

    static let modeDisarmed: UInt32 = 0
    static let modeBootOnce: UInt32 = 1
    static let modeApplyOta: UInt32 = 2

    let version: UInt32
    let headerCrc32: UInt32
    let seq: UInt64
    let requestId: Data       // 16 字节
    let mode: UInt32
    let totalChunks: UInt32
    let totalBytes: UInt64
    let payloadSha256: Data   // 32 字节
    let targetEntryId: String // UTF-8，最长 63 字节
}

enum BootMailboxCodec {
    /// IEEE 802.3 CRC32（多项式 0xEDB88320，与 UniXNU / tools/test_unixnu_mailbox.c 字节级一致）
    static func ieeeCRC32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xEDB8_8320
                } else {
                    crc >>= 1
                }
            }
        }
        return ~crc
    }

    /// 构造 4096 字节的 X1EMBOX1 请求块（自动写入 152 字节小端头与全块 IEEE CRC32）
    static func packMailboxBlock(
        seq: UInt64,
        requestId: Data? = nil,
        mode: UInt32,
        targetEntryId: String,
        totalChunks: UInt32 = 0,
        totalBytes: UInt64 = 0,
        payloadSha256: Data? = nil
    ) -> Data {
        var block = Data(count: BootMailboxHeader.blockSize)

        let reqIdBytes: Data
        if let provided = requestId, provided.count == 16 {
            reqIdBytes = provided
        } else {
            var rnd = Data(count: 16)
            _ = rnd.withUnsafeMutableBytes { ptr in
                SecRandomCopyBytes(kSecRandomDefault, 16, ptr.baseAddress!)
            }
            reqIdBytes = rnd
        }

        let shaBytes: Data
        if let sha = payloadSha256, sha.count == 32 {
            shaBytes = sha
        } else {
            shaBytes = Data(count: 32)
        }

        let entryUtf8 = Array(targetEntryId.utf8.prefix(63))

        block.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }

            func writeU32(_ value: UInt32, at offset: Int) {
                var le = value.littleEndian
                memcpy(base.advanced(by: offset), &le, 4)
            }
            func writeU64(_ value: UInt64, at offset: Int) {
                var le = value.littleEndian
                memcpy(base.advanced(by: offset), &le, 8)
            }

            // 0..<8: Magic "X1EMBOX1"
            let magic = Array(BootMailboxHeader.magicString.utf8)
            memcpy(base.advanced(by: 0), magic, 8)
            // 8..<12: Version = 1
            writeU32(BootMailboxHeader.versionValue, at: 8)
            // 12..<16: HeaderCrc32 = 0（计算校验前必须为 0）
            writeU32(0, at: 12)
            // 16..<24: Seq
            writeU64(seq, at: 16)
            // 24..<40: RequestId[16]
            _ = reqIdBytes.withUnsafeBytes { memcpy(base.advanced(by: 24), $0.baseAddress!, 16) }
            // 40..<44: Mode
            writeU32(mode, at: 40)
            // 44..<48: TotalChunks
            writeU32(totalChunks, at: 44)
            // 48..<56: TotalBytes
            writeU64(totalBytes, at: 48)
            // 56..<88: PayloadSha256[32]
            _ = shaBytes.withUnsafeBytes { memcpy(base.advanced(by: 56), $0.baseAddress!, 32) }
            // 88..<152: TargetEntryId[64]（已预清零，保证 NUL 结尾）
            if !entryUtf8.isEmpty {
                memcpy(base.advanced(by: 88), entryUtf8, entryUtf8.count)
            }
        }

        // 计算整个 4096 字节块的 IEEE CRC32 并回填偏移 12..<16
        let crc = ieeeCRC32(block)
        block.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            var le = crc.littleEndian
            memcpy(base.advanced(by: 12), &le, 4)
        }
        return block
    }

    /// 校验并解析一个 4096 字节的 X1EMBOX1 块（无效 Magic/Version/Seq/CRC32 返回 nil）
    static func parseMailboxBlock(_ block: Data) -> BootMailboxHeader? {
        guard block.count >= BootMailboxHeader.blockSize else { return nil }
        let slice = Data(block.prefix(BootMailboxHeader.blockSize))

        let magicData = slice.subdata(in: 0..<8)
        guard String(data: magicData, encoding: .ascii) == BootMailboxHeader.magicString else {
            return nil
        }

        func readU32(_ offset: Int) -> UInt32 {
            var v: UInt32 = 0
            _ = withUnsafeMutableBytes(of: &v) { dst in
                slice.copyBytes(to: dst, from: offset..<(offset + 4))
            }
            return UInt32(littleEndian: v)
        }
        func readU64(_ offset: Int) -> UInt64 {
            var v: UInt64 = 0
            _ = withUnsafeMutableBytes(of: &v) { dst in
                slice.copyBytes(to: dst, from: offset..<(offset + 8))
            }
            return UInt64(littleEndian: v)
        }

        let version = readU32(8)
        let savedCrc = readU32(12)
        let seq = readU64(16)
        guard version == BootMailboxHeader.versionValue, seq > 0 else { return nil }

        // 置零 CRC 字段后复算全 4096B CRC32
        var verifyBuf = slice
        verifyBuf.replaceSubrange(12..<16, with: Data(count: 4))
        guard ieeeCRC32(verifyBuf) == savedCrc else {
            return nil
        }

        let reqId = slice.subdata(in: 24..<40)
        let mode = readU32(40)
        let totalChunks = readU32(44)
        let totalBytes = readU64(48)
        let sha = slice.subdata(in: 56..<88)
        let targetRaw = slice.subdata(in: 88..<152)
        let nulIdx = targetRaw.firstIndex(of: 0) ?? targetRaw.endIndex
        let targetId = String(data: targetRaw.subdata(in: 0..<nulIdx), encoding: .utf8) ?? ""

        return BootMailboxHeader(
            version: version,
            headerCrc32: savedCrc,
            seq: seq,
            requestId: reqId,
            mode: mode,
            totalChunks: totalChunks,
            totalBytes: totalBytes,
            payloadSha256: sha,
            targetEntryId: targetId
        )
    }

    /// 按 UniXNU 规范将 4 KiB 块复制 4 份（16 KiB），确保跨 APFS 物理块扫描稳定命中
    static func replicateMailboxFile(_ block: Data) -> Data {
        var out = Data(capacity: BootMailboxHeader.blockSize * BootMailboxHeader.replicationCount)
        for _ in 0..<BootMailboxHeader.replicationCount {
            out.append(block)
        }
        return out
    }

    /// 扫描多块 Mailbox 文件，返回合法且 Seq 最大的有效头
    static func scanBestMailbox(in fileData: Data) -> BootMailboxHeader? {
        let blockSize = BootMailboxHeader.blockSize
        var best: BootMailboxHeader? = nil
        var offset = 0
        while offset + blockSize <= fileData.count {
            let chunk = fileData.subdata(in: offset..<(offset + blockSize))
            if let parsed = parseMailboxBlock(chunk) {
                if best == nil || parsed.seq > best!.seq {
                    best = parsed
                }
            }
            offset += blockSize
        }
        return best
    }
}

// MARK: - 多系统启动目标与纯应用层管理器

struct BootSwitchTarget: Identifiable, Codable, Equatable {
    let id: String          // UniXNU TargetEntryId，如 "ubuntu"、"macos-hdr"、"macos-prev"
    let label: String       // 按钮展示名称
    let symbol: String      // SF Symbol 图标名
}

struct BootSwitchState: Equatable {
    var isAvailable: Bool = false
    var mailboxPath: String = ""
    var targets: [BootSwitchTarget] = []
    var pendingEntryId: String? = nil
    var pendingLabel: String? = nil
    var pendingSeq: UInt64 = 0
}

final class BootSwitchManager {
    static let iscMountCandidates: [String] = [
        "/System/Volumes/iSCPreboot",
        "/Volumes/iSCBase"
    ]
    static let stageSubdirName = ".x1e-ota"
    static let mailboxFileName = ".x1e-ota-mailbox.bin"

    static var userTargetsConfigURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("X1EControlBar", isDirectory: true)
            .appendingPathComponent("boot_targets.json")
    }

    static let defaultKnownTargets: [BootSwitchTarget] = [
        BootSwitchTarget(id: "ubuntu", label: "Ubuntu", symbol: "desktopcomputer"),
        BootSwitchTarget(id: "macos-hdr", label: "macOS HDR", symbol: "sparkles"),
        BootSwitchTarget(id: "macos-prev", label: "恢复上一版", symbol: "clock.arrow.circlepath")
    ]

    private let isDemoMode: Bool
    private var demoPendingId: String? = nil
    private var demoPendingSeq: UInt64 = 100

    init(isDemoMode: Bool) {
        self.isDemoMode = isDemoMode
    }

    /// 探测本机 iSC Boot Mailbox 环境并读取当前挂起目标（绝不写磁盘、绝不碰 ESP）
    func probeState() -> BootSwitchState {
        if isDemoMode {
            let pendingLabel = demoPendingId.flatMap { pid in
                Self.defaultKnownTargets.first(where: { $0.id == pid })?.label ?? pid
            }
            return BootSwitchState(
                isAvailable: true,
                mailboxPath: "/System/Volumes/iSCPreboot/.x1e-ota/.x1e-ota-mailbox.bin",
                targets: Self.defaultKnownTargets,
                pendingEntryId: demoPendingId,
                pendingLabel: pendingLabel,
                pendingSeq: demoPendingSeq
            )
        }

        let customTargets = loadCustomTargets()
        guard let mountPath = discoverIscMount() else {
            // 未挂载 Apple_APFS_ISC 卷：若用户没手动配置 targets，则优雅隐藏该卡片
            return BootSwitchState(isAvailable: false)
        }

        let stageDir = (mountPath as NSString).appendingPathComponent(Self.stageSubdirName)
        let mailboxPath = (stageDir as NSString).appendingPathComponent(Self.mailboxFileName)
        let fm = FileManager.default
        let hasStageDir = fm.fileExists(atPath: stageDir)

        // 若未配置 boot_targets.json 且 iSC 中尚未初始化 .x1e-ota 目录，默认不暴露给非 UniXNU 机器
        guard !customTargets.isEmpty || hasStageDir else {
            return BootSwitchState(isAvailable: false)
        }

        let targets = customTargets.isEmpty ? Self.defaultKnownTargets : customTargets
        var state = BootSwitchState(
            isAvailable: true,
            mailboxPath: mailboxPath,
            targets: targets,
            pendingEntryId: nil,
            pendingLabel: nil,
            pendingSeq: 0
        )

        if let data = try? Data(contentsOf: URL(fileURLWithPath: mailboxPath)),
           let header = BootMailboxCodec.scanBestMailbox(in: data) {
            state.pendingSeq = header.seq
            if header.mode == BootMailboxHeader.modeBootOnce || header.mode == BootMailboxHeader.modeApplyOta,
               !header.targetEntryId.isEmpty {
                state.pendingEntryId = header.targetEntryId
                state.pendingLabel = targets.first(where: { $0.id == header.targetEntryId })?.label ?? header.targetEntryId
            }
        }
        return state
    }

    /// 写入一次性启动请求（Mode = 1 BOOT_ONCE），可选发送 loginwindow 温和重启
    func requestBootOnce(target: BootSwitchTarget, restartNow: Bool) -> Result<BootSwitchState, Error> {
        if isDemoMode {
            demoPendingSeq += 1
            demoPendingId = target.id
            return .success(probeState())
        }

        let current = probeState()
        guard current.isAvailable, !current.mailboxPath.isEmpty else {
            return .failure(makeError("未探测到可用的 iSC Boot Mailbox 目录（/System/Volumes/iSCPreboot/.x1e-ota）"))
        }

        let nextSeq = max(Self.nowMicros(), current.pendingSeq &+ 1)
        let block = BootMailboxCodec.packMailboxBlock(
            seq: nextSeq,
            mode: BootMailboxHeader.modeBootOnce,
            targetEntryId: target.id
        )
        let payload = BootMailboxCodec.replicateMailboxFile(block)

        do {
            try writeMailboxAtomically(payload, to: current.mailboxPath)
        } catch {
            return .failure(makeError("写入 iSC Boot Mailbox 失败（请确认目录权限）：\(error.localizedDescription)"))
        }

        if restartNow {
            let status = Self.sendLoginWindowRestart()
            if status != noErr {
                return .failure(makeError("已写入下次启动项「\(target.label)」，但触发系统重启失败（OSStatus \(status)），请手动重启。"))
            }
        }
        return .success(probeState())
    }

    /// 写入更高 Seq 的 Mode = 0 (DISARMED) 墓碑块，中和旧 APFS CoW 块，安全取消挂起的重启目标
    func cancelPendingBoot() -> Result<BootSwitchState, Error> {
        if isDemoMode {
            demoPendingSeq += 1
            demoPendingId = nil
            return .success(probeState())
        }

        let current = probeState()
        guard current.isAvailable, !current.mailboxPath.isEmpty else {
            return .failure(makeError("未探测到 iSC Boot Mailbox"))
        }

        let nextSeq = max(Self.nowMicros(), current.pendingSeq &+ 1)
        let tombstone = BootMailboxCodec.packMailboxBlock(
            seq: nextSeq,
            mode: BootMailboxHeader.modeDisarmed,
            targetEntryId: ""
        )
        let payload = BootMailboxCodec.replicateMailboxFile(tombstone)

        do {
            try writeMailboxAtomically(payload, to: current.mailboxPath)
        } catch {
            return .failure(makeError("写入 DISARMED 取消墓碑失败：\(error.localizedDescription)"))
        }
        return .success(probeState())
    }

    /// 通过 loginwindow kCoreEventClass / kAERestart 触发系统级优雅重启（不强杀前台应用）
    static func sendLoginWindowRestart() -> OSStatus {
        var psn = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: UInt32(kSystemProcess))
        var targetDesc = AEAddressDesc()
        var err = AECreateDesc(
            DescType(typeProcessSerialNumber),
            &psn,
            MemoryLayout<ProcessSerialNumber>.size,
            &targetDesc
        )
        guard err == noErr else { return OSStatus(err) }
        defer { AEDisposeDesc(&targetDesc) }

        var event = AppleEvent()
        err = AECreateAppleEvent(
            AEEventClass(kCoreEventClass),
            AEEventID(kAERestart),
            &targetDesc,
            AEReturnID(kAutoGenerateReturnID),
            AETransactionID(kAnyTransactionID),
            &event
        )
        guard err == noErr else { return OSStatus(err) }
        defer { AEDisposeDesc(&event) }

        return AESendMessage(&event, nil, AESendMode(kAENoReply), Int(kAEDefaultTimeout))
    }

    // MARK: - 内部文件与配置辅助

    private func discoverIscMount() -> String? {
        let fm = FileManager.default
        let existing = Self.iscMountCandidates.filter { path in
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        }
        for cand in existing {
            let sub = (cand as NSString).appendingPathComponent(Self.stageSubdirName)
            if fm.isWritableFile(atPath: sub) {
                return cand
            }
        }
        for cand in existing where fm.isWritableFile(atPath: cand) {
            return cand
        }
        return existing.first
    }

    private func loadCustomTargets() -> [BootSwitchTarget] {
        let url = Self.userTargetsConfigURL
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([BootSwitchTarget].self, from: data) else {
            return []
        }
        return list.filter { !$0.id.isEmpty && !$0.label.isEmpty }
    }

    private func writeMailboxAtomically(_ data: Data, to path: String) throws {
        let targetURL = URL(fileURLWithPath: path)
        let dirURL = targetURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let tmpURL = dirURL.appendingPathComponent(".\(Self.mailboxFileName).tmp.\(ProcessInfo.processInfo.processIdentifier)")
        try data.write(to: tmpURL, options: .atomic)
        // 刷新落盘并原子替换目标文件
        if let fh = try? FileHandle(forUpdating: tmpURL) {
            try? fh.synchronize()
            try? fh.close()
        }
        if FileManager.default.fileExists(atPath: path) {
            _ = try FileManager.default.replaceItemAt(targetURL, withItemAt: tmpURL)
        } else {
            try FileManager.default.moveItem(at: tmpURL, to: targetURL)
        }
    }

    private static func nowMicros() -> UInt64 {
        UInt64(Date().timeIntervalSince1970 * 1_000_000.0)
    }

    private func makeError(_ message: String) -> NSError {
        NSError(domain: "X1EBootSwitch", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
