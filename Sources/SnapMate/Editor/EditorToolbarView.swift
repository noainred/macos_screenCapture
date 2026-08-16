import SwiftUI
import AppKit

/// 편집기 상단 툴바 (NSHostingView 로 얹음)
struct EditorToolbarView: View {
    @ObservedObject var state: EditorState

    private let lineWidths: [CGFloat] = [2, 4, 6, 8]

    var body: some View {
        HStack(spacing: 5) {
            // 도구 버튼
            ForEach(EditorTool.allCases) { tool in
                toolButton(tool)
            }

            Divider().frame(height: 20)

            // 색상
            ColorPicker("색상", selection: colorBinding, supportsOpacity: false)
                .labelsHidden()
                .frame(width: 34)
                .help("색상")

            // 선 굵기
            Picker("선 굵기", selection: $state.lineWidth) {
                ForEach(lineWidths, id: \.self) { width in
                    Text("\(Int(width)) pt").tag(width)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(width: 66)
            .help("선 굵기")

            Divider().frame(height: 20)

            // 실행 취소 / 다시 실행 (편집 중 텍스트 확정을 위해 컨트롤러 경유)
            Button {
                if let action = state.undoAction { action() } else { state.undo() }
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .disabled(!state.canUndo)
            .help("실행 취소 (⌘Z)")

            Button {
                if let action = state.redoAction { action() } else { state.redo() }
            } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            .disabled(!state.canRedo)
            .help("다시 실행 (⇧⌘Z)")

            Divider().frame(height: 20)

            // OCR / 화면 고정
            Button { state.ocrAction?() } label: {
                Image(systemName: "text.viewfinder")
            }
            .help("텍스트 인식 (OCR) — 결과를 창으로 표시")

            Button { state.pinAction?() } label: {
                Image(systemName: "pin")
            }
            .help("화면에 고정 — 항상 위에 떠 있는 창으로")

            Spacer(minLength: 8)

            // 복사 / 저장
            Button { state.copyAction?() } label: {
                Label("복사", systemImage: "doc.on.clipboard")
            }
            .buttonStyle(.borderedProminent)
            .help("수정한 이미지를 클립보드에 복사 (⌘C)")

            Button { state.saveAction?() } label: {
                Label("저장", systemImage: "square.and.arrow.down")
            }
            .help("저장 (⌘S)")

            Button { state.saveAsAction?() } label: {
                Label("다른 이름으로", systemImage: "square.and.arrow.down.on.square")
            }
            .help("다른 이름으로 저장 (⇧⌘S)")

            // 버전 표시
            Text(AppInfo.shortVersion)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.leading, 2)
                .help("\(AppInfo.name) \(AppInfo.displayVersion)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toolButton(_ tool: EditorTool) -> some View {
        Button {
            state.tool = tool
        } label: {
            Image(systemName: tool.symbolName)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(state.tool == tool
                      ? Color.accentColor.opacity(0.28)
                      : Color.clear)
        )
        .help(tool.tooltip)
    }

    private var colorBinding: Binding<Color> {
        Binding(
            get: { Color(nsColor: state.color) },
            set: { state.color = NSColor($0) }
        )
    }
}
