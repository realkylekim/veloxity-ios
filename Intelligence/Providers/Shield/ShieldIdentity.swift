import Foundation

enum ShieldIdentity {
    static func valid(_ raw:String, label:String = "") -> Bool {
        let compact = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        let a = Array(compact), d = a.compactMap(\.wholeNumberValue)
        guard let last = d.last, Set(d).count > 1, compact.utf8.count == a.count else { return false }
        func dot(_ weights:[Int]) -> Int { zip(d,weights).reduce(0) { $0 + $1.0 * $1.1 } }
        func index(_ c:Character,_ list:String) -> Int? { Array(list).firstIndex(of:c) }
        if a.count == 10, let n = index(a[0],"ABCDEFGHJKLMNPQRSTUVXYWZIO"), d.count == 9 || d.count == 8 {
            let city = n+10
            if d.count == 9 {
                if "1289".contains(a[1]) && (city/10 + city%10*9 + dot([8,7,6,5,4,3,2,1,1]))%10 == 0 { return true }
            }
            if let second = index(a[1],"ABCD") {
                return (city/10 + city%10*9 + second*8 + dot([7,6,5,4,3,2,1,1]))%10 == 0
            }
        }
        if a.count == 18, a.prefix(17).allSatisfy(\.isNumber) {
            return Array("10X98765432")[dot([7,9,10,5,8,4,2,1,6,3,7,9,10,5,8,4,2])%11] == a[17]
        }
        if a.count == 9, d.count == 8, a[8].isLetter {
            return Array("TRWAGMYFPDXBNJZSQVHLCKE")[d.reduce(0){ ($0*10+$1)%23 }] == a[8]
        }
        if a.count == 16, a[15].isLetter {
            let odd = [1,0,5,7,9,13,15,17,19,21,2,4,18,20,11,3,6,8,12,14,16,10,22,25,24,23]
            var total = 0
            for i in 0..<15 {
                guard let n = a[i].wholeNumberValue ?? index(a[i],"ABCDEFGHIJKLMNOPQRSTUVWXYZ") else { return false }
                total += i%2 == 0 ? odd[n] : n
            }
            return total%26 == index(a[15],"ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        }
        if a.count == 10, "CFGHJKLMNPRTVWXYZ".contains(a[0]), let check = a.last?.wholeNumberValue {
            var sum = 0
            for i in 0..<9 {
                guard let n = index(a[i],"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ") else { return false }
                sum += n * [7,3,1][i%3]
            }
            return sum%10 == check
        }
        guard a.count == d.count else { return false }
        switch d.count {
        case 15:
            let mod = d.prefix(13).reduce(0) { ($0*10+$1)%97 }
            return (1...2).contains(d[0]) && 97-mod == d[13]*10+last
        case 13: return (1...8).contains(d[6]) && (11-dot([2,3,4,5,6,7,8,9,2,3,4,5])%11)%10 == last
        case 12: return (11-dot([6,5,4,3,2,7,6,5,4,3,2])%11)%11%10 == last
        case 11:
            return (dot(Array((2...10).reversed()))*10)%11%10 == d[9] &&
                   (dot(Array((2...11).reversed()))*10)%11%10 == last
        case 9:
            if label.contains("bsn") { return dot([9,8,7,6,5,4,3,2,-1])%11 == 0 }
            if label.contains("זהות") || label.contains("israel") {
                return d.enumerated().reduce(0) { s,p in
                    let n = p.element * (1+p.offset%2)
                    return s + n/10 + n%10
                }%10 == 0
            }
            return (raw.contains("-") || label.contains("ssn")) && d[0] != 9 &&
                !["000","666"].contains(String(a.prefix(3))) && d[3]+d[4] > 0 && d.suffix(4).contains { $0 != 0 }
        default: return false
        }
    }
}
