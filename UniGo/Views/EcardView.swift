import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// 校园卡（科港 ecard）：跳转小程序为主 + 令牌导入临时查询。
///
/// 无令牌时以跳转入口与导入入口为主；有令牌（2 小时窗口）显示
/// 余额、账单、服务端付款码与令牌剩余时间。
/// 充值不做（支付绑微信），离线付款码不做。
/// 供 LifeView 以 NavigationLink 推入，本页不自带 NavigationStack。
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
                // 切后台付款码立即失效，回来需重新验证。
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
        .alert("无法打开微信", isPresented: $showingManualOpenHint) {
            Button("复制小程序名称") {
                UIPasteboard.general.string = EcardMiniProgram.displayName
            }
            Button("好", role: .cancel) {}
        } message: {
            Text("请手动打开微信，搜索「\(EcardMiniProgram.displayName)」小程序。")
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
        EcardMiniProgram.open { success in
            if !success {
                showingManualOpenHint = true
            }
        }
    }

    // MARK: - 无令牌：导入入口

    private var importSection: some View {
        Section("临时查询") {
            Button {
                showingImport = true
            } label: {
                Label("导入令牌查余额 / 账单 / 付款码", systemImage: "key")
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
        Section("付款码") {
            Button {
                Task {
                    if await store.startPaymentCode() {
                        showingPaymentCode = true
                    }
                }
            } label: {
                Label("显示付款码（需验证身份）", systemImage: "qrcode")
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
            // 校园码：有令牌走 App 内付款码，无令牌先导入。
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

// MARK: - 付款码（Face ID 后显示，60 秒刷新，切后台失效）

private struct EcardPaymentCodeView: View {
    @ObservedObject var store: EcardStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var previousBrightness: CGFloat?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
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
                    if let barcodeImage = EcardCodeImage.barcode(code) {
                        Image(uiImage: barcodeImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 300, maxHeight: 80)
                            .padding(12)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    Text("\(store.paymentCodeRemaining) 秒后自动刷新")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    if let message = store.paymentNotifyMessage {
                        Text(message)
                            .foregroundStyle(Color.green)
                    }
                    Button("立即刷新") {
                        store.refreshPaymentCodeNow()
                    }
                } else if store.isPaymentLoading {
                    ProgressView("正在获取付款码")
                } else {
                    Text("付款码已失效，请关闭后重新验证")
                        .foregroundStyle(.secondary)
                }
                Spacer()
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
