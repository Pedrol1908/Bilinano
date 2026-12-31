// GPL-3.0 · DanmakuColorOptions and DanmakuSendDialog.
import SwiftUI

struct DanmakuColorView:View {
    typealias Palette = DanmakuColorPolicy
    @Binding var selection:Int
    let vip:Bool
    @State private var editing = false
    private var options:[Palette.Option] {
        var items = Palette.colors
        if vip { items.insert(.init(Palette.gradientOption,"大会员渐变"),at:0) }
        if selection >= 0,!items.contains(where:{ $0.id == selection }) {
            items.insert(.init(selection,CaptionPalette.hex(selection)),at:0)
        }
        return items
    }
    var body:some View {
        VStack(alignment:.leading,spacing:4) {
            HStack {
                Text("颜色")
                Spacer()
                Text(options.first(where:{ $0.id == selection })?.label ?? "请重新选择")
                    .foregroundStyle(.secondary)
                Button("自定义") { editing = true }.buttonStyle(.borderless)
            }
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:4) {
                    ForEach(options) { option in
                        Button { selection = option.id } label: {
                            ZStack {
                                if option.id == Palette.gradientOption {
                                    Circle().fill(LinearGradient(colors:Palette.stops.map { Color(pai:$0 & 0xFFFFFF) },
                                        startPoint:.leading,endPoint:.trailing))
                                } else {
                                    Circle().fill(Color(pai:option.id))
                                }
                                Circle().stroke(.secondary.opacity(0.45),lineWidth:1)
                                if selection == option.id {
                                    Circle().stroke(Color.accentColor,lineWidth:2.5).padding(-4)
                                    Image(systemName:"checkmark.circle.fill").foregroundStyle(.white,.black)
                                }
                            }.frame(width:28,height:28).frame(width:44,height:44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel(option.label)
                        .accessibilityAddTraits(selection == option.id ? .isSelected : [])
                    }
                }
            }
        }
        .sheet(isPresented:$editing) { DanmakuCustomColor(selection:$selection) }
    }
}

private struct DanmakuCustomColor:View {
    @Binding var selection:Int
    @Environment(\.dismiss) private var close
    @State private var hex:String
    @State private var pending:Int
    init(selection:Binding<Int>) {
        _selection = selection
        let rgb = selection.wrappedValue & 0xFFFFFF
        _hex = State(initialValue:CaptionPalette.hex(rgb))
        _pending = State(initialValue:rgb)
    }
    private var value:Int? { DanmakuColorPolicy.parse(hex) }
    private func pick(_ color:Color) {
        var r:CGFloat = 0,g:CGFloat = 0,b:CGFloat = 0,a:CGFloat = 0
        guard UIColor(color).getRed(&r,green:&g,blue:&b,alpha:&a) else { return }
        func byte(_ c:CGFloat) -> Int { Int((min(1,max(0,c))*255).rounded()) }
        pending = (byte(r)<<16) | (byte(g)<<8) | byte(b)
        hex = CaptionPalette.hex(pending)
    }
    var body:some View {
        NavigationStack {
            Form {
                ColorPicker("颜色",selection:Binding(get:{ Color(pai:pending) },set:pick),supportsOpacity:false)
                TextField("#FFFFFF",text:$hex).textInputAutocapitalization(.characters)
                    .autocorrectionDisabled().accessibilityLabel("十六进制颜色")
                    .onChange(of:hex) { if let value { pending = value } }
                if value == nil { Text("请输入六位十六进制颜色，例如 #FF7204").foregroundStyle(.red) }
            }
            .navigationTitle("自定义弹幕颜色").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { close() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("确认") { if let value { selection = value; close() } }.disabled(value == nil)
                }
            }
        }.presentationDetents([.medium,.large])
    }
}
