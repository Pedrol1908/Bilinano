// GPL-3.0 · VideoPostcardModels and VideoPostcardRenderer
import Foundation

enum FramePostcardPolicy {
    enum Template:String,CaseIterable,Sendable {
        case cinema = "电影胶片"
        case polaroid = "相纸明信片"
        case atmosphere = "流光卡片"

        var inset:Double {
            switch self { case .cinema:return 56; case .polaroid:return 98; case .atmosphere:return 64 }
        }
        func height(aspect:Double) -> Double {
            let requested = aspect.isFinite && aspect > 0 ? aspect : 16.0 / 9
            let width = 1200 - inset * 2
            switch self {
            case .cinema:return min(840,max(420,width/min(2.4,max(0.65,requested))))
            case .polaroid:return min(820,max(440,width/min(2.1,max(0.7,requested))))
            case .atmosphere:return min(820,max(440,width/min(2.2,max(0.7,requested))))
            }
        }
        func quoted(_ text:String) -> String {
            let line = FrameAnnotationPolicy.line(text,limit:110)
            guard !line.isEmpty else { return "" }
            switch self {
            case .cinema:return "「" + line + "」"
            case .polaroid:return "“" + line + "”"
            case .atmosphere:return line
            }
        }
    }
    static func timestamp(_ ms:Int) -> String {
        let total = max(0,ms/1000)
        let pair = String(format:"%02d:%02d",total/60%60,total%60)
        return total >= 3600 ? "\(total/3600):" + pair : pair
    }
    static func metadata(title:String,author:String,time:Int,date:Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.dateFormat = "yyyy.MM.dd"
        let title = FrameAnnotationPolicy.line(title,limit:34).replacingOccurrences(of:"\n",with:" ")
        let up = FrameAnnotationPolicy.line(author,limit:18).replacingOccurrences(of:"\n",with:" ")
        return [title,up.isEmpty ? "" : "UP " + up,timestamp(time),formatter.string(from:date),"BiliPai"]
            .filter { !$0.isEmpty }.joined(separator:" · ")
    }
    static func note(_ quote:String,_ mood:String) -> String {
        [quote,mood].map { FrameAnnotationPolicy.line($0,limit:160) }.filter { !$0.isEmpty }.joined(separator:"\n\n")
    }
    struct Design:Equatable,Sendable {
        var template:Template = .cinema
        var quote:String
        var mood = ""
        var details = true
    }
}
