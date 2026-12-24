import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// 校园卡（科港 ecard）：跳转小程序为主 + 令牌导入临时查询。
///
/// 无令牌时以跳转入口与导入入口为主；有令牌（2 小时窗口）显示
/// 余额、账单、服务端校园码与令牌剩余时间。
/// 充值不做（支付绑微信），离线校园码不做。
/// 供首页以 NavigationLink 推入，本页不自带 NavigationStack。
struct EcardView: View {
    @StateObject private var store = EcardStore()
    @Environment(\.scenePhase) private var scenePhase

    @State private var showingImport = false
    @State private var showingPaymentCode = false
    @State private var showingManualOpenHint = false

    var body: some View {
        List {
            miniProgramSection
            if store.hasToken {
                tokenSection
                balanceSection
                paymentSection
                billsSection
            } else {
                importSection
            }
            funcSection(isPrimary: true)
            funcSection(isPrimary: false)
        }
        .navigationTitle("校园卡")
        .refreshable {
            if store.hasToken {
                await store.reloadAll()
            }
        }
        .task {
            store.refreshTokenState()
            if store.hasToken, store.account == nil {
                await store.reloadAll()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                // 切后台校园码立即失效，回来需重新验证。
                store.stopPaymentCode()
                showingPaymentCode = false
            }
        }
        .sheet(isPresented: $showingImport) {
            EcardImportView(store: store)
        }
        .sheet(isPresented: $showingPaymentCode, onDismiss: {
            store.stopPaymentCode()
        }) {
            EcardPaymentCodeView(store: store)
        }
        .alert("打开科港 ecard", isPresented: $showingManualOpenHint) {
            Button("复制链接并打开微信") {
                EcardMiniProgram.openViaClipboard { _ in }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(EcardMiniProgram.guideText)
        }
        .alert(
            "校园卡",
            isPresented: Binding(
                get: { store.errorMessage != nil },
                set: { if !$0 { store.errorMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    // MARK: - 跳转小程序（主路径）

    private var miniProgramSection: some View {
        Section {
            Button {
                openMiniProgram()
            } label: {
                Label("打开科港 ecard 小程序", systemImage: "arrow.up.forward.app")
                    .foregroundStyle(Color.blue)
            }
        } footer: {
            Text("充值与日常付款在小程序内完成；下方令牌查询为临时方式，约 2 小时有效。")
        }
    }

    private func openMiniProgram() {
        showingManualOpenHint = true
    }

    // MARK: - 无令牌：导入入口

    private var importSection: some View {
        Section("临时查询") {
            Button {
                showingImport = true
            } label: {
                Label("导入令牌查余额 / 账单 / 校园码", systemImage: "key")
            }
        }
    }

    // MARK: - 有令牌：状态与余额

    private var tokenSection: some View {
        Section("令牌") {
            LabeledContent("剩余时间", value: EcardFormat.remaining(store.tokenRemaining))
            Button("重新导入") { showingImport = true }
            Button("清除令牌", role: .destructive) { store.clearToken() }
        }
    }

    private var balanceSection: some View {
        Section("余额") {
            if let account = store.account {
                LabeledContent("校园卡余额") {
                    Text("¥\(EcardFormat.yuan(account.balance))")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Color.blue)
                }
                if let subsidy = account.subsidyBalance, subsidy != 0 {
                    LabeledContent("补助余额", value: "¥\(EcardFormat.yuan(subsidy))")
                }
                if let status = account.cardStatus {
                    LabeledContent("卡状态", value: status)
                }
                if let expireDate = account.expireDate {
                    LabeledContent("卡有效期", value: expireDate)
                }
            } else if store.isLoading {
                HStack {
                    ProgressView()
                    Text("加载中").foregroundStyle(.secondary)
                }
            } else {
                Text("暂无数据，下拉刷新").foregroundStyle(.secondary)
            }
        }
    }

    private var paymentSection: some View {
        Section("校园码") {
            Button {
                Task {
                    if await store.startPaymentCode() {
                        showingPaymentCode = true
                    }
                }
            } label: {
                Label("显示校园码", systemImage: "qrcode")
            }
        }
    }

    // MARK: - 账单

    private var billsSection: some View {
        Section("账单") {
            DatePicker(
                "开始日期",
                selection: $store.billStartDate,
                displayedComponents: .date
            )
            DatePicker(
                "结束日期",
                selection: $store.billEndDate,
                displayedComponents: .date
            )
            Button("按日期查询") {
                Task { await store.reloadBills() }
            }
            .disabled(store.isLoading)

            if let consumeTotal = store.billTotals[2] {
                LabeledContent("消费合计", value: "¥\(EcardFormat.yuan(consumeTotal))")
            }
            if let chargeTotal = store.billTotals[1] {
                LabeledContent("充值合计", value: "¥\(EcardFormat.yuan(chargeTotal))")
            }

            if store.bills.isEmpty {
                Text(store.isLoading ? "加载中" : "该时间段暂无账单")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.bills) { bill in
                    billRow(bill)
                }
                if store.hasMoreBills {
                    Button(store.isLoading ? "加载中" : "加载更多") {
                        Task { await store.loadMoreBills() }
                    }
                    .disabled(store.isLoading)
                }
            }
        }
    }

    private func billRow(_ bill: EcardBill) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(bill.title)
                Text(billSubtitle(bill))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(EcardFormat.signedYuan(bill.amount))
                .foregroundStyle(bill.amount > 0 ? Color.green : Color.primary)
                .monospacedDigit()
        }
    }

    private func billSubtitle(_ bill: EcardBill) -> String {
        var parts = [bill.tradeTypeLabel]
        if let date = bill.date {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            parts.append(formatter.string(from: date))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - funcPart 入口（静态 9 项，未实现项跳小程序）

    private func funcSection(isPrimary: Bool) -> some View {
        Section(isPrimary ? "常用功能" : "卡务中心") {
            ForEach(EcardFuncItem.all.filter { $0.isPrimary == isPrimary }) { item in
                Button {
                    handleFuncItem(item)
                } label: {
                    HStack {
                        Label(item.title, systemImage: item.systemImage)
                            .foregroundStyle(Color.primary)
                        Spacer()
                        if !item.isInApp {
                            Image(systemName: "arrow.up.forward")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func handleFuncItem(_ item: EcardFuncItem) {
        if item.isInApp {
            // 校园码：有令牌走 App 内校园码，无令牌先导入。
            if store.hasToken {
                Task {
                    if await store.startPaymentCode() {
                        showingPaymentCode = true
                    }
                }
            } else {
                showingImport = true
            }
        } else {
            openMiniProgram()
        }
    }
}

// MARK: - 令牌导入

private struct EcardImportView: View {
    @ObservedObject var store: EcardStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var importError: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 120)
                        .font(.footnote.monospaced())
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("从剪贴板粘贴") {
                        text = UIPasteboard.general.string ?? ""
                    }
                } header: {
                    Text("粘贴 JWT 令牌")
                } footer: {
                    Text("在电脑微信打开科港 ecard 后，从抓包工具复制请求头 sw-Authorization 的值粘贴到这里，约 2 小时有效，到期需重新导入。令牌只存在本机钥匙串。")
                }
                if let importError {
                    Section {
                        Text(importError).foregroundStyle(Color.red)
                    }
                }
                Section {
                    Button("导入") {
                        if store.importToken(text) {
                            text = ""
                            importError = nil
                            dismiss()
                        } else {
                            // 错误在导入页内提示，避免与主页 alert 叠加。
                            importError = store.errorMessage
                            store.errorMessage = nil
                        }
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("导入令牌")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 校园码（证件照+姓名+学号打码+实时时间+二维码，60 秒刷新，切后台失效）

private struct EcardPaymentCodeView: View {
    @ObservedObject var store: EcardStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var previousBrightness: CGFloat?

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    if let data = store.photoData, let photo = UIImage(data: data) {
                        Image(uiImage: photo)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 56, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        Image(systemName: "person.crop.rectangle")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                            .frame(width: 56, height: 72)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(store.account?.name ?? "—")
                            .font(.headline)
                        if let masked = store.account?.maskedStuempno {
                            Text(masked)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(context.date, format: .dateTime.year().month().day()
                                .hour().minute().second())
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    Spacer()
                }
                if let code = store.paymentCode {
                    if let qrImage = EcardCodeImage.qrCode(code) {
                        Image(uiImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 260)
                            .padding(16)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                    }
                    Text("请将二维码对准扫描设备")
                        .foregroundStyle(.secondary)
                    Text("\(store.paymentCodeRemaining) 秒后自动刷新")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    if let message = store.paymentNotifyMessage {
                        Text(message).foregroundStyle(Color.green)
                    }
                    Button("立即刷新") { store.refreshPaymentCodeNow() }
                } else if store.isPaymentLoading {
                    ProgressView("正在获取校园码")
                } else {
                    Text("校园码已失效，请关闭后重新打开")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let account = store.account {
                    LabeledContent("账户余额", value: "¥\(EcardFormat.yuan(account.balance))")
                        .font(.headline)
                }
            }
            .padding()
            .navigationTitle("校园码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                previousBrightness = UIScreen.main.brightness
                UIScreen.main.brightness = 1.0
            }
            .onDisappear {
                restoreBrightness()
                store.stopPaymentCode()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    restoreBrightness()
                    store.stopPaymentCode()
                    dismiss()
                }
            }
        }
    }

    private func restoreBrightness() {
        if let previousBrightness {
            UIScreen.main.brightness = previousBrightness
            self.previousBrightness = nil
        }
    }
}

// MARK: - 码图生成（CoreImage，码字符串本地绘图，与小程序一致）

private enum EcardCodeImage {
    private static let context = CIContext()

    static func qrCode(_ string: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    static func barcode(_ string: String) -> UIImage? {
        let filter = CIFilter.code128BarcodeGenerator()
        filter.message = Data(string.utf8)
        filter.quietSpace = 7
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 4, y: 4))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
