import Foundation
import CoreBluetooth
import Combine

// 蓝牙水表会话：连接、服务发现、分片收发、五条业务命令。
// 移植自 LinYu iOS（MIT）的 BleSession。
// 三个时序：①连上不算可用，等服务发现 + 通知开启全部完成；
// ②分片逐片等 write 回执（连写丢片且静默失败）；
// ③发命令前先 drain 残留帧（设备会推上一笔未结算帧，
// 不清会把旧帧当本次应答，对账失败 170）。

@MainActor
final class BleSession: NSObject, ObservableObject {
    enum Phase: Equatable {
        case idle, connecting, discovering, ready
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var statusText = "未连接"

    private static let serviceUUID = CBUUID(string: "FF00")
    private static let notifyUUID = CBUUID(string: "FF01")
    private static let writeUUID = CBUUID(string: "FF02")
    private static let chunkSize = 20
    private static let chunkGapNs: UInt64 = 20_000_000
    private static let ackOK: UInt8 = 0x80

    static let cmdRate: UInt8 = 0x21       // 下发费率（开阀）
    static let cmdClose: UInt8 = 0x22      // 关阀
    static let cmdQuery: UInt8 = 0x23      // 查询状态
    static let cmdCollect: UInt8 = 0x85    // 采集消费数据
    static let cmdWriteBack: UInt8 = 0x86  // 写回清记录

    private weak var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?

    private var connectContinuation: CheckedContinuation<Bool, Never>?
    private var callbackGuard = BleCallbackGuard()
    private var replyTokens: [UInt8: UUID] = [:]
    private var earlyReply = BleReplyBuffer()
    private var writeToken = 0
    private var writeContinuation: CheckedContinuation<Bool, Never>?
    private var replyWaiters: [UInt8: CheckedContinuation<[UInt8]?, Never>] = [:]
    private var rxBuffer = Data()
    private var servicesPending = 0
    private var notifyEnabled = false
    private var connectTimeoutWork: DispatchWorkItem?

    // MARK: - 连接

    @discardableResult
    func connect(peripheral p: CBPeripheral, using manager: CBCentralManager,
                 timeout: TimeInterval = 15) async -> Bool {
        central = manager
        guard manager.state == .poweredOn else {
            setPhase(.failed("蓝牙不可用，请检查蓝牙开关和权限"))
            return false
        }
        if peripheral != nil { disconnect() }
        let deadline = Date().addingTimeInterval(timeout)
        while callbackGuard.isRetiring(p.identifier) {
            guard Date() < deadline else {
                setPhase(.failed("等待旧连接断开超时，请检查蓝牙后重试"))
                return false
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        guard let generation = callbackGuard.begin(p.identifier) else { return false }
        resetBuffers()
        writeChar = nil
        notifyChar = nil
        peripheral = p
        p.delegate = self
        setPhase(.connecting)

        let ok = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            connectContinuation = cont
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.callbackGuard.accepts(p.identifier, generation: generation),
                      self.phase == .connecting || self.phase == .discovering else { return }
                self.setPhase(.failed("连接超时，请靠近设备重试"))
                self.connectContinuation?.resume(returning: false)
                self.connectContinuation = nil
                if let current = self.peripheral {
                    self.callbackGuard.retire(current.identifier,
                                              waitForTerminal: current.state != .disconnected)
                    self.central?.cancelPeripheralConnection(current)
                }
            }
            connectTimeoutWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
            manager.connect(p, options: nil)
        }

        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
        if ok { setPhase(.ready) }
        return ok && callbackGuard.accepts(p.identifier, generation: generation)
    }

    func disconnect() {
        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
        connectContinuation?.resume(returning: false)
        connectContinuation = nil
        if let p = peripheral, let central {
            callbackGuard.retire(p.identifier, waitForTerminal: p.state != .disconnected)
            central.cancelPeripheralConnection(p)
        }
        resetBuffers()
        peripheral = nil
        writeChar = nil
        notifyChar = nil
        notifyEnabled = false
        setPhase(.idle)
        statusText = "已断开"
    }

    // MARK: - 五条命令

    /// 查询状态 0x23（只读）。
    func query(timeout: TimeInterval = 8) async -> DeviceState? {
        guard phase == .ready else { return nil }
        drainIncoming()
        guard let payload = await sendAndAwait(cmd: Self.cmdQuery, data: [0], timeout: timeout)
        else { return nil }
        return DeviceStateParser.parse(payload)
    }

    /// 下发费率包 0x21（真正开阀）。downData 必须原样使用。
    func writeRate(_ downData: [UInt8], timeout: TimeInterval = 10) async -> Bool {
        guard phase == .ready else { return false }
        drainIncoming()
        guard let payload = await sendAndAwait(cmd: Self.cmdRate, data: downData, timeout: timeout)
        else { return false }
        return payload.first == Self.ackOK
    }

    enum ValveCloseResult {
        case ok
        case alreadyClosed // 81 01：水已关，继续结算
        case noReply       // 无证据，水可能还在流

        var waterStopped: Bool { self == .ok || self == .alreadyClosed }
    }

    /// 关阀 0x22。
    func closeValve(timeout: TimeInterval = 8) async -> ValveCloseResult {
        guard phase == .ready else { return .noReply }
        drainIncoming()
        guard let payload = await sendAndAwait(cmd: Self.cmdClose, data: [0], timeout: timeout)
        else { return .noReply }
        if payload.first == Self.ackOK { return .ok }
        if payload.first == 0x81 { return .alreadyClosed }
        return .noReply
    }

    /// 采集消费数据 0x85。
    func collect(timeout: TimeInterval = 10) async -> [UInt8]? {
        guard phase == .ready else { return nil }
        drainIncoming()
        return await sendAndAwait(cmd: Self.cmdCollect, data: [0], timeout: timeout)
    }

    /// 写回设备存储 0x86（清离线记录）。
    func writeBack(_ data: [UInt8], timeout: TimeInterval = 10) async -> Bool {
        guard phase == .ready else { return false }
        drainIncoming()
        guard let payload = await sendAndAwait(cmd: Self.cmdWriteBack, data: data, timeout: timeout)
        else { return false }
        return payload.first == Self.ackOK
    }

    // MARK: - 收发核心

    private func sendAndAwait(cmd: UInt8, data: [UInt8], timeout: TimeInterval) async -> [UInt8]? {
        guard let request = earlyReply.begin(command: cmd) else { return nil }
        defer { earlyReply.finish(request) }
        let generation = callbackGuard.generation
        let wire = BleFrame.cmdToWire(cmd: cmd, data: data)
        guard await writeChunks(wire) else { return nil }
        guard callbackGuard.generation == generation else { return nil }
        if let reply = earlyReply.take(request) { return reply }
        return await awaitReply(cmd: cmd, timeout: timeout)
    }

    private func writeChunks(_ wire: [UInt8]) async -> Bool {
        guard let peripheral, let char = writeChar else { return false }
        let generation = callbackGuard.generation
        var offset = 0
        while offset < wire.count {
            guard callbackGuard.accepts(peripheral.identifier, generation: generation),
                  phase == .ready else { return false }
            let len = min(Self.chunkSize, wire.count - offset)
            let chunk = Array(wire[offset..<(offset + len)])
            writeToken += 1
            let token = writeToken
            let ok = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                writeContinuation = cont
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    guard let self, self.writeToken == token,
                          let c = self.writeContinuation else { return }
                    self.writeContinuation = nil
                    c.resume(returning: false)
                }
                peripheral.writeValue(Data(chunk), for: char, type: .withResponse)
            }
            if !ok { return false }
            offset += len
            if offset < wire.count {
                try? await Task.sleep(nanoseconds: Self.chunkGapNs)
            }
        }
        return true
    }

    private func awaitReply(cmd: UInt8, timeout: TimeInterval) async -> [UInt8]? {
        let token = UUID()
        return await withCheckedContinuation { (cont: CheckedContinuation<[UInt8]?, Never>) in
            replyWaiters.removeValue(forKey: cmd)?.resume(returning: nil)
            replyTokens[cmd] = token
            replyWaiters[cmd] = cont
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, self.replyTokens[cmd] == token else { return }
                self.replyTokens[cmd] = nil
                self.replyWaiters.removeValue(forKey: cmd)?.resume(returning: nil)
            }
        }
    }

    private func appendAndDispatch(_ bytes: [UInt8]) {
        rxBuffer.append(contentsOf: bytes)
        let all = [UInt8](rxBuffer)
        var frames: [[UInt8]] = []
        var start = 0
        for i in all.indices where all[i] == BleFrame.wireEnd {
            frames.append(Array(all[start...i]))
            start = i + 1
        }
        rxBuffer = Data(all[start...])
        for f in frames {
            guard let frame = BleFrame.parseWire(f) else {
                QuzhiLog.warn("BLE 收帧非法（CRC/格式，\(f.count)B）")
                continue
            }
            let cmd = BleFrame.cmdOf(frame)
            let payload = BleFrame.payloadOf(frame) ?? []
            if let waiter = replyWaiters.removeValue(forKey: cmd) {
                replyTokens[cmd] = nil
                waiter.resume(returning: payload)
            } else {
                earlyReply.offer(command: cmd, payload: payload)
            }
        }
    }

    private func drainIncoming() {
        rxBuffer.removeAll()
    }

    private func resetBuffers() {
        earlyReply.reset()
        rxBuffer.removeAll()
        replyWaiters.values.forEach { $0.resume(returning: nil) }
        replyWaiters.removeAll()
        replyTokens.removeAll()
        writeContinuation?.resume(returning: false)
        writeContinuation = nil
        servicesPending = 0
        notifyEnabled = false
    }

    private func setPhase(_ p: Phase) {
        phase = p
        switch p {
        case .idle: statusText = "未连接"
        case .connecting: statusText = "正在连接…"
        case .discovering: statusText = "正在发现服务…"
        case .ready: statusText = "已连接"
        case .failed(let m): statusText = m
        }
    }

    private func acceptsCallback(_ p: CBPeripheral) -> Bool {
        peripheral === p && callbackGuard.accepts(p.identifier, generation: callbackGuard.generation)
    }

    private func failConnect(_ message: String) {
        setPhase(.failed(message))
        connectContinuation?.resume(returning: false)
        connectContinuation = nil
    }

    private func checkReady() {
        guard phase == .discovering || phase == .connecting else { return }
        guard servicesPending <= 0 else { return }
        guard writeChar != nil, notifyChar != nil else {
            failConnect("设备不支持当前蓝牙控制方式")
            return
        }
        guard notifyEnabled else { return }
        setPhase(.ready)
        connectContinuation?.resume(returning: true)
        connectContinuation = nil
    }
}

// MARK: - BleScanner 转发的连接事件

extension BleSession {
    func handleDidConnect(_ p: CBPeripheral) {
        guard phase == .connecting, acceptsCallback(p) else { return }
        peripheral = p
        p.delegate = self
        setPhase(.discovering)
        p.discoverServices([Self.serviceUUID])
    }

    func handleDidFailToConnect(_ p: CBPeripheral, error: Error?) {
        if callbackGuard.finishRetiring(p.identifier) { return }
        guard acceptsCallback(p), phase == .connecting else { return }
        failConnect("蓝牙连接失败，请重试")
        callbackGuard.retire(p.identifier, waitForTerminal: false)
        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
        resetBuffers()
    }

    func handleDidDisconnect(_ p: CBPeripheral, error: Error?) {
        if callbackGuard.finishRetiring(p.identifier) { return }
        guard acceptsCallback(p) else { return }
        setPhase(.failed("连接已断开"))
        callbackGuard.retire(p.identifier, waitForTerminal: false)
        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
        connectContinuation?.resume(returning: false)
        connectContinuation = nil
        resetBuffers()
    }
}

// MARK: - CBPeripheralDelegate

extension BleSession: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            guard self.acceptsCallback(peripheral), self.phase == .discovering else { return }
            let services = (peripheral.services ?? []).filter { $0.uuid == Self.serviceUUID }
            guard error == nil, !services.isEmpty else {
                self.failConnect("设备不支持当前蓝牙控制方式")
                return
            }
            self.servicesPending = services.count
            for s in services {
                peripheral.discoverCharacteristics([Self.notifyUUID, Self.writeUUID], for: s)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        Task { @MainActor in
            guard self.acceptsCallback(peripheral), self.phase == .discovering else { return }
            guard error == nil else {
                self.failConnect("发现特征失败")
                return
            }
            for c in service.characteristics ?? [] {
                if c.uuid == Self.notifyUUID {
                    self.notifyChar = c
                    peripheral.setNotifyValue(true, for: c)
                }
                if c.uuid == Self.writeUUID {
                    self.writeChar = c
                }
            }
            self.servicesPending -= 1
            self.checkReady()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didUpdateNotificationStateFor characteristic: CBCharacteristic,
                                error: Error?) {
        Task { @MainActor in
            guard self.acceptsCallback(peripheral), self.phase == .discovering,
                  self.notifyChar === characteristic else { return }
            guard error == nil, characteristic.isNotifying else {
                self.failConnect("开启通知失败")
                return
            }
            self.notifyEnabled = true
            self.checkReady()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didWriteValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        Task { @MainActor in
            guard self.acceptsCallback(peripheral), self.phase == .ready,
                  self.writeChar === characteristic else { return }
            self.writeContinuation?.resume(returning: error == nil)
            self.writeContinuation = nil
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        guard error == nil, let data = characteristic.value else { return }
        let bytes = [UInt8](data)
        Task { @MainActor in
            guard self.acceptsCallback(peripheral), self.phase == .ready,
                  self.notifyChar === characteristic else { return }
            self.appendAndDispatch(bytes)
        }
    }
}
