import SwiftUI
import UIKit

// 趣智校园扩展页：充值 / 月账单统计 / 公共浴室 / 公告。
// 内容层 List 标准材质、系统语义色 + systemBlue，玻璃只在控制层。
// 金额单位：套餐与账单是元，钱包余额模型层已由厘换算成元。

// MARK: - 通用

private struct QuzhiLoginRequiredView: View {
    var body: some View {
        ContentUnavailableView {
            Label("未登录趣智校园", systemImage: "person.crop.circle.badge.exclamationmark")
        } description: {
            Text("请先回到热水页登录趣智校园账号。")
        }
    }
}

private extension View {
    func quzhiErrorAlert(_ message: Binding<String?>) -> some View {
        alert("提示", isPresented: Binding(
            get: { message.wrappedValue != nil },
            set: { if !$0 { message.wrappedValue = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}

// MARK: - 充值

struct QuzhiRechargeView: View {
    @ObservedObject private var service = QuzhiService.shared
    @Environment(\.scenePhase) private var scenePhase

    @State private var packages: [RechargePackage] = []
    @State private var selectedPackageId: String?
    @State private var customAmount = ""
    @State private var useCustomAmount = false
    @State private var payWays: [String]?
    @State private var confirmMiniProgram: String?
    @State private var miniProgramFallback: String?
    @State private var isLoading = false
    @State private var isOrdering = false
    @State private var confirmAmount: String?
    @State private var pendingOrderInfo: String?
    @State private var showCopyFallback = false
    @State private var errorMessage: String?

    /// 待确认金额（元，规整后字符串）。
    private var chosenAmount: String? {
        if useCustomAmount {
            return RechargePolicy.normalizeAmount(customAmount)
        }
        return packages.first { $0.id == selectedPackageId }?.normalizedAmount
    }

    private var chosenGivenYuan: Double {
        guard !useCustomAmount else { return 0 }
        return packages.first { $0.id == selectedPackageId }?.givenYuan ?? 0
    }

    private var alipayAllowed: Bool? {
        payWays.map { $0.contains(RechargePolicy.alipayPayWay) }
    }

    private var wechatAllowed: Bool {
        payWays?.contains(RechargePolicy.wechatPayWay) ?? false
    }

    var body: some View {
        Group {
            if service.isLoggedIn {
                content
            } else {
                QuzhiLoginRequiredView()
            }
        }
        .navigationTitle("充值")
        .tint(.blue)
        .task { await load() }
        .onChange(of: scenePhase) { _, phase in
            // 从支付渠道回来后刷新钱包余额确认到账。
            if phase == .active, service.isLoggedIn {
                Task { _ = try? await service.fetchBalance() }
            }
        }
        .confirmationDialog("确认充值？", isPresented: confirmBinding,
                            titleVisibility: .visible) {
            Button("确认充值 \(confirmAmount.map { MoneyFormat.withSymbol(Double($0) ?? 0) } ?? "")") {
                if let amount = confirmAmount { placeOrder(amount: amount) }
                confirmAmount = nil
            }
            Button("取消", role: .cancel) { confirmAmount = nil }
        } message: {
            Text(confirmMessage)
        }
        .alert("无法打开支付宝", isPresented: $showCopyFallback) {
            Button("复制订单串") { copyOrderInfo() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("未能拉起支付宝。可以复制订单串后手动处理，或稍后重试。")
        }
        .confirmationDialog("去小程序充值？", isPresented: miniConfirmBinding,
                            titleVisibility: .visible) {
            Button("打开小程序") {
                if let channel = confirmMiniProgram { openMiniProgram(channel) }
                confirmMiniProgram = nil
            }
            Button("取消", role: .cancel) { confirmMiniProgram = nil }
        } message: {
            Text(miniConfirmMessage)
        }
        .alert("无法打开小程序", isPresented: miniFallbackBinding) {
            Button("好", role: .cancel) { miniProgramFallback = nil }
        } message: {
            Text(miniProgramFallback ?? "")
        }
        .quzhiErrorAlert($errorMessage)
    }

    private var miniConfirmBinding: Binding<Bool> {
        Binding(get: { confirmMiniProgram != nil },
                set: { if !$0 { confirmMiniProgram = nil } })
    }

    private var miniFallbackBinding: Binding<Bool> {
        Binding(get: { miniProgramFallback != nil },
                set: { if !$0 { miniProgramFallback = nil } })
    }

    private var miniConfirmMessage: String {
        let channel = confirmMiniProgram == "wechat" ? "微信" : "支付宝"
        var text = "将打开趣智校园\(channel)小程序充值"
        if let amount = chosenAmount {
            text += "，请在小程序里选择 \(MoneyFormat.withSymbol(Double(amount) ?? 0))"
        }
        text += "。支付完成后回到本页会自动刷新余额。"
        return text
    }

    private var confirmBinding: Binding<Bool> {
        Binding(get: { confirmAmount != nil },
                set: { if !$0 { confirmAmount = nil } })
    }

    private var confirmMessage: String {
        guard let amount = confirmAmount, let yuan = Double(amount) else { return "" }
        var text = "将通过支付宝充值 \(MoneyFormat.withSymbol(yuan)) 到趣智钱包。"
        if chosenGivenYuan > 0 {
            text += "套餐赠送 \(MoneyFormat.withSymbol(chosenGivenYuan))。"
        }
        return text
    }

    private var content: some View {
        List {
            Section {
                HStack {
                    Label("钱包余额", systemImage: "wallet.pass")
                    Spacer()
                    Text(MoneyFormat.withSymbol(service.balanceYuan))
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                }
            }

            Section("充值套餐") {
                if isLoading, packages.isEmpty {
                    HStack {
                        ProgressView()
                        Text("正在加载套餐…").foregroundStyle(.secondary)
                    }
                } else if packages.isEmpty {
                    Text("暂无可选套餐，可使用自定义金额。")
                        .foregroundStyle(.secondary)
                }
                ForEach(packages) { package in
                    Button {
                        useCustomAmount = false
                        selectedPackageId = package.id
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(package.displayName)
                                    .foregroundStyle(.primary)
                                if package.givenYuan > 0 {
                                    Text("赠送 \(MoneyFormat.withSymbol(package.givenYuan))")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if let yuan = package.amountYuan {
                                Text(MoneyFormat.withSymbol(yuan))
                                    .monospacedDigit()
                                    .foregroundStyle(.primary)
                            }
                            if !useCustomAmount, selectedPackageId == package.id {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
                }
                Toggle("自定义金额", isOn: $useCustomAmount)
                if useCustomAmount {
                    HStack {
                        Text("金额（元）")
                        Spacer()
                        TextField("0.01~10000", text: $customAmount)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 140)
                    }
                }
            }

            Section {
                if let payWays {
                    HStack {
                        Text("支付方式代码")
                        Spacer()
                        Text(payWays.isEmpty ? "未返回" : payWays.joined(separator: "、"))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .font(.footnote)
                }
                if alipayAllowed == false {
                    Label("当前项目未开通支付宝 App 充值，请用小程序充值",
                          systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                }
                if alipayAllowed != false {
                    Button {
                        confirmAmount = chosenAmount
                    } label: {
                        HStack {
                            Spacer()
                            if isOrdering { ProgressView() }
                            Text(chosenAmount.map {
                                "支付宝充值 \(MoneyFormat.withSymbol(Double($0) ?? 0))"
                            } ?? "支付宝充值")
                            .fontWeight(.semibold)
                            Spacer()
                        }
                    }
                    .disabled(isOrdering || chosenAmount == nil)
                }
                Button {
                    confirmMiniProgram = "wechat"
                } label: {
                    HStack {
                        Spacer()
                        Text(wechatAllowed ? "微信小程序充值" : "微信小程序充值（试）")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                }
                .disabled(isOrdering)
                Button {
                    confirmMiniProgram = "alipay"
                } label: {
                    HStack {
                        Spacer()
                        Text("支付宝小程序充值")
                        Spacer()
                    }
                }
                .disabled(isOrdering)
            } footer: {
                Text("下单前会再次确认金额。支付完成后回到本页会自动刷新余额；到账以服务端为准。")
            }
        }
        .refreshable { await load() }
    }

    private func load() async {
        guard service.isLoggedIn else { return }
        isLoading = true
        defer { isLoading = false }
        _ = try? await service.fetchBalance()
        do {
            packages = try await service.fetchRechargePackages()
            if selectedPackageId == nil { selectedPackageId = packages.first?.id }
        } catch {
            errorMessage = error.localizedDescription
        }
        payWays = try? await service.fetchRechargePayWays()
    }

    private func placeOrder(amount: String) {
        isOrdering = true
        Task {
            defer { isOrdering = false }
            do {
                let orderInfo = try await service.createAlipayRecharge(amountText: amount)
                pendingOrderInfo = orderInfo
                openAlipay(orderInfo: orderInfo)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func openAlipay(orderInfo: String) {
        guard let url = URL(string: RechargePolicy.alipayURLString(orderInfo: orderInfo)) else {
            showCopyFallback = true
            return
        }
        // 不用 canOpenURL 预判（需在 Info.plist 声明 scheme 才准），
        // 直接 open 并看回调结果；打不开走复制订单串兜底。
        UIApplication.shared.open(url, options: [:]) { success in
            Task { @MainActor in
                if !success { showCopyFallback = true }
            }
        }
    }

    private func openMiniProgram(_ channel: String) {
        let urlString = channel == "wechat"
            ? RechargePolicy.wechatMiniProgramURL
            : RechargePolicy.alipayMiniProgramURL
        guard let url = URL(string: urlString) else {
            miniProgramFallback = "链接无效，请稍后重试。"
            return
        }
        // 微信支付 App 支付需 OpenSDK 与商户应用，自签不可用；
        // 走官方小程序充值，支付在小程序内完成，回本页刷新余额。
        UIApplication.shared.open(url, options: [:]) { success in
            Task { @MainActor in
                if !success {
                    miniProgramFallback = channel == "wechat"
                        ? "未能打开微信小程序。请在微信搜索「趣智校园」充值。"
                        : "未能打开支付宝小程序。请在支付宝搜索「趣智校园」充值。"
                }
            }
        }
    }

    private func copyOrderInfo() {
        guard let pendingOrderInfo else { return }
        UIPasteboard.general.string = pendingOrderInfo
        errorMessage = "订单串已复制。"
    }
}

// MARK: - 月账单与消费统计

struct QuzhiBillsView: View {
    @ObservedObject private var service = QuzhiService.shared

    @State private var month: String = QuzhiBillsView.currentMonth()
    @State private var bills: [QuzhiBill] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    private var summary: BillSummary {
        BillStats.summarize(amountsYuan: bills.map { $0.amountYuan })
    }

    private var isCurrentMonth: Bool { month == Self.currentMonth() }

    var body: some View {
        Group {
            if service.isLoggedIn {
                content
            } else {
                QuzhiLoginRequiredView()
            }
        }
        .navigationTitle("月账单")
        .tint(.blue)
        .task { await load() }
        .quzhiErrorAlert($errorMessage)
    }

    private var content: some View {
        List {
            Section {
                HStack {
                    Button {
                        shiftMonth(by: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .accessibilityLabel("上个月")
                    Spacer()
                    Text(monthTitle).font(.headline).monospacedDigit()
                    Spacer()
                    Button {
                        shiftMonth(by: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(isCurrentMonth)
                    .accessibilityLabel("下个月")
                }
            }

            Section("本月消费统计") {
                LabeledContent("总消费") {
                    Text(MoneyFormat.withSymbol(summary.totalYuan))
                        .fontWeight(.semibold).monospacedDigit()
                }
                LabeledContent("消费笔数") {
                    Text("\(summary.count) 笔").monospacedDigit()
                }
                LabeledContent("单笔平均") {
                    Text(MoneyFormat.withSymbol(summary.averageYuan)).monospacedDigit()
                }
                LabeledContent("单笔最高") {
                    Text(MoneyFormat.withSymbol(summary.maxYuan)).monospacedDigit()
                }
            }

            Section("消费明细") {
                if isLoading, bills.isEmpty {
                    HStack {
                        ProgressView()
                        Text("正在加载账单…").foregroundStyle(.secondary)
                    }
                } else if bills.isEmpty {
                    Text("本月暂无消费记录").foregroundStyle(.secondary)
                }
                ForEach(bills) { bill in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(bill.title)
                            Text(bill.dateText)
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("-\(MoneyFormat.withSymbol(bill.amountYuan))")
                            .monospacedDigit()
                    }
                }
            }
        }
        .refreshable { await load() }
    }

    private var monthTitle: String {
        let parts = month.split(separator: "-")
        guard parts.count == 2, let mon = Int(parts[1]) else { return month }
        return "\(parts[0]) 年 \(mon) 月"
    }

    private func shiftMonth(by offset: Int) {
        guard let shifted = BillStats.shiftedMonth(month, by: offset),
              shifted <= Self.currentMonth() else { return }
        month = shifted
        Task { await load() }
    }

    private func load() async {
        guard service.isLoggedIn else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            bills = try await service.fetchBills(month: month)
        } catch {
            bills = []
            errorMessage = error.localizedDescription
        }
    }

    static func currentMonth() -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM"
        return fmt.string(from: Date())
    }
}

// MARK: - 公共浴室排队/空闲

struct QuzhiBathView: View {
    @ObservedObject private var service = QuzhiService.shared

    @State private var bathrooms: [QuzhiBathroom] = []
    @State private var isLoading = false
    @State private var hasLoaded = false

    var body: some View {
        Group {
            if service.isLoggedIn {
                content
            } else {
                QuzhiLoginRequiredView()
            }
        }
        .navigationTitle("公共浴室")
        .tint(.blue)
        .task { await load() }
    }

    private var content: some View {
        List {
            if isLoading, bathrooms.isEmpty {
                Section {
                    HStack {
                        ProgressView()
                        Text("正在查询浴室状态…").foregroundStyle(.secondary)
                    }
                }
            } else if bathrooms.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("暂无浴室数据", systemImage: "shower")
                    } description: {
                        Text(hasLoaded
                             ? "当前项目未返回公共浴室信息，或不在开放时段。"
                             : "下拉刷新重试。")
                    }
                }
            } else {
                Section {
                    ForEach(bathrooms) { bathroom in
                        bathroomRow(bathroom)
                    }
                } footer: {
                    Text("空闲与排队状态以现场为准。")
                }
            }
        }
        .refreshable { await load() }
    }

    private func bathroomRow(_ bathroom: QuzhiBathroom) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(bathroom.displayName, systemImage: "shower")
                Spacer()
                if let free = bathroom.free {
                    Text(free > 0 ? "空闲 \(free)" : "已满")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(free > 0 ? .green : .orange)
                }
            }
            Text(detailText(bathroom))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func detailText(_ bathroom: QuzhiBathroom) -> String {
        var parts: [String] = []
        if let area = bathroom.areaName?.text, !area.isEmpty,
           area != bathroom.displayName {
            parts.append(area)
        }
        if let free = bathroom.free, let total = bathroom.total {
            parts.append("空闲 \(free)/\(total)")
        } else if let total = bathroom.total {
            parts.append("共 \(total) 个位置")
        }
        if let queue = bathroom.queue, queue > 0 {
            parts.append("排队 \(queue) 人")
        }
        if let myRank = bathroom.myRankValue, myRank > 0 {
            parts.append("我的排位 \(myRank)")
        }
        return parts.isEmpty ? "状态未知" : parts.joined(separator: " · ")
    }

    private func load() async {
        guard service.isLoggedIn else { return }
        isLoading = true
        defer {
            isLoading = false
            hasLoaded = true
        }
        // 查不到数据服务层已降级为空数组，这里只展示空态。
        bathrooms = (try? await service.fetchBathrooms()) ?? []
    }
}

// MARK: - 公告消息

struct QuzhiPushView: View {
    @ObservedObject private var service = QuzhiService.shared

    @State private var messages: [QuzhiPushMessage] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if service.isLoggedIn {
                content
            } else {
                QuzhiLoginRequiredView()
            }
        }
        .navigationTitle("公告消息")
        .tint(.blue)
        .task { await load() }
        .quzhiErrorAlert($errorMessage)
    }

    private var content: some View {
        List {
            if isLoading, messages.isEmpty {
                Section {
                    HStack {
                        ProgressView()
                        Text("正在加载公告…").foregroundStyle(.secondary)
                    }
                }
            } else if messages.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("暂无公告", systemImage: "megaphone")
                    } description: {
                        Text("学校暂未发布公告消息。")
                    }
                }
            } else {
                ForEach(messages) { message in
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(message.titleText).font(.headline)
                            if !message.timeText.isEmpty {
                                Text(message.timeText)
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            if !message.contentText.isEmpty {
                                Text(message.contentText)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .refreshable { await load() }
    }

    private func load() async {
        guard service.isLoggedIn else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            messages = try await service.fetchPushMessages()
        } catch {
            messages = []
            errorMessage = error.localizedDescription
        }
    }
}
