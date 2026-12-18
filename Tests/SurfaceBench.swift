// GPL-3.0 · AVKit output identity, isolated from playback, rendering and network.
// The old sampler formatted two object identifiers and a Media.key string.
// Transport now invalidates its watch on a source change and matches the item
// and controller within that binding. Keep all objects alive during both runs.
import Foundation

@main struct SurfaceBench {
    struct Sample {
        let item,host:NSObject
        let bv:String
        let cid:Int
    }
    @inline(never) static func stringKey(_ sample:Sample) -> String {
        let key = "\(sample.bv)#\(sample.cid)"
        return String(describing:ObjectIdentifier(sample.item)) + "|" + key + "|" +
            String(describing:ObjectIdentifier(sample.host))
    }
    @inline(never) static func output(_ sample:Sample) -> SurfaceWatch.Output {
        SurfaceWatch.Output(sample.item,sample.host)
    }
    static func main() {
        let items = (0..<8).map { _ in NSObject() }
        let hosts = (0..<3).map { _ in NSObject() }
        func sample(_ n:Int,_ h:Int) -> Sample {
            Sample(item:items[n % items.count],host:hosts[h % hosts.count],
                   bv:"BVsample",cid:1 + n / 2)
        }
        let reference = sample(0,0)
        let oldKey = stringKey(reference)
        let current = output(reference)
        // Fresh items can share a CID. Some stale callbacks name only an
        // obsolete host. No key can retain either the old host or the item.
        let input = (0..<20000).map { i -> Sample in
            if i % 29 == 0 { return sample(0,1 + i%2) }
            if i % 17 == 0 { return sample(1 + i%7,0) }
            return reference
        }
        for row in input {
            let expected = row.host === reference.host && row.item === reference.item
            precondition((stringKey(row) == oldKey) == expected && (output(row) == current) == expected)
        }
        func measure(_ match:(Sample) -> Bool) -> (UInt64,Int) {
            let start = DispatchTime.now().uptimeNanoseconds
            var found = 0
            for row in input where match(row) { found += 1 }
            return (DispatchTime.now().uptimeNanoseconds-start,found)
        }
        var old:[UInt64] = [], new:[UInt64] = []
        for round in 0..<5 {
            let strings = { measure { stringKey($0) == oldKey } }
            let outputs = { measure { output($0) == current } }
            let first = round.isMultiple(of:2) ? strings() : outputs()
            let second = round.isMultiple(of:2) ? outputs() : strings()
            precondition(first.1 == second.1 && first.1 > 0 && first.1 < input.count)
            old.append(round.isMultiple(of:2) ? first.0 : second.0)
            new.append(round.isMultiple(of:2) ? second.0 : first.0)
        }
        print("Output trials ns strings \(old) objects \(new)")
        print("Output benchmark samples \(input.count) identical true strings_ns \(old.sorted()[2]) objects_ns \(new.sorted()[2])")
    }
}
