import AppKit
import HoldVCore
import SwiftUI

/// Ethereal, borderless misty frosted-glass popover list engineered for locked 120fps scrolling
/// even with thousands of clipboard records.
struct ClipboardPanelView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = appState.languageRevision
        VStack(spacing: 0) {
            floatingSearchHeader

            if appState.isPaused {
                pausedWhisper
                    .padding(.horizontal, 12)
                    .padding(.bottom, 5)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }

            mistyListBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let deleted = appState.lastDeletedItem {
                undoWhisper(for: deleted)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }

            if let aliasTarget = appState.editingAliasItem {
                aliasWhisper(for: aliasTarget)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .frame(width: FloatingPanelController.panelWidth)
        .frame(height: appState.preferredPanelHeight)
        .background {
            RadialGradient(
                colors: colorScheme == .dark
                    ? [Color.white.opacity(0.03), Color.clear]
                    : [Color.white.opacity(0.20), Color.clear],
                center: .center,
                startRadius: 10,
                endRadius: 170
            )
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .animation(.easeOut(duration: 0.18), value: appState.lastDeletedItem?.id)
        .animation(.easeOut(duration: 0.16), value: appState.editingAliasItem?.id)
        .animation(.easeOut(duration: 0.18), value: appState.isPaused)
    }

    // MARK: - Borderless Floating Search Header

    private var floatingSearchHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(appState.searchQuery.isEmpty ? Color.secondary.opacity(0.65) : Color.primary.opacity(0.85))

            PanelSearchTextField(
                text: $appState.searchQuery,
                placeholder: L10n.pick(
                    zh: "搜索文字、图片内容、视频或文件…",
                    en: "Search text, images, videos, or files…",
                    ja: "テキスト・画像・動画・ファイルを検索…",
                    ko: "텍스트, 이미지, 비디오, 파일 검색…",
                    es: "Buscar texto, imágenes, videos o archivos…"
                ),
                focusTrigger: appState.searchFocusTrigger
            )
            .frame(height: 20)

            if appState.pendingRepeatCount > 1,
               appState.selectedMatch.map({ appState.canRepeatPaste($0.item) }) ?? true {
                Button {
                    appState.isRepeatStripVisible.toggle()
                } label: {
                    Text("×\(appState.pendingRepeatCount)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(L10n.pick(
                    zh: "连续粘贴 \(appState.pendingRepeatCount) 次（连按两次 ⌘V 或 ⌘+/⌘- 调整，Esc 重置）",
                    en: "Repeat paste \(appState.pendingRepeatCount)× (double-tap ⌘V or ⌘+/⌘- to adjust, Esc to reset)",
                    ja: "\(appState.pendingRepeatCount) 回連続ペースト（⌘V×2 または ⌘+/⌘- で調整・Esc でリセット）",
                    ko: "\(appState.pendingRepeatCount)회 연속 붙여넣기 (⌘V 두 번 또는 ⌘+/⌘- 조절, Esc 초기화)",
                    es: "Pegar \(appState.pendingRepeatCount) veces (pulsa ⌘V dos veces o ⌘+/⌘-, Esc restablece)"
                ))
                .transition(.opacity)
            }

            if !appState.searchQuery.isEmpty {
                Button {
                    appState.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary.opacity(0.65))
                }
                .buttonStyle(.plain)
                .help(L10n.pick(zh: "清空搜索", en: "Clear search", ja: "検索をクリア", ko: "검색 지우기", es: "Borrar búsqueda"))
            }

            Menu {
                Button(
                    appState.isPaused
                        ? L10n.pick(zh: "恢复自动记录", en: "Resume Recording", ja: "自動記録を再開", ko: "자동 기록 재개", es: "Reanudar registro")
                        : L10n.pick(zh: "暂停自动记录", en: "Pause Recording", ja: "自動記録を一時停止", ko: "자동 기록 일시 중지", es: "Pausar registro")
                ) {
                    appState.togglePaused()
                }
                Button(L10n.pick(zh: "清空未置顶历史", en: "Clear Unpinned History", ja: "ピン留め以外の履歴を削除", ko: "미고정 기록 지우기", es: "Borrar historial sin fijar")) {
                    appState.clearUnpinnedHistory()
                }
                .disabled(appState.allItems.allSatisfy(\.isPinned))

                Divider()

                Button(L10n.pick(
                    zh: "使用引导与快捷键…",
                    en: "Quick Guide & Shortcuts…",
                    ja: "使い方とショートカット…",
                    ko: "사용 가이드 및 단축키…",
                    es: "Guía rápida y atajos…"
                )) {
                    appState.openQuickGuide()
                }
                Button(
                    appState.updateService.availableRelease.map { release in
                        L10n.pick(
                            zh: "发现新版本 v\(release.version.normalizedString)…",
                            en: "Update Available (v\(release.version.normalizedString))…",
                            ja: "アップデートあり (v\(release.version.normalizedString))…",
                            ko: "새 버전 v\(release.version.normalizedString) 업데이트…",
                            es: "Actualización disponible (v\(release.version.normalizedString))…"
                        )
                    } ?? L10n.pick(zh: "检查更新…", en: "Check for Updates…", ja: "アップデートを確認…", ko: "업데이트 확인…", es: "Buscar actualizaciones…")
                ) {
                    appState.openUpdateChecker()
                }
                Button(L10n.pick(zh: "偏好设置…", en: "Settings…", ja: "設定…", ko: "설정…", es: "Ajustes…")) {
                    appState.requestDismissPanel(.smooth)
                    appState.onOpenSettings?()
                }
                Button(L10n.pick(zh: "退出 HoldV", en: "Quit HoldV", ja: "HoldV を終了", ko: "HoldV 종료", es: "Salir de HoldV")) {
                    NSApp.terminate(nil)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.65))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L10n.pick(zh: "更多选项", en: "More options", ja: "その他のオプション", ko: "더 보기", es: "Más opciones"))
        }
        .padding(.leading, 15)
        .padding(.trailing, 11)
        .padding(.top, 11)
        .padding(.bottom, 7)
    }

    // MARK: - High-Performance Equatable Paged List

    @ViewBuilder
    private var mistyListBody: some View {
        let rows = appState.visibleRows
        if rows.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: appState.allItems.isEmpty ? "doc.on.clipboard" : "magnifyingglass")
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(.secondary.opacity(0.75))
                Text(
                    appState.allItems.isEmpty
                        ? L10n.pick(zh: "复制内容后将自动浮现", en: "Copied items will appear here", ja: "コピーした内容がここに表示されます", ko: "복사한 항목이 여기에 표시됩니다", es: "Lo que copies aparecerá aquí")
                        : L10n.pick(zh: "没有找到匹配项", en: "No matching items", ja: "一致する項目がありません", ko: "일치하는 항목이 없습니다", es: "No se encontraron resultados")
                )
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(.secondary.opacity(0.85))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 16)
        } else {
            let activeID = appState.selectedItemID ?? rows.first?.id
            let showPinGap = appState.searchQuery.isEmpty && rows.first?.item.isPinned == true
            let firstUnpinnedID = showPinGap ? rows.first(where: { !$0.item.isPinned })?.id : nil

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { vm in
                            if let splitID = firstUnpinnedID, vm.id == splitID {
                                Color.clear.frame(height: 8)
                            }

                            MistyClipboardRow(
                                vm: vm,
                                isSelected: activeID == vm.id,
                                canRepeatPaste: appState.canRepeatPaste(vm.item),
                                recommendedRepeatCounts: appState.recommendedRepeatCounts,
                                languageRevision: appState.languageRevision,
                                blobs: appState.repository.blobs,
                                onHoverActive: {
                                    appState.selectByHover(vm.id)
                                },
                                onCommit: { mode in
                                    appState.commit(item: vm.item, mode: mode)
                                },
                                onDragBegan: {
                                    appState.handleRowDragBegan()
                                },
                                onDragOutsideChanged: { isOutside in
                                    appState.handleRowDragOutsideChanged(isOutside)
                                },
                                onDragFinished: { completion in
                                    appState.handleRowDragFinished(completion)
                                },
                                onRepeatCommit: { count in
                                    appState.commit(item: vm.item, mode: .original, repeatCount: count)
                                },
                                onOpenCustomRepeat: {
                                    appState.openRepeatStrip(for: vm.item)
                                },
                                onTransformPaste: { text, label in
                                    appState.pasteCustomText(text, label: label)
                                },
                                onCompressImagePaste: {
                                    appState.commitCompressedImage(vm.item)
                                },
                                onCopyAsBase64: {
                                    appState.copyImageAsBase64(vm.item)
                                },
                                onSaveImageToDesktop: {
                                    appState.saveImageToDesktop(vm.item)
                                },
                                onMagicCutoutPaste: { stickerBorder in
                                    appState.magicCutoutAndPaste(vm.item, stickerBorder: stickerBorder)
                                },
                                onMagicRedactPaste: {
                                    appState.magicRedactAndPaste(vm.item)
                                },
                                onEditAlias: {
                                    appState.beginEditingAlias(for: vm.item)
                                },
                                onTogglePin: {
                                    appState.togglePin(vm.item)
                                },
                                onDelete: {
                                    appState.delete(vm.item)
                                },
                                onCopyOCRText: vm.item.ocrText.flatMap { text in
                                    !text.isEmpty && (vm.item.kind == .image || vm.item.kind == .file)
                                        ? {
                                            appState.pasteCustomText(
                                                text,
                                                label: L10n.pick(zh: "识别文字", en: "Extracted Text", ja: "認識テキスト", ko: "인식된 텍스트", es: "texto extraído")
                                            )
                                        }
                                        : nil
                                }
                            )
                            .equatable()
                            .id(vm.id)
                        }

                        if appState.hasMorePages {
                            Color.clear
                                .frame(height: 1)
                                .onAppear {
                                    appState.loadMoreVisibleRowsIfNeeded()
                                }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 2)
                    .padding(.bottom, 10)
                }
                .onChange(of: appState.keyboardNavigationToken) { _, _ in
                    if let id = appState.selectedItemID {
                        if reduceMotion {
                            proxy.scrollTo(id, anchor: .center)
                        } else {
                            withAnimation(.easeOut(duration: 0.14)) {
                                proxy.scrollTo(id, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Borderless Whisper Strips

    private var pausedWhisper: some View {
        Button {
            appState.togglePaused()
        } label: {
            HStack(spacing: 6) {
                Circle().fill(Color.orange.opacity(0.9)).frame(width: 5.5, height: 5.5)
                Text(L10n.pick(zh: "记录已暂停", en: "Recording paused", ja: "記録を一時停止中", ko: "기록 일시 중지됨", es: "Registro en pausa"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L10n.pick(zh: "恢复", en: "Resume", ja: "再開", ko: "재개", es: "Reanudar"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.orange)
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Color.orange.opacity(0.10), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func undoWhisper(for item: ClipboardItem) -> some View {
        HStack(spacing: 6) {
            Text(SensitiveContentDetector.safeUndoDescription(
                for: item,
                maskSensitive: appState.preferences.maskSensitiveTokens
            ))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button(L10n.pick(zh: "撤销 ⌘Z", en: "Undo ⌘Z", ja: "戻す ⌘Z", ko: "취소 ⌘Z", es: "Deshacer ⌘Z")) {
                appState.undoLastDelete()
            }
            .font(.system(size: 11, weight: .medium))
            .buttonStyle(.plain)
            .foregroundStyle(.primary.opacity(0.85))
        }
        .padding(.horizontal, 10)
        .frame(height: 25)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }

    private func aliasWhisper(for item: ClipboardItem) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "tag")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.accentColor)

            PanelSearchTextField(
                text: $appState.aliasDraftText,
                placeholder: L10n.pick(
                    zh: "输入别名（回车保存，留空清除）",
                    en: "Enter alias (Return to save, empty to clear)",
                    ja: "エイリアスを入力（Return で保存・空で削除）",
                    ko: "별칭 입력 (Enter로 저장, 비워서 삭제)",
                    es: "Escribe un alias (Intro guarda, vacío borra)"
                ),
                focusTrigger: item.id.hashValue
            )
            .frame(height: 18)

            Button(L10n.pick(zh: "保存", en: "Save", ja: "保存", ko: "저장", es: "Guardar")) {
                appState.saveEditingAlias()
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .buttonStyle(.plain)

            Button {
                appState.cancelEditingAlias()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(0.75))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Color.primary.opacity(0.065), in: Capsule())
    }
}

// MARK: - Frosted Repeat Count Companion Card (Docked Below Content Preview Card)

struct RepeatCountDockView: View {
    @Bindable var appState: AppState
    @State private var isInputFocused = false
    @Environment(\.colorScheme) private var colorScheme

    private var activeCustomCount: Int? {
        if let typed = appState.parsedRepeatInputCount {
            return typed
        }
        return appState.pendingRepeatCount > 1 ? appState.pendingRepeatCount : nil
    }

    var body: some View {
        let _ = appState.languageRevision
        let presets = appState.recommendedRepeatCounts

        VStack(spacing: 9) {
            // Top bar: icon + title + subtle shortcut pill / live Paste action + close
            HStack(spacing: 7) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14))
                        .frame(width: 20, height: 20)
                    Image(systemName: "repeat")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }

                Text(L10n.pick(zh: "粘贴次数", en: "Repeat Paste", ja: "連続ペースト", ko: "반복 붙여넣기", es: "Pegar repetido"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.88))

                if activeCustomCount == nil {
                    Text("⌘V×2")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary.opacity(0.62))
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05), in: Capsule())
                }

                Spacer(minLength: 4)

                if let count = activeCustomCount {
                    Button {
                        appState.commitRepeatFromStrip(plainText: false)
                    } label: {
                        HStack(spacing: 3.5) {
                            Text(L10n.pick(
                                zh: "粘贴 ×\(count)",
                                en: "Paste ×\(count)",
                                ja: "×\(count) 貼付",
                                ko: "×\(count) 붙여넣기",
                                es: "Pegar ×\(count)"
                            ))
                            .contentTransition(.numericText())
                            Text("↩")
                                .opacity(0.82)
                        }
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3.5)
                        .background(Color.accentColor, in: Capsule())
                    }
                    .buttonStyle(RepeatChipPressStyle())
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }

                Button {
                    appState.dismissRepeatStrip(resetCount: true)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary.opacity(0.75))
                        .frame(width: 20, height: 20)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.055), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L10n.pick(
                    zh: "关闭 (Esc 或 ⌘V×2)",
                    en: "Close (Esc or ⌘V×2)",
                    ja: "閉じる (Esc / ⌘V×2)",
                    ko: "닫기 (Esc 또는 ⌘V×2)",
                    es: "Cerrar (Esc o ⌘V×2)"
                ))
            }

            // Bottom row: 3 spacious adaptive preset pills + recessed custom numeric input pill
            HStack(spacing: 7) {
                ForEach(presets, id: \.self) { count in
                    RepeatPresetChip(
                        count: count,
                        isHighlighted: activeCustomCount == count
                    ) {
                        appState.commitSelection(mode: .original, repeatCount: count)
                    }
                }

                // Inline custom count input pill
                HStack(alignment: .center, spacing: 3) {
                    Text("×")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(
                            appState.repeatInputText.isEmpty
                                ? Color.secondary.opacity(0.5)
                                : Color.accentColor
                        )
                        .onTapGesture {
                            appState.repeatInputFocusTrigger &+= 1
                        }

                    RepeatCountTextField(
                        text: $appState.repeatInputText,
                        isFocused: $isInputFocused,
                        placeholder: L10n.pick(zh: "输入", en: "Custom", ja: "入力", ko: "입력", es: "Otro"),
                        focusTrigger: appState.repeatInputFocusTrigger,
                        isActive: appState.isRepeatStripVisible,
                        maxValue: RepeatPastePlan.maxRepeatCount
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.horizontal, 9)
                .frame(width: 96, height: 32)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.055))
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(
                                    isInputFocused
                                        ? Color.accentColor.opacity(0.68)
                                        : Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.075),
                                    lineWidth: isInputFocused ? 1.05 : 0.6
                                )
                        }
                }
                .animation(.easeOut(duration: 0.14), value: isInputFocused)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: FloatingPanelController.repeatSize.width, height: FloatingPanelController.repeatSize.height)
        .background {
            RadialGradient(
                colors: colorScheme == .dark
                    ? [Color.white.opacity(0.03), Color.clear]
                    : [Color.white.opacity(0.18), Color.clear],
                center: .center,
                startRadius: 10,
                endRadius: 200
            )
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .animation(.easeOut(duration: 0.15), value: activeCustomCount)
    }
}

private struct RepeatPresetChip: View {
    let count: Int
    let isHighlighted: Bool
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Text("×\(count)")
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .contentTransition(.numericText())
                .foregroundStyle(foregroundColor)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(backgroundColor)
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(borderColor, lineWidth: isHighlighted || isHovered ? 0.85 : 0.55)
                        }
                }
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(RepeatChipPressStyle())
        .onHover { hovering in
            isHovered = hovering
        }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .animation(.easeOut(duration: 0.14), value: isHighlighted)
        .help(L10n.pick(
            zh: "立即连续粘贴 \(count) 次",
            en: "Paste \(count)× immediately",
            ja: "今すぐ \(count) 回連続ペースト",
            ko: "즉시 \(count)회 연속 붙여넣기",
            es: "Pegar \(count) veces al instante"
        ))
    }

    private var foregroundColor: Color {
        if isHighlighted { return .white }
        if isHovered { return .accentColor }
        return .primary.opacity(0.88)
    }

    private var backgroundColor: Color {
        if isHighlighted {
            return .accentColor
        }
        if isHovered {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.13)
        }
        return colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.62)
    }

    private var borderColor: Color {
        if isHighlighted {
            return Color.accentColor.opacity(0.9)
        }
        if isHovered {
            return Color.accentColor.opacity(0.45)
        }
        return colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.07)
    }
}

private struct RepeatChipPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.955 : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(.easeOut(duration: 0.11), value: configuration.isPressed)
    }
}

// MARK: - Equatable Zero-I/O Misty Row

private struct MistyClipboardRow: View, Equatable {
    let vm: RowViewModel
    let isSelected: Bool
    let canRepeatPaste: Bool
    let recommendedRepeatCounts: [Int]
    let languageRevision: Int
    let blobs: BlobStorage
    let onHoverActive: () -> Void
    let onCommit: (PasteMode) -> Void
    let onDragBegan: () -> Void
    let onDragOutsideChanged: (Bool) -> Void
    let onDragFinished: (RowDragCompletion) -> Void
    let onRepeatCommit: (Int) -> Void
    let onOpenCustomRepeat: () -> Void
    let onTransformPaste: (String, String) -> Void
    let onCompressImagePaste: () -> Void
    let onCopyAsBase64: () -> Void
    let onSaveImageToDesktop: () -> Void
    let onMagicCutoutPaste: (Bool) -> Void
    let onMagicRedactPaste: () -> Void
    let onEditAlias: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void
    let onCopyOCRText: (() -> Void)?

    @State private var isPressed = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func == (lhs: MistyClipboardRow, rhs: MistyClipboardRow) -> Bool {
        lhs.vm == rhs.vm
            && lhs.isSelected == rhs.isSelected
            && lhs.canRepeatPaste == rhs.canRepeatPaste
            && lhs.recommendedRepeatCounts == rhs.recommendedRepeatCounts
            && lhs.languageRevision == rhs.languageRevision
    }

    private var item: ClipboardItem { vm.item }

    private var mistOpacity: Double {
        if isPressed {
            return colorScheme == .dark ? 0.18 : 0.62
        } else if isSelected {
            return colorScheme == .dark ? 0.12 : 0.48
        }
        return 0.0
    }

    var body: some View {
        HStack(spacing: 10) {
            leadingVisual

            VStack(alignment: .leading, spacing: 2) {
                rowTitle
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(vm.subtitle)
                    .font(.system(size: 10.5, weight: .regular).monospacedDigit())
                    .foregroundStyle(.secondary.opacity(isSelected ? 0.88 : 0.62))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Fixed trailing reserve eliminates any horizontal layout shift on hover
            HStack(spacing: 4) {
                Color.clear.frame(width: 20, height: 20)

                if let quickSlot = vm.quickSlot {
                    Text("⌘\(quickSlot)")
                        .font(.system(size: 10, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary.opacity(isSelected ? 0.82 : 0.42))
                        .frame(width: 20, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 46)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(mistOpacity))
                .animation(.easeOut(duration: 0.065), value: isSelected)
                .animation(.easeOut(duration: 0.07), value: isPressed)
        }
        .scaleEffect(!reduceMotion && isPressed ? 0.982 : 1.0)
        .animation(.easeOut(duration: 0.09), value: isPressed)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RowClickAndDragOverlay(
                item: item,
                displayTitle: vm.displayTitle,
                blobs: blobs,
                onPressedChanged: { pressed in
                    isPressed = pressed
                },
                onClick: { isOption in
                    onCommit(isOption ? .plainText : .original)
                },
                onDragBegan: onDragBegan,
                onDragOutsideChanged: onDragOutsideChanged,
                onDragFinished: onDragFinished
            )
        }
        .overlay(alignment: .trailing) {
            Button {
                onTogglePin()
            } label: {
                Image(systemName: item.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(item.isPinned ? Color.orange.opacity(0.92) : Color.secondary.opacity(0.62))
                    .symbolEffect(.bounce, value: item.isPinned)
                    .frame(width: 20, height: 20)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(item.isPinned ? 1.0 : (isSelected ? 0.85 : 0.0))
            .animation(.easeOut(duration: 0.08), value: isSelected)
            .allowsHitTesting(item.isPinned || isSelected)
            .padding(.trailing, vm.quickSlot != nil ? 34 : 10)
            .help(
                item.isPinned
                    ? L10n.pick(zh: "取消置顶", en: "Unpin", ja: "ピン留めを解除", ko: "고정 해제", es: "Desfijar")
                    : L10n.pick(zh: "置顶常用", en: "Pin to top", ja: "先頭にピン留め", ko: "상단에 고정", es: "Fijar arriba")
            )
        }
        .onContinuousHover(coordinateSpace: .local) { phase in
            if case .active = phase {
                onHoverActive()
            }
        }
        .contextMenu {
            Button(L10n.pick(zh: "立即粘贴", en: "Paste Now", ja: "今すぐペースト", ko: "지금 붙여넣기", es: "Pegar ahora")) { onCommit(.original) }

            if canRepeatPaste {
                Menu(L10n.pick(zh: "连续粘贴", en: "Repeat Paste", ja: "連続ペースト", ko: "연속 붙여넣기", es: "Pegar repetido")) {
                    ForEach(recommendedRepeatCounts, id: \.self) { count in
                        Button(L10n.pick(
                            zh: "粘贴 \(count) 次",
                            en: "Paste \(count)×",
                            ja: "\(count) 回ペースト",
                            ko: "\(count)회 붙여넣기",
                            es: "Pegar \(count) veces"
                        )) {
                            onRepeatCommit(count)
                        }
                    }
                    Divider()
                    Button(L10n.pick(zh: "自定义次数…", en: "Custom Count…", ja: "回数を指定…", ko: "횟수 직접 입력…", es: "Cantidad personalizada…")) { onOpenCustomRepeat() }
                }
            }

            Button(
                item.kind == .file
                    ? L10n.pick(zh: "粘贴文件路径", en: "Paste File Path", ja: "ファイルパスをペースト", ko: "파일 경로 붙여넣기", es: "Pegar ruta del archivo")
                    : L10n.pick(zh: "纯文本粘贴 (⇧↩)", en: "Paste as Plain Text (⇧↩)", ja: "プレーンテキストでペースト (⇧↩)", ko: "일반 텍스트로 붙여넣기 (⇧↩)", es: "Pegar sin formato (⇧↩)")
            ) { onCommit(.plainText) }
            Button(L10n.pick(zh: "仅复制到剪贴板", en: "Copy Only", ja: "クリップボードにコピーのみ", ko: "클립보드에만 복사", es: "Solo copiar")) { onCommit(.copyOnly) }

            let transforms = TextTransformer.availableActions(for: item)
            if !transforms.isEmpty {
                Menu(L10n.pick(zh: "变换并粘贴", en: "Transform & Paste", ja: "変換してペースト", ko: "변환 후 붙여넣기", es: "Transformar y pegar")) {
                    ForEach(transforms) { action in
                        Button(action.title) {
                            onTransformPaste(action.result, action.title)
                        }
                    }
                }
            }

            if item.kind == .image || vm.fileCategory == .image {
                Divider()
                Button(L10n.pick(
                    zh: "一键抠图并粘贴 (透明 PNG)",
                    en: "Lift Subject & Paste (Transparent PNG)",
                    ja: "背景を切り抜いてペースト (透過 PNG)",
                    ko: "피사체 누끼 붙여넣기 (투명 PNG)",
                    es: "Recortar sujeto y pegar (PNG transparente)"
                )) { onMagicCutoutPaste(false) }
                Button(L10n.pick(
                    zh: "制作贴纸并粘贴 (白边 PNG)",
                    en: "Make Sticker & Paste (White Border)",
                    ja: "白フチステッカーを作成してペースト",
                    ko: "흰 테두리 스티커로 붙여넣기",
                    es: "Crear sticker con borde blanco y pegar"
                )) { onMagicCutoutPaste(true) }
                Button(L10n.pick(
                    zh: "智能隐私打码并粘贴",
                    en: "Smart Privacy Redact & Paste",
                    ja: "顔・機密情報を自動ぼかし＆ペースト",
                    ko: "얼굴·민감정보 자동 모자이크 후 붙여넣기",
                    es: "Censurar rostros y datos sensibles y pegar"
                )) { onMagicRedactPaste() }
                Divider()
                Button(L10n.pick(zh: "压缩并粘贴 (JPG)", en: "Compress & Paste (JPG)", ja: "圧縮してペースト (JPG)", ko: "압축 후 붙여넣기 (JPG)", es: "Comprimir y pegar (JPG)")) { onCompressImagePaste() }
                Button(L10n.pick(zh: "复制为 Base64 (Data-URI)", en: "Copy as Base64 (Data-URI)", ja: "Base64 としてコピー", ko: "Base64로 복사 (Data-URI)", es: "Copiar como Base64 (Data-URI)")) { onCopyAsBase64() }
                Button(L10n.pick(zh: "保存图片到桌面", en: "Save Image to Desktop", ja: "画像をデスクトップに保存", ko: "데스크탑에 이미지 저장", es: "Guardar imagen en el Escritorio")) { onSaveImageToDesktop() }
            }

            if let onCopyOCRText {
                Button(L10n.pick(zh: "粘贴识别出的文字 (OCR)", en: "Paste Extracted Text (OCR)", ja: "認識テキストをペースト (OCR)", ko: "인식된 텍스트 붙여넣기 (OCR)", es: "Pegar texto extraído (OCR)")) { onCopyOCRText() }
            }

            Divider()
            Button(
                item.isPinned
                    ? L10n.pick(zh: "取消置顶", en: "Unpin", ja: "ピン留めを解除", ko: "고정 해제", es: "Desfijar")
                    : L10n.pick(zh: "置顶常用", en: "Pin", ja: "ピン留め", ko: "고정", es: "Fijar")
            ) { onTogglePin() }
            Button(
                (item.customAlias?.isEmpty == false)
                    ? L10n.pick(zh: "修改别名…", en: "Edit Alias…", ja: "エイリアスを編集…", ko: "별칭 편집…", es: "Editar alias…")
                    : L10n.pick(zh: "设置别名…", en: "Set Alias…", ja: "エイリアスを設定…", ko: "별칭 설정…", es: "Añadir alias…")
            ) { onEditAlias() }
            Button(L10n.pick(zh: "删除", en: "Delete", ja: "削除", ko: "삭제", es: "Eliminar"), role: .destructive) { onDelete() }
        }
    }

    // MARK: - Non-Blocking Leading Visuals

    @ViewBuilder
    private var leadingVisual: some View {
        switch item.kind {
        case .color:
            if let c = vm.colorDescriptor {
                let swiftColor = Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: c.alpha)
                ZStack {
                    CheckerboardBackdrop(tileSize: 4)
                    swiftColor
                }
                .frame(width: 22, height: 22)
                .clipShape(Circle())
                .shadow(color: swiftColor.opacity(0.32), radius: 4, x: 0, y: 1)
                .frame(width: 26, height: 26)
            } else {
                floatingSymbol("paintpalette")
            }

        case .image:
            BlobThumbnailView(
                blobKey: item.thumbnailBlobKey ?? item.imageBlobKey,
                blobs: blobs
            )

        case .file:
            if let existingPath = vm.singleExistingFilePath,
               let category = vm.fileCategory {
                FileRowThumbnailView(path: existingPath, category: category)
            } else if let firstPath = item.filePaths.first {
                Image(nsImage: AssetCache.shared.fileIcon(forPath: firstPath))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 22, height: 22)
                    .frame(width: 26, height: 26)
            } else {
                floatingSymbol("doc")
            }

        case .link, .code, .richText, .text:
            if vm.isDataURIImage {
                DataURIThumbnailView(id: item.id, rawText: item.plainText)
            } else if vm.isInlineSVG {
                floatingSymbol("square.on.circle")
            } else if let appIcon = AssetCache.shared.appIcon(forBundleID: item.sourceAppBundleID) {
                Image(nsImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 22, height: 22)
                    .frame(width: 26, height: 26)
            } else {
                floatingSymbol(item.kind.sfSymbolName)
            }
        }
    }

    private func floatingSymbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 13.5, weight: .regular))
            .foregroundStyle(.secondary.opacity(0.85))
            .frame(width: 26, height: 26)
    }

    // MARK: - Constant-Weight Typography (Zero Horizontal Shift)

    private var rowTitle: Text {
        let base = vm.displayTitle
        let font: Font = (item.kind == .code || item.kind == .color)
            ? .system(size: 12.5, weight: .regular, design: .monospaced)
            : .system(size: 13, weight: .regular)

        if vm.highlightRanges.isEmpty || base != item.title {
            return Text(base)
                .font(font)
                .foregroundStyle(.primary.opacity(isSelected ? 1.0 : 0.85))
        }

        var attributed = AttributedString(base)
        attributed.foregroundColor = .primary.opacity(isSelected ? 1.0 : 0.85)
        attributed.font = font

        for range in vm.highlightRanges {
            if let lower = AttributedString.Index(range.lowerBound, within: attributed),
               let upper = AttributedString.Index(range.upperBound, within: attributed) {
                attributed[lower..<upper].foregroundColor = .accentColor
                attributed[lower..<upper].font = .system(size: 13, weight: .semibold)
            }
        }
        return Text(attributed)
    }
}

// MARK: - Off-Main-Thread Async Thumbnail Views

private struct BlobThumbnailView: View {
    let blobKey: String?
    let blobs: BlobStorage
    @State private var image: NSImage?

    var body: some View {
        let resolved = image ?? AssetCache.shared.cachedBlobImage(forKey: blobKey, maxPixels: 160)
        Group {
            if let resolved {
                Image(nsImage: resolved)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 42, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .frame(width: 42, height: 30)
                    .overlay {
                        Image(systemName: "photo")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary.opacity(0.6))
                    }
            }
        }
        .animation(.easeOut(duration: 0.14), value: resolved != nil)
        .task(id: blobKey) {
            if let cached = AssetCache.shared.cachedBlobImage(forKey: blobKey, maxPixels: 160) {
                image = cached
                return
            }
            image = await AssetCache.shared.loadBlobImageAsync(forKey: blobKey, blobs: blobs, maxPixels: 160)
        }
    }
}

private struct DataURIThumbnailView: View {
    let id: UUID
    let rawText: String
    @State private var image: NSImage?

    var body: some View {
        let resolved = image ?? AssetCache.shared.cachedDataURIImage(forID: id)
        Group {
            if let resolved {
                Image(nsImage: resolved)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 42, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary.opacity(0.7))
                    .frame(width: 26, height: 26)
            }
        }
        .task(id: id) {
            if let cached = AssetCache.shared.cachedDataURIImage(forID: id) {
                image = cached
                return
            }
            image = await AssetCache.shared.loadDataURIImageAsync(id: id, rawText: rawText, maxPixels: 140)
        }
    }
}

private struct FileRowThumbnailView: View {
    let path: String
    let category: FilePreviewCategory
    @State private var thumbnail: NSImage?

    var body: some View {
        let resolved = thumbnail ?? FilePreviewService.shared.cachedListThumbnail(forPath: path)
        Group {
            if let resolved {
                ZStack {
                    Image(nsImage: resolved)
                        .resizable()
                        .aspectRatio(contentMode: category == .pdf ? .fit : .fill)
                        .frame(width: category == .pdf ? 30 : 42, height: 30)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    if category == .video {
                        Image(systemName: "play.fill")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(Color.black.opacity(0.45), in: Circle())
                    }
                }
            } else {
                Image(nsImage: AssetCache.shared.fileIcon(forPath: path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 22, height: 22)
                    .frame(width: 26, height: 26)
            }
        }
        .animation(.easeOut(duration: 0.14), value: resolved != nil)
        .task(id: path) {
            if let cached = FilePreviewService.shared.cachedListThumbnail(forPath: path) {
                thumbnail = cached
                return
            }
            thumbnail = await FilePreviewService.shared.loadListThumbnail(forPath: path)
        }
    }
}
