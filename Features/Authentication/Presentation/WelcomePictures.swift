import simd
import UIKit

/// The four things the blades turn into: the mark, a phone with a chat on it, a globe with roads between its places, and Dot.
@MainActor struct WelcomePictures {
    private typealias V = SIMD3<Float>
    private let ember:V, soft:V, ink:V, ash:V, paper:V, dark:Bool
    private let count = FilingField.count
    private var seed:UInt64 = 29

    init(_ traits:UITraitCollection) {
        dark = traits.userInterfaceStyle == .dark
        ember = V(0.906,0.373,0.216); soft = dark ? V(0.949,0.545,0.4) : V(0.965,0.62,0.49)
        ink = dark ? V(0.93,0.92,0.9) : V(0.17,0.17,0.18)
        paper = dark ? V(0.095,0.095,0.095) : V(1,1,1)
        ash = dark ? V(0.42,0.41,0.4) : V(0.7,0.69,0.67)
    }
    private mutating func random() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) }
    private mutating func ball() -> V { while true { let p = V(random(),random(),random()) * 2 - 1; if simd_length(p) <= 1 { return p } } }

    mutating func all() -> [[FilingGoal]] { [mark(),phone(),globe(),dot()] }

    /// The three blades of the icon, solid, with a field around them.
    private mutating func mark() -> [FilingGoal] {
        let foot = V(0,-0.62,0), blades:[(Float,Float,V)] = [(-0.6283,1.12,dark ? V(0.5,0.27,0.2) : V(0.98,0.8,0.73)),(0,1.27,soft),(0.6283,1.4,ember)]
        let whole = blades.map(\.1).reduce(0,+), field = count * 22 / 100
        var out:[FilingGoal] = []
        for (index,blade) in blades.enumerated() {
            let way = V(sin(blade.0),cos(blade.0),0), side = V(way.y,-way.x,0)
            let share = index == 2 ? count - field - out.count : Int(Float(count - field) * blade.1 / whole)
            for _ in 0..<share {
                // Wider towards the tip, like the drawing.
                let t = sqrt(0.09 + random() * 0.91), wide = 0.045 + 0.125 * t, spot = ball()
                let end = blade.1 - 0.15, at = foot + way * (0.1 + t * (end - 0.1)) + side * spot.x * wide + V(0,0,spot.z * wide) + way * spot.y * wide * (t > 0.96 ? 1 : 0.3)
                out.append(FilingGoal(at,way + (ball() * 0.16),length:0.075 + random() * 0.05,radius:0.0085,tint:blade.2 * (0.9 + random() * 0.16)))
            }
        }
        // Filings around a magnet lie along its field.
        let axis = V(sin(0.2),cos(0.2),0)
        while out.count < count {
            let angle = random() * 2 * .pi, far = 0.95 + pow(random(),1.6) * 0.95, p = V(cos(angle) * far,sin(angle) * far,(random() - 0.5) * 0.7), u = simd_normalize(p)
            let way = 3 * simd_dot(axis,u) * u - axis
            out.append(FilingGoal(p,way,length:0.05 * (2.1 - far) + 0.012,radius:0.0052,tint:simd_mix(ash,soft,V(repeating:max(0,1.25 - far))),shine:0.1))
        }
        return out
    }

    private mutating func phone() -> [FilingGoal] {
        let w:Float = 0.5, h:Float = 1.05, round:Float = 0.17
        var out:[FilingGoal] = []
        func edge(_ t:Float) -> (V,V) {
            let straightX = 2 * (w - round), straightY = 2 * (h - round), arc = Float.pi / 2 * round, total = 2 * straightX + 2 * straightY + 4 * arc
            var d = t * total
            let sides:[(V,V,Float)] = [(V(-w + round,h,0),V(1,0,0),straightX),(V(w,h - round,0),V(0,-1,0),straightY),(V(w - round,-h,0),V(-1,0,0),straightX),(V(-w,-h + round,0),V(0,1,0),straightY)]
            let turns:[(V,Float)] = [(V(w - round,h - round,0),.pi / 2),(V(w - round,-h + round,0),0),(V(-w + round,-h + round,0),-.pi / 2),(V(-w + round,h - round,0),.pi)]
            for index in 0..<4 {
                if d < sides[index].2 { return (sides[index].0 + sides[index].1 * d,sides[index].1) }
                d -= sides[index].2
                if d < arc { let a = turns[index].1 - d / round; return (turns[index].0 + V(cos(a),sin(a),0) * round,V(sin(a),-cos(a),0)) }
                d -= arc
            }
            return (V(-w,0,0),V(0,1,0))
        }
        for _ in 0..<(count * 40 / 100) {
            let (at,way) = edge(random()), deep = (random() - 0.5) * 0.13, rim = abs(deep) > 0.05
            out.append(FilingGoal(at + V(0,0,deep),way,length:0.07 + random() * 0.04,radius:0.0085,tint:rim ? ink : ink * 0.8 + ash * 0.2,shine:0.7))
        }
        // What is on the screen: a question, an answer, another question, and the place to write.
        func fill(_ x:ClosedRange<Float>,_ y:ClosedRange<Float>,_ share:Int,_ tint:V,_ corner:Float,_ z:Float) {
            for _ in 0..<share {
                var p = V(0,0,0)
                repeat {
                    p = V(x.lowerBound + random() * (x.upperBound - x.lowerBound),y.lowerBound + random() * (y.upperBound - y.lowerBound),0)
                    let inner = V(max(x.lowerBound + corner - p.x,p.x - x.upperBound + corner,0),max(y.lowerBound + corner - p.y,p.y - y.upperBound + corner,0),0)
                    if simd_length(inner) <= corner { break }
                } while true
                out.append(FilingGoal(V(p.x,p.y,z + random() * 0.03),V(1,(random() - 0.5) * 0.2,0),length:0.042 + random() * 0.03,radius:0.0088,tint:tint * (0.94 + random() * 0.1)))
            }
        }
        let front:Float = 0.07, unit = count / 100
        fill(-0.11...0.11,0.885...0.945,unit * 3,ink,0.03,front)
        fill(-0.02...0.41,0.55...0.72,unit * 12,ember,0.075,front + 0.03)
        for (index,line) in [Float(0.4),0.31,0.22,0.13].enumerated() { fill(-0.41...(index == 3 ? 0.02 : 0.33 - Float(index % 2) * 0.08),(line - 0.018)...(line + 0.018),unit * 4,ash * 0.6 + ink * 0.4,0.018,front) }
        fill(0.09...0.41,-0.13...0.02,unit * 9,soft,0.07,front + 0.03)
        for (index,line) in [Float(-0.27),-0.36].enumerated() { fill(-0.41...(index == 1 ? -0.05 : 0.29),(line - 0.018)...(line + 0.018),unit * 3,ash * 0.6 + ink * 0.4,0.018,front) }
        let left = count - out.count
        for _ in 0..<left {
            let t = random() * 2 * .pi, x = cos(t), y = sin(t), wide:Float = 0.33
            let bar = random()
            let at = bar < 0.72 ? V((bar / 0.72 * 2 - 1) * wide,(random() < 0.5 ? -0.84 : -0.955),front) : V((x > 0 ? wide : -wide) + x * 0.057,-0.8975 + y * 0.057,front)
            out.append(FilingGoal(at,bar < 0.72 ? V(1,0,0) : V(-y,x,0),length:0.05,radius:0.007,tint:ash))
        }
        return out
    }

    /// The continents, ten degrees to a letter.
    private static let land:[[Float]] = """
    ............####....................
    ......#####.####..........#####.....
    .##########..##.#..#################
    .....#######.....###############..#.
    .....#######.....##############.#...
    ......#####......###.##########.#...
    .......##.......######.##.######....
    ........##......#######..#.##.#.....
    ..........###....######.....##......
    ..........#####....####....#..###...
    ...........####....####........##...
    ...........###.....###.......####...
    ...........##......##........####..#
    ..........##......................#.
    ..........##........................
    ....................................
    ####################################
    ####################################
    """.split(separator:"\n").map { $0.map { $0 == "#" ? 1 : 0 } }
    private static func isLand(_ p:SIMD3<Float>) -> Bool {
        let row = (90 - asin(max(-1,min(1,p.y))) * 180 / .pi) / 10 - 0.5, column = (atan2(p.x,p.z) * 180 / .pi + 180) / 10 - 0.5
        func at(_ r:Int,_ c:Int) -> Float { land[min(17,max(0,r))][(c + 72) % 36] }
        let r = Int(floor(row)), c = Int(floor(column)), y = row - floor(row), x = column - floor(column)
        return (at(r,c) * (1 - x) + at(r,c + 1) * x) * (1 - y) + (at(r + 1,c) * (1 - x) + at(r + 1,c + 1) * x) * y > 0.47
    }

    private mutating func globe() -> [FilingGoal] {
        let size:Float = 0.8
        var out:[FilingGoal] = []
        let shell = count * 62 / 100
        for index in 0..<shell {
            // Even over the whole ball. Each one lies along its parallel.
            let y = 1 - (Float(index) + 0.5) / Float(shell) * 2, r = sqrt(max(0,1 - y * y)), a = Float(index) * 2.39996323
            let p = V(cos(a) * r,y,sin(a) * r)
let dry = Self.isLand(p), along = V(-sin(a),0,cos(a))
            // Land stands up like cut grass, the sea lies flat.
            out.append(FilingGoal(p * (dry ? size + 0.02 : size),dry ? along * 0.5 + p : along,length:dry ? 0.05 : 0.046,radius:dry ? 0.0105 : 0.0052,tint:dry ? simd_mix(ash,ink,V(repeating:0.72)) : simd_mix(paper,ash,V(repeating:0.62)),shine:dry ? 0.3 : 0.12))
        }
        func place(_ latitude:Float,_ longitude:Float) -> V { let a = latitude * .pi / 180, o = longitude * .pi / 180; return V(cos(a) * sin(o),sin(a),cos(a) * cos(o)) }
        let towns = [place(25,121),place(37.8,-122.4),place(51.5,0),place(-33.9,151),place(-23.5,-46.6),place(35.7,139.7),place(19,72.8),place(30,31.2),place(40.7,-74)]
        let roads = [(0,1),(1,8),(8,2),(2,7),(7,6),(6,0),(0,3),(4,8),(5,1),(4,2)], pins = count * 7 / 100
        for index in 0..<pins {
            let up = towns[index % towns.count], t = random(), side = ball() * 0.022
            out.append(FilingGoal(up * (size + t * 0.12) + side,up,length:0.05,radius:0.009,tint:ember,shine:0.6))
        }
        let left = count - out.count
        for index in 0..<left {
            let (from,to) = roads[index % roads.count], a = towns[from], b = towns[to], wide = acos(max(-1,min(1,simd_dot(a,b))))
            func point(_ t:Float) -> V { (a * sin((1 - t) * wide) + b * sin(t * wide)) / sin(wide) * (size + 0.03 + sin(t * .pi) * wide * 0.17) }
            let t = random()
            out.append(FilingGoal(point(t) + ball() * 0.011,point(min(1,t + 0.02)) - point(max(0,t - 0.02)),length:0.075,radius:0.0072,tint:simd_mix(soft,ember,V(repeating:t)),shine:0.5))
        }
        return out
    }

    /// Dot's own picture, read from the drawing the app uses everywhere, raised like a button.
    private mutating func dot() -> [FilingGoal] {
        let side = 96, space = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating:0,count:side * side * 4)
        let image = BotProfile(character:BotProfile.Character.allCases[0]).avatar(size:CGFloat(side))
        pixels.withUnsafeMutableBytes { raw in
            guard let page = CGContext(data:raw.baseAddress,width:side,height:side,bitsPerComponent:8,bytesPerRow:side * 4,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue), let drawing = image.cgImage else { return }
            page.interpolationQuality = .high
            page.draw(drawing,in:CGRect(x:0,y:0,width:side,height:side))
        }
        var full:[Int] = []
        for at in 0..<(side * side) where pixels[at * 4 + 3] > 150 { full.append(at) }
        guard !full.isEmpty else { return mark() }
        return (0..<count).map { index in
            let at = full[(index * 7919 + index / full.count) % full.count], alpha = Float(pixels[at * 4 + 3]) / 255
            let x = (Float(at % side) + random()) / Float(side) * 2 - 1, y = 1 - (Float(at / side) + random()) / Float(side) * 2
            let color = V(Float(pixels[at * 4]),Float(pixels[at * 4 + 1]),Float(pixels[at * 4 + 2])) / 255 / alpha, high = sqrt(max(0,1.15 - x * x - y * y))
            let p = V(x,y,0) * 0.98
            return FilingGoal(V(p.x,p.y,high * 0.34 - 0.2 + random() * 0.02),V(x,y,0.35) + ball() * 0.12,length:0.055,radius:0.014,tint:color,shine:0.3)
        }
    }
}
