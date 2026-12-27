// GPL-3.0 · BpxSheetBlocks.BpxFormBlock
import SwiftUI

struct BpxSheetForm:View {
    typealias Form = BpxSheetFormPolicy
    // Only an unchanged schema on the same page may retain a draft after
    // a failed/cancelled callback. Never transfer it to another installation.
    struct Identity:Hashable {
        let owner:UUID
        let depth,block:Int
        let action:String?
        let fields:[Form.Field]
    }
    let form:Form
    let enabled:Bool
    let submit:(String,String) -> Void
    @State private var values:[String:String]
    @State private var problem:String?
    @FocusState private var focused:String?
    @Environment(\.dynamicTypeSize) private var typeSize

    init(form:Form,enabled:Bool,submit:@escaping (String,String) -> Void) {
        self.form = form
        self.enabled = enabled
        self.submit = submit
        _values = State(initialValue:form.initial)
    }
    private func binding(_ field:Form.Field) -> Binding<String> {
        Binding(get:{ values[field.key] ?? field.initial },set:{ value in
            values[field.key] = value
            problem = nil
        })
    }
    private func send() {
        guard enabled,let action = form.callbackAction else { return }
        do {
            let payload = try form.payload(values)
            focused = nil
            problem = nil
            submit(action,payload)
        } catch let issue as Form.Issue {
            problem = issue.errorDescription
            if case let .missing(field) = issue,field.kind == .text || field.kind == .textarea { focused = field.key }
        } catch { problem = "表单内容无法编码，请修改后重试。" }
    }
    @ViewBuilder private func field(_ field:Form.Field) -> some View {
        let value = binding(field)
        let title = field.label + (field.required ? " *" : "")
        switch field.kind {
        case .toggle:
            Toggle(isOn:Binding(get:{ value.wrappedValue.lowercased() == "true" },
                                set:{ value.wrappedValue = $0 ? "true" : "false" })) {
                Text(verbatim:title)
            }
        case .select:
            VStack(alignment:.leading,spacing:6) {
                Text(verbatim:title).font(.subheadline.weight(.medium))
                let width:CGFloat = typeSize.isAccessibilitySize ? 220 : 112
                LazyVGrid(columns:[GridItem(.adaptive(minimum:width),spacing:8)],alignment:.leading,spacing:6) {
                    ForEach(field.options) { option in
                        let selected = value.wrappedValue == option.value
                        Button {
                            focused = nil
                            value.wrappedValue = option.value
                        } label: {
                            HStack(spacing:5) {
                                if selected { Image(systemName:"checkmark").accessibilityHidden(true) }
                                Text(verbatim:option.label).multilineTextAlignment(.leading)
                            }.frame(maxWidth:.infinity,minHeight:32)
                        }
                        .buttonStyle(.bordered)
                        .tint(selected ? Color.accentColor : Color.secondary)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        case .text,.textarea:
            VStack(alignment:.leading,spacing:6) {
                Text(verbatim:title).font(.subheadline.weight(.medium))
                let multi = field.kind == .textarea
                TextField("",text:value,prompt:Text(verbatim:field.placeholder),axis:multi ? .vertical : .horizontal)
                    .lineLimit(multi ? 3...8 : 1...1)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused,equals:field.key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .privacySensitive()
                    .accessibilityLabel(Text(verbatim:title))
            }
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            ForEach(form.fields) { item in field(item) }
            if let problem {
                Text(verbatim:problem).font(.footnote).foregroundStyle(.red)
                    .accessibilityIdentifier("bpx-form-error")
            }
            if form.callbackAction != nil {
                Text("提交后，当前本机扩展会收到表单内容。请勿填写密码或验证码。")
                    .font(.caption).foregroundStyle(.secondary)
                Button(action:send) {
                    Text(verbatim:form.submitLabel).frame(maxWidth:.infinity,minHeight:32)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!enabled)
                .accessibilityIdentifier("bpx-form-submit")
            }
        }.padding(.vertical,6)
    }
}
