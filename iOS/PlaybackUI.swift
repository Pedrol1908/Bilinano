// GPL-3.0 · SwiftUI adaptation of VideoDetailScreen, VideoPlayer UI and ListenVideoScreen.
import SwiftUI
import AVKit
import UIKit.UIGestureRecognizerSubclass
import CoreMotion

import Photos

// ShareRichTextTools, DynamicEmoteCatalog and ChatEmotePanel. Keep UIDs
// and topic IDs with their labels, even when filtering the visible results.
struct VideoDynamicPicker:View {
    enum Kind:String,Identifiable {
        case mention,topic,emoji
        var id:String { rawValue }
        var title:String {
            switch self {
            case .mention: return "提及用户"
            case .topic: return "选择话题"
            case .emoji: return "选择表情"
            }
        }
    }
    let kind:Kind
    let scope:HistoryScope
    let valid:()->Bool
    let choose:(String,Int) -> Void
    private let commitMentions:(([CommentMentionPolicy.User])->Bool)?
    init(kind:Kind,scope:HistoryScope,valid:@escaping ()->Bool,seed:String = "",
         commitMentions:(([CommentMentionPolicy.User])->Bool)? = nil,choose:@escaping (String,Int)->Void) {
        self.kind = kind
        self.scope = scope
        self.valid = valid
        self.choose = choose
        self.commitMentions = commitMentions
        _query = State(initialValue:seed)
    }
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @State private var query = ""
    @State private var retry = 0
    @State private var loaded:Search?
    @State private var failed = false
    @State private var rows:[Row] = []
    @State private var selected:[Row] = []
    @State private var warning = ""
    @State private var packages:[Pack] = []
    @State private var selectedPackage:Int?
    @State private var foreground = false
    @State private var closed = false

    private struct Search:Equatable {
        let kind:Kind
        let word:String
        let retry:Int
    }
    private struct Row:Identifiable {
        let id:Int
        let name,detail:String
        let image:URL?
    }
    private struct Emote:Identifiable {
        let id:String
        let image:URL?
    }
    private struct Pack:Identifiable {
        let id:Int
        let name:String
        let emotes:[Emote]
    }
    // CommentMediaPolicy's three built-in codes also work without images.
    private static let common = Pack(id:-1,name:"常用",emotes:
        ["[doge]","[笑哭]","[妙啊]"].map { Emote(id:$0,image:nil) })
    private var search:Search { Search(kind:kind,word:query.trimmed,retry:retry) }
    private var current:Bool {
        scope.primary > 0 && !privateMode && !library.privacy.locked && !library.showLogin &&
            scope.accepts(library.historyScope,loggedIn:library.account?.id) && valid()
    }
    private var active:Bool { foreground && !closed && current }
    private var pack:Pack {
        packages.first(where:{ $0.id == selectedPackage }) ?? packages.first ?? Self.common
    }

    var body:some View {
        NavigationStack {
            Group {
                if active {
                    if kind == .emoji { emojiGrid }
                    else { results }
                } else { ProgressView() }
            }
            .navigationTitle(kind.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { close() } }
                if kind == .mention {
                    ToolbarItem(placement:.confirmationAction) {
                        Button("插入（\(selected.count)）") {
                            guard active,!selected.isEmpty else { return }
                            if let commitMentions {
                                guard commitMentions(selected.map { .init(name:$0.name,uid:$0.id) }) else {
                                    warning = "无法插入，请确认草稿未变化、用户名有效且总长度不超过 1000。"
                                    return
                                }
                            } else {
                                for user in selected where active { choose(user.name,user.id) }
                            }
                            close()
                        }.disabled(!active || selected.isEmpty).accessibilityIdentifier("video.dynamic.mention.insert")
                    }
                }
            }
        }
        .onChange(of:phase,initial:true) { _,value in
            foreground = value == .active
            if value == .background { close() }
        }
        .onChange(of:current,initial:true) { _,value in if !value { close() } }
        .task(id:active ? search : nil) {
            guard active,loaded != search else { return }
            await load(search)
        }
    }
    private func close() {
        guard !closed else { return }
        closed = true
        dismiss()
    }
    private var retryButton:some View {
        Button("重新加载",systemImage:"arrow.clockwise") { retry += 1 }
            .accessibilityIdentifier("video.dynamic.picker.retry")
    }
    private var results:some View {
        List {
            if !selected.isEmpty {
                Section("已选择") {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(selected) { user in
                                Button(user.name,systemImage:"xmark.circle.fill") {
                                    selected.removeAll { $0.id == user.id }
                                    warning = ""
                                }.buttonStyle(.bordered).accessibilityLabel("移除 \(user.name)")
                            }
                        }
                    }
                }
            }
            if !warning.isEmpty { Text(warning).font(.footnote).foregroundStyle(.secondary) }
            if loaded != search { ProgressView("正在搜索…") }
            else if failed {
                Text("搜索失败，请检查网络后重试。")
                retryButton
            } else if rows.isEmpty {
                Text("没有匹配的结果").foregroundStyle(.secondary)
            } else {
                ForEach(rows) { row in
                    let picked = selected.contains { $0.id == row.id }
                    Button { select(row) } label: {
                        HStack(spacing:12) {
                            if kind == .mention {
                                Thumbnail(url:row.image,fallback:"person.crop.circle").clipShape(Circle())
                            }
                            VStack(alignment:.leading,spacing:4) {
                                Text(verbatim:row.name).foregroundStyle(.primary).lineLimit(2)
                                if !row.detail.isEmpty {
                                    Text(verbatim:row.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                            Spacer()
                            if kind == .mention {
                                Image(systemName:picked ? "checkmark.circle.fill" : "circle").accessibilityHidden(true)
                            }
                        }.contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(picked ? .isSelected : [])
                    .accessibilityIdentifier("video.dynamic.\(kind.rawValue).\(row.id)")
                }
            }
        }.listStyle(.plain)
        .searchable(text:$query,placement:.navigationBarDrawer(displayMode:.always),
                    prompt:kind == .mention ? "搜索用户" : "搜索话题")
    }
    private func select(_ row:Row) {
        guard active,loaded == search,rows.contains(where:{ $0.id == row.id && $0.name == row.name }) else { return }
        if kind == .topic {
            choose(row.name,row.id)
            close()
            return
        }
        warning = ""
        if selected.contains(where:{ $0.id == row.id }) {
            selected.removeAll { $0.id == row.id }
        } else if selected.contains(where:{ $0.name == row.name }) {
            warning = "已选同名用户，请根据 UID 确认后只保留一位。"
        } else { selected.append(row) }
    }
    private var emojiGrid:some View {
        let showing = pack
        return ScrollView {
            VStack(alignment:.leading,spacing:12) {
                if loaded != search { ProgressView("正在加载表情…") }
                else if failed {
                    Text("部分表情未能加载，仍可使用当前表情。").font(.footnote).foregroundStyle(.secondary)
                    retryButton
                }
                if packages.count > 1 {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(packages) { item in
                                Button(item.name) { selectedPackage = item.id }.buttonStyle(.bordered)
                                    .tint(item.id == showing.id ? Color.accentColor : Color.secondary)
                                    .accessibilityAddTraits(item.id == showing.id ? .isSelected : [])
                            }
                        }
                    }
                }
                LazyVGrid(columns:[GridItem(.adaptive(minimum:76),spacing:8)],spacing:12) {
                    ForEach(showing.emotes) { item in
                        Button {
                            guard active,showing.id == pack.id,pack.emotes.contains(where:{ $0.id == item.id }) else { return }
                            choose(item.id,0)
                            close()
                        } label: {
                            VStack(spacing:4) {
                                if item.image != nil { Thumbnail(url:item.image,fallback:"face.smiling") }
                                Text(verbatim:item.id).font(.footnote).lineLimit(2)
                            }.frame(maxWidth:.infinity,minHeight:48).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(item.id)
                    }
                }
            }.padding()
        }.accessibilityIdentifier("video.dynamic.emoji")
    }
    private struct Thumbnail:View {
        let url:URL?
        let fallback:String
        @State private var result:(URL,UIImage)?
        var body:some View {
            Group {
                if let result,result.0 == url { Image(uiImage:result.1).resizable().scaledToFit() }
                else { Image(systemName:fallback).font(.title2).foregroundStyle(.secondary) }
            }.frame(width:42,height:42).accessibilityHidden(true)
            .task(id:url) {
                guard let url,let image = await CardImages.shared.image(url,pixels:160,creator:true),
                      !Task.isCancelled else { return }
                result = (url,image)
            }
        }
    }
    private static func clean(_ value:String) -> String? {
        let name = value.trimmed
        guard !name.isEmpty,name.utf16.count <= 256,
              !name.unicodeScalars.contains(where:{ $0.properties.isBidiControl ||
                  $0.properties.generalCategory == .control || CharacterSet.newlines.contains($0) }) else { return nil }
        return name
    }
    private func load(_ input:Search) async {
        failed = false
        rows = []
        loaded = nil
        if input.kind == .emoji { await loadEmotes(input); return }
        do {
            try await Task.sleep(for:.milliseconds(250))
            guard active,input == search,!Task.isCancelled else { return }
            guard input.word.utf16.count <= 256 else { loaded = input; return }
            var entries:[Wire] = []
            if input.kind == .mention {
                let params:[String:String] = input.word.isEmpty ? [:] : ["keyword":input.word]
                let data = try await Service.shared.scopedRequest(.searchMentionUsers,params,scope:scope)
                for group in data["groups"].list.prefix(50) {
                    entries.append(contentsOf:group["items"].list.prefix(100))
                }
            } else {
                var params = ["page_size":"20","page_num":"1","web_location":"333.1365"]
                if !input.word.isEmpty { params["keywords"] = input.word }
                let data = try await Service.shared.scopedRequest(.searchDynamicPublishTopics,params,scope:scope)
                entries = data["topic_items"].list
            }
            guard active,input == search,!Task.isCancelled else { return }
            var seen = Set<Int>()
            let member = input.kind == .mention
            rows = entries.prefix(500).compactMap { entry -> Row? in
                guard let id = entry[member ? "uid" : "id"].actionCount.intValue,id > 0,
                      let name = Self.clean(entry["name"].text),seen.insert(id).inserted else { return nil }
                let detail = member ? "UID \(id)" : entry.first("stat_desc","description").plain
                let image = member ? CreatorAppearance.image(entry["face"].text) : nil
                return Row(id:id,name:name,detail:detail,image:image)
            }
        } catch {
            guard active,input == search,!Task.isCancelled else { return }
            failed = true
        }
        loaded = input
    }
    private func loadEmotes(_ input:Search) async {
        var found:[Pack] = []
        var seen = Set<Int>()
        var partial = false
        for business in ["dynamic","reply"] {
            guard active,input == search,!Task.isCancelled else { return }
            do {
                let data = try await Service.shared.scopedRequest(.getEmotes,["business":business],scope:scope)
                guard active,input == search,!Task.isCancelled else { return }
                let rows = data["packages"].isList ? data["packages"].list : data["all_packages"].list
                for row in rows.prefix(120) {
                    guard let id = row["id"].actionCount.intValue,!seen.contains(id) else { continue }
                    var codes = Set<String>()
                    let items = row["emote"].list.prefix(300).compactMap { entry -> Emote? in
                        guard let text = Self.clean(entry["text"].text),!text.contains("://"),
                              codes.insert(text).inserted else { return nil }
                        return Emote(id:text,image:CreatorAppearance.image(entry["url"].text))
                    }
                    guard !items.isEmpty else { continue }
                    seen.insert(id)
                    found.append(Pack(id:id,name:Self.clean(row["text"].text) ?? "表情 \(id)",emotes:items))
                }
            } catch { partial = true }
        }
        guard active,input == search,!Task.isCancelled else { return }
        packages = found
        failed = partial || packages.isEmpty
        loaded = input
    }
}

struct FullscreenTool:Identifiable {
    let id = UUID()
    let action:FullscreenMenu.Item
    let key:String
    let account:UUID
    let cover:URL?
    let clip:Transport.ClipSession?
    var native:FullscreenMenu.Visit? = nil
    @MainActor func current(_ engine:Transport,_ library:Library) -> Bool {
        if let native {
            guard engine.nativeToolOwner === library,engine.nativeToolVisit == native else { return false }
        }
        guard let source = engine.source,source.key == key,library.historyScope.session == account,
              library.activeVideo === engine,engine.inFullScreen,!library.privacy.locked,
              !engine.inPictureInPicture,!engine.controlsLocked,engine.storyPrompt == nil else { return false }
        if action == .clip { return clip != nil && clip == engine.clipSession }
        guard FullscreenMenu.supported(source,ready:engine.ready,offline:engine.offline,pool:engine.poolAvailable).contains(action)
        else { return false }
        return action != .cover || (cover != nil && cover == CreatorAppearance.image(source.cover))
    }
}

// VideoShareSheet. Freeze the part and progress at presentation. No files,
// cookies, playback URLs or account state are handed off to share extensions.
// ContentDynamicShareSheet. A post and the optional video comment have
// separate receipts. A failed comment cannot reopen the dynamic submission.
private struct VideoDynamicComposer:View {
    let draft:VideoShareDraft
    let target:VideoDynamicShare.Target
    let valid:()->Bool
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privacyMode = false
    @State private var text = ""
    @State private var mentions:[String:Int] = [:]
    @State private var topic:DynamicEditTopic?
    @State private var alsoComment = false
    @State private var sheet:VideoDynamicPicker.Kind?
    @State private var confirm = false
    @State private var note = ""
    @State private var delivery = VideoDynamicShare()
    @State private var submission:Task<Void,Never>?
    @FocusState private var editing:Bool

    private var current:Bool {
        valid() && !privacyMode && !library.privacy.locked && !library.showLogin &&
        target.scope.accepts(library.historyScope,loggedIn:library.account?.id) &&
        target.key == draft.key && target.bv == draft.bv
    }
    private var canEdit:Bool { current && !delivery.locked && phase == .active }
    private var sendsComment:Bool { alsoComment && !text.trimmed.isEmpty }
    private var canSend:Bool {
        current && phase == .active && sheet == nil && !delivery.busy &&
            (delivery.canRetryComment || (!delivery.locked && text.utf16.count <= VideoDynamicShare.limit))
    }
    private var sendTitle:String {
        if delivery.canRetryComment { return "只重试评论" }
        return sendsComment ? "发布动态并评论" : "发布动态"
    }
    private var outcome:String {
        switch delivery.result {
        case .done: return sendsComment ? "动态与视频评论均已发布" : "动态已发布"
        case .retryComment: return "动态已发布，评论未成功。可以只重试评论。"
        case .failed: return "未能发布动态，请检查账号和内容后重试。"
        case .uncertain: return "未收到明确的动态回执，请先到个人空间确认，避免重复发布。"
        case .commentUncertain: return "动态已发布。评论结果未知，请先到视频评论区确认。"
        case .stale: return "登录或提交状态已变化，请检查个人空间和评论区。"
        case nil: return ""
        }
    }
    private func insert(_ kind:VideoDynamicPicker.Kind,name:String,id:Int) {
        guard canEdit,!name.isEmpty,!name.utf8.contains(0) else { return }
        var prefix = text
        let addition:String
        switch kind {
        case .emoji: addition = name
        case .mention:
            guard id > 0 else { return }
            if let previous = mentions[name],previous != id {
                note = "存在同名用户，请先移除原来的提及。"
                return
            }
            addition = "@" + name + " "
        case .topic:
            guard id > 0 else { return }
            if let previous = topic {
                prefix = prefix.replacingOccurrences(of:"#" + previous.name + "#",with:"")
            }
            addition = "#" + name + "# "
        }
        if !prefix.isEmpty,prefix.last?.isWhitespace == false,kind != .emoji { prefix += " " }
        let candidate = prefix + addition
        guard candidate.utf16.count <= VideoDynamicShare.limit else { note = "剩余字数不足"; return }
        if kind == .mention { mentions[name] = id }
        if kind == .topic { topic = DynamicEditTopic(id:id,name:name) }
        text = candidate
        note = ""
    }
    private func submit() {
        guard canSend else { return }
        guard let token = delivery.begin(target:target,text:text,alsoComment:sendsComment,mentions:mentions,topic:topic)
        else { note = "请检查动态内容和当前视频"; return }
        note = ""
        submission = Task { @MainActor in
            guard !Task.isCancelled,current,phase == .active else {
                delivery.finish(token,.stale)
                return
            }
            let result = await Service.shared.shareVideoDynamic(token)
            guard !Task.isCancelled,current else { delivery.finish(token,.stale); return }
            delivery.finish(token,result)
            submission = nil
        }
    }
    private var editor:some View {
        Section {
            TextField("说说你想分享的内容",text:$text,axis:.vertical)
                .lineLimit(4...12).focused($editing).accessibilityIdentifier("pai-dynamic-text")
                .onChange(of:text) { _,next in
                    let capped = VideoDynamicShare.fit(next)
                    if capped != next { text = capped }
                    if let topic,!capped.contains("#" + topic.name + "#") { self.topic = nil }
                    mentions = mentions.filter { capped.contains("@" + $0.key) }
                    note = capped == next ? "" : "已达到字数上限"
                }
            HStack(spacing:14) {
                ForEach([VideoDynamicPicker.Kind.mention,.topic,.emoji]) { kind in
                    Button {
                        guard canEdit else { return }
                        editing = false
                        sheet = kind
                    } label: {
                        Image(systemName:kind == .mention ? "at" : kind == .topic ? "number" : "face.smiling")
                            .frame(minWidth:42,minHeight:44)
                    }.accessibilityLabel(Text(kind.title))
                }
                Spacer()
                Text("\(text.utf16.count)/\(VideoDynamicShare.limit)").font(.caption.monospacedDigit())
            }.buttonStyle(.borderless)
            Toggle("同时评论原视频",isOn:$alsoComment).disabled(text.trimmed.isEmpty)
        } footer: {
            Text("转发的是原视频。分 P 和当前时间不会自动写入动态。留空时使用默认分享文案，且不发布评论。")
        }.disabled(!canEdit)
    }
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    Text(draft.title).font(.headline).lineLimit(3)
                    Text(draft.bv).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                editor
                Section {
                    if !note.isEmpty { Text(note).font(.footnote) }
                    if delivery.busy { ProgressView("正在提交…") }
                    else if !outcome.isEmpty { Text(outcome).accessibilityIdentifier("pai-dynamic-outcome") }
                    if !delivery.locked || delivery.canRetryComment {
                        Button(sendTitle) {
                            guard canSend else { return }
                            editing = false
                            confirm = true
                        }.disabled(!canSend).accessibilityIdentifier("pai-dynamic-submit")
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("分享到动态").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(delivery.published ? "完成" : "关闭") { dismiss() }.disabled(delivery.busy) }
            .confirmationDialog(sendTitle + "？",isPresented:$confirm,titleVisibility:.visible) {
                Button(sendTitle) { submit() }
                Button("取消",role:.cancel) {}
            } message: {
                Text(delivery.canRetryComment ? "将补发原评论，不会再次发布动态。" :
                     sendsComment ? "内容会发布到你的动态，并在原视频下公开评论。" : "内容会发布到你的动态。")
            }
        }
        .interactiveDismissDisabled(delivery.busy)
        .sheet(item:$sheet) { kind in
            VideoDynamicPicker(kind:kind,scope:target.scope,valid:{ current && !delivery.locked }) { name,id in
                insert(kind,name:name,id:id)
            }
        }
        .onChange(of:current,initial:true) { _,allowed in
            if !allowed { confirm = false; sheet = nil; submission?.cancel(); dismiss() }
        }
        .onChange(of:phase) { _,next in if next != .active { confirm = false } }
        .onDisappear { if sheet == nil { submission?.cancel() } }
    }
}

// ContentMessageShareSheet. Show the actual people before the first send.
// Do not treat a selected contact or a dispatched request as a receipt.
private struct VideoRecipientSheet:View {
    let draft:VideoShareDraft
    let target:VideoMessageShare.Target
    let valid:()->Bool
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @State private var state = VideoMessageShare()
    @State private var search = ""
    @State private var note = ""
    @State private var nextPage = 1
    @State private var more = true
    @State private var problem = ""
    @State private var request:Lookup?
    @State private var started = false
    @State private var confirmation:Confirmation?
    @State private var sending:Task<Void,Never>?

    private enum Lookup:Equatable {
        case suggested,page(Int),person(Int)
    }
    private struct Confirmation:Identifiable {
        let id = UUID()
        let ids:Set<Int>
        let note:String
        let retry:Bool
    }
    private var validSession:Bool {
        valid() && !privateMode && !library.privacy.locked && !library.showLogin &&
            target.scope.accepts(library.historyScope,loggedIn:library.account?.id) &&
            target.key == draft.key && target.bv == draft.bv
    }
    private var active:Bool { validSession && phase == .active }
    private var editable:Bool { active && !state.locked && confirmation == nil }
    private var chosen:[VideoMessageShare.Recipient] { state.contacts.filter { state.selected.contains($0.id) } }
    private var rows:[VideoMessageShare.Recipient] {
        state.locked ? state.contacts.filter { !state.status($0.id).isEmpty } : state.visible(search)
    }
    private func load(_ lookup:Lookup) async {
        guard editable,request == lookup,!Task.isCancelled else { return }
        defer { if request == lookup { request = nil } }
        problem = ""
        do {
            switch lookup {
            case .suggested:
                let people = try await Service.shared.videoShareRecipients(scope:target.scope)
                guard editable,!Task.isCancelled,request == lookup else { return }
                state.merge(people,scope:target.scope)
            case .page(let page):
                let batch = try await Service.shared.videoShareFollowing(page:page,scope:target.scope)
                guard editable,!Task.isCancelled,request == lookup,page == nextPage else { return }
                state.merge(batch.items,scope:target.scope)
                nextPage += 1
                more = batch.more
            case .person(let id):
                let person = try await Service.shared.videoShareRecipient(uid:id,scope:target.scope)
                guard editable,!Task.isCancelled,request == lookup,person.id == id,
                      VideoMessageShare.manualUID(search,scope:target.scope) == id else { return }
                if state.add(person,scope:target.scope) { search = "" }
            }
        } catch {
            guard editable,!Task.isCancelled,request == lookup else { return }
            if (error as? Failure)?.code == -101 { problem = "登录信息已失效，请重新登录。" }
            else if case .person = lookup { problem = "未能确认这位用户，请检查 UID 后重试。" }
            else { problem = "未能加载联系人，可以重新查询或按 UID 添加。" }
        }
    }
    private func begin(_ snapshot:Confirmation) {
        guard active,!Task.isCancelled,request == nil,snapshot.ids == state.selected,
              snapshot.note == note,snapshot.retry == state.locked,
              state.begin(target:target,note:snapshot.note) else { return }
        problem = ""
        sending = Task { @MainActor in
            defer { sending = nil }
            while !Task.isCancelled,active,let token = state.next(scope:library.historyScope) {
                let response:VideoMessageShare.Result
                if token.noteOnly { response = await Service.shared.sendVideoNote(token) }
                else { response = await Service.shared.sendVideoCard(token) }
                guard !Task.isCancelled,validSession else { state.cancel(); return }
                guard state.finish(token,response,scope:library.historyScope) else { state.cancel(); return }
            }
            if state.busy { state.cancel() }
        }
    }
    @ViewBuilder private var pick:some View {
        Section {
            TextField("搜索昵称或输入 UID",text:$search)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .accessibilityIdentifier("pai-video-recipient-query")
                .onChange(of:search) { _,next in
                    if next.count > 128 { search = String(next.prefix(128)) }
                    if case .person = request { request = nil }
                }
            if let id = VideoMessageShare.manualUID(search,scope:target.scope) {
                Button("查询并添加 UID \(id)") { if editable { request = .person(id) } }
                    .disabled(request != nil || state.selected.contains(id))
            }
            if !chosen.isEmpty {
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack {
                        ForEach(chosen) { person in
                            Button {
                                if editable { state.toggle(person,scope:target.scope) }
                            } label: {
                                Label(person.name,systemImage:"xmark.circle.fill").lineLimit(1)
                            }.buttonStyle(.bordered).accessibilityLabel("移除 \(person.name)，UID \(person.id)")
                        }
                    }
                }
            }
        } header: { Text("已选 \(state.selected.count) 人") }
        .disabled(!editable)
    }
    private func personRow(_ person:VideoMessageShare.Recipient) -> some View {
        Button {
            if editable { state.toggle(person,scope:target.scope) }
        } label: {
            HStack(spacing:10) {
                Cover(person.avatar,symbol:"person.fill").frame(width:38,height:38).clipShape(Circle())
                    .accessibilityHidden(true)
                VStack(alignment:.leading,spacing:2) {
                    Text(person.name).foregroundStyle(.primary).lineLimit(1)
                    Text("UID \(person.id)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                if state.locked {
                    Text(state.status(person.id)).font(.caption).multilineTextAlignment(.trailing)
                } else {
                    Image(systemName:state.selected.contains(person.id) ? "checkmark.circle.fill" : "circle")
                        .accessibilityHidden(true)
                }
            }.contentShape(Rectangle())
        }.disabled(!editable).accessibilityAddTraits(state.selected.contains(person.id) ? .isSelected : [])
    }
    @ViewBuilder private var recipients:some View {
        Section {
            ForEach(rows) { personRow($0) }
            if let _ = request { ProgressView("加载联系人…") }
            else if !state.locked {
                if rows.isEmpty {
                    Text("暂无匹配的联系人").foregroundStyle(.secondary)
                    Button("重新加载推荐") { request = .suggested }.disabled(!editable)
                }
                if more {
                    Button("加载更多关注",systemImage:"person.2") { request = .page(nextPage) }.disabled(!editable)
                }
            }
            if !problem.isEmpty { Text(problem).font(.footnote) }
        } header: { Text(state.locked ? "发送记录" : "推荐、最近私信和关注") }
    }
    @ViewBuilder private var sendControls:some View {
        Section {
            if !state.locked {
                TextField("附言（选填）",text:$note,axis:.vertical).lineLimit(1...4)
                    .onChange(of:note) { _,next in
                        let clipped = VideoMessageShare.fit(next)
                        if clipped != next { note = clipped }
                    }.disabled(!editable)
                Text("\(note.utf16.count)/100").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else {
                if !note.trimmed.isEmpty { Text(note).font(.footnote) }
                Text("成功 \(state.completed) · 失败 \(state.failed) · 结果不明 \(state.uncertain)")
                    .font(.subheadline.monospacedDigit())
                if state.stopped {
                    Text(state.result == .loginRequired ? "当前登录无法发送私信，请重新登录后再试。" : "发送已中断，请先核对会话记录。")
                } else if state.uncertain > 0 {
                    Text("请到私信中核对结果不明的项目，这里不会重新发送。")
                }
            }
            if state.busy { ProgressView("正在发送…") }
            else if state.canSend {
                Button(state.locked ? "补发明确失败的项目" : "确认收件人") {
                    guard active,request == nil,state.canSend else { return }
                    confirmation = Confirmation(ids:state.selected,note:note,retry:state.locked)
                }.disabled(!active || request != nil).accessibilityIdentifier("pai-video-recipient-confirm")
            }
        } footer: {
            Text("视频卡片与附言会分别发送。只有收到卡片回执才会发送附言。")
        }
    }
    var body:some View {
        NavigationStack {
            List {
                Section {
                    Text(draft.title).lineLimit(2).font(.headline)
                    Text(target.url.absoluteString).font(.caption).foregroundStyle(.secondary)
                }
                if !state.locked { pick }
                recipients
                sendControls
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("分享给好友").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button(state.done ? "完成" : "关闭") { dismiss() }.disabled(state.busy)
                }
            }
            .sheet(item:$confirmation) { snapshot in
                NavigationStack {
                    List {
                        Section("视频") { Text(draft.title) }
                        Section("收件人 · \(snapshot.ids.count) 人") {
                            ForEach(chosen) { person in
                                VStack(alignment:.leading) {
                                    Text(person.name)
                                    Text("UID \(person.id)").font(.caption.monospacedDigit())
                                    if snapshot.retry { Text(state.status(person.id)).font(.caption) }
                                }
                            }
                        }
                        if !snapshot.note.trimmed.isEmpty { Section("附言") { Text(snapshot.note) } }
                        Button(snapshot.retry ? "仅补发失败项" : "发送给以上收件人") {
                            guard active,confirmation?.id == snapshot.id else { return }
                            confirmation = nil
                            begin(snapshot)
                        }.disabled(!active || snapshot.ids != state.selected)
                    }
                    .navigationTitle("确认发送").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("取消") { confirmation = nil } }
                }
            }
        }
        .interactiveDismissDisabled(state.busy)
        .onChange(of:active,initial:true) { _,live in
            if live,!started { started = true; request = .suggested }
            if !live { request = nil; confirmation = nil }
            if !validSession || phase == .background {
                sending?.cancel()
                state.cancel()
                dismiss()
            }
        }
        .task(id:request) { if let request { await load(request) } }
        .onDisappear {
            if confirmation == nil { sending?.cancel() }
        }
    }
}

// PortraitVideoPager owns the pager slot. The resolved source owns the actual
// CID and page number. Freeze that identity and the share time on the tap.
struct PortraitShareVisit:Identifiable {
    let id = UUID()
    let slot:String
    let scope:HistoryScope
    let draft:VideoShareDraft
    let aid,ownerID:Int
    private let player:ObjectIdentifier

    @MainActor init?(source:Media,engine:Transport,scope:HistoryScope,slot:String) {
        guard !slot.isEmpty,engine.portraitPager,engine.detailConfirmed,engine.ready,!engine.busy,
              !engine.offline,!engine.controlsLocked,!engine.storySwitching,engine.storyPrompt == nil,
              !engine.inPictureInPicture,!engine.requestingPicture,!engine.inFullScreen,
              source.key == engine.source?.key,source.aid == engine.source?.aid,source.mid == engine.source?.mid,
              source.cid > 0,let draft = VideoShareDraft(source,parts:engine.parts,second:engine.surfaceClock)
        else { return nil }
        self.slot = slot
        self.scope = scope
        self.draft = draft
        aid = source.aid
        ownerID = source.mid
        player = ObjectIdentifier(engine)
    }

    @MainActor func matches(engine:Transport,library:Library) -> Bool {
        guard player == ObjectIdentifier(engine),engine.portraitPager,library.activeVideo === engine,
              library.ready,!library.privacy.locked,!library.showLogin,
              scope.accepts(library.historyScope,loggedIn:library.account?.id),
              engine.detailConfirmed,!engine.offline,!engine.controlsLocked,
              !engine.inPictureInPicture,!engine.requestingPicture,!engine.inFullScreen,
              !engine.storySwitching,engine.storyPrompt == nil,
              let source = engine.source,source.key == draft.key,source.aid == aid,source.mid == ownerID,
              let current = VideoShareDraft(source,parts:engine.parts,second:0) else { return false }
        return current.bv == draft.bv && current.page == draft.page
    }
}

struct PortraitSharePanel:View {
    let visit:PortraitShareVisit
    let engine:Transport
    let requestLogin:() -> Void
    let valid:() -> Bool
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false

    private var current:Bool { valid() && visit.matches(engine:engine,library:library) }
    var body:some View {
        VideoSharePanel(draft:visit.draft,aid:visit.aid,ownerID:visit.ownerID,scope:visit.scope,requestLogin:{
            guard current,phase == .active,!privateMode,library.account == nil else { return }
            requestLogin()
        },valid:{ current },portrait:true)
        .id(visit.id)
        .opacity(current && (!library.privacy.enabled || phase == .active) ? 1 : 0)
    }
}

private struct VideoSharePanel:View {
    let draft:VideoShareDraft
    let aid:Int
    let ownerID:Int
    let scope:HistoryScope
    let requestLogin:()->Void
    let valid:()->Bool
    var portrait = false
    @AppStorage("privateMode") private var privateMode = false
    @State private var posting = false
    @State private var messaging = false
    private var messageTarget:VideoMessageShare.Target? {
        VideoMessageShare.Target(draft:draft,aid:aid,ownerID:ownerID,scope:scope,precise:precise)
    }
    private var dynamicTarget:VideoDynamicShare.Target? {
        VideoDynamicShare.Target(draft:draft,aid:aid,scope:scope,precise:precise)
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var cardMode = false
    @State private var precise = false
    @State private var retry = 0
    @State private var card:Card?
    @State private var failed:Request?
    @State private var save = Save.idle
    @State private var saved:Set<URL> = []
    @State private var handoff:Delivery?
    @State private var message = ""
    @State private var foreground = false
    @State private var expired = false

    private enum Save { case idle,authorizing,ready,writing }
    private struct Request:Equatable {
        let url:URL
        let retry:Int
    }
    private struct Card {
        let id = UUID()
        let request:Request
        let jpeg:Data
        let preview:UIImage
    }
    private struct Delivery:Identifiable {
        let id = UUID()
        enum Payload { case text(String),card(Data,String,URL) }
        let payload:Payload
    }
    private var address:URL { draft.url(precise:precise) }
    private var request:Request { Request(url:address,retry:retry) }
    private var currentCard:Card? { cardMode && card?.request == request ? card : nil }
    private var active:Bool { !expired && foreground && valid() }
    private var available:Bool { active && save == .idle && handoff == nil && !posting && !messaging }

    var body:some View {
        NavigationStack {
            Form {
                Section {
                    Picker("分享方式",selection:$cardMode) {
                        Text("链接").tag(false)
                        Text("卡片").tag(true)
                    }.pickerStyle(.segmented).accessibilityIdentifier("video.share.mode")
                    if draft.canTime {
                        Toggle("从 \(draft.stamp) 开始",isOn:$precise)
                            .accessibilityIdentifier("video.share.time")
                    }
                    sharePreview
                }
                Section {
                    if let card = currentCard {
                        Button("分享卡片和链接",systemImage:"square.and.arrow.up") {
                            guard available,currentCard?.request == card.request else { return }
                            handoff = Delivery(payload:.card(card.jpeg,draft.filename,card.request.url))
                        }.accessibilityIdentifier("video.share.image")
                        Button(saved.contains(address) ? "已保存到相册" : "保存卡片到相册",systemImage:"photo.badge.plus") {
                            guard available,currentCard?.request == card.request,!saved.contains(address) else { return }
                            message = ""
                            save = .authorizing
                        }.disabled(saved.contains(address)).accessibilityIdentifier("video.share.save")
                    } else if !cardMode || failed == request {
                        Button("分享链接",systemImage:"square.and.arrow.up") {
                            guard available else { return }
                            let text = portrait ? draft.portraitText(precise:precise) : draft.text(precise:precise)
                            handoff = Delivery(payload:.text(text))
                        }.accessibilityIdentifier("video.share.text")
                    }
                    if !privateMode {
                        Button(scope.primary > 0 ? "分享给好友" : "登录后分享给好友",systemImage:"paperplane") {
                            guard available,!privateMode else { return }
                            if scope.primary == 0 { requestLogin() }
                            else if messageTarget != nil { messaging = true }
                            else { message = "暂时无法确认当前分享目标" }
                        }.accessibilityIdentifier("video.share.message")
                        Button(scope.primary > 0 ? "分享到动态" : "登录后分享到动态",systemImage:"square.and.pencil") {
                            guard available,!privateMode else { return }
                            if scope.primary == 0 { requestLogin() }
                            else if dynamicTarget != nil { posting = true }
                            else { message = "当前视频无法转发到动态" }
                        }.accessibilityIdentifier("video.share.dynamic")
                    }
                    Button("复制链接",systemImage:"link") {
                        guard available else { return }
                        UIPasteboard.general.string = address.absoluteString
                        message = "已复制链接"
                    }.accessibilityIdentifier("video.share.copyURL")
                    Button("复制 BV 号",systemImage:"doc.on.doc") {
                        guard available else { return }
                        UIPasteboard.general.string = draft.bv
                        message = "已复制 BV 号"
                    }.accessibilityIdentifier("video.share.copyBV")
                    Button("在外部打开",systemImage:"arrow.up.forward.app") {
                        guard available else { return }
                        let target = address
                        message = ""
                        UIApplication.shared.open(target,options:[:]) { opened in
                            if !opened,available,address == target { message = "无法打开该视频，请复制链接后重试。" }
                        }
                    }.accessibilityIdentifier("video.share.open")
                }
                if save != .idle { ProgressView("正在保存卡片…") }
                if !message.isEmpty { Text(message).font(.footnote).accessibilityIdentifier("video.share.status") }
            }
            .disabled(!available)
            .navigationTitle("分享视频").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() }.disabled(save != .idle) }
        }
        .interactiveDismissDisabled(save != .idle)
        .onChange(of:phase,initial:true) { _,next in
            foreground = next == .active
            if next == .background || !valid() { invalidate() }
            else if foreground,save == .ready { save = .writing }
        }
        .onChange(of:valid(),initial:true) { _,current in if !current { invalidate() } }
        .onChange(of:cardMode) { _,enabled in
            message = ""
            if !enabled { card = nil; failed = nil }
        }
        .onChange(of:precise) { _,_ in message = "" }
        .task(id:active && cardMode ? request : nil) {
            guard active,cardMode,currentCard == nil,failed != request else { return }
            let input = request
            card = nil
            failed = nil
            guard let url = draft.cover else { failed = input; return }
            let cover = await CardImages.shared.image(url,pixels:1280,creator:true)
            guard !Task.isCancelled,active,cardMode,request == input else { return }
            guard let cover,let bytes = try? PlayerShareCard.render(title:draft.title,meta:draft.meta,cover:cover,url:input.url),
                  let preview = UIImage(data:bytes) else { failed = input; return }
            card = Card(request:input,jpeg:bytes,preview:preview)
        }
        .task(id:save) { await saveCard() }
        .sheet(isPresented:$messaging) {
            if let chosen = messageTarget {
                VideoRecipientSheet(draft:draft,target:chosen,valid:{
                    valid() && !expired && messaging && !privateMode && messageTarget == chosen
                })
            }
        }
        .sheet(isPresented:$posting) {
            if let chosen = dynamicTarget {
                VideoDynamicComposer(draft:draft,target:chosen,valid:{
                    valid() && !expired && posting && !privateMode && dynamicTarget == chosen
                })
            }
        }
        .sheet(item:$handoff) { item in
            if !expired,valid(),handoff?.id == item.id {
                Destination(item:item) { failed in
                    guard handoff?.id == item.id else { return }
                    handoff = nil
                    if failed,active { message = "分享未完成，请重试。" }
                }
            }
        }
    }
    @Environment(Library.self) private var dragLibrary
    @AppStorage(VideoPreviewDrag.key) private var externalDrag = VideoPreviewDrag.defaultEnabled
    @AppStorage("privateMode") private var privateDrag = false
    @MainActor private final class DragVisit {
        var visible = false
        var id:UUID?
    }
    @State private var dragVisit = DragVisit()

    private var dragTarget:VideoPreviewDrag? {
        guard externalDrag,!privateDrag,available,phase == .active,
              dragLibrary.ready,!dragLibrary.privacy.locked,!dragLibrary.showLogin,
              let engine = dragLibrary.activeVideo,engine.ready,!engine.busy,engine.error == nil,
              !engine.live,!engine.offline,!engine.storySwitching,engine.storyPrompt == nil,
              engine.detailConfirmed,engine.episodeGuide.allowsShareDrag,
              let source = engine.source,source.cid > 0,source.key == draft.key else { return nil }
        let settings = UserDefaults.standard
        let enabled = settings.object(forKey:VideoPreviewDrag.key) == nil
            ? VideoPreviewDrag.defaultEnabled : settings.bool(forKey:VideoPreviewDrag.key)
        let current = VideoShareDraft(source,parts:engine.parts,second:Double(draft.milliseconds) / 1000)
        return VideoPreviewDrag(draft,current:current,scope:dragLibrary.historyScope,
                                precise:precise,cardMode:cardMode,rendered:currentCard?.request.url,image:currentCard?.id,
                                enabled:enabled,privateMode:settings.bool(forKey:"privateMode"),available:available)
    }
    // The receiving application can ask for bytes well after touch-down.
    // Use one in-memory representation and revalidate on the main actor when
    // it requests data. Reopening the same preview retires the old provider.
    private func dragItem(_ ticket:VideoPreviewDrag) -> NSItemProvider {
        let provider = NSItemProvider()
        guard dragVisit.visible,ticket == dragTarget else { return provider }
        let id = UUID()
        let visit = dragVisit
        visit.id = id
        provider.registerDataRepresentation(forTypeIdentifier:ticket.typeIdentifier,visibility:.all) { complete in
            Task { @MainActor in
                guard visit.visible,visit.id == id,
                      let data = ticket.bytes(current:dragTarget,jpeg:currentCard?.jpeg)
                else { complete(nil,CancellationError()); return }
                complete(data,nil)
            }
            return nil
        }
        return provider
    }
    private var previewBody:some View {
        VStack(alignment:.leading,spacing:6) {
            if cardMode {
                cardPreview
            } else {
                Text(draft.title).font(.headline).lineLimit(4)
                if !draft.meta.isEmpty { Text(draft.meta).font(.footnote).foregroundStyle(.secondary) }
            }
            if draft.page > 1 { Text("第 \(draft.page) 分 P").font(.subheadline) }
            Text(verbatim:address.absoluteString).font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier("video.share.url")
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private var sharePreview:some View {
        let ticket = dragTarget
        return Group {
            if let ticket {
                previewBody.contentShape(Rectangle())
                    .onDrag { dragItem(ticket) }
                    .accessibilityHint(Text(cardMode ? "长按并拖动分享这张卡片" : "长按并拖动分享标题和链接"))
            } else { previewBody }
        }
        .onAppear { dragVisit.visible = true }
        .onDisappear { dragVisit.visible = false; dragVisit.id = nil }
        .onChange(of:ticket) { _,_ in dragVisit.id = nil }
    }
    @ViewBuilder private var cardPreview:some View {
        if let card = currentCard {
            Image(uiImage:card.preview).resizable().scaledToFit().accessibilityLabel("分享卡片，\(draft.title)")
                .accessibilityIdentifier("video.share.preview")
        } else if failed == request {
            Text("无法生成卡片，可重试或分享链接。").foregroundStyle(.secondary)
            if draft.cover != nil {
                Button("重试生成卡片") { retry += 1 }.accessibilityIdentifier("video.share.retry")
            }
        } else { ProgressView("正在生成卡片…") }
    }
    private func invalidate() {
        guard !expired else { return }
        expired = true
        messaging = false
        posting = false
        handoff = nil
        card = nil
        save = .idle
        dismiss()
    }
    private func saveCard() async {
        guard save == .authorizing || save == .writing else { return }
        guard !Task.isCancelled,active,let card = currentCard,!saved.contains(address) else {
            save = .idle
            return
        }
        if save == .authorizing {
            let status = await PHPhotoLibrary.requestAuthorization(for:.addOnly)
            guard !Task.isCancelled,!expired,valid(),currentCard?.request == card.request else { return }
            guard status == .authorized || status == .limited else {
                message = "请在系统设置中允许添加照片后重试。"
                save = .idle
                return
            }
            // The permission prompt can temporarily make this scene inactive.
            save = foreground ? .writing : .ready
            return
        }
        let jpeg = card.jpeg,filename = draft.filename
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = filename
                PHAssetCreationRequest.forAsset().addResource(with:.photo,data:jpeg,options:options)
            }
            guard !Task.isCancelled,!expired,valid(),currentCard?.request == card.request else { return }
            saved.insert(card.request.url)
            message = "已保存到相册"
        } catch {
            guard !Task.isCancelled,!expired,valid() else { return }
            message = "卡片保存失败，请检查相册权限或可用空间。"
        }
        save = .idle
    }
    private struct Destination:UIViewControllerRepresentable {
        let item:Delivery
        let done:@MainActor (Bool) -> Void
        func makeUIViewController(context:Context) -> UIActivityViewController {
            let controller:UIActivityViewController
            switch item.payload {
            case .text(let text):
                controller = UIActivityViewController(activityItems:[text],applicationActivities:nil)
            case .card(let jpeg,let name,let url):
                let image = NSItemProvider()
                image.suggestedName = name
                image.registerDataRepresentation(forTypeIdentifier:"public.jpeg",visibility:.all) { complete in
                    complete(jpeg,nil)
                    return nil
                }
                let items = UIActivityItemsConfiguration(itemProviders:[image,NSItemProvider(object:url as NSURL)])
                controller = UIActivityViewController(activityItemsConfiguration:items)
            }
            controller.completionWithItemsHandler = { _,_,_,error in
                let failed = error != nil
                Task { @MainActor in done(failed) }
            }
            return controller
        }
        func updateUIViewController(_ controller:UIActivityViewController,context:Context) {}
    }
}

struct FullscreenCover:View {
    let tool:FullscreenTool
    let engine:Transport
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var picture:UIImage?
    @State private var retry = 0
    @State private var saving = false
    @State private var saved = false
    @State private var error:String?
    var body:some View {
        NavigationStack {
            VStack(spacing:12) {
                if let picture {
                    Image(uiImage:picture).resizable().scaledToFit().accessibilityLabel("视频封面")
                    Button(saved ? "已保存到相册" : saving ? "正在保存…" : "保存到相册") {
                        saving = true
                    }.buttonStyle(.borderedProminent).disabled(saved || saving || phase != .active)
                } else if error != nil {
                    Button("重新加载封面") { retry += 1 }
                } else { ProgressView("正在加载封面") }
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }.padding()
            .navigationTitle("保存封面").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() }.disabled(saving) }
        }.interactiveDismissDisabled(saving)
        .task(id:retry) {
            guard let url = tool.cover,tool.current(engine,library) else { return }
            error = nil
            let image = await CardImages.shared.image(url,pixels:3840,creator:true)
            guard !Task.isCancelled,tool.current(engine,library) else { return }
            picture = image
            if image == nil { error = "封面加载失败，请检查网络。" }
        }
        .task(id:saving) {
            guard saving else { return }
            defer { saving = false }
            guard !saved,let picture,tool.current(engine,library),phase == .active else { return }
            error = nil
            let status = await PHPhotoLibrary.requestAuthorization(for:.addOnly)
            guard !Task.isCancelled,tool.current(engine,library),phase != .background else { return }
            guard status == .authorized || status == .limited else {
                error = "未允许添加照片。请在系统设置中允许添加后重试。"
                return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    _ = PHAssetChangeRequest.creationRequestForAsset(from:picture)
                }
                saved = true
            } catch { self.error = "封面保存失败，请检查相册权限或可用空间。" }
        }
    }
}

struct FullscreenPoolView:View {
    let tool:FullscreenTool
    let engine:Transport
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    var displayFilters = DanmakuDisplayFilters()
    @State private var query = ""
    @State private var hot = false
    @State private var refresh = 0
    let requestLogin:() -> Void
    @AppStorage("danmaku") private var poolEnabled = true
    @AppStorage("privateMode") private var privateMode = false
    @State private var selection:BulletSelection?
    @State private var rows:[Bullet] = []
    @State private var votes:[String:DanmakuVote] = [:]
    @State private var completed:Search?
    @State private var jump:Jump?
    private struct Jump {
        let revision:UInt
        let stamp:String
    }
    // Only visible timestamps observe the playback clock. A tick must not
    // recreate the search or cancel a pending filter pass on a large pool.
    private struct PoolTime:View {
        let engine:Transport
        let start:Double
        let stamp:String
        var body:some View {
            let near = FullscreenBulletPool.near(start,position:engine.clock)
            Text(stamp).monospacedDigit().font(.caption)
                .fontWeight(near ? .bold : .regular)
                .foregroundStyle(near ? Color.accentColor : Color.secondary)
                .padding(.horizontal,4).padding(.vertical,3)
                .background(Color.accentColor.opacity(near ? 0.14 : 0),in:.rect(cornerRadius:5))
                .accessibilityLabel(Text(near ? "当前播放附近，\(stamp)" : stamp))
        }
    }
    private struct Search:Equatable,Sendable {
        let query:String
        let hot:Bool
        let refresh:Int
        let page:FullscreenBulletPool.Page?
        let options:BulletOptions
    }
    private var search:Search {
        Search(query:query,hot:hot,refresh:refresh,page:engine.poolPage,options:displayFilters.options())
    }
    private func current(_ result:Search) -> Bool {
        phase == .active && poolEnabled && selection == nil && result == completed &&
            result == search && result.page != nil && tool.current(engine,library)
    }
    private func open(_ bullet:Bullet,_ result:Search,like:Bool = false) {
        guard current(result),let page = result.page,
              let focus = engine.focusPoolRow(bullet,page:page,native:tool.native) else { return }
        if like {
            guard !privateMode,engine.danmakuTarget(focus) != nil else { engine.clearPoolFocus(focus); return }
            focus.shortcut = .like
        }
        jump = nil
        selection = focus
    }
    private func row(_ bullet:Bullet,_ result:Search,ownerHash:String?,ownerID:Int) -> some View {
        let stamp = Format.clock(Int(bullet.start))
        let liked = votes[bullet.id]?.liked == true
        let canVote = !privateMode && result.page.flatMap {
            DanmakuActionTarget(row:bullet,source:$0.source,scope:library.historyScope)
        } != nil
        let mine = !engine.offline && library.account != nil && bullet.mine(library.account?.id ?? 0)
        return HStack(spacing:8) {
            Button {
                guard current(result),engine.surfaceSeekable,bullet.start < engine.duration,
                      result.page?.contains(bullet,in:engine.bullets) == true else { return }
                let revision = engine.seekRevision
                engine.surfaceSeek(bullet.start,session:engine.dlna.sessionID)
                if engine.seekRevision != revision {
                    jump = Jump(revision:engine.seekRevision,stamp:stamp)
                }
            } label: {
                HStack(alignment:.firstTextBaseline,spacing:6) {
                    PoolTime(engine:engine,start:bullet.start,stamp:stamp)
                    if FullscreenBulletPool.isCreator(bullet,hash:ownerHash,ownerID:ownerID) {
                        Text("UP").font(.caption2.bold()).foregroundStyle(.pink)
                            .padding(.horizontal,4).padding(.vertical,2)
                            .background(.pink.opacity(0.14),in:.rect(cornerRadius:4))
                            .accessibilityLabel("UP 主弹幕")
                    }
                    if mine { Text("我").font(.caption2.bold()).foregroundStyle(.tint) }
                    Text(bullet.text).foregroundStyle(.primary).multilineTextAlignment(.leading)
                    Spacer(minLength:0)
                }.frame(minHeight:44).contentShape(Rectangle())
            }
            .accessibilityHint(Text("跳转至 \(stamp)"))
            .accessibilityAction(named:Text("弹幕详情与互动")) { open(bullet,result) }
            if canVote {
                Button { open(bullet,result,like:true) } label: {
                    HStack(spacing:4) {
                        Image(systemName:liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        if bullet.likes > 0 { Text(Format.count(bullet.likes)).font(.caption) }
                    }.frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                }
                .accessibilityLabel(liked ? "取消弹幕点赞" : "点赞弹幕")
                .accessibilityValue(Text("\(bullet.likes) 赞"))
                .accessibilityHint("读取最新状态后再次确认")
            } else if bullet.likes > 0 {
                Text(Format.count(bullet.likes)).font(.caption).foregroundStyle(.secondary)
                    .accessibilityLabel(Text("\(bullet.likes) 赞"))
            }
            Button { open(bullet,result) } label: {
                Image(systemName:"ellipsis.circle").frame(width:44,height:44).contentShape(Rectangle())
            }
            .accessibilityLabel("弹幕详情与互动")
            .accessibilityValue(Text((liked ? "已点赞，" : "") + "\(bullet.likes) 赞"))
            .accessibilityHint("可查看、复制或选择互动，提交操作前会再次确认。")
        }
        .buttonStyle(.borderless)
        .contextMenu {
            Button("弹幕详情与互动",systemImage:"text.bubble") { open(bullet,result) }
            Button("复制弹幕",systemImage:"doc.on.doc") {
                guard current(result) else { return }
                UIPasteboard.general.string = bullet.rawText
            }
            if let rule = DanmakuInteractionPolicy.sender(bullet,mid:library.account?.id ?? 0) {
                Button("屏蔽该用户的弹幕",role:.destructive) {
                    guard current(result) else { return }
                    displayFilters.block(rule)
                }
            }
        }
    }
    var body:some View {
        let result = search
        let allowed = poolEnabled && tool.current(engine,library) && result.page != nil
        let busy = completed != result
        let resultRows = allowed && !busy ? rows : []
        let ownerID = (engine.detailConfirmed || engine.offline) ? (engine.source?.mid ?? 0) : 0
        let hash = FullscreenBulletPool.ownerHash(ownerID)
        NavigationStack {
            List {
                Picker("排序",selection:$hot) {
                    Text("时间").tag(false)
                    Text("热度").tag(true)
                }.pickerStyle(.segmented)
                if library.account == nil,!engine.offline,!privateMode {
                    Button("登录后参与弹幕互动",systemImage:"person.crop.circle") {
                        guard allowed,phase == .active,selection == nil else { return }
                        requestLogin()
                    }
                }
                Section {
                    if busy { ProgressView("正在整理弹幕") }
                    else if resultRows.isEmpty {
                        Text(query.trimmed.isEmpty ? "当前片段暂无可显示的弹幕" : "没有匹配的弹幕")
                    } else {
                        ForEach(resultRows.indices,id:\.self) { row(resultRows[$0],result,ownerHash:hash,ownerID:ownerID) }
                    }
                } header: { Text("已加载片段 · \(resultRows.count) 条") } footer: {
                    Text("点按弹幕可连续跳转，高亮时间表示距当前进度不足 3 秒。点更多查看详情与互动。")
                }
            }
            .navigationTitle("弹幕列表").navigationBarTitleDisplayMode(.inline)
            .overlay(alignment:.bottom) {
                if let jump,jump.revision == engine.seekRevision {
                    Label("定位至 \(jump.stamp)",systemImage:"play.circle")
                        .font(.subheadline.monospacedDigit()).padding(.horizontal,14).padding(.vertical,8)
                        .background(.regularMaterial,in:Capsule()).padding(.bottom,8)
                        .allowsHitTesting(false)
                }
            }
            .task(id:jump?.revision) {
                guard let revision = jump?.revision else { return }
                do { try await Task.sleep(for:.seconds(2)) } catch { return }
                if jump?.revision == revision { jump = nil }
            }
            .searchable(text:$query,prompt:"搜索已加载的弹幕")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) { Button("刷新") { refresh += 1 } }
            }
        }
        .sheet(item:$selection,onDismiss:{ refresh += 1 }) { focus in
            BulletMenu(selection:focus,engine:engine)
        }
        .onChange(of:allowed,initial:true) { _,valid in
            if !valid { invalidate(); rows = []; votes = [:]; dismiss() }
        }
        .onChange(of:result.page) { _,next in
            if selection?.pool != next { invalidate() }
        }
        .onChange(of:result.options) {
            invalidate()
            completed = nil
            rows = []
            votes = [:]
        }
        .task(id:result) {
            guard allowed,let page = result.page,page == engine.poolPage else { return }
            let snapshot = engine.bullets
            let known = engine.poolVotes(for:page)
            if !result.query.isEmpty { try? await Task.sleep(for:.milliseconds(160)) }
            guard !Task.isCancelled,page == engine.poolPage else { return }
            let worker = Task.detached(priority:.userInitiated) {
                FullscreenBulletPool.rows(snapshot,options:result.options,query:result.query,hot:result.hot,page:page,votes:known)
            }
            let filtered = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled,poolEnabled,tool.current(engine,library),result == search else { return }
            rows = filtered
            votes = known
            completed = result
        }
    }
    private func invalidate() {
        if let selection { engine.clearPoolFocus(selection) }
        selection = nil
    }
}

final class BulletSelection:Identifiable {
    enum Shortcut { case like,report,recall }
    @MainActor var shortcut:Shortcut?
    let id:UUID
    let row:Bullet
    let pool:FullscreenBulletPool.Page?
    private let hits:BulletHitMap?
    let hot:HotDanmakuPolicy.Action?
    let native:FullscreenMenu.Visit?
    init(id:UUID,row:Bullet,hits:BulletHitMap? = nil,pool:FullscreenBulletPool.Page? = nil,
         hot:HotDanmakuPolicy.Action? = nil,native:FullscreenMenu.Visit? = nil) {
        self.native = native
        self.hot = hot
        self.id = id
        self.row = row
        self.hits = hits
        self.pool = pool
    }
    func releaseCapture() { hits?.release(id) }
    deinit { hits?.release(id) }
}

struct BulletMenu:View {
    let selection:BulletSelection
    let engine:Transport
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @AppStorage("dmWords") private var words = ""
    @State private var session = DanmakuMenuSession()
    @Environment(\.scenePhase) private var phase
    private var row:Bullet { selection.row }
    private func block(_ rule:String) {
        guard phase == .active,engine.recognizesBullet(selection) else { return }
        words = DanmakuRules.append(words,rule:rule)
        dismiss()
    }
    var body:some View {
        // A tap on +1 only opens a prefilled composer. The heart goes
        // through the existing vote read and explicit confirmation dialog.
        if selection.hot == .repeatText {
            if let item = engine.source,engine.danmakuTarget(selection) != nil,
               let user = library.account?.id,let source = engine.postingTarget(for:item,user:user) {
                SendBullet(item:item,engine:engine,repeatSelection:selection,
                           visit:selection.native == nil ? nil : .init(source:source),nativeVisit:selection.native)
            } else {
                NavigationStack {
                    Empty(library.account == nil ? "登录后可跟发弹幕" : "当前弹幕无法跟发","text.bubble")
                        .toolbar { Button("完成") { dismiss() } }
                }.presentationDetents([.medium])
            }
        } else { actions }
    }
    private var actions:some View {
        let rules = DanmakuRules.parse(words)
        NavigationStack {
            List {
                Text(row.rawText).textSelection(.enabled)
                if row.duplicateCount > 1 { Label("相同内容 \(row.duplicateCount) 条",systemImage:"square.stack") }
                DanmakuActionRows(session:session,engine:engine,selection:selection)
                Section {
                    Button("复制弹幕",systemImage:"doc.on.doc") {
                        guard phase == .active,engine.recognizesBullet(selection) else { return }
                        UIPasteboard.general.string = row.rawText
                        dismiss()
                    }
                    if !engine.live,engine.ready,
                       let seconds = DanmakuInteractionPolicy.jumpSeconds(row.rawText,duration:engine.duration) {
                        Button("跳转到 \(Format.clock(seconds))",systemImage:"play.circle") {
                            guard phase == .active,engine.recognizesBullet(selection),engine.ready,!engine.live,
                                  Double(seconds) < engine.duration else { return }
                            engine.surfaceSeek(Double(seconds),session:engine.dlna.sessionID)
                            dismiss()
                        }
                    }
                    if let keyword = DanmakuInteractionPolicy.keyword(row.rawText) {
                        Button("屏蔽包含这段文字的弹幕",role:.destructive) { block(keyword) }
                            .disabled(rules.contains(keyword))
                    }
                    if let sender = DanmakuInteractionPolicy.sender(row,mid:library.account?.id ?? 0) {
                        Button("屏蔽该用户的弹幕",role:.destructive) { block(sender) }
                            .disabled(rules.contains(sender))
                    }
                }.disabled(session.writing)
            }
            .navigationTitle("弹幕详情").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() }.disabled(session.writing) }
        }.presentationDetents([.medium,.large])
        .interactiveDismissDisabled(session.writing)
        .onAppear {
            guard engine.recognizesBullet(selection) else { invalidate(); return }
            session.open(selection,engine:engine)
        }
        .onDisappear {
            session.close()
            if selection.pool != nil { engine.clearPoolFocus(selection) }
        }
        .onChange(of:engine.recognizesBullet(selection)) { _,valid in
            if selection.pool != nil,!valid { invalidate() }
        }
        .onChange(of:engine.danmakuTarget(selection)) { _,current in
            if current != session.target { invalidate() }
        }
        .onChange(of:library.historyScope) { invalidate() }
        .onChange(of:phase) { _,next in if next == .background { invalidate() } }
    }
    private func invalidate() {
        session.close()
        if selection.pool != nil {
            engine.clearPoolFocus(selection)
            dismiss()
            return
        }
        if engine.selectedBullet === selection { engine.selectedBullet = nil }
    }
}

struct BulletOverlay: View {
    var displayFilters = DanmakuDisplayFilters()
    let snapshot:BulletSnapshot
    let time:Double
    var videoBounds:CGRect = .zero
    var hits:BulletHitMap? = nil
    var chrome = BulletChrome()
    var captions:CaptionPlacementPolicy.Hit? = nil
    var panels:CaptionPlacementPolicy.Space? = nil
    var portraitFrame:PortraitDanmakuFrame? = nil
    @AppStorage("dmPortraitArea") private var portraitArea = PortraitDanmakuFrame.Mode.above.rawValue
    var hotVotes:[String:DanmakuVote]? = nil
    var hotVoteRevision:UInt = 0
    var hotCanSend = false
    @AppStorage("dmHotBar") private var hotBar = true
    @Environment(\.accessibilityReduceMotion) private var hotReduceMotion
    @AppStorage("reduceMotion") private var hotQuiet = false
    @State private var hotCounts = HotDanmakuCountBoard()
    var paint = true
    var renderProbe:DanmakuRenderProbe? = nil
    var playback:DanmakuPlaybackTime? = nil
    var specialTime:Double? = nil
    var playbackRate:Double = 1
    var officialMask:MaskDrawing? = nil
    var videoFlip = VideoFlip()
    var lightBackground = false
    var livePresentation:BulletPresentation? = nil
    var liveStyle:LiveBulletStyle? = nil
    var filtersChanged:((BulletHitMap?) -> Void)? = nil
    @AppStorage("dmTextColor") private var configuredColor = DanmakuContrast.original
    @AppStorage("dmDarkBgAdaptiveStroke") private var adaptiveStroke = false
    @AppStorage("dmStrokeWidth") private var strokeWidth = DanmakuContrast.defaultWidth
    @Environment(\.displayScale) private var displayScale
    @AppStorage("opacity") private var opacity = 0.9
    @AppStorage("dmScale") private var scale = 1.0
    @AppStorage("dmFontWeight") private var typeWeight = DanmakuTypeface.standard
    @AppStorage("dmDuration") private var duration = DanmakuFlow.defaultScroll
    @AppStorage("dmStaticDuration") private var pinnedDuration = DanmakuFlow.defaultPinned
    @AppStorage("dmSpeed") private var speedFactor = 1.0
    @AppStorage("dmFixedVelocity") private var fixedVelocity = false
    @AppStorage("dmStaticToScroll") private var staticToScroll = false
    @AppStorage("dmArea") private var area = 1.0
    @AppStorage("dmTap") private var tap = true
    @State private var prepared:BulletPresentation?
    @State private var hitWindow:(map:BulletHitMap,owner:UUID,key:WindowKey)?
    private struct TimelineKey:Equatable {
        let revision:UUID
        let options:BulletOptions
        let paint:Bool
    }
    private struct WindowKey:Equatable {
        let timeline:TimelineKey
        let hot:Bool
        let acceptsTap:Bool
        let hitMap:ObjectIdentifier?
        let bounds:CGRect
        let chrome:BulletChrome
        let panels:CaptionPlacementPolicy.Space?
        let portrait:PortraitDanmakuFrame?
        let portraitArea:Int
        let area,scale:Double
        let face:Int
        let flow:DanmakuFlow
        let flip:VideoFlip
    }
    private func releaseHits() {
        if let hitWindow { hitWindow.map.clear(owner:hitWindow.owner) }
        hitWindow = nil
    }
    private func releaseTimeline() {
        prepared?.advanced.trimCache()
        prepared = nil
    }
    var body: some View {
        let options = displayFilters.options(live:livePresentation != nil)
        let showHot = hotBar && hotVotes != nil && opacity > 0
        let animateCounts = paint && showHot && !hotReduceMotion && !hotQuiet
        let acceptsTap = tap && opacity > 0
        let key = TimelineKey(revision:snapshot.revision,options:options,paint:paint)
        let face = DanmakuTypeface.level(typeWeight)
        let flow = liveStyle?.flow(displayScale:Double(displayScale)) ??
            DanmakuFlow(duration:duration,pinnedDuration:pinnedDuration,speedFactor:speedFactor,
                fixedVelocity:fixedVelocity,staticToScroll:staticToScroll,displayScale:Double(displayScale),
                playbackRate:playbackRate)
        let windowKey = WindowKey(timeline:key,hot:showHot,acceptsTap:acceptsTap,
            hitMap:(acceptsTap || showHot) ? hits.map { ObjectIdentifier($0) } : nil,
            bounds:videoBounds,chrome:chrome,panels:panels,portrait:portraitFrame,portraitArea:portraitArea,
            area:area,scale:scale,face:face,flow:flow,flip:videoFlip)
        let clock = playback ?? DanmakuPlaybackTime(media:time)
        let matching = paint && time.isFinite && prepared?.options == options
        let current = matching && prepared?.revision == key.revision
        // A forward roll may paint the overlap at the live clock while the
        // new rows are filtered. It never owns taps on the new snapshot.
        let rolling = matching && snapshot.canContinue(from:prepared?.revision,time:time,offset:clock.offset)
        // Capture a value in this frame. Reading @State from a late Canvas
        // callback would accidentally publish with the new window's owner.
        let currentOwner = current && hitWindow?.map === hits && hitWindow?.key == windowKey ? hitWindow?.owner : nil
        let owner = acceptsTap ? currentOwner : nil
        let buttonOwner = acceptsTap && options.advanced ? currentOwner : nil
        let hot = showHot ? HotDanmakuBar.Settings(owner:currentOwner,votes:hotVotes ?? [:],
            revision:hotVoteRevision,canSend:hotCanSend,counts:animateCounts ? hotCounts : nil) : nil
        let videoTimeline = current || rolling ? prepared : nil
        let timeline = livePresentation ?? videoTimeline
        let media = specialTime ?? clock.media
        let special = timeline?.advanced.sample(at:media)
        // Read the preferences during body evaluation. A slider change while
        // paused can repaint without downloading or filtering the timeline.
        let contrast = DanmakuContrast(color:configuredColor,adaptive:livePresentation == nil && adaptiveStroke,
                                       width:strokeWidth,light:lightBackground)
        // Capture this frame's order here, before Canvas schedules drawing.
        let portraitMode = portraitArea
        let issued = DispatchTime.now().uptimeNanoseconds
        Canvas { context,size in
            guard let timeline,let special,size.width > 0,size.height > 0 else { return }
            draw(timeline,hot:hot,issued:issued,in:&context,size:size,clock:clock,special:special,owner:owner,
                 flow:flow,face:face,portraitMode:portraitMode,contrast:contrast)
        }
        .overlay {
            if animateCounts,let timeline {
                HotDanmakuCountView(board:hotCounts,revision:timeline.projection)
            }
        }
        .onChange(of:options) {
            guard livePresentation == nil else { return }
            hotCounts.clear()
            filtersChanged?(hits)
        }
        .onChange(of:animateCounts) { if !animateCounts { hotCounts.clear() } }
        .overlay(alignment:.top) {
            if current,livePresentation == nil,let timeline,let plugin = timeline.pluginHint {
                DanmakuFilterHint(name:plugin,revision:timeline.revision)
                    .padding(.top,50).allowsHitTesting(false)
            }
        }
        .overlay {
            if let timeline,let special,!special.items.isEmpty || (buttonOwner != nil && timeline.advanced.count > 0) {
                AdvancedBulletCanvas(rows:special.items,revision:timeline.revision,options:options,
                    media:media,videoBounds:videoBounds,hits:hits,owner:buttonOwner,issued:issued,
                    showButtons:opacity > 0,scale:scale,typeWeight:face).equatable()
            }
        }
        .onChange(of:windowKey,initial:true) {
            // DanmakuManager.updateViewport drops tap state while keeping
            // the timeline. An older canvas can only publish to its own ID.
            releaseHits()
            guard paint,livePresentation == nil,let hits,acceptsTap || showHot else { return }
            hitWindow = (hits,hits.replaceWindow(),windowKey)
        }
        .task(id:key) {
            guard !Task.isCancelled,livePresentation == nil else { return }
            guard paint else { releaseTimeline(); return }
            // Seeks, replays, source changes and filter changes replace the
            // window immediately. A roll retires the old cache at handoff.
            if prepared?.revision != snapshot.revision || prepared?.options != options {
                if !rolling { releaseTimeline() }
                let next = await BulletPresentation.make(snapshot,options)
                guard !Task.isCancelled else { return }
                prepared?.advanced.trimCache()
                prepared = next
            }
        }
        .onDisappear { hotCounts.clear(); releaseHits(); releaseTimeline() }
        .opacity(liveStyle?.opacity ?? opacity).allowsHitTesting(false).accessibilityHidden(true)
    }

    private func draw(_ timeline:BulletPresentation,hot:HotDanmakuBar.Settings?,issued:UInt64,in context:inout GraphicsContext,size:CGSize,
                      clock:DanmakuPlaybackTime,special:TimedDanmakuWindow<Bullet>.Frame,owner:UUID?,
                      flow:DanmakuFlow,face:Int,portraitMode:Int,contrast:DanmakuContrast) {
        var visibleCount = 0
        let cursor = clock.ordinaryCursor
        let fontScale = max(0.6,min(scale,2.0))
        let original = chrome.band(size.height)
        let region = portraitFrame?.area(mode:portraitMode,size:size,top:original.top,
            bottom:original.bottom,line:25*fontScale)
        let available = region.map { BulletChrome.Band(top:$0.rect.minY,bottom:$0.rect.maxY) } ?? original
        let bounds = region?.rect ?? CGRect(origin:.zero,size:size)
        let viewport = Double(bounds.width)
        let timing = flow.timing(width:viewport)
        let layout = DanmakuDisplayBand(size:size,available:available,area:area,fill:region?.fill == true,
                                        captions:captions,panels:panels)
        let bar = HotDanmakuBar.draw(hot,index:timeline.hot,time:clock.media,band:layout.visible,
                                     width:Double(size.width),line:25*fontScale,context:context)
        // Empty layouts retire exited numbers and their animation tasks.
        // The two hit targets retain the original fixed-width geometry.
        hot?.counts?.publish(.init(revision:timeline.projection,size:size,labels:bar.labels),issued:issued)
        if let hotOwner = hot?.owner ?? owner {
            hits?.publishHot(bar.hits,at:clock.media,revision:timeline.revision,size:size,owner:hotOwner,issued:issued)
        }
        visibleCount += bar.layout.entries.count
        let sourceBand = BulletChrome.Band(top:available.top+bar.slot,bottom:available.bottom)
        let band:BulletChrome.Band
        let lanes:Int
        if let liveStyle {
            band = BulletChrome.Band(top:sourceBand.top,bottom:sourceBand.top+sourceBand.height*liveStyle.share)
            lanes = liveStyle.lanes(height:sourceBand.height,stroke:contrast.width,density:Double(displayScale))
            guard lanes > 0 else { return }
        } else {
            band = layout.rows(after:bar.slot)
            lanes = band.height > 0 ? max(1,min(10,Int(band.height / (25*fontScale)) - 1)) : 0
        }
        var occupied = Array(repeating:DanmakuLane(),count:lanes)
        var fixed = [4: -1.0,5: -1.0]
        var drawn:[BulletHitMap.Hit] = []
        var standard = context
        let drawable = CGRect(x:bounds.minX,y:band.top,width:bounds.width,height:band.height)
        standard.clip(to:Path(drawable))
        let placement = officialMask?.placed(in:portraitFrame?.video ?? videoBounds,flip:videoFlip)
        if let mask = placement {
            // The SVG is a visibility matte. Letterboxes stay untouched.
            standard.clipToLayer { layer in
                var outside = Path(CGRect(origin:.zero,size:size))
                outside.addRect(mask.video)
                layer.fill(outside,with:.color(.white),style:FillStyle(eoFill:true))
                layer.clip(to:Path(mask.video))
                let mapping = mask.transform
                for shape in mask.image.shapes {
                    layer.fill(Path(shape.path).applying(mapping),with:.color(.white),
                               style:FillStyle(eoFill:shape.evenOdd,antialiased:true))
                }
            }
        }
        var palette = contrast
        // A landscape video inside the portrait pager may put the entire
        // ordinary layer in a black letterbox, above the sampled picture.
        if region?.fill == true { palette.light = false }
        let radius = CGFloat(palette.width/2)
        var offsets:[CGPoint] = []
        if radius > 0 {
            offsets = [CGPoint(x:-radius,y:0),CGPoint(x:radius,y:0),
                       CGPoint(x:0,y:-radius),CGPoint(x:0,y:radius)]
            if radius > 0.75 {
                let diagonal = radius * 0.7071067811865476
                offsets += [CGPoint(x:-diagonal,y:-diagonal),CGPoint(x:diagonal,y:-diagonal),
                            CGPoint(x:-diagonal,y:diagonal),CGPoint(x:diagonal,y:diagonal)]
            }
        }
        let held = owner != nil ? hits?.frozen(revision:timeline.revision,size:size,owner:owner,
            area:drawable,lanes:lanes,mask:placement,captions:captions) : nil
        let frozen = held.flatMap { item -> BulletHitMap.Hit? in
            guard item.rect.intersects(drawable) else { return nil }
            if let lane = item.lane {
                guard occupied.indices.contains(lane) else { return nil }
                occupied[lane].held = true
            } else if timing.isPinned(item.row.mode) { fixed[item.row.mode] = .infinity }
            return item
        }
        let normal = DanmakuTypeface.weight(face)
        let emphasized = DanmakuTypeface.weight(max(8,face)) // preserve plugin emphasis
        func styled(_ row:Bullet) -> Text {
            let size = liveStyle?.font ?? (row.pluginFontSize * 0.63 * fontScale)
            return Text(verbatim:row.text).font(.system(size:CGFloat(size),weight:row.bold ? emphasized : normal))
        }
        func paintText(_ row:Bullet,_ text:GraphicsContext.ResolvedText,at center:CGPoint,width:CGFloat) {
            let previousOpacity = standard.opacity
            standard.opacity *= row.pluginOpacity
            defer { standard.opacity = previousOpacity }
            let ink = palette.ink(row.color,explicit:row.gradientStyle?.stroke)
            if !offsets.isEmpty {
                var edge = text
                let alpha = Double((ink.stroke >> 24) & 255)/255
                edge.shading = .color(Color(pai:ink.stroke).opacity(alpha))
                for offset in offsets {
                    standard.draw(edge,at:CGPoint(x:center.x+offset.x,y:center.y+offset.y))
                }
            }
            var label = text
            label.shading = .color(Color(pai:ink.fill))
            if row.vipGradient,palette.preservesGradient,width > 0 {
                // Anchor the gradient to the moving glyphs, including when frozen.
                let colors = row.gradientStops.map { Color(pai:$0 & 0xFFFFFF).opacity(Double(($0 >> 24) & 255) / 255) }
                label.shading = .linearGradient(Gradient(colors:colors),
                    startPoint:CGPoint(x:center.x-width/2,y:center.y),
                    endPoint:CGPoint(x:center.x+width/2,y:center.y))
            }
            standard.draw(label,at:center)
        }
        for row in timeline.active(at:cursor,duration:timing.lookback) {
            if bar.layout.hides(row) { continue }
            if let frozen,row == frozen.row { continue }
            let pinned = timing.isPinned(row.mode)
            guard let progress = timing.progress(cursor - row.start,pinned:pinned) else { continue }
            let backwards = row.mode == 6
            if pinned {
                guard (fixed[row.mode] ?? -1) <= row.start else { continue }
            } else if !occupied.contains(where:{
                $0.accepts(at:row.start,width:0,reverse:backwards,viewport:viewport,duration:timing.scroll)
            }) { continue }
            let resolved = standard.resolve(styled(row))
            let metrics = resolved.measure(in:CGSize(width:6000,height:120))
            guard band.height >= metrics.height else { continue }
            let center:CGPoint
            var laneIndex:Int?
            if pinned {
                fixed[row.mode] = row.start + timing.pinned
                let wanted:Double
                if let liveStyle {
                    wanted = row.mode == 4 ? band.bottom-liveStyle.line/2 : band.top+liveStyle.line/2
                } else { wanted = row.mode == 4 ? band.bottom-32 : band.top+16 }
                guard let y = band.center(wanted,textHeight:metrics.height) else { continue }
                center = CGPoint(x:bounds.midX,y:y)
            } else {
                let width = Double(metrics.width)
                guard let lane = occupied.firstIndex(where:{
                    $0.accepts(at:row.start,width:width,reverse:backwards,viewport:viewport,duration:timing.scroll)
                }) else { continue }
                occupied[lane] = DanmakuLane(start:row.start,width:width,reverse:backwards)
                laneIndex = lane
                guard let x = DanmakuLane.center(in:bounds,width:metrics.width,progress:progress,reverse:backwards) else { continue }
                let wanted = band.top + (liveStyle.map { (Double(lane)+0.5) * $0.line } ??
                    (Double(lane+1) * 23 * fontScale))
                guard let y = band.center(wanted,textHeight:metrics.height) else { continue }
                center = CGPoint(x:x,y:y)
            }
            let rect = CGRect(x:center.x-metrics.width/2,y:center.y-metrics.height/2,width:metrics.width,height:metrics.height)
            let clipped = rect.intersection(drawable)
            guard !clipped.isEmpty else { continue }
            paintText(row,resolved,at:center,width:metrics.width)
            visibleCount += 1
            if owner != nil {
                drawn.append(.init(rect:clipped,row:row,textCenter:center,lane:laneIndex))
            }
        }
        if let frozen,frozen.rect.intersects(drawable) {
            let center = frozen.center
            let label = standard.resolve(styled(frozen.row))
            paintText(frozen.row,label,at:center,width:label.measure(in:CGSize(width:6000,height:120)).width)
            // A paused frame can be tapped again. While running, its held
            // copy must not become a fresh target after a drag cancels.
            if frozen.frozenAt == time {
                drawn.append(.init(rect:frozen.rect.intersection(drawable),row:frozen.row,textCenter:center,lane:frozen.lane))
            }
            visibleCount += 1
        }
        if let owner {
            hits?.publish(drawn,at:time,revision:timeline.revision,size:size,owner:owner,mask:placement,issued:issued,
                          area:drawable,density:displayScale,lanes:lanes,captions:captions)
        }
        renderProbe?.publish(issued:issued,visible:visibleCount,clock:clock,timeline:timeline,special:special,hotActive:hot != nil)
    }
}

struct TimerAction: View {
    let engine: Transport
    private typealias Edit = SleepTimer.Edit<Transport.TimerOwner>
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("sleepFade") private var fade = SleepTimer.defaultFade
    @AppStorage("sleepFadeOn") private var fadeOn = true
    @State private var editingFade = false
    @State private var fadeText = ""
    @State private var editingMinutes = false
    @State private var editing:Edit?
    @State private var hours = 0
    @State private var minutes = 0
    private var selection:Edit? {
        Edit(owner:engine.timerOwner,deadline:engine.countdown,afterCurrent:engine.afterCurrent,
             finished:library.sleepFinished != nil)
    }
    private func current(_ edit:Edit?) -> Bool {
        phase == .active && edit != nil && edit == selection
    }
    private func apply(_ minutes:Int,from edit:Edit?) {
        guard current(edit) else { return }
        // A foreground tap can arrive before the scene's wake callback.
        engine.refreshSleepTimerAfterWake()
        guard current(edit) else { return }
        engine.selectTimer(minutes,from:edit?.owner)
    }
    private var customTimer:some View {
        NavigationStack {
            Form {
                Section {
                    Picker("小时",selection:$hours) {
                        ForEach(0...24,id:\.self) { Text("\($0) 小时").tag($0) }
                    }
                    Picker("分钟",selection:$minutes) {
                        ForEach(0...59,id:\.self) { Text("\($0) 分钟").tag($0) }
                    }
                } footer: {
                    Text(hours == 0 && minutes == 0 ? "确认后关闭定时。" : "从确认时开始倒计时，暂停播放时也会计时。")
                }
            }
            .navigationTitle("自定义定时").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { editingMinutes = false } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("确认") {
                        guard let value = SleepTimer.custom(hours:hours,minutes:minutes) else { return }
                        apply(value,from:editing)
                        editingMinutes = false
                    }.disabled(!current(editing))
                }
            }
        }
        .presentationDetents([.medium,.large])
    }
    var body: some View {
        let edit = selection
        let canFinish = !engine.live && (engine.source?.cid ?? 0) > 0
        Menu {
            if canFinish,!engine.afterCurrent,SleepTimer.isLateNightNow() {
                Button("夜深了，播完本集暂停",systemImage:"moon.zzz") { apply(-1,from:edit) }
            }
            ForEach(SleepTimer.choices(Pai.timers,including:engine.sleepMinutes), id: \.self) { value in
                Button { apply(value,from:edit) } label: {
                    let title = value == 0 ? "关闭定时" : "\(value) 分钟"
                    if !engine.afterCurrent,(engine.sleepMinutes ?? 0) == value { Label(title,systemImage:"checkmark") }
                    else { Text(title) }
                }
            }
            Button("自定义定时",systemImage:"timer") {
                guard current(edit) else { return }
                let duration = engine.sleepMinutes ?? 0
                hours = duration / 60
                minutes = duration % 60
                editing = edit
                editingMinutes = true
            }.accessibilityIdentifier("sleep-custom")
            if canFinish {
                Button { apply(edit?.afterCurrent == true ? 0 : -1,from:edit) } label: {
                    if engine.afterCurrent { Label("播完当前内容",systemImage:"checkmark") }
                    else { Text("播完当前内容") }
                }
            }
            Menu("结束时淡出") {
                Toggle("启用淡出",isOn:Binding(get:{ fadeOn },set:{ value in
                    if current(edit) { fadeOn = value }
                }))
                if fadeOn {
                    Button("自定义淡出时间（\(SleepTimer.normalizeFade(fade)) 秒）") {
                        guard current(edit) else { return }
                        editing = edit
                        fadeText = String(SleepTimer.normalizeFade(fade))
                        editingFade = true
                    }
                }
                ForEach(SleepTimer.presets, id: \.self) { value in
                    Button {
                        if current(edit) { fade = value }
                    } label: {
                        if fade == value { Label("\(value) 秒", systemImage: "checkmark") } else { Text("\(value) 秒") }
                    }
                }
            }
        } label: {
            if let date = engine.countdown {
                Text(date, style: .timer).monospacedDigit().fixedSize()
            } else {
                Label(engine.afterCurrent ? "播完暂停" : "定时", systemImage: "moon.zzz")
            }
        }.accessibilityLabel("定时关闭")
        .disabled(edit == nil)
        .onChange(of:edit) { _,value in
            guard editing != value else { return }
            editingMinutes = false
            editingFade = false
            editing = nil
        }
        .sheet(isPresented:$editingMinutes) { customTimer }
        .alert("淡出时间",isPresented:$editingFade) {
            TextField("秒数",text:$fadeText).keyboardType(.numberPad)
            Button("取消",role:.cancel) {}
            Button("保存") {
                if current(editing),fadeOn,let seconds = SleepTimer.parseFade(fadeText) { fade = seconds }
            }.disabled(!current(editing) || !fadeOn || SleepTimer.parseFade(fadeText) == nil)
        } message: {
            Text("输入 \(SleepTimer.minFade) 至 \(SleepTimer.maxFade) 之间的整数。定时结束前，声音会在这段时间内逐渐变小。")
        }
    }
}

struct WeakPlaybackBanner:View {
    let engine:Transport
    @AppStorage("weakPlaybackPrompt") private var enabled = true
    private func title(_ reason:WeakPlayback.Reason) -> String {
        switch reason {
        case .long: return "缓冲时间较长"
        case .frequent(let count): return "近期已缓冲 \(count) 次"
        }
    }
    var body:some View {
        if enabled,let offer = engine.weakOffer,engine.ready,engine.error == nil,!engine.controlsLocked,
           !engine.inPictureInPicture,engine.storyPrompt == nil,engine.feedback == nil,engine.dragPreview == nil,
           engine.lastSponsorSkip == nil,engine.sponsorMarker == nil,engine.recoveryMessage == nil {
            HStack(spacing:0) {
                Button {
                    engine.answerWeakOffer(offer,accept:true)
                } label: {
                    VStack(alignment:.leading,spacing:1) {
                        Text(title(offer.reason)).font(.caption)
                        Text("切至 \(engine.qualityTitle(offer.quality))").font(.caption.bold())
                    }
                    .lineLimit(1).minimumScaleFactor(0.8).padding(.leading,12).padding(.trailing,4)
                    .frame(minHeight:44).contentShape(Rectangle())
                }.accessibilityIdentifier("pai-weak-network-lower")
                Button { engine.answerWeakOffer(offer,accept:false) } label: {
                    Image(systemName:"xmark").font(.caption.bold()).frame(width:44,height:44).contentShape(Rectangle())
                }.accessibilityLabel("关闭降画质提示").accessibilityIdentifier("pai-weak-network-close")
            }
            .buttonStyle(.plain).foregroundStyle(.white)
            .background(.black.opacity(0.82),in:.rect(cornerRadius:12))
            .padding(.trailing,10).padding(.top,48)
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topTrailing)
        }
    }
}

struct RateAction: View {
    let engine: Transport
    var named = false
    @AppStorage("rateOptions") private var options = ""
    var body: some View {
        let source = engine.source?.key
        Menu {
            ForEach(RateChoices.display(RateChoices.options(options),current:engine.rate), id: \.self) { value in
                Button {
                    guard source != nil,engine.source?.key == source,!named || engine.inFullScreen,
                          engine.ready,!engine.controlsLocked,engine.storyPrompt == nil else { return }
                    engine.speed(value)
                } label: {
                    if engine.rate == value { Label(String(format: "%g×", value), systemImage: "checkmark") }
                    else { Text(String(format: "%g×", value)) }
                }.disabled(engine.rate == value)
            }
        } label: {
            let value = String(format: "%g×", engine.rate)
            if named { Label("播放倍速 · " + value,systemImage:"speedometer") }
            else { Text(value).monospacedDigit().fontWeight(.semibold) }
        }.accessibilityLabel("播放倍速").accessibilityValue(Text(String(format:"%g×",engine.rate)))
    }
}

// VideoActionSection and VideoActionCountText: real total counts are shown
// separately from the signed-in viewer's selected state. Missing or invalid
// counts fall back to the action name instead of fabricating zero.
struct VideoActionBar: View {
    let stats: VideoActionStats?
    let liked: Bool?
    let disliked: Bool?
    let dislikeEnabled: Bool
    let favorited: Bool?
    let coined: Bool
    let later: Bool
    let saved: Bool
    let fetching: Bool
    let enabled: Bool
    let likeEnabled: Bool
    let coinEnabled: Bool
    let favoriteEnabled: Bool
    let laterEnabled: Bool
    let cacheEnabled: Bool
    let shareURL: URL?
    var onShare:(() -> Void)? = nil
    @State private var charging = false
    var actionIdentity = ""
    let onLike: () -> Void
    let onTriple: () -> Void
    let onDislike: () -> Void
    let onCoin: () -> Void
    let onFavorite: () -> Void
    let onComment: () -> Void
    let onLater: () -> Void
    let onNote: () -> Void
    let onCache: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var columns: [GridItem] {
        Array(repeating:GridItem(.flexible(minimum:44),spacing:4,alignment:.top),
              count:typeSize.isAccessibilitySize ? 2 : 4)
    }
    private func metric(_ field:VideoActionField,fallback:String) -> String {
        stats?.text(for:field,fallback:fallback) ?? fallback
    }
    private func face(_ text:String,_ icon:String,_ active:Bool) -> some View {
        VStack(spacing:5) {
            Image(systemName:icon).font(.system(size:19,weight:.semibold)).frame(height:23)
                .foregroundStyle(active ? Color.accentColor : Color.primary)
            Text(text).font(.caption2.weight(.medium)).monospacedDigit()
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1).minimumScaleFactor(0.72).allowsTightening(true)
                .foregroundStyle(active ? Color.accentColor : Color.primary)
        }.frame(maxWidth:.infinity,minHeight:54).padding(.horizontal,2).contentShape(Rectangle())
    }
    private func item(_ id:String,_ label:String,_ text:String,_ icon:String,
                      active:Bool = false,selected:Bool = false,enabled:Bool = true,
                      action:@escaping () -> Void) -> some View {
        Button(action:action) {
            face(text,icon,active).overlay(alignment:.top) {
                if id == "pai-action-coin" || id == "pai-action-favorite" {
                    VideoChargeRing(active:charging).frame(width:32,height:32)
                }
            }
        }
            .buttonStyle(.plain).disabled(!enabled)
            .accessibilityIdentifier(id)
            .accessibilityLabel(label)
            .accessibilityValue(text)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
    var body: some View {
        let shareText = metric(.share,fallback:"分享")
        VStack(spacing:2) {
            LazyVGrid(columns:columns,alignment:.center,spacing:2) {
                let text = metric(.like,fallback:"点赞")
                ZStack {
                    face(text,liked == true ? "hand.thumbsup.fill" : "hand.thumbsup",liked == true)
                        .opacity(enabled && likeEnabled ? 1 : 0.45)
                        .accessibilityHidden(true).allowsHitTesting(false)
                    VideoLikeControl(enabled:enabled && likeEnabled,selected:liked == true,
                                     count:text,tap:onLike,triple:onTriple,charging:$charging)
                        .id(actionIdentity)
                        .overlay(alignment:.top) { VideoChargeRing(active:charging).frame(width:32,height:32) }
                }
                .frame(maxWidth:.infinity,minHeight:54)
                item("pai-action-coin","投币",metric(.coin,fallback:"投币"),
                     coined ? "bitcoinsign.circle.fill" : "bitcoinsign.circle",
                     active:coined,selected:coined,enabled:enabled && coinEnabled,action:onCoin)
                item("pai-action-favorite","收藏",metric(.favorite,fallback:"收藏"),
                     favorited == true ? "star.fill" : "star",
                     active:favorited == true,selected:favorited == true,enabled:enabled && favoriteEnabled,action:onFavorite)
                item("pai-action-comment","评论",metric(.reply,fallback:"评论"),"bubble.left",
                     enabled:enabled,action:onComment)
            }
            let count = typeSize.isAccessibilitySize ? 2 : (shareURL == nil ? 4 : 5)
            let secondary = Array(repeating:GridItem(.flexible(minimum:44),spacing:4,alignment:.top),count:count)
            LazyVGrid(columns:secondary,alignment:.center,spacing:2) {
                item("pai-action-dislike","点踩",disliked == true ? "已踩" : "点踩",
                     disliked == true ? "hand.thumbsdown.fill" : "hand.thumbsdown",
                     active:disliked == true,selected:disliked == true,enabled:enabled && dislikeEnabled,action:onDislike)
                if let onShare {
                    Button(action:onShare) { face(shareText,"square.and.arrow.up",false) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("pai-action-share")
                        .accessibilityLabel("分享")
                        .accessibilityValue(shareText)
                        .accessibilityHint("打开链接和卡片分享")
                } else if let shareURL {
                    ShareLink(item:shareURL) { face(shareText,"square.and.arrow.up",false) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("pai-action-share")
                        .accessibilityLabel("分享")
                        .accessibilityValue(shareText)
                        .accessibilityHint("分享当前视频")
                }
                item("pai-action-later","稍后看",later ? "已添加" : "稍后看",
                     later ? "clock.fill" : "clock",
                     active:later,selected:later,enabled:enabled && laterEnabled,action:onLater)
                item("pai-action-note","笔记","笔记","square.and.pencil",
                     enabled:enabled,action:onNote)
                item("pai-action-cache","缓存",saved ? "已缓存" : fetching ? "缓存中" : "缓存",
                     saved ? "checkmark.circle.fill" : "arrow.down.to.line",
                     active:saved,selected:saved,enabled:enabled && cacheEnabled,action:onCache)
            }
        }
        .padding(.vertical,4).padding(.horizontal,2)
        .background(.quaternary.opacity(0.55),in:.rect(cornerRadius:16))
    }
}

// Shared title details stay expanded or collapsed when the player switches tabs.
struct VideoIntroduction:View {
    let item:Media
    let text:AttributedString
    let tags:[DetailTag]
    @Binding var choice:Bool?
    @Binding var tagBounds:CGRect
    @Binding var route:DescriptionDestination?
    var videoCode:String? = nil
    var openSong:((DetailTag) -> Void)? = nil
    @State private var copiedCode:String?
    @State private var measuredIntro:IntroTextLayout?
    @AppStorage("videoInfoDefaultExpanded") private var expandByDefault = false
    private func chip(_ tag:DetailTag) -> some View {
        HStack(spacing:4) {
            if tag.isBGM { Image(systemName:"music.note") }
            if tag.isBGM,tag.title.hasPrefix("发现") {
                Text("BGM：" + String(tag.title.dropFirst(2)).trimmed)
            } else { Text((tag.isBGM ? "" : "#") + tag.title) }
        }.lineLimit(1).font(.footnote).padding(.horizontal,10).padding(.vertical,6)
            .background(.quaternary,in:Capsule()).frame(minHeight:44)
    }
    private var expanded:Binding<Bool> {
        Binding(get:{
            choice ?? VideoInfoPolicy.initialExpanded(hasDescription:!text.characters.isEmpty,
                                                       hasTags:!tags.isEmpty,defaultExpanded:expandByDefault)
        },set:{ choice = $0 })
    }

    var body:some View {
        if !text.characters.isEmpty || !tags.isEmpty || videoCode != nil {
            Button {
                expanded.wrappedValue.toggle()
            } label: {
                HStack(spacing:8) {
                    Label(tags.isEmpty ? "视频简介" : (text.characters.isEmpty ? "视频标签" : "简介和标签"),
                          systemImage:"text.alignleft")
                    Spacer()
                    Image(systemName:expanded.wrappedValue ? "chevron.up" : "chevron.down").font(.caption.bold())
                }.font(.subheadline.weight(.medium)).frame(minHeight:44).contentShape(Rectangle())
            }.buttonStyle(.plain)
            .accessibilityIdentifier("player-info-toggle")
            .accessibilityValue(expanded.wrappedValue ? "已展开" : "已收起")
            if expanded.wrappedValue {
                VStack(alignment:.leading,spacing:12) {
                    if let videoCode,videoCode == item.bv {
                        Button {
                            UIPasteboard.general.string = videoCode
                            copiedCode = videoCode
                            AccessibilityNotification.Announcement("已复制 BV 号").post()
                        } label: {
                            Label(copiedCode == videoCode ? "已复制 " + videoCode : videoCode,
                                  systemImage:copiedCode == videoCode ? "checkmark" : "doc.on.doc")
                                .font(.footnote.monospacedDigit()).frame(minHeight:42)
                        }
                        .accessibilityIdentifier("video-copy-bvid")
                        .accessibilityLabel("复制 BV 号 " + videoCode)
                        .task(id:copiedCode) {
                            guard copiedCode == videoCode else { return }
                            do { try await Task.sleep(for:.seconds(2)) } catch { return }
                            if copiedCode == videoCode { copiedCode = nil }
                        }
                    }
                    if !text.characters.isEmpty {
                        IntroPassage(text:text,measurement:$measuredIntro)
                            .frame(maxWidth:.infinity,alignment:.leading)
                            .readingFrame { DetailReadingFrames(body:$0,layout:measuredIntro) }
                            .environment(\.openURL,OpenURLAction { url in
                                if let target = DescriptionDestination(url) {
                                    route = target
                                    return .handled
                                }
                                guard let safe = url.absoluteString.secureURL else { return .discarded }
                                return .systemAction(safe)
                            })
                    }
                    if !tags.isEmpty {
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach(tags) { tag in
                                    if !tag.isBGM {
                                        NavigationLink { TagVideos(tag:tag.title) } label: { chip(tag) }
                                    } else if !tag.music.isEmpty,let openSong {
                                        Button { openSong(tag) } label: { chip(tag) }
                                    } else if !tag.music.isEmpty {
                                        NavigationLink { SongDetail(track:tag.track,item:item) } label: { chip(tag) }
                                    } else if let url = tag.link {
                                        Link(destination:url) { chip(tag) }
                                    }
                                }
                            }
                        }.scrollIndicators(.hidden)
                        .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action: { tagBounds = $0 }
                        .onDisappear { tagBounds = .zero }
                    }
                }.font(.subheadline)
            }
        }
    }
}

private struct ActionConfirmation:Identifiable {
    let id = UUID()
    let target:String
    let message:String
    var like = false
}

private struct ActionFeedback:View {
    let confirmation:ActionConfirmation
    let expanded:Bool
    var body:some View {
        GeometryReader { geo in
            let bottom = expanded ? 108.0 : 16.0
            let placement = confirmation.like ? VideoInfoPolicy.likeBurst(bottomInset:bottom) :
                VideoInfoPolicy.feedbackPlacement(fullscreen:expanded,landscape:geo.size.width > geo.size.height,bottomInset:bottom)
            Label(confirmation.message,systemImage:confirmation.like ? "hand.thumbsup.fill" : "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold)).lineLimit(2)
                .padding(.horizontal,16).padding(.vertical,10)
                .background(.regularMaterial,in:Capsule())
                .shadow(color:.black.opacity(0.12),radius:6,y:2)
                .padding(.bottom,min(CGFloat(placement.bottomInset),geo.size.height * 0.45))
                .padding(.horizontal,CGFloat(placement.sideInset))
                .frame(maxWidth:.infinity,maxHeight:.infinity,
                       alignment:placement.anchor == .bottomTrailing ? .bottomTrailing : .bottom)
        }.allowsHitTesting(false)
    }
}

// Attach only to the scrolling detail body. A simultaneous DragGesture
// would also scroll or fold the list during a claimed bottom-edge return.
@MainActor private final class DetailReturnRecognizer:UIGestureRecognizer {
    var region:FreeDragReturn.Region?
    var paging = false
    private var finger:UITouch?
    private(set) var track:FreeDragReturn.Track?
    // Content paging owns the horizontal path to an adjacent tab. A swipe
    // out of the tab range can still become a free-drag return.
    override func shouldRequireFailure(of other:UIGestureRecognizer) -> Bool {
        other is DetailPagingRecognizer && other.isEnabled
    }

    // Only the detail list waits for direction arbitration. Yield immediately
    // in nested chapter/tag/part rows, system back edges and editable controls.
    override func shouldBeRequiredToFail(by other:UIGestureRecognizer) -> Bool {
        guard isEnabled,let scroll = other.view as? UIScrollView,
              scroll.panGestureRecognizer === other else { return false }
        return scroll.alwaysBounceVertical || scroll.contentSize.height > scroll.bounds.height
    }
    private func abort() {
        state = state == .possible ? .failed : .cancelled
    }
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent) {
        guard finger == nil,touches.count == 1,let touch = touches.first,let region,
              !DetailPagingRecognizer.yields(touch,through:view) else { abort(); return }
        guard let sample = FreeDragReturn.Track(region:region,down:touch.location(in:nil),time:touch.timestamp) else {
            abort()
            return
        }
        finger = touch
        track = sample
    }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent) {
        guard let finger,touches.contains(finger),var sample = track,
              sample.region.owner == region?.owner else { abort(); return }
        let point = finger.location(in:nil)
        if paging,sample.anchor == nil {
            let x = point.x-sample.down.x,y = point.y-sample.down.y
            if DetailPagingPolicy.yieldsReturn(x:x,y:y) { abort(); return }
            if DetailPagingPolicy.direction(x:x,y:y) == .pending { return }
        }
        let decision = sample.move(point,time:finger.timestamp)
        track = sample
        switch decision {
        case .claim: state = state == .possible ? .began : .changed
        case .yield: abort()
        case .continueDrag: break
        }
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent) {
        guard let finger,touches.contains(finger),var sample = track,
              sample.region.owner == region?.owner,
              sample.end(finger.location(in:nil),time:finger.timestamp) else { abort(); return }
        track = sample
        state = .ended
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent) { abort() }
    override func reset() {
        super.reset()
        finger = nil
        track = nil
    }
}

private struct DetailReturnGesture:UIGestureRecognizerRepresentable {
    let region:FreeDragReturn.Region?
    let paging:Bool
    let action:(FreeDragReturn.Track,UIGestureRecognizer.State) -> Void
    func makeUIGestureRecognizer(context:Context) -> DetailReturnRecognizer {
        let recognizer = DetailReturnRecognizer(target:nil,action:nil)
        recognizer.cancelsTouchesInView = true
        recognizer.region = region
        recognizer.paging = paging
        recognizer.isEnabled = region != nil
        return recognizer
    }
    func updateUIGestureRecognizer(_ recognizer:DetailReturnRecognizer,context:Context) {
        recognizer.region = region
        recognizer.paging = paging
        if recognizer.isEnabled != (region != nil) { recognizer.isEnabled = region != nil }
    }
    func handleUIGestureRecognizerAction(_ recognizer:DetailReturnRecognizer,context:Context) {
        if let track = recognizer.track { action(track,recognizer.state) }
    }
}

// A tab strip which fits its row selects continuously under the finger.
// Give up before recognition on vertical drags and at the system back edge.
@MainActor private final class DetailTabRecognizer:UIGestureRecognizer {
    var region:DetailTabDrag.Region?
    var selected = 0
    private var finger:UITouch?
    private var track:DetailTabDrag?
    private(set) var selection:Int?
    override func shouldBeRequiredToFail(by other:UIGestureRecognizer) -> Bool {
        guard isEnabled,let container = other.view,view?.isDescendant(of:container) == true,
              !(other is UIScreenEdgePanGestureRecognizer) else { return false }
        return other is UIPanGestureRecognizer || other is DetailReturnRecognizer
    }
    private func abort() {
        selection = nil
        state = state == .possible ? .failed : .cancelled
    }
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent) {
        guard finger == nil,touches.count == 1,let touch = touches.first,let region,
              let sample = DetailTabDrag(region:region,down:touch.location(in:nil),selected:selected)
        else { abort(); return }
        finger = touch
        track = sample
    }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent) {
        guard let finger,touches.contains(finger),var sample = track else { abort(); return }
        let decision = sample.move(finger.location(in:nil),within:region)
        track = sample
        switch decision {
        case .waitForDirection:break
        case .surrender:abort()
        case .claim(let id):
            selection = id
            state = state == .possible ? .began : .changed
        }
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent) {
        guard let finger,touches.contains(finger),let track,track.dragging,track.region == region
        else { abort(); return }
        selection = nil
        state = .ended
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent) { abort() }
    override func reset() {
        super.reset()
        finger = nil
        track = nil
        selection = nil
    }
}

private struct DetailTabGesture:UIGestureRecognizerRepresentable {
    let region:DetailTabDrag.Region?
    let selected:Int
    let select:(Int) -> Void
    func makeUIGestureRecognizer(context:Context) -> DetailTabRecognizer {
        let recognizer = DetailTabRecognizer(target:nil,action:nil)
        recognizer.cancelsTouchesInView = true
        updateUIGestureRecognizer(recognizer,context:context)
        return recognizer
    }
    func updateUIGestureRecognizer(_ recognizer:DetailTabRecognizer,context:Context) {
        recognizer.region = region
        recognizer.selected = selected
        if recognizer.isEnabled != (region != nil) { recognizer.isEnabled = region != nil }
    }
    func handleUIGestureRecognizerAction(_ recognizer:DetailTabRecognizer,context:Context) {
        guard recognizer.state == .began || recognizer.state == .changed,
              recognizer.region == region,let id = recognizer.selection else { return }
        select(id)
    }
}

private struct DetailTabSpans:PreferenceKey {
    static let defaultValue:[Int:ClosedRange<CGFloat>] = [:]
    static func reduce(value:inout [Int:ClosedRange<CGFloat>],nextValue:() -> [Int:ClosedRange<CGFloat>]) {
        value.merge(nextValue()) { _,new in new }
    }
}

private struct DetailTabStrip:ViewModifier {
    let owner:String?
    let mode:LargeScreenDetailPolicy.Mode
    let host:CGRect
    let rtl:Bool
    let selected:Int
    let select:(Int) -> Void
    @State private var spans = DetailTabSpans.defaultValue
    func body(content:Content) -> some View {
        let region = owner.map { DetailTabDrag.Region(owner:$0,mode:mode,host:host,rtl:rtl,spans:spans) }
        content.contentShape(Rectangle())
            .onPreferenceChange(DetailTabSpans.self) { spans = $0 }
            .gesture(DetailTabGesture(region:region,selected:selected,select:select))
    }
}

private struct DetailDragTransform:ViewModifier {
    let motion:FreeDragReturn.Motion
    func body(content:Content) -> some View {
        TimelineView(.animation(paused:motion.release == nil)) { _ in
            let pose = motion.sample(now:ProcessInfo.processInfo.systemUptime)
            content
                .clipShape(RoundedRectangle(cornerRadius:CGFloat(22 * pose.rounding),style:.continuous))
                .scaleEffect(CGFloat(pose.scale))
                .rotationEffect(.degrees(pose.tilt))
                .offset(x:CGFloat(pose.x),y:CGFloat(pose.y))
        }
    }
}

// GestureLevelOverlay.SwipeToFullscreenHint. Track displacement in a
// small overlay so dragging does not invalidate the whole playback page.
@MainActor @Observable private final class WindowSwipeFeedback {
    var hint:PlayerWindowSwipe.Hint?
}

private struct WindowSwipeOverlay:View {
    let feedback:WindowSwipeFeedback
    var body:some View {
        if let hint = feedback.hint,hint.progress > 0.01 {
            HStack(spacing:12) {
                ZStack {
                    Circle().stroke(.white.opacity(0.25),lineWidth:3)
                    Circle().trim(from:0,to:CGFloat(hint.progress))
                        .stroke(.white,style:StrokeStyle(lineWidth:3,lineCap:.round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName:hint.up ? "arrow.up" : "arrow.down").font(.subheadline.bold())
                }.frame(width:34,height:34)
                Text((hint.commit ? "松手" : (hint.up ? "上滑" : "下滑")) + hint.title)
                    .font(.subheadline.weight(.medium)).lineLimit(2)
            }
            .foregroundStyle(.white)
            .padding(.horizontal,16).padding(.vertical,12)
            .background(.black.opacity(0.78),in:.capsule)
            .accessibilityIdentifier("player-window-swipe")
            .allowsHitTesting(false)
        }
    }
}

// Scope the display clock to the actual navigation child. SwiftUI
// onAppear can run during the push, well before it owns the visible page.
private struct DetailEntryClock:UIViewControllerRepresentable {
    let running:Bool
    let tracksEntry:Bool
    let backTransition:@MainActor (DetailBackFreeze.Event) -> Void
    let visibility:@MainActor (UUID,Bool) -> Void
    let tick:@MainActor (UUID) -> Bool
    final class Controller:UIViewController {
        var config:DetailEntryClock?
        private var visit:UUID?
        private var link:CADisplayLink?
        private var pendingBack:UUID?
        private func beginBackIfNeeded() {
            guard pendingBack == nil,let config,let transition = transitionCoordinator,
                  transition.initiallyInteractive,let from = transition.viewController(forKey:.from) else { return }
            // Ignore a presentation over the video and interactive pushes
            // in another navigation column. Do not replace the system delegate.
            var cursor = parent
            while let node = cursor,node !== from { cursor = node.parent }
            guard cursor === from else { return }
            let edge = navigationController?.interactivePopGestureRecognizer?.state
            guard from.isMovingFromParent || from.isBeingDismissed || edge == .began || edge == .changed else { return }
            let id = UUID()
            let send = config.backTransition
            send(.began(id))
            // The completion, unlike notifyWhenInteractionChanges, includes
            // the spring that returns a cancelled page to its former position.
            let registered = transition.animate(alongsideTransition:nil) { context in
                send(.completed(id,cancelled:context.isCancelled))
            }
            if !registered { pendingBack = id }
        }
        func finishBack(cancelled:Bool) {
            guard let id = pendingBack else { return }
            pendingBack = nil
            config?.backTransition(.completed(id,cancelled:cancelled))
        }
        override func loadView() {
            view = UIView()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }
        override func viewDidAppear(_ animated:Bool) {
            super.viewDidAppear(animated)
            finishBack(cancelled:true)
            let id = visit ?? UUID()
            visit = id
            if config?.tracksEntry == true { config?.visibility(id,true) }
            refresh()
        }
        override func viewWillDisappear(_ animated:Bool) {
            super.viewWillDisappear(animated)
            beginBackIfNeeded()
            stop()
            if let visit,config?.tracksEntry == true { config?.visibility(visit,false) }
            visit = nil
        }
        override func viewDidDisappear(_ animated:Bool) {
            super.viewDidDisappear(animated)
            finishBack(cancelled:false)
        }
        func stop() {
            link?.invalidate()
            link = nil
        }
        func refresh() {
            guard visit != nil,config?.running == true else { stop(); return }
            guard link == nil else { return }
            let driver = CADisplayLink(target:self,selector:#selector(step(_:)))
            link = driver
            driver.add(to:.main,forMode:.common)
        }
        @objc private func step(_ driver:CADisplayLink) {
            guard link === driver,let visit,let config,config.running else { stop(); return }
            guard viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
                  !isBeingDismissed,!isMovingFromParent,transitionCoordinator == nil else { return }
            if let top = navigationController?.topViewController {
                var host:UIViewController? = parent
                while let controller = host,controller !== top { host = controller.parent }
                guard host === top else { return }
            }
            if !config.tick(visit) { stop() }
        }
    }
    func makeUIViewController(context:Context) -> Controller {
        let controller = Controller()
        controller.config = self
        return controller
    }
    func updateUIViewController(_ controller:Controller,context:Context) {
        controller.config = self
        controller.refresh()
    }
    static func dismantleUIViewController(_ controller:Controller,coordinator:()) {
        controller.stop()
        controller.finishBack(cancelled:false)
        controller.config = nil
    }
}

// CreatorTeamSection. Every participant owns a separate relation. A menu
// opened for an old part or account cannot be used for another member.
private struct VideoMemberChip:View {
    let member:EpisodeGuide.Contributor
    let engine:Transport
    let mediaKey:String
    let seat:UUID
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privacyMode = false
    @State private var pending:MemberFollow.Action?

    private var available:Bool {
        phase == .active && library.ready && library.activeVideo === engine && engine.seat.detail == seat &&
        engine.source?.key == mediaKey && engine.regularEpisodes && engine.ready && !engine.busy &&
        engine.detailConfirmed && engine.error == nil && !engine.offline && !engine.inFullScreen &&
        !engine.storySwitching && engine.storyPrompt == nil && !engine.controlsLocked &&
        !engine.inPictureInPicture && !engine.requestingPicture && !library.privacy.locked &&
        !privacyMode && !library.showLogin
    }
    private var target:MemberFollow.Target? {
        guard available,let source = engine.source,library.historyScope.primary == library.account?.id
        else { return nil }
        return MemberFollow.Target(engine.episodeGuide,source:source,mid:member.id,
                                   scope:library.historyScope,offline:engine.offline)
    }
    private func submit(_ request:MemberFollow.Action,confirmed:Bool) {
        guard request.target == target,request == library.memberFollows.action(request.target),
              !request.unfollow || confirmed else { return }
        Task { @MainActor in
            guard request.target == target else { return }
            _ = await library.changeMemberFollow(request,confirmed:confirmed)
        }
    }
    @ViewBuilder private func controls(_ visit:MemberFollow.Target) -> some View {
        let state = library.memberFollows.state(visit)
        switch state {
        case .loading,.writing:
            ProgressView().accessibilityLabel(Text(state == .writing ? "正在更新关注状态" : "正在读取关注状态"))
        case .blocked: Text("已拉黑").foregroundStyle(.secondary)
        case .quiet: Text("悄悄关注").foregroundStyle(.secondary)
        case .unknown,.failed:
            Button(state == .failed ? "重新查询" : "查询状态") {
                guard visit == target else { return }
                Task { await library.loadMemberFollow(visit) }
            }.accessibilityLabel("查询\(member.author.name)的关注状态")
        case .notFollowing,.mutual,.following:
            if let request = library.memberFollows.action(visit) {
                let label = state == .mutual ? "互相关注" : request.unfollow ? "已关注" : "关注"
                Button(label) {
                    guard request.target == target,request == library.memberFollows.action(visit) else { return }
                    if request.unfollow { pending = request }
                    else { submit(request,confirmed:false) }
                }
                .accessibilityLabel(Text((request.unfollow ? "取消关注" : "关注") + member.author.name))
                .accessibilityValue(Text(label))
                .accessibilityIdentifier("pai-team-follow-\(member.id)")
            }
        }
    }
    var body:some View {
        let visit = target
        HStack(spacing:7) {
            NavigationLink(value:member.author) {
                HStack(spacing:5) {
                    VideoOwnerFace(face:library.privacy.locked ? nil : CreatorAppearance.image(member.author.avatar),
                                   appearance:member.appearance,allowPendant:false,cachedOnly:!available)
                        .accessibilityHidden(true)
                    VStack(alignment:.leading,spacing:3) {
                        VideoOwnerName(name:member.author.name,appearance:member.appearance)
                        Text(member.role).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth:156,alignment:.leading)
                }.fixedSize(horizontal:true,vertical:false)
            }.buttonStyle(.plain)
            if let visit { controls(visit) }
            else if available,library.account == nil {
                Button("关注") {
                    guard available,library.account == nil else { return }
                    library.showLogin = true
                }.accessibilityHint("请先登录")
            } else if library.account?.id == member.id { Text("我").foregroundStyle(.secondary) }
        }
        .buttonStyle(.bordered).controlSize(.small).font(.footnote)
        .task(id:visit) {
            guard let visit,visit == target else { return }
            await library.loadMemberFollow(visit)
        }
        .onChange(of:visit) { _,_ in pending = nil }
        .onChange(of:library.lastCreatorChange?.id) {
            guard library.lastCreatorChange?.mid == member.id,let visit,visit == target else { return }
            pending = nil
            Task { await library.loadMemberFollow(visit) }
        }
        .onChange(of:visit.flatMap { library.memberFollows.action($0) }) { _,next in
            if pending != next { pending = nil }
        }
        .confirmationDialog("取消关注这位创作成员？",isPresented:Binding(get:{ pending != nil },set:{
            if !$0 { pending = nil }
        }),titleVisibility:.visible,presenting:pending) { request in
            Button("取消关注「\(member.author.name)」",role:.destructive) { submit(request,confirmed:true) }
            Button("保留关注",role:.cancel) {}
        }
    }
}

private struct VideoOwnerName:View {
    let name:String
    let appearance:CreatorAppearance?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    var body:some View {
        let annual = appearance?.annual == true
        HStack(spacing:3) {
            Text(name).font(.subheadline.bold()).lineLimit(1)
                .foregroundStyle(annual && contrast != .increased ?
                                 Color(pai:scheme == .dark ? 0xD44E7D : 0xFF6699) : Color.primary)
            if annual && (differentiate || contrast == .increased) {
                Text("年").font(.caption2.bold()).foregroundStyle(.primary)
                    .padding(.horizontal,3).overlay { RoundedRectangle(cornerRadius:3).stroke() }
            }
        }
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(Text(name))
        .accessibilityValue(Text(appearance?.description ?? ""))
    }
}

private struct VideoOwnerFace:View {
    let face:URL?
    let appearance:CreatorAppearance?
    let allowPendant:Bool
    let cachedOnly:Bool
    private struct FaceKey:Equatable {
        let url:URL?
        let cachedOnly:Bool
    }
    @Environment(\.colorScheme) private var scheme
    @State private var portrait:(URL,UIImage)?
    @State private var frameImage:(URL,UIImage)?
    private var pendant:URL? { allowPendant ? appearance?.pendant : nil }
    @ViewBuilder private func badge(_ mark:CreatorAppearance.Mark) -> some View {
        ZStack {
            Circle().fill(Color.paper)
            if mark == .vip {
                Circle().fill(Color(pai:scheme == .dark ? 0xD44E7D : 0xFF6699)).padding(1)
                Text("大").font(.system(size:9,weight:.bold)).foregroundStyle(.white)
            } else {
                Image(systemName:"bolt.fill").font(.system(size:12,weight:.bold))
                    .foregroundStyle(Color(pai:mark == .personal ? 0xFFCC00 : 0x40C4FF))
            }
        }.frame(width:15,height:15)
    }
    var body:some View {
        // Scale the face only after a frame has actually decoded. A failed,
        // cancelled or stale download must leave a full-size avatar.
        let frame = frameImage.flatMap { $0.0 == pendant && portrait?.0 == face && face != nil ? $0.1 : nil }
        let side:CGFloat = frame == nil ? 38 : 38 * 0.72
        ZStack {
            Circle().fill(.quaternary)
                .overlay {
                    if let portrait,portrait.0 == face {
                        Image(uiImage:portrait.1).resizable().scaledToFill()
                    } else {
                        Image(systemName:"person.fill").font(.body).foregroundStyle(.secondary)
                    }
                }
                .frame(width:side,height:side).clipShape(Circle())
            if let frame { Image(uiImage:frame).resizable().scaledToFit() }
        }
        .frame(width:38,height:38)
        .overlay(alignment:.bottomTrailing) { if let mark = appearance?.mark { badge(mark) } }
        .frame(width:44,height:44).contentShape(Rectangle())
        .task(id:FaceKey(url:face,cachedOnly:cachedOnly)) {
            guard let face else { portrait = nil; return }
            guard portrait?.0 != face else { return }
            if let picture = await CardImages.shared.image(face,pixels:128,creator:true,cachedOnly:cachedOnly),!Task.isCancelled {
                portrait = (face,picture)
            }
        }
        .task(id:pendant) {
            guard let pendant else { frameImage = nil; return }
            guard frameImage?.0 != pendant else { return }
            if let picture = await CardImages.shared.image(pendant,pixels:128,creator:true),!Task.isCancelled {
                frameImage = (pendant,picture)
            }
        }
    }
}

struct DetailPlayer: View {
    let item: Media
    var jump: Int? = nil
    var playlist:[Media] = []
    var watchLater = false
    var firstPlay: Bool? = nil
    @Environment(Library.self) private var library
    @State private var engine:Transport
    @State private var token:UUID
    @State private var restoring:Bool
    @State private var entryWork:DetailEntryWork
    @State private var entryVisit:UUID?
    @State private var entryShown = false
    @State private var entryBodyPlaced = false
    @State private var entryPlayerPlaced = false
    @State private var miniRequest:Bool?
    private var exitSelection = PlaybackExitSelection()
    private var windowEntry:MiniPlayerMode.Entry {
        engine.sessionExit(exitSelection.value).miniMode.entry(
            supported:AVPictureInPictureController.isPictureInPictureSupported(),ready:engine.canRequestPicture)
    }
    private var preferPicture:Bool { windowEntry.showsSystem }
    private func requestWindow() {
        guard engine.seat.detail == token,engine.supportsMini,!leavingDetail else { return }
        switch windowEntry {
        case .picture:engine.requestPicture()
        case .unavailable:engine.explainPictureDelay()
        case .mini:leaveVideo(mini:true)
        }
    }
    private let exactEntry:Bool
    private let onlineEntry:Bool
    private let portraitCursor:PortraitMainPlayerSyncPolicy.Cursor?
    private let finishRestore:(() -> Void)?
    var portraitReturn:((Media,Double,Bool) -> Void)?
    init(item:Media,jump:Int? = nil,playlist:[Media] = [],watchLater:Bool = false,
         exactEntry:Bool = false,firstPlay:Bool? = nil,onlineEntry:Bool = false,resume:MiniResume? = nil,
         portraitCursor:PortraitMainPlayerSyncPolicy.Cursor? = nil,portraitReturn:((Media,Double,Bool) -> Void)? = nil,
         finishRestore:(() -> Void)? = nil) {
        self.exactEntry = exactEntry
        self.onlineEntry = onlineEntry
        self.portraitCursor = portraitCursor
        self.portraitReturn = portraitReturn
        self.item = item
        self.jump = jump
        self.playlist = playlist
        self.watchLater = watchLater
        self.firstPlay = firstPlay
        self.finishRestore = finishRestore
        _engine = State(initialValue:resume?.session.engine ?? Transport())
        _token = State(initialValue:resume?.id ?? UUID())
        _restoring = State(initialValue:resume != nil)
        _entryWork = State(initialValue:DetailEntryWork(stagger:item.kind == .video && item.episode == 0))
        _expanded = State(initialValue:resume?.expanded == true && (UserDefaults.standard.object(forKey:"paiSurface") as? Bool ?? true))
    }
    @State private var chat = LiveChat()
    @AppStorage("realTimeLive") private var realtime = true
    @Environment(\.scenePhase) private var phase
    @State private var requestedDetailArea:Int?
    @State private var detailTabTaps = VideoCommentPolicy.TabTaps()
    @State private var detailPagingHold:UUID?
    @AppStorage("tabletCommentPanelWidth") private var tabletSideWidth = 1
    @AppStorage("tabletCommentsFirst") private var tabletCommentsFirst = false
    @AppStorage(RelatedVisibility.key) private var showRelated = true
    @AppStorage(LocalCommentRules.storage) private var tabletCommentRules = Data()
    @State private var pinnedMotion = InlinePlayerMotion()
    @State private var pinnedReading = DetailReadingSession()
    private var area:Int {
        get { detailSection(detailLayout(playerHostSize).mode) }
        nonmutating set {
            // Programmatic jumps from actions and previews interrupt a pair.
            detailTabTaps = .init()
            requestedDetailArea = newValue
        }
    }
    private func detailTapTarget(_ id:Int,mode:LargeScreenDetailPolicy.Mode) -> VideoCommentPolicy.TabTaps.Target? {
        guard phase == .active,allowsDetailInput,!holdInlineReading,!engine.storySwitching,
              !engine.requestingPicture,!engine.live,!engine.controlsLocked,!returnVoiceOver,
              engine.seat.detail == token,engine.source?.key == entry.key else { return nil }
        let cursor:ObjectIdentifier?
        switch id {
        case 0 where mode.hasIntroTab: cursor = nil
        case 1:
            guard !commentSuppressesReturn,let page = currentDiscussion else { return nil }
            cursor = ObjectIdentifier(page.current)
        default:return nil
        }
        return .init(key:entry.key,session:library.historyScope.session,mode:mode,tab:id,cursor:cursor)
    }
    @State private var tabletUploads = TabletContentPolicy.Uploads()
    private func tabletTabs(_ mode:LargeScreenDetailPolicy.Mode) -> [TabletContentPolicy.Tab] {
        guard mode.side,entry.episode == 0,entry.aid > 0,!engine.offline,!engine.live,
              engine.detailConfirmed,!library.privacy.locked,engine.source?.key == entry.key else { return [] }
        return TabletContentPolicy.tabs(mode:mode,queue:!engine.playlist.isEmpty || !engine.upcoming.items.isEmpty,
                                        collection:engine.episodeGuide.hasCollection,mid:entry.mid)
    }
    private func detailSection(_ mode:LargeScreenDetailPolicy.Mode) -> Int {
        if let requestedDetailArea,let tab = TabletContentPolicy.Tab(rawValue:requestedDetailArea),
           tabletTabs(mode).contains(tab) { return tab.rawValue }
        let comments = !engine.offline && !engine.live && entry.aid > 0
        let chosen = mode.section(requestedDetailArea,commentsFirst:tabletCommentsFirst,comments:comments)
        return RelatedVisibility.section(chosen,visible:showRelated,comments:comments)
    }
    private func detailLayout(_ size:CGSize,forInline:Bool = false) -> LargeScreenDetailPolicy {
        var legacy:CGFloat?
        if engine.live || engine.offline || entry.episode != 0 || entry.aid <= 0 {
            let tablet = TabletVideoLayoutPolicy.resolve(widthDp:Int(size.width),heightDp:Int(size.height))
            legacy = min(CGFloat(tablet.infoMaxWidthDp),size.width * CGFloat(1 - tablet.primaryRatio))
        }
        let sideEnabled = InlineTheater.sidePanel(enabled:widePanel,phone:isPhoneStage,theater:theater,opened:theaterPanel)
        return .resolve(size,enabled:sideEnabled && (forInline || !expanded),vertical:inlinePresentation.vertical,
                        preset:.init(rawValue:tabletSideWidth) ?? .standard,legacy:legacy)
    }
    private var related:[Media] {
        guard showRelated,entryWork.relatedReady,engine.detailConfirmed,!engine.offline,!relatedKey.isEmpty,relatedKey == detailKey,relatedError == nil else { return [] }
        return engine.recommendations
    }
    @State private var chapterDrawer = false
    @State private var uploadDrawer = false
    @State private var drawerOpen = false
    @State private var commentsOpen = false
    @State private var commentsLeft = false
    @State private var landscapeBounds = false
    @State private var inlineReturn = InlineRotationReturn()
    private var expansionBinding:Binding<Bool> {
        Binding(get:{ expanded },set:{ requestExpansion($0) })
    }
    @State private var tabletMotion:TabletFullscreenMotion.Transition?
    @State private var tabletProgress:CGFloat = 1
    private var tabletSurface:TabletFullscreenMotion.Surface? {
        guard UIDevice.current.userInterfaceIdiom == .pad,custom,!portraitAction,!engine.portraitPager,
              !returningVideo,!leavingDetail,!selectingEpisode,!engine.dlna.active,phase == .active,
              !reduceReturnMotion,!steadyPlayer,!library.privacy.locked,!library.showLogin,
              ownsEntry,engine.ready,entry.episode == 0,!engine.usingProjection else { return nil }
        return engine.tabletSurface(for:entry.key,detail:token)
    }
    private func tabletTransition(_ next:Bool) -> TabletFullscreenMotion.Transition? {
        guard let surface = tabletSurface else { return nil }
        let size = playerHostSize
        let target = detailLayout(size,forInline:true)
        guard let rect = target.fullscreenOrigin(in:size,rightToLeft:returnLayout == .rightToLeft) else { return nil }
        let pane = inlinePane(size,expandedHeight:target.playerHeight,singleColumn:target.mode == .square,
                              stacked:target.mode == .square)
        guard !pane.folded,pane.progress == 0 else { return nil }
        guard let motion = TabletFullscreenMotion(key:entry.key,inline:rect,window:size,entering:next,
                                                   shared:true,reduced:false) else { return nil }
        return .init(motion:motion,surface:surface)
    }
    private func endTabletTransition() {
        guard tabletMotion != nil else { return }
        var transaction = Transaction(animation:nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            tabletMotion = nil
            tabletProgress = 1
        }
    }
    private func applyTabletTransition(_ next:Bool) {
        guard let motion = tabletTransition(next) else { endTabletTransition(); expanded = next; return }
        var transaction = Transaction(animation:nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            tabletMotion = motion
            tabletProgress = 0
            expanded = next
        }
    }
    private func activeTabletMotion(_ size:CGSize) -> TabletFullscreenMotion? {
        guard let transition = tabletMotion else { return nil }
        let target = detailLayout(size,forInline:true)
        let rect = target.fullscreenOrigin(in:size,rightToLeft:returnLayout == .rightToLeft)
        guard transition.active(on:tabletSurface,key:entry.key,size:size,inline:rect,expanded:expanded) else { return nil }
        return transition.motion
    }
    private func animateTablet(_ id:UUID?) async {
        guard let id else { return }
        await Task.yield()
        guard !Task.isCancelled,tabletMotion?.id == id else { return }
        guard let motion = activeTabletMotion(playerHostSize) else { endTabletTransition(); return }
        let stiffness:Double = motion.entering ? 420 : 460
        let spring = Animation.interpolatingSpring(mass:1,stiffness:stiffness,
            damping:2*stiffness.squareRoot(),initialVelocity:0)
        withAnimation(spring,completionCriteria:.removed) {
            tabletProgress = 1
        } completion: {
            if tabletMotion?.id == id { endTabletTransition() }
        }
    }
    @AppStorage(PlayerRotation.enabledKey) private var autoTurn = false
    @AppStorage(PlayerRotation.holdKey) private var stayHorizontal = false
    @AppStorage(PlayerRotation.sensitivityKey) private var turnPreset = 0
    @State private var rotationIntent = PlayerRotation()
    private var canObserveRotation:Bool {
        autoTurn && custom && phase == .active && UIDevice.current.userInterfaceIdiom == .phone &&
        PhoneExpansion.request(phoneMode,phone:true,portraitAction:portraitAction) == .horizontal &&
        !leavingDetail && !returningVideo && !engine.audioOnly && !engine.live && !engine.portraitPager &&
        engine.ready && engine.error == nil && !engine.controlsLocked && !engine.requestingPicture &&
        !engine.inPictureInPicture && !engine.usingProjection && !engine.dlna.active && !engine.dlna.busy &&
        !detailModal && !library.privacy.locked && !library.showLogin && library.activeVideo === engine
    }
    @MainActor private func followPhoneRotation() async {
        guard canObserveRotation else { return }
        let sensor = CMMotionManager()
        guard sensor.isAccelerometerAvailable else { return }
        sensor.accelerometerUpdateInterval = 0.1
        defer { sensor.stopAccelerometerUpdates() }
        var observing:PlayerRotation.Source?
        var lastSample:TimeInterval = -1
        while !Task.isCancelled {
            do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
            guard !Task.isCancelled else { return }
            // UIKit window focus, AVPlayer external playback and audio
            // interruptions can all change without a SwiftUI task restart.
            guard canObserveRotation,let host = engine.rotationHost,host.source.detail == token else {
                if observing != nil { sensor.stopAccelerometerUpdates(); observing = nil }
                continue
            }
            if observing != host.source {
                if observing != nil { sensor.stopAccelerometerUpdates() }
                observing = host.source
                var fresh = rotationIntent
                fresh.restartObservation()
                if fresh != rotationIntent { rotationIntent = fresh }
                // CMLogItem.timestamp and systemUptime use seconds since boot.
                // Discard cached samples from before the new focus interval.
                lastSample = ProcessInfo.processInfo.systemUptime
                sensor.startAccelerometerUpdates()
                continue
            }
            guard expanded == engine.inFullScreen,!inlineReturn.consumesBack,
                  engine.dragPreview == nil,!engine.heldRate.pressing,!engine.storySwitching,engine.storyPrompt == nil else {
                rotationIntent.cancelPending()
                continue
            }
            let scene = host.scene
            let now = ProcessInfo.processInfo.systemUptime
            let sensitivity = PlayerRotation.Sensitivity(rawValue:turnPreset) ?? .standard
            var next = rotationIntent
            let target:PlayerRotation.Target?
            if let sample = sensor.accelerometerData,sample.timestamp > lastSample {
                lastSample = sample.timestamp
                let g = sample.acceleration
                guard now-sample.timestamp < 0.4,let degrees = PlayerRotation.degrees(x:g.x,y:g.y,z:g.z) else {
                    rotationIntent.cancelPending()
                    continue
                }
                target = next.update(degrees,expanded:expanded,hold:stayHorizontal,sensitivity:sensitivity,now:now)
            } else {
                target = next.reconsider(expanded:expanded,hold:stayHorizontal,sensitivity:sensitivity,now:now)
            }
            if next != rotationIntent { rotationIntent = next }
            guard let target else { continue }
            if target == .upright {
                requestExpansion(false,sensor:true)
            } else {
                let side:UIInterfaceOrientationMask = target == .topRight ? .landscapeLeft : .landscapeRight
                if expanded {
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations:side)) { _ in }
                } else {
                    engine.sensorLandscape = (side,host.source)
                    requestExpansion(true,sensor:true)
                }
            }
        }
    }
    private func requestExpansion(_ next:Bool,sensor:Bool = false) {
        if UIDevice.current.userInterfaceIdiom == .pad {
            guard next != expanded else { return }
            applyTabletTransition(next)
            return
        }
        if !sensor,next != expanded,!inlineReturn.consumesBack {
            engine.sensorLandscape = nil
            if autoTurn { rotationIntent.manual(expanding:next,now:ProcessInfo.processInfo.systemUptime) }
        }
        if next {
            guard !expanded else { return }
            inlineReturn = InlineRotationReturn()
            expanded = true
            return
        }
        guard expanded,!inlineReturn.consumesBack else { return }
        // Same-window vertical fullscreen, tablet windows, denied rotations
        // and players that began in landscape have no portrait to restore.
        guard custom,!portraitAction,phase == .active,!engine.requestingPicture,!engine.inPictureInPicture,
              engine.seat.detail == token,library.activeVideo === engine,engine.requestInlinePortrait?() == true
        else { expanded = false; return }
        inlineReturn.begin()
    }
    private func completeRotation(_ ticket:UUID,timeout:Bool) {
        guard inlineReturn.revision == ticket else { return }
        guard expanded,custom,engine.seat.detail == token,library.activeVideo === engine else {
            inlineReturn = InlineRotationReturn()
            return
        }
        if inlineReturn.collapse(ticket,landscape:landscapeBounds,timeout:timeout) { expanded = false }
    }
    private func waitForInline(_ ticket:UUID?) async {
        guard let ticket else { return }
        // Geometry normally completes the transition. A refused or cancelled
        // rotation cannot trap the viewer in fullscreen.
        do { try await Task.sleep(for:.milliseconds(MiniFullscreenRotationPolicy.timeoutMS)) }
        catch { return }
        guard !Task.isCancelled,ticket == inlineReturn.revision else { return }
        if inlineReturn.phase == .waitingForPortrait { completeRotation(ticket,timeout:true) }
        await Task.yield()
        if !Task.isCancelled { inlineReturn.finish(ticket) }
    }
    @AppStorage("landscapeBackShowsComments") private var commentsOnBack = false
    @AppStorage("phoneExpansion") private var phoneMode = 0
    private var segments:[Chapter] { engine.chapters }
    @State private var storyRetry = 0
    @AppStorage("videoDetailBGM") private var showDetailBGM = false
    @State private var loadedTags:[DetailTag] = []
    @State private var loadedTagRequest:DetailTagRequest?
    private var tagRequest:DetailTagRequest? {
        DetailTagRequest(entry,scope:library.historyScope,online:engine.ready && engine.detailConfirmed)
    }
    private var tags:[DetailTag] {
        DetailTag.visible(loadedTags,loaded:loadedTagRequest,current:tagRequest,showBGM:showDetailBGM)
    }
    @AppStorage("wideSidePanel") private var widePanel = true
    @AppStorage("videoFreeDragReturn") private var freeDragReturn = false
    @Environment(\.accessibilityVoiceOverEnabled) private var returnVoiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceReturnMotion
    @Environment(\.layoutDirection) private var returnLayout
    @State private var detailStartY = CGFloat.infinity
    @State private var commentSuppressesReturn = false
    @State private var returnMedia:String?
    @State private var nativeBack = DetailBackFreeze()
    @State private var dragMotion = FreeDragReturn.Motion()
    #if DEBUG && targetEnvironment(simulator)
    @State private var observedDragCancel = false
    #endif
    @State private var detailsAtTop = true
    @State private var tagBounds = CGRect.zero
    @State private var partBounds = CGRect.zero
    @State private var chapterBounds = CGRect.zero
    @State private var leavingDetail = false
    @State private var playerHostBounds = CGRect.zero
    private var playerHostSize:CGSize { playerHostBounds.size }
    @AppStorage("chapterPosition") private var chapterPosition = 1
    @AppStorage(ChapterBar.persistentKey) private var persistentChapters = false
    @AppStorage("activeRules") private var activeRules = ""
    @AppStorage("homeHiddenBvids") private var hiddenBvids = ""
    @AppStorage(ContentFilterPolicy.storage) private var contentFilter = ""
    @AppStorage("homeHiddenMids") private var hiddenMids = ""
    @AppStorage("homeHiddenKeywords") private var hiddenKeywords = ""
    @Environment(\.displayScale) private var relatedScale
    @State private var relatedError:String?
    @AppStorage("relatedTagKeywords") private var relatedTagKeywords = ""
    @State private var relatedSource:[Media] = []
    @State private var relatedCandidates:[Media] = []
    @State private var relatedLease = UUID()
    @State private var relatedKey = ""
    @State private var relatedRoute:Media?
    @State private var departure = RelatedDeparture()
    @State private var heldParent:RelatedReturn?
    @State private var awaitingAnchor:RelatedRowAnchor?
    @State private var restoreScroll:RelatedScrollTarget?
    @State private var warmDiscussion:VideoCommentPage?
    @AppStorage("showVideoDetailCommentCount") private var showCommentTotal = true
    private var commentTotal:Int? {
        guard showCommentTotal else { return nil }
        return currentDiscussion?.displayCount(aid:entry.aid,scope:library.historyScope,detail:entry.commentCount)
            ?? entry.commentCount
    }
    @State private var relatedRetry = 0
    @State private var preparingRelated = false
    private var detailKey:String {
        guard engine.detailConfirmed,entry.aid > 0,!entry.bv.isEmpty else { return "" }
        let part = entry.episode == 0 ? entry.cid : 0
        return "\(entry.bv)-\(entry.aid)-\(part)-\(library.historyScope.session)-\(relatedRetry)"
    }
    private var relatedBatch:RelatedTagBatch? {
        RelatedTagBatch(detail:detailKey,published:relatedKey,scope:library.historyScope,
            keywords:relatedTagKeywords,rules:[activeRules,hiddenBvids,hiddenMids,hiddenKeywords,contentFilter],
            source:relatedSource,active:canPublishRelated && entry.episode == 0 && !engine.offline && !engine.live &&
                phase == .active && relatedRoute == nil && descriptionRoute == nil &&
                !leavingDetail && !library.privacy.locked,unified:ContentFilterPolicy.read(contentFilter))
    }
    @State private var memoText = ""
    @State private var noteMoment: Int?
    @State private var actions:VideoResponseState?
    @State private var reactionError:String?
    @State private var actionInFlight:Set<String> = []
    @State private var reloadActions = 0
    @State private var updatingFolders:ActionTarget?
    @State private var unfollow:ActionTarget?
    @State private var introChoice = IntroExpansion()
    @State private var readingSession = DetailReadingSession()
    @AppStorage("videoInfoDefaultExpanded") private var defaultIntro = false
    @Environment(\.dynamicTypeSize) private var readingSize
    private var readingScope:DetailReadingScope {
        DetailReadingScope(video:entry.id,session:library.historyScope.session)
    }
    private var expandIntro:Binding<Bool?> {
        let scope = readingScope
        return Binding(get:{ introChoice.value(scope) },set:{
            guard scope == readingScope else { return }
            if $0 == false { readingSession.position.collapse(scope) }
            introChoice.set($0,for:scope)
        })
    }
    private var readingHost:DetailReadingHost? {
        guard !engine.live,engine.source != nil,!entry.id.isEmpty else { return nil }
        let content = DetailReadingHost.Content(scope:readingScope,keys:related.map(\.key),
            expanded:expandIntro.wrappedValue ?? defaultIntro,ready:engine.ready || engine.detailConfirmed,
            failed:engine.error != nil,size:readingSize)
        return DetailReadingHost(session:readingSession,content:content)
    }
    @AppStorage("dmInteractiveCommands") private var interactivePrompts = true
    private var commandVisit:CommandDanmaku.Visit? {
        guard danmaku,interactivePrompts,ownsEntry,allowsDetailInput,!showingBas,!returningVideo,
              phase == .active,engine.seat.detail == token,!engine.busy,
              !custom || engine.inFullScreen == expanded,
              let visit = engine.commandVisit(custom:custom),visit.source.scope == library.historyScope,
              visit.source.key == entry.key else { return nil }
        return visit
    }
    private var commandOverlay:CommandDanmakuOverlay? {
        guard let visit = commandVisit else { return nil }
        let canFollow = showOwnerFollow && !privateOwnerMode && entry.mid > 0 && entry.mid != library.account?.id
        return CommandDanmakuOverlay(engine:engine,visit:visit,reactions:reactions,busy:actionBusy,
                                     allowFollow:canFollow,landscapeWindow:landscapeBounds,confirmed:confirmCommand)
    }
    private func currentCommand(_ prompt:CommandDanmakuOverlay.Prompt) -> Bool {
        engine.commandCards.allows(prompt.card,from:prompt.visit,current:commandVisit)
    }
    private func confirmCommand(_ prompt:CommandDanmakuOverlay.Prompt) {
        guard currentCommand(prompt) else { return }
        let card = prompt.card
        if case .link = prompt.action {
            guard !card.bvid.isEmpty else { return }
            Task {
                do {
                    let info = try await Service.shared.videoDetail(card.bvid)
                    guard currentCommand(prompt),!Task.isCancelled,info.media.bv == card.bvid else { return }
                    engine.dismissCommand(card,source:prompt.source)
                    expanded = false
                    descriptionRoute = .video(info.media,nil)
                } catch {
                    if currentCommand(prompt),!(error is CancellationError) { engine.notice = "无法打开关联视频" }
                }
            }
            return
        }
        guard !privateOwnerMode,let user = library.account?.id,user == prompt.source.scope?.primary else { return }
        if case .select(let option) = prompt.action {
            Task {
                guard currentCommand(prompt),!privateOwnerMode else { return }
                await engine.submitCommand(card,option:option,visit:prompt.visit)
            }
            return
        }
        guard card.kind == .attention,let request = target,!actionBusy,
              request.owner == user,request.video.cid == prompt.source.cid else { return }
        switch prompt.action {
        case .coin: coinTarget = request
        case .favorite: updatingFolders = request
        case .follow:
            Task {
                guard currentCommand(prompt),reactions?.follows == false,!privateOwnerMode else { return }
                await change(request,follow:true)
            }
        case .like:
            Task {
                // change(nil) toggles. Never turn a confirmed like into an unlike.
                guard currentCommand(prompt),reactions?.liked == false,!privateOwnerMode else { return }
                await change(request,follow:nil)
            }
        default: return
        }
    }
    @State private var basGate = BasNavigation.Gate()
    @State private var showingBas = false
    @State private var basWeb:BasNavigation.WebVisit?
    private var basOrigin:BasNavigation.Origin? {
        guard ownsEntry,phase == .active,custom,allowsDetailInput,!returningVideo,!engine.busy,
              engine.ready,engine.error == nil,!engine.controlsLocked,!engine.requestingPicture,
              !engine.usingProjection,!engine.player.isExternalPlaybackActive,!engine.storySwitching,
              engine.story == nil,let source = engine.source,source.interactive != true,
              source.cid > 0,library.historyScope.primary == (library.account?.id ?? 0),
              UserDefaults.standard.object(forKey:"dmAdvanced") as? Bool != false,
              UserDefaults.standard.object(forKey:"dmTap") as? Bool != false,
              UserDefaults.standard.object(forKey:"danmaku") as? Bool != false else { return nil }
        return .init(media:source.key,scope:library.historyScope,revision:engine.bullets.revision,seek:engine.seekRevision)
    }
    private func askBas(_ target:BasNavigation) {
        guard !showingBas,basGate.approved == nil,let origin = basOrigin else { return }
        basGate.offer(target,from:origin)
        showingBas = true
    }
    private func clearBas() {
        showingBas = false
        basGate = BasNavigation.Gate()
    }
    private var basRouteHost:some View {
        Color.clear.frame(width:0,height:0).allowsHitTesting(false)
            .alert("打开弹幕指向的站内视频？",isPresented:$showingBas,presenting:basGate.pending) { request in
                Button("取消",role:.cancel) { clearBas() }
                Button("应用内打开") { basGate.accept(request,current:basOrigin) }
                Button("打开哔哩哔哩网页版") {
                    guard let next = basGate.browser(request,current:basOrigin) else { return }
                    engine.pause()
                    basWeb = next
                }
            } message: { request in Text(verbatim:request.target.prompt) }
            .sheet(item:$basWeb) { site in
                PrivacyGate {
                    if site.accepts(scope:library.historyScope,media:engine.source?.key,locked:library.privacy.locked) {
                        WebPage(url:site.url).ignoresSafeArea()
                    }
                }
            }
            .onChange(of:library.historyScope) { basWeb = nil }
            .onChange(of:engine.source?.key) { basWeb = nil }
            .onChange(of:library.privacy.locked) { if library.privacy.locked { basWeb = nil } }
            .onChange(of:basOrigin) { _,current in
                if let request = basGate.pending ?? basGate.approved,request.origin != current { clearBas() }
            }
            .onDisappear { clearBas() }
            .task(id:basGate.approved?.id) {
                if let request = basGate.approved { await resolveBas(request) }
            }
    }
    private func resolveBas(_ request:BasNavigation.Request) async {
        guard !Task.isCancelled,basGate.approved == request,basOrigin == request.origin else { return }
        let target = request.target
        do {
            let selected = try await Service.shared.basMedia(request)
            guard !Task.isCancelled,basGate.consume(request,current:basOrigin) else { return }
            guard let selected else {
                engine.notice = "无法核实弹幕中的视频、分集或时间，已保留当前播放"
                return
            }
            expanded = false
            descriptionRoute = .video(selected,target.seconds)
        } catch {
            guard !Task.isCancelled,basGate.consume(request,current:basOrigin),!(error is CancellationError) else { return }
            engine.notice = "无法载入弹幕中的站内视频，已保留当前播放"
        }
    }
    @State private var descriptionRoute:DescriptionDestination?
    @State private var confirmation:ActionConfirmation?
    @AppStorage("privateMode") private var privateOwnerMode = false
    @State private var broadcast:CreatorBroadcast.Display?
    private var hideBroadcast:Bool { privateOwnerMode || library.privacy.locked || engine.offline }
    private var broadcastVisit:CreatorBroadcast.Visit? {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--ci-preview") { return nil }
        #endif
        guard ownsEntry,phase == .active,!expanded,!engine.inFullScreen,!engine.inPictureInPicture,
              !library.showLogin,engine.detailConfirmed,engine.error == nil,!engine.busy else { return nil }
        return CreatorBroadcast.Visit(entry,scope:library.historyScope,online:!engine.offline,permitted:!hideBroadcast)
    }
    private func refreshBroadcast(_ visit:CreatorBroadcast.Visit?) async {
        guard let visit,!Task.isCancelled else { return }
        if broadcast?.visit != visit { broadcast = nil }
        // A transient failure on foregrounding may keep this same visit's
        // known status. An explicit non-live response removes it immediately.
        guard let value = try? await Service.shared.creatorBroadcast(visit.owner),
              !Task.isCancelled,broadcastVisit == visit else { return }
        broadcast = CreatorBroadcast.Display(visit:visit,status:value)
    }
    private var liveMark:some View {
        HStack(spacing:2) {
            Image(systemName:"waveform")
                .symbolEffect(.variableColor.iterative,isActive:phase == .active && !reduceReturnMotion)
            Text("直播中")
        }.font(.caption2.bold()).fixedSize()
            .padding(.horizontal,5).padding(.vertical,3)
            .foregroundStyle(.white).background(Color.accentColor,in:.capsule)
    }
    @State private var ownerCard:CreatorAppearance?
    private var ownerAppearance:CreatorAppearance? {
        guard !ownerKey.isEmpty,!library.privacy.locked else { return nil }
        return CreatorAppearance.current(statsKey == ownerKey ? ownerCard : nil,
                                         fallback:engine.episodeGuide.creatorAppearance,owner:entry.mid)
    }
    private var leadAuthor:Media? {
        guard engine.detailConfirmed,let first = engine.episodeGuide.team.first,first.id == entry.mid,
              engine.episodeGuide.publication(for:entry,online:true) != nil else { return nil }
        return first.author
    }
    @ViewBuilder private var creatorFace:some View {
        let face = CreatorAppearance.image(entry.avatar) ?? leadAuthor.flatMap { CreatorAppearance.image($0.avatar) }
        let canLoad = ownsEntry && !hideBroadcast && phase == .active
        let avatar = VideoOwnerFace(face:library.privacy.locked ? nil : face,
                                    appearance:ownerAppearance,
                                    allowPendant:canLoad && face != nil,cachedOnly:!canLoad)
        if let user = leadAuthor ?? Media.author(entry.mid,entry.name,entry.avatar) {
            NavigationLink(value:user) { avatar }.buttonStyle(.plain)
                // The neighbouring name already exposes the same link and its
                // verification text to VoiceOver. Keep live-room focus separate.
                .accessibilityHidden(true)
        } else { avatar.accessibilityHidden(true) }
    }
    private var creatorRow:some View {
        let visit = broadcastVisit
        return HStack(spacing:5) {
            if let user = leadAuthor ?? Media.author(entry.mid, entry.name, entry.avatar) {
                NavigationLink(value:user) {
                    VideoOwnerName(name:user.name.or("UP 主空间"),appearance:ownerAppearance)
                }.accessibilityIdentifier("pai-video-creator")
            } else { VideoOwnerName(name:entry.name.or("BiliPai"),appearance:ownerAppearance) }
            if let visit,let display = broadcast,display.visit == visit,case .live = display.status {
                if let room = display.room(for:visit,author:entry.name) {
                    Button {
                        guard broadcast == display,broadcastVisit == visit,!hideBroadcast else { return }
                        descriptionRoute = .video(room,nil)
                    } label: { liveMark.frame(minHeight:32).contentShape(Rectangle()) }
                        .buttonStyle(.plain).accessibilityLabel("正在直播，进入直播间")
                        .accessibilityIdentifier("pai-creator-live")
                } else {
                    liveMark.accessibilityElement(children:.ignore).accessibilityLabel("正在直播")
                }
            }
        }
        .task(id:visit) { await refreshBroadcast(visit) }
        .onChange(of:entry.key) { broadcast = nil }
        .onChange(of:library.historyScope) { broadcast = nil }
        .onChange(of:hideBroadcast) {
            if hideBroadcast {
                broadcast = nil
                if privateOwnerMode || library.privacy.locked { Task { await Service.shared.clearCreatorBroadcasts() } }
            }
        }
    }
    @State private var statsForOwner:[String] = []
    @State private var statsKey = ""
    private var ownerKey:String {
        guard ownsEntry,phase == .active,!hideBroadcast,engine.detailConfirmed,
              entry.episode == 0,entry.mid > 0 else { return "" }
        return "\(entry.bv)/\(entry.mid)/\(library.historyScope.session)"
    }
    @State private var coinTarget:ActionTarget?
    @State private var tripleTarget:ActionTarget?
    @State private var pickingCache = false
    @State private var portraitDiscussion = false
    @State private var poolLogin:FullscreenTool?
    @State private var fullscreenTool:FullscreenTool?
    @State private var editingMoreMenu = false
    @State private var headerSettings = false
    @State private var showingCaptions = false
    @State private var projectionPanel = false
    @State private var showEnhancement = false
    @State private var showInformation = false
    @State private var selectingEpisode = false
    @State private var showCollection = false
    @State private var tools = false
    @State private var music = DetailMusicPolicy()
    private struct MusicVisit:Identifiable {
        let id = UUID()
        let item:Media
        let request:DetailMusicPolicy.Key?
        let direct:DetailMusicPolicy.Song?
    }
    private struct MusicLoad:Equatable {
        let key:DetailMusicPolicy.Key?
        let retry:Int
    }
    @State private var musicRetry = 0
    @State private var musicVisit:MusicVisit?
    private var soundtrack:Bool { musicVisit != nil }
    private var musicRequest:DetailMusicPolicy.Key? {
        DetailMusicPolicy.Key(entry,scope:library.historyScope,
            online:engine.ready && engine.detailConfirmed && !engine.offline && !engine.live &&
                !library.privacy.locked && engine.source?.key == entry.key)
    }
    private var activeMusicRequest:DetailMusicPolicy.Key? {
        guard showDetailBGM || (soundtrack && musicVisit?.direct == nil) else { return nil }
        return musicRequest
    }
    private func detailSongs(_ key:DetailMusicPolicy.Key) -> [DetailMusicPolicy.Song] {
        let source = DetailTag.visible(loadedTags,loaded:loadedTagRequest,current:tagRequest,showBGM:true)
        return music.songs(for:key,tags:source)
    }
    private func openMusic(_ song:DetailMusicPolicy.Song?) {
        guard !library.privacy.locked,!engine.offline,!engine.live,musicVisit == nil else { return }
        if song != nil && musicRequest == nil { return }
        musicVisit = MusicVisit(item:entry,request:musicRequest,direct:song)
    }
    private func loadMusic(_ request:DetailMusicPolicy.Key?) async {
        guard let request,request == activeMusicRequest,music.loaded != request else { return }
        let data = try? await Service.shared.scopedRequest(.getBgmMultipleMusic,request.fields,scope:request.scope)
        guard !Task.isCancelled,request == activeMusicRequest else { return }
        music.finish(data?["list"].isList == true ? data?["list"].list : nil,for:request)
    }
    @State private var summaryVisit:VideoSummaryPolicy.Visit?
    @AppStorage(CompanionChatPolicy.enabledKey) private var companionEnabled = false
    @State private var companion = VideoCompanionSession()
    @State private var companionVisit:VideoSummaryPolicy.Visit?
    @State private var localPanel:BpxPanelVisit?
    @AppStorage("bookmarks.enabled") private var bookmarkEnabled = false
    @AppStorage(VideoBookmarkPolicy.Authorization.revisionKey) private var bookmarkRevision = ""
    @AppStorage("bookmarks.tag") private var bookmarkTag = "重点"
    @State private var bookmarkVisit:BpxPlayerActions.Panel?
    private var bookmarkTarget:VideoSummaryPolicy.Visit? {
        guard bookmarkEnabled,!privateOwnerMode,!library.showLogin,canPresentSummary,let source = engine.source else { return nil }
        return VideoSummaryPolicy.Visit(source,scope:library.historyScope,seat:token)
    }
    private func openBookmarks(_ visit:VideoSummaryPolicy.Visit,quick:Bool,revision:String) {
        guard !showingSummary,phase == .active,bookmarkEnabled,!privateOwnerMode,
              revision == bookmarkRevision,VideoBookmarkPolicy.Authorization(enabled:true,revision:revision).allows(.live),
              BookmarkAccess.available(visit,engine:engine,library:library) else { return }
        guard quick else {
            guard let playback = engine.videoNoteSession(for:visit.item) else { return }
            bookmarkVisit = .init(visit:visit,playback:playback)
            return
        }
        BookmarkAccess.mark(visit,engine:engine,library:library,tag:bookmarkTag)
    }
    @AppStorage(BpxLocalTrackStore.revisionKey) private var panelRevision = ""
    private var showingSummary:Bool { summaryVisit != nil || companionVisit != nil || localPanel != nil || bookmarkVisit != nil }
    private func openShortcut(_ shortcut:BpxLocalTrackStore.Shortcut) {
        guard canPresentSummary,!showingSummary,!privateOwnerMode,phase == .active,
              !library.showLogin,panelRevision == BpxLocalTrackStore.revision,
              let source = engine.source,let visit = VideoSummaryPolicy.Visit(source,
                  scope:library.historyScope,seat:token) else { return }
        var menu:BpxMenuInvocation?
        var playback:VideoNotePlayback.Session?
        if let action = shortcut.action {
            let page = VideoSummaryPolicy.Part(source.cid,in:engine.parts.map(\.id))
            if action.target == .player {
                guard let owner = engine.videoNoteSession(for:source) else { return }
                playback = owner
                let point = BookmarkAccess.point(visit,engine:engine,library:library)
                if point == nil,shortcut.script.playbackPosition {
                    engine.showFeedback(.message("当前无法获取视频位置。","exclamationmark.circle"))
                    return
                }
                menu = BpxMenuInvocation(action:action,input:.video(source,target:.player),
                    positionMS:point?.milliseconds,page:point?.page ?? page.index+1,durationSec:point?.durationSec)
            } else {
                menu = BpxMenuInvocation(action:action,input:.video(source,target:action.target),
                    page:page.index+1,durationSec:Int(exactly:engine.surfaceDuration.rounded(.up)))
            }
        }
        localPanel = BpxPanelVisit(video:visit,script:shortcut.script,revision:panelRevision,menu:menu,playback:playback)
    }
    @ViewBuilder private var panelActions:some View {
        if canPresentSummary,!privateOwnerMode,!library.showLogin {
            let options = BpxLocalTrackStore.shortcuts(.detail)
            if !options.isEmpty {
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:8) {
                        ForEach(options) { shortcut in
                            Button { openShortcut(shortcut) } label: {
                                Label(shortcut.title,systemImage:"puzzlepiece.extension").lineLimit(1)
                            }.buttonStyle(.bordered)
                        }
                    }
                }.id(panelRevision).font(.subheadline)
            }
        }
    }
    @ViewBuilder private var playerExtensionMenu:some View {
        if canPresentSummary,!privateOwnerMode,!library.showLogin {
            let options = BpxLocalTrackStore.shortcuts(.player)
            if !options.isEmpty {
                Menu("播放器扩展",systemImage:"puzzlepiece.extension") {
                    ForEach(options) { shortcut in
                        Button(shortcut.title) { openShortcut(shortcut) }
                    }
                }.id(panelRevision)
            }
        }
    }
    private var companionOwner:String? {
        guard companionEnabled,canPresentSummary,let source = engine.source else { return nil }
        return source.key
    }
    private func presentCompanion() {
        guard phase == .active,!showingSummary,companionOwner != nil,let source = engine.source,
              let visit = VideoSummaryPolicy.Visit(source,scope:library.historyScope,seat:token) else { return }
        companion.open(visit,position:max(0,Int(exactly:engine.surfaceClock.rounded(.down)) ?? 0))
        companionVisit = visit
    }
    private func endCompanion() {
        companion.forget()
        companionVisit = nil
    }
    private var canPresentSummary:Bool {
        guard engine.seat.detail == token,library.activeVideo === engine,!library.privacy.locked,
              !engine.offline,!engine.live,engine.detailConfirmed,let current = engine.source else { return false }
        return current.kind == .video && current.episode == 0 && current.cid > 0 && !current.bv.isEmpty
    }
    private func presentVideoSummary() {
        guard !showingSummary,phase == .active,canPresentSummary,let source = engine.source,
              let visit = VideoSummaryPolicy.Visit(source,scope:library.historyScope,seat:token) else {
            if !showingSummary { engine.showFeedback(.message("请等待视频信息加载完成","info.circle")) }
            return
        }
        summaryVisit = visit
    }
    @State private var videoNotes = false
    @AppStorage(VideoNoteEntry.key) private var showVideoNotes = true
    private var offersVideoNotes:Bool {
        !engine.offline && !engine.live && !library.privacy.locked &&
            VideoNoteEntry.available(aid:entry.aid,enabled:showVideoNotes,privateMode:privateOwnerMode)
    }
    @State private var sponsorCompose = false
    @AppStorage("paiSurface") private var useSurface = true
    @AppStorage("playerHeat") private var playerHeat = false
    @AppStorage("playerCollapseMode") private var collapseMode = 0
    @State private var expanded = false
    @State private var portraitAction = false
    @State private var portraitCover:PortraitMainPlayerSyncPolicy.Visit?
    @State private var portraitPending:PortraitMainPlayerSyncPolicy.Visit?
    @State private var portraitWait:UUID?
    // Session-local only. Never persist a private route's shuffle history.
    @State private var portraitShuffle:PortraitMainPlayerSyncPolicy.SavedShuffle?
    @State private var portraitSubject:Media?
    private var windowOptions = WindowGestureOptions()
    @State private var windowFeedback = WindowSwipeFeedback()
    @AppStorage(InlineTheater.phoneKey) private var phoneTheater = false
    @AppStorage(InlineTheater.tabletKey) private var tabletTheater = false
    @AppStorage(InlineTheater.buttonKey) private var theaterButton = true
    @State private var theaterPanel = false
    private var isPhoneStage:Bool { UIDevice.current.userInterfaceIdiom == .phone }
    private var theater:Bool {
        InlineTheater.active(phone:isPhoneStage,phoneValue:phoneTheater,tabletValue:tabletTheater,
            full:expanded,picture:engine.inPictureInPicture)
    }
    private func setTheater(_ value:Bool) {
        theaterPanel = false
        if isPhoneStage { phoneTheater = value } else { tabletTheater = value }
    }
    private func toggleTheater() {
        guard phase == .active,!expanded,allowsDetailInput,engine.seat.detail == token,
              !engine.inPictureInPicture,!engine.requestingPicture,!engine.controlsLocked,!returningVideo else { return }
        let next = !theater
        setTheater(next)
        engine.showFeedback(.message(next ? "影院模式" : "普通模式","rectangle.expand.vertical"))
    }
    private var theaterControl:(() -> Void)? {
        guard InlineTheater.button(phone:isPhoneStage,landscape:landscapeBounds,visible:theaterButton,
                  full:expanded,picture:engine.inPictureInPicture || engine.requestingPicture) else { return nil }
        return toggleTheater
    }
    @State private var shot:PlayerFramePreview?
    @State private var capturing:Task<Void,Never>?
    @State private var captureTicket:UUID?
    @State private var inlinePlayer = InlinePlayerMotion()
    @AppStorage("pauseOnPlayerCollapse") private var pauseOnFold = false
    @AppStorage("reduceMotion") private var steadyPlayer = false
    private var custom: Bool { useSurface && item.kind != .live && !engine.live }
    private var inlinePresentation:InlinePresentationPolicy {
        // While changing parts, AVKit may still have the previous picture.
        let aspect = engine.ready && engine.firstFrame && engine.source?.key == entry.key
            ? engine.videoPresentationAspect : nil
        return InlinePresentationPolicy(aspect:custom ? aspect : nil,portrait:custom && entry.portrait)
    }
    private var inlinePaused:Bool {
        if engine.dlna.active { return !engine.surfaceWillPause }
        return InlinePresentationPolicy.paused(playing:engine.playing,buffering:engine.buffering,
            autoPaused:pauseOnFold && engine.autoPausedByInlineCollapse)
    }
    private var canFold: Bool {
        custom && engine.ready && !engine.inPictureInPicture && !engine.requestingPicture &&
        engine.error == nil && engine.storyPrompt == nil && !engine.storySwitching &&
        PlayerSurfacePolicy.allowCollapse(collapseMode,tall:inlinePresentation.tall,paused:inlinePaused)
    }
    @State private var sendingDM = false
    @State private var landscapeDM = DanmakuComposerPolicy.LandscapeSession()
    private var inlineDM:DanmakuComposerPolicy.Visit? { landscapeDM.visit }
    private var editorSource:BulletWindow.Source? {
        guard !privateOwnerMode,!library.privacy.locked,library.activeVideo === engine,engine.seat.detail == token,
              let user = library.account?.id,let source = engine.postingTarget(for:entry,user:user),
              source.scope?.accepts(library.historyScope,loggedIn:user) == true else { return nil }
        return source
    }
    private var allowsComposer:Bool {
        expanded && custom && engine.inFullScreen && engine.ready && !drawerUnavailable &&
            !engine.requestingPicture && !engine.dlna.active && !engine.dlna.busy && !engine.usingProjection &&
            !engine.player.isExternalPlaybackActive && !engine.portraitPager && !engine.storySwitching &&
            !engine.busy && !returningVideo && !inlineReturn.consumesBack && allowsDetailOverlay
    }
    private var canKeepComposer:Bool {
        guard let visit = inlineDM else { return true }
        return allowsComposer && phase != .background && visit.source == editorSource
    }
    private func openComposer() {
        guard phase == .active,inlineDM == nil,allowsComposer else { return }
        guard let source = editorSource else {
            let reason = privateOwnerMode ? "无痕模式下无法发送弹幕" : engine.bulletSendingRestriction
            engine.showFeedback(.message(reason ?? "当前视频暂时无法发送弹幕","text.bubble"))
            return
        }
        let visit = DanmakuComposerPolicy.Visit(source:source)
        guard landscapeDM.open(visit,style:.read()) else { return }
        let playback = LandscapeDanmakuPlayback(engine:engine,library:library,seat:token,editor:visit)
        landscapeDM.pause = playback.begin()
    }
    private func closeComposer(_ visit:DanmakuComposerPolicy.Visit,delivered:Bool) {
        guard inlineDM == visit else { return }
        let permitted = phase == .active && canKeepComposer
        guard let pause = landscapeDM.close(visit,delivered:delivered),permitted else { return }
        LandscapeDanmakuPlayback(engine:engine,library:library,seat:token,editor:visit).finish(pause)
    }
    private func clearComposer() {
        landscapeDM.invalidate()
        engine.fullscreenTools?.clearNativeSession()
    }
    @ViewBuilder private var fullscreenComposer:some View {
        if let visit = inlineDM,canKeepComposer {
            SendBullet(item:entry,engine:engine,visit:visit,restored:landscapeDM.initial,
                changed:{ draft in
                    guard inlineDM == visit,canKeepComposer,!UserDefaults.standard.bool(forKey:"privateMode") else { return }
                    landscapeDM.change(draft,for:visit)?.save()
                },finish:{ delivered in
                    closeComposer(visit,delivered:delivered)
                }).id(visit.id)
        }
    }
    @AppStorage("danmaku") private var danmaku = true
    @AppStorage("dmWeight") private var activeBulletWeight = 0
    @Environment(\.dismiss) private var dismissDetail
    private func close() {
        if let finishRestore { finishRestore() }
        else { dismissDetail() }
    }
    private func leaveVideo(mini:Bool = false) {
        guard !leavingDetail,!nativeBack.frozen else { return }
        if mini && !engine.supportsMini { return }
        if engine.seat.detail == token { engine.discardWindowPause() }
        inlinePlayer.holdForNavigation()
        pinnedMotion.holdForNavigation()
        miniRequest = mini
        leavingDetail = true
        close()
    }
    private var entry: Media { engine.source ?? portraitSubject ?? item }
    private var target:ActionTarget? {
        guard engine.ready,!engine.offline,!engine.live else { return nil }
        return ActionTarget(entry,owner:library.account?.id,limit:engine.episodeGuide.coinLimit,session:library.historyScope.session)
    }
    private var reactions:VideoResponseState? {
        guard let actions,actions.target.id == target?.id else { return nil }
        return actions
    }
    private var actionBusy:Bool {
        guard let id = target?.id else { return false }
        return actionInFlight.contains(id)
    }
    private var editing:Bool { (area == 1 && !expanded) || detailModal }
    private var detailModal:Bool { inlineDM != nil || otherDetailModal }
    private var otherDetailModal:Bool {
        drawerOpen || commentsOpen || selectingEpisode || updatingFolders != nil || unfollow != nil ||
            coinTarget != nil || tripleTarget != nil || sendingDM || noteMoment != nil || pickingCache || projectionPanel || fullscreenTool != nil || sharingVideo != nil
    }
    private func portraitWindow(_ size:CGSize,inline:CGFloat) -> PortraitWindowMotion? {
        guard custom,!returningVideo,!leavingDetail,phase == .active else { return nil }
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        let direction = PhoneExpansion.request(phoneMode,phone:phone,portraitAction:portraitAction)
        return PortraitWindowMotion(window:size,inline:inline,aspect:engine.videoPresentationAspect,
            phone:phone,portrait:direction == .vertical || direction == nil,
            reduced:reduceReturnMotion || steadyPlayer,shared:engine.canMovePortraitOutput(for:entry.key))
    }
    private func inlineHeight(_ size:CGSize,tablet:TabletVideoLayoutPolicy) -> CGFloat {
        let width = Double(size.width),height = Double(size.height)
        let standard = custom ? inlinePresentation.base(width:width,height:height) : min(height * 0.48,width * 9 / 16)
        guard theater else { return CGFloat(standard) }
        if UIDevice.current.userInterfaceIdiom == .phone {
            return CGFloat(InlinePresentationPolicy.theater(base:standard,height:height))
        }
        let wide = TabletVideoLayoutPolicy.theaterPlayerSize(availableWidthDp:width,
            screenHeightDp:Int(height),theater:true,tabletop:false,maxWidthDp:tablet.playerMaxWidthDp)
        return CGFloat(max(standard,min(wide.height,height*0.68)))
    }
    @ViewBuilder private func inlineToolbar(_ pane:InlinePlayerPane) -> some View {
        if pane.toolbar != .hidden {
            Color.black.opacity(InlineViewport.scrim(pane.progress)).allowsHitTesting(false)
            if pane.progress > 0.55 {
                FoldedPlayer(engine:engine,unfold:{
                    inlinePlayer.expand(engine:engine,reduced:pane.reduced)
                },close:{ leaveVideo() },home:{ headerAction(.home) }) {
                    playbackSettingsMenu
                }
                .opacity(pane.folded ? 1 : InlineViewport.toolbar(pane.progress))
                .allowsHitTesting(pane.folded && allowsDetailInput && phase == .active)
                .accessibilityHidden(!pane.folded)
            }
        }
    }
    private var playbackLayout:some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height * 1.15
            let tabletPolicy = TabletVideoLayoutPolicy.resolve(widthDp: Int(geo.size.width), heightDp: Int(geo.size.height))
            let metrics = detailLayout(geo.size)
            let motion = activeTabletMotion(geo.size)
            let chrome = TabletFullscreenChrome(motion:motion,animatableData:tabletProgress)
            let split = metrics.mode.side
            let stacked = metrics.mode == .square
            let preferred = split ? metrics.playerHeight : inlineHeight(geo.size,tablet:tabletPolicy)
            let pane = inlinePane(geo.size,expandedHeight:preferred,singleColumn:!split || stacked,stacked:stacked)
            let episodeFrame = metrics.mode.fullHeightSide
                ? EpisodeSheetPolicy.Frame(width:metrics.sideWidth,height:geo.size.height,side:true)
                : EpisodeSheetPolicy.frame(geo.size,fullscreen:expanded,detailWidth:0,
                    playerHeight:preferred - CGFloat(pane.travel))
            let correction:Animation? = pane.reduced || expanded || split || returningVideo
                ? nil : .easeInOut(duration:0.22)
            HStack(spacing:0) {
                if metrics.mode == .three {
                    pinnedDetails(metrics,height:geo.size.height)
                        .frame(width:metrics.infoWidth)
                        .overlay(alignment:.trailing) { Color.secondary.opacity(0.26).frame(width:0.5).allowsHitTesting(false) }
                        .modifier(chrome)
                }
                // Keep the player in this slot across rotations and resizes.
                VStack(spacing:0) {
                    let height = expanded ? geo.size.height : preferred - CGFloat(pane.travel)
                    let bar = !custom && chapterPosition != 0 && (!segments.isEmpty || !engine.sponsorTracks.isEmpty || engine.abLoop.hasAnyPoint)
                    if bar && chapterPosition == 2 { ChapterRibbon(engine:engine,segments:segments) }
                    screen(landscape,covered:pane.folded)
                        .background(CaptionRegionProbe(.player))
                        .portraitWindowStage(pane.progress > 0 || split ? nil : portraitWindow(geo.size,inline:preferred),
                                             expanded:expanded,height:max(1,height - (bar ? 23 : 0)))
                        .accessibilityHidden(pane.folded)
                        .allowsHitTesting(!pane.folded)
                        .overlay { inlineToolbar(pane) }
                        .modifier(TabletFullscreenLayer(motion:motion,animatableData:tabletProgress))
                        .zIndex(motion == nil ? 0 : 1)
                    if bar && chapterPosition == 1 { ChapterRibbon(engine:engine,segments:segments) }
                    if stacked {
                        HStack(spacing:0) {
                            pinnedDetails(metrics,height:geo.size.height-preferred)
                                .frame(width:metrics.infoWidth)
                            details(pane,relatedWidth:metrics.sideWidth,mode:metrics.mode)
                                .frame(width:metrics.sideWidth)
                                .overlay(alignment:.leading) { Color.secondary.opacity(0.26).frame(width:0.5).allowsHitTesting(false) }
                        }.frame(maxWidth:.infinity,maxHeight:.infinity)
                            .modifier(chrome)
                    } else if metrics.mode == .landscape {
                        pinnedDetails(metrics,height:geo.size.height-preferred).modifier(chrome)
                    } else if !expanded && !split {
                        details(pane,relatedWidth:geo.size.width,mode:.phone)
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
                // Animate corrections only. Scroll deltas continue to track the finger.
                .animation(correction,value:pane.layout.compact)
                .animation(correction,value:pane.layout.enabled)
                .animation(correction,value:theater)
                .zIndex(motion == nil ? 0 : 1)
                if metrics.mode.fullHeightSide {
                    let room = CGSize(width:metrics.sideWidth,height:geo.size.height)
                    details(inlinePane(room,expandedHeight:0,singleColumn:false),
                            relatedWidth:metrics.sideWidth,mode:metrics.mode)
                        .frame(width:metrics.sideWidth)
                        .overlay(alignment:.leading) { Color.secondary.opacity(0.26).frame(width:0.5).allowsHitTesting(false) }
                        .modifier(chrome)
                }
            }
            .padding(.trailing,selectingEpisode && expanded && episodeFrame.side ? episodeFrame.width : 0)
            .overlay(alignment:.trailing) {
                if !isPhoneStage,theater,widePanel,!pane.folded,!leavingDetail,!returningVideo,
                   !engine.controlsLocked,!detailModal,!engine.requestingPicture,
                   LargeScreenDetailPolicy.resolve(geo.size,enabled:true,vertical:inlinePresentation.vertical,
                       preset:.init(rawValue:tabletSideWidth) ?? .standard).mode.side {
                    Button {
                        guard theater,allowsDetailInput,phase == .active else { return }
                        theaterPanel.toggle()
                    } label: {
                        Image(systemName:theaterPanel ? "sidebar.right" : "sidebar.right.squares.leading")
                            .font(.body.weight(.medium)).frame(width:42,height:44)
                            .background(.regularMaterial,in:.capsule)
                    }
                    .buttonStyle(.plain).padding(.trailing,6)
                    .accessibilityLabel(theaterPanel ? "收起评论抽屉" : "展开评论抽屉")
                    .accessibilityIdentifier("theater-comments-panel")
                }
            }
            .onChange(of:entry.bv) { theaterPanel = false }
            .onChange(of:theater) { if !theater { theaterPanel = false } }
            .accessibilityHidden(selectingEpisode)
            .allowsHitTesting(!selectingEpisode)
            .overlay {
                if selectingEpisode {
                    EpisodePanelOverlay(engine:engine,collection:showCollection,panel:episodeFrame,
                        reduced:reduceReturnMotion || steadyPlayer,close:{ selectingEpisode = false })
                        .transition(reduceReturnMotion || steadyPlayer ? .identity : .opacity)
                }
            }
            .animation(reduceReturnMotion || steadyPlayer ? nil : .easeInOut(duration:0.22),value:selectingEpisode)
            .environment(\.videoReplySource,ReplySharePolicy.Source(entry,parts:engine.parts))
            .modifier(DetailDragTransform(motion:dragMotion))
            .task(id:dragMotion.release) {
                guard let ticket = dragMotion.release else { return }
                try? await Task.sleep(for:.milliseconds(FreeDragReturn.returnMs))
                guard !Task.isCancelled,dragMotion.release == ticket else { return }
                #if DEBUG && targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("--surface-check") {
                    observedDragCancel = dragMotion.sample(now:ProcessInfo.processInfo.systemUptime) == FreeDragReturn.Pose()
                }
                #endif
                dragMotion = FreeDragReturn.Motion()
            }
        }
        .background(Color.canvas)
        .onGeometryChange(for:Bool.self) { $0.size.width > $0.size.height } action: { wide in
            landscapeBounds = wide
            if !wide,inlineReturn.phase == .waitingForPortrait,let ticket = inlineReturn.revision {
                completeRotation(ticket,timeout:false)
            }
        }
        .task(id:canObserveRotation) { await followPhoneRotation() }
        .onChange(of:autoTurn) {
            rotationIntent = PlayerRotation()
            if autoTurn && expanded { rotationIntent.manual(expanding:true) }
        }
        .task(id:inlineReturn.revision) { await waitForInline(inlineReturn.revision) }
        .task(id:tabletMotion?.id) { await animateTablet(tabletMotion?.id) }
        .onChange(of:tabletMotion != nil && activeTabletMotion(playerHostSize) == nil) {
            if tabletMotion != nil,activeTabletMotion(playerHostSize) == nil { endTabletTransition() }
        }
        .accessibilityHidden(drawerOpen || commentsOpen || inlineDM != nil)
        .allowsHitTesting(inlineDM == nil)
        .overlay {
            if drawerOpen {
                PlayerDrawer(engine:engine,open:$drawerOpen,chaptersFirst:chapterDrawer,
                             uploadsFirst:uploadDrawer,uploads:landscapeUploads,chooseUpload:selectLandscapeUpload)
                    .transition(.move(edge:.trailing).combined(with:.opacity))
            } else if commentsOpen,let page = landscapePage {
                LandscapeComments(engine:engine,page:page,mediaKey:entry.key,count:commentTotal,
                                  left:$commentsLeft,close:{ commentsOpen = false },
                                  back:backTarget == .keepLandscape ? { playerBack() } : nil)
                    .id(entry.key)
                    .transition(reduceReturnMotion || steadyPlayer ? .identity :
                        .move(edge:commentsLeft ? .leading : .trailing).combined(with:.opacity))
            }
        }
        .modifier(CaptionViewportReader(engine:engine,seat:token,media:entry.key))
        .animation(reduceReturnMotion || steadyPlayer ? nil : .easeOut(duration:0.18),value:commentsOpen)
        .overlay { fullscreenComposer }
        .onChange(of:canKeepComposer) {
            if !canKeepComposer { landscapeDM.invalidate(keeping:editorSource) }
        }
        .onChange(of:library.historyScope) { clearComposer() }
        .onChange(of:entry.key) { clearComposer() }
        .onChange(of:privateOwnerMode) { clearComposer() }
        .onChange(of:library.privacy.locked) {
            if library.privacy.locked { clearComposer() }
        }
        .onChange(of:landscapePage != nil) { if landscapePage == nil { commentsOpen = false } }
        .onChange(of:drawerOpen) {
            if drawerOpen { commentsOpen = false } else { chapterDrawer = false; uploadDrawer = false }
        }
        .overlay {
            if let confirmation,confirmation.target == target?.id {
                ActionFeedback(confirmation:confirmation,expanded:expanded)
                    .task(id:confirmation.id) {
                        AccessibilityNotification.Announcement(confirmation.message).post()
                        try? await Task.sleep(for:.seconds(2))
                        if !Task.isCancelled,self.confirmation?.id == confirmation.id { self.confirmation = nil }
                    }
            }
        }
        .animation(.easeOut(duration:0.2),value:drawerOpen)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar(custom ? .hidden : .visible, for: .navigationBar)
        .statusBarHidden(expanded)
        .persistentSystemOverlays(expanded ? .hidden : .automatic)
        .onChange(of:canFold) { if !canFold { engine.discardInlinePause() } }
        .onChange(of:pauseOnFold) { engine.discardInlinePause() }
        .onChange(of:custom) {
            if !custom { inlineReturn = InlineRotationReturn(); expanded = false }
        }
        .onChange(of:phase,initial:true) {
            if phase != .active {
                endTabletTransition()
                landscapeDM.pause.discard()
                inlinePlayer.holdForNavigation()
                pinnedMotion.holdForNavigation()
                engine.discardInlinePause()
                if inlineReturn.consumesBack { inlineReturn = InlineRotationReturn(); expanded = false }
            }
            if engine.seat.detail == token { engine.dlna.setBackground(phase != .active) }
        }
        .onChange(of:engine.dlna.sessionID) { engine.refreshTelevisionRemote() }
        .onChange(of:engine.dlna.contact) { engine.refreshTelevisionRemote() }
        .onChange(of:engine.dlna.busy) { engine.refreshTelevisionRemote() }
        .onChange(of:engine.dlna.isPlaying) { engine.refreshTelevisionRemote() }
        .onChange(of:engine.dlna.isBuffering) {
            engine.refreshTelevisionRemote()
        }
        .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action: { bounds in
            if playerHostSize != bounds.size {
                inlinePlayer.holdForNavigation()
                pinnedMotion.holdForNavigation()
                if let transition = tabletMotion,transition.motion.window != bounds.size { endTabletTransition() }
                cancelReturn(reset:true)
            }
            playerHostBounds = bounds
        }
        .onAppear { leavingDetail = false }
        .onChange(of:returnOwner) { cancelReturn(reset:true) }
        .onChange(of:entry.key) {
            cancelCapture()
            cancelReturn(reset:true)
            commentsOpen = false
            commentsLeft = false
        }
        .onChange(of:reduceReturnMotion) { if reduceReturnMotion { cancelReturn(reset:true) } }
        .onChange(of:returnEnabled) { if !returnEnabled { cancelReturn(reset:true) } }
    }
    private var returnOwner:String {
        "\(token)/\(library.historyScope.session)/\(entry.key)/\(area)"
    }
    private var returnEnabled:Bool {
        guard freeDragReturn,entryActive,phase == .active,!returnVoiceOver,!nativeBack.frozen,
              !engine.controlsLocked,!engine.requestingPicture,!engine.storySwitching,
              engine.seat.detail == token,!engine.live,!engine.audioOnly else { return false }
        return FreeDragReturn.Region.eligible(phone:UIDevice.current.userInterfaceIdiom == .phone,size:playerHostSize,
            fullscreen:expanded || engine.inFullScreen,reduced:reduceReturnMotion || steadyPlayer,
            suppressed:!allowsDetailInput || (area == 1 && commentSuppressesReturn))
    }
    private func cancelReturn(velocity:CGSize = .zero,reset:Bool = false) {
        returnMedia = nil
        if reset || reduceReturnMotion || steadyPlayer || leavingDetail { dragMotion = FreeDragReturn.Motion(); return }
        dragMotion.cancel(now:ProcessInfo.processInfo.systemUptime,velocityX:Double(velocity.width),velocityY:Double(velocity.height))
    }
    private var freeDragGesture:DetailReturnGesture {
        let blocked = [tagBounds,partBounds,chapterBounds]
        let region = FreeDragReturn.Region(owner:returnOwner,host:playerHostBounds,top:detailStartY,blocked:blocked,
            atTop:detailsAtTop,discussion:area == 1,rtl:returnLayout == .rightToLeft)
        return DetailReturnGesture(region:returnEnabled ? region : nil,paging:detailTabOwner != nil) { sample,state in
            let owner = sample.region.owner
            guard returnEnabled,owner == returnOwner,let anchor = sample.anchor else {
                if returnMedia == owner { cancelReturn(reset:true) }
                return
            }
            if state == .began {
                inlinePlayer.holdForNavigation()
                pinnedMotion.holdForNavigation()
                returnMedia = owner
                dragMotion.begin(now:ProcessInfo.processInfo.systemUptime,dx:0,dy:0)
            }
            guard returnMedia == owner else { return }
            switch state {
            case .began,.changed:
                let host = sample.region.host
                dragMotion.follow(dx:Double(sample.delta.width),dy:Double(sample.delta.height),
                    touchX:Double(anchor.x-host.minX),touchY:Double(anchor.y-host.minY),
                    width:Double(host.width),height:Double(host.height))
            case .ended:
                if sample.shouldCommit { playerBack() }
                cancelReturn(velocity:sample.velocity)
            default: cancelReturn()
            }
        }
    }
    // A system pop does not call leaveVideo(). Route the navigation
    // button through it only when a native player can hand off to a mini.
    // An unrelated disappearance must never be treated as a back action.
    private var routesMiniBack:Bool {
        !custom && finishRestore == nil &&
            engine.sessionExit(exitSelection.value).allowsMini(active:engine.supportsMini,
                navigating:relatedRoute != nil || descriptionRoute != nil,explicit:false)
    }
    private struct ShareVisit:Identifiable {
        let id = UUID()
        let seat:UUID
        let scope:HistoryScope
        let aid,ownerID:Int
        let draft:VideoShareDraft
    }
    @State private var sharingVideo:ShareVisit?
    @State private var shareLogin:ShareVisit?
    private func stillSharing(_ visit:ShareVisit) -> Bool {
        guard sharingVideo?.id == visit.id,visit.seat == token,engine.seat.detail == token,
              library.activeVideo === engine,!library.privacy.locked,!library.showLogin,
              visit.scope.accepts(library.historyScope,loggedIn:library.account?.id),
              !leavingDetail,!engine.inPictureInPicture,!engine.requestingPicture,!engine.controlsLocked,
              relatedRoute == nil,descriptionRoute == nil,engine.detailConfirmed,
              let source = engine.source,source.key == visit.draft.key,source.aid == visit.aid,source.mid == visit.ownerID,
              let current = VideoShareDraft(source,parts:engine.parts,second:0) else { return false }
        return current.bv == visit.draft.bv && current.page == visit.draft.page
    }
    private var videoShareAction:(() -> Void)? {
        // Do not infer a part number from a partial offline cache, or replace
        // native sharing for live rooms and season links.
        guard !engine.offline,entry.kind == .video,entry.episode == 0,CacheJob.validBV(entry.bv),
              entry.link != nil else { return nil }
        let key = entry.key,scope = library.historyScope,seat = token
        return {
            guard phase == .active,allowsDetailInput,!engine.requestingPicture,!engine.controlsLocked,
                  ownsEntry,seat == token,scope.accepts(library.historyScope,loggedIn:library.account?.id),
                  let current = engine.source,current.key == key else { return }
            guard engine.detailConfirmed,let draft = VideoShareDraft(current,parts:engine.parts,
                    second:engine.ready ? engine.surfaceClock : 0) else {
                engine.notice = "暂时无法确认当前分 P，请稍后再试"
                return
            }
            sharingVideo = ShareVisit(seat:seat,scope:scope,aid:current.aid,ownerID:current.mid,draft:draft)
        }
    }
    private var playbackNavigation:some View {
        playbackLayout.navigationBarBackButtonHidden(routesMiniBack).toolbar {
            if !custom,finishRestore != nil || routesMiniBack {
                ToolbarItem(placement:.topBarLeading) {
                    Button { leaveVideo() } label: { Label("返回",systemImage:"chevron.backward") }
                        .accessibilityIdentifier("player-native-back")
                }
            }
            if let url = entry.link {
                ToolbarItem(placement: .topBarTrailing) {
                    if let share = videoShareAction {
                        Button("分享视频",systemImage:"square.and.arrow.up",action:share)
                    } else { ShareLink(item:url) }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { sponsorCompose = true } label: { Image(systemName:"plus.rectangle.on.rectangle") }
                    .accessibilityLabel("标记社区片段")
            }
            if engine.live,!engine.liveQualities.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if !engine.liveQualities.isEmpty {
                            Section("清晰度") {
                                ForEach(engine.liveQualities,id:\.qn) { row in
                                    Button { engine.switchLiveQuality(row.qn) } label: {
                                        if row.qn == engine.liveQuality { Label(row.desc,systemImage:"checkmark") }
                                        else { Text(row.desc) }
                                    }
                                }
                            }
                        }
                        if engine.liveLines.count > 1 {
                            Section("线路") {
                                ForEach(Array(engine.liveLines.enumerated()),id:\.offset) { pair in
                                    Button { engine.switchLiveLine(pair.offset) } label: {
                                        if pair.offset == engine.liveLine {
                                            Label(pair.element.protocolName + " · " + pair.element.formatName,systemImage:"checkmark")
                                        } else {
                                            Text(pair.element.protocolName + " · " + pair.element.formatName)
                                        }
                                    }
                                }
                                Button(engine.probingLive ? "检测中…" : "检测线路") { engine.probeLiveLines() }
                                    .disabled(engine.probingLive)
                                if !engine.liveProbes.isEmpty {
                                    Button("切到最快线路") { engine.switchToFastestLiveLine() }
                                }
                            }
                        }
                    } label: { Label(LiveQuality.label(engine.liveQuality),systemImage:"4k.tv") }
                }
            }
        }
    }
    private var frameAction:(() -> Void)? {
        guard capturing == nil,shot == nil,PlayerFramePreview.available(engine,library:library),
              let output = engine.player.currentItem else { return nil }
        let media = entry,scope = library.historyScope
        return { [weak output] in
            guard let output,output === engine.player.currentItem,capturing == nil,shot == nil,
                  media.key == engine.source?.key,scope.accepts(library.historyScope,loggedIn:library.account?.id),
                  allowsDetailInput,phase == .active,engine.seat.detail == token,
                  PlayerFramePreview.available(engine,library:library) else { return }
            let ticket = UUID()
            captureTicket = ticket
            capturing = Task { @MainActor in
                defer { if captureTicket == ticket { capturing = nil; captureTicket = nil } }
                func current() -> Bool {
                    !Task.isCancelled && captureTicket == ticket && phase == .active && allowsDetailInput &&
                        media.key == engine.source?.key && scope.accepts(library.historyScope,loggedIn:library.account?.id) &&
                        engine.seat.detail == token && output === engine.player.currentItem &&
                        PlayerFramePreview.available(engine,library:library)
                }
                guard current() else { return }
                do {
                    let clock = output.currentTime().seconds
                    guard clock.isFinite,let ms = Int(exactly:(max(0,clock) * 1000).rounded(.down)) else {
                        throw Failure("尚未取得播放进度")
                    }
                    let image = try await engine.currentFrame()
                    guard current() else { return }
                    shot = PlayerFramePreview(image:image,item:media,scope:scope,positionMS:ms,engine:engine,output:output)
                } catch is CancellationError {
                } catch {
                    if current() { engine.notice = "当前画面无法截取" }
                }
            }
        }
    }
    private func acceptsCapture(_ capture:PlayerFramePreview) -> Bool {
        shot?.id == capture.id && !leavingDetail && engine.seat.detail == token &&
            capture.matches(engine,library:library)
    }
    private func cancelCapture() {
        captureTicket = nil
        capturing?.cancel()
        capturing = nil
        shot = nil
    }
    private func keyboardAction(_ slot:PlayerShortcut) {
        guard acceptsInput,!engine.controlsLocked,phase == .active else { return }
        switch slot {
        case .fullscreen:
            guard custom else { return }
            if !expanded { portraitAction = false }
            requestExpansion(!expanded)
        case .theater:
            // Preserve the current collapse fraction when theater changes height.
            toggleTheater()
        case .screenshot:
            if let capture = frameAction { capture() }
            else if capturing == nil { engine.notice = "当前画面无法截取" }
        case .like,.coin,.favorite,.triple:
            guard !actionBusy,!engine.offline,entry.aid > 0 else { return }
            guard let request = target else { library.showLogin = true; return }
            switch slot {
            case .like:
                guard reactions?.liked != nil else { return }
                Task { await change(request,follow:nil) }
            case .coin: coinTarget = request
            case .favorite: updatingFolders = request
            case .triple:
                if reactions?.liked != nil { tripleTarget = request }
            default: break
            }
        default: break
        }
    }
    private var acceptsInput:Bool { !editing && allowsDetailInput }
    private var allowsDetailInput:Bool { inlineDM == nil && allowsDetailOverlay }
    private var allowsDetailOverlay:Bool {
        basWeb == nil && portraitPending == nil && !otherDetailModal && !showEnhancement && !showInformation && !showingCaptions && !headerSettings && !portraitDiscussion &&
        !sponsorCompose && !videoNotes && shot == nil && engine.selectedBullet == nil && !library.privacy.locked &&
        relatedRoute == nil && descriptionRoute == nil && !library.showLogin && !leavingDetail && !engine.inPictureInPicture &&
        engine.storyPrompt == nil && !tools && !soundtrack && !showingSummary
    }
    private var drawerUnavailable:Bool {
        engine.storyPrompt != nil || engine.controlsLocked || engine.inPictureInPicture || engine.error != nil
    }
    @Environment(\.miniPresentationOwner) private var miniPresentationOwner
    private func handOffToMini() -> Bool {
        guard let explicit = miniRequest,phase == .active else { return false }
        let navigating = relatedRoute != nil || descriptionRoute != nil
        guard engine.transferToMini(from:token,explicit:explicit,navigating:navigating,host:miniPresentationOwner) else { return false }
        miniRequest = nil
        return true
    }

    private func rememberDeparture() {
        guard let video = engine.source else { return }
        if let child = relatedRoute {
            guard engine.detailConfirmed else { return }
            heldParent = departure.commit(child,parent:video,session:library.historyScope,
                                          seconds:engine.clock,playing:engine.relatedPlaybackIntent)
            return
        }
        guard descriptionRoute == nil,engine.ready,let portraitReturn else { return }
        portraitReturn(video,engine.portraitTransferTime,engine.relatedPlaybackIntent)
    }

    private func detailBackTransition(_ event:DetailBackFreeze.Event) {
        switch event {
        case let .began(id):
            nativeBack.begin(id,interactive:true)
            inlinePlayer.holdForNavigation()
            pinnedMotion.holdForNavigation()
            cancelReturn(reset:true)
        case let .completed(id,cancelled):
            switch nativeBack.complete(id,cancelled:cancelled) {
            case .leave: leavePlaybackSession()
            case .cancelled:
                // UIKit never relinquished this seat. The scroll owners
                // restore their offsets as holdInlineReading becomes false.
                if engine.seat.detail == token { entryShown = true }
            case .ignore,.committed: break
            }
        }
    }
    private func leavePlaybackSession() {
        if nativeBack.deferExit() { return }
        entryShown = false
        // The UIKit controller owns entryVisit. A cancelled transition can
        // bring this same controller back without creating a new visit.
        entryWork.suspend()
        relatedLease = UUID()
        preparingRelated = false
        cancelCapture()
        guard engine.seat.detail == token else { return }
        let handoff = PlaybackHandoff.onDetailDisappear(
            fullScreen:!expanded && engine.inFullScreen,
            pictureInPicture:engine.inPictureInPicture,
            handedOff:library.pictureOwner?.delegate.engine === engine)
        // Commit only on the detail's own explicit back action. Temporary
        // disappearances, cancelled pushes and other window owners never
        // replace the bar. Capture before disconnection changes the route.
        let shouldOffer = handoff == .stop && phase == .active && leavingDetail &&
            miniRequest == false && portraitReturn == nil && portraitPending == nil
        let pending = shouldOffer ? engine.audioBarOnExit(seat:token,
            navigating:relatedRoute != nil || descriptionRoute != nil) : nil
        if handoff == .stop { engine.dlna.disconnect() }
        guard handoff == .stop,!handOffToMini(),engine.seat.leave(token,to:nil) else { return }
        rememberDeparture()
        departure.cancel()
        engine.stopAfterLeavingDetail()
        if let pending { library.retainAudioBar(pending) }
    }

    private var playbackBindings:some View {
        let acceptsKeys = acceptsInput && entryShown && !returningVideo && !showingBas &&
            engine.seat.detail == token && library.activeVideo === engine
        return playbackNavigation.modifier(PlaybackInputs(engine:engine,enabled:acceptsKeys,expanded:expanded,custom:custom,
            escapeEnabled:expanded && acceptsKeys,exitExpanded:playerBack,pageAction:keyboardAction))
        // Initial restoration binds a new HistoryScope even for a guest. Starting
        // before that binding would look like an account change and stop the player.
        .background {
            if entryWork.stagger || item.episode > 0 {
                DetailEntryClock(running:entryWork.stagger && needsEntryFrames,tracksEntry:entryWork.stagger,
                    backTransition:detailBackTransition,visibility:entryVisibility,tick:entryTick)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .onAppear {
            entryShown = true
            openEntry()
        }
        .onChange(of:library.ready) { if library.ready { openEntry() } }
        .onChange(of:entryCanPrepare) { if entryCanPrepare { enterPlayback() } }
        .onChange(of:entryActive) { if !entryActive { entryWork.suspend() } }
        .onChange(of:canPublishRelated) { if canPublishRelated { projectRelated() } }
        .onChange(of:[activeRules,hiddenBvids,hiddenMids,hiddenKeywords,relatedTagKeywords,contentFilter]) { projectRelated() }
        .task(id:relatedBatch) { await completeRelatedTags(relatedBatch) }
        .onChange(of:engine.inPictureInPicture) {
            if engine.inPictureInPicture {
                cancelCapture()
                commentsOpen = false
                drawerOpen = false
                engine.selectedBullet = nil
            }
        }
        .onChange(of:engine.pictureFailure) {
            if let problem = engine.pictureFailure {
                engine.pictureFailure = nil
                engine.notice = problem
            }
        }
    }
    private var playbackSession:some View {
        playbackBindings
        .onChange(of:area) {
            if area != 0 && area != 3 && detailLayout(playerHostSize).mode != .square {
                restoreScroll = nil
                awaitingAnchor = nil
            }
        }
        .onChange(of:relatedRoute) { if relatedRoute == nil { departure.cancel() } }
        .task(id:engine.portraitLoan == nil && custom && playerHeat ? engine.heatKey : "") {
            guard engine.portraitLoan == nil,!Task.isCancelled else { return }
            await engine.loadHeat(custom && playerHeat ? engine.heatKey : "")
        }
        .onReceive(NotificationCenter.default.publisher(for:.sponsorChanged)) { _ in engine.refreshSponsor() }
        .onChange(of:editing) {
            if portraitPending?.shared != true { engine.interacting = editing }
        }
        .onChange(of:activeBulletWeight > 0) { engine.refreshBulletWeights() }
        .onChange(of:entry.id) {
            drawerOpen = false; relatedError = nil; requestedDetailArea = nil
            if engine.source != nil { introChoice.select(readingScope); restoreScroll = nil }
            confirmation = nil
        }
        .onChange(of:expanded) { if !expanded { drawerOpen = false } }
        // PlayerDrawer reacts to all visible tabs, including chapters and external playlists.
        .onChange(of:library.privacy.locked) { if library.privacy.locked { drawerOpen = false } }
        .onChange(of:drawerUnavailable) {
            drawerOpen = false
        }
        .onChange(of:library.historyScope) {
            if engine.seat.detail == token { engine.dlna.disconnect(); projectionPanel = false }
            cancelCapture()
            updatingFolders = nil; unfollow = nil; coinTarget = nil; tripleTarget = nil; confirmation = nil
            introChoice = IntroExpansion()
            relatedSource = []; relatedCandidates = []; relatedKey = ""; restoreScroll = nil; awaitingAnchor = nil
            engine.recommendations = []
            commentsOpen = false
            departure.cancel()
            if let visit = portraitPending {
                visit.finish()
                engine.discardPortrait(visit)
                portraitCover = nil
                portraitPending = nil
                portraitSubject = nil
                close()
                return
            }
            if heldParent != nil || !engine.reloadAfterLogin() { close() }
        }
        .onDisappear(perform:leavePlaybackSession)
        #if DEBUG && targetEnvironment(simulator)
        .task { await exercisePlayback() }
        #endif
    }
    private var playerInfoLoad:CaptionLoadPolicy.InfoRequest? {
        guard engine.ready,!engine.live,!engine.offline,!library.privacy.locked,
              let media = engine.source,!media.bv.isEmpty,media.cid > 0 else { return nil }
        return .init(session:engine.subtitles.identity,voice:engine.subtitles.voiceRevision,
                     scope:library.historyScope,key:media.key,bv:media.bv,cid:media.cid,retry:storyRetry)
    }
    private func loadPlayerInfo(_ request:CaptionLoadPolicy.InfoRequest?) async {
        guard !Task.isCancelled,let request,request == playerInfoLoad,let media = engine.source else { return }
        let captions = engine.subtitles
        let token = captions.startDirectoryLoad()
        let musicKey = musicRequest
        let result = try? await engine.playerInfo(for:media)
        guard captions.ownsDirectory(token),request == playerInfoLoad else {
            captions.endDirectoryLoad(token)
            return
        }
        guard let data = result else {
            captions.endDirectoryLoad(token)
            engine.missingPlayerDetails(for:request.key)
            engine.storyUnavailable(for:request.key)
            return
        }
        if let musicKey,musicRequest == musicKey { music.playerInfo(data,for:musicKey) }
        engine.setPlayerDetails(data,for:request.key)
        captions.endDirectoryLoad(token)
        await engine.loadStory(data["interaction"],for:media)
    }
    private var playbackData:some View {
        playbackSession.task(id:"\(entry.room)-\(phase)-\(realtime)-\(library.account?.id ?? 0)-\(library.historyScope.session)") {
            guard entry.kind == .live,phase == .active else { return }
            await chat.run(room:entry.room,owner:library.account?.id ?? 0,enabled:realtime,scope:library.historyScope)
        }
        .task(id:playerInfoLoad) { [request = playerInfoLoad] in await loadPlayerInfo(request) }
        .task(id:ownerKey) {
            let key = ownerKey, mid = entry.mid
            guard !key.isEmpty,key != statsKey else { return }
            let plan = engine.postLoad,scope = library.historyScope
            do { try await plan.wait(.owner) } catch { return }
            guard key == ownerKey,scope == library.historyScope,key != statsKey else { return }
            if let card = try? await Service.shared.scopedRequest(.getUserCard,["mid":String(mid),"photo":"false"],scope:scope),
               !Task.isCancelled,key == ownerKey,scope == library.historyScope,let appearance = CreatorAppearance.card(card,owner:mid) {
                ownerCard = appearance
                statsForOwner = VideoInfoPolicy.cardLabels(card,owner:mid)
                statsKey = key
            }
        }
        .task(id:tagRequest) {
            guard let request = tagRequest else { loadedTags = []; loadedTagRequest = nil; return }
            guard loadedTagRequest != request else { return }
            if let result = try? await Service.shared.request(.getVideoTags,request.fields),
               !Task.isCancelled,tagRequest == request {
                loadedTags = DetailTag.parse(result.list)
                loadedTagRequest = request
            }
        }
        .onChange(of:library.lastCreatorChange?.id) {
            if library.lastCreatorChange?.mid == entry.mid { unfollow = nil; reloadActions += 1 }
        }
        .onChange(of:entry.key) { unfollow = nil }
        .task(id:EntryLoadKey(subject:discussionKey,visit:entryVisit)) { await prepareDiscussion() }
        .task(id:EntryLoadKey(subject:relatedRequestKey,visit:entryVisit)) { await prepareRelated() }
        .task(id:followingRequest) { await loadRelatedFollowing(followingRequest) }
        .task(id:"\(target?.id ?? "")-\(reloadActions)") {
            actions = nil; reactionError = nil
            guard let request = target else { return }
            let collection = engine.collectionTarget
            let stamp = collection.flatMap { library.subscriptions.revision($0) }
            do {
                let data = try await Service.shared.playerRelation(request)
                guard !Task.isCancelled,request.id == target?.id else { return }
                if let collection,engine.collectionTarget == collection {
                    library.receiveSubscription(data.subscribedSeason,for:collection,since:stamp)
                }
                // A partial relation should not disable the independent folder and coin sheets.
                actions = data
                if data.liked == nil || data.favorite == nil || data.coins == nil {
                    reactionError = "部分互动状态暂不可用"
                }
            } catch {
                if !Task.isCancelled,request.id == target?.id { reactionError = "互动状态暂不可用" }
            }
        }
    }
    private var headerPanels:some View {
        playbackData
            .sheet(item:$sharingVideo,onDismiss:{
                guard let login = shareLogin else { return }
                shareLogin = nil
                guard phase == .active,ownsEntry,login.seat == token,login.scope == library.historyScope,
                      library.account == nil,!library.privacy.locked,entry.key == login.draft.key else { return }
                library.showLogin = true
            }) { visit in
                VideoSharePanel(draft:visit.draft,aid:visit.aid,ownerID:visit.ownerID,scope:visit.scope,requestLogin:{
                    guard stillSharing(visit),phase == .active,library.account == nil else { return }
                    shareLogin = visit
                    sharingVideo = nil
                },valid:{ stillSharing(visit) })
            }
            .onChange(of:sharingVideo.map { stillSharing($0) }) { _,current in
                if current == false { sharingVideo = nil }
            }
            .sheet(item:$fullscreenTool,onDismiss:{
                guard let pending = poolLogin else { return }
                poolLogin = nil
                guard phase == .active,library.account == nil,pending.current(engine,library),
                      engine.seat.detail == token,fullscreenTool == nil else { return }
                // Open the normal app login only after the list is dismissed.
                // No interaction, report text or sender is carried into a login.
                library.showLogin = true
            }) { tool in
                if tool.current(engine,library) {
                    switch tool.action {
                    case .pool:
                        PrivacyGate {
                            FullscreenPoolView(tool:tool,engine:engine) {
                                guard fullscreenTool?.id == tool.id,phase == .active,library.account == nil,
                                      !engine.offline,tool.current(engine,library) else { return }
                                poolLogin = tool
                                fullscreenTool = nil
                            }
                        }
                    case .clip:
                        if let clip = tool.clip {
                            PrivacyGate { PlayerClipStudio(engine:engine,session:clip,title:entry.title) }
                        }
                    case .cover: FullscreenCover(tool:tool,engine:engine)
                    case .download: PrivacyGate { CachePicker(item:entry,parts:engine.parts) }
                    default: EmptyView()
                    }
                }
            }
            .onChange(of:fullscreenTool?.current(engine,library)) { _,valid in
                if valid == false { fullscreenTool = nil }
            }
            .sheet(isPresented:$headerSettings) {
                if editingMoreMenu { FullscreenMenuEditor() }
                else {
                    NavigationStack {
                        PlayerHeaderSettings().toolbar { Button("完成") { headerSettings = false } }
                    }
                }
            }
            .sheet(isPresented:$portraitDiscussion) {
                NavigationStack {
                    if let page = fullscreenCommentPage {
                        ScrollView {
                            Discussion(subject:page.subject,seek:{ [session = engine.dlna.sessionID] time in engine.surfaceSeek(time,session:session) },initial:page,
                                duration:Int(engine.duration),panel:true,commentCreator:entry.mid)
                        }
                        .modifier(DiscussionPosition(memory:page,section:1,mediaKey:entry.key,wide:true))
                        .navigationTitle("视频评论").navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("完成") { portraitDiscussion = false } }
                    }
                }.presentationDetents([.medium,.large])
            }
            .onChange(of:fullscreenCommentPage != nil) {
                if fullscreenCommentPage == nil { portraitDiscussion = false }
            }
            .onChange(of:entry.key) { portraitDiscussion = false }
            .onChange(of:expanded) { if !expanded { headerSettings = false; portraitDiscussion = false } }
    }

    private var landscapeUploads:LandscapeUploadVisit? {
        guard expanded,custom,landscapeBounds,!drawerUnavailable,!leavingDetail else { return nil }
        return LandscapeUploadVisit(engine,library:library,seat:token)
    }
    private func selectLandscapeUpload(_ visit:LandscapeUploadVisit,_ video:Media) {
        guard phase == .active,drawerOpen,landscapeUploads == visit,visit.valid(engine,library:library),
              !commentsOpen,portraitPending == nil,relatedRoute == nil,descriptionRoute == nil,
              video.mid == visit.author.mid,video.bv != visit.source.bv,
              PortraitDetailPolicy.playable(video) else { return }
        drawerOpen = false
        if engine.canShowDrawer {
            engine.start(video,library:library,jump:0,part:video.cid > 0 ? video.cid : nil,
                         continuing:true,forcedPlay:true)
        } else {
            // Preserve the originating watch-later or external playlist.
            expanded = false
            descriptionRoute = .video(video,nil)
        }
    }
    private var openLandscapeUploads:((Int) -> Void)? {
        guard let visit = landscapeUploads else { return nil }
        return { mid in
            guard mid == visit.author.mid,phase == .active,acceptsInput,
                  landscapeUploads == visit,visit.valid(engine,library:library) else { return }
            chapterDrawer = false
            uploadDrawer = true
            drawerOpen = true
        }
    }
    private var landscapeFollow:((Int,Bool?) -> Void)? {
        guard let visit = landscapeUploads,showOwnerFollow,!privateOwnerMode,
              visit.author.mid != library.account?.id,library.account == nil || reactions?.follows != nil else { return nil }
        return { mid,state in
            guard mid == visit.author.mid,phase == .active,acceptsInput,landscapeUploads == visit,
                  visit.valid(engine,library:library),!actionBusy,!privateOwnerMode,showOwnerFollow else { return }
            guard library.account != nil else { library.showLogin = true; return }
            guard let state,state == reactions?.follows,let request = target,request.video.mid == mid else { return }
            if state { unfollow = request }
            else { Task { await change(request,follow:true) } }
        }
    }
    private var headerActions:PlayerHeaderActions {
        let key = entry.key, session = library.historyScope.session
        let openedFull = expanded
        // A system menu can outlive the frame, the current part or the login.
        return PlayerHeaderActions(reactions:reactions,logged:library.account != nil,busy:actionBusy,
            comments:fullscreenCommentPage != nil,share:videoShareAction,capture:frameAction,perform:{ item in
                guard key == engine.source?.key,session == library.historyScope.session,
                      openedFull == expanded,custom,(expanded ? acceptsInput : allowsDetailInput),
                      !drawerUnavailable,!engine.requestingPicture,library.activeVideo === engine,
                      phase == .active,engine.seat.detail == token else { return }
                headerAction(item)
            },openChapters:{
                guard key == engine.source?.key,session == library.historyScope.session,
                      custom,allowsDetailInput,!drawerUnavailable,!engine.requestingPicture,
                      engine.ready,!engine.chapters.isEmpty,phase == .active,engine.seat.detail == token else { return }
                chapterDrawer = true
                drawerOpen = true
            },openUploads:openLandscapeUploads,followOwner:landscapeFollow,enhance:{
                guard key == engine.source?.key,session == library.historyScope.session,entry.kind == .video,
                      custom,acceptsInput,!drawerUnavailable,!engine.requestingPicture,
                      phase == .active,engine.seat.detail == token else { return }
                showEnhancement = true
            },choose:{ action in
                guard key == engine.source?.key,session == library.historyScope.session,
                      expanded,custom,acceptsInput,!drawerUnavailable,!engine.requestingPicture,
                      phase == .active,engine.seat.detail == token else { return }
                if action == .notes {
                    guard engine.ready,offersVideoNotes,
                          !library.privacy.locked,!library.showLogin,library.activeVideo === engine else { return }
                    videoNotes = true
                    return
                }
                let tool = FullscreenTool(action:action,key:key,account:session,cover:CreatorAppearance.image(entry.cover),
                                          clip:action == .clip ? engine.clipSession : nil)
                guard tool.current(engine,library) else { return }
                if action == .info { showInformation = true }
                else { fullscreenTool = tool }
            },playerExtension:{ menu,choice in
                guard key == engine.source?.key,session == library.historyScope.session,
                      openedFull == expanded,custom,(expanded ? acceptsInput : allowsDetailInput),
                      !drawerUnavailable,!engine.requestingPicture,library.activeVideo === engine,
                      !showingSummary,!privateOwnerMode,phase == .active,engine.seat.detail == token else { return }
                if let panel = menu.select(choice,engine:engine,library:library) { bookmarkVisit = panel }
            },configure:{ more in
                guard key == engine.source?.key,session == library.historyScope.session,
                      expanded,custom,acceptsInput,phase == .active,engine.seat.detail == token else { return }
                editingMoreMenu = more
                headerSettings = true
            })
    }
    private func headerAction(_ item:PlayerHeaderItem) {
        switch item {
        case .home:
            leaveVideo()
            library.returnToHome()
        case .comment:
            guard fullscreenCommentPage != nil else { return }
            if landscapePage != nil { openLandscapeComments() } else { portraitDiscussion = true }
        case .related: drawerOpen = true
        case .audio:
            guard entry.episode == 0,entry.kind == .video else { return }
            listenToVideo()
        case .cast: if !engine.offline { projectionPanel = true }
        case .sponsor: sponsorCompose = true
        case .pip: if engine.supportsMini { requestWindow() }
        case .summary: presentVideoSummary()
        case .send:
            guard !engine.offline,entry.aid > 0,entry.cid > 0,entry.episodeHidesBullets != true else { return }
            guard library.account != nil else { library.showLogin = true; return }
            guard expanded,custom else { sendingDM = true; return }
            openComposer()
        case .bullets: danmaku.toggle()
        case .style: tools = true
        case .like,.dislike,.coin,.favorite:
            guard engine.ready,!actionBusy,!engine.offline,entry.aid > 0,entry.episode == 0 else { return }
            guard library.account != nil else { library.showLogin = true; return }
            guard let request = target else { return }
            switch item {
            case .like: Task { await change(request,follow:nil) }
            case .dislike: Task { await changeDislike(request) }
            case .coin: coinTarget = request
            case .favorite: updatingFolders = request
            default: break
            }
        case .status,.share,.handoff: break // Native views own these items.
        }
    }
    private func listenToVideo() {
        let input = entry
        guard let position = engine.listeningPosition(input) else {
            engine.notice = "当前视频尚未就绪或缓存已锁定，请重新选择后再试"
            return
        }
        guard let timer = engine.sleepForListening(input) else {
            if library.sleepFinished == nil { engine.notice = "当前播放状态暂时无法切换到听视频，请稍后再试" }
            return
        }
        let cached = engine.offline
        let online = engine.onlineRequested
        guard !cached || library.stored.contains(where:{ $0.id == input.key && $0.playableFiles }) else {
            engine.notice = "当前分 P 的缓存已移除或缺少音轨"
            return
        }
        engine.stop()
        close()
        library.startVideoListening(input,jump:position,cached:cached,online:online,timer:timer)
    }

    private var playbackSheets:some View {
        @Bindable var model = engine
        return headerPanels.problem($model.notice)
        .onChange(of:library.historyScope) { tabletUploads = .init() }
        .onChange(of:library.privacy.locked) {
            if library.privacy.locked { tabletUploads = .init() }
        }
        .background { basRouteHost }
        .navigationDestination(item:$relatedRoute) { video in Detail(item:video) }
        .navigationDestination(item:$descriptionRoute) { destination in
            switch destination {
            case .profile(let author): CatalogPage(parent:author)
            case .video(let media,let at): Detail(item:media,jump:at,exactEntry:media.cid > 0 && at != nil)
            case .topic(let key): TagVideos(tag:key)
            case .users(let name): TagVideos(tag:name,people:true)
            }
        }
        .sheet(isPresented:$showingCaptions) {
            CaptionPanel(engine:engine,item:entry) { storyRetry += 1 }
        }
        .sheet(item:$shot) { capture in
            PlayerFrameSheet(capture:capture,valid:{ acceptsCapture(capture) },commit:{ text in
                guard phase == .active,acceptsCapture(capture),!text.trimmed.isEmpty else { return }
                library.addNote(text,to:capture.item,at:capture.second)
                shot = nil
                area = 2
            })
            .id(capture.id)
        }
        .onChange(of:library.privacy.locked) {
            if library.privacy.locked {
                cancelCapture()
                if engine.seat.detail == token { engine.dlna.disconnect(); projectionPanel = false }
            }
        }
        .sheet(isPresented:$sponsorCompose) { SponsorBlockCompose(engine:engine) }
        .onChange(of:selectingEpisode) {
            if selectingEpisode { commentsOpen = false; drawerOpen = false }
        }
        .onChange(of:library.historyScope) { selectingEpisode = false }
        .onChange(of:library.privacy.locked) { if library.privacy.locked { selectingEpisode = false } }
        .sheet(isPresented:$showEnhancement) { PrivacyGate { PlayerEnhancementPanel(engine:engine) } }
        .sheet(isPresented:$showInformation) { PlaybackInformationPanel(engine:engine) }
        .sheet(isPresented:$projectionPanel) { PrivacyGate { ProjectionPanel(engine:engine) } }
        .sheet(isPresented:$pickingCache) { PrivacyGate { CachePicker(item:entry,parts:engine.parts) } }
        .sheet(item:$coinTarget) { request in
            CoinSheet(request:request,engine:engine,likeStatusKnown:reactions?.liked != nil) { personal,added,liked in
                guard target?.id == request.id else { return }
                if actions?.target.id != request.id { reloadActions += 1; return }
                actions?.applyCoin(added:added,personalTotal:personal,alsoLike:liked)
            }
        }
    }
    private var interactionSheets:some View {
        playbackSheets.sheet(item:$tripleTarget) { request in
            VideoTripleSheet(target:request,engine:engine,totals:reactions?.stats) { result,reload in
                guard target?.id == request.id else { return }
                actions = result
                if reload { reloadActions += 1 }
            }
        }
    }
    private var musicPresentation:some View {
        interactionSheets
            .task(id:MusicLoad(key:activeMusicRequest,retry:musicRetry)) { await loadMusic(activeMusicRequest) }
            .onChange(of:musicRequest) { if musicVisit?.request != musicRequest { musicVisit = nil } }
            .onChange(of:library.historyScope) { musicVisit = nil }
            .onChange(of:entry.key) { musicVisit = nil }
            .sheet(item:$musicVisit) { visit in
                if let key = visit.request {
                    DetailMusicSheet(engine:engine,item:visit.item,request:key,direct:visit.direct,
                                     songs:detailSongs(key),loading:music.loaded != key,failed:music.failed) {
                        guard key == activeMusicRequest,musicVisit?.id == visit.id else { return }
                        music.retry()
                        musicRetry += 1
                    }
                } else {
                    Soundtracks(item:visit.item)
                }
            }
    }
    private var portraitPresentation:some View {
        musicPresentation
            .fullScreenCover(item:$portraitCover,onDismiss:portraitDidDismiss) { visit in
                NavigationStack {
                    PrivacyGate {
                        StoryFeed(seed:visit.snapshot.item,mainVisit:visit,
                                  sharedPlayer:visit.shared ? engine : nil,finishMainVisit:{
                            guard portraitCover?.id == visit.id else { return }
                            portraitCover = nil
                        }).id(visit.id)
                    }.toolbar {
                        if library.privacy.locked {
                            ToolbarItem(placement:.topBarLeading) {
                                Button("返回播放页") {
                                    if portraitCover?.id == visit.id { portraitCover = nil }
                                }
                            }
                        }
                    }
                }.interactiveDismissDisabled()
            }
            .onChange(of:library.privacy.locked) {
                if library.privacy.locked,let visit = portraitPending {
                    visit.finish()
                    engine.discardPortrait(visit)
                    if portraitCover?.id == visit.id { portraitCover = nil }
                } else if !library.privacy.locked,portraitPending != nil { enterPlayback() }
            }
            .onChange(of:library.showLogin) {
                if !library.showLogin,portraitPending != nil { enterPlayback() }
            }
            .onChange(of:descriptionRoute) {
                if descriptionRoute == nil,portraitPending != nil { enterPlayback() }
                else { portraitWait = nil }
            }
            .task(id:portraitWait) {
                // On a UIKit pop the parent can become visible before
                // the outgoing child detaches its player. Wait only while
                // that transition could still be in progress.
                guard let id = portraitWait else { return }
                for _ in 0..<24 {
                    guard let active = library.activeVideo,active !== engine,
                          library.mini == nil,library.pictureOwner == nil else { break }
                    do { try await Task.sleep(for:.milliseconds(30)) } catch { return }
                    guard id == portraitPending?.id,descriptionRoute == nil,phase == .active else { break }
                }
                guard !Task.isCancelled,portraitWait == id else { return }
                portraitWait = nil
                if portraitPending?.id == id { enterPlayback(waited:id) }
            }
            .onChange(of:phase) {
                if phase == .active,portraitPending != nil { enterPlayback() }
            }
    }
    var body:some View {
        portraitPresentation
        .sheet(isPresented:$tools) {
            NavigationStack { BulletPreferences(engine:engine).toolbar { Button("完成") { tools = false } } }
        }
        .sheet(item:$summaryVisit) { visit in
            VideoSummary(visit:visit,engine:engine).id(visit.id)
        }
        .sheet(item:$bookmarkVisit) { panel in
            panel.content(engine).id(panel.id)
        }
        .sheet(item:$localPanel) { visit in
            BpxDetailPanel(visit:visit,engine:engine).id(visit.id)
        }
        .sheet(item:$companionVisit) { visit in
            VideoCompanionSheet(visit:visit,engine:engine,chat:companion).id(visit.id)
        }
        .onChange(of:companionOwner) { endCompanion() }
        .onChange(of:library.historyScope) { endCompanion() }
        .sheet(isPresented:$videoNotes) {
            let video = entry
            let page = VideoSummaryPolicy.Part(video.cid,in:engine.parts.map(\.id))
            VideoNoteSheet(item:video,time:Int(engine.surfaceClock),summaryPart:page,
                frameValid:{ engine.source?.key == video.key && library.activeVideo === engine },
                timestampProvider:{
                    guard engine.source?.key == video.key,engine.ready,video.cid > 0,
                          let seconds = Int(exactly:engine.surfaceClock.rounded(.down)),seconds >= 0 else { return nil }
                    return VideoNoteStamp(seconds:seconds,cid:video.cid,index:page.index,cidCount:page.count,
                                          label:VideoNote.stamp(seconds))
                })
        }
        .sheet(isPresented:$sendingDM) { SendBullet(item:entry,engine:engine) }
        .sheet(item:Binding(get:{ engine.selectedBullet },set:{ engine.selectedBullet = $0 })) { selection in
            BulletMenu(selection:selection,engine:engine)
                .onDisappear { engine.bulletHits.release(selection.id) }
        }
        .sheet(item:$updatingFolders) { request in
            VideoFolderSheet(target:request,engine:engine) { present in
                if target?.id == request.id {
                    if actions?.target.id == request.id { actions?.applyFavorite(present) }
                    else { reloadActions += 1 }
                    confirmation = ActionConfirmation(target:request.id,message:present ? "已收藏" : "已取消收藏")
                }
            }
        }
        .confirmationDialog("取消关注这位 UP 主？",isPresented:Binding(get:{ unfollow != nil },set:{ if !$0 { unfollow = nil } }),presenting:unfollow) { request in
            Button("取消关注「\(request.video.name.or(leadAuthor?.name ?? "UP 主"))」",role:.destructive) {
                guard request.video.key == entry.key,request.id == target?.id else { return }
                Task { await change(request,follow:false) }
            }
        }
        .sheet(isPresented: Binding(get: { noteMoment != nil }, set: { if !$0 { noteMoment = nil } })) {
            NavigationStack {
                Form {
                    Section(Format.clock(noteMoment ?? 0)) {
                        TextField("记录此刻的想法", text: $memoText, axis: .vertical).lineLimit(4...12)
                    }
                }.navigationTitle("本机笔记").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { noteMoment = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            library.addNote(memoText, to: entry, at: noteMoment ?? 0)
                            noteMoment = nil; memoText = ""; area = 2
                        }.disabled(memoText.trimmed.isEmpty)
                    }
                }
            }.presentationDetents([.medium])
        }
    }
    private var returningVideo:Bool {
        nativeBack.frozen || returnMedia != nil || dragMotion.release != nil
    }
    private var holdInlineReading:Bool {
        phase != .active || InlineCommentRefreshPolicy.suspendInline(fullscreen:expanded || engine.inFullScreen,
            preview:nativeBack.frozen || returnMedia != nil,restoring:dragMotion.release != nil,leaving:leavingDetail)
    }
    private var mayRefreshComments:Bool {
        ownsEntry && allowsDetailInput && phase == .active && !holdInlineReading &&
            !commentSuppressesReturn && !engine.requestingPicture && !engine.storySwitching &&
            !engine.controlsLocked && !selectingEpisode && !drawerOpen && engine.detailConfirmed
    }
    private var canEnterPortraitFeed:Bool {
        guard windowOptions.portrait,custom,!expanded,!returningVideo,phase == .active,allowsDetailInput,
              portraitReturn == nil,engine.seat.detail == token,
              library.activeVideo === engine,engine.ready,engine.detailConfirmed,!engine.busy,
              engine.error == nil,!engine.live,!engine.offline,!engine.audioOnly,!engine.controlsLocked,
              !engine.storySwitching,!engine.requestingPicture,!engine.inFullScreen,
              !engine.dlna.active,!engine.dlna.busy,!engine.usingProjection,!engine.player.isExternalPlaybackActive,
              engine.countdown == nil,!engine.afterCurrent,let source = engine.source else { return false }
        guard source.kind == .video,source.episode == 0,!source.bv.isEmpty,
              source.interactive != true,source.cid > 0 else { return false }
        if engine.playlist.isEmpty { return !engine.watchLater && playlist.isEmpty && !watchLater }
        guard engine.externalDrawerSession != nil,
              let index = PlayerRemoteSession.playlistIndex(of:source,in:engine.playlist) else { return false }
        let entry = engine.playlist[index]
        return PortraitDetailPolicy.playable(entry) && PortraitDetailPolicy.playable(source) &&
            (source.aid <= 0 || entry.aid <= 0 || source.aid == entry.aid)
    }
    @discardableResult private func enterPortraitFeed() -> Bool {
        guard canEnterPortraitFeed,let current = engine.source,
              let visit = PortraitMainPlayerSyncPolicy.Visit(current,position:engine.portraitTransferTime,
                  play:engine.relatedPlaybackIntent,scope:library.historyScope,seat:token,
                  playlist:engine.playlist,watchLater:engine.watchLater,
                  shuffle:portraitShuffle) else { return false }
        // Both paths relinquish the seat before the parent can disappear.
        // Unstable, external or unsupported outputs retain the snapshot path.
        if !engine.lendToPortrait(visit) {
            guard engine.seat.leave(token,to:nil) else { return false }
            engine.stop()
        }
        portraitSubject = current
        portraitPending = visit
        portraitCover = visit
        return true
    }
    private func portraitDidDismiss() {
        guard let visit = portraitPending,portraitCover == nil else { return }
        visit.dismiss()
        portraitShuffle = nil
        if visit.author != nil || visit.basVideo != nil || visit.linkedVideo != nil || library.privacy.locked || phase != .active {
            engine.discardPortrait(visit)
        }
        guard visit.accepts(library.historyScope,user:library.account?.id,seat:token) else {
            engine.discardPortrait(visit)
            portraitPending = nil
            portraitSubject = nil
            return
        }
        if !library.privacy.locked { portraitShuffle = visit.savedShuffle }
        // The old navigation item remains the entry point only. Keep the
        // new BV, cover, CID and cursor as a unit even on a later re-entry.
        portraitSubject = visit.snapshot.item
        requestedDetailArea = nil
        enterPlayback()
    }
    private func windowGesture(landscape:Bool,covered:Bool) -> PlayerWindowSwipe? {
        guard custom,!covered,acceptsInput,!returningVideo,phase == .active,
              !engine.controlsLocked,!engine.storySwitching,engine.ready,!engine.busy,
              engine.error == nil,library.activeVideo === engine,let key = engine.source?.key else { return nil }
        let mayEnter = windowOptions.center || windowOptions.inline
        let portrait = windowOptions.portrait && !landscape && engine.verticalVideo &&
            UIDevice.current.userInterfaceIdiom == .phone
        return PlayerWindowSwipe(key:key,full:expanded,portrait:portrait,
            center:windowOptions.center,inline:windowOptions.inline,
            reverse:mayEnter && windowOptions.reverse,minimize:windowOptions.minimize)
    }
    private func windowMove(_ hint:PlayerWindowSwipe.Hint?,_ finished:Bool) {
        guard finished else { windowFeedback.hint = hint; return }
        windowFeedback.hint = nil
        guard let hint,hint.commit,acceptsInput,custom,!returningVideo,phase == .active,
              !engine.controlsLocked,!engine.storySwitching,!engine.requestingPicture,
              engine.ready,engine.inFullScreen == expanded,engine.episodeSwipeID == nil,
              library.activeVideo === engine,engine.seat.detail == token else { return }
        switch hint.action {
        case .back:
            guard !expanded else { return }
            playerBack()
        case .exit:
            guard expanded else { return }
            requestExpansion(false)
        case .portrait,.enter:
            guard !expanded else { return }
            if hint.action == .portrait,enterPortraitFeed() { break }
            portraitAction = hint.action == .portrait
            requestExpansion(true)
        }
        UISelectionFeedbackGenerator().selectionChanged()
    }
    private func screen(_ landscape:Bool,covered:Bool) -> some View {
        ZStack {
            Color.black
            // A covered SwiftUI host may stay mounted. Detach it completely
            // during a loan so returning creates a fresh output coordinator.
            if portraitPending?.shared != true {
                NativePlayer(engine:engine,landscape:landscape,custom:custom,expanded:expanded,portraitAction:portraitAction,
                             liveSource:engine.live && entry.kind == .live && realtime && phase == .active &&
                                !library.privacy.locked && engine.seat.detail == token
                                ? LiveBulletSource(chat:chat,scope:library.historyScope,room:entry.room,landscape:landscapeBounds) : nil,
                             bulletHost:BulletHostState(covered:covered,background:phase == .background,
                                                       dragging:returningVideo,removing:leavingDetail),
                             windowSwipe:windowGesture(landscape:landscape,covered:covered),windowMove:windowMove,
                             inlineSpeed:allowsDetailInput && (area != 1 || !commentSuppressesReturn) &&
                                !covered && !expanded && !returningVideo && phase == .active &&
                                library.activeVideo === engine && engine.seat.detail == token,
                             basInput:custom && !showingBas && allowsDetailInput && (area != 1 || !commentSuppressesReturn) &&
                                !covered && !returningVideo && phase == .active && !drawerOpen &&
                                library.activeVideo === engine && engine.seat.detail == token,askBas:askBas)
                    .id(custom)
                    .onGeometryChange(for:Bool.self) { $0.size.width > 1 && $0.size.height > 1 } action: {
                        if $0 { entryPlayerPlaced = true }
                    }
            }
            if portraitPending?.shared == true || engine.awaitingPortraitOutput {
                Cover(entry.cover).allowsHitTesting(false)
            }
            if custom && !engine.inPictureInPicture && !engine.controlsLocked && engine.storyPrompt == nil {
                if engine.error == nil {
                    PlayerSurface(engine:engine,item:entry,expanded:expansionBinding,portraitAction:$portraitAction,drawerOpen:$drawerOpen,
                        close:playerBack,backLabel:backTarget.title,
                        mini:engine.supportsMini ? { requestWindow() } : nil,preferPicture:preferPicture,
                        captions:{ showingCaptions = true },
                        parts:{ showCollection = !engine.episodeGuide.hasParts; selectingEpisode = true },
                        sponsor:{ sponsorCompose = true },info:{ showInformation = true },
                        fullActions:headerActions,theaterOn:theater,switchTheater:theaterControl,
                        openPortraitFeed:canEnterPortraitFeed ? { _ = enterPortraitFeed() } : nil,
                        watchCovered:covered || detailModal || returningVideo || leavingDetail ||
                            portraitPending?.shared == true || engine.awaitingPortraitOutput || showingBas,
                        commands:covered ? nil : commandOverlay)
                        .id(entry.key)
                }
            }
            if custom,engine.controlsLocked,engine.ready,!engine.busy,engine.error == nil,!covered,
               !engine.live,!engine.audioOnly,!engine.dlna.active,!engine.usingProjection,!engine.player.isExternalPlaybackActive,
               !engine.inPictureInPicture,!engine.requestingPicture,!engine.storySwitching,engine.storyPrompt == nil,
               engine.source?.key == entry.key,engine.duration.isFinite,engine.duration > 0,
               !returningVideo,!leavingDetail,phase == .active,!drawerOpen,!detailModal,portraitPending == nil {
                GeometryReader { proxy in
                    if let edge = ChapterBar.persistent(chapterPosition,enabled:persistentChapters,
                        chapters:!engine.chapters.isEmpty,full:expanded,landscape:proxy.size.width > proxy.size.height,
                        controls:false,locked:true,composing:inlineDM != nil,occupied:engine.feedback != nil) {
                        ChapterStripe(engine:engine,segments:engine.chapters,persistent:edge)
                    }
                }
                .allowsHitTesting(false)
            }
            if !covered,!engine.inPictureInPicture,!engine.controlsLocked,engine.storyPrompt == nil {
                if !custom,let commandOverlay { commandOverlay }
                if phase == .active,allowsDetailInput,!returningVideo,!showingBas,!drawerOpen,
                   !commentsOpen,inlineDM == nil,engine.seat.detail == token,portraitPending == nil {
                    if let action = engine.audioContinueAction,custom || !engine.inFullScreen,engine.recoveryHint == nil,
                       engine.qualityFailure == nil,engine.playbackIssues.signal == nil {
                        AudioContinuePrompt(engine:engine,action:action)
                            .padding(.horizontal,10).padding(.top,44)
                            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
                    } else {
                        PlaybackResumeFeedback(engine:engine)
                        if !engine.inFullScreen { SpeedGuideLayer(engine:engine) }
                    }
                }
            }
            WindowSwipeOverlay(feedback:windowFeedback)
                .onChange(of:windowGesture(landscape:landscape,covered:covered)) { windowFeedback.hint = nil }
                .onDisappear { windowFeedback.hint = nil }
            if let pending = engine.picturePreparation,pending.stage != .submitted,
               !covered,engine.seat.detail == token,phase == .active {
                VStack(spacing:6) {
                    PlayerLoadingIndicator(engine:engine,label:pending.stage.label)
                    Button("取消画中画") { engine.cancelPreparingPicture(pending.id) }
                        .buttonStyle(.bordered).tint(.white).font(.callout)
                        .accessibilityIdentifier("player-pip-cancel")
                }
                .padding(.horizontal,14).padding(.vertical,10)
                .background(.black.opacity(0.72),in:.rect(cornerRadius:12))
            } else if let control = engine.renewalControl,let hint = engine.recoveryMessage,
                      custom || !engine.inFullScreen,!covered,phase == .active,acceptsInput,
                      !returningVideo,!drawerOpen,!commentsOpen,engine.seat.detail == token {
                PlaybackRenewalNotice(engine:engine,control:control,hint:hint)
                    .frame(maxWidth:370,maxHeight:182).padding(.horizontal,16)
            } else if let hint = engine.recoveryMessage {
                VStack(spacing:8) {
                    ProgressView().tint(.white)
                    Text(hint).font(.caption).foregroundStyle(.white)
                }.padding().background(.black.opacity(0.75),in:.rect(cornerRadius:12)).allowsHitTesting(false)
                    .accessibilityElement(children:.ignore).accessibilityLabel(hint)
            } else if custom,let message = engine.customLoadingMessage {
                PlayerLoadingIndicator(engine:engine,label:message)
                    .padding(.horizontal,14).padding(.vertical,10)
                    .background(.black.opacity(0.48),in:.rect(cornerRadius:12)).allowsHitTesting(false)
            } else if !custom && (engine.requestingPicture || engine.busy || engine.buffering) {
                PlayerLoadingIndicator(engine:engine,label:engine.requestingPicture ? "正在开启画中画" : (engine.seekWaiting ? "正在定位播放位置" : (engine.buffering ? "缓冲中" : "加载中")))
            }
            if !covered,phase == .active,acceptsInput,!returningVideo,engine.seat.detail == token {
                if engine.qualityFailure != nil || engine.playbackIssues.signal != nil {
                    PlaybackIssueNotice(engine:engine)
                        .frame(maxHeight:.infinity,alignment:.top).padding(.top,42)
                } else { WeakPlaybackBanner(engine:engine) }
            }
            if let prompt = engine.storyPrompt, engine.ready, !engine.inFullScreen {
                BranchOverlay(engine:engine,question:prompt).id(prompt.id)
            }
            if !covered,!returningVideo,engine.seat.detail == token {
                SponsorPlaybackBanner(engine:engine,custom:custom)
            }
            if let error = engine.error, !expanded {
                PlaybackFailureNotice(engine:engine,message:error,link:engine.source?.link ?? entry.link,
                    information:{ showInformation = true },signIn:library.account == nil ? {
                        guard !library.privacy.locked,library.account == nil,engine.seat.detail == token else { return }
                        library.showLogin = true
                    } : nil)
                    .frame(maxWidth:460).padding(.horizontal,12)
            }
        }
        .overlay(alignment:.topLeading) {
            if custom && (engine.error != nil || engine.storyPrompt != nil || engine.inPictureInPicture) {
                Button {
                    playerBack()
                } label: {
                    Image(systemName:"chevron.left").frame(width:40,height:40)
                        .foregroundStyle(.white).background(.black.opacity(0.55),in:.circle)
                }.padding(4).accessibilityLabel(expanded ? "退出全屏" : "返回")
            }
        }
        .overlay(alignment:.leading) {
            if engine.storyPrompt == nil,!engine.inFullScreen { MissingSoundMenu(engine:engine).padding(8) }
        }
        .overlay(alignment:.topTrailing) {
            if !custom && landscape && engine.hasEpisodePanel && engine.storyPrompt == nil {
                Button {
                    showCollection = !engine.episodeGuide.hasParts
                    selectingEpisode = true
                } label: {
                    Image(systemName:"list.number").padding(10).background(.ultraThinMaterial,in:Circle())
                }.padding(10).accessibilityLabel("横屏选集")
            }
        }
        .overlay {
            Color.black.opacity(engine.busy && landscape ? 0.5 : 0)
                .animation(.easeInOut(duration:0.25),value:engine.busy).allowsHitTesting(false)
        }
    }
    private var landscapePage:VideoCommentPage? {
        let portrait = portraitAction ||
            PhoneExpansion.request(phoneMode,phone:UIDevice.current.userInterfaceIdiom == .phone,
                                   portraitAction:portraitAction) == .vertical
        guard LandscapeCommentPolicy.available(expanded:expanded,portrait:portrait,
                  picture:engine.inPictureInPicture,blocked:!custom || drawerUnavailable || !engine.ready) else { return nil }
        return fullscreenCommentPage
    }
    private var fullscreenCommentPage:VideoCommentPage? {
        guard expanded,custom,!drawerUnavailable,engine.ready,!library.privacy.locked,
              let page = warmDiscussion,page.session == library.historyScope,
              page.beganPrivately == privateOwnerMode else { return nil }
        #if DEBUG && targetEnvironment(simulator)
        if previewComments && page.subject == Subject(id:"777",type:1) { return page }
        #endif
        guard !engine.offline,engine.detailConfirmed,entry.aid > 0,
              page.subject == Subject(id:String(entry.aid),type:1) else { return nil }
        return page
    }
    private var backTarget:DetailBackPolicy {
        if inlineReturn.consumesBack { return .exitFull }
        return DetailBackPolicy.target(expanded:expanded,landscape:landscapeBounds && !portraitAction,
            stable:engine.inFullScreen && !returningVideo && !leavingDetail && !engine.requestingPicture,
            enabled:commentsOnBack,canComment:landscapePage != nil && !drawerOpen,
            showing:commentsOpen,theater:theater)
    }
    private func playerBack() {
        guard !leavingDetail,phase == .active,!inlineReturn.consumesBack else { return }
        if selectingEpisode { selectingEpisode = false; return }
        switch backTarget {
        case .comments:openLandscapeComments()
        case .keepLandscape:
            guard engine.seat.detail == token,library.activeVideo === engine,!library.privacy.locked else { return }
            engine.retainLandscapeOnBack()
            leaveVideo()
        case .exitFull:requestExpansion(false)
        case .exitTheater:setTheater(false)
        case .back:leaveVideo()
        }
    }
    private func openLandscapeComments() {
        guard landscapePage != nil,!drawerOpen else { return }
        commentsOpen = true
    }
    #if DEBUG && targetEnvironment(simulator)
    private var previewComments:Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--surface-check") && arguments.contains("--comments-check") &&
               item.key == SampleTransfer.sample.key
    }
    #endif
    private var currentDiscussion:VideoCommentPage? {
        guard !engine.offline,engine.detailConfirmed,let warmDiscussion,warmDiscussion.session == library.historyScope,
              warmDiscussion.beganPrivately == privateOwnerMode,
              warmDiscussion.subject == Subject(id:String(entry.aid),type:1) else { return nil }
        return warmDiscussion
    }
    private func inlinePane(_ size:CGSize,expandedHeight:CGFloat,singleColumn:Bool,stacked:Bool = false) -> InlinePlayerPane {
        let compact = stacked
            ? Double(LargeScreenDetailPolicy.compactHeight(expanded:expandedHeight,height:size.height))
            : inlinePresentation.compact(width:Double(size.width),height:Double(size.height),
                expanded:Double(expandedHeight),paused:inlinePaused,section:area)
        let viewport = InlineViewport(key:entry.key + library.historyScope.session.uuidString,
            width:Double(size.width),height:Double(size.height),expanded:Double(expandedHeight),
            enabled:canFold,visible:singleColumn && !expanded && !engine.inFullScreen,compact:compact,
            snapOnRelease:InlineViewport.snaps(collapseMode,tall:inlinePresentation.tall))
        return InlinePlayerPane(motion:inlinePlayer,layout:viewport,engine:engine,
                                reduced:reduceReturnMotion || steadyPlayer)
    }
    @ViewBuilder private var detailIntroduction:some View {
        summary
        if let issue = engine.storyIssue {
            HStack {
                Text(issue).font(.footnote).foregroundStyle(.secondary)
                Button("重试") { storyRetry += 1 }
            }
        } else if entry.interactive == true, let question = engine.story?.question {
            Button { engine.presentStory() } label: {
                Label(question.trigger == nil && !engine.canPresentStory ? "播完后选择 · " + question.title : question.title,
                      systemImage:"arrow.triangle.branch")
            }.disabled(!engine.canPresentStory)
        }
        if engine.live { LiveMessages(chat:chat,owner:library.account?.id ?? 0,landscape:landscapeBounds).id(library.historyScope) }
        if engine.offline { partList }
        if !engine.live && !engine.offline {
            if entry.episode == 0 { actionBar }
            partList
        }
    }
    @ViewBuilder private func detailFeed(_ relatedWidth:CGFloat) -> some View {
        if entryWork.relatedReady && (!related.isEmpty || relatedError != nil) {
            HStack {
                Text("相关推荐").font(.headline)
                Spacer()
                if entry.episode == 0 {
                    RelatedTagButton(words:$relatedTagKeywords)
                }
            }
        }
        if !related.isEmpty {
            let stacked = RelatedVideoCardPolicy.stacked(width:relatedWidth,listInset:16,
                cardInset:RelatedVideoCardPolicy.cardInset,scale:relatedScale)
            LazyVStack(spacing: 8) {
                ForEach(related,id:\.key) { video in
                    relatedRow(video,stacked:stacked)
                    .readingFrame { DetailReadingFrames(rows:[video.key:$0]) }
                    .id(video.key)
                }
            }.scrollTargetLayout()
        } else if entryWork.relatedReady,let relatedError {
            HStack {
                Text(relatedError).font(.caption).foregroundStyle(.secondary)
                Button("重试") {
                    if entry.episode == 0 {
                        RelatedVideoLookup.shared.invalidate(entry.bv,scope:library.historyScope)
                    }
                    relatedRetry += 1
                }.font(.footnote)
            }
        } else if entryWork.relatedReady && preparingRelated {
            ProgressView("加载相关推荐").font(.footnote).frame(maxWidth:.infinity)
        }
    }
    private func previewHeading(_ text:String,section:Int) -> some View {
        HStack {
            Text(text).font(.headline)
            Spacer()
            Button("查看全部",systemImage:"chevron.right") { area = section }
                .font(.footnote).buttonStyle(.borderless)
        }
    }
    @ViewBuilder private var companionPreview:some View {
        if tabletCommentsFirst {
            if !related.isEmpty {
                previewHeading("更多推荐",section:3)
                ScrollView(.horizontal,showsIndicators:false) {
                    LazyHStack(alignment:.top,spacing:12) {
                        ForEach(related.prefix(10),id:\.key) { video in
                            Button {
                                guard allowsDetailInput,canPublishRelated else { return }
                                chooseRelated(video)
                            } label: {
                                VStack(alignment:.leading,spacing:6) {
                                    Cover(video.cover).frame(width:160,height:90)
                                        .clipShape(.rect(cornerRadius:8))
                                    Text(video.title).lineLimit(2).font(.subheadline)
                                        .multilineTextAlignment(.leading)
                                }.frame(width:160,alignment:.leading)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        } else if let page = currentDiscussion {
            TabletCommentPreview(page:page,creator:entry.mid,rules:tabletCommentRules,current:{
                ownsEntry && currentDiscussion === page && !tabletCommentsFirst && !returningVideo &&
                    !leavingDetail && portraitPending == nil && !engine.portraitPager &&
                    !engine.inFullScreen && !engine.inPictureInPicture && !engine.requestingPicture
            },open:{ area = 1 }) {
                previewHeading(commentTotal.map { page.previewTitle + " " + Format.count($0) } ?? page.previewTitle,section:1)
            }.id(ObjectIdentifier(page))
        }
    }
    private var pinnedIntroHost:DetailReadingHost? {
        guard let host = readingHost else { return nil }
        let value = host.content
        return .init(session:pinnedReading,content:.init(scope:value.scope,keys:[],
            expanded:value.expanded,ready:value.ready,failed:value.failed,size:value.size))
    }
    private func pinnedDetails(_ metrics:LargeScreenDetailPolicy,height:CGFloat) -> some View {
        let combined = metrics.mode == .square
        let key = entry.key + library.historyScope.session.uuidString + (combined ? "/stacked" : "/intro")
        let viewport = InlineViewport(key:key,width:Double(metrics.infoWidth),height:Double(height),
                                      expanded:0,enabled:false,visible:false)
        let pane = InlinePlayerPane(motion:pinnedMotion,layout:viewport,engine:engine,
                                    reduced:reduceReturnMotion || steadyPlayer)
        // A second mount cannot own the comment scroll lease. The full
        // recommendation list is the sole recipient of row return anchors.
        let tracker = DiscussionPosition(memory:nil,section:0,mediaKey:entry.key,
            related:combined ? restoreScroll : nil,pane:pane,reading:combined ? readingHost : pinnedIntroHost,
            holdInline:holdInlineReading,mouseEnabled:entryActive && acceptsInput && phase == .active &&
                !holdInlineReading && detailPagingHold == nil)
        return InlineScrollingContent(pane:pane,tracker:tracker) {
            VStack(alignment:.leading,spacing:14) {
                detailIntroduction
                if combined && showRelated { detailFeed(metrics.infoWidth) }
                else if metrics.mode == .landscape { companionPreview }
            }
            .frame(maxWidth:.infinity,alignment:.leading)
            .padding(.horizontal,16).padding(.vertical,12)
            .coordinateSpace(name:"detail-reading-content")
        }
        .onScrollGeometryChange(for:Int.self) { geometry in
            Int(max(0,geometry.contentOffset.y + geometry.contentInsets.top).rounded())
        } action: { _,y in
            if combined,!holdInlineReading { departure.scrollY = Double(y) }
        }
        .accessibilityIdentifier("video-pinned-intro")
    }
    private func details(_ pane:InlinePlayerPane,relatedWidth:CGFloat,mode:LargeScreenDetailPolicy.Mode) -> some View {
        let area = detailSection(mode)
        let currentDiscussion = area == 1 ? self.currentDiscussion : nil
        let showFeed = area == 3 || (area == 0 && !mode.separateFeed)
        let tracker = DiscussionPosition(memory:currentDiscussion,section:showFeed ? 0 : (area == 0 ? 3 : area),
            mediaKey:entry.key,related:showFeed ? restoreScroll : nil,pane:pane,wide:mode.side,
            reading:showFeed ? readingHost : (area == 0 ? pinnedIntroHost : nil),
            holdInline:holdInlineReading || detailPagingHold != nil,allowRefresh:area == 1 && mayRefreshComments,
            tabTarget:detailTapTarget(area,mode:mode),tabReturn:detailTabTaps.request,
            mouseEnabled:entryActive && acceptsInput && phase == .active && !holdInlineReading &&
                detailPagingHold == nil && (area != 1 || !commentSuppressesReturn))
        return VStack(spacing:0) {
            controlBar(covered:pane.folded,mode:mode,selected:area)
                .onChange(of:detailTapTarget(area,mode:mode)) { _,current in
                    detailTabTaps.retain(current)
                }
                .onDisappear { detailTabTaps = .init() }
                .onGeometryChange(for:CGFloat.self) { $0.frame(in:.global).maxY } action: { detailStartY = $0 }
            Divider()
            InlineScrollingContent(pane:pane,tracker:tracker) {
                Group {
                    if area == 1 && entry.aid > 0 && !engine.offline {
                        if !entryWork.stagger || (entryWork.commentsReady && currentDiscussion != nil) {
                            Discussion(subject:Subject(id:String(entry.aid),type:1),seek:{ [session = engine.dlna.sessionID] time in engine.surfaceSeek(time,session:session) },
                                initial:currentDiscussion,duration:Int(engine.duration),picture:engine.inPictureInPicture,commentCreator:entry.mid)
                                .id(entry.key + library.historyScope.session.uuidString)
                        } else if engine.error != nil && !engine.detailConfirmed {
                            Empty("无法获取视频信息")
                        } else {
                            ProgressView("加载评论").frame(maxWidth:.infinity,minHeight:72)
                        }
                    }
                    else if area == 2 { noteList }
                    else if let tab = TabletContentPolicy.Tab(rawValue:area) {
                        TabletContentPane(tab:tab,engine:engine,current:entry,seat:token,
                            scope:library.historyScope,enabled:ownsEntry && allowsDetailInput &&
                                phase == .active && !returningVideo && !engine.storySwitching,
                            uploads:$tabletUploads,open:{ video in
                                guard ownsEntry,allowsDetailInput,phase == .active,!returningVideo,
                                      video.mid == entry.mid,!engine.inPictureInPicture,
                                      !engine.requestingPicture,!engine.storySwitching else { return }
                                pinnedMotion.holdForNavigation()
                                inlinePlayer.holdForNavigation()
                                descriptionRoute = .video(video,nil)
                            })
                    }
                    else {
                        VStack(alignment:.leading,spacing:14) {
                            if area != 3 { detailIntroduction }
                            if showRelated && showFeed && !engine.live && !engine.offline { detailFeed(relatedWidth) }
                        }
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .padding(.horizontal,16).padding(.vertical,12)
                        .coordinateSpace(name:"detail-reading-content")
                    }
                }
            }
            .onScrollGeometryChange(for:Int.self) { geometry in
                Int(max(0,geometry.contentOffset.y + geometry.contentInsets.top).rounded())
            } action: { _,y in
                guard !holdInlineReading,detailPagingHold == nil else { return }
                if showFeed { departure.scrollY = max(0,Double(y)-pane.travel) }
                let top = y <= 1 && pane.travel < 1
                if detailsAtTop != top { detailsAtTop = top }
            }
            .onPreferenceChange(DetailCommentSuppression.self) { commentSuppressesReturn = $0 }
            .modifier(detailPaging(mode,selected:area,width:relatedWidth,pane:pane))
            .gesture(freeDragGesture)
        }
        .onGeometryChange(for:Bool.self) { $0.size.width > 1 && $0.size.height > 1 } action: {
            if $0 { entryBodyPlaced = true }
        }
    }
    private func openEntry() {
        guard entryShown,!leavingDetail,library.ready else { return }
        let subject = portraitPending?.snapshot.item ?? portraitSubject ?? item
        if entryWork.stagger,entryWork.phase == .content,!restoring,engine.original == nil,
           !subject.cover.isEmpty,!library.stored.contains(where:{ $0.id == subject.key }) {
            engine.stageEntryCover(subject.cover)
        }
        enterPlayback()
    }
    private var entryActive:Bool {
        entryShown && library.ready && !leavingDetail && relatedRoute == nil && descriptionRoute == nil &&
            (!entryWork.stagger || (phase == .active && entryVisit != nil && !library.showLogin))
    }
    private var entryCanPrepare:Bool {
        entryShown && library.ready && !leavingDetail &&
            entryWork.playbackReady(reusing:restoring,settled:entryActive)
    }
    private var usesEntryPlacement:Bool {
        UIDevice.current.userInterfaceIdiom == .phone && playerHostSize.height >= playerHostSize.width &&
            !expanded && !engine.inFullScreen && !engine.inPictureInPicture && engine.error == nil
    }
    private var needsEntryFrames:Bool {
        guard entryActive,!entryWork.relatedReady,playerHostSize.width > 1,playerHostSize.height > 1 else { return false }
        if usesEntryPlacement {
            if entryWork.phase == .content && !entryBodyPlaced { return false }
            if entryWork.phase == .playback && !entryPlayerPlaced { return false }
        }
        return true
    }
    private func entryVisibility(_ id:UUID,_ shown:Bool) {
        if shown { entryVisit = id }
        else if entryVisit == id {
            entryVisit = nil
            entryWork.suspend()
            relatedLease = UUID()
            preparingRelated = false
        }
    }
    private func entryTick(_ id:UUID) -> Bool {
        guard id == entryVisit,needsEntryFrames else { return false }
        let placed = usesEntryPlacement
        let released = entryWork.frame(visible:true,bodyPlaced:placed ? entryBodyPlaced : nil,
                                      playerPlaced:placed ? entryPlayerPlaced : nil)
        if released == .playback { enterPlayback() }
        return needsEntryFrames
    }
    private var ownsEntry:Bool {
        entryActive && engine.seat.detail == token && library.activeVideo === engine &&
            !engine.offline && !engine.live
    }
    // RelatedVideoPublicationGate: a completed primary request (success or
    // failure) may fetch ahead. Keep those rows private until the final phase.
    // Keep existing recommendations and the live player in place through
    // preview and cancellation. Filtering and tag prefetch resume on settle.
    private var canPublishRelated:Bool { entryWork.relatedReady && ownsEntry && !returningVideo }
    private var relatedRequestKey:String {
        guard ownsEntry,!engine.busy else { return "" }
        return detailKey
    }
    private struct EntryLoadKey:Equatable {
        let subject:String
        let visit:UUID?
    }
    private var discussionKey:String {
        #if DEBUG && targetEnvironment(simulator)
        if previewComments { return library.historyScope.session.uuidString }
        #endif
        guard entryWork.commentsReady,ownsEntry else { return "" }
        guard !detailKey.isEmpty else { return "" }
        return detailKey + (privateOwnerMode ? "-private" : "-ordinary")
    }
    private func prepareDiscussion() async {
        guard !Task.isCancelled else { return }
        #if DEBUG && targetEnvironment(simulator)
        if previewComments {
            let preview = VideoCommentPage(aid:777,session:library.historyScope)
            warmDiscussion = preview
            await preview.load()
            return
        }
        #endif
        guard !discussionKey.isEmpty else {
            // start / view are transient stages when switching parts. Hold
            // the matching draft off screen until this video's detail returns.
            if let page = warmDiscussion,
               engine.offline || engine.live || page.session != library.historyScope ||
               page.beganPrivately != privateOwnerMode || entry.aid <= 0 ||
               page.subject != Subject(id:String(entry.aid),type:1) {
                warmDiscussion = nil
            }
            return
        }
        let current = entry
        let scope = library.historyScope
        let subject = Subject(id:String(current.aid),type:1)
        let first:VideoCommentPage
        // The previous visit may still be unwinding a cancelled first
        // request. Reuse loaded comments, not a cancelled busy placeholder.
        if let old = warmDiscussion,old.session == scope,old.subject == subject,
           old.beganPrivately == privateOwnerMode,
           old.page.started || !old.page.busy { first = old }
        else {
            first = VideoCommentPage(aid:current.aid,session:scope,expectedCount:current.commentCount ?? 0,
                                     retainingDraftsFrom:warmDiscussion)
            warmDiscussion = first
        }
        await first.load()
    }
    private var followingRequest:RelatedFollowing.Request? {
        guard ownsEntry,!privateOwnerMode,phase == .active,!library.privacy.locked,!library.showLogin,
              !engine.inPictureInPicture,!engine.inFullScreen,!engine.portraitPager,!leavingDetail,
              showRelated,entry.episode == 0,!detailKey.isEmpty,!engine.recommendations.isEmpty,
              let account = library.account,account.id > 0,library.historyScope.primary == account.id else { return nil }
        return .init(scope:library.historyScope,revision:library.relatedFollowing.revision,plan:engine.postLoad,detail:detailKey)
    }
    private func loadRelatedFollowing(_ request:RelatedFollowing.Request?) async {
        guard let request else { return }
        do {
            try await request.plan.wait(.following)
            guard followingRequest == request,
                  !library.relatedFollowing.valid(request.scope,at:ProcessInfo.processInfo.systemUptime) else { return }
            var mids = Set<Int>()
            for page in 1...4 {
                guard !Task.isCancelled,followingRequest == request,let params = request.fields(page:page) else { return }
                let data = try await Service.shared.scopedRequest(.getFollowings,params,scope:request.scope)
                guard !Task.isCancelled,followingRequest == request,data["list"].isList else { return }
                let rows = data["list"].list
                mids.formUnion(rows.map { $0["mid"].int }.filter { $0 > 0 })
                if rows.count < 50 { break }
            }
            guard !Task.isCancelled,followingRequest == request else { return }
            library.publishRelatedFollowing(mids,request:request)
        } catch { /* A missing badge cannot block playback or change a follow control. */ }
    }

    private func prepareRelated() async {
        guard !Task.isCancelled else { return }
        let lease = UUID()
        relatedLease = lease
        let key = relatedRequestKey
        guard !key.isEmpty else {
            preparingRelated = false
            // A detached page can share its transport with a newer mini host.
            if ownsEntry && detailKey.isEmpty { engine.recommendations = []; relatedError = nil }
            return
        }
        let current = entry
        let scope = library.historyScope
        let visit = entryVisit
        preparingRelated = true
        relatedError = nil
        if key != relatedKey { engine.recommendations = []; relatedCandidates = [] }
        defer { if lease == relatedLease { preparingRelated = false } }
        do {
            if relatedKey != key {
                let rows:[Media]
                if current.episode == 0 {
                    rows = try await RelatedVideoLookup.shared.page(current.bv,scope:scope)
                } else {
                    rows = try await Service.shared.related(current.bv,scope:scope)
                }
                try Task.checkCancellation()
                guard key == relatedRequestKey,lease == relatedLease,scope == library.historyScope,
                      visit == entryVisit else { return }
                relatedSource = rows
                relatedKey = key
            }
            projectRelated()
        } catch {
            if !Task.isCancelled,lease == relatedLease,key == relatedRequestKey,
               scope == library.historyScope,visit == entryVisit {
                relatedError = "相关推荐暂不可用"
            }
        }
    }
    private func projectRelated() {
        guard canPublishRelated,!relatedKey.isEmpty,relatedKey == detailKey,!engine.offline else { return }
        let filters:[PaiRules] = activeRules.isEmpty ? [] : PaiRules.active(scope:"feed")
        let candidates = RelatedVideoPolicy.visible(relatedSource,current:entry.bv,hiddenVideos:hiddenBvids,
                          hiddenAuthors:hiddenMids,keywords:hiddenKeywords,project:{ $0 })
        if entry.episode == 0 {
            let unified = ContentFilterPolicy.read(contentFilter)
            relatedCandidates = RelatedTagPolicy.originals(candidates) { rows in
                rows.filter { unified.allows($0,surface:.related) }.compactMap { filters.transform($0) }
            }
        } else {
            relatedCandidates = candidates.compactMap { filters.transform($0) }
        }
        _ = projectRelatedTags(prefetch:false)
    }
    private func projectRelatedTags(prefetch:Bool) -> [RelatedLookupKey] {
        guard canPublishRelated,!relatedKey.isEmpty,relatedKey == detailKey,!engine.offline else { return [] }
        let words = entry.episode == 0 ? RelatedTagPolicy.keywords(relatedTagKeywords) : []
        let result = RelatedVideoLookup.shared.project(relatedCandidates,scope:library.historyScope,
            words:words,prefetch:prefetch,unified:entry.episode == 0 ? ContentFilterPolicy.read(contentFilter) : .disabled)
        let visible = result.visible
        if engine.recommendations != visible { engine.recommendations = visible }
        relatedError = visible.isEmpty ? (relatedSource.isEmpty ? "暂时没有相关推荐" : "推荐内容已被过滤") : nil
        if let anchor = awaitingAnchor {
            restoreScroll = RelatedScrollTarget(anchor:anchor,items:visible)
            awaitingAnchor = nil
        }
        return result.missing
    }
    private func completeRelatedTags(_ batch:RelatedTagBatch?) async {
        guard let batch,batch == relatedBatch,!Task.isCancelled else { return }
        // A rule change and a new source may arrive in the same SwiftUI update.
        projectRelated()
        // A video with no category can now require two lookups. Keep the
        // existing global rate and queue limits and never retry a failed key
        // just because another row in this projection changed.
        var requested = Set<RelatedLookupKey>()
        for _ in 0..<2 {
            guard !Task.isCancelled,batch == relatedBatch else { return }
            let missing = projectRelatedTags(prefetch:true).filter { requested.insert($0).inserted }
            guard !missing.isEmpty else { break }
            await RelatedVideoLookup.shared.prefetch(missing) {
                guard !Task.isCancelled,batch == relatedBatch else { return }
                _ = projectRelatedTags(prefetch:false)
            }
        }
    }
    @ViewBuilder private func relatedRow(_ video:Media,stacked:Bool) -> some View {
        if entry.episode == 0 {
            RelatedVideoCard(engine:engine,item:video,parent:entry,seat:token,scope:library.historyScope,
                stacked:stacked,followsOwner:reactions?.follows,open:{
                    guard allowsDetailInput,canPublishRelated else { return }
                    chooseRelated(video)
                },visitOwner:{ author in
                    guard allowsDetailInput,canPublishRelated,author.mid == video.mid else { return }
                    descriptionRoute = .profile(author)
                })
        } else {
            HStack(spacing:4) {
                VideoCard(item:video,compact:true,onOpen:{ chooseRelated(video) },bpxTarget:.related)
                if engine.canShowDrawer,VideoUpNext.valid(video,current:entry) {
                    DrawerActions(engine:engine,item:video)
                }
            }
        }
    }
    private func chooseRelated(_ child:Media) {
        guard relatedRoute == nil,engine.detailConfirmed,let parent = engine.source,
              let row = related.firstIndex(where:{ $0.key == child.key }),!engine.inPictureInPicture else { return }
        readingSession.selectRow(child.key,y:departure.scrollY,current:readingScope)
        pinnedMotion.holdForNavigation()
        inlinePlayer.holdForNavigation()
        departure.select(child,row:row,parent:parent,session:library.historyScope)
        restoreScroll = nil
        relatedRoute = child
    }
    private func enterPlayback(waited:UUID? = nil) {
        guard entryCanPrepare else { return }
        if let visit = portraitPending {
            guard portraitCover == nil,visit.dismissed,phase == .active,!library.privacy.locked,
                  !library.showLogin,descriptionRoute == nil else { return }
            guard visit.accepts(library.historyScope,user:library.account?.id,seat:token) else {
                engine.discardPortrait(visit)
                portraitPending = nil
                portraitSubject = nil
                close()
                return
            }
            // A profile is pushed from the original detail host. Do not play
            // behind it or race a profile's own mini player on the way back.
            if let linked = visit.takeLinkedVideo() {
                descriptionRoute = .video(linked,nil)
                return
            }
            if let route = visit.takeBasVideo() {
                descriptionRoute = .video(route.item,route.seconds)
                return
            }
            if let author = visit.takeAuthor() {
                descriptionRoute = .profile(author)
                return
            }
            guard visit.canRestore(visible:entryShown,active:phase == .active,
                                   external:descriptionRoute != nil,locked:library.privacy.locked) else { return }
            if visit.shared {
                if engine.reclaimPortrait(visit,seat:token) {
                    portraitSubject = engine.source ?? visit.snapshot.item
                    portraitPending = nil
                    miniRequest = nil
                    engine.interacting = editing
                    return
                }
                engine.discardPortrait(visit)
            }
            // A standalone portrait player can also disappear while an
            // author profile starts music or opens another window's detail.
            let arrival = engine.portraitArrival(visit.departure,in:library,play:visit.snapshot.play)
            if arrival == .yieldToOwner,waited != visit.id,let other = library.activeVideo,
               other !== engine,library.mini == nil,library.pictureOwner == nil {
                portraitWait = visit.id
                return
            }
            portraitWait = nil
            guard arrival != .yieldToOwner,engine.seat.floating == nil,
                  engine.seat.detail == nil,engine.original == nil else {
                portraitPending = nil
                close()
                return
            }
            guard visit.matchesQueue(engine.playlist,watchLater:engine.watchLater) else {
                portraitPending = nil
                close()
                return
            }
            let selected = visit.snapshot
            portraitPending = nil
            portraitSubject = selected.item
            miniRequest = nil
            engine.seat.enter(token)
            let cursor = PortraitMainPlayerSyncPolicy.Cursor(selected.item,part:selected.part,
                seconds:selected.seconds,scope:visit.scope)
            engine.start(selected.item,library:library,jump:cursor == nil ? 0 : nil,
                         part:selected.part,forcedPlay:arrival == .resume,
                         selectedEpisode:selected.part != nil,portraitCursor:cursor)
            return
        }
        miniRequest = nil
        if restoring {
            guard engine.seat.detail == token,engine.original != nil,library.activeVideo === engine else { close(); return }
            restoring = false
            return
        }
        guard engine.original == nil,engine.seat.detail == nil,engine.seat.floating == nil else { return }
        engine.seat.enter(token)
        engine.playlist = playlist
        engine.watchLater = watchLater
        if let snapshot = heldParent {
            heldParent = nil
            guard snapshot.accepts(library.historyScope) else { close(); return }
            awaitingAnchor = snapshot.anchor
            engine.start(snapshot.parent,library:library,jump:snapshot.position,continuing:true,
                         forcedPlay:snapshot.play,online:true)
        } else if let subject = portraitSubject {
            let part = subject.cid > 0 ? subject.cid : nil
            engine.start(subject,library:library,part:part,selectedEpisode:part != nil)
        } else {
            // BAS confirmed an exact CID. A later metadata refresh must never
            // repair a deleted part by silently playing the main one.
            let part = exactEntry && item.episode == 0 && item.cid > 0 ? item.cid : nil
            engine.start(item,library:library,jump:jump,part:part,forcedPlay:firstPlay,online:onlineEntry,
                         selectedEpisode:part != nil,portraitCursor:portraitCursor)
        }
    }
    private func pageTab(_ title:String,_ id:Int,selected:Int,reserve:Bool = false) -> some View {
        Button {
            // VideoContentSection.onTabSelected changes pages on the first
            // tap. A second tap can return only the page actually on screen.
            let mode = detailLayout(playerHostSize).mode
            let target = detailTapTarget(id,mode:mode)
            detailTabTaps.tap(target,selected:detailSection(mode),
                              now:DispatchTime.now().uptimeNanoseconds / 1_000_000)
            requestedDetailArea = id
        } label: {
            // Changing reply counts should not move the adjacent tab, even
            // when the first count arrives after the toolbar is visible.
            ZStack {
                Text(title).font(.subheadline.bold()).lineLimit(1).hidden().accessibilityHidden(true)
                if reserve { Text("评论 999.9万").font(.subheadline.bold()).hidden().accessibilityHidden(true) }
                Text(title).font(.subheadline.weight(selected == id ? .bold : .medium))
                    .lineLimit(1).minimumScaleFactor(0.74)
                    .foregroundStyle(selected == id ? Color.accentColor : Color.secondary)
            }
            .frame(minHeight:44)
            .overlay(alignment:.bottom) {
                if selected == id { Capsule().fill(Color.accentColor).frame(width:22,height:3) }
            }
        }.background {
            GeometryReader { proxy in
                let rect = proxy.frame(in:.global)
                if rect.width > 0,rect.minX.isFinite,rect.maxX.isFinite {
                    Color.clear.preference(key:DetailTabSpans.self,value:[id:rect.minX...rect.maxX])
                }
            }
        }.accessibilityAddTraits(selected == id ? .isSelected : [])
            .accessibilityIdentifier("pai-tab-\(id)").id(id)
    }
    private func detailTabRow(_ mode:LargeScreenDetailPolicy.Mode,selected:Int) -> some View {
        HStack(spacing:12) {
            if !engine.live {
                if mode.hasIntroTab { pageTab("简介",0,selected:selected) }
                if showRelated && mode.separateFeed && !tabletCommentsFirst { pageTab("推荐",3,selected:selected) }
                if !engine.offline && entry.aid > 0 {
                    pageTab(commentTotal.map { "评论 " + Format.count($0) } ?? "评论",1,
                            selected:selected,reserve:mode.side && showCommentTotal)
                }
                if showRelated && mode.separateFeed && tabletCommentsFirst { pageTab("推荐",3,selected:selected) }
                ForEach(tabletTabs(mode)) { tab in
                    pageTab(tab.title,tab.rawValue,selected:selected)
                }
                pageTab("笔记",2,selected:selected)
            }
        }.fixedSize(horizontal:true,vertical:false)
    }
    private var detailTabOwner:String? {
        guard entryActive,phase == .active,allowsDetailInput,!holdInlineReading,!engine.storySwitching,
              !engine.requestingPicture,!engine.live,!engine.controlsLocked,!returnVoiceOver,
              engine.seat.detail == token,engine.source?.key == entry.key else { return nil }
        // Do not include the selected tab. Sliding back in the same gesture
        // is valid until the session, video, layout or set of tabs changes.
        return "\(token)/\(library.historyScope.session)/\(entry.key)"
    }
    private func detailPagingRegion(_ mode:LargeScreenDetailPolicy.Mode,selected:Int,
                                    width:CGFloat) -> DetailPagingPolicy.Region? {
        guard let owner = detailTabOwner,!selectingEpisode,!drawerOpen,!engine.inPictureInPicture,
              !detailModal,selected != 1 || !commentSuppressesReturn else { return nil }
        let tabs = DetailPagingPolicy.tabs(mode,related:showRelated,
            comments:!engine.offline && entry.aid > 0,commentsFirst:tabletCommentsFirst,
            additional:tabletTabs(mode).map(\.rawValue))
        guard tabs.count > 1,tabs.contains(selected) else { return nil }
        return .init(owner:owner,mode:mode,host:playerHostBounds,width:width,rtl:returnLayout == .rightToLeft,
                     theater:theater,tabs:tabs,selected:selected)
    }
    private func detailPaging(_ mode:LargeScreenDetailPolicy.Mode,selected:Int,width:CGFloat,
                              pane:InlinePlayerPane) -> DetailPagingSurface {
        let route = detailPagingRegion(mode,selected:selected,width:width)
        return DetailPagingSurface(region:route,blocked:[tagBounds,partBounds,chapterBounds],reduced:pane.reduced,
            held:$detailPagingHold,begin:{
                // Invalidate an already released collapse animation before its
                // completion can issue a pause against the replacement tab.
                pane.motion.holdForNavigation()
                detailTabTaps = .init()
            },select:{ owner,id in
                guard mode == detailLayout(playerHostSize).mode,area == owner.selected,
                      owner == detailPagingRegion(mode,selected:area,width:width),
                      owner.tabs.contains(id),id != area else { return }
                area = id
            },name:{ id in
                switch id {
                case 0:return "简介"
                case 1:return "评论"
                case 2:return "笔记"
                case 3:return "推荐"
                default:return TabletContentPolicy.Tab(rawValue:id)?.title ?? "切换"
                }
            })
    }
    private func detailTabs(_ mode:LargeScreenDetailPolicy.Mode,selected:Int) -> some View {
        let owner = detailTabOwner
        return detailTabRow(mode,selected:selected)
            .modifier(DetailTabStrip(owner:owner,mode:mode,host:playerHostBounds,
                rtl:returnLayout == .rightToLeft,selected:selected) { id in
                    guard let owner,owner == detailTabOwner,mode == detailLayout(playerHostSize).mode else { return }
                    area = id
                })
    }
    private func detailActions(covered:Bool) -> some View {
        HStack(spacing:12) {
            if NearbySession.shared.enabled,!privateOwnerMode,!engine.offline,
               PlayerNearbyUI.available(engine,key:engine.source?.key,library:library) {
                NearbyDetailButton()
            }
            if !engine.live {
                if !engine.offline {
                    Button {
                        if library.account == nil { library.showLogin = true } else { sendingDM = true }
                    } label: {
                        ViewThatFits(in:.horizontal) {
                            Text("发弹幕").font(.caption).fixedSize().padding(.horizontal,9)
                            Image(systemName:"square.and.pencil").frame(width:25)
                        }.frame(height:29).background(.quaternary,in:.capsule)
                    }.foregroundStyle(.secondary).accessibilityLabel("发送弹幕")
                }
                Button { danmaku.toggle() } label: {
                    Text("弹").font(.footnote.bold()).frame(width:26,height:24)
                        .overlay(RoundedRectangle(cornerRadius:6).stroke(lineWidth:1.4))
                }.foregroundStyle(danmaku ? Color.accentColor : Color.secondary).accessibilityLabel(danmaku ? "关闭弹幕" : "开启弹幕")
                if !custom { RateAction(engine:engine) }
            }
            if !covered { playbackSettingsMenu }
        }
    }
    private func controlBar(covered:Bool,mode:LargeScreenDetailPolicy.Mode,selected:Int) -> some View {
        ViewThatFits(in:.horizontal) {
            HStack(spacing:12) {
                detailTabs(mode,selected:selected)
                Spacer(minLength:0)
                detailActions(covered:covered)
            }
            VStack(spacing:0) {
                // Moving the toolbar actions to a second line does not imply
                // that the tabs themselves need a horizontal scroll view.
                ViewThatFits(in:.horizontal) {
                    detailTabs(mode,selected:selected).padding(.trailing,engine.live ? 0 : -DetailTabDrag.fitTolerance)
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal,showsIndicators:false) {
                            detailTabRow(mode,selected:selected)
                        }
                        .onChange(of:selected,initial:true) { proxy.scrollTo(selected,anchor:.center) }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
                detailActions(covered:covered).frame(maxWidth:.infinity,alignment:.trailing)
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .padding(.horizontal,14).font(.subheadline)
    }
    private var playbackSettingsMenu:some View {
            Menu {
                SessionBackgroundControls(engine:engine)
                if engine.canRequestPicture {
                    Button { engine.requestPicture() } label: { Label("桌面画中画",systemImage:"pip.enter") }
                }
                if !engine.live {
                    if engine.supportsMini {
                        Button { leaveVideo(mini:true) } label: { Label("应用内小窗",systemImage:"pip.enter") }
                    }
                    Toggle("BiliPai 播放控件",isOn:$useSurface).disabled(engine.inPictureInPicture)
                }
                if engine.externalDrawerSession != nil {
                    Button { drawerOpen = true } label: { Label(engine.externalDrawerTitle,systemImage:"list.bullet") }
                } else if engine.canShowDrawer,!engine.upcoming.items.isEmpty || (showRelated && !related.isEmpty) {
                    Button { drawerOpen = true } label: {
                        Label(showRelated ? "相关推荐与待播队列" : "待播队列",systemImage:"list.bullet")
                    }
                }
                Button { showInformation = true } label: { Label("播放信息与同步",systemImage:"waveform.path.ecg") }
                if let capture = frameAction {
                    Button("截取当前画面",systemImage:"camera.viewfinder",action:capture)
                }
                if offersVideoNotes {
                    Button { if offersVideoNotes { videoNotes = true } } label: {
                        Label("视频笔记",systemImage:"note.text")
                    }
                }
                if engine.canLeaveCache { Button("改用在线播放") { engine.leaveCache() } }
                Button { projectionPanel = true } label: { Label("投屏与 AirPlay",systemImage:"airplayvideo") }
                    .disabled(!engine.ready)
                if engine.compatible {
                    Button("切回原音视频线路") { engine.returnFromMP4() }
                } else if engine.canTryMP4 {
                    Button { engine.switchToMP4() } label: { Label("兼容播放 · 公开 MP4",systemImage:"film") }
                }
                if !engine.usingProjection && !engine.compatible && !engine.checkingMP4 { TrackControls(engine:engine) }
                if !engine.qualityMenu.isEmpty && !engine.dlna.active && !engine.dlna.busy {
                    let pair = engine.logPair
                    Section("清晰度") {
                        if let pending = engine.pendingTier {
                            Button { engine.stopFetchingTier(pending.id) } label: {
                                Label("取消获取画质",systemImage:"xmark.circle")
                            }
                        }
                        ForEach(engine.qualityMenu) { row in
                            Button { engine.selectQuality(row,pair:pair) } label: {
                                if engine.qualitySelected(row) { Label(engine.qualityActionTitle(row),systemImage:"checkmark") }
                                else { Text(engine.qualityActionTitle(row)) }
                            }.disabled(!row.selectable)
                        }
                    }
                }
                if !engine.live {
                    Button { engine.setLoopA() } label: { Label("设置 A 点", systemImage: "a.circle") }
                    Button { engine.setLoopB() } label: { Label("设置 B 点", systemImage: "b.circle") }
                    if engine.abLoop.hasAnyPoint { Button("关闭 AB 循环") { engine.clearLoop() } }
                }
                if !engine.live {
                    Button { library.enqueue(entry) } label: { Label("加入听视频", systemImage: "headphones") }
                    ListenInsertNextButton(item:entry)
                    Button(action:listenToVideo) { Label("转到听视频", systemImage: "play.circle") }
                    if !engine.offline {
                        Button("发送弹幕") {
                            if library.account == nil { library.showLogin = true } else { sendingDM = true }
                        }
                        Button("选择缓存分集") { pickingCache = true }
                        Button("视频配乐") { openMusic(nil) }
                        if let visit = bookmarkTarget {
                            let grant = bookmarkRevision
                            Button("记书签（当前进度）",systemImage:"bookmark.fill") { openBookmarks(visit,quick:true,revision:grant) }
                            Button("书签笔记",systemImage:"book") { openBookmarks(visit,quick:false,revision:grant) }
                        }
                        playerExtensionMenu
                        if entry.episode == 0 { Button("AI 视频总结",action:presentVideoSummary).disabled(!canPresentSummary) }
                        if companionOwner != nil { Button("视频伴读",systemImage:"bubble.left.and.text.bubble.right",action:presentCompanion) }
                    }
                    Button("弹幕样式与屏蔽") { tools = true }
                    Button { showingCaptions = true } label: { Label("字幕与语言",systemImage:"captions.bubble") }.disabled(!engine.ready)
                    if engine.subtitles.mode != .off { Button("关闭字幕") { engine.subtitles.display(.off) } }
                    else if engine.subtitles.primary != nil { Button("开启主字幕") { engine.subtitles.display(.primary) } }
                    else if engine.subtitles.secondary != nil { Button("开启副字幕") { engine.subtitles.display(.secondary) } }
                }
                TimerAction(engine: engine)
                if let url = entry.link { Link("在哔哩哔哩打开", destination: url) }
            } label: { Image(systemName: "slider.horizontal.3").frame(width: 32,height: 40) }.accessibilityLabel("播放设置")
    }
    @AppStorage("videoDetailShowOwnerFollow") private var showOwnerFollow = true
    @ViewBuilder private var ownerFollow:some View {
        if showOwnerFollow,!privateOwnerMode,!library.privacy.locked,engine.detailConfirmed,
           entry.kind == .video,entry.episode == 0,entry.mid > 0,entry.mid != library.account?.id {
            if let request = target,let follows = reactions?.follows {
                Button(follows ? "已关注" : "关注") {
                    guard phase == .active,request.id == target?.id,request.video.key == entry.key,
                          request.video.mid == entry.mid,request.owner == library.account?.id,
                          reactions?.follows == follows,!actionBusy,!privateOwnerMode,!library.privacy.locked else { return }
                    if follows { unfollow = request }
                    else { Task { await change(request,follow:true) } }
                }.buttonStyle(.bordered).controlSize(.small).disabled(actionBusy)
            } else if library.account == nil {
                Button("关注") {
                    if phase == .active,library.account == nil,!privateOwnerMode,!library.privacy.locked { library.showLogin = true }
                }.buttonStyle(.bordered).controlSize(.small)
            }
        }
    }
    private var ownerStats:some View {
        Group {
            if !ownerKey.isEmpty,statsKey == ownerKey,!statsForOwner.isEmpty {
                Text(statsForOwner.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).minimumScaleFactor(0.85)
            }
        }
    }
    @ViewBuilder private var contributors:some View {
        let team = engine.episodeGuide.team
        if let lead = team.first,lead.id == entry.mid,engine.detailConfirmed,entry.episode == 0,
           engine.episodeGuide.publication(for:entry,online:true) != nil {
            HStack {
                Text("创作团队").font(.subheadline.bold())
                Text("\(team.count) 人").foregroundStyle(.secondary).font(.caption)
                Spacer()
                if engine.countdown != nil || engine.afterCurrent { TimerAction(engine:engine).font(.caption) }
            }
            ScrollView(.horizontal,showsIndicators:false) {
                LazyHStack(spacing:14) {
                    HStack(spacing:5) {
                        creatorFace
                        VStack(alignment:.leading,spacing:3) {
                            creatorRow
                            Text(lead.role).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth:190,alignment:.leading)
                        ownerFollow
                    }
                    ForEach(team.dropFirst()) { member in
                        Divider().frame(height:32)
                        VideoMemberChip(member:member,engine:engine,mediaKey:entry.key,seat:token)
                    }
                }.padding(.vertical,3)
            }.accessibilityIdentifier("pai-creator-team")
            ownerStats
        } else {
            HStack {
                creatorFace
                VStack(alignment:.leading,spacing:3) {
                    creatorRow
                    ownerStats
                }
                Spacer()
                ownerFollow
                if engine.offline { Label("离线", systemImage: "arrow.down.circle").font(.caption) }
                if engine.countdown != nil || engine.afterCurrent { TimerAction(engine:engine).font(.caption) }
            }
        }
    }
    private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            contributors
            Text(entry.title).font(.title3.weight(.semibold)).lineSpacing(3).textSelection(.enabled)
                .readingFrame { DetailReadingFrames(title:$0) }
                #if DEBUG && targetEnvironment(simulator)
                .accessibilityIdentifier(observedDragCancel ? "video-detail-after-cancel" : "video-detail-title")
                #endif
            let publication = engine.episodeGuide.publication(for:entry,online:engine.detailConfirmed && !engine.offline)
            HStack(alignment:.top,spacing:4) {
                PlaybackCounts(item:entry,engine:engine,publication:publication)
                    .frame(maxWidth:.infinity,alignment:.leading)
                if canPresentSummary {
                    Button(action:presentVideoSummary) {
                        Label("AI 视频总结",systemImage:"sparkles")
                            .labelStyle(.iconOnly).frame(width:44,height:44).contentShape(Rectangle())
                    }.buttonStyle(.borderless).accessibilityIdentifier("detail-ai-summary")
                    if offersVideoNotes {
                        Button { if offersVideoNotes { videoNotes = true } } label: {
                            Label("视频笔记",systemImage:"note.text")
                                .labelStyle(.iconOnly).frame(width:44,height:44).contentShape(Rectangle())
                        }.buttonStyle(.borderless).accessibilityIdentifier("detail-video-notes")
                    }
                }
            }
            if let visit = bookmarkTarget {
                let grant = bookmarkRevision
                Button("书签笔记",systemImage:"bookmark") { openBookmarks(visit,quick:false,revision:grant) }
                    .font(.subheadline.weight(.medium)).accessibilityIdentifier("detail-video-bookmarks")
            }
            panelActions
            if companionOwner != nil {
                Button(action:presentCompanion) {
                    Label("视频伴读",systemImage:"bubble.left.and.text.bubble.right")
                        .font(.subheadline.weight(.medium)).padding(.vertical,6)
                }.accessibilityIdentifier("detail-video-companion")
            }
            if !engine.sponsorSegments.isEmpty {
                Button { sponsorCompose = true } label: {
                    Label("空降助手 · \(engine.sponsorSegments.count) 个片段",systemImage:"forward.end")
                }.font(.footnote)
            }
            if engine.sponsorMuted { Label("片段静音中",systemImage:"speaker.slash").font(.caption) }
            CreatorTeam(guide:engine.episodeGuide,publication:publication)
            if let reactionError, target != nil {
                HStack {
                    Text(reactionError).foregroundStyle(.secondary)
                    Button("重试") { reloadActions += 1 }
                }.font(.footnote)
            }
            if engine.dlna.active {
                Button { projectionPanel = true } label: {
                    Label("DLNA · " + (engine.dlna.device?.name ?? "电视遥控"),systemImage:"tv")
                }.accessibilityIdentifier("pai-dlna-active")
            } else if engine.projectionControlID != nil {
                Button { projectionPanel = true } label: { Label("正在投屏 · 播放控制",systemImage:"airplayvideo") }
                    .accessibilityIdentifier("cast-active-controls")
            } else if engine.usingProjection {
                Button { projectionPanel = true } label: { Label("投屏线路 · 选择设备或返回本机",systemImage:"airplayvideo") }
            } else if engine.checkingMP4 {
                HStack { ProgressView(); Text("正在检查兼容线路的画面和声音").font(.footnote) }
            } else if engine.compatible {
                Button { engine.returnFromMP4() } label: { Label("兼容播放 · 切回原线路",systemImage:"film") }
            } else { TrackSummary(engine:engine) }
            Group {
                if custom && !segments.isEmpty { PlayerChapters(engine:engine,chapters:segments) }
                else { ChapterList(engine:engine,segments:segments) }
            }
            .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action: { chapterBounds = $0 }
            .onDisappear { chapterBounds = .zero }
            if showDetailBGM,let request = musicRequest {
                DetailMusicRow(songs:detailSongs(request),select:openMusic)
            }
            let rich = engine.episodeGuide.descriptionText
            VideoIntroduction(item:entry,text:rich.characters.isEmpty ? VideoInfoPolicy.linkedDescription(entry.details) : rich,
                              tags:tags,choice:expandIntro,tagBounds:$tagBounds,route:$descriptionRoute,videoCode:publication?.bv,
                              openSong:{ tag in
                guard let request = musicRequest,let song = DetailMusicPolicy.Song(tag.track,key:request) else { return }
                openMusic(song)
            })
        }
    }
    private var actionBar: some View {
        let later = library.later.contains { $0.id == entry.id }
        let saved = library.stored.contains { $0.id == entry.key }
        let fetching = library.downloading.contains(entry.key)
        return VideoActionBar(
            stats: reactions?.stats ?? entry.actionStats,
            liked: reactions?.liked,
            disliked: reactions?.disliked,
            dislikeEnabled: !engine.offline && !actionBusy && (target == nil || reactions?.disliked != nil),
            favorited: reactions?.favorite,
            coined: (reactions?.coins ?? 0) > 0,
            later: later,
            saved: saved,
            fetching: fetching,
            enabled: entry.aid > 0 && engine.ready,
            likeEnabled: !engine.offline && !actionBusy && (target == nil || reactions?.liked != nil),
            coinEnabled: !engine.offline && !actionBusy,
            favoriteEnabled: !engine.offline && !actionBusy,
            laterEnabled: !library.changing.contains(entry.id),
            cacheEnabled: !((fetching || saved) && engine.parts.count < 2),
            shareURL: entry.link,onShare:videoShareAction,actionIdentity:entry.key + library.historyScope.session.uuidString,
            onLike: {
                guard let request = target else { library.showLogin = true; return }
                Task { await change(request,follow:nil) }
            },
            onTriple: {
                if let target { tripleTarget = target } else { library.showLogin = true }
            },
            onDislike: {
                guard let request = target else { library.showLogin = true; return }
                Task { await changeDislike(request) }
            },
            onCoin: {
                if let target { coinTarget = target } else { library.showLogin = true }
            },
            onFavorite: {
                if let target { updatingFolders = target } else { library.showLogin = true }
            },
            onComment: { area = 1 },
            onLater: { Task { await library.setLater(entry, add: !later) } },
            onNote: { noteMoment = Int(engine.surfaceClock) },
            onCache: { pickingCache = true }
        )
    }
    private func changeDislike(_ request:ActionTarget) async {
        guard target?.id == request.id,!actionInFlight.contains(request.id),let old = reactions?.disliked else { return }
        actionInFlight.insert(request.id)
        defer { actionInFlight.remove(request.id) }
        do {
            try await Service.shared.perform(.dislike(!old),for:request)
            guard target?.id == request.id,!Task.isCancelled else { return }
            actions?.applyDislike(!old)
            confirmation = ActionConfirmation(target:request.id,message:old ? "已取消点踩" : "已点踩")
        } catch is CancellationError {
            return
        } catch {
            guard target?.id == request.id else { return }
            engine.notice = error.localizedDescription
            reloadActions += 1
        }
    }
    private func change(_ request:ActionTarget,follow:Bool?) async {
        guard request.id == target?.id,!actionInFlight.contains(request.id),let previous = reactions else { return }
        actionInFlight.insert(request.id)
        defer { actionInFlight.remove(request.id) }
        do {
            if let follow {
                guard request.video.mid > 0,request.video.mid != request.owner,previous.follows == !follow,
                      request.video.key == entry.key,request.video.mid == entry.mid,ownsEntry,
                      showOwnerFollow,!privateOwnerMode,!library.privacy.locked,!engine.controlsLocked,
                      engine.detailConfirmed,phase == .active else { return }
                let scope = library.historyScope
                try await Service.shared.followVideoOwner(request,scope:scope,follow:follow)
                library.rememberPlaybackFollow(request.video.mid,following:follow,scope:scope)
                if request.id == target?.id,request.video.mid == entry.mid,
                   scope.accepts(library.historyScope,loggedIn:library.account?.id),!Task.isCancelled {
                    actions?.follows = follow
                    confirmation = ActionConfirmation(target:request.id,message:follow ? "已关注" : "已取消关注")
                }
            } else {
                guard let wasLiked = previous.liked else { return }
                try await Service.shared.perform(wasLiked ? .unlike : .like,for:request)
                if request.id == target?.id,!Task.isCancelled {
                    actions?.applyLike(!wasLiked)
                    confirmation = ActionConfirmation(target:request.id,message:wasLiked ? "已取消点赞" : "已点赞",like:!wasLiked)
                }
            }
        } catch is CancellationError { return }
        catch {
            if request.id == target?.id { engine.notice = error.localizedDescription; reloadActions += 1 }
        }
    }
    @ViewBuilder private var partList: some View {
        if let visit = engine.cachedListVisit {
            Button("缓存播放列表",systemImage:"list.bullet.rectangle") {
                guard phase == .active,engine.cachedListVisit?.id == visit.id else { return }
                showCollection = false
                selectingEpisode = true
            }.buttonStyle(.bordered).accessibilityIdentifier("offline-open-playlist")
        }
        if let resume = engine.resumeSuggestion,
           ResumePlayback.shouldPrompt(resume, enabled: true, prompted: { ResumePromptStore.prompted($0) }) {
            Button("继续观看 \(resume.label) · \(Format.clock(resume.positionMs / 1000))") {
                ResumePromptStore.remember(ResumePlayback.promptKey(resume))
                engine.start(engine.original ?? item,library:library,jump:resume.positionMs / 1000,
                             part:resume.cid,continuing:true,forcedPlay:true,selectedEpisode:true)
            }.buttonStyle(.bordered)
        }
        DetailEpisodeSelector(engine:engine,entry:entry,open:{ collection in
            showCollection = collection
            selectingEpisode = true
        },partBounds:$partBounds)
    }
    private var noteList: some View {
        let notes = library.notes.filter { $0.item.key == entry.key }
        return VStack(alignment: .leading, spacing: 16) {
            Button { noteMoment = Int(engine.surfaceClock) } label: {
                Label("记下 \(Format.clock(Int(engine.surfaceClock)))", systemImage: "square.and.pencil")
            }.buttonStyle(.bordered).disabled(!engine.ready)
            ForEach(notes) { note in
                HStack {
                    Button(Format.clock(note.second)) { [session = engine.dlna.sessionID] in engine.surfaceSeek(Double(note.second),session:session) }.monospacedDigit()
                    Text(note.text).frame(maxWidth: .infinity, alignment: .leading)
                    Button(role: .destructive) { library.deleteNote(note) } label: { Image(systemName: "trash") }
                }
            }
        }.padding().frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ListenProgress:View {
    let engine:Transport
    var body:some View {
        let total = engine.duration.isFinite ? max(0,engine.duration) : 0
        let limit = max(1,total)
        let current = engine.clock.isFinite ? max(0,engine.clock) : 0
        Slider(value:Binding(get:{ min(current,limit) },set:engine.seek),in:0...limit)
            .accessibilityLabel("收听进度").disabled(!engine.ready)
        HStack {
            Text(Format.clock(Int(exactly:current.rounded(.down)) ?? 0))
            Spacer()
            Text(Format.clock(Int(exactly:total.rounded(.down)) ?? 0))
        }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }
}

struct Listen: View {
    @Environment(Library.self) private var library
    private var engine: Transport { library.listener }
    @State private var selectingEpisode = false
    var body: some View {
        NavigationStack {
            List {
                if let entry = engine.source {
                    Section {
                        VStack(spacing: 14) {
                            Cover(entry.cover).aspectRatio(1.7, contentMode: .fit).clipShape(.rect(cornerRadius: 16))
                            Text(entry.title).font(.headline).lineLimit(2)
                            Text(entry.name).font(.subheadline).foregroundStyle(.secondary)
                            if engine.busy || engine.buffering { ProgressView() }
                            if let error = engine.error {
                                Text(error).foregroundStyle(.secondary).font(.footnote)
                                if engine.canRetryPlayback { Button(engine.retryLabel) { engine.retry() }.buttonStyle(.bordered) }
                            }
                            HStack {
                                TrackSummary(engine:engine)
                                Spacer()
                                Text("音频输出").font(.footnote)
                                SystemRoutePicker(video:false).frame(width:44,height:44)
                            }
                            if engine.ready && engine.episodeGuide.available && !library.temporaryListening {
                                Button { selectingEpisode = true } label: { Label("选集与合集",systemImage:"list.number") }
                                    .buttonStyle(.borderless)
                            }
                            if !engine.audioOptions.isEmpty || !engine.languages.isEmpty {
                                Menu("音质与配音") { TrackControls(engine:engine) }
                            }
                            if let action = engine.audioContinueAction {
                                AudioContinuePrompt(engine:engine,action:action)
                            }
                            ListenProgress(engine:engine)
                            HStack(spacing: 24) {
                                RateAction(engine: engine)
                                Button { library.next(-1) } label: { Image(systemName: "backward.end.fill") }.accessibilityLabel("上一首")
                                    .disabled(!library.canStepListen(-1))
                                Button { engine.toggle() } label: { Image(systemName: engine.toggleWillPause ? "pause.circle.fill" : "play.circle.fill").font(.largeTitle) }
                                    .accessibilityLabel(engine.toggleWillPause ? "暂停" : "播放").disabled(!engine.ready)
                                Button { library.next(1) } label: { Image(systemName: "forward.end.fill") }.accessibilityLabel("下一首")
                                    .disabled(!library.canStepListen(1))
                                TimerAction(engine: engine).labelStyle(.iconOnly)
                            }.buttonStyle(.borderless).font(.body)
                            if !library.listeningOffline {
                                ListenOrderControls()
                                if !engine.offline { PlayerNearbyButton(listener:engine) }
                            }
                        }.padding(.vertical, 10)
                    }
                }
                if library.listeningOffline {
                    Section {
                        Button("结束离线收听并返回原队列") { library.endWatchQueue() }
                    } footer: { Text("只播放本机同组缓存，按播放器的播完行为续播。原听视频队列已保留。") }
                } else if library.listeningLater {
                    Section {
                        Button("结束稍后再看并返回原队列") { library.endWatchQueue() }
                    } footer: { Text("按所选模式播放。队列编辑只在本次生效，稍后再看列表和原听视频队列均保留。") }
                }
                ListenQueueSection()
            }
            .navigationTitle("听视频")
            .onChange(of:library.ready && library.tab == 3,initial:true) {
                library.resumeListenerOnEntry()
            }
            .sheet(isPresented:$selectingEpisode) { EpisodePanel(engine:engine) }
            .toolbar {
                if !library.listeningOffline && library.queue.count > 1 {
                    ToolbarItem(placement:.topBarLeading) { EditButton() }
                }
                if engine.original != nil {
                    ToolbarItem(placement:.topBarTrailing) { Button("停止") { engine.stop() } }
                }
            }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
// Exercise the same detail and AVPlayer instance as a user. No test account or signed media URL in logs.
// Exercise the normal audio queue in two fresh simulator processes. The
// second process opens the actual Listen tab without manually starting a track.
struct ListenReplayCheck:View {
    @Environment(Library.self) private var library
    private var seed:Bool { ProcessInfo.processInfo.arguments.contains("--listen-seed") }
    var body:some View {
        ZStack {
            if library.ready && library.tab == 3 { Listen() }
            else { ProgressView("正在读取听视频队列") }
        }.task(id:library.ready) { if library.ready { await run() } }
    }
    private func run() async {
        let engine = library.listener
        let pid = ProcessInfo.processInfo.processIdentifier
        let name = seed ? "listen-seed" : "listen-resume"
        func fail(_ reason:String) {
            PlaybackCheck.report("\(name) failed: \(reason) pid=\(pid) " + engine.playbackDiagnostics,name:name)
        }
        guard library.account == nil,engine.original == nil,
              let copy = library.stored.first(where:{ $0.id == SampleTransfer.sample.key }),
              let audio = copy.audio,CacheTransfer.size(audio) == 726830,
              UserDefaults.standard.bool(forKey:"listenVideoAutoResume") == !seed else {
            fail("启动条件不符"); return
        }
        let start:Int
        if seed {
            start = 8
            library.enqueue(copy.item,play:true)
        } else {
            guard library.queue.contains(where:{ $0.key == copy.id }),
                  let item = library.history.first(where:{ $0.key == copy.id }),
                  (8...14).contains(item.progress) else { fail("曲目进度未持久化"); return }
            start = item.progress
            library.tab = 3
        }
        var first:Double?
        var sought = false
        for _ in 0..<160 {
            do { try await Task.sleep(for:.milliseconds(150)) } catch { return }
            if engine.error != nil { break }
            guard engine.audioOnly,engine.offline,engine.ready,engine.source?.key == copy.id,
                  let track = engine.player.currentItem,track.status == .readyToPlay,
                  let asset = track.asset as? AVURLAsset,asset.url.isFileURL,
                  asset.url.resolvingSymlinksInPath().path == audio.resolvingSymlinksInPath().path,
                  engine.player.timeControlStatus == .playing,engine.player.rate > 0 else { continue }
            if !seed,engine.installedPosition != Double(start) { fail("起播位置与上次记录不符"); return }
            if seed && !sought {
                engine.seek(Double(start))
                sought = true
                continue
            }
            let current = track.currentTime().seconds
            guard current.isFinite,current >= Double(start)-0.2 else { continue }
            guard current <= Double(start)+6 else { fail("起播偏移过大"); return }
            if first == nil { first = current }
            guard let first,current-first >= 0.55 else { continue }
            engine.pause()
            let position = Int(engine.clock)
            guard position >= start,position <= start+6,
                  library.history.first(where:{ $0.key == copy.id })?.progress == position else {
                fail("暂停未保存进度"); return
            }
            let jump = Int(engine.installedPosition ?? -1)
            PlaybackCheck.report("\(name) passed: pid=\(pid) start=\(start) position=\(position) jump=\(jump) file=m4a " + engine.playbackDiagnostics,name:name)
            return
        }
        fail("上游音轨没有前进")
    }
}

// Both cold launches use the production disk index and Transport. The public
// replay cannot fall back to the pinned fixture or reuse the warm player.
struct ColdPlaybackCheck: View {
    @Environment(Library.self) private var library
    @State private var engine = Transport()
    @State private var status = "正在读取磁盘缓存"
    private var fixture:Bool { ProcessInfo.processInfo.arguments.contains("--fixture-cold") }
    private var name:String { fixture ? "fixture-cold" : "offline" }

    var body:some View {
        VStack {
            NativePlayer(engine:engine,landscape:false).aspectRatio(16/9,contentMode:.fit)
            Text(fixture ? "上游样本 · 重启后播放" : "公网下载 · 重启后播放").font(.headline)
            Text(status)
            Text(engine.playbackDiagnostics).font(.caption.monospacedDigit())
            Spacer()
        }
        .task(id:library.ready) { if library.ready { await verify() } }
        .onDisappear { engine.stop() }
    }

    private func verify() async {
        let pid = ProcessInfo.processInfo.processIdentifier
        let prefix = fixture ? "Fixture cold" : "Offline"
        func fail(_ message:String) {
            status = message
            PlaybackCheck.report("\(prefix) failed: \(message) pid=\(pid) " + engine.playbackDiagnostics,name:name)
        }
        let key:String
        if fixture {
            key = SampleTransfer.sample.key
        } else {
            guard let expected = try? String(contentsOf:PlaybackCheck.publicKey,encoding:.utf8),
                  !expected.isEmpty,expected != SampleTransfer.sample.key else {
                fail("未找到本轮公网缓存标记"); return
            }
            key = expected
        }
        guard library.account == nil,!library.privacy.locked,
              let copy = library.stored.first(where:{ $0.id == key }),
              copy.bytes > 0,CacheTransfer.size(copy.video) > 0,
              copy.audio.map({ CacheTransfer.size($0) > 0 }) ?? true else {
            fail("重启后缓存缺失"); return
        }
        engine.start(copy.item,library:library,jump:3,forcedPlay:true)
        var last:Double?
        var advances = 0
        for _ in 0..<125 {
            do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
            if engine.error != nil { break }
            guard engine.playingCachedFiles(copy),engine.clock >= 3 else { last = nil; advances = 0; continue }
            if let last,engine.clock > last { advances += 1 }
            else if let last,engine.clock < last { advances = 0 }
            last = engine.clock
            if advances >= 3,engine.clock >= 4 {
                status = "已从磁盘重播"
                let source = fixture ? "upstream" : "public"
                PlaybackCheck.report("\(prefix) passed: cold source=\(source) pid=\(pid) bytes=\(copy.bytes) advances=\(advances) " + engine.playbackDiagnostics,name:name)
                return
            }
        }
        fail("本地音视频未连续前进")
    }
}

struct PlaybackCheck: View {
    static var publicKey:URL { FileManager.default.temporaryDirectory.appendingPathComponent("public-cache-key.txt") }
    @State private var sample:Media?
    @State private var problemText:String?
    var body:some View {
        NavigationStack {
            Group {
                if let sample { Detail(item:sample) }
                else if let problemText { Empty(problemText) }
                else { ProgressView("读取公开热门视频") }
            }.destinations()
        }.task {
            do {
                let list = try await Service.shared.channel(.popular,index:0)
                let candidates = list.filter { $0.duration > 20 && $0.duration <= 300 && !$0.portrait }
                guard let item = candidates.first(where:{ $0.duration > 60 && $0.duration < 180 }) ?? candidates.first else { throw Failure("无可用样本") }
                sample = item
            } catch {
                problemText = "公开列表请求失败"
                let code = (error as? Failure)?.code ?? (error as NSError).code
                Self.report("No public video sample available, api=\(code)")
            }
        }
    }
    static func report(_ text:String, name:String = "playback") {
        try? (text + "\n").write(to:FileManager.default.temporaryDirectory.appendingPathComponent(name + "-check.txt"),atomically:true,encoding:.utf8)
    }
}
extension DetailPlayer {
    private func exerciseOffline() async {
        guard let sample = engine.source,CacheJob.valid(sample),library.account == nil else {
            PlaybackCheck.report("Unavailable public cache sample",name:"offline-warm"); return
        }
        library.enqueueCache([sample],quality:16,resources:CacheOptions(captions:true,danmaku:true))
        // Give simctl time to capture the online player before switching the existing view.
        do { try await Task.sleep(for:.seconds(5)) } catch { return }
        engine.pause()
        for _ in 0..<325 {
            if let copy = library.stored.first(where: { $0.id == sample.key }) {
                let disk = LibraryFiles.read([SavedVideo].self,name:"offline.json")
                guard let persisted = disk?.first(where:{ $0.id == copy.id }),
                      persisted.bytes > 0, CacheTransfer.size(persisted.video) > 0,
                      persisted.audio.map({ CacheTransfer.size($0) > 0 }) ?? true else {
                    PlaybackCheck.report("Offline persistence failed",name:"offline-warm"); return
                }
                let dm = persisted.resources?.segments.count ?? 0
                let cc = persisted.resources?.captions == true
                if cc, (try? await CacheTransfer.captions(persisted))?.isEmpty != false {
                    PlaybackCheck.report("Subtitle cache unreadable",name:"offline-warm"); return
                }
                if let n = persisted.resources?.segments.min() {
                    do { _ = try await CacheTransfer.bullets(persisted,segment:n) }
                    catch { PlaybackCheck.report("Danmaku cache unreadable",name:"offline-warm"); return }
                }
                engine.start(persisted.item,library:library,jump:3)
                for _ in 0..<100 {
                    do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
                    if engine.error != nil { break }
                    if engine.offline,engine.hasAdvancingTracks,engine.clock >= 4 {
                        guard engine.playingCachedFiles(persisted),persisted.id != SampleTransfer.sample.key else {
                            PlaybackCheck.report("Warm replay did not use public cache files",name:"offline-warm"); return
                        }
                        do { try persisted.id.write(to:PlaybackCheck.publicKey,atomically:true,encoding:.utf8) }
                        catch { PlaybackCheck.report("Unable to persist public cache key",name:"offline-warm"); return }
                        PlaybackCheck.report("Warm replay passed: bytes=\(persisted.bytes) danmakuSegments=\(dm) captions=\(cc) " + engine.playbackDiagnostics,name:"offline-warm")
                        return
                    }
                }
                PlaybackCheck.report("Local playback failed " + engine.playbackDiagnostics,name:"offline-warm"); return
            }
            if let job = library.cacheJobs.first(where:{ $0.id == sample.key }),job.state == .failed {
                let reason = job.issue.contains("http") ? "network" : String(job.issue.prefix(100))
                PlaybackCheck.report("Cache failed \(job.track) \(job.offset) / \(job.total) \(reason)",name:"offline-warm"); return
            }
            do { try await Task.sleep(for:.milliseconds(400)) } catch { return }
        }
        PlaybackCheck.report("Cache timed out",name:"offline-warm")
    }
    private func exercisePlayback() async {
        let fixture = ProcessInfo.processInfo.arguments.contains("--fixture")
        guard fixture || ProcessInfo.processInfo.arguments.contains("--playback") else { return }
        for _ in 0..<300 {
            if engine.error != nil {
                PlaybackCheck.report("Playback failed " + engine.playbackDiagnostics,name:fixture ? "fixture":"playback")
                return
            }
            if engine.hasAdvancingTracks && engine.clock >= 1.5 {
                engine.pause()
                guard engine.player.rate == 0 else { PlaybackCheck.report("Pause failed",name:fixture ? "fixture":"playback"); return }
                if fixture {
                    guard engine.chapters.count == 3,engine.chapters.allSatisfy({ $0.image.isEmpty }),
                          let next = Chapter.adjacent(engine.clock,in:engine.chapters,forward:true),next.seek == 8 else {
                        PlaybackCheck.report("Offline chapters not restored",name:"fixture"); return
                    }
                    engine.jumpChapter(next)
                } else { engine.seek(8) }
                for _ in 0..<75 {
                    do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
                    if abs(engine.player.currentTime().seconds - 8) < 0.5 {
                        engine.speed(1.25); engine.play()
                        for _ in 0..<75 {
                            do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
                            if engine.clock >= 9 && engine.hasAdvancingTracks && abs(engine.player.rate - 1.25) < 0.01 {
                                if fixture {
                                    guard engine.offline,let stored = library.stored.first(where:{ $0.id == entry.key }),
                                          stored.separateAudio,CacheTransfer.size(stored.video) == 16338,
                                          stored.audio.map({ CacheTransfer.size($0) }) == 726830 else {
                                        PlaybackCheck.report("Fixture size or offline routing failed",name:"fixture"); return
                                    }
                                    do { try await engine.exerciseLocalProjection() }
                                    catch {
                                        PlaybackCheck.report("Fixture projection failed " + ((error as? Failure)?.message ?? "media") + " " + engine.playbackDiagnostics,name:"fixture")
                                        return
                                    }
                                    let snapshot:String
                                    do { snapshot = try await engine.exerciseSponsorPlayback() }
                                    catch {
                                        PlaybackCheck.report("Sponsor mute test failed " + error.localizedDescription + " " + engine.playbackDiagnostics,name:"fixture")
                                        return
                                    }
                                    let ambient:String
                                    do { ambient = try await AmbientPlaybackCheck.run(engine) }
                                    catch {
                                        PlaybackCheck.report("Ambient failed " + ((error as? Failure)?.message ?? "media") + " " + engine.playbackDiagnostics,name:"fixture")
                                        return
                                    }
                                    PlaybackCheck.report("Fixture passed: local sponsor two-track mute, volume restore and undo skip, BiliPai 30s MP4, M4A, two SRT exports, local video, audio, resume, chapter jump and 1.25x seek, projection and local restore. " + ambient + " " + snapshot + " " + engine.playbackDiagnostics,name:"fixture")
                                    return
                                }
                                PlaybackCheck.report("Playback passed: public video, pause, seek and 1.25x resume. " + engine.playbackDiagnostics)
                                await exerciseOffline()
                                return
                            }
                        }
                        PlaybackCheck.report("Resume failed " + engine.playbackDiagnostics,name:fixture ? "fixture":"playback")
                        return
                    }
                }
                PlaybackCheck.report("Seek failed " + engine.playbackDiagnostics,name:fixture ? "fixture":"playback")
                return
            }
            do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
        }
        PlaybackCheck.report("Playback timed out " + engine.playbackDiagnostics,name:fixture ? "fixture":"playback")
    }
}
#endif

#if DEBUG && targetEnvironment(simulator)
struct RecoveryCheck:View {
    @Environment(Library.self) private var library
    @State private var engine = Transport()
    @State private var result = "正在验证播放线路恢复"
    var body:some View {
        VStack {
            NativePlayer(engine:engine,landscape:false).aspectRatio(16/9,contentMode:.fit)
            Text(result).font(.headline)
            Text(engine.playbackDiagnostics).font(.caption.monospacedDigit())
            Spacer()
        }
        .task {
            if ProcessInfo.processInfo.arguments.contains("--loopback") {
                result = "正在验证本机 HTTP 分段播放与画质切换"
                do {
                    try await engine.exerciseLoopback(library)
                    result = "备用线路已恢复，160×90 → 320×180 → 160×90"
                    PlaybackCheck.report("Loopback passed: 404 fallback, 160x90, paused seek and change to 320x180, playing switch to 160x90, first frames and synchronized audio. " + engine.playbackDiagnostics,name:"loopback")
                } catch {
                    result = error.localizedDescription
                    PlaybackCheck.report("Loopback failed: " + result + " " + engine.playbackDiagnostics,name:"loopback")
                }
                return
            }
            do {
                let startup = try await engine.exerciseRecovery(library)
                result = "备用视频和音频线路已恢复"
                PlaybackCheck.report("Recovery passed: simulated decoder error to pinned AVC while paused, delayed video, delayed and missing audio keeping the video item, ordinary audio fallback, 96 kHz FLAC to 48 kHz AAC and back keeping video, single-file H.264/AAC, native rapid paused seeks, mute, sync calibration, paused and playing track replacement, synchronized 1.5x resume, speed lock, unlock, manual override with three synchronized advances, missing picture, wrong audio track, interruption resume, manual pause and denied resumption, offline P1/P2/P1. " + startup + " " + engine.playbackDiagnostics,name:"recovery")
            } catch {
                result = error.localizedDescription
                PlaybackCheck.report("Recovery failed: " + result + " " + engine.playbackDiagnostics,name:"recovery")
            }
        }
        .onDisappear { engine.stop() }
    }
}

struct LocalPlaybackCheck:View {
    @Environment(Library.self) private var library
    @State private var sample:Media?
    var body:some View {
        NavigationStack {
            Group {
                if let sample { Detail(item:sample) }
                else { ProgressView("正在验证上游双轨缓存") }
            }.destinations()
        }.task {
            do {
                let item = SampleTransfer.sample
                guard library.account == nil,!library.stored.contains(where:{ $0.id == item.key }) else { throw Failure("请使用全新的模拟器") }
                try SampleTransfer.seed()
                library.enqueueCache([item],quality:16,resources:CacheOptions(captions:true))
                for _ in 0..<125 {
                    try await Task.sleep(for:.milliseconds(200))
                    if let entry = library.stored.first(where:{ $0.id == item.key }) {
                        guard entry.resources?.availableCaptions.count == 2,let sound = entry.audio,try Data(contentsOf:sound) == Data(contentsOf:SampleTransfer.file(SampleTransfer.audio)),
                              try Data(contentsOf:entry.video) == Data(contentsOf:SampleTransfer.file(SampleTransfer.video))
                        else { throw Failure("缓存校验失败") }
                        let output = try await CachedExport.prepare([entry],mode:.video,includeCaptions:true) { _,_ in }
                        defer { output.discard() }
                        guard output.errors.isEmpty,let mp4 = output.files.first,mp4.pathExtension == "mp4",
                              output.files.filter({ $0.pathExtension == "srt" }).count == 2 else { throw Failure("合并或双语字幕导出失败") }
                        let asset = AVURLAsset(url:mp4)
                        let seconds = try await asset.load(.duration).seconds
                        let videoTracks = try await asset.loadTracks(withMediaType:.video)
                        let audioTracks = try await asset.loadTracks(withMediaType:.audio)
                        guard abs(seconds-30) < 0.2,videoTracks.count == 1,audioTracks.count == 1 else { throw Failure("合并文件轨道或时长异常") }
                        for url in output.files where url.pathExtension == "srt" {
                            let rows = try CaptionDocument.decode(Data(contentsOf:url),name:url.lastPathComponent)
                            guard rows.count == 1 else { throw Failure("导出字幕损坏") }
                        }
                        let music = try await CachedExport.prepare([entry],mode:.audio,includeCaptions:false) { _,_ in }
                        defer { music.discard() }
                        guard let m4a = music.files.first,try Data(contentsOf:m4a) == Data(contentsOf:sound) else { throw Failure("独立音轨导出不完整") }
                        sample = entry.item; return
                    }
                    if let job = library.cacheJobs.first(where:{ $0.id == item.key }),job.state == .failed { throw Failure(job.issue) }
                }
                throw Failure("缓存超时")
            } catch {
                let message = (error as? Failure)?.message ?? String((error as NSError).code)
                PlaybackCheck.report("Fixture failed " + message,name:"fixture")
            }
        }
    }
}

// Deterministic simulator UI fixture for the production VideoActionBar and
// VideoResponseState. All responses are labelled constructed samples.
struct PlayerActionsPreview: View {
    private static let sampleMedia: Media = {
        var item = Media(Wire(["bvid":"BV1xx411c7mD","aid":170001,"cid":1,"mid":7,
                               "title":"构造的互动样本","duration":120]))!
        item.actionStats = VideoActionStats(Wire(["like":9999,"coin":200,"favorite":300,
                                                  "share":0,"reply":42]))
        return item
    }()
    private static let sampleTarget = ActionTarget(PlayerActionsPreview.sampleMedia,owner:7,limit:2)!
    private static var seed: VideoResponseState {
        VideoResponseState(PlayerActionsPreview.sampleTarget,Wire(["like":0,"dislike":0,"favorite":0,"coin":0]))
    }
    @State private var state = PlayerActionsPreview.seed
    @State private var status = "就绪"
    @State private var later = false
    @State private var saved = false
    @State private var failNextLike = false
    @State private var testExpansion:Bool? = false
    @State private var testBounds = CGRect.zero
    @State private var testRoute:DescriptionDestination?
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                Text("互动操作样本（构造响应）").font(.headline).accessibilityIdentifier("actions-probe")
                Text(status).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("actions-status")
                VideoActionBar(
                    stats:state.stats, liked:state.liked, disliked:state.disliked, dislikeEnabled:true,
                    favorited:state.favorite,
                    coined:(state.coins ?? 0) > 0, later:later, saved:saved, fetching:false,
                    enabled:true, likeEnabled:true, coinEnabled:true, favoriteEnabled:true,
                    laterEnabled:true, cacheEnabled:true, shareURL:state.target.video.link,
                    onLike:{
                        if failNextLike {
                            failNextLike = false
                            status = "点赞失败"
                            return
                        }
                        let next = state.liked != true
                        state.applyLike(next)
                        status = next ? "已点赞" : "已取消点赞"
                    },
                    onTriple:{ status = "等待三连确认" },
                    onDislike:{
                        state.applyDislike(state.disliked != true)
                        status = state.disliked == true ? "已点踩" : "已取消点踩"
                    },
                    onCoin:{
                        let current = state.coins ?? 0
                        guard current < 2 else { status = "已达投币上限"; return }
                        state.applyCoin(added:1,personalTotal:current+1,alsoLike:false)
                        status = "投币成功"
                    },
                    onFavorite:{
                        let next = state.favorite != true
                        state.applyFavorite(next)
                        status = next ? "已收藏" : "已取消收藏"
                    },
                    onComment:{ status = "已打开评论" },
                    onLater:{
                        later.toggle()
                        status = later ? "已添加到稍后看" : "已从稍后看移除"
                    },
                    onNote:{ status = "已记录笔记时间" },
                    onCache:{
                        saved.toggle()
                        status = saved ? "已缓存" : "已取消缓存"
                    }
                )
                Button(failNextLike ? "下次点赞失败：开" : "下次点赞失败：关") {
                    failNextLike.toggle()
                    status = failNextLike ? "下次点赞失败：开" : "下次点赞失败：关"
                }.buttonStyle(.bordered).accessibilityIdentifier("actions-fail-like")
                VideoIntroduction(item:state.target.video,text:VideoInfoPolicy.richDescription([
                    Wire(["type":2,"raw_text":"创作成员","biz_id":7]),
                    Wire(["raw_text":"  视频 BV1xx411c7mD · #音乐#"] )
                ],fallback:""),tags:DetailTag.parse([Wire(["tag_name":"音乐"]),Wire(["tag_name":"创作"])]),
                                  choice:$testExpansion,tagBounds:$testBounds,route:$testRoute)
                Text("播放器手势反馈（构造值）").font(.headline)
                VStack(spacing:10) {
                    PlayerFeedbackPill(value:.volume(68,muted:false))
                    PlayerFeedbackPill(value:.brightness(36))
                    PlayerFeedbackPill(value:.speed(1.5,temporary:true,lockable:true))
                    PlayerFeedbackPill(value:.message("+10 秒","goforward"))
                }
                .frame(maxWidth:.infinity).padding(.vertical,14)
                .background(LinearGradient(colors:[.indigo,.blue,.teal],startPoint:.topLeading,endPoint:.bottomTrailing),
                            in:.rect(cornerRadius:20))
            }.padding()
        }
    }
}
#endif
