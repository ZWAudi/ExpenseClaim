import PDFKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct StatisticsView: View {
    @ObservedObject var store: ExpenseStore
    @Environment(\.dismiss) private var dismiss
    @State private var appeared = false
    /// 0 means all years; otherwise a calendar year such as 2026.
    /// Defaults to the current year, or to the most recent year with
    /// records when the current year has none yet (e.g. early January),
    /// so year-end figures never mix two years together.
    @State private var selectedYear: Int

    init(store: ExpenseStore) {
        self.store = store
        let calendar = Calendar.current
        let currentYear = calendar.component(.year, from: Date())
        let yearsWithRecords = Set(store.expenses.map { calendar.component(.year, from: $0.date) })
        let initialYear = yearsWithRecords.contains(currentYear)
            ? currentYear
            : (yearsWithRecords.max() ?? currentYear)
        _selectedYear = State(initialValue: initialYear)
    }

    private var yearOptions: [Int] {
        let calendar = Calendar.current
        var years = Set(store.expenses.map { calendar.component(.year, from: $0.date) })
        years.insert(calendar.component(.year, from: Date()))
        return years.sorted(by: >)
    }

    private var scopedExpenses: [Expense] {
        guard selectedYear != 0 else { return store.expenses }
        let calendar = Calendar.current
        return store.expenses.filter { calendar.component(.year, from: $0.date) == selectedYear }
    }

    private func amount(for status: ExpenseStatus) -> Double {
        scopedExpenses.filter { $0.status == status }.reduce(0) { $0 + $1.amount }
    }

    private var monthlyTotals: [(label: String, total: Double)] {
        let calendar = Calendar.current
        if selectedYear != 0 {
            // A single year shows all twelve months, so the year-end
            // picture is complete and no month is ambiguous.
            return (1...12).map { month in
                let total = scopedExpenses
                    .filter { calendar.component(.month, from: $0.date) == month }
                    .reduce(0) { $0 + $1.amount }
                return ("\(month)月", total)
            }
        }
        let now = Date()
        return (0..<6).reversed().map { offset in
            let monthDate = calendar.date(byAdding: .month, value: -offset, to: now) ?? now
            let key = monthDate.expenseMonthKey
            let total = store.expenses
                .filter { $0.date.expenseMonthKey == key }
                .reduce(0) { $0 + $1.amount }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "yy年M月"
            return (formatter.string(from: monthDate), total)
        }
    }

    private var categoryTotals: [(category: String, total: Double, count: Int)] {
        Dictionary(grouping: scopedExpenses, by: \.category)
            .map { category, items in
                (category: category, total: items.reduce(0) { $0 + $1.amount }, count: items.count)
            }
            .sorted { $0.total > $1.total }
    }

    private var totalAmount: Double { scopedExpenses.reduce(0) { $0 + $1.amount } }
    private var reimbursedRate: Double {
        totalAmount > 0 ? amount(for: .reimbursed) / totalAmount : 0
    }

    private var yearPicker: some View {
        Picker("年份", selection: $selectedYear) {
            ForEach(yearOptions, id: \.self) { year in
                Text("\(String(year))年").tag(year)
            }
            Text("全部").tag(0)
        }
        .pickerStyle(.segmented)
        .onChange(of: selectedYear) { _, _ in
            Haptics.light()
            withAnimation(.spring(response: 0.6, dampingFraction: 0.85)) {
                appeared = false
            }
            withAnimation(.spring(response: 0.8, dampingFraction: 0.85).delay(0.05)) {
                appeared = true
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    yearPicker
                    progressCard
                    monthlyCard
                    categoryCard
                }
                .padding(16)
            }
            .background(AppBackground())
            .navigationTitle("统计")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                withAnimation(.spring(response: 0.8, dampingFraction: 0.85).delay(0.1)) {
                    appeared = true
                }
            }
        }
    }

    private var progressCard: some View {
        HStack(spacing: 18) {
            ZStack {
                Circle()
                    .stroke(Color.teal.opacity(0.15), lineWidth: 12)
                Circle()
                    .trim(from: 0, to: appeared ? reimbursedRate : 0)
                    .stroke(Color.teal, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(Int((reimbursedRate * 100).rounded()))%")
                    .font(.headline.weight(.bold))
                    .contentTransition(.numericText())
            }
            .frame(width: 92, height: 92)

            VStack(alignment: .leading, spacing: 7) {
                Text("报销进度")
                    .font(.headline)
                Text("已报销 \(amount(for: .reimbursed).currencyText)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("已提交 \(amount(for: .submitted).currencyText)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("待报销 \(amount(for: .pending).currencyText)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("共 \(scopedExpenses.count) 条 · 平均 \(scopedExpenses.isEmpty ? "¥0.00" : (totalAmount / Double(scopedExpenses.count)).currencyText)/条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var monthlyCard: some View {
        let maxTotal = max(monthlyTotals.map(\.total).max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: 14) {
            Text(selectedYear == 0 ? "近 6 个月" : "\(String(selectedYear))年各月")
                .font(.headline)
            HStack(alignment: .bottom, spacing: selectedYear == 0 ? 12 : 5) {
                ForEach(Array(monthlyTotals.enumerated()), id: \.offset) { index, item in
                    VStack(spacing: 7) {
                        Text(item.total > 0 ? item.total.amountText : "")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color.teal.opacity(0.55), Color.teal],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(height: appeared ? max(8, 110 * item.total / maxTotal) : 8)
                            .animation(
                                .spring(response: 0.75, dampingFraction: 0.82).delay(Double(index) * 0.06),
                                value: appeared
                            )
                        Text(item.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 160, alignment: .bottom)
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var categoryCard: some View {
        let maxTotal = max(categoryTotals.map(\.total).max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: 14) {
            Text("类别汇总")
                .font(.headline)
            if categoryTotals.isEmpty {
                Text(selectedYear == 0 ? "还没有记录" : "这一年还没有记录")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(categoryTotals.enumerated()), id: \.offset) { index, item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(item.category, systemImage: Expense.categorySymbol(item.category))
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text("\(item.count) 条 · \(item.total.currencyText)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        GeometryReader { proxy in
                            Capsule()
                                .fill(Color.teal.opacity(0.18))
                                .overlay(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.teal)
                                        .frame(width: appeared ? proxy.size.width * item.total / maxTotal : 0)
                                }
                        }
                        .frame(height: 8)
                        .animation(
                            .spring(response: 0.75, dampingFraction: 0.85).delay(Double(index) * 0.05),
                            value: appeared
                        )
                    }
                }
            }
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}


/// Springy press feedback for prominent buttons.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.32, dampingFraction: 0.62), value: configuration.isPressed)
    }
}


// MARK: - About

/// Version, feature introduction and usage tips.
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var appeared = false

    private var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "-"
        return "版本 \(version)（构建 \(build)）"
    }

    private let features: [(icon: String, title: String, detail: String)] = [
        ("camera.viewfinder", "导入即识别金额", "付款截图、发票照片、PDF 电子发票（含扫描版）导入后自动识别价税合计/实付金额，点一下候选金额即可填入。"),
        ("arrow.triangle.2.circlepath", "三档报销状态", "未报销 → 已提交 → 已报销。打印交单后标为已提交，到账后标为已报销，避免同一批重复报销。右滑记录即可推进状态。"),
        ("printer.fill", "黑白打印友好", "导出为灰度正规版式：详细版带缩略图、时间、金额、备注和附件原图；单页版自动排版省纸。合计带中文大写金额，金额再大也会自动缩小字号完整显示，不会截断。附件文件损坏打不开时，导出里会留一页明确标注，不会悄悄少一页凭证。"),
        ("exclamationmark.shield.fill", "防漏防重", "导出前提醒无凭证或附件文件丢失的记录；批量标状态只向前推进，已报销的不会被打回已提交；同金额同类别同日期保存时提醒可能重复；导出文件标注范围，防止把筛选后的表当全部交上去；保存失败会留在编辑页提醒，不会假装保存成功；标状态、删除、撤销删除保存失败时也会退回原样并提醒，不会出现界面显示已报销、重开又变回去的情况；截图没导入完不能保存，避免漏凭证；小到四舍五入为 ¥0.00 的金额不能保存。"),
        ("chart.bar.fill", "统计一览", "点首页顶部总金额卡片进入统计：可按年份切换（或看全部），报销进度、各月金额、类别汇总都只算所选年份，年底对账不会把两年混在一起。"),
        ("externaldrive.badge.checkmark", "备份与恢复", "一个备份文件带全部记录和附件原文件。超过两周没备份首页会提醒，建议定期备份到文件 App 或发给自己保存。万一数据文件损坏，打开时会自动从上一份备份恢复并在首页提醒，不会悄悄变空。附件文件缺失或损坏时备份会取消并提醒，不会生成一份不完整的备份。从备份恢复时，备份里改得更新的记录会更新到手机上，手机上更新的不会被旧备份覆盖；手机上已损坏成空文件的附件会用备份里的补回；恢复没能真正保存时会明确报错，不会假装恢复完成。"),
        ("hand.tap.fill", "顺手操作", "长按记录可复制一条（常报项目不用重填）；左滑删除可撤销，连删几条也能一并撤销回来；类别一排胶囊点选；搜索、月份筛选、排序都在首页。")
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    header
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(features.enumerated()), id: \.offset) { index, feature in
                            featureRow(feature)
                                .opacity(appeared ? 1 : 0)
                                .offset(y: appeared ? 0 : 14)
                                .animation(
                                    .spring(response: 0.6, dampingFraction: 0.85).delay(Double(index) * 0.06),
                                    value: appeared
                                )
                        }
                    }
                    .padding(18)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                    Text("数据只保存在本机，不联网、不上传。换手机或重装前请先备份。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
                .padding(16)
            }
            .background(AppBackground())
            .navigationTitle("关于")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                withAnimation(.spring(response: 0.7, dampingFraction: 0.85)) {
                    appeared = true
                }
            }
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            Image(systemName: "receipt.fill")
                .font(.system(size: 40))
                .foregroundStyle(.white)
                .frame(width: 84, height: 84)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.02, green: 0.36, blue: 0.38), Color(red: 0.05, green: 0.62, blue: 0.55)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                )
                .shadow(color: .teal.opacity(0.3), radius: 14, y: 7)
                .scaleEffect(appeared ? 1 : 0.85)
            Text("报销记账")
                .font(.title2.weight(.bold))
            Text(versionText)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.teal)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.teal.opacity(0.12), in: Capsule())
            Text("记账、附凭证、导出打印，一气呵成。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 8)
    }

    private func featureRow(_ feature: (icon: String, title: String, detail: String)) -> some View {
        HStack(alignment: .top, spacing: 13) {
            Image(systemName: feature.icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(.teal)
                .frame(width: 38, height: 38)
                .background(Color.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(feature.title)
                    .font(.subheadline.weight(.semibold))
                Text(feature.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
