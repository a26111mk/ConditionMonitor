import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct CasualShareRenderedImage: Transferable {
    let pngData: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in
            item.pngData
        }
    }
}

struct CasualShareSheet: View {
    @Environment(\.dismiss) private var dismiss
    let store: MockConditionStore

    @State private var includeName = false
    @State private var includeAffiliation = false
    @State private var renderedUIImage: UIImage?
    @State private var renderedPNGItem: CasualShareRenderedImage?

    private var sharePayload: CasualSharePayload {
        CasualShareContentBuilder.buildPayload(
            message: store.activeCasualMessage,
            profile: store.profile,
            includeName: includeName,
            includeAffiliation: includeAffiliation
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    previewSection
                    optionsSection
                    shareActionsSection
                    privacyNoticeSection
                }
                .padding()
            }
            .navigationTitle("CASUAL 共有プレビュー")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") {
                        dismiss()
                    }
                    .accessibilityIdentifier("casual_share_close_button")
                }
            }
            .onAppear {
                renderShareImage()
            }
            .onChange(of: includeName) { _, _ in
                renderShareImage()
            }
            .onChange(of: includeAffiliation) { _, _ in
                renderShareImage()
            }
        }
    }

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("共有プレビュー（送信前に内容を確認できます）")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let renderedUIImage {
                Image(uiImage: renderedUIImage)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 4)
                    .accessibilityIdentifier("casual_share_preview_card")
                    .accessibilityLabel(sharePayload.shareText)
            } else {
                CasualShareCardView(payload: sharePayload, compactPreview: true)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .accessibilityIdentifier("casual_share_preview_card")
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("テキスト共有の内容")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(sharePayload.shareText)
                    .font(.caption)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityIdentifier("casual_share_preview_text")
            }
        }
    }

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("共有に含めるプロフィール情報（既定はオフ）")
                .font(.headline)

            Toggle("氏名を含める（\(store.profile.trimmedName.isEmpty ? "未登録" : store.profile.trimmedName)）", isOn: $includeName)
                .disabled(store.profile.trimmedName.isEmpty)
                .accessibilityIdentifier("casual_share_include_name_toggle")

            Toggle(
                "会社名・部署名・役職を含める",
                isOn: $includeAffiliation
            )
            .disabled(store.profile.visibleOptionalFields.isEmpty)
            .accessibilityIdentifier("casual_share_include_affiliation_toggle")

            Text("※ 本人が明示的にオンにしない限り、氏名や所属情報は共有画像・テキストに含めません。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var shareActionsSection: some View {
        VStack(spacing: 12) {
            if let renderedPNGItem, let renderedUIImage {
                ShareLink(
                    item: renderedPNGItem,
                    preview: SharePreview(
                        sharePayload.messageText,
                        image: Image(uiImage: renderedUIImage)
                    )
                ) {
                    Label("画像として共有", systemImage: "photo")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("casual_share_image_link")
            }

            ShareLink(
                item: sharePayload.shareText,
                preview: SharePreview(sharePayload.messageText)
            ) {
                Label("テキストとして共有", systemImage: "text.quote")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("casual_share_text_link")
        }
    }

    private var privacyNoticeSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("共有内容のプライバシー保護")
                .font(.caption)
                .fontWeight(.semibold)
            Text("・CASUAL 共有には健康数値（疲労度・眠気リスク・HRV・心拍数・睡眠時間など）は一切含まれません。\n・共有をキャンセルしても、アプリ内の状態や履歴は変更されません。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    @MainActor
    private func renderShareImage() {
        let card = CasualShareCardView(payload: sharePayload, compactPreview: false)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3.0
        if let image = renderer.uiImage {
            renderedUIImage = image
            if let png = image.pngData() {
                renderedPNGItem = CasualShareRenderedImage(pngData: png)
            }
        }
    }
}

/// 画面サイズに依存しない固定論理解像度（600x360pt -> @3x 1800x1080px）で日本語が読みやすい共有カードを出力する。
struct CasualShareCardView: View {
    let payload: CasualSharePayload
    var compactPreview: Bool = false

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.94, green: 0.96, blue: 0.99),
                    Color(red: 0.87, green: 0.92, blue: 0.98)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Label("ConditionMonitor", systemImage: "heart.text.square.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color(red: 0.14, green: 0.34, blue: 0.62))

                    Spacer()

                    Text("CASUAL")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.85), in: Capsule())
                        .foregroundStyle(Color(red: 0.14, green: 0.34, blue: 0.62))
                }

                Spacer()

                Text(payload.messageText)
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(Color(red: 0.08, green: 0.12, blue: 0.20))
                    .multilineTextAlignment(.leading)
                    .lineSpacing(6)
                    .minimumScaleFactor(0.75)

                Spacer()

                Divider()
                    .overlay(Color(red: 0.14, green: 0.34, blue: 0.62).opacity(0.2))

                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let name = payload.displayName, !name.isEmpty {
                            Text(name)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Color(red: 0.10, green: 0.15, blue: 0.24))
                                .lineLimit(2)
                                .minimumScaleFactor(0.8)
                        }
                        if !payload.affiliationLines.isEmpty {
                            Text(payload.affiliationLines.joined(separator: " / "))
                                .font(.system(size: 13))
                                .foregroundStyle(Color(red: 0.25, green: 0.32, blue: 0.42))
                                .lineLimit(2)
                                .minimumScaleFactor(0.8)
                        }
                    }

                    Spacer(minLength: 8)

                    Text(payload.generatedAt.formatted(date: .numeric, time: .shortened))
                        .font(.system(size: 12))
                        .foregroundStyle(Color(red: 0.30, green: 0.38, blue: 0.48))
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(28)
        }
        .frame(width: compactPreview ? nil : 600, height: compactPreview ? 220 : 360)
        .environment(\.colorScheme, .light)
    }
}

#Preview {
    CasualShareSheet(store: MockConditionStore())
}
