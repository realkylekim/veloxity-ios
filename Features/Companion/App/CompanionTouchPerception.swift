import Foundation
import simd
#if !COMPANION_STANDALONE
import CoreHaptics
#endif

/// A nil timestamp means a deformed mesh is not available yet. Defer the
/// initial pick in that case, but never snap a missed tap to a later pose.
@MainActor protocol CompanionTouchSurface {
    var time: Double? { get }
    func hit(_ point: SIMD2<Float>) -> CompanionSurfaceQuery.Hit?
    func track(_ anchor: CompanionSurfaceQuery.Anchor) -> CompanionSurfaceQuery.Hit?
}
extension CompanionSurfaceQuery: CompanionTouchSurface {}

/// Touch sampling and rendering have different clocks. Fold coalesced samples
/// into one bounded record per finger, including contacts shorter than a frame.
/// No screen coordinates, pressure traces or inferred preferences are persisted.
@MainActor final class CompanionTouchPerceptionEngine {
    typealias Point = SIMD2<Float>
    typealias Hit = CompanionSurfaceQuery.Hit
    enum Phase { case began, moved, ended, cancelled }
    enum Gesture: String {
        case tap, doubleTap, longPress, stroke, poke, push, drag, hold, release, multiTouch
    }
    struct Contact {
        let id: Int
        let hit: Hit?
        let center: Point                  // tracked surface, normalized top left
        let point: Point                   // raw finger position in the same space
        let radius: Float                  // points
        let velocity: Point                // points per second
        let stretch: Float                 // aspect ratio
        let strength: Float                // interaction intensity, never pressure
        let force: Float?                  // hardware measurements only
        let drag: Point                    // normalized elastic extension
        let active: Bool
        let gesture: Gesture
        let confidence: Float
    }

    static let limit = 5
    var enabled = true { didSet { if oldValue && !enabled { reset() } } }
    var allowsReactions = true { didSet { if oldValue && !allowsReactions { response = Response() } } }
    var haptics = true
    var react: ((MotionAction) -> Void)?
    var hint: String? { response.currentHint }
    var gaze: Point? { response.gaze }
    var blink: Float { response.blink }
    var smile: Float { response.smile }
    func takeContactEmotion() -> CompanionEmotionIntent? {
        defer { response.emotion = nil }
        return response.emotion
    }

    func rememberDelivery(_ intent: CompanionEmotionIntent?) {
        // A little carry-over from the last heard phrase, with no saved
        // words, contact positions, inferred preferences or identity.
        response.mood = (intent?.confidence ?? 0) >= 0.5 ? intent?.emotion : nil
        response.moodExpiry = ContinuousClock.now.advanced(by: .seconds(6))
    }

    private struct Finger {
        let id: Int
        let start: Double
        let origin: Point
        let initialRadius: Float
        var point: Point
        var time: Double
        var force: Float?
        var radius: Float
        var peakForce: Float
        var peakGrowth: Float = 0
        var movementStart: Double?
        var velocity = Point.zero
        var travel: Float = 0
        var reach: Float = 0
        var multi = false
        var end: Double?
        var emittedEnd = false
        var hit: Hit?
        var lastPick: Point?
        var gesture: Gesture = .tap
        var landed = false
        var responded = false
        var gentleResponse = false
        var registered = false
        var lastTension: Float = 0
        var intensity: Float?
        var releasedDrag: Point?
        var slip: Float = 0

        mutating func sample(_ p: Point, _ t: Double, _ size: Point, _ f: Float?, _ r: Float) {
            let delta = (p - point) * size
            let distance = simd_length(delta)
            let dt = Float(min(1, max(1.0/480, t - time)))
            let rate = delta / max(dt, distance/1600)
            velocity += (rate - velocity) * (1 - exp(-dt * 32))
            reach = max(reach, simd_length((p - origin) * size))
            if distance > 0.35 { travel += distance }
            if movementStart == nil && reach > 8 { movementStart = t }
            radius += (r - radius) * (1 - exp(-dt * 22))
            peakGrowth = max(peakGrowth, radius - initialRadius)
            peakForce = max(peakForce, f ?? 0)
            point = p
            force = f
            time = t
        }

        mutating func classify(duration: Double, secondTap: Bool) -> Float {
            if emittedEnd { gesture = .release; return 1 }
            if let movementStart {
                let deliberate = movementStart - start > 0.34 || peakForce > 0.66
                // A long straight path is common when two fingers brush in
                // parallel. Only a held or firm finger should grab in that case.
                let straight = !multi && reach > 64 && reach > 0.92 * travel && duration > 0.38
                gesture = deliberate || straight || gesture == .drag ? .drag : .stroke
                return min(0.96,0.48 + reach/65)
            }
            if peakForce >= 0.66 || peakGrowth >= max(5, initialRadius * 0.55) {
                gesture = duration < 0.19 ? .poke : .push
                return peakForce >= 0.66 ? 0.91 : 0.66
            }
            if duration >= 1.1 { gesture = .hold; return 0.96 }
            if duration >= 0.42 { gesture = .longPress; return 0.88 }
            gesture = secondTap ? .doubleTap : .tap
            return end == nil ? 0.34 : 0.93 - 0.022 * reach
        }
    }

    private var fingers: [Finger] = []
    private var lastTap: (time: Double, point: Point)?
    private var lastFrame: Double?
    private var lastPulse = -Double.infinity
    private var response = Response()

    func reset() {
        fingers.removeAll(keepingCapacity: true)
        lastTap = nil
        lastFrame = nil
        lastPulse = -.infinity
        response = Response()
    }

    private func valid(_ size: Point) -> Bool {
        size.x.isFinite && size.y.isFinite && size.min() > 0 && size.max() <= 100_000
    }

    func input(id: Int, phase: Phase, point: Point, size: Point, time: Double, force: Float?, radius: Float) {
        guard enabled else { return }
        if phase == .cancelled {
            fingers.removeAll { $0.id == id }
            return
        }
        guard time.isFinite, point.x.isFinite, point.y.isFinite, valid(size) else {
            if phase == .ended { fingers.removeAll { $0.id == id } }
            return
        }
        let p = simd_clamp(point,.zero,Point(repeating:1))
        let f = force.flatMap { $0.isFinite ? min(1,max(0,$0)) : nil }
        let r = radius.isFinite && radius > 0 ? min(40,max(3,radius)) : 10
        if phase == .began {
            fingers.removeAll { $0.id == id }
            if fingers.count >= Self.limit, let i = fingers.firstIndex(where: { $0.end != nil }) {
                fingers.remove(at:i)
            }
            guard fingers.count < Self.limit else { return }
            let multi = fingers.contains { $0.end == nil }
            if multi {
                lastTap = nil
                for i in fingers.indices where fingers[i].end == nil { fingers[i].multi = true }
            }
            fingers.append(Finger(id:id,start:time,origin:p,initialRadius:r,point:p,time:time,
                                  force:f,radius:r,peakForce:f ?? 0,multi:multi))
        } else if let i = fingers.firstIndex(where: { $0.id == id && $0.end == nil }), time >= fingers[i].time {
            fingers[i].sample(p,time,size,f,r)
            if phase == .ended { fingers[i].end = time }
        }
    }

    func advance(time: Double, size: Point, query: (any CompanionTouchSurface)?, phase: String,
                 personality: YunaPersona, reduced: Bool) -> [Contact] {
        guard enabled, time.isFinite, valid(size) else { return [] }
        let now = max(time,lastFrame ?? time)
        let elapsed = Float(min(60, now - (lastFrame ?? now - 1.0/60)))
        let dt = min(1, elapsed)
        lastFrame = now
        // Old contact fatigue should dissipate even across paused draws.
        response.decay(now, elapsed)
        let releaseTime: Double = reduced ? 0.075 : 0.30
        fingers.removeAll { $0.end.map { now - $0 >= releaseTime } ?? false }
        if let tap = lastTap, now - tap.time > 0.55 { lastTap = nil }
        guard !fingers.isEmpty else { return [] }

        var contacts: [Contact] = []
        var pulse: Pulse?
        var action: MotionAction?
        var focus: Point?
        for i in fingers.indices {
            var finger = fingers[i]
            let active = finger.end == nil
            let duration = max(0,(finger.end ?? now) - finger.start)
            let double = lastTap.map { finger.start >= $0.time && finger.start - $0.time <= 0.32 &&
                simd_distance(finger.origin * size,$0.point * size) < 32 } ?? false
            let confidence = finger.classify(duration:duration,secondTap:double)
            // Report the group gesture to the behavior layer, but keep each
            // finger's own stroke or drag state for ray picking and physics.
            let sliding = finger.gesture == .stroke
            let gesture: Gesture = finger.multi && !finger.emittedEnd ? .multiTouch : finger.gesture
            let certainty: Float = finger.multi ? 1 : confidence
            let lifting = !active && !finger.emittedEnd
            if lifting {
                lastTap = gesture == .tap ? (finger.time,finger.point) : nil
                finger.emittedEnd = true
            }

            // Retain a material-space anchor while a finger pulls. A light
            // stroke samples fresh visible triangles as the finger glides.
            let slid = finger.lastPick.map { simd_distance($0 * size,finger.point * size) > 2 } ?? false
            if let query, query.time != nil, active || lifting, finger.lastPick == nil || (sliding && slid) {
                let pick = sliding ? finger.point : finger.origin
                finger.hit = query.hit(pick)
                finger.lastPick = pick
            } else if let old = finger.hit {
                finger.hit = query?.track(old.anchor)
            }
            let center = finger.hit?.screen ?? finger.point
            let delta = (finger.point - center) * size
            let distance = simd_length(delta)
            let endAge = max(0, now - (finger.end ?? now))
            let release = Float(1 - min(1,endAge/releaseTime))
            let fade = release * release * (3 - 2 * release)
            let v = finger.velocity * exp(-Float(min(1,max(0,now - finger.time))) * 28)
            let speed = min(1,simd_length(v)/640)
            let area = min(1,max(0,(finger.radius - 4)/22))
            let dwell = Float(min(1,duration/0.75))
            let effort = finger.force.map { 0.17 + 0.73 * $0 + 0.10 * speed }
                ?? (0.21 + 0.29 * area + 0.19 * dwell + 0.16 * speed)
            let target = min(1,effort + (gesture == .poke ? 0.18 : 0))
            var strength = finger.intensity ?? target
            if active { strength += (target - strength) * (1 - exp(-dt * 21)) }
            finger.intensity = strength
            // The display footprint grows with contact area and speed. The
            // finite extension limit prevents a lost finger stretching a mesh.
            let tension = tanh(distance/48)
            let extensionUV = delta * (48 * tension / max(0.001,distance)) / size
            if lifting { finger.releasedDrag = extensionUV }
            let drag = (finger.releasedDrag ?? extensionUV) * fade
            let radius = (finger.radius + 8 + 9 * strength) * (reduced ? 1 : 1 + 0.18 * (1 - fade))
            let stretch: Float = reduced ? 1 : 1 + 0.75 * speed * fade
            let c = Contact(id:finger.id,hit:finger.hit,center:center,point:finger.point,radius:radius,
                            velocity:v,stretch:stretch,strength:strength * fade,force:finger.force,drag:drag,
                            active:active,gesture:gesture,confidence:certainty)
            contacts.append(c)
            if let hit = finger.hit, active || lifting {
                if allowsReactions && !reduced && !finger.multi {
                    let result = response.receive(c,hit,now,phase,personality,&finger)
                    if focus == nil && result.look { focus = c.point }
                    if action == nil { action = result.action }
                }
                if let next = Pulse.make(c,hit,tension,lifting,&finger), next.priority > (pulse?.priority ?? 0) {
                    pulse = next
                }
                finger.landed = true
            }
            fingers[i] = finger
        }
        if let focus { response.follow(focus,now,dt) }
        if let pulse, haptics, phase == "idle" || phase == "muted", now-lastPulse >= pulse.interval {
            lastPulse = now
            pulse.play()
        }
        if let action { react?(action) }
        return contacts
    }

    /// One short, non-verbal response can emerge from a contact. A voice turn
    /// always owns the mouth and motion tracks. Context is a fixed vocabulary,
    /// deliberately excluding locations, intentions and relationship changes.
    private struct Response {
        var emotion: CompanionEmotionIntent?
        var mood: CompanionEmotion?
        var moodExpiry = ContinuousClock.now
        private var hint: String?
        private var expiry: ContinuousClock.Instant?
        var currentHint: String? {
            // Voice may resume while the render loop is suspended.
            guard let expiry, ContinuousClock.now < expiry else { return nil }
            return hint
        }
        var gaze: Point?
        var blink: Float = 0
        var smile: Float = 0
        private var until = 0.0, nextAction = 0.0, nextBlink = 0.0, lookUntil = 0.0
        private var warmth: Float = 0
        private var fatigue: Float = 0
        private var last: MotionAction?, previous: MotionAction?

        mutating func decay(_ time: Double, _ dt: Float) {
            if mood != nil && ContinuousClock.now >= moodExpiry { mood = nil }
            emotion = nil
            if time >= until { hint = nil }
            if time >= lookUntil { gaze = nil }
            fatigue *= exp(-dt/3.8)
            blink *= exp(-dt*19)
            warmth *= exp(-dt*1.6)
            smile += (warmth - smile) * (1 - exp(-dt*9))
        }

        mutating func follow(_ point: Point, _ time: Double, _ dt: Float) {
            let target = (point - Point(repeating:0.5)) * Point(1.6,-1.6)
            let start = gaze ?? .zero
            gaze = start + (target - start) * (1 - exp(-dt * 24))
            lookUntil = time + 0.24
        }

        mutating func receive(_ c: Contact, _ hit: Hit, _ now: Double, _ phase: String,
                              _ persona: YunaPersona, _ finger: inout Finger) -> (look: Bool, action: MotionAction?) {
            let nearFace: Bool
            switch hit.body {
            case .hair,.head,.ear,.cheek,.forehead,.face: nearFace = true
            case .shoulder,.arm,.palm,.finger,.accessory,.sleeve: nearFace = false
            default: return (false,nil)
            }
            let energy = persona.motionStyle.energy
            let overload = fatigue > 0.85 + 0.75 * energy
            let firm = c.gesture == .push || c.gesture == .poke || c.gesture == .drag
            if !finger.landed && nearFace && now >= nextBlink {
                blink = min(0.92,0.26 + 0.6 * c.strength)
                nextBlink = now + 1.15
            }
            let gentle = !overload && !firm
            if overload || firm {
                warmth = 0
                hint = nil
            }
            guard phase == "idle" || phase == "muted" else {
                finger.responded = true
                finger.gentleResponse = false
                finger.registered = true
                return (gentle,nil)
            }
            // A second tap can clarify the context without restarting the
            // motion launched by the first tap. Avoid refreshing on every move.
            if gentle, !finger.registered, c.confidence >= 0.76 {
                let cue: String?
                switch c.gesture {
                case .doubleTap: cue = "double tap"
                case .longPress,.hold: cue = "sustained touch"
                case .stroke: cue = "sliding touch"
                default: cue = nil
                }
                if let cue {
                    finger.registered = true
                    if nearFace { warmth = min(0.33,0.29 * energy * persona.gain * c.confidence) }
                    hint = "A recent on-screen \(cue) may be relevant. Do not infer intent or initiate a reply about it."
                    until = now + 3.5
                    expiry = ContinuousClock.now.advanced(by:.milliseconds(3500))
                }
            }
            if finger.gentleResponse && firm && c.confidence >= 0.78 {
                // A light hold may become a real drag. Update the expression
                // once without replaying the original head/hand reaction.
                finger.gentleResponse = false
                emotion = reaction(c, nearFace: nearFace, gentle: false, style: persona.motionStyle)
                return (false,nil)
            }
            let moving = c.gesture == .stroke || c.gesture == .drag
            guard !finger.responded, c.confidence >= (moving ? 0.78 : 0.62) else { return (gentle,nil) }
            finger.responded = true
            fatigue += firm ? 0.8 : 0.4
            // The hand/neck can still be finishing a prior response. A new
            // contact remains meaningful to the expression policy in that case.
            let cue = reaction(c, nearFace: nearFace, gentle: gentle, style: persona.motionStyle)
            if cue.emotion != nil { emotion = cue }
            guard now >= nextAction else { return (gentle,nil) }
            let preferences: [MotionAction]
            if !gentle {
                preferences = [.avert,.raiseBrow,.glance]
            } else {
                switch persona.motionStyle {
                case .lively: preferences = nearFace ? [.tilt,.smile,.curiousLook] : [.nod,.glance]
                case .shy: preferences = nearFace ? [.avert,.glance] : [.glance,.nod]
                case .reserved: preferences = [.glance,.raiseBrow]
                case .graceful: preferences = nearFace ? [.tilt,.glance] : [.nod,.eyeContact]
                case .confident: preferences = [.raiseBrow,.eyeContact,.nod]
                }
            }
            let action = preferences.first { $0 != last && $0 != previous }
                ?? preferences.first { $0 != last }
            finger.gentleResponse = gentle
            previous = last
            last = action
            nextAction = now + Double(4.7 - 2.4 * energy) + (overload ? 3 : 0)
            return (gentle,action)
        }

        private func reaction(_ contact: Contact, nearFace: Bool, gentle: Bool,
                              style: MotionStyle) -> CompanionEmotionIntent {
            let stressed = mood == .anger || mood == .displeasure || mood == .hurt
            let close = mood == .fondness || mood == .heartbeat
            let strength = min(1, contact.strength + 0.1 * style.energy)
            let confidence = contact.confidence
            var event = CompanionEmotionIntent(intensity: strength, confidence: confidence, direct: true)
            if !gentle {
                let strong = contact.gesture == .push || contact.gesture == .poke || contact.gesture == .drag
                event.emotion = stressed ? .anger : strong && nearFace ? .surprise : .displeasure
                event.intensity = min(1, 0.55 + 0.44 * strength)
                event.salience = strong ? 0.82 : 0.42
                event.noEffect = !strong
            } else if nearFace && (contact.gesture == .stroke || contact.gesture == .longPress || contact.gesture == .hold || contact.gesture == .doubleTap) {
                event.emotion = stressed ? .relaxation : close ? .fondness : style == .shy ? .shy : .playful
                let sustained = contact.gesture == .longPress || contact.gesture == .hold
                let affinity: Float = close ? 0.24 : style == .shy || style == .lively ? 0.12 : 0
                event.intensity = min(1, 0.19 + 0.33 * strength + affinity + 0.08 * style.energy)
                event.salience = min(1, 0.36 + affinity + (sustained ? 0.18 : 0.10) + 0.12 * strength)
                event.affection = close ? 0.82 : 0
                event.noEffect = stressed
            }
            return event
        }
    }

    /// Called once at the accepted visual onset. Contact texture continues
    /// through Pulse, independent of the emotion director's admission policy.
    func playEmotionHaptic(_ emotion: CompanionEmotion, intensity: Float) {
        #if !COMPANION_STANDALONE
        guard enabled, allowsReactions, haptics, intensity.isFinite, intensity > 0,
              TouchFeedback.shared.canPlay else { return }
        let gain = min(1, intensity)
        let taps: [(Double, Float, Float)]
        switch emotion {
        case .fondness, .heartbeat: taps = [(0,0.34,0.22), (0.105,0.19,0.16)]
        case .surprise: taps = [(0,0.31,0.76), (0.041,0.12,0.46)]
        case .anger, .excitement: taps = [(0,0.38,0.54), (0.068,0.20,0.37), (0.126,0.08,0.18)]
        default: return
        }
        TouchFeedback.shared.playDynamicPattern(priority: 4, minimumInterval: 0.45) {
            let events = taps.map { time, amplitude, edge in
                CHHapticEvent(eventType: .hapticTransient, parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: amplitude * gain),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: edge)
                ], relativeTime: time)
            }
            return try CHHapticPattern(events: events, parameters: [])
        }
        #endif
    }

    /// Use the app's shared haptic queue and capture gate. Short overlapping
    /// continuous envelopes stop on their own if samples cease or are cancelled.
    private struct Pulse: Sendable {
        let priority: Int
        let intensity: Float
        let edge: Float
        let sustain: Bool
        var interval: Double { sustain ? 0.075 : 0.046 }

        static func make(_ c: Contact, _ hit: Hit, _ tension: Float, _ lifting: Bool,
                         _ finger: inout Finger) -> Self? {
            let edge: Float
            if hit.body == .hair { edge = 0.16 }
            else {
                switch hit.layer {
                case 4: edge = 0.82 // brushed metal
                case 1,6,7: edge = 0.24 // woven
                case 8: edge = 0.47 // leather
                default: edge = 0.32
                }
            }
            let speed = min(1,simd_length(c.velocity)/600)
            if !finger.landed {
                return Self(priority:3,intensity:0.11 + 0.35*c.strength,edge:edge + 0.13*speed,sustain:false)
            }
            let change = tension - finger.lastTension
            defer { finger.lastTension = tension }
            if lifting {
                guard max(finger.lastTension,tension) > 0.13 else { return nil }
                return Self(priority:2,intensity:0.09 + 0.24*max(finger.lastTension,tension),
                            edge:edge*0.7,sustain:false)
            }
            if change > 0.33 {
                return Self(priority:2,intensity:0.18 + 0.21*change,edge:edge,sustain:false)
            }
            guard speed > 0.045, finger.travel - finger.slip > 3 else { return nil }
            finger.slip = finger.travel
            return Self(priority:1,intensity:0.045 + 0.14*c.strength + 0.08*speed + 0.07*tension,
                        edge:edge * (0.55 + 0.45*speed),sustain:true)
        }

        @MainActor func play() {
            #if !COMPANION_STANDALONE
            TouchFeedback.shared.playDynamicPattern(priority:priority,minimumInterval:interval) {
                let controls: [CHHapticEventParameter] = [
                    .init(parameterID:.hapticIntensity,value:intensity),
                    .init(parameterID:.hapticSharpness,value:edge)
                ]
                let event: CHHapticEvent
                if sustain {
                    let envelope: [CHHapticEventParameter] = [
                        .init(parameterID:.attackTime,value:0.012), .init(parameterID:.releaseTime,value:0.024)
                    ]
                    event = CHHapticEvent(eventType:.hapticContinuous,parameters:controls + envelope,
                                          relativeTime:0,duration:0.096)
                } else {
                    event = CHHapticEvent(eventType:.hapticTransient,parameters:controls,relativeTime:0)
                }
                return try CHHapticPattern(events:[event],parameters:[])
            }
            #endif
        }
    }
}
