// GPL-3.0 · VideoNoteSection.htmlToDocument / VideoNoteTimestampRoundTripTest
import Foundation

// A pasted label is only a lookup key. Never derive a CID, a part number
// or a seek position from the clipboard, even when it resembles a tag.
enum VideoNotePastePolicy {
    typealias Edit = VideoNoteSelection.Edit
    struct Hit {
        let range:NSRange
        let stamp:VideoNoteStamp
    }
    struct Fragment {
        let edit:Edit
        var hits:[Hit] = []
    }
    struct Plan {
        let fragments:[Fragment]
        var retained = 0
        var copied = 0
    }
    private static let pattern = try? NSRegularExpression(pattern:#"\[(?:P[0-9]+ )?\p{Nd}+:\p{Nd}{2}\]"#)

    static func plan(_ edit:Edit,in shown:VideoNoteSelection) -> Plan? {
        let plain = Plan(fragments:[Fragment(edit:edit)])
        guard edit.clipboard,edit.text.contains("["),let pattern else { return plain }
        let markers = shown.markers
        guard !markers.isEmpty else { return plain }
        let original = shown.string as NSString
        let groups = Dictionary(grouping:markers) { original.substring(with:$0.range) }
        var available:[String:(stamp:VideoNoteStamp,count:Int)] = [:]
        for (label,group) in groups {
            guard let stamp = group.first?.stamp,stamp.cid > 0,stamp.seconds >= 0,
                  stamp.index >= 0,stamp.index < stamp.cidCount,
                  group.allSatisfy({ $0.stamp == stamp }) else { continue }
            available[label] = (stamp,group.count)
        }
        let body = edit.text as NSString
        var hits:[Hit] = []
        for match in pattern.matches(in:edit.text,range:NSRange(location:0,length:body.length)) {
            let key = body.substring(with:match.range)
            guard let known = available[key],known.count > 0,Range(match.range,in:edit.text) != nil else { continue }
            hits.append(.init(range:match.range,stamp:known.stamp))
            available[key] = (known.stamp,known.count-1)
        }
        guard !hits.isEmpty else { return plain }
        let selected = markers.filter { NSIntersectionRange(edit.range,$0.range).length > 0 }
        if selected.isEmpty {
            return Plan(fragments:[Fragment(edit:edit,hits:hits)],copied:hits.count)
        }

        // Replacing an entire selection copied from this draft must not
        // both preserve its cloud tags and insert a second set of them.
        // Keep selected tags in place and replace the gaps between them.
        // Partial tags, changed ordering or a quote in that selection have
        // no lossless mapping to the saved operations.
        guard !shown.parts.contains(where:{ part in
            if case .quote = shown.source[part.index] {
                return NSIntersectionRange(part.range,edit.range).length > 0
            }
            return false
        }) else { return nil }
        var fragments:[Fragment] = []
        var oldStart = edit.range.location,newStart = 0,matched = 0
        var copies:[Hit] = []
        func appendGap(oldEnd:Int,newEnd:Int) {
            let target = NSRange(location:oldStart,length:oldEnd-oldStart)
            let source = NSRange(location:newStart,length:newEnd-newStart)
            let value = body.substring(with:source)
            var gap = Edit(range:target,text:value)
            if let rich = edit.pasted,source.length > 0 {
                var start = 0
                gap.pasted = rich.compactMap { run in
                    let string = run.text as NSString
                    let overlap = NSIntersectionRange(source,NSRange(location:start,length:string.length))
                    defer { start += string.length }
                    guard overlap.length > 0 else { return nil }
                    let local = NSRange(location:overlap.location-start,length:overlap.length)
                    return VideoNoteText.Run(text:string.substring(with:local),formats:run.formats)
                }
            }
            // A newline generated between adjacent tag chips is not an
            // editable text operation. Insert at the boundary if needed.
            if target.length > 0,shown.ranges(target).isEmpty {
                if original.substring(with:target) == value { gap = Edit(range:.init(location:oldStart,length:0),text:"") }
                else { gap = Edit(range:.init(location:oldStart,length:0),text:value,pasted:gap.pasted) }
            }
            fragments.append(Fragment(edit:gap,hits:copies))
            copies = []
        }
        for hit in hits {
            if matched < selected.count,selected[matched].stamp == hit.stamp {
                let marker = selected[matched]
                guard NSIntersectionRange(marker.range,edit.range) == marker.range else { return nil }
                appendGap(oldEnd:marker.range.location,newEnd:hit.range.location)
                oldStart = NSMaxRange(marker.range)
                newStart = NSMaxRange(hit.range)
                matched += 1
            } else {
                let range = NSRange(location:hit.range.location-newStart,length:hit.range.length)
                copies.append(.init(range:range,stamp:hit.stamp))
            }
        }
        guard matched == selected.count else { return nil }
        appendGap(oldEnd:NSMaxRange(edit.range),newEnd:body.length)
        return Plan(fragments:fragments,retained:matched,copied:hits.count-matched)
    }

    struct Split {
        let blocks:[VideoNoteBlock]
        let owner:Int?
        let offset:Int
    }
    // Split only the inserted span. A label typed by the user elsewhere
    // in the paragraph is not a marker. Preserve the original row on the
    // first text fragment and inherit its unknown fields on continuations.
    static func split(_ row:VideoNoteText,origin:Int?,at start:Int,through end:Int,hits:[Hit]) -> Split? {
        guard !hits.isEmpty,start >= 0,end <= row.text.utf16.count else { return nil }
        var tail = row,consumed = 0
        var blocks:[VideoNoteBlock] = []
        var owner:Int?
        for hit in hits {
            let cut = start+hit.range.location-consumed
            guard cut >= 0,consumed+cut+hit.range.length <= end else { return nil }
            if cut > 0 {
                guard let pair = tail.split(at:cut,origin:origin) else { return nil }
                if owner == nil { owner = blocks.count }
                blocks.append(.text(pair.left))
                tail = pair.right
            }
            let label = NSRange(location:0,length:hit.range.length)
            guard let rest = tail.replacing(label,with:"") else { return nil }
            tail = rest
            consumed += cut+hit.range.length
            blocks.append(.stamp(hit.stamp))
        }
        var offset = Int.max
        if !tail.text.isEmpty {
            if owner == nil { owner = blocks.count }
            blocks.append(.text(tail))
            offset = end-consumed
        }
        return Split(blocks:blocks,owner:owner,offset:offset)
    }
}
