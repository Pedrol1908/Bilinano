// GPL-3.0 · VideoHdrPresentationPolicy.kt
struct VideoHDRPolicy:Equatable,Sendable {
    let headroom:Double
    let brightness:Double
    init(hdr:Bool,controls:Bool,bullets:Bool,soften:Bool = true) {
        guard hdr,soften else { headroom = 0; brightness = 1; return }
        brightness = bullets ? 0.78 : 1
        headroom = controls ? (bullets ? 1.6 : 1.8) : (bullets ? 2.5 : 0)
    }
    var constrained:Bool { headroom > 0 }
}
