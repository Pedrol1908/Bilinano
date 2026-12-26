// GPL-3.0 · PortraitCommentPresentationPolicy.kt, PortraitVideoPager.kt
// and VideoCommentSheetHost.kt. All distances are local to the pager.
struct PortraitCommentPolicy:Equatable,Sendable {
    let height,offset,progress,scale,translation:Double
    static func dismiss(offset:Double,height:Double) -> Bool {
        height.isFinite && height > 0 && offset.isFinite && offset >= height * 0.22
    }
    init(width:Double,height container:Double,aspect:Double?,drag:Double,
         zoom:Double = 1,verticalOffset:Double = 0,author:Bool = false) {
        let h = container.isFinite ? max(0,container) : 0
        height = h * (author ? UPPreviewPolicy.fraction : 0.60)
        offset = min(height,drag.isFinite ? max(0,drag) : 0)
        progress = height > 0 ? 1 - offset / height : 0
        var picture = h
        let bottom:Double
        if let aspect,aspect.isFinite,aspect > 0,width.isFinite,width > 0,h > 0 {
            // AVKit fits first, then applies the user's zoom and translation.
            // Use the bottom edge of the visible picture, excluding letterboxing.
            let fitted = min(h,max(1,(width / max(0.1,aspect)).rounded()))
            let factor = zoom.isFinite && zoom > 0 ? zoom : 1
            let pan = verticalOffset.isFinite ? verticalOffset : 0
            picture = min(h,fitted * factor)
            bottom = min(h,max(0,(h + fitted * factor) / 2 + pan))
        } else { bottom = h }
        let target = author ? UPPreviewPolicy.fit(height:h,picture:picture) : 0.58
        scale = 1 - (1 - target) * progress
        let visibleBottom = h - height * progress
        translation = visibleBottom - bottom * scale - (h - bottom) * (1 - progress)
    }
}
