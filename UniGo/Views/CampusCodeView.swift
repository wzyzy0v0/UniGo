import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 校园码页：只做门禁刷码。证件照、姓名、学号打码、实时时间、
/// 二维码 60 秒自动刷新（可手动），亮度拉满，切后台失效码面。
/// 有网且令牌有效时出在线码，无网用缓存材料出离线码并标注。
/// 缺算法文件或密钥时引导导入，不白屏。
struct CampusCodeView: View {
    @ObservedObject private var service = CampusCodeService.shared
    @Environment(\.scenePhase) private var scenePhase

    @State private var generator = WasmCodeGenerator()
    @State private var codeString: String?
    @State private var isOnlineCode = false
    @State private var now = Date()
    @State private var secondsToRefresh = 60
    @State private var tokenInput = ""
    @State private var showTokenImport = false
    @State private var showFileImporter = false
    @State private var previousBrightness: CGFloat?
    @State private var isGenerating = false
    /// 手动刷新 3 秒冷却，防连点（与小程序口径一致）。
    @State private var manualCooldown = 0

    private let timer = Timer.publish(every: 1, on: .main, in: .common)
        .autoconnect()

    var body: some View {
        List {
            if service.hasKeys && service.hasWasmFile {
                codeSection
            } else {
                setupSection
            }
            statusSection
            manageSection
        }
        .navigationTitle("校园码")
        .onAppear {
            service.reloadState()
            raiseBrightness()
            Task { await refreshCode() }
        }
        .onDisappear { restoreBrightness() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                raiseBrightness()
                Task { await refreshCode() }
            } else {
                // 切后台失效码面，回前台重新生成。
                codeString = nil
                restoreBrightness()
            }
        }
        .onReceive(timer) { date in
            now = date
            if manualCooldown > 0 { manualCooldown -= 1 }
            guard codeString != nil, scenePhase == .active else { return }
            secondsToRefresh -= 1
            if secondsToRefresh <= 0 {
                Task { await refreshCode() }
            }
        }
        .sheet(isPresented: $showTokenImport) { tokenImportSheet }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [
                UTType(filenameExtension: "wasm") ?? .data
            ]
        ) { result in
            if case .success(let url) = result {
                service.importWasmFile(from: url)
                generator.reset()
                Task { await refreshCode() }
            }
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { service.lastError != nil },
                set: { if !$0 { service.lastError = nil } }
            )
        ) {
            Button("好", role: .cancel) { service.lastError = nil }
        } message: {
            Text(service.lastError ?? "")
        }
    }

    // MARK: - 码面

    private var codeSection: some View {
        Section {
            VStack(spacing: 14) {
                HStack(spacing: 14) {
                    photoView
                    VStack(alignment: .leading, spacing: 4) {
                        Text(service.username ?? "校园码")
                            .font(.title3.weight(.semibold))
                        Text(service.maskedStuempno)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer()
                }
                Text(timeText)
                    .font(.title2.weight(.medium))
                    .monospacedDigit()
                Text("请将二维码对准扫描设备")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                qrView
                Text(isOnlineCode ? "在线码" : "离线模式")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("二维码每 60 秒刷新一次 · \(secondsToRefresh) 秒后刷新")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button {
                    manualCooldown = 3
                    Task { await refreshCode() }
                } label: {
                    Label(
                        manualCooldown > 0
                            ? "刷新（\(manualCooldown) 秒后可再点）" : "刷新",
                        systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isGenerating || manualCooldown > 0)
            }
            .padding(.vertical, 8)
            .listRowSeparator(.hidden)
        }
    }

    @ViewBuilder
    private var photoView: some View {
        if let data = service.photoData, let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 64, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.secondary.opacity(0.15))
                .frame(width: 64, height: 84)
                .overlay {
                    Image(systemName: "person.crop.rectangle")
                        .foregroundStyle(.secondary)
                }
        }
    }

    @ViewBuilder
    private var qrView: some View {
        if let codeString, let image = Self.qrImage(for: codeString) {
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(width: 240, height: 240)
                .padding(12)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 12))
        } else {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.secondary.opacity(0.12))
                .frame(width: 264, height: 264)
                .overlay {
                    if isGenerating {
                        ProgressView()
                    } else {
                        Text("码面已失效，点刷新重新生成")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
        }
    }

    private var timeText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: now)
    }

    private static func qrImage(for string: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(
            by: CGAffineTransform(scaleX: 12, y: 12))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent)
        else { return nil }
        return UIImage(cgImage: cgImage)
    }

    // MARK: - 引导与状态

    private var setupSection: some View {
        Section("开始使用") {
            if !service.hasWasmFile {
                Label(
                    "先导入算法文件（unicore_wasm_bg.wasm），文件由你自备，"
                        + "不随应用分发",
                    systemImage: "doc.badge.plus")
                Button {
                    showFileImporter = true
                } label: {
                    Label("导入算法文件", systemImage: "square.and.arrow.down")
                }
            }
            if !service.hasKeys {
                Label(
                    "再导入本人登录会话令牌，拉取离线码密钥后 14 天内"
                        + "断网也能出码",
                    systemImage: "key")
                Button {
                    showTokenImport = true
                } label: {
                    Label("导入令牌", systemImage: "person.badge.key")
                }
            }
        }
    }

    private var statusSection: some View {
        Section("状态") {
            LabeledContent(
                "算法文件",
                value: service.hasWasmFile
                    ? "已导入（\(service.wasmFileSize ?? 0) 字节）"
                    : "未导入")
            LabeledContent(
                "离线码密钥",
                value: keyStatusText)
            LabeledContent(
                "令牌",
                value: service.tokenValid ? "有效" : "已失效或未导入")
            if let days = service.keysDaysLeft, days <= 2, days >= 0 {
                Label(
                    "密钥 \(days) 天内到期，请重新导入令牌刷新",
                    systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if service.keysExpired && service.hasKeys {
                Label(
                    "密钥已过期，离线码可能无法刷开，请重新导入令牌",
                    systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
        }
    }

    private var keyStatusText: String {
        guard service.hasKeys else { return "未拉取" }
        if let days = service.keysDaysLeft {
            return days >= 0 ? "剩余 \(days) 天" : "已过期"
        }
        return "已缓存"
    }

    private var manageSection: some View {
        Section("管理") {
            Button {
                showTokenImport = true
            } label: {
                Label("重新导入令牌刷新密钥", systemImage: "arrow.triangle.2.circlepath")
            }
            Button {
                showFileImporter = true
            } label: {
                Label("重新导入算法文件", systemImage: "doc.badge.gearshape")
            }
            if service.hasWasmFile {
                Button(role: .destructive) {
                    service.removeWasmFile()
                    generator.reset()
                    codeString = nil
                } label: {
                    Label("删除算法文件", systemImage: "trash")
                }
            }
        }
    }

    private var tokenImportSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("粘贴本人登录会话令牌", text: $tokenInput,
                              axis: .vertical)
                        .lineLimit(3...6)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } footer: {
                    Text("令牌只保存在本机钥匙串，用于拉取离线码密钥；"
                        + "令牌 2 小时失效不影响已缓存的离线码，"
                        + "密钥 14 天刷新一次。")
                }
                Section {
                    Button {
                        let token = tokenInput
                        tokenInput = ""
                        showTokenImport = false
                        Task {
                            await service.importTokenAndFetchKeys(token)
                            generator.reset()
                            await refreshCode()
                        }
                    } label: {
                        if service.isBusy {
                            ProgressView()
                        } else {
                            Text("导入并拉取密钥")
                        }
                    }
                    .disabled(
                        tokenInput.trimmingCharacters(
                            in: .whitespacesAndNewlines).isEmpty
                            || service.isBusy)
                }
            }
            .navigationTitle("导入令牌")
            .toolbar {
                Button("取消") {
                    tokenInput = ""
                    showTokenImport = false
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - 出码

    private func refreshCode() async {
        guard service.hasKeys, service.hasWasmFile, !isGenerating else {
            return
        }
        guard let key = KeychainStore.get(CredentialKey.campusCodeKey),
              let privateKey = KeychainStore.get(
                CredentialKey.campusCodePrivateKey),
              let cachedEncrypted = KeychainStore.get(
                CredentialKey.campusCodeEncrypted),
              let stuempno = service.stuempno
        else { return }
        isGenerating = true
        defer { isGenerating = false }
        do {
            try await generator.prepare()
            let contextOK = try await generator.createContext(
                key: key, stuempno: stuempno)
            guard contextOK else {
                service.lastError = "密钥校验未通过，请重新导入令牌刷新密钥"
                codeString = nil
                return
            }
            var encrypted = cachedEncrypted
            var online = false
            if let fresh = await service.fetchOnlineEncrypted() {
                encrypted = fresh
                online = true
            }
            codeString = try await generator.generate(
                encrypted: encrypted, privateKey: privateKey,
                timestamp: Date().timeIntervalSince1970)
            isOnlineCode = online
            secondsToRefresh = 60
        } catch {
            codeString = nil
            service.lastError = (error as? LocalizedError)?.errorDescription
                ?? "出码失败，请重新导入算法文件或令牌"
        }
    }

    // MARK: - 亮度

    private func raiseBrightness() {
        if previousBrightness == nil {
            previousBrightness = UIScreen.main.brightness
        }
        UIScreen.main.brightness = 1
    }

    private func restoreBrightness() {
        if let previousBrightness {
            UIScreen.main.brightness = previousBrightness
            self.previousBrightness = nil
        }
    }
}
