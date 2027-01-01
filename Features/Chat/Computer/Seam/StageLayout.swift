import CoreGraphics
import Foundation

enum StageLayout:String,Codable,CaseIterable,Sendable { case free, side, stack, thirds, quarters, main, centre, cascade, custom }
struct StageShares:Codable,Equatable,Sendable { var x:[Double], y:[Double] }
extension StageShares {
    init(from decoder:Decoder) throws {
        let data = try decoder.container(keyedBy:CodingKeys.self)
        x = (try? data.decodeIfPresent([Double].self,forKey:.x)) ?? []
        y = (try? data.decodeIfPresent([Double].self,forKey:.y)) ?? []
    }
}

extension StageLayout {
    var most:Int? { switch self { case .side,.stack: 2; case .thirds: 3; case .quarters: 4; default: nil } }

    static func suited(_ count:Int,_ plan:SeamPlan) -> StageLayout {
        switch count { case 0: .free; case 1: plan.narrow ? .free : .centre; case 2: plan.stacks ? .stack : .side
        case 3: .main; case 4: .quarters; default: .cascade }
    }

    static func choices(_ count:Int,_ plan:SeamPlan) -> [StageLayout] {
        guard count > 0 else { return [.free] }
        let small = CGSize(width:200,height:160), least = Array(repeating:small,count:count)
        var seen = [free.frames(least,plan)], out:[StageLayout] = [.free]
        // A hinge can turn two different arrangements into the same one. Keep the usual name.
        for kind in [suited(count,plan)] + allCases where kind != .free && kind != .custom && count <= (kind.most ?? count) {
            if out.contains(kind) || count == 1 && kind != .centre || count < 3 && [.thirds,.quarters].contains(kind) { continue }
            let frames = kind.frames(least,plan)
            guard frames.allSatisfy({ $0.width >= small.width && $0.height >= small.height }), !seen.contains(frames) else { continue }
            if kind == .centre && frames == cascade.frames(least,plan) { continue }
            seen.append(frames); out.append(kind)
        }
        return out
    }

    private func down(_ plan:SeamPlan) -> Bool {
        if plan.fold != nil { return plan.stacks }
        switch self { case .side: return false; case .stack: return true
        case .main: return plan.room.height > plan.room.width; default: return plan.stacks }
    }

    /// Indices that have to agree on a width or height. A window spanning the whole row needs no share of it.
    fileprivate func lines(_ count:Int,_ plan:SeamPlan,_ across:Bool) -> [[Int]] {
        let n = min(count,most ?? count)
        guard n > 1 else { return [] }
        if self == .quarters && n == 4 { return across ? [[0,2],[1,3]] : [[0,1],[2,3]] }
        let along = !down(plan)
        if self == .main || self == .quarters {
            if across == along { return [[0],Array(1..<n)] }
            return n > 2 ? (1..<n).map { [$0] } : []
        }
        return across == along ? (0..<n).map { [$0] } : []
    }

    /// Keep whole points even when the shelf ends between two of them.
    fileprivate static func room(_ plan:SeamPlan) -> CGRect {
        let r = plan.room, x = ceil(r.minX), y = ceil(r.minY)
        guard [x,y,r.maxX,r.maxY].allSatisfy(\.isFinite) else { return .zero }
        return CGRect(x:min(x,r.maxX),y:min(y,r.maxY),width:max(0,floor(r.maxX) - x),height:max(0,floor(r.maxY) - y))
    }

    private static func sides(_ room:CGRect,_ plan:SeamPlan) -> [CGRect] {
        guard let fold = plan.fold, fold.maxX > room.minX, fold.minX < room.maxX,
              fold.maxY > room.minY, fold.minY < room.maxY else { return [room] }
        var a = room, b = room
        if plan.stacks {
            a.size.height = max(0,floor(fold.minY) - room.minY)
            b.origin.y = min(room.maxY,ceil(fold.maxY)); b.size.height = room.maxY - b.minY
        } else {
            a.size.width = max(0,floor(fold.minX) - room.minX)
            b.origin.x = min(room.maxX,ceil(fold.maxX)); b.size.width = room.maxX - b.minX
        }
        return [a,b].filter { !$0.isEmpty }
    }

    /// Shares count the space left after the gaps. Reserve enough for every window still to come.
    private func tile(_ frames:inout [CGRect],_ least:[CGSize],_ plan:SeamPlan,_ sides:[CGRect],_ across:Bool,_ shares:[Double]) {
        let rows = lines(frames.count,plan,across), n = rows.count
        guard n > 1 else { return }
        func start(_ r:CGRect) -> CGFloat { across ? r.minX : r.minY }
        func length(_ r:CGRect) -> CGFloat { across ? r.width : r.height }
        let need = rows.map { row in row.map { across ? least[$0].width : least[$0].height }.max() ?? 0 }
        let gap = SeamPlan.gap, base = start(frames[0]), total = length(frames[0]) - gap * CGFloat(n - 1)
        func fill(_ part:Range<Int>,_ area:CGRect) {
            let space = floor(min(gap,length(area) / CGFloat(max(1,part.count - 1))))
            let free = length(area) - space * CGFloat(part.count - 1)
            var sum = need[part].reduce(0,+)
            // Keep the steps in the last place when there is enough spare after the minimums.
            if least.count > frames.count, part.upperBound == n, sum < free {
                sum = min(free,sum + 26 * CGFloat(least.count - frames.count))
            }
            var used:CGFloat = 0, wanted:CGFloat = 0
            for i in part {
                let skip = space * CGFloat(i - part.lowerBound), from = start(area) + skip
                wanted += need[i]
                var end = free
                if i + 1 < part.upperBound {
                    let share:CGFloat = self == .main && across != down(plan) ? 0.62 : CGFloat(i - part.lowerBound + 1) / CGFloat(part.count)
                    var aim = free * share
                    if shares.indices.contains(i), shares[i].isFinite {
                        aim = base + total * min(1,max(0,shares[i])) + gap * CGFloat(i) - from
                    }
                    end = sum > free ? free * (wanted / sum) : min(free - (sum - wanted),max(used + need[i],aim))
                }
                end = max(used,min(free,end.rounded()))
                for j in rows[i] {
                    if across { frames[j].origin.x = from + used; frames[j].size.width = end - used }
                    else { frames[j].origin.y = from + used; frames[j].size.height = end - used }
                }
                used = end
            }
        }
        guard sides.count == 2, across != plan.stacks else { fill(0..<n,frames[0]); return }
        // With three columns put the pair where both fit, favouring the wider leaf in a tie.
        func fit(_ cut:Int) -> CGFloat {
            func scale(_ part:Range<Int>,_ side:CGRect) -> CGFloat {
                max(0,length(side) - gap * CGFloat(part.count - 1)) / max(1,need[part].reduce(0,+))
            }
            return min(1,scale(0..<cut,sides[0]),scale(cut..<n,sides[1]))
        }
        let cut = n == 3 && (fit(2) > fit(1) || fit(2) == fit(1) && length(sides[0]) >= length(sides[1])) ? 2 : 1
        fill(0..<cut,sides[0]); fill(cut..<n,sides[1])
    }

    func frames(_ least:[CGSize],_ plan:SeamPlan,_ shares:StageShares = .init(x:[],y:[]),custom:[CGRect] = []) -> [CGRect] {
        guard !least.isEmpty else { return [] }
        let room = Self.room(plan), sides = Self.sides(room,plan)
        let large = sides.max { $0.width * $0.height < $1.width * $1.height } ?? CGRect(origin:room.origin,size:.zero)
        // Leave headroom for the sum even for a bad size sent by a program.
        let limit = CGFloat.greatestFiniteMagnitude / CGFloat(least.count + 1)
        func size(_ n:CGFloat) -> CGFloat { n.isFinite ? max(1,min(limit,ceil(n))) : 1 }
        var small = least.map { CGSize(width:size($0.width),height:size($0.height)) }
        let count = small.count, n = min(count,most ?? count)
        func pile(_ area:CGRect,_ sizes:[CGSize]) -> [CGRect] {
            let steps = CGFloat(max(1,sizes.count - 1))
            let wide = sizes.map(\.width).max() ?? 0, tall = sizes.map(\.height).max() ?? 0
            // Without saved positions leave a little of the desktop visible around free windows.
            let margin = self == .free && count > 1 ? max(0,min(12,floor((area.width - wide) / 2),floor((area.height - tall) / 2))) : 0
            let area = area.insetBy(dx:margin,dy:margin)
            let dx = max(0,min(26,floor((area.width - wide) / steps)))
            // The whole head of each one stays in sight, so it can be read and taken.
            let dy = max(0,min(SeamPlan.bar,floor((area.height - tall) / steps)))
            return sizes.indices.map { i in
                let k = CGFloat(sizes.count - 1 - i), last = CGFloat(sizes.count - 1)
                return CGRect(x:area.minX + k * dx,y:area.minY + k * dy,width:area.width - last * dx,height:area.height - last * dy)
            }
        }
        if self == .centre {
            let w = min(large.width,max(small[0].width,(large.width * 0.72).rounded()))
            let h = min(large.height,max(small[0].height,(large.height * 0.86).rounded()))
            let x = large.minX + floor((large.width - w) / 2), y = large.minY + floor((large.height - h) / 2)
            var out = [CGRect(x:x,y:y,width:w,height:h)], left = x, right = x + w
            for i in 1..<count {
                let width = max(w,small[i].width), height = min(large.height,max(h,small[i].height))
                let at = i.isMultiple(of:2) ? right + 44 - width : left - 44
                // A wider window must not bury the grip on the opposite side.
                guard at >= large.minX, at + width <= large.maxX,
                      i.isMultiple(of:2) ? at >= left : at + width <= right else { return pile(large,small) }
                left = min(left,at); right = max(right,at + width)
                out.append(CGRect(x:at,y:min(y,large.maxY - height),width:width,height:height))
            }
            return out
        }
        if self == .cascade || self == .free || self == .custom {
            func fits(_ i:Int,_ r:CGRect) -> Bool { small[i].width <= r.width && small[i].height <= r.height }
            var out = pile(large,small)
            if sides.count == 2 && count > 1 {
                var groups = [[Int](),[Int]()]
                for i in small.indices {
                    let a = groups[0].count <= groups[1].count ? 0 : 1
                    groups[fits(i,sides[a]) || sides[a] == large ? a : 1 - a].append(i)
                }
                for side in 0...1 {
                    let indices = groups[side]
                    let group = pile(sides[side],indices.map { small[$0] })
                    for (i,r) in zip(indices,group) { out[i] = r }
                }
            }
            if self == .cascade { return out }
            for i in 0..<min(count,custom.count) {
                let unit = custom[i]
                guard [unit.minX,unit.minY,unit.width,unit.height].allSatisfy(\.isFinite) else { continue }
                func scale(_ v:CGFloat,_ length:CGFloat) -> CGFloat { (min(1,max(0,v)) * length).rounded() }
                let r = CGRect(x:room.minX + scale(unit.minX,room.width),y:room.minY + scale(unit.minY,room.height),
                               width:max(small[i].width,scale(unit.width,room.width)),height:max(small[i].height,scale(unit.height,room.height)))
                func area(_ side:CGRect) -> CGFloat { let hit = r.intersection(side); return hit.width * hit.height }
                let side = sides.filter { fits(i,$0) }.max { area($0) < area($1) } ?? large
                out[i] = SeamPlan(room:side).inside(r)
            }
            return out
        }
        guard n > 1 else { return [large] }
        let tail = Array(small[(n - 1)...])
        small[n - 1] = CGSize(width:tail.map(\.width).max() ?? 0,height:tail.map(\.height).max() ?? 0)
        var out = Array(repeating:sides.count == 2 ? room : large,count:n)
        tile(&out,small,plan,sides,true,shares.x); tile(&out,small,plan,sides,false,shares.y)
        if count > n { let last = out.removeLast(); out += pile(last,tail) }
        return out
    }
}

/// Windows sharing a line move together, including the other row at a four-way junction.
enum StageLink {
    static func pull(_ frames:[CGRect],_ at:Int,_ edge:SeamPlan.Edge,_ by:CGPoint,least:[CGSize],room:CGRect) -> [CGRect] {
        guard frames.indices.contains(at) else { return frames }
        var out = frames
        func move(_ across:Bool,_ leading:Bool,_ by:CGFloat) {
            guard by.isFinite, by != 0 else { return }
            func start(_ r:CGRect) -> CGFloat { across ? r.minX : r.minY }
            func end(_ r:CGRect) -> CGFloat { across ? r.maxX : r.maxY }
            func distance(_ a:CGRect,_ b:CGRect) -> CGFloat {
                across ? max(a.minY - b.maxY,b.minY - a.maxY) : max(a.minX - b.maxX,b.minX - a.maxX)
            }
            let line = leading ? start(out[at]) : end(out[at]), reach = SeamPlan.gap + 3
            var linked = [at:leading], queue = [at], next = 0
            while next < queue.count {
                let i = queue[next]; next += 1
                for j in out.indices where linked[j] == nil && distance(out[i],out[j]) <= reach {
                    let near = start(out[j]) - line, far = line - end(out[j])
                    if leading && abs(near) <= 3 || !leading && near >= 0 && near <= reach { linked[j] = true }
                    else if !leading && abs(far) <= 3 || leading && far >= 0 && far <= reach { linked[j] = false }
                    else { continue }
                    queue.append(j)
                }
            }
            var low = -CGFloat.infinity, high = CGFloat.infinity
            for (i,first) in linked {
                let r = out[i], size = least.indices.contains(i) ? least[i] : .zero
                let need = min(end(r) - start(r),max(1,ceil(across ? size.width : size.height)))
                if first { low = max(low,start(room) - start(r)); high = min(high,end(r) - start(r) - need) }
                else { low = max(low,need - (end(r) - start(r))); high = min(high,end(room) - end(r)) }
                // Only a facing edge that also moves can get out of the way.
                for j in out.indices where (linked[j] == nil || linked[j] == first) && distance(r,out[j]) < 0 {
                    if first && end(out[j]) <= start(r) { low = max(low,min(0,end(out[j]) + SeamPlan.gap - start(r))) }
                    if !first && start(out[j]) >= end(r) { high = min(high,max(0,start(out[j]) - SeamPlan.gap - end(r))) }
                }
            }
            let step = min(high,max(low,by.rounded()))
            for (i,first) in linked {
                if across { if first { out[i].origin.x += step }; out[i].size.width += first ? -step : step }
                else { if first { out[i].origin.y += step }; out[i].size.height += first ? -step : step }
            }
        }
        if edge != .bottom { move(true,edge == .left || edge == .leftBottom,by.x) }
        if edge != .left && edge != .right { move(false,false,by.y) }
        return out
    }

    static func shares(_ layout:StageLayout,_ frames:[CGRect],_ plan:SeamPlan) -> StageShares {
        guard layout.most != nil || layout == .main else { return StageShares(x:[],y:[]) }
        let room = StageLayout.room(plan), gap = SeamPlan.gap
        func cuts(_ across:Bool) -> [Double] {
            let rows = layout.lines(frames.count,plan,across)
            let space = (across ? room.width : room.height) - gap * CGFloat(rows.count - 1)
            guard space > 0 else { return [] }
            return rows.dropLast().enumerated().map { i,row in
                let r = frames[row[0]], edge = across ? r.maxX - room.minX : r.maxY - room.minY
                return min(1,max(0,(edge - gap * CGFloat(i)) / space))
            }
        }
        return StageShares(x:cuts(true),y:cuts(false))
    }

    static func units(_ frames:[CGRect],_ room:CGRect) -> [CGRect] {
        guard room.width > 0, room.height > 0 else { return Array(repeating:.zero,count:frames.count) }
        return frames.map { CGRect(x:($0.minX - room.minX) / room.width,y:($0.minY - room.minY) / room.height,
                                   width:$0.width / room.width,height:$0.height / room.height) }
    }
}
