import SwiftUI

struct LogView: View {
    let onBack: () -> Void
    private let log = AppLog.shared
    @Environment(\.appColors) private var colors
    @State private var entries: [String] = []
    @State private var loading = true
    @State private var clearing = false
    @State private var exporting = false
    @State private var actionTask: Task<Void, Never>?
    @State private var filter: Filter = .all
    @State private var searchText = ""
    private struct Export: Identifiable {
        let id = UUID()
        let url: URL
    }
    @State private var export: Export?
    @State private var exportFailed = false

    private enum Filter: String, CaseIterable {
        case all = "全部", warn = "警告", error = "错误"
    }

    private var visible: [String] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { line in
            let matchesLevel = filter == .all
                || (filter == .warn && line.contains("] [W] "))
                || (filter == .error && line.contains("] [E] "))
            return matchesLevel && (keyword.isEmpty || line.localizedCaseInsensitiveContains(keyword))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("运行日志 (\(entries.count))")
                    .font(.system(size: 16, weight: .bold)).foregroundStyle(colors.textPrimary)
                Spacer()
                Button(action: onBack) {
                    Image(systemName: "xmark").font(.system(size: 18))
                        .foregroundStyle(colors.textSecondary).frame(width: 44, height: 44)
                }.accessibilityLabel("关闭")
            }
            .padding(.leading, 20).padding(.trailing, 8).padding(.vertical, 8)
            Divider().overlay(colors.border)
            HStack(spacing: 8) {
                ForEach(Filter.allCases, id: \.self) { item in
                    Button { filter = item } label: {
                        Text(item.rawValue).font(.system(size: 12))
                            .foregroundStyle(filter == item ? colors.onAccent : colors.textSecondary)
                            .padding(.horizontal, 12).frame(height: 32)
                            .background(filter == item ? colors.accent : colors.surfaceVariant)
                            .clipShape(Capsule())
                    }.accessibilityAddTraits(filter == item ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 14).padding(.top, 10)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(colors.textSecondary)
                TextField("搜索日志内容", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13)).foregroundStyle(colors.textPrimary)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(colors.textSecondary)
                    }.accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .leading)
            .background(colors.surfaceVariant).clipShape(RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 14).padding(.vertical, 8)
            if loading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visible.isEmpty {
                Text(entries.isEmpty ? "暂无日志" : "暂无匹配日志")
                    .font(.system(size: 14)).foregroundStyle(colors.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(visible.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(colors.textPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }
                    }.padding(.horizontal, 14).padding(.vertical, 8)
                }.scrollDismissesKeyboard(.interactively)
            }
            Divider().overlay(colors.border)
            HStack(spacing: 12) {
                Button {
                    guard !loading, !clearing, !exporting else { return }
                    clearing = true
                    actionTask = Task {
                        defer { clearing = false }
                        await log.clearAsync()
                        guard !Task.isCancelled else { return }
                        entries = []
                        exportFailed = false
                    }
                } label: {
                    Text("清空").font(.system(size: 14)).foregroundStyle(colors.accent)
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(colors.border))
                }
                .disabled(loading || clearing || exporting)
                Button { exportLog() } label: {
                    Text(exporting ? "导出中…" : "导出/分享").font(.system(size: 14)).frame(maxWidth: .infinity)
                }
                .buttonStyle(AccentButtonStyle(colors: colors, radius: 12, height: 44))
                .disabled(loading || clearing || exporting)
            }.padding(16)
            if exportFailed {
                Text("导出日志失败，请重试").font(.system(size: 12))
                    .foregroundStyle(colors.warning).padding(.bottom, 12)
            }
        }
        // 整屏不透明底（对照 Android `Surface(fillMaxSize, SolidSurface)`）
        .background(colors.solidSurface.ignoresSafeArea())
        .task {
            let loaded = await log.loadRecentLines()
            entries = loaded
            loading = false
        }
        .onDisappear { actionTask?.cancel() }
        .sheet(item: $export) { item in
            ShareSheet(items: [item.url])
        }
    }

    private func exportLog() {
        guard !loading, !clearing, !exporting else { return }
        exporting = true
        actionTask = Task {
            defer { exporting = false }
            guard let result = await log.prepareExport() else {
                guard !Task.isCancelled else { return }
                exportFailed = true
                return
            }
            guard !Task.isCancelled else { return }
            entries = result.lines
            exportFailed = false
            export = Export(url: result.url)
        }
    }
}
