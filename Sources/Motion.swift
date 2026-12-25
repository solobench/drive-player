import SwiftUI
import QuartzCore

/// Movement shared by the whole app: few kinds, all short, none that bounce. A spring's `response` is close to the time it takes to
/// arrive (99% after 1.06 times that, when it does not overshoot).
enum Motion {
    static let hover = Animation.easeOut(duration: 0.15)                          // a card under the pointer, a button lighting up
    static let press = Animation.easeOut(duration: 0.12)                          // giving way under a click
    static let select = Animation.spring(response: 0.2, dampingFraction: 1)       // the ring round what is chosen
    static let page = Animation.spring(response: pageTime, dampingFraction: 1)         // one page making way for another
    static let panel = Animation.spring(response: 0.3, dampingFraction: 1)        // Details, banners, bars that come and go
    static let glide = Animation.spring(response: 0.3, dampingFraction: 0.95)     // things on a page going to new places
    static let open = Animation.spring(response: 0.36, dampingFraction: 0.95)     // a video or photo growing out of its card
    static let fade = Animation.easeOut(duration: 0.14)                           // where nothing should move
    /// With Reduce Motion every movement becomes a short cross-fade.
    static func or(_ still: Bool, _ a: Animation) -> Animation { still ? fade : a }

    // Whole pages are moved by the render server, which needs the same spring in its own words.
    static let pageTime = 0.3, nudge: CGFloat = 18                                // how long, and how far a page slides when it does not grow
    static let rate = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    /// `speed` is how fast it is already going, in whole distances a second, so a movement that is turned round does not jump.
    static func spring(_ key: String, speed: Double = 0) -> CASpringAnimation {
        let a = CASpringAnimation(keyPath: key), w = 2 * Double.pi / pageTime
        a.mass = 1; a.stiffness = w * w; a.damping = 2 * w; a.initialVelocity = speed; a.duration = min(0.5, a.settlingDuration); a.preferredFrameRateRange = rate; return a
    }
}
