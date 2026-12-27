// GPL-3.0 · BpxActionMenus. The selected row owns its presentation.
import SwiftUI

struct BpxRowChoice:Identifiable {
    let visit:BpxPanelVisit
    var id:UUID { visit.id }
}

struct BpxRowMenu:View {
    let options:BpxMenuInvocation.Input
    @Binding var selection:BpxRowChoice?
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privacy = false
    @AppStorage(BpxLocalTrackStore.revisionKey) private var revision = ""
    private var enabled:Bool {
        options.belongsToRow && !privacy && !library.privacy.locked && !library.showLogin &&
            selection == nil && revision == BpxLocalTrackStore.revision
    }
    var body:some View {
        if enabled {
            let choices = BpxLocalTrackStore.shortcuts(options.target)
            let owner = library.historyScope
            if !choices.isEmpty {
                Menu("扩展操作",systemImage:"puzzlepiece.extension") {
                    ForEach(choices) { choice in
                        Button(choice.title) {
                            guard enabled,phase == .active,let action = choice.action,
                                  action.target == options.target,
                                  owner.accepts(library.historyScope,loggedIn:library.account?.id) else { return }
                            let call = BpxMenuInvocation(action:action,input:options)
                            let visit = BpxPanelVisit(video:nil,script:choice.script,revision:revision,menu:call,rowOwner:owner)
                            selection = BpxRowChoice(visit:visit)
                        }
                    }
                }
            }
        }
    }
}

extension View {
    @MainActor func bpxRowPanel(_ choice:Binding<BpxRowChoice?>,options:BpxMenuInvocation.Input) -> some View {
        sheet(item:choice) { selected in
            if selected.visit.menu?.input.matches(options) == true {
                BpxDetailPanel(visit:selected.visit,engine:nil).id(selected.id)
            } else {
                Color.clear.onAppear { choice.wrappedValue = nil }
            }
        }.onChange(of:options) {
            if let previous = choice.wrappedValue?.visit.menu?.input,!previous.matches(options) {
                choice.wrappedValue = nil
            }
        }
    }
}
