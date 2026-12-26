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

private struct AppBackground: View {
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

private struct PendingAttachment: Identifiable {
    let id = UUID()
    var existing: ExpenseAttachment?
    var data: Data?
    var originalName: String
    var kind: AttachmentKind

    var image: UIImage? {
        if let data {
            return UIImage(data: data)
        }
        return nil
    }
}

private struct ExpenseEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: ExpenseStore
    let expense: Expense?
    let template: Expense?
    private let initialSnapshot: String

    @State private var title: String
    @State private var amountText: String
    @State private var date: Date
    @State private var category: String
    @State private var note: String
    @State private var status: ExpenseStatus
    @State private var attachments: [PendingAttachment]
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var showingFileImporter = false
    @State private var alertMessage: String?
    @State private var recognizedAmounts: [AmountCandidate] = []
    @State private var isRecognizing = false
    @State private var previewAttachment: PendingAttachment?
    @State private var isSaving = false
    @State private var isLoadingPhotos = false
    @State private var duplicateMessage: String?
    @State private var showingDiscardConfirm = false

    init(store: ExpenseStore, expense: Expense?, template: Expense? = nil) {
        self.store = store
        self.expense = expense
        self.template = template
        // A copy starts from the template's matter/amount/category/note but
        // with today's date, unreimbursed, and no attachments, so the old
        // invoice screenshot is never submitted twice by accident.
        let source = expense ?? template
        let initialTitle = source?.title ?? ""
        let initialAmount = source.map { $0.amount.amountText } ?? ""
        let initialDate = expense?.date ?? Date()
        let initialCategory = source?.category ?? "餐饮"
        let initialNote = source?.note ?? ""
        let initialStatus = expense?.status ?? .pending
        let initialAttachments = (expense?.attachments ?? []).map {
            PendingAttachment(existing: $0, data: nil, originalName: $0.originalName, kind: $0.kind)
        }
        _title = State(initialValue: initialTitle)
        _amountText = State(initialValue: initialAmount)
        _date = State(initialValue: initialDate)
        _category = State(initialValue: initialCategory)
        _note = State(initialValue: initialNote)
        _status = State(initialValue: initialStatus)
        _attachments = State(initialValue: initialAttachments)
        initialSnapshot = Self.snapshot(
            title: initialTitle, amountText: initialAmount, date: initialDate,
            category: initialCategory, note: initialNote,
            status: initialStatus,
            attachmentIDs: initialAttachments.map { $0.id.uuidString }
        )
    }

    private static func snapshot(
        title: String, amountText: String, date: Date, category: String,
        note: String, status: ExpenseStatus, attachmentIDs: [String]
    ) -> String {
        [title, amountText, String(date.timeIntervalSince1970), category, note,
         status.rawValue, attachmentIDs.joined(separator: ",")]
            .joined(separator: "|")
    }

    private var hasUnsavedChanges: Bool {
        Self.snapshot(
            title: title, amountText: amountText, date: date, category: category,
            note: note, status: status,
            attachmentIDs: attachments.map { $0.id.uuidString }
        ) != initialSnapshot
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("金额")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("¥")
                                .font(.title2.weight(.bold))
                                .foregroundStyle(.teal)
                            TextField("0.00", text: $amountText)
                                .keyboardType(.decimalPad)
                                .font(.system(size: 34, weight: .bold, design: .rounded))
                        }
                        if isRecognizing {
                            HStack(spacing: 7) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("正在识别截图金额…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else if !recognizedAmounts.isEmpty {
                            VStack(alignment: .leading, spacing: 7) {
                                Text("识别到可能的金额，点选填入")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(recognizedAmounts) { candidate in
                                            Button(candidate.amount.currencyText) {
                                                amountText = candidate.amount.amountText
                                                Haptics.success()
                                            }
                                            .font(.subheadline.weight(.semibold))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 7)
                                            .background(Color.teal.opacity(0.12), in: Capsule())
                                            .foregroundStyle(.teal)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("事项") {
                    TextField("事项，例如：打车、午餐、酒店", text: $title)
                    categoryChips
                    DatePicker("日期和时间", selection: $date, displayedComponents: [.date, .hourAndMinute])
                    Picker("状态", selection: $status) {
                        ForEach(ExpenseStatus.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("付款截图 / 发票附件") {
                    if attachments.isEmpty {
                        Text("还没有附件，导入截图或 PDF 发票后会自动尝试识别金额")
                            .foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 12)], spacing: 12) {
                            ForEach(attachments) { attachment in
                                attachmentCell(attachment)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    if isLoadingPhotos || !selectedPhotos.isEmpty {
                        HStack(spacing: 7) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在导入截图，导入完才能保存…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    PhotosPicker(selection: $selectedPhotos, maxSelectionCount: 10, matching: .images) {
                        Label("从相册导入截图", systemImage: "photo.on.rectangle.angled")
                    }
                    Button {
                        showingFileImporter = true
                    } label: {
                        Label("从文件导入发票", systemImage: "folder")
                    }
                }

                Section("备注") {
                    TextEditor(text: $note)
                        .frame(minHeight: 92)
                        .overlay(alignment: .topLeading) {
                            if note.isEmpty {
                                Text("例如：客户拜访打车、项目餐费、发票号…")
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppBackground())
            .navigationTitle(expense != nil ? "编辑报销" : (template != nil ? "复制报销" : "添加报销"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if hasUnsavedChanges {
                            showingDiscardConfirm = true
                        } else {
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .bold()
                        .disabled(isSaving || isLoadingPhotos || !selectedPhotos.isEmpty)
                }
            }
            .onChange(of: selectedPhotos) { _, newItems in
                Task { await loadPhotos(newItems) }
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.image, .pdf],
                allowsMultipleSelection: true
            ) { result in
                loadFiles(result)
            }
            .sheet(item: $previewAttachment) { attachment in
                AttachmentPreviewView(attachment: attachment, store: store)
            }
            .alert("提示", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .confirmationDialog("有未保存的修改，放弃吗？", isPresented: $showingDiscardConfirm, titleVisibility: .visible) {
                Button("放弃修改", role: .destructive) { dismiss() }
                Button("继续编辑", role: .cancel) {}
            }
            .interactiveDismissDisabled(hasUnsavedChanges)
            .alert("可能重复记录", isPresented: Binding(
                get: { duplicateMessage != nil },
                set: { if !$0 { duplicateMessage = nil } }
            )) {
                Button("返回检查", role: .cancel) {}
                Button("仍然保存") { save(allowDuplicate: true) }
            } message: {
                Text(duplicateMessage ?? "")
            }
        }
        .tint(.teal)
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Expense.categories, id: \.self) { item in
                    let selected = category == item
                    Button {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                            category = item
                        }
                        Haptics.light()
                    } label: {
                        Label(item, systemImage: Expense.categorySymbol(item))
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .background(
                                selected ? Color.teal : Color(.tertiarySystemFill),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
    }

    private func attachmentCell(_ attachment: PendingAttachment) -> some View {
        ZStack(alignment: .topTrailing) {
            Button {
                previewAttachment = attachment
            } label: {
                VStack(spacing: 6) {
                    attachmentThumbnail(attachment)
                    Text(attachment.kind == .pdf ? "PDF 发票" : "图片")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)

            Button(role: .destructive) {
                attachments.removeAll { $0.id == attachment.id }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.white, .red)
                    .shadow(radius: 3)
            }
            .buttonStyle(.plain)
            .offset(x: 6, y: -6)
            .accessibilityLabel("删除附件")
        }
    }

    @ViewBuilder
    private func attachmentThumbnail(_ attachment: PendingAttachment) -> some View {
        if let image = attachment.image ?? attachment.existing.flatMap({ store.thumbnail(for: $0, maxPixelSize: 360) }) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 92, height: 92)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.red.opacity(0.10))
                Image(systemName: "doc.richtext")
                    .font(.title2)
                    .foregroundStyle(.red)
            }
            .frame(width: 92, height: 92)
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        await MainActor.run { isLoadingPhotos = true }
        var imageDatas: [Data] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                imageDatas.append(data)
                await MainActor.run {
                    attachments.append(PendingAttachment(
                        existing: nil,
                        data: data,
                        originalName: "付款截图.jpg",
                        kind: .image
                    ))
                }
            }
        }
        await MainActor.run {
            selectedPhotos = []
            isLoadingPhotos = false
        }
        if !imageDatas.isEmpty {
            await recognizeAmounts(from: imageDatas)
        }
    }

    private func loadFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            var imageDatas: [Data] = []
            var pdfDatas: [Data] = []
            for url in urls {
                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                guard let data = try? Data(contentsOf: url) else { continue }
                let kind: AttachmentKind = url.pathExtension.lowercased() == "pdf" ? .pdf : .image
                if kind == .image {
                    imageDatas.append(data)
                } else {
                    pdfDatas.append(data)
                }
                attachments.append(PendingAttachment(
                    existing: nil,
                    data: data,
                    originalName: url.lastPathComponent,
                    kind: kind
                ))
            }
            if !imageDatas.isEmpty || !pdfDatas.isEmpty {
                Task { await recognizeAmounts(from: imageDatas, pdfDatas: pdfDatas) }
            }
        case .failure(let error):
            alertMessage = "导入失败：\(error.localizedDescription)"
        }
    }

    private func recognizeAmounts(from datas: [Data], pdfDatas: [Data] = []) async {
        await MainActor.run { isRecognizing = true }
        var merged: [AmountCandidate] = []
        // Electronic invoices are usually PDFs with a text layer, so
        // their 价税合计 can be read directly without OCR.
        for pdfData in pdfDatas {
            guard let document = PDFDocument(data: pdfData) else { continue }
            var lines: [String] = []
            for pageIndex in 0..<document.pageCount {
                if let text = document.page(at: pageIndex)?.string {
                    lines.append(contentsOf: text.components(separatedBy: .newlines))
                }
            }
            var candidates = AmountRecognizer.parseAmounts(from: lines)
            if candidates.isEmpty {
                // Scanned / photo PDFs have no text layer, so render the
                // first pages and OCR them like a screenshot instead of
                // giving up on the amount.
                for pageIndex in 0..<min(document.pageCount, 3) {
                    guard let page = document.page(at: pageIndex) else { continue }
                    let bounds = page.bounds(for: .cropBox)
                    guard bounds.width > 0, bounds.height > 0 else { continue }
                    let scale = 1600 / bounds.width
                    let size = CGSize(width: 1600, height: bounds.height * scale)
                    let image = page.thumbnail(of: size, for: .cropBox)
                    guard let imageData = image.pngData() else { continue }
                    candidates = await AmountRecognizer.recognizeAmounts(in: imageData)
                    if !candidates.isEmpty { break }
                }
            }
            for candidate in candidates
            where !merged.contains(where: { $0.amount == candidate.amount }) {
                merged.append(candidate)
            }
        }
        for data in datas {
            let candidates = await AmountRecognizer.recognizeAmounts(in: data)
            for candidate in candidates where !merged.contains(where: { $0.amount == candidate.amount }) {
                merged.append(candidate)
            }
            if merged.contains(where: { $0.isHighConfidence }) {
                break
            }
        }
        merged.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.amount > $1.amount
        }
        await MainActor.run {
            isRecognizing = false
            recognizedAmounts = Array(merged.prefix(5))
            if amountText.trimmingCharacters(in: .whitespaces).isEmpty,
               let first = merged.first, first.isHighConfidence {
                amountText = first.amount.amountText
            }
        }
    }

    private func save(allowDuplicate: Bool = false) {
        // Saving mid-import would drop the screenshot the user just
        // picked, leaving a record with no voucher.
        guard !isLoadingPhotos, selectedPhotos.isEmpty else {
            alertMessage = "截图还在导入中，等导入完再保存，避免漏掉凭证。"
            Haptics.warning()
            return
        }
        var normalizedAmount = amountText
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "元", with: "")
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if normalizedAmount.contains(","), normalizedAmount.contains(".") {
            // 1,234.56 -> remove thousand separators.
            normalizedAmount = normalizedAmount.replacingOccurrences(of: ",", with: "")
        } else {
            // 88,50 -> decimal comma.
            normalizedAmount = normalizedAmount.replacingOccurrences(of: ",", with: ".")
        }
        guard let amount = Double(normalizedAmount), amount > 0 else {
            alertMessage = "请填写正确的金额。"
            Haptics.warning()
            return
        }
        guard amount <= 99_999_999.99 else {
            alertMessage = "金额太大了，请检查是不是多打了几个零（单条上限 ¥99,999,999.99）。"
            Haptics.warning()
            return
        }
        // Amounts are stored to the cent, so 0.001 would round to a
        // ¥0.00 record that still counts as a claim line.
        let roundedAmount: Double = (amount * 100).rounded() / 100
        guard roundedAmount > 0 else {
            alertMessage = "金额太小了，四舍五入后是 ¥0.00，请检查填写。"
            Haptics.warning()
            return
        }

        // Guard against claiming the same expense twice: warn when an
        // existing record has the same amount, category and day.
        if !allowDuplicate {
            let cents = (amount * 100).rounded()
            let duplicate = store.expenses.first { existing in
                existing.id != expense?.id
                    && (existing.amount * 100).rounded() == cents
                    && existing.category == category
                    && Calendar.current.isDate(existing.date, inSameDayAs: date)
            }
            if let duplicate {
                duplicateMessage = "已有一条相同金额的\(category)记录：「\(duplicate.title)」\(duplicate.amount.currencyText)，\(duplicate.date.expenseDateTimeText)。确定不是重复记账吗？"
                Haptics.warning()
                return
            }
        }

        isSaving = true
        defer { isSaving = false }
        var newlySavedAttachments: [ExpenseAttachment] = []
        do {
            var savedAttachments: [ExpenseAttachment] = []
            for attachment in attachments {
                if let existing = attachment.existing {
                    savedAttachments.append(existing)
                } else if let data = attachment.data {
                    let saved = try store.saveAttachment(
                        data: data,
                        originalName: attachment.originalName,
                        kind: attachment.kind
                    )
                    savedAttachments.append(saved)
                    newlySavedAttachments.append(saved)
                }
            }

            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            var savedExpense = Expense(
                id: expense?.id ?? UUID(),
                title: trimmedTitle.isEmpty ? category : trimmedTitle,
                amount: roundedAmount,
                date: date,
                category: category,
                note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                attachments: savedAttachments,
                isReimbursed: status == .reimbursed,
                createdAt: expense?.createdAt ?? Date()
            )
            savedExpense.status = status

            let saved = expense == nil ? store.add(savedExpense) : store.update(savedExpense)
            guard saved else {
                // The write failed (or saving is blocked): stay in the
                // editor with everything intact instead of closing as
                // if it worked, and drop the files just written so a
                // retry does not leave orphans behind.
                for attachment in newlySavedAttachments {
                    store.deleteAttachmentFiles(for: Expense(
                        title: "", amount: 0, date: Date(), category: "", note: "",
                        attachments: [attachment], isReimbursed: false
                    ))
                }
                alertMessage = store.loadWarning ?? "保存失败，记录还没有保存，请重试。"
                Haptics.warning()
                return
            }
            Haptics.success()
            dismiss()
        } catch {
            // Roll back files written during this failed save.
            for attachment in newlySavedAttachments {
                store.deleteAttachmentFiles(for: Expense(
                    title: "", amount: 0, date: Date(), category: "", note: "",
                    attachments: [attachment], isReimbursed: false
                ))
            }
            alertMessage = "保存失败：\(error.localizedDescription)"
            Haptics.warning()
        }
    }
}

// MARK: - Attachment preview

private struct AttachmentPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    let attachment: PendingAttachment
    @ObservedObject var store: ExpenseStore
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if attachment.kind == .pdf {
                    if let existing = attachment.existing {
                        PDFPreviewView(url: store.attachmentURL(for: existing))
                    } else if let data = attachment.data {
                        PDFPreviewView(data: data)
                    }
                } else if let image = attachment.image ?? attachment.existing.flatMap({ store.image(for: $0) }) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(scale)
                        .gesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    scale = min(5, max(1, lastScale * value.magnification))
                                }
                                .onEnded { _ in
                                    lastScale = scale
                                }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation {
                                scale = scale > 1 ? 1 : 2.5
                                lastScale = scale
                            }
                        }
                } else {
                    Text("无法预览这个附件")
                        .foregroundStyle(.white)
                }
            }
            .navigationTitle(attachment.originalName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
    }
}

private struct PDFPreviewView: UIViewRepresentable {
    var url: URL?
    var data: Data?

    init(url: URL) {
        self.url = url
        self.data = nil
    }

    init(data: Data) {
        self.url = nil
        self.data = data
    }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        if let url {
            view.document = PDFDocument(url: url)
        } else if let data {
            view.document = PDFDocument(data: data)
        }
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {}
}

private enum Haptics {
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    static func light() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func warning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}

#Preview {
    ContentView()
}

// MARK: - Statistics

/// Monthly trend, category breakdown and reimbursement progress, with
/// spring-animated bars and ring. Purely derived from existing records.
private struct StatisticsView: View {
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
private struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.32, dampingFraction: 0.62), value: configuration.isPressed)
    }
}


// MARK: - About

/// Version, feature introduction and usage tips.
private struct AboutView: View {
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
