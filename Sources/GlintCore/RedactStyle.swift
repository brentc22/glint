import CoreGraphics

/// How Redact covers what it finds.
public enum RedactStyle: String, CaseIterable, Sendable {
    /// An opaque black box. The only style that keeps nothing of what's underneath, and the default.
    case solid
    /// Block averages. They still depend on the hidden pixels: with a known font and position,
    /// short text such as a card number can be found by rendering guesses and comparing.
    case pixelate, blur

    public static let `default`: RedactStyle = .solid

    /// The box snaps outward to whole pixels: a half-covered edge would let the original through.
    public func annotation(covering rect: CGRect) -> Annotation {
        switch self {
        case .solid: Annotation(.filledRectangle(rect.integral), color: .black)
        case .pixelate: Annotation(.pixelate(rect))
        case .blur: Annotation(.blur(rect))
        }
    }
}
