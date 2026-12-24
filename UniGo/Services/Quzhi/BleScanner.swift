import Foundation
import CoreBluetooth
import Combine

// BLE 扫描器：发现附近水表。移植自 LinYu iOS（MIT）的 BLEScanner。
// iOS 不暴露 CBPeripheral 的 MAC，但凯路水表把 MAC 放在广播
// manufacturerData（00 00 + 6 字节 MAC），去掉冒号即 snCode。
// 全 App 只保留一个 CBCentralManager：peripheral 绑定于创建它的
// central，换 central 连接会报 invalid parameters。

struct DiscoveredPeripheral: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rssi: Int
    let serviceUUIDs: [String]
    let manufacturerData: Data?
    let isConnectable: Bool
    let lastSeen: Date

    static let klcxkjServiceUUID = "FEE7"

    var hasKlcxkjService: Bool {
        serviceUUIDs.contains { $0.uppercased() == Self.klcxkjServiceUUID }
    }

    var parsedSnCode: String? { DeviceAddress.advertisedSN(manufacturerData) }

    /// 是不是热水器：名字含 KLCXKJ-Water（Android 判据），
    /// 或 FEE7 + 能解析出 snCode（iOS 名字缓存未命中的兜底，两条须同时成立）。
    var looksLikeWaterMeter: Bool {
        if name.localizedCaseInsensitiveContains("KLCXKJ-Water") { return true }
        return hasKlcxkjService && parsedSnCode != nil
    }
}

final class BleScanner: NSObject, ObservableObject {
    @Published private(set) var devices: [DiscoveredPeripheral] = []
    @Published private(set) var isScanning = false
    @Published private(set) var stateText = "未开始"

    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var scanTimer: Timer?
    private var pendingStart = false

    /// 业务会话（连接事件转发给它）。
    weak var activeSession: BleSession?
    /// 扫到新水表时回调 snCode，供上层查台账补房间名。
    var onDiscoveredSn: ((String) -> Void)?
    var manager: CBCentralManager? { central }

    /// 附近水表（已过滤无关外设），扫描中原位更新、结束时按信号排序。
    var waterMeters: [DiscoveredPeripheral] {
        devices.filter { $0.looksLikeWaterMeter }
    }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    static let scanDuration: TimeInterval = 5

    func start() {
        devices.removeAll()
        peripherals.removeAll()
        guard let central else { pendingStart = true; return }
        if central.state == .poweredOn {
            pendingStart = false
            beginScan(central)
        } else {
            pendingStart = true
            stateText = "等待蓝牙就绪（当前：\(describe(central.state))）"
        }
    }

    func stop() {
        pendingStart = false
        scanTimer?.invalidate()
        scanTimer = nil
        if let central, central.state == .poweredOn {
            central.stopScan()
        }
        isScanning = false
    }

    /// 按 snCode 取扫描缓存的 peripheral（iOS 不能用 MAC 新建连接对象）。
    func peripheral(forSn sn: String) -> CBPeripheral? {
        guard let key = DeviceAddress.normalize(sn) else { return nil }
        let matches = devices.filter { $0.parsedSnCode == key }
        guard matches.count == 1, let found = matches.first else { return nil }
        return peripherals[found.id]
    }

    func peripheral(for id: UUID) -> CBPeripheral? { peripherals[id] }

    /// 扫到目标 snCode 为止（最长 timeout 秒），返回可连接的 peripheral。
    func findPeripheral(snCode: String, timeout: TimeInterval = 8) async -> CBPeripheral? {
        if let existing = peripheral(forSn: snCode) { return existing }
        start()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled { break }
            if let found = peripheral(forSn: snCode) {
                stop()
                return found
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        stop()
        return peripheral(forSn: snCode)
    }

    private func beginScan(_ central: CBCentralManager) {
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        isScanning = true
        stateText = "正在扫描…"
        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: Self.scanDuration,
                                         repeats: false) { [weak self] _ in
            self?.finishScan()
        }
    }

    private func finishScan() {
        guard isScanning else { return }
        central?.stopScan()
        scanTimer = nil
        // 排序只在结束后做一次，避免扫描中列表跳动点错设备。
        devices = devices.sorted { $0.rssi > $1.rssi }
        isScanning = false
        stateText = "扫描完成（\(waterMeters.count) 台水表）"
    }

    private func describe(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "已开启"
        case .poweredOff: return "未开启"
        case .unauthorized: return "未授权"
        case .unsupported: return "不支持"
        case .resetting: return "重置中"
        default: return "未知"
        }
    }
}

extension BleScanner: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        stateText = describe(central.state)
        if central.state != .poweredOn, isScanning { stop() }
        if central.state == .poweredOn, pendingStart {
            pendingStart = false
            beginScan(central)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard let session = activeSession else { return }
        Task { @MainActor in session.handleDidConnect(peripheral) }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        guard let session = activeSession else { return }
        Task { @MainActor in session.handleDidFailToConnect(peripheral, error: error) }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard let session = activeSession else { return }
        Task { @MainActor in session.handleDidDisconnect(peripheral, error: error) }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard isScanning, central === self.central else { return }
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let serviceUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?
            .map { $0.uuidString } ?? []
        let manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? Bool) ?? false
        let item = DiscoveredPeripheral(
            id: peripheral.identifier,
            name: localName ?? peripheral.name ?? "(无名称)",
            rssi: RSSI.intValue == 127 ? 0 : RSSI.intValue,
            serviceUUIDs: serviceUUIDs,
            manufacturerData: manufacturer,
            isConnectable: connectable,
            lastSeen: Date())
        peripherals[item.id] = peripheral
        if let index = devices.firstIndex(where: { $0.id == item.id }) {
            devices[index] = item
        } else {
            devices.append(item)
            if item.looksLikeWaterMeter, let sn = item.parsedSnCode {
                onDiscoveredSn?(sn)
            }
        }
    }
}
