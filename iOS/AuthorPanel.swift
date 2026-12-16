// GPL-3.0 · DynamicSidebar, DynamicScreen and DynamicViewModel.
import SwiftUI

@MainActor @Observable final class AuthorDirectory {
    private var user = 0
    private var current = UUID()
    private var following:[FollowedAuthor] = []
    private var live:[FollowedAuthor] = []
    private var recent:[FollowedAuthor] = []
    private var page = 0
    private(set) var busy = false
    private(set) var hasMore = false
    private(set) var failed = false
    private(set) var activity = AuthorReadState()
    private(set) var pinned = Set<Int>()
    private(set) var hidden = Set<Int>()
    var selected:Int?
    var showHidden = false {
        didSet { if !showHidden,let selected,hidden.contains(selected) { self.selected = nil } }
    }
    func list(me:Account,order:FollowedAuthor.Order) -> [FollowedAuthor] {
        FollowedAuthor.sorted(live + following + recent,me:me,order:order,pinned:pinned,hidden:hidden,
                              showHidden:showHidden,living:Set(live.map(\.id)),activity:activity)
    }
    func living(_ id:Int) -> Bool { live.contains { $0.id == id } }
    func observe(_ posts:[Update]) {
        var ids = Set(recent.map(\.id))
        for post in posts where post.mid > 0 && !post.name.isEmpty && ids.insert(post.mid).inserted {
            recent.append(FollowedAuthor(id:post.mid,name:post.name,face:post.avatar))
        }
        activity.collect(posts,selected:selected)
        if let selected { activity.read(selected) }
    }
    func load(_ id:Int,refresh:Bool) async {
        guard id > 0,!Task.isCancelled else { return }
        if id != user {
            user = id
            let defaults = UserDefaults.standard
            pinned = Set(defaults.array(forKey:"dynamicPinned-\(id)") as? [Int] ?? [])
            hidden = Set(defaults.array(forKey:"dynamicHidden-\(id)") as? [Int] ?? [])
        }
        guard refresh || (hasMore && !busy) else { return }
        let ticket = UUID()
        current = ticket
        busy = true; failed = false
        defer { if current == ticket { busy = false } }
        let index = refresh ? 1 : page+1
        let service = Service.shared
        async let flags:[Int:Bool]? = refresh ? (try? await service.authorUpdates(user:id)) : nil
        async let active:[FollowedAuthor]? = refresh ? (try? await service.activeAuthors(user:id)) : nil
        let response = try? await service.authorPage(user:id,index:index)
        guard !Task.isCancelled,current == ticket else { return }
        if let (items,more) = response {
            if refresh { following = [] }
            var keys = Set(following.map(\.id))
            let added = items.filter { keys.insert($0.id).inserted }
            following += added
            hasMore = more && !added.isEmpty
            page = index
        } else { failed = true }
        let (updates,broadcasts) = await (flags,active)
        guard !Task.isCancelled,current == ticket else { return }
        if let broadcasts { live = broadcasts }
        if let updates { activity.refresh(updates,selected:selected) }
    }
    func pin(_ id:Int) {
        guard user > 0,id > 0,id != user,!hidden.contains(id) else { return }
        if !pinned.insert(id).inserted { pinned.remove(id) }
        save()
    }
    func hide(_ id:Int) {
        guard user > 0,id > 0 else { return }
        if !hidden.insert(id).inserted { hidden.remove(id) }
        else {
            pinned.remove(id)
            if selected == id { selected = nil }
        }
        save()
    }
    #if DEBUG && targetEnvironment(simulator)
    func fixture() {
        following = [FollowedAuthor(id:10,name:"置顶作者",face:""),FollowedAuthor(id:11,name:"新动态",face:""),
                     FollowedAuthor(id:12,name:"已隐藏",face:""),FollowedAuthor(id:13,name:"最近活跃",face:"")]
        live = [FollowedAuthor(id:14,name:"直播中",face:"")]
        pinned = [10]; hidden = [12]
        activity.refresh([11:true,14:true],selected:nil)
    }
    #endif
    private func save() {
        let defaults = UserDefaults.standard
        defaults.set(Array(pinned),forKey:"dynamicPinned-\(user)")
        defaults.set(Array(hidden),forKey:"dynamicHidden-\(user)")
    }
}

struct AuthorPanel:View {
    let me:Account
    @Bindable var directory:AuthorDirectory
    @AppStorage("dynamicOrder") private var order = FollowedAuthor.Order.updates.rawValue
    @AppStorage("dynamicUpUpdateRedDotVisible") private var redDotVisible = DynamicReturnPolicy.defaultRedDotVisible
    var body:some View {
        let list = directory.list(me:me,order:FollowedAuthor.Order(rawValue:order) ?? .updates)
        HStack(spacing:4) {
            ScrollView(.horizontal) {
                LazyHStack(spacing:7) {
                    avatar(nil)
                    ForEach(list) { item in
                        avatar(item).contextMenu {
                            if item.id != me.id,!directory.hidden.contains(item.id) {
                                Button(directory.pinned.contains(item.id) ? "取消置顶" : "置顶") { directory.pin(item.id) }
                            }
                            Button(directory.hidden.contains(item.id) ? "取消隐藏" : "隐藏头像") { directory.hide(item.id) }
                        }
                    }
                    if directory.busy { ProgressView().frame(width:48) }
                    else if directory.hasMore || directory.failed {
                        Button(directory.failed ? "重试" : "更多") {
                            Task { await directory.load(me.id,refresh:directory.failed) }
                        }.font(.footnote).frame(minWidth:44,minHeight:44)
                    }
                }.padding(.vertical,5)
            }.scrollIndicators(.hidden)
            Menu {
                Picker("排序",selection:$order) {
                    ForEach(FollowedAuthor.Order.allCases,id:\.rawValue) { option in
                        Text(option.label).tag(option.rawValue)
                    }
                }
                Toggle("显示 UP 更新红点",isOn:$redDotVisible)
                Toggle("显示已隐藏头像",isOn:$directory.showHidden)
                Button("刷新关注列表") { Task { await directory.load(me.id,refresh:true) } }
            } label: {
                Image(systemName:"slider.horizontal.3").frame(width:36,height:44)
            }.accessibilityLabel("动态头像与排序")
        }
    }
    private func avatar(_ person:FollowedAuthor?) -> some View {
        let id = person?.id
        let selected = directory.selected == id
        let label = person?.name ?? "全部动态"
        let shownUpdates = DynamicReturnPolicy.displayedUpdates(directory.activity.visible, redDotVisible: redDotVisible)
        let unread = !selected && id.map { shownUpdates.contains($0) } == true
        let live = id.map { directory.living($0) } == true
        let hidden = id.map { directory.hidden.contains($0) } == true
        return Button {
            directory.selected = id
        } label: {
            VStack(spacing:6) {
                Group {
                    if let person { Cover(person.face,symbol:"person.fill") }
                    else { Image(systemName:"rectangle.stack.fill").font(.title3).frame(maxWidth:.infinity,maxHeight:.infinity).background(Color.accentColor.opacity(0.12)) }
                }.frame(width:44,height:44).clipShape(Circle())
                .overlay { Circle().stroke(selected ? Color.accentColor : live ? .pink : .clear,lineWidth:2) }
                .overlay(alignment:.topTrailing) {
                    if unread { Circle().fill(.red).frame(width:10,height:10).overlay(Circle().stroke(Color.canvas,lineWidth:1.5)) }
                }
                .overlay(alignment:.bottom) {
                    if live { Text("直播").font(.system(size:9,weight:.semibold)).padding(.horizontal,4).foregroundStyle(.white).background(.pink,in:.capsule) }
                }
                HStack(spacing:1) {
                    if let id,directory.pinned.contains(id) { Image(systemName:"pin.fill").font(.system(size:9)) }
                    Text(label).font(.caption2).lineLimit(1)
                }.foregroundStyle(selected ? Color.accentColor : Color.primary)
            }.frame(width:58).contentShape(.rect).opacity(hidden ? 0.5 : 1)
        }.buttonStyle(.plain).accessibilityLabel(label + (unread ? "，有新动态" : "") + (live ? "，直播中" : ""))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

#if DEBUG && targetEnvironment(simulator)
struct AuthorPanelPreview:View {
    @State private var directory = AuthorDirectory()
    private let me = Account(Wire(["isLogin":true,"mid":1,"uname":"本人"]))!
    var body:some View {
        NavigationStack {
            VStack(alignment:.leading,spacing:14) {
                AuthorPanel(me:me,directory:directory)
                Divider()
                ForEach(directory.list(me:me,order:.updates)) { row in
                    HStack {
                        Image(systemName:directory.pinned.contains(row.id) ? "pin.fill" : "person.fill")
                        Text(row.name)
                        Spacer()
                        if directory.activity.visible.contains(row.id) { Text("有新动态").font(.footnote).foregroundStyle(.secondary) }
                    }
                }
                Spacer()
            }.padding(14).navigationTitle("动态")
        }.onAppear { directory.fixture() }
    }
}
#endif
