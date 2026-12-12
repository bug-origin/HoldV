import AppKit
import HoldVCore
import SwiftUI

/// Native, zero-XPC, dark/light adaptive Office Document Quick Peek Readers for
/// Word (`.docx`), Excel (`.xlsx`), PowerPoint (`.pptx`), and Rich Text (`.rtf`/`.rtfd`/`.doc`).
struct OfficeNativeDocumentReaderView: View {
    let appState: AppState
    let info: RichFilePreview
    let isDark: Bool
    let onTriggerTranslate: (() -> Void)?
    let canTranslate: Bool
    let onToggleSystemQuickLook: () -> Void

    @State private var selectedSheetIndex: Int = 0

    var body: some View {
        Group {
            if let office = info.officeDocument {
                switch office {
                case .word(let doc):
                    wordReaderBody(doc)
                case .spreadsheet(let book):
                    spreadsheetReaderBody(book)
                case .presentation(let deck):
                    presentationReaderBody(deck)
                }
            } else if let rtf = info.rtfAttributed {
                RichTextPreviewView(attributedString: rtf)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(
                        Color.primary.opacity(isDark ? 0.055 : 0.03),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(isDark ? 0.09 : 0.06), lineWidth: 0.5)
                    }
            }
        }
        .onChange(of: info.path) { _, _ in
            selectedSheetIndex = 0
        }
    }

    // MARK: - 1. Native Word (.docx) Reader

    private func wordReaderBody(_ doc: OfficeWordDocument) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(doc.blocks) { block in
                    switch block {
                    case .heading(_, let level, let text):
                        Text(text)
                            .font(.system(size: level == 1 ? 14 : (level == 2 ? 12.5 : 11.5), weight: .bold))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .padding(.top, level == 1 ? 2 : 4)
                            .frame(maxWidth: .infinity, alignment: .leading)

                    case .paragraph(_, let text):
                        Text(text)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.primary.opacity(0.90))
                            .lineSpacing(3.5)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)

                    case .bullet(_, let text):
                        HStack(alignment: .top, spacing: 6) {
                            Circle()
                                .fill(HoldVTheme.cobalt.opacity(0.75))
                                .frame(width: 4.5, height: 4.5)
                                .padding(.top, 5.5)
                            Text(text)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.primary.opacity(0.90))
                                .lineSpacing(3)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.leading, 4)

                    case .table(_, let headers, let rows):
                        embeddedGridTable(headers: headers, rows: rows, accent: .blue)
                    }
                }
            }
            .padding(10)
        }
        .background(
            Color.primary.opacity(isDark ? 0.055 : 0.03),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(isDark ? 0.09 : 0.06), lineWidth: 0.5)
        }
    }

    // MARK: - 2. Native Excel (.xlsx) Interactive Spreadsheet Reader

    private func activeSheet(in book: OfficeSpreadsheetDocument) -> OfficeWorksheet? {
        guard !book.sheets.isEmpty else { return nil }
        let idx = min(max(selectedSheetIndex, 0), book.sheets.count - 1)
        return book.sheets[idx]
    }

    private func spreadsheetReaderBody(_ book: OfficeSpreadsheetDocument) -> some View {
        let sheet = activeSheet(in: book)
        return VStack(alignment: .leading, spacing: 6) {
            if book.sheets.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(book.sheets.enumerated()), id: \.offset) { idx, item in
                            let selected = (idx == min(selectedSheetIndex, book.sheets.count - 1))
                            Button {
                                withAnimation(.easeOut(duration: 0.12)) {
                                    selectedSheetIndex = idx
                                }
                            } label: {
                                Text(item.name)
                                    .font(.system(size: 10, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? Color.white : Color.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(
                                        selected ? Color.green.opacity(0.85) : Color.primary.opacity(isDark ? 0.09 : 0.055),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if let sheet {
                VStack(alignment: .leading, spacing: 4) {
                    embeddedGridTable(headers: sheet.headers, rows: sheet.rows, accent: .green)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    HStack {
                        Text(L10n.pick(
                            zh: "\(sheet.name) · \(sheet.totalColumnCount) 列 × \(sheet.totalRowCount) 行 · 点击单元格即粘贴",
                            en: "\(sheet.name) · \(sheet.totalColumnCount) cols × \(sheet.totalRowCount) rows · Click cell to paste"
                        ))
                        .font(.system(size: 9.5).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(0.76))
                        Spacer()
                    }
                }
            }
        }
    }

    private func embeddedGridTable(headers: [String], rows: [[String]], accent: Color) -> some View {
        let colCount = max(headers.count, rows.map(\.count).max() ?? 0)
        return ScrollView([.vertical, .horizontal], showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(0..<colCount, id: \.self) { cIdx in
                        let h = cIdx < headers.count ? headers[cIdx] : ""
                        Text(h.isEmpty ? "—" : h)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.primary.opacity(0.95))
                            .lineLimit(1)
                            .frame(width: 96, alignment: .leading)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5.5)
                    }
                }
                .background(accent.opacity(isDark ? 0.22 : 0.12))

                ForEach(Array(rows.prefix(80).enumerated()), id: \.offset) { rIdx, row in
                    HStack(spacing: 0) {
                        ForEach(0..<colCount, id: \.self) { cIdx in
                            let cell = cIdx < row.count ? row[cIdx] : ""
                            let isNumeric = !cell.isEmpty && cell.allSatisfy { $0.isNumber || $0 == "." || $0 == "-" || $0 == "%" || $0 == "," || $0 == "$" || $0 == "¥" }
                            Button {
                                guard !cell.isEmpty else { return }
                                let colTitle = cIdx < headers.count && !headers[cIdx].isEmpty ? headers[cIdx] : "Cell"
                                appState.pasteCustomText(cell, label: colTitle)
                            } label: {
                                Text(cell.isEmpty ? "—" : cell)
                                    .font(.system(size: 10.5, design: isNumeric ? .monospaced : .default))
                                    .foregroundStyle(.primary.opacity(cell.isEmpty ? 0.35 : 0.88))
                                    .lineLimit(1)
                                    .frame(width: 96, alignment: isNumeric ? .trailing : .leading)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4.5)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .background(rIdx.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(isDark ? 0.045 : 0.025))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .background(
            Color.primary.opacity(isDark ? 0.055 : 0.03),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(isDark ? 0.10 : 0.07), lineWidth: 0.5)
        }
    }

    // MARK: - 3. Native PowerPoint (.pptx) Slide Deck Reader

    private func presentationReaderBody(_ deck: OfficePresentationDocument) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(deck.slides) { slide in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .center, spacing: 6) {
                            Text(String(format: "%02d", slide.index))
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.88), in: Capsule())

                            if let title = slide.title, !title.isEmpty {
                                Text(title)
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .textSelection(.enabled)
                            } else {
                                Text(L10n.pick(zh: "第 \(slide.index) 页", en: "Slide \(slide.index)"))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Text("\(slide.index)/\(deck.slides.count)")
                                .font(.system(size: 9.5).monospacedDigit())
                                .foregroundStyle(.secondary.opacity(0.65))
                        }

                        if let subtitle = slide.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }

                        if !slide.bullets.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(slide.bullets.enumerated()), id: \.offset) { _, line in
                                    HStack(alignment: .top, spacing: 6) {
                                        Circle()
                                            .fill(Color.orange.opacity(0.75))
                                            .frame(width: 4, height: 4)
                                            .padding(.top, 5.5)
                                        Text(line)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.primary.opacity(0.88))
                                            .lineSpacing(2.5)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                        }

                        ForEach(Array(slide.tables.enumerated()), id: \.offset) { _, tbl in
                            if let headers = tbl.first {
                                embeddedGridTable(headers: headers, rows: Array(tbl.dropFirst()), accent: .orange)
                                    .frame(maxHeight: 110)
                            }
                        }

                        if let notes = slide.notes, !notes.isEmpty {
                            HStack(alignment: .top, spacing: 5) {
                                Image(systemName: "note.text")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 1.5)
                                Text(notes)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(isDark ? 0.06 : 0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        Color.primary.opacity(isDark ? 0.065 : 0.035),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(isDark ? 0.10 : 0.07), lineWidth: 0.5)
                    }
                }
            }
        }
    }
}
