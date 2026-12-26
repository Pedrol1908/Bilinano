// GPL-3.0 · OnDeviceFrameOcrEngine and VideoFrameOcrSheet.
import SwiftUI
import Vision
import UIKit

private enum PlayerFrameRecognition {
    // Only pass the immutable authorized frame to the worker. Do not store
    // the screenshot or send text or diagnostic messages off this device.
    static func read(_ image:CGImage) async throws -> [FrameOCRPolicy.Block] {
        let task = Task.detached(priority:.userInitiated) {
            try Task.checkCancellation()
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            let supported = try request.supportedRecognitionLanguages()
            let preferred = ["zh-Hans","zh-Hant","en-US"].filter { supported.contains($0) }
            if !preferred.isEmpty { request.recognitionLanguages = preferred }
            request.automaticallyDetectsLanguage = true
            let handler = VNImageRequestHandler(cgImage:image,options:[:])
            try Task.checkCancellation()
            try handler.perform([request])
            try Task.checkCancellation()
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return FrameOCRPolicy.normalize(lines)
        }
        return try await withTaskCancellationHandler(operation:{ try await task.value },
                                                     onCancel:{ task.cancel() })
    }
}

struct PlayerFrameOCRView:View {
    let capture:PlayerFramePreview
    let valid:() -> Bool
    let addNote:(String,String) -> Void
    @State private var ticket = UUID()
    @State private var busy = true
    @State private var blocks:[FrameOCRPolicy.Block] = []
    @State private var selected = Set<Int>()
    @State private var error:String?
    @State private var copied = false
    private var text:String { FrameOCRPolicy.join(blocks,selected:selected) }

    @MainActor private func recognize(_ id:UUID) async {
        guard valid(),id == ticket else { return }
        blocks = []
        selected = []
        error = nil
        copied = false
        busy = true
        defer { if !Task.isCancelled,id == ticket { busy = false } }
        guard let image = capture.image.cgImage else { error = "无法读取当前截图。"; return }
        do {
            let result = try await PlayerFrameRecognition.read(image)
            guard !Task.isCancelled,id == ticket,valid() else { return }
            blocks = result
            selected = Set(result.map(\.id))
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled,id == ticket,valid() else { return }
            self.error = FrameOCRPolicy.failure(error.localizedDescription)
        }
    }

    var body:some View {
        List {
            Section {
                Image(uiImage:capture.image).resizable().scaledToFit()
                    .frame(maxWidth:.infinity,maxHeight:220).accessibilityLabel("当前截帧")
            } header: { Text("\(Format.clock(capture.second)) · 仅在本机识别") }
            if busy {
                ProgressView("正在识别文字…")
            } else if blocks.isEmpty {
                Text(verbatim:error ?? "未发现可识别文字。")
                Button("重新识别") { if valid() { ticket = UUID() } }
            } else {
                Section {
                    Button(selected.count == blocks.count ? "取消全选" : "全选") {
                        selected = selected.count == blocks.count ? [] : Set(blocks.map(\.id))
                        copied = false
                    }
                    ForEach(blocks) { block in
                        Button {
                            if !selected.insert(block.id).inserted { selected.remove(block.id) }
                            copied = false
                        } label: {
                            HStack(alignment:.firstTextBaseline) {
                                Image(systemName:selected.contains(block.id) ? "checkmark.circle.fill" : "circle")
                                Text(verbatim:block.text).foregroundStyle(.primary).multilineTextAlignment(.leading)
                            }
                        }.accessibilityValue(selected.contains(block.id) ? "已选" : "未选")
                    }
                } header: { Text("已选 \(selected.count) / \(blocks.count)") }
            }
        }
        .safeAreaInset(edge:.bottom) {
            if !blocks.isEmpty {
                HStack {
                    Button(copied ? "已复制" : "复制所选") {
                        guard valid(),!text.isEmpty else { return }
                        UIPasteboard.general.setItems([["public.utf8-plain-text":text]],options:[.localOnly:true])
                        copied = true
                    }.buttonStyle(.bordered)
                    Button("添加到笔记") {
                        guard valid(),!text.isEmpty else { return }
                        addNote(text,"")
                    }.buttonStyle(.borderedProminent)
                }.disabled(selected.isEmpty || !valid()).padding()
                    .frame(maxWidth:.infinity).background(.bar)
            }
        }
        .navigationTitle("画面识字").navigationBarTitleDisplayMode(.inline)
        .task(id:ticket) { await recognize(ticket) }
    }
}
