import CleanerCore
import SwiftUI

struct PhotoConfirmation: View {
    @EnvironmentObject private var photos: PhotoModel
    @EnvironmentObject private var storage: StorageModel
    @State private var approvals: [String: DeletionReview.FullGroupConfirmation] = [:]
    @State private var batchPage = false
    let page: PhotoPreview
    private var summary: DeletionReview.Summary { page.review.summary }

    var body: some View {
        NavigationStack {
            List {
                totals
                PhotoProtections(summary: summary)
                ForEach(summary.fullGroups, id: \.recommendedID) { group in
                    Section("整组 \(group.items.count) 张将全部移走，一张不剩") {
                        ForEach(group.items, id: \.id) { item in
                            detail(item, recommended: item.id == group.recommendedID)
                        }
                        if approvals[group.recommendedID] == nil {
                            Button("仍然全部移入", role: .destructive) {
                                approvals[group.recommendedID] = try? page.review.confirmEntireGroup(group)
                            }
                            Button("返回保留一张") { photos.preview = nil }
                        } else {
                            Label("已确认整组移入", systemImage: "checkmark.circle")
                        }
                    }
                }
                if page.scan.mode != .similar {
                    Section("所选明细") {
                        ForEach(page.review.candidates.filter { page.review.selectedIDs.contains($0.id) }, id: \.id) {
                            detail($0, recommended: false)
                        }
                    }
                } else {
                    ForEach(partialGroups, id: \.recommendedID) { group in
                        Section("相似组 · 仅移入以下项目") {
                            ForEach(group.items.filter { page.review.selectedIDs.contains($0.id) }, id: \.id) {
                                detail($0, recommended: $0.id == group.recommendedID)
                            }
                        }
                    }
                }
                Section {
                    if approvals.count < summary.fullGroups.count { Text("请逐组确认，或取消并调整选择。") }
                    if summary.needsBatchConfirmation {
                        Button("下一步 · 批量确认") { batchPage = true }
                    } else {
                        submit
                    }
                }
                .disabled(approvals.count != summary.fullGroups.count || storage.busy)
            }
            .navigationTitle("移入前复核")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { photos.preview = nil }.disabled(photos.executing)
                }
            }
            .navigationDestination(isPresented: $batchPage) {
                List {
                    totals
                    Section {
                        submit
                        Button("返回") { batchPage = false }
                    }
                }
                .navigationTitle("再次确认批量移入")
                .navigationBarBackButtonHidden(photos.executing)
            }
        }
        .disabled(photos.executing)
        .interactiveDismissDisabled(photos.executing)
        .overlay {
            if photos.executing {
                VStack(spacing: 16) {
                    ProgressView("正在核对权限和全部候选…")
                    Button("取消核对") { photos.cancelCheck() }
                }
                .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var totals: some View {
        Section {
            if page.scan.limited { LimitedNotice() }
            Text("将把 \(summary.selectedCount) 项移入系统相册的「最近删除」。").font(.headline)
            EstimateLabel(estimate: summary.estimate)
            Text(PhotoNotice.destination)
        }
    }

    private var submit: some View {
        Button("确认移入", role: .destructive) {
            photos.execute(page, groups: Array(approvals.values), batchConfirmed: batchPage, storage: storage)
        }
        .disabled(storage.busy || photos.executing)
    }

    private var partialGroups: [MediaGroup] {
        page.review.groups.filter { group in
            let count = group.items.filter { page.review.selectedIDs.contains($0.id) }.count
            return count > 0 && count < group.items.count
        }
    }

    @ViewBuilder private func detail(_ item: MediaItem, recommended: Bool) -> some View {
        if let row = page.scan.rows[item.id] { PhotoDetail(row: row, recommended: recommended) }
    }
}

struct PhotoProtections: View {
    let summary: DeletionReview.Summary

    var body: some View {
        Section("保护提示 · 去重后共 \(summary.protectedCount) 项") {
            Text("已收藏 \(summary.favoriteCount) 项 · 近 7 天 \(summary.recentCount) 项")
            if summary.unclassifiedCount == 0 || summary.sharedLibraryCount > 0 {
                Text("已确认来自共享图库 \(summary.sharedLibraryCount) 项")
            }
            if summary.unclassifiedCount > 0 {
                Text("共享图库归属未知 \(summary.unclassifiedCount) 项，已按受保护项目统计。系统无法逐项确认，请先核对。")
            }
            if summary.unclassifiedCount + summary.sharedLibraryCount > 0 {
                Text("移入共享图库中的项目会影响所有参与者。")
            }
            Text("开启 iCloud 照片时，删除会同步到其他设备。")
            if summary.estimate.cloudCount > 0 {
                Text("其中 \(summary.estimate.cloudCount) 项仅在 iCloud，主要影响 iCloud 空间。")
            }
            Text(PhotoNotice.wholeAsset)
        }
    }
}
