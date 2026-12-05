import SwiftUI

/// How the app moves, in one place, for the Mac and the iPhone alike.
///
/// The rules behind these numbers:
/// - The system's own motion where the system has a component for the job (the segmented
///   switch, the tab bar, a navigation push or zoom, sheets, popovers, menus, glass that flows
///   from one shape to another in a `GlassEffectContainer`). Its timing is left alone. Nothing
///   here imitates it: no hand-made pill sliding under a hand-made spring where real glass can
///   morph by itself.
/// - Motion answers the hand. A press, a toggle, a drag is answered within a frame. Motion
///   nobody asked for is rare and has a reason: a new track, a change of the signal's state.
/// - One family of springs, without bounce. Controls are quick, content is a little slower,
///   the room's light (the backdrop, the signal's glow) is slow. Nothing wobbles.
/// - With Reduce Motion, things that would move cross-fade instead; nothing scales or slides.
public enum Motion {
    /// A key going down under the finger or the pointer, and coming back up.
    public static let press = Animation.snappy(duration: 0.18)
    /// A control changing state: a switch, a chosen segment, a glyph becoming another.
    public static let control = Animation.snappy(duration: 0.28)
    /// Content changing: a face, a page's parts, a row finding its place.
    public static let content = Animation.smooth(duration: 0.35)
    /// The pointer arriving over something on the Mac.
    public static let hover = Animation.easeOut(duration: 0.12)
    /// The room's light: the backdrop made from a new cover, the glow taking the signal's colour.
    public static let ambient = Animation.easeInOut(duration: 0.8)
    /// The signal's own colour on keys and words when its state changes.
    public static let signal = Animation.easeInOut(duration: 0.5)

    /// How far a pressed key shrinks (keys of real interactive glass answer by themselves and
    /// get no scale of ours on top).
    public static let pressedScale: CGFloat = 0.94
    /// How dim a pressed bare icon gets.
    public static let pressedOpacity: Double = 0.7
    /// A tile or a row lifted by the pointer.
    public static let hoverLift: CGFloat = 1.02
    /// The step between parts arriving one after another (the launch, a page's parts).
    public static let stagger: Double = 0.05
    /// How far content travels when it leaves for the next or the previous thing.
    public static let travel: CGFloat = 16

    /// `animation`, or none of it when the user asked for less motion and the change is one
    /// that moves or scales (a cross-fade is still fine: pass it through `fade`).
    public static func unlessReduced(_ animation: Animation, _ reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }

    /// What stands in for movement under Reduce Motion: a short cross-fade.
    public static let fade = Animation.easeInOut(duration: 0.2)
}
