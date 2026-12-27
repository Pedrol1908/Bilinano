// GPL-3.0 · SponsorBlockDailySummaryWorker, SponsorBlockInsightPolicy
import SwiftUI
import UserNotifications

@MainActor private enum SponsorDailyDelivery {
    static let id = "bilipai.sponsor.daily"
    static let testID = "bilipai.sponsor.example"
    static func post(_ content:SponsorInsight.Daily,at date:Date?) async throws {
        let value = UNMutableNotificationContent()
        value.title = content.title
        value.body = content.body
        value.sound = .default
        let trigger = date.map {
            UNCalendarNotificationTrigger(dateMatching:Calendar.current.dateComponents(
                [.year,.month,.day,.hour,.minute,.second],from:$0),repeats:false)
        }
        let request = UNNotificationRequest(identifier:date == nil ? testID : id,content:value,trigger:trigger)
        try Task.checkCancellation()
        try await UNUserNotificationCenter.current().add(request)
    }
    // Serialise changes across scenes. A late completion from a previous
    // history scope cannot restore an older request after cancellation.
    private static var job:Task<Void,Never>?
    private static var token = UUID()
    static func update(_ library:Library) {
        let key = UUID()
        let scope = library.historyScope
        token = key
        let previous = job
        previous?.cancel()
        job = Task { @MainActor [weak library] in
            await previous?.value
            defer { if token == key { job = nil } }
            guard token == key,!Task.isCancelled else { return }
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers:[id])
            let config = SponsorBlock.config()
            guard config.dailySummaryNotificationEnabled == true,let library,
                  scope.accepts(library.historyScope,loggedIn:library.account?.id),
                  !UserDefaults.standard.bool(forKey:"privateMode") else { return }
            let access = await center.notificationSettings().authorizationStatus
            guard access == .authorized || access == .provisional || access == .ephemeral,
                  !Task.isCancelled,token == key,let rows = try? await SponsorInsightStore.shared.records(scope)
            else { return }
            let now = Date.now
            guard !Task.isCancelled,token == key,scope == library.historyScope,
                  config == SponsorBlock.config(),!UserDefaults.standard.bool(forKey:"privateMode"),
                  let scheduled = SponsorInsight.Daily.date(config.dailySummaryMinute,now:now),
                  let message = SponsorInsight.Daily.notification(config:config,
                      summary:SponsorInsight.Summary(rows,now:now)) else { return }
            try? await post(message,at:scheduled)
        }
    }
}

struct SponsorDailyHost:ViewModifier {
    let library:Library
    @AppStorage(SponsorBlockConfig.key) private var stored:Data?
    @AppStorage("privateMode") private var privateMode = false
    @Environment(\.scenePhase) private var phase
    func body(content:Content) -> some View {
        content
            .onChange(of:library.historyScope,initial:true) { SponsorDailyDelivery.update(library) }
            .onChange(of:library.sponsorInsightRevision) { SponsorDailyDelivery.update(library) }
            .onChange(of:stored) { SponsorDailyDelivery.update(library) }
            .onChange(of:privateMode) { SponsorDailyDelivery.update(library) }
            .onChange(of:phase) { if phase == .active { SponsorDailyDelivery.update(library) } }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.significantTimeChangeNotification)) { _ in
                SponsorDailyDelivery.update(library)
            }
    }
}

struct SponsorDailySettings:View {
    @Binding var config:SponsorBlockConfig
    @State private var asking = false
    @State private var errorText:String?
    @State private var request:UUID?
    private var active:Binding<Bool> {
        Binding(get:{ config.dailySummaryNotificationEnabled == true },set:{ enabled in
            if enabled { authorize(test:false) }
            else { config.dailySummaryNotificationEnabled = false }
        })
    }
    private var moment:Binding<Date> {
        Binding(get:{
            let minute = SponsorInsight.Daily.minute(config.dailySummaryMinute)
            return Calendar.current.date(bySettingHour:minute/60,minute:minute%60,second:0,of:Date()) ?? Date()
        },set:{ date in
            let parts = Calendar.current.dateComponents([.hour,.minute],from:date)
            config.dailySummaryMinute = (parts.hour ?? 21)*60 + (parts.minute ?? 0)
        })
    }
    private func authorize(test:Bool) {
        guard !asking else { return }
        asking = true
        let id = UUID()
        request = id
        Task { @MainActor in
            defer { if request == id { asking = false; request = nil } }
            do {
                // Local notices only. This does not register an APNs token.
                try await PushCenter.shared.permission()
                guard request == id else { return }
                if test {
                    try await SponsorDailyDelivery.post(.example(config.dailySummaryNotificationPrefix),at:nil)
                } else { config.dailySummaryNotificationEnabled = true }
            } catch { if request == id { errorText = error.localizedDescription } }
        }
    }
    var body:some View {
        Section {
            Toggle("每日汇总通知",isOn:active).disabled(asking)
            if config.dailySummaryNotificationEnabled == true {
                DatePicker("汇总时间",selection:moment,displayedComponents:.hourAndMinute)
                TextField(SponsorInsight.Daily.defaultPrefix,text:Binding(
                    get:{ config.dailySummaryNotificationPrefix ?? "" },
                    set:{ config.dailySummaryNotificationPrefix = String($0.prefix(80)) }))
                    .accessibilityLabel("通知开头")
            }
            Button("发送测试通知") { authorize(test:true) }.disabled(asking)
            if let errorText { Text(verbatim:errorText).font(.caption).foregroundStyle(.red) }
        } header: { Text("空降助手通知") } footer: {
            Text("保存后生效。仅在当天指定时间前有跳过记录时安排本地汇总。无痕模式下不安排。测试通知使用示例数据，点击即发送。")
        }
        .onDisappear { request = nil; asking = false }
    }
}
