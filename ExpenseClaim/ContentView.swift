import PDFKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var store = ExpenseStore()
    @State private var filter: ExpenseFilter = .unreimbursed
    @State private var monthKey: String = "all"
    @State private var sortOrder: ExpenseSort = .dateDescending
    @State private var searchText = ""
    @State private var showingEditor = false
    @State private var showingBackupImporter = false
    @AppStorage("exportTitle") private var exportTitle = "报销明细表"
    @State private var showingTitleEditor = false
    @State private var showingStatistics = false
    @State private var showingAbout = false
    @State private var batchTarget: ExpenseStatus?
    @State private var draftTitle = ""
    @State private var editingExpense: Expense?
    @State private var copyingExpense: Expense?
    @State private var exportFile: ExportFile?
    @State private var alertMessage: String?
    @State private var recentlyDeleted: [Expense] = []
    @State private var pendingExport: PendingExportAction?
    @AppStorage("lastBackupAt") private var lastBackupAt: Double = 0
    @State private var pendingDeletionTasks: [UUID: Task<Void, Never>] = [:]

    private var monthOptions: [(key: String, title: String)] {
        let keys = Array(Set(store.expenses.map { $0.date.expenseMonthKey })).sorted(by: >)
        return [("all", "全部月份")] + keys.map { key in
            let title = store.expenses.first { $0.date.expenseMonthKey == key }?.date.expenseMonthText ?? key
            return (key, title)
        }
    }

    private var filteredExpenses: [Expense] {
        let filtered = store.expenses
            .filter { expense in
                switch filter {
                case .all: return true
                case .unreimbursed: return expense.status == .pending
                case .submitted: return expense.status == .submitted
                case .reimbursed: return expense.status == .reimbursed
                }
            }
            .filter { monthKey == "all" || $0.date.expenseMonthKey == monthKey }
            .filter { expense in
                guard !searchText.isEmpty else { return true }
                return expense.title.localizedCaseInsensitiveContains(searchText)
                    || expense.category.localizedCaseInsensitiveContains(searchText)
                    || expense.note.localizedCaseInsensitiveContains(searchText)
                    || expense.amount.amountText.contains(searchText)
            }
        switch sortOrder {
        case .dateDescending: return filtered.sorted { $0.date > $1.date }
        case .dateAscending: return filtered.sorted { $0.date < $1.date }
        case .amountDescending: return filtered.sorted { $0.amount > $1.amount }
        case .amountAscending: return filtered.sorted { $0.amount < $1.amount }
        }
    }

    private var filteredTotal: Double {
        filteredExpenses.reduce(0) { $0 + $1.amount }
    }

    /// What the current export actually contains, printed on the export
    /// itself so a filtered table is never mistaken for the full list.
    private var exportScope: String {
        let monthTitle: String = monthOptions.first { $0.key == monthKey }?.title ?? "全部月份"
        var parts: [String] = [filter.title, monthTitle]
        let query: String = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            parts.append("搜索「\(String(query.prefix(8)))」")
        }
        return parts.joined(separator: " · ")
    }

    /// Records in the current filter with no payment screenshot / invoice.
    /// Checked before exporting or printing so a claim is not sent in
    /// missing its vouchers and bounced back.
    private var missingAttachmentExpenses: [Expense] {
        filteredExpenses.filter { store.hasMissingVoucher($0) }
    }

    private var missingAttachmentTotal: Double {
        missingAttachmentExpenses.reduce(0) { $0 + $1.amount }
    }

    private var batchAlertMessage: String {
        guard let target = batchTarget else { return "" }
        let affected = filteredExpenses.filter {
            ExpenseStore.isForwardTransition(from: $0.status, to: target)
        }.count
        let unaffected = filteredExpenses.count - affected
        if unaffected > 0 {
            return "当前筛选里有 \(affected) 条将标为\(target.title)；其余 \(unaffected) 条状态不变（已报销的不会被打回，避免重复报销）。"
        }
        return "当前筛选的 \(affected) 条记录将标为\(target.title)。"
    }

    private var backupIsStale: Bool {
        guard !store.expenses.isEmpty else { return false }
        if lastBackupAt > 0 {
            return Date().timeIntervalSince1970 - lastBackupAt > 14 * 24 * 60 * 60
        }
        // Never backed up: remind once the oldest record is a week old,
        // instead of never reminding the people most at risk.
        guard let oldest = store.expenses.map(\.createdAt).min() else { return false }
        return Date().timeIntervalSince(oldest) > 7 * 24 * 60 * 60
    }

    private var backupBannerText: String {
        lastBackupAt > 0
            ? "已经两周多没备份了，数据只存在手机里，点这里备份一次"
            : "还没备份过，数据只存在手机里，换手机或重装就会丢，点这里备份一次"
    }

    private var lastBackupText: String {
        guard lastBackupAt > 0 else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        return "（上次：\(formatter.string(from: Date(timeIntervalSince1970: lastBackupAt)))）"
    }

    private var categoryTotals: [(category: String, total: Double, count: Int)] {
        Dictionary(grouping: filteredExpenses, by: \.category)
            .map { category, items in
                (category, items.reduce(0) { $0 + $1.amount }, items.count)
            }
            .sorted { $0.total > $1.total }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottomTrailing) {
                AppBackground()

                VStack(spacing: 14) {
                    summaryCard
                    if let loadWarning = store.loadWarning {
                        loadWarningBanner(loadWarning)
                    }
                    if backupIsStale {
                        Button { exportBackup() } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "externaldrive.badge.exclamationmark")
                                Text(backupBannerText)
                                    .font(.caption.weight(.medium))
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 16)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    filterBar

                    if filteredExpenses.isEmpty {
                        emptyState
                    } else {
                        expenseList
                    }
                }
                .padding(.top, 8)

                addButton
                    .padding(.trailing, 20)
                    .padding(.bottom, 18)

                if !recentlyDeleted.isEmpty {
                    undoBanner(for: recentlyDeleted)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 92)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .navigationTitle("报销记账")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $searchText, prompt: "搜索事项、类别、备注或金额")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    exportMenu
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingEditor = true } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                    .accessibilityLabel("添加报销记录")
                }
            }
            .sheet(isPresented: $showingEditor) {
                ExpenseEditorView(store: store, expense: nil)
            }
            .sheet(item: $editingExpense) { expense in
                ExpenseEditorView(store: store, expense: expense)
            }
            .sheet(item: $copyingExpense) { expense in
                ExpenseEditorView(store: store, expense: nil, template: expense)
            }
            .sheet(item: $exportFile) { file in
                ActivityView(items: [file.url]) { completed in
                    // Only count it as backed up once the share actually
                    // finishes; cancelling the sheet must not silence the
                    // backup reminder.
                    if completed && file.isBackup {
                        lastBackupAt = Date().timeIntervalSince1970
                    }
                }
            }
            .fileImporter(
                isPresented: $showingBackupImporter,
                allowedContentTypes: [.json, .data],
                allowsMultipleSelection: false
            ) { result in
                importBackup(result)
            }
            .alert("提示", isPresented: alertBinding) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .sheet(isPresented: $showingStatistics) {
                StatisticsView(store: store)
            }
            .sheet(isPresented: $showingAbout) {
                AboutView()
            }
            .alert(
                "全部标为\(batchTarget?.title ?? "")？",
                isPresented: Binding(
                    get: { batchTarget != nil },
                    set: { if !$0 { batchTarget = nil } }
                )
            ) {
                Button("标为\(batchTarget?.title ?? "")") {
                    if let target = batchTarget {
                        withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) {
                            store.setStatus(target, ids: Set(filteredExpenses.map(\.id)))
                        }
                        Haptics.success()
                    }
                    batchTarget = nil
                }
                Button("取消", role: .cancel) { batchTarget = nil }
            } message: {
                Text(batchAlertMessage)
            }
            .confirmationDialog(
                "有 \(missingAttachmentExpenses.count) 条记录没有凭证附件",
                isPresented: Binding(
                    get: { pendingExport != nil },
                    set: { if !$0 { pendingExport = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("仍然继续") {
                    if let action = pendingExport {
                        pendingExport = nil
                        performExport(action)
                    }
                }
                Button("先去补附件", role: .cancel) { pendingExport = nil }
            } message: {
                Text("当前筛选里有 \(missingAttachmentExpenses.count) 条（共 \(missingAttachmentTotal.currencyText)）没附付款截图或发票（或附件文件已丢失），交上去可能被退回。列表里标「无凭证」的就是这几条。")
            }
            .alert("导出标题", isPresented: $showingTitleEditor) {
                TextField("例如：2026年12月差旅报销", text: $draftTitle)
                Button("保存") {
                    exportTitle = ExportService.sanitizedTitle(draftTitle)
                }
                Button("恢复默认") {
                    exportTitle = "报销明细表"
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("导出和打印的标题会用这个，留空则用默认标题。")
            }
        }
        .tint(.teal)
    }

    // The export menu lives in its own properties, split in two groups, so
    // the compiler type-checks each piece separately instead of solving the
    // whole `body` expression (menu + toolbar + sheets + fileImporter) at
    // once. On a slow CI runner that single expression can exceed the
    // type-checker's time budget ("unable to type-check this expression in
    // reasonable time"), which fails the build with no other error.
    // Note: the menu itself is never disabled as a whole, otherwise
    // "从备份恢复" would be unreachable on a fresh install with no records;
    // each item that needs data disables itself instead.
    private var exportMenu: some View {
        Menu {
            exportMenuItems
            backupMenuItems
        } label: {
            Label("导出", systemImage: "square.and.arrow.up")
                .font(.subheadline.weight(.semibold))
        }
    }

    @ViewBuilder
    private var exportMenuItems: some View {
        Group {
            Button { requestExport(.pdf) } label: {
                Label("导出 PDF 明细（当前筛选 \(filteredExpenses.count) 条）", systemImage: "doc.richtext")
            }
            .disabled(filteredExpenses.isEmpty)
            Button { requestExport(.onePagePDF) } label: {
                Label("导出 PDF 单页排版（当前筛选 \(filteredExpenses.count) 条）", systemImage: "doc.plaintext")
            }
            .disabled(filteredExpenses.isEmpty)
            Button { requestExport(.csv) } label: {
                Label("导出 CSV 表格（当前筛选 \(filteredExpenses.count) 条）", systemImage: "tablecells")
            }
            .disabled(filteredExpenses.isEmpty)
            Button { requestExport(.print) } label: {
                Label("打印 PDF 明细", systemImage: "printer")
            }
            .disabled(filteredExpenses.isEmpty)
            Button { requestExport(.printOnePage) } label: {
                Label("打印（单页排版）", systemImage: "printer.fill")
            }
            .disabled(filteredExpenses.isEmpty)
        }
    }

    @ViewBuilder
    private var backupMenuItems: some View {
        Group {
            Divider()
            Button { showingStatistics = true } label: {
                Label("查看统计", systemImage: "chart.bar.fill")
            }
            Button { showingAbout = true } label: {
                Label("关于报销记账", systemImage: "info.circle.fill")
            }
            Button { batchTarget = .submitted } label: {
                Label("当前筛选全部标为已提交", systemImage: "paperplane.fill")
            }
            .disabled(!filteredExpenses.contains { $0.status == .pending })
            Button { batchTarget = .reimbursed } label: {
                Label("当前筛选全部标为已报销", systemImage: "checkmark.circle.fill")
            }
            .disabled(filteredExpenses.allSatisfy { $0.status == .reimbursed })
            Button { exportBackup() } label: {
                Label("备份全部数据（含附件）\(lastBackupText)", systemImage: "externaldrive.badge.plus")
            }
            .disabled(store.expenses.isEmpty)
            Button { showingBackupImporter = true } label: {
                Label("从备份恢复", systemImage: "externaldrive.badge.checkmark")
            }
            Divider()
            Button {
                draftTitle = exportTitle
                showingTitleEditor = true
            } label: {
                Label("修改导出标题（当前：\(exportTitle)）", systemImage: "textformat")
            }
        }
    }

    private var alertBinding: Binding<Bool> {
        Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )
    }

    // MARK: - Header

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(filter.summaryTitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.82))
                    Text(filteredTotal.currencyText)
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                        .animation(.spring(response: 0.55, dampingFraction: 0.85), value: filteredTotal)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer()
                Image(systemName: "chart.bar.fill")
                    .font(.title2)
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(11)
                    .background(.white.opacity(0.16), in: Circle())
            }

            HStack(spacing: 10) {
                summaryPill(title: "待报销", value: store.unreimbursedAmount.currencyText)
                summaryPill(title: "已提交", value: store.submittedAmount.currencyText)
                summaryPill(title: "已报销", value: store.reimbursedAmount.currencyText)
            }

            if !categoryTotals.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(categoryTotals, id: \.category) { item in
                            HStack(spacing: 5) {
                                Image(systemName: Expense.categorySymbol(item.category))
                                    .font(.caption2)
                                Text("\(item.category) \(item.total.currencyText)")
                                    .font(.caption.weight(.medium))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.white.opacity(0.15), in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(18)
        .background(
            LinearGradient(
                colors: [Color(red: 0.02, green: 0.36, blue: 0.38), Color(red: 0.05, green: 0.62, blue: 0.55)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .shadow(color: .teal.opacity(0.25), radius: 16, y: 8)
        .padding(.horizontal, 16)
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .onTapGesture {
            Haptics.light()
            showingStatistics = true
        }
        .accessibilityHint("点按查看统计")
    }

    /// Data-file recovery notice: tapping backs up right away (when
    /// there are records to back up), the x dismisses it.
    private func loadWarningBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(text)
                .font(.caption.weight(.medium))
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Button {
                withAnimation { store.loadWarning = nil }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.body)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提醒")
        }
        .foregroundStyle(.red)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 16)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture {
            if !store.expenses.isEmpty {
                exportBackup()
            }
        }
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private func summaryPill(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.75))
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var filterBar: some View {
        VStack(spacing: 9) {
            Picker("筛选", selection: $filter) {
                ForEach(ExpenseFilter.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: filter) { _, _ in
                Haptics.light()
            }

            HStack(spacing: 10) {
                Menu {
                    Picker("月份", selection: $monthKey) {
                        ForEach(monthOptions, id: \.key) { option in
                            Text(option.title).tag(option.key)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "calendar")
                        Text(monthOptions.first { $0.key == monthKey }?.title ?? "月份")
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                }

                Spacer()

                Text("当前 \(filteredExpenses.count) 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Menu {
                    Picker("排序", selection: $sortOrder) {
                        ForEach(ExpenseSort.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down")
                        Text("排序")
                    }
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 44))
                .foregroundStyle(.teal.opacity(0.75))
                .padding(22)
                .background(Color.teal.opacity(0.10), in: Circle())
            Text(store.expenses.isEmpty ? "还没有报销记录" : "这个筛选下暂无记录")
                .font(.headline)
            Text(store.expenses.isEmpty
                 ? "点右下角加号，导入付款截图或发票，填写金额和备注即可。"
                 : "可能是筛选、月份或搜索把记录挡住了，清除后就能看到全部。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            if store.expenses.isEmpty {
                Button {
                    showingEditor = true
                } label: {
                    Label("添加第一条", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
            } else {
                Button {
                    withAnimation(.spring(response: 0.5, dampingFraction: 0.88)) {
                        filter = .all
                        monthKey = "all"
                        searchText = ""
                    }
                    Haptics.light()
                } label: {
                    Label("清除筛选，看全部记录", systemImage: "line.3.horizontal.decrease.circle")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 60)
    }

    private var expenseList: some View {
        List {
            ForEach(filteredExpenses) { expense in
                Button {
                    editingExpense = expense
                } label: {
                    ExpenseRow(expense: expense, store: store)
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button {
                        withAnimation(.spring(response: 0.5, dampingFraction: 0.88)) {
                            store.advanceStatus(expense)
                        }
                        Haptics.success()
                    } label: {
                        Label(
                            expense.status.next.title,
                            systemImage: expense.status == .reimbursed
                                ? "arrow.uturn.backward"
                                : (expense.status == .pending ? "paperplane.fill" : "checkmark.circle.fill")
                        )
                    }
                    .tint(expense.status == .pending ? .blue : .teal)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        deleteWithUndo(expense)
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
                .contextMenu {
                    Button {
                        copyingExpense = expense
                    } label: {
                        Label("复制一条（常报的打车、餐费）", systemImage: "doc.on.doc")
                    }
                    ForEach(ExpenseStatus.allCases) { status in
                        if status != expense.status {
                            Button {
                                store.setStatus(status, for: expense)
                                Haptics.success()
                            } label: {
                                Label("标为\(status.title)", systemImage: "checkmark.circle")
                            }
                        }
                    }
                    Button(role: .destructive) {
                        deleteWithUndo(expense)
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .animation(.spring(response: 0.5, dampingFraction: 0.88), value: filteredExpenses.map(\.id))
        .contentMargins(.bottom, 96, for: .scrollContent)
    }

    private var addButton: some View {
        Button {
            showingEditor = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "plus")
                    .font(.headline.weight(.bold))
                Text("记一笔")
                    .font(.headline)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 15)
            .background(Color.teal, in: Capsule())
            .shadow(color: .teal.opacity(0.35), radius: 14, y: 7)
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel("添加报销记录")
    }

    private func undoBanner(for deleted: [Expense]) -> some View {
        HStack(spacing: 12) {
            Text(deleted.count == 1 ? "已删除「\(deleted[0].title)」" : "已删除 \(deleted.count) 条记录")
                .font(.subheadline)
                .lineLimit(1)
            Spacer()
            Button("撤销") {
                undoDelete(deleted)
            }
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.teal)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
    }

    private func undoDelete(_ deleted: [Expense]) {
        // Restore everything deleted in the undo window, not just
        // the last one: deleting several records in a row used to
        // leave all but the last one unrecoverable. Records that
        // could not be written back stay in the banner so the undo
        // can be retried; their voucher files are kept either way.
        var failed: [Expense] = []
        for expense in deleted {
            pendingDeletionTasks[expense.id]?.cancel()
            pendingDeletionTasks[expense.id] = nil
            let restored: Bool = store.restore(expense)
            if !restored {
                failed.append(expense)
            }
        }
        withAnimation { recentlyDeleted = failed }
        if !failed.isEmpty {
            alertMessage = store.loadWarning ?? "撤销删除没能保存，记录还在撤销栏里，请重试。"
            Haptics.warning()
        }
    }

    private func deleteWithUndo(_ expense: Expense) {
        // Remove from list without deleting files yet, so undo can
        // restore. If the removal cannot be written, keep the record
        // and say so instead of deleting its vouchers 5 seconds
        // later while the record is still saved on disk.
        guard store.removeRecord(expense) else {
            alertMessage = store.loadWarning ?? "删除没能保存，记录还在，请重试。"
            Haptics.warning()
            return
        }
        withAnimation {
            recentlyDeleted.removeAll { $0.id == expense.id }
            recentlyDeleted.append(expense)
        }
        pendingDeletionTasks[expense.id]?.cancel()
        pendingDeletionTasks[expense.id] = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                // The record may have come back via backup restore within
                // the undo window; never delete a live record's vouchers.
                if !store.expenses.contains(where: { $0.id == expense.id }) {
                    store.deleteAttachmentFiles(for: expense)
                }
                pendingDeletionTasks[expense.id] = nil
                withAnimation {
                    recentlyDeleted.removeAll { $0.id == expense.id }
                }
            }
        }
    }

    // MARK: - Export actions

    private func requestExport(_ action: PendingExportAction) {
        if missingAttachmentExpenses.isEmpty {
            performExport(action)
        } else {
            Haptics.warning()
            pendingExport = action
        }
    }

    private func performExport(_ action: PendingExportAction) {
        switch action {
        case .pdf: exportPDF()
        case .onePagePDF: exportOnePagePDF()
        case .csv: exportCSV()
        case .print: printPDF()
        case .printOnePage: printOnePagePDF()
        }
    }

    private func exportPDF() {
        do {
            let url = try ExportService.makePDF(expenses: filteredExpenses, store: store, title: exportTitle, scope: exportScope)
            exportFile = ExportFile(url: url)
        } catch {
            alertMessage = "导出 PDF 失败：\(error.localizedDescription)"
        }
    }

    private func exportOnePagePDF() {
        do {
            let url = try ExportService.makeOnePagePDF(expenses: filteredExpenses, store: store, title: exportTitle, scope: exportScope)
            exportFile = ExportFile(url: url)
        } catch {
            alertMessage = "导出 PDF 失败：\(error.localizedDescription)"
        }
    }

    private func exportCSV() {
        do {
            let url = try ExportService.makeCSV(expenses: filteredExpenses, scope: exportScope)
            exportFile = ExportFile(url: url)
        } catch {
            alertMessage = "导出表格失败：\(error.localizedDescription)"
        }
    }

    private func exportBackup() {
        do {
            let url = try store.makeBackupFile(exportTitle: exportTitle)
            exportFile = ExportFile(url: url, isBackup: true)
        } catch {
            alertMessage = "备份失败：\(error.localizedDescription)"
        }
    }

    private func importBackup(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let data = try Data(contentsOf: url)
                let outcome = try store.restoreBackup(from: data)
                if let restoredTitle = outcome.exportTitle, !restoredTitle.isEmpty {
                    exportTitle = ExportService.sanitizedTitle(restoredTitle)
                }
                var message = "恢复完成：新增 \(outcome.added) 条"
                if outcome.updated > 0 {
                    message += "，用备份里的新版本更新了 \(outcome.updated) 条"
                }
                message += "，跳过已存在且不比备份旧的 \(outcome.skipped) 条。"
                if outcome.missingAttachments > 0 {
                    message += "注意：有 \(outcome.missingAttachments) 个附件文件缺失，相关记录的附件无法查看。"
                }
                alertMessage = message
                Haptics.success()
            } catch {
                // Our own restore errors already say what to do;
                // anything else is most likely the wrong file.
                if (error as NSError).domain == "ExpenseClaim" {
                    alertMessage = error.localizedDescription
                } else {
                    alertMessage = "恢复失败，请确认选择的是报销记账的备份文件。"
                }
                Haptics.warning()
            }
        case .failure(let error):
            alertMessage = "读取备份失败：\(error.localizedDescription)"
        }
    }

    private func printOnePagePDF() {
        do {
            let url = try ExportService.makeOnePagePDF(expenses: filteredExpenses, store: store, title: exportTitle, scope: exportScope)
            ExportService.printPDF(at: url)
        } catch {
            alertMessage = "生成打印文件失败：\(error.localizedDescription)"
        }
    }

    private func printPDF() {
        do {
            let url = try ExportService.makePDF(expenses: filteredExpenses, store: store, title: exportTitle, scope: exportScope)
            ExportService.printPDF(at: url)
        } catch {
            alertMessage = "生成打印文件失败：\(error.localizedDescription)"
        }
    }
}

struct AppBackground: View {
    var body: some View {
        LinearGradient(
            colors: [Color(.systemGroupedBackground), Color.teal.opacity(0.07)],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }
}

private enum ExpenseFilter: String, CaseIterable, Identifiable {
    case all
    case unreimbursed
    case submitted
    case reimbursed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .unreimbursed: return "未报销"
        case .submitted: return "已提交"
        case .reimbursed: return "已报销"
        }
    }

    var summaryTitle: String {
        switch self {
        case .all: return "全部合计"
        case .unreimbursed: return "待报销合计"
        case .submitted: return "已提交合计"
        case .reimbursed: return "已报销合计"
        }
    }
}

private enum ExpenseSort: String, CaseIterable, Identifiable {
    case dateDescending
    case dateAscending
    case amountDescending
    case amountAscending

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dateDescending: return "日期从新到旧"
        case .dateAscending: return "日期从旧到新"
        case .amountDescending: return "金额从高到低"
        case .amountAscending: return "金额从低到高"
        }
    }
}

private enum PendingExportAction {
    case pdf
    case onePagePDF
    case csv
    case print
    case printOnePage
}

private struct ExportFile: Identifiable {
    let id = UUID()
    let url: URL
    var isBackup: Bool = false
}

private struct ExpenseRow: View {
    let expense: Expense
    @ObservedObject var store: ExpenseStore

    var body: some View {
        HStack(spacing: 13) {
            thumbnail

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(expense.title)
                        .font(.headline)
                        .lineLimit(1)
                    statusPill
                }
                HStack(spacing: 5) {
                    Image(systemName: Expense.categorySymbol(expense.category))
                        .font(.caption2)
                    Text("\(expense.category) · \(expense.date.expenseDateTimeText)")
                        .font(.caption)
                        .lineLimit(1)
                }
                .foregroundStyle(.secondary)

                if !expense.note.isEmpty {
                    Text(expense.note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if store.hasMissingVoucher(expense) {
                    Label("无凭证", systemImage: "exclamationmark.circle")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                } else {
                    Label("\(expense.attachments.count) 个附件", systemImage: "paperclip")
                        .font(.caption2)
                        .foregroundStyle(.teal)
                }
            }

            Spacer(minLength: 6)

            VStack(alignment: .trailing, spacing: 4) {
                Text(expense.amount.currencyText)
                    .font(.headline.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.05), radius: 10, y: 4)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var statusColor: Color {
        switch expense.status {
        case .pending: return .orange
        case .submitted: return .blue
        case .reimbursed: return .green
        }
    }

    private var statusPill: some View {
        Text(expense.status.title)
            .font(.caption2.weight(.bold))
            .foregroundStyle(statusColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(statusColor.opacity(0.14), in: Capsule())
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let attachment = expense.attachments.first(where: { $0.kind == .image }),
           let image = store.thumbnail(for: attachment, maxPixelSize: 240) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 66, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.black.opacity(0.06), lineWidth: 1)
                )
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.teal.opacity(0.12))
                Image(systemName: expense.attachments.isEmpty ? Expense.categorySymbol(expense.category) : "doc.richtext")
                    .font(.title3)
                    .foregroundStyle(.teal)
            }
            .frame(width: 66, height: 66)
        }
    }
}

// MARK: - Editor

