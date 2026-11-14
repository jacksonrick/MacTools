import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 快捷应用浮层：可搜索、可拖入、可移除的管理页。
struct QuickAppsModuleView: View {
    let controller: QuickAppsController
    let router: HUDRouter

    @State private var isDropTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let columns = Array(repeating: GridItem(.fixed(88), spacing: 12), count: 5)

    var body: some View {
        ModuleCard(
            height: CardMetrics.listHeight,
            status: statusText,
            hint: "↩ 启动第一个 · 从访达拖入添加 · 增删排序在设置「快捷应用」里"
        ) {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(controller.filtered) { app in
                        cell(app)
                    }
                    addCell
                }
                .padding(.vertical, 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: Binding(
                get: { isDropTargeted },
                set: { isDropTargeted = $0 }
            )) { providers in
                handleDrop(providers)
            }
        }
    }

    private var statusText: String {
        if let error = controller.lastError { return error }
        if !controller.query.isEmpty {
            return "搜索「\(controller.query)」· \(controller.filtered.count) 个"
        }
        return "共 \(controller.apps.count) 个应用"
    }

    // MARK: 格子

    private func cell(_ app: QuickApp) -> some View {
        Button {
            controller.launch(app, router: router)
        } label: {
            VStack(spacing: 7) {
                Image(nsImage: icon(for: app))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 44, height: 44)
                    .opacity(app.exists ? 1 : 0.35)
                Text(app.name)
                    .font(.system(size: 10.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(app.exists ? Color.primary.opacity(0.85) : Color.secondary)
            }
            .frame(width: 88, height: 88)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                    }
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([app.url])
            }
            Divider()
            Button("从九宫格移除", role: .destructive) {
                controller.remove(app)
            }
        }
        .help(app.exists ? app.name : "\(app.name)（已丢失）")
        .animation(Motion.resolve(Motion.settingSwitch, reduceMotion: reduceMotion), value: controller.apps)
    }

    private var addCell: some View {
        Button {
            controller.presentPicker()
        } label: {
            VStack(spacing: 7) {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("添加")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            .frame(width: 88, height: 88)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(0.12),
                        style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                    )
            }
        }
        .buttonStyle(.plain)
    }

    private func icon(for app: QuickApp) -> NSImage {
        IconCache.shared.icon(forPath: app.path, size: 44)
            ?? NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
            ?? NSImage()
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        let controller = self.controller
        for provider in providers {
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                guard let data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                Task { @MainActor in
                    controller.add(urls: [url])
                }
            }
        }
        return true
    }
}
