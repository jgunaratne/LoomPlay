import SwiftUI

extension Color {
  /// Pink that stays readable as text in light and dark appearance.
  static let brand = Color("Accent")
  /// The same pink for filled buttons. It stays dark in both appearances so white labels are clear.
  static let brandFill = Color(red: 0.84, green: 0.09, blue: 0.42)
  static let paper = Color("Canvas")
}

extension LinearGradient {
  /// Dark enough at every point for white text and symbols.
  static let sunset = LinearGradient(
    colors: [
      Color(red: 0.84, green: 0.09, blue: 0.42), Color(red: 0.76, green: 0.25, blue: 0.05),
    ], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// For filled pink buttons. Lists would otherwise tint the symbol pink as well.
struct WhiteLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 8) {
      configuration.icon
      configuration.title
    }.foregroundStyle(.white)
  }
}

extension LabelStyle where Self == WhiteLabelStyle {
  static var white: WhiteLabelStyle { WhiteLabelStyle() }
}

/// A quiet glow behind scrolling content, so glass controls have something to refract.
struct Backdrop: View {
  var body: some View {
    Color.paper.overlay(alignment: .top) {
      LinearGradient(
        colors: [.pink.opacity(0.24), .orange.opacity(0.16)], startPoint: .leading,
        endPoint: .trailing
      )
      .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
      .frame(height: 480)
    }.ignoresSafeArea()
  }
}
