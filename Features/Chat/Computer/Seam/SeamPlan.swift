import CoreGraphics

/// Where windows lie on the device. All in points of the field they lie on, apart from any view.
struct SeamPlan:Equatable {
    enum Spot:Equatable { case large, full, left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight, free(CGRect)
        var free:Bool { if case .free = self { true } else { false } }
        var half:Bool { [.left,.right,.top,.bottom].contains(self) }
        var quarter:Bool { [.topLeft,.topRight,.bottomLeft,.bottomRight].contains(self) }
        /// It lies beside others and shares its edges with them.
        var tiled:Bool { half || quarter }
        /// The one that fills the rest.
        var other:Spot? { switch self { case .left: .right; case .right: .left; case .top: .bottom; case .bottom: .top; default: nil } }
    }
    /// The head of a window.
    static let bar:CGFloat = 46, gap:CGFloat = 6
    /// Everything, and what is left of it without the row of programs.
    var whole = CGRect.zero, room = CGRect.zero
    /// How much of it the first of two halves takes.
    var share:CGFloat = 0.5
    /// The fold of the device while it is bent. Halves end at it, whatever share they would have otherwise.
    var fold:CGRect?
    private var upright:Bool { fold.map { $0.height > $0.width } ?? false }
    var narrow:Bool { room.width < 600 }
    /// Two windows lie over each other on something tall, and side by side on something wide.
    var stacks:Bool { if let fold { return fold.width >= fold.height }; return room.width < room.height && narrow }

    func frame(_ spot:Spot) -> CGRect { frame(spot,rtl:false) }
    func frame(_ spot:Spot,rtl:Bool) -> CGRect {
        var wide = (room.width - Self.gap) * share, tall = (room.height - Self.gap) * share, gap = Self.gap
        if let fold { if upright { wide = max(0,fold.minX - room.minX); gap = fold.width } else { tall = max(0,fold.minY - room.minY); gap = fold.height } }
        let across = upright || fold == nil ? gap : Self.gap, down = !upright && fold != nil ? gap : Self.gap
        switch spot {
        case .full: return whole
        case .large: return room
        case .left: return CGRect(x:room.minX,y:room.minY,width:wide,height:room.height).integral
        case .right: return CGRect(x:room.minX + wide + across,y:room.minY,width:room.width - wide - across,height:room.height).integral
        case .top: return CGRect(x:room.minX,y:room.minY,width:room.width,height:tall).integral
        case .bottom: return CGRect(x:room.minX,y:room.minY + tall + down,width:room.width,height:room.height - tall - down).integral
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            let left = spot == .topLeft || spot == .bottomLeft, top = spot == .topLeft || spot == .topRight, half = (room.height - Self.gap) / 2
            return CGRect(x:left ? room.minX : room.minX + wide + across,y:top ? room.minY : room.minY + half + Self.gap,width:left ? wide : room.width - wide - across,height:half).integral
        case .free(let frame): return keep(frame,rtl:rtl)
        }
    }
    /// Ways to lay out several windows at once: the first place is for the one in front.
    enum Group:CaseIterable { case one, two, three, four }
    func places(_ group:Group) -> [Spot] {
        switch group {
        case .one: [.large]
        case .two: halves
        case .three: stacks ? [] : [.left,.topRight,.bottomRight]
        case .four: stacks ? [] : [.topLeft,.topRight,.bottomLeft,.bottomRight]
        }
    }
    /// The halves that make sense here.
    var halves:[Spot] { stacks ? [.top,.bottom] : [.left,.right] }
    /// Turned over, halves stay halves.
    func turned(_ spot:Spot) -> Spot { switch spot { case .left where stacks: .top; case .right where stacks: .bottom; case .top where !stacks: .left; case .bottom where !stacks: .right
        case .topLeft where stacks, .topRight where stacks: .top; case .bottomLeft where stacks, .bottomRight where stacks: .bottom; default: spot } }
    /// Keep the three trailing buttons, their inset and a grip in reach even after a throw.
    func keep(_ frame:CGRect,rtl:Bool = false) -> CGRect {
        let width = min(frame.width,room.width), height = min(room.height,max(Self.bar,frame.height))
        let hold = min(width,3 * 40 + 2 + Self.grip)
        let left = room.minX - (rtl ? 0 : width - hold), right = room.maxX - (rtl ? hold : width)
        let x = min(right,max(left,frame.minX)), y = max(room.minY,min(room.maxY - Self.bar,frame.minY))
        return CGRect(x:x,y:y,width:width,height:height)
    }
    /// Whether a window was meant to be in sight. A few points under the row of programs do not count.
    static func seen(_ frame:CGRect,in room:CGRect) -> Bool {
        let both = frame.intersection(room); return !both.isNull && both.width * both.height >= frame.width * frame.height * 0.9
    }
    /// All of it in sight, for a window that was all in sight before the room became another one, as when a keyboard comes.
    func inside(_ frame:CGRect) -> CGRect {
        let size = CGSize(width:min(frame.width,room.width),height:min(frame.height,room.height))
        return CGRect(origin:CGPoint(x:min(max(frame.minX,room.minX),room.maxX - size.width),y:min(max(frame.minY,room.minY),room.maxY - size.height)),size:size)
    }
    /// A free window lies on one side of the fold: on the emptier one, and otherwise where most of it was.
    func clear(_ frame:CGRect,_ others:[CGRect] = []) -> CGRect {
        guard let fold, frame.intersects(fold) else { return frame }
        let sides = halves.map(self.frame), one = sides.max { a, b in
            let (many,few) = (others.filter { a.contains(CGPoint(x:$0.midX,y:$0.midY)) }.count,others.filter { b.contains(CGPoint(x:$0.midX,y:$0.midY)) }.count)
            if many != few { return many > few }
            return a.intersection(frame).width * a.intersection(frame).height < b.intersection(frame).width * b.intersection(frame).height
        } ?? room
        let size = CGSize(width:min(frame.width,one.width),height:min(frame.height,one.height))
        return CGRect(origin:CGPoint(x:min(max(frame.minX,one.minX),one.maxX - size.width),y:min(max(frame.minY,one.minY),one.maxY - size.height)),size:size)
    }
    /// A window in a room of another size. What was entirely in sight stays so, and keeps its share of the space around it.
    static func carry(_ frame:CGRect,_ old:CGRect,_ new:CGRect) -> CGRect {
        func one(_ at:CGFloat,_ long:CGFloat,_ old:CGFloat,_ new:CGFloat) -> (CGFloat,CGFloat) {
            let size = min(long,new), slack = old - long
            guard at >= -long * 0.1, at <= slack + long * 0.1 else { return (at * new / max(1,old),size) }
            return (slack > 1 ? min(slack,max(0,at)) / slack * (new - size) : 0,size)
        }
        let x = one(frame.minX - old.minX,frame.width,old.width,new.width), y = one(frame.minY - old.minY,frame.height,old.height,new.height)
        return CGRect(x:new.minX + x.0,y:new.minY + y.0,width:x.1,height:y.1)
    }
    // MARK: Opening and tidying

    private static let grip:CGFloat = 44
    private static let minimum = CGSize(width:200,height:160)

    /// Older callers only know how many have opened. Give successive windows different starting points.
    func fresh(_ content:CGSize,_ count:Int) -> CGRect {
        let first = fresh(content,among:[])
        guard count > 1 else { return first }
        let step = CGFloat((count - 1) % 6) * 26
        return CGRect(x:min(room.maxX - first.width,first.minX + step),y:min(room.maxY - first.height,first.minY + step),width:first.width,height:first.height)
    }

    /// Only a whole strip of the head can be grabbed. Subtract windows already above it, back to front.
    private func handles(_ frames:[CGRect]) -> [CGRect] {
        frames.indices.compactMap { i in
            let one = frames[i], width = min(Self.grip,one.width)
            let head = CGRect(x:one.minX,y:one.minY,width:one.width,height:min(one.height,Self.bar)).intersection(room)
            guard !head.isEmpty, head.width >= width else { return nil }
            var strips = [head]
            for other in frames[(i + 1)...] where other.intersects(head) {
                let cover = CGRect(x:other.minX,y:head.minY,width:other.width,height:head.height)
                strips = strips.flatMap { Self.cut($0,cover) }.filter { $0.width >= width }
                if strips.isEmpty { return nil }
            }
            // A new frame must leave a grip on either the far left or the far right.
            guard let left = strips.first, let right = strips.last else { return nil }
            return CGRect(x:left.minX,y:head.minY,width:right.maxX - left.minX,height:head.height)
        }
    }

    /// Where a window lay the last time, unless it would hide most of what is there now. Then it only keeps its size.
    func again(_ spot:Spot,among frames:[CGRect]) -> Spot {
        guard case .free(let old) = spot, frames.contains(where:{ one in let both = one.intersection(old); return both.width * both.height > one.width * one.height * 0.5 }) else { return spot }
        return .free(fresh(CGSize(width:old.width,height:old.height - Self.bar),among:frames))
    }

    /// A new window gets its content size where possible. Give a small screen more of its width back.
    func fresh(_ content:CGSize,among frames:[CGRect]) -> CGRect {
        guard !room.isEmpty else { return room }
        if let sides = panels {
            let counts = sides.map { side in frames.filter { side.contains(CGPoint(x:$0.midX,y:$0.midY)) }.count }
            let side = counts[0] <= counts[1] ? sides[0] : sides[1]
            return SeamPlan(room:side).fresh(content,among:frames)
        }
        let area = room.insetBy(dx:min(12,room.width / 10),dy:min(12,room.height / 10))
        let wide = min(area.width,max(240,room.width * (narrow ? 0.90 : 0.72)))
        let tall = min(area.height,max(180,room.height * (room.height < 480 ? 0.86 : 0.72)))
        var size = CGSize(width:min(wide,max(240,content.width)),height:min(tall,max(180,content.height + Self.bar)))
        let others = frames.filter { $0.intersects(room) && !$0.isEmpty }
        let heads = handles(others), gap = Self.gap
        // Keep the first near the middle but leave a slot for a matching neighbour if two fit.
        if others.isEmpty {
            let spare = area.width - size.width * 2 - gap
            let x = spare >= 0 ? min(area.midX - size.width / 2,area.minX + spare) : area.midX - size.width / 2
            return CGRect(x:x,y:area.minY + (area.height - size.height) / 3,width:size.width,height:size.height)
        }
        if others.count == 1, let one = others.first {
            let beside = max(one.minX - area.minX,area.maxX - one.maxX) - gap
            let below = max(one.minY - area.minY,area.maxY - one.maxY) - gap
            // With a clear slot beside the first window, line up the two title bars.
            if beside >= max(240,size.width * 0.6) {
                size.width = min(size.width,beside)
                let x = one.midX <= area.midX ? one.maxX + gap : one.minX - gap - size.width
                let y = min(area.maxY - size.height,max(area.minY,one.minY))
                return CGRect(x:min(area.maxX - size.width,max(area.minX,x)),y:y,width:size.width,height:size.height)
            }
            if below >= max(180,size.height * 0.6) { size.height = min(size.height,below) }
        }
        func place(_ size:CGSize,in area:CGRect) -> (frame:CGRect,hidden:Int)? {
            let w = size.width, h = size.height, x = area.midX - w / 2, y = area.minY + (area.height - h) / 3
            let lastX = area.maxX - w, lastY = area.maxY - h
            var xs:Set<CGFloat> = [area.minX,x,lastX], ys:Set<CGFloat> = [area.minY,y,lastY]
            for one in others {
                xs.formUnion([one.minX - w - gap,one.minX - w,one.minX,one.maxX - w,one.maxX,one.maxX + gap])
                ys.formUnion([one.minY - h - gap,one.minY - h,one.minY,one.maxY - h,one.maxY,one.maxY + gap])
            }
            for head in heads {
                let grip = min(Self.grip,head.width)
                xs.formUnion([head.minX + grip,head.maxX - grip - w])
                ys.insert(head.maxY)
            }
            let across = xs.filter { $0 >= area.minX && $0 <= lastX }.sorted()
            let down = ys.filter { $0 >= area.minY && $0 <= lastY }.sorted()
            var best:(frame:CGRect,hidden:Int)?, score = (Int.max,CGFloat.infinity,Int.max,CGFloat.infinity)
            for top in down {
                for left in across {
                    let frame = CGRect(x:left,y:top,width:w,height:h)
                    if others.contains(where:{ abs($0.minX - left) < 1 && abs($0.minY - top) < 1 }) { continue }
                    var hidden = 0
                    for head in heads where top < head.maxY && frame.maxY > head.minY {
                        let grip = min(Self.grip,head.width)
                        if left < head.minX + grip && frame.maxX > head.maxX - grip { hidden += 1 }
                    }
                    if hidden > score.0 { continue }
                    var overlap:CGFloat = 0, close = 0
                    let space = frame.insetBy(dx:-gap,dy:-gap)
                    for other in others where space.intersects(other) {
                        let hit = frame.intersection(other)
                        if !hit.isNull { overlap += hit.width * hit.height }
                        close += 1
                    }
                    let rank = (hidden,overlap,close,(left - x) * (left - x) + (top - y) * (top - y))
                    if rank < score { score = rank; best = (frame,hidden) }
                }
            }
            return best
        }
        var preferred = place(size,in:area)
        if let preferred, preferred.hidden == 0 { return preferred.frame }
        // On a crowded desktop give up content space before burying another title.
        let small = CGSize(width:min(size.width,Self.minimum.width),height:min(size.height,Self.minimum.height))
        let alternatives = [CGSize(width:small.width,height:size.height),CGSize(width:size.width,height:small.height),small]
        for choice in alternatives.sorted(by:{ $0.width * $0.height > $1.width * $1.height }) where choice != size {
            if let next = place(choice,in:area), next.hidden < (preferred?.hidden ?? .max) {
                if next.hidden == 0 { return next.frame }
                preferred = next
            }
        }
        // Only spend the margin if it saves a head we would otherwise have to cover.
        if let edge = place(small,in:room), edge.hidden < (preferred?.hidden ?? .max) {
            return cell(edge.frame.minX,edge.frame.minY,edge.frame.maxX,edge.frame.maxY)
        }
        if let preferred { return preferred.frame }
        // Even if every edge candidate was occupied there is a free origin between two of them.
        for i in 0...others.count {
            let x = room.minX + (room.width - small.width) * CGFloat(i) / CGFloat(others.count)
            let frame = CGRect(x:x,y:area.minY,width:small.width,height:small.height)
            if !others.contains(where:{ $0.origin == frame.origin }) { return frame }
        }
        return CGRect(origin:area.origin,size:small)
    }

    /// A fold divides the room into independent work areas, including when the hinge is off centre.
    private var panels:[CGRect]? {
        guard let fold, fold.intersects(room) else { return nil }
        let sides = Self.cut(room,upright ? CGRect(x:fold.minX,y:room.minY,width:fold.width,height:room.height) :
            CGRect(x:room.minX,y:fold.minY,width:room.width,height:fold.height))
        return sides.count == 2 ? sides : nil
    }

    /// The order is the same as seen(_:), with the front window last.
    func tidy(_ frames:[CGRect]) -> [CGRect] {
        guard !frames.isEmpty, !room.isEmpty else { return frames }
        if let sides = panels {
            let count = CGFloat(frames.count), first = sides[0].width * sides[0].height, second = sides[1].width * sides[1].height
            func capacity(_ side:CGRect) -> Int { Int(side.width / Self.minimum.width) * Int(side.height / Self.minimum.height) }
            var split = Int((count * first / (first + second)).rounded())
            if capacity(sides[0]) + capacity(sides[1]) >= frames.count {
                split = min(capacity(sides[0]),max(split,frames.count - capacity(sides[1])))
            }
            return SeamPlan(room:sides[0]).tidy(Array(frames.prefix(split))) + SeamPlan(room:sides[1]).tidy(Array(frames.dropFirst(split)))
        }
        let n = frames.count, gap = Self.gap
        let aspect = frames.reduce(CGFloat.zero) { $0 + min(3,max(0.5,$1.width / max(1,$1.height))) } / CGFloat(n)
        // Use the same smallest usable size as a manual resize. Give up gutters before overlapping.
        var best:(columns:Int,rows:Int,area:CGRect,gap:CGFloat)?, cost = CGFloat.infinity
        for columns in 1...n {
            let rows = (n + columns - 1) / columns, c = CGFloat(columns), r = CGFloat(rows)
            let spareX = room.width - c * Self.minimum.width, spareY = room.height - r * Self.minimum.height
            guard min(spareX,spareY) >= 0 else { continue }
            let space = min(gap,c == 1 ? gap : spareX / (c - 1),r == 1 ? gap : spareY / (r - 1))
            let area = room.insetBy(dx:min(12,(spareX - space * (c - 1)) / 2),dy:min(12,(spareY - space * (r - 1)) / 2))
            let w = (area.width + space) / c - space, h = (area.height + space) / r - space
            let score = max(w / h / aspect,h / w * aspect) * c * r
            if score < cost { best = (columns,rows,area,space); cost = score }
        }
        guard let grid = best else { return cascade(frames) }
        let height = (grid.area.height + grid.gap) / CGFloat(grid.rows)
        var out = [CGRect]()
        for row in 0..<grid.rows {
            let count = min(grid.columns,n - out.count), width = (grid.area.width + grid.gap) / CGFloat(count)
            let top = grid.area.minY + CGFloat(row) * height, bottom = grid.area.minY + CGFloat(row + 1) * height - grid.gap
            for column in 0..<count {
                let left = grid.area.minX + CGFloat(column) * width, right = grid.area.minX + CGFloat(column + 1) * width - grid.gap
                out.append(cell(left,top,right,bottom))
            }
        }
        return out
    }

    /// At a shared edge, adding back a fractional origin must not round into the next cell.
    private func cell(_ x:CGFloat,_ y:CGFloat,_ right:CGFloat,_ bottom:CGFloat) -> CGRect {
        let end = min(room.maxX,right), base = min(room.maxY,bottom), w = end - x, h = base - y
        return CGRect(x:x,y:y,width:x + w > end ? w.nextDown : w,height:y + h > base ? h.nextDown : h)
    }

    /// Each later window starts below the previous head or to the right of its exposed grip.
    private func cascade(_ frames:[CGRect]) -> [CGRect] {
        let n = frames.count, minimum = Self.minimum
        let across = max(1,Int((room.width - minimum.width) / Self.grip) + 1)
        let down = max(1,Int((room.height - minimum.height) / Self.bar) + 1)
        // When even the piles are full, sacrifice body space before reducing the grips.
        let rows = max(down,min(Int(room.height / Self.bar),(n + across - 1) / across))
        let columns = (n + rows - 1) / rows, lines = (n + columns - 1) / columns
        let dx = min(Self.grip,room.width / CGFloat(columns)), dy = Self.bar
        let wide = room.width - dx * CGFloat(columns - 1), tall = room.height - dy * CGFloat(lines - 1)
        return frames.enumerated().map { i,one in
            let x = room.minX + CGFloat(i % columns) * dx, y = room.minY + CGFloat(i / columns) * dy
            return cell(x,y,x + min(wide,max(minimum.width,one.width)),y + min(tall,max(minimum.height,one.height)))
        }
    }

    /// A question lies over the middle of what it is about, and entirely in sight.
    func over(_ content:CGSize,_ owner:CGRect?) -> CGRect {
        let size = CGSize(width:min(room.width,content.width),height:min(room.height,content.height + Self.bar)), middle = owner ?? room
        return CGRect(x:min(room.maxX - size.width,max(room.minX,middle.midX - size.width / 2)),y:min(room.maxY - size.height,max(room.minY,middle.midY - size.height / 2)),width:size.width,height:size.height)
    }
    /// What letting go here would do.
    func snap(_ finger:CGPoint) -> Spot? {
        let edge:CGFloat = 20
        if stacks { return finger.y < room.minY + edge ? .large : finger.y > room.maxY - edge * 1.6 ? .bottom : nil }
        let corner:CGFloat = 64, high = finger.y < room.minY + corner, low = finger.y > room.maxY - corner
        if finger.x < room.minX + edge, high || low { return high ? .topLeft : .bottomLeft }
        if finger.x > room.maxX - edge, high || low { return high ? .topRight : .bottomRight }
        return finger.x < room.minX + edge ? .left : finger.x > room.maxX - edge ? .right : finger.y < room.minY + edge ? .large : nil
    }
    enum Edge { case left, right, bottom, leftBottom, rightBottom }
    func stretch(_ frame:CGRect,_ edge:Edge,_ by:CGPoint,least:CGSize) -> CGRect {
        var frame = frame
        let small = CGSize(width:max(Self.minimum.width,least.width),height:max(Self.minimum.height,least.height + Self.bar))
        if edge == .left || edge == .leftBottom { let x = min(frame.maxX - small.width,max(room.minX,frame.minX + by.x)); frame.size.width = frame.maxX - x; frame.origin.x = x }
        if edge == .right || edge == .rightBottom { frame.size.width = max(small.width,min(room.maxX - frame.minX,frame.width + by.x)) }
        if edge != .left, edge != .right { frame.size.height = max(small.height,min(room.maxY - frame.minY,frame.height + by.y)) }
        return frame
    }

    // MARK: Between here and there

    /// How large a window is in its own pixels to fill so many points, and how many of its pixels one point holds.
    /// One that needs more than there is gets it, and is shown smaller instead of cut off.
    static func fill(_ content:CGSize,least:CGSize,each:CGFloat) -> (size:CGSize,each:CGFloat) {
        let want = CGSize(width:max(1,content.width * each),height:max(1,content.height * each)), more = max(1,least.width / want.width,least.height / want.height)
        return (CGSize(width:max(least.width,(want.width * more).rounded()),height:max(least.height,(want.height * more).rounded())),each * more)
    }
    /// How small a program may be shown before nobody can read it.
    static let dense:CGFloat = 1.15
    /// The least a free window has to measure, so that its program does not have to be shown much smaller than everything else.
    func roomy(_ least:CGSize,each:CGFloat) -> CGSize { CGSize(width:min(room.width,(least.width / each / Self.dense).rounded(.up)),height:min(room.height,(least.height / each / Self.dense).rounded(.up) + Self.bar)) }
    /// One that has its size: as large as it is, or as there is room.
    static func show(_ pixels:CGSize,in room:CGSize,each:CGFloat) -> (size:CGSize,each:CGFloat) {
        let more = max(1,pixels.width / max(1,room.width * each),pixels.height / max(1,room.height * each))
        return (CGSize(width:pixels.width / (each * more),height:pixels.height / (each * more)),each * more)
    }
    /// All windows at once, as large as they fit, in rows and near where they were. None is enlarged.
    static func spread(_ frames:[CGRect],in room:CGRect,gap:CGFloat = 22,under:CGFloat = 26) -> [CGRect] {
        guard !frames.isEmpty, room.width > 40, room.height > 40 else { return frames }
        // From top to bottom, and in a row from left to right.
        let byRow = frames.indices.sorted { frames[$0].midY < frames[$1].midY }
        var best:(share:CGFloat,rows:[[Int]]) = (0,[])
        for count in 1...frames.count {
            var rows:[[Int]] = [], at = 0
            for row in 0..<count { let many = (frames.count - at + count - row - 1) / (count - row); rows.append(byRow[at..<(at + many)].sorted { frames[$0].midX < frames[$1].midX }); at += many }
            let wide:CGFloat = rows.map { row -> CGFloat in let all:CGFloat = row.map { frames[$0].width }.reduce(0,+); return (room.width - gap * CGFloat(row.count + 1)) / all }.min() ?? 0
            let sum:CGFloat = rows.map { row -> CGFloat in row.map { frames[$0].height }.max() ?? 1 }.reduce(0,+)
            let tall:CGFloat = (room.height - (gap + under) * CGFloat(count) - gap) / sum
            let share = min(0.92,wide,tall)
            if share > best.share { best = (share,rows) }
        }
        var out = frames
        let share = max(0.05,best.share), step = gap + under
        let high:[CGFloat] = best.rows.map { row in row.map { frames[$0].height * share }.max() ?? 0 }
        let tall:CGFloat = high.reduce(0,+) + step * CGFloat(high.count - 1) + under
        var y:CGFloat = room.minY + (room.height - tall) / 2
        for (at,row) in best.rows.enumerated() {
            let wide:CGFloat = row.map { frames[$0].width * share }.reduce(0,+) + gap * CGFloat(row.count - 1)
            var x:CGFloat = room.midX - wide / 2
            for one in row {
                let size = CGSize(width:frames[one].width * share,height:frames[one].height * share)
                out[one] = CGRect(x:x,y:y + (high[at] - size.height) / 2,width:size.width,height:size.height); x += size.width + gap
            }
            y += high[at] + step
        }
        return out
    }
    /// Which of these can be seen, the lowest first. What nobody sees is not drawn anywhere.
    static func seen(_ frames:[CGRect]) -> [Bool] {
        frames.indices.map { at in
            var left = [frames[at]]
            for above in frames[(at + 1)...] { left = left.flatMap { cut($0,above) }; if left.isEmpty { return false } }
            return true
        }
    }
    static func cut(_ from:CGRect,_ by:CGRect) -> [CGRect] {
        let hit = from.intersection(by)
        guard !hit.isNull, hit.width > 0, hit.height > 0 else { return [from] }
        return [CGRect(x:from.minX,y:from.minY,width:from.width,height:hit.minY - from.minY),CGRect(x:from.minX,y:hit.maxY,width:from.width,height:from.maxY - hit.maxY),
                CGRect(x:from.minX,y:hit.minY,width:hit.minX - from.minX,height:hit.height),CGRect(x:hit.maxX,y:hit.minY,width:from.maxX - hit.maxX,height:hit.height)].filter { $0.width > 0.5 && $0.height > 0.5 }
    }
}
