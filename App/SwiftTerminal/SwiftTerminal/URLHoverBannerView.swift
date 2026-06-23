import SwiftUI

struct URLHoverBannerView: View {
  @State private var isHoveringLeft = false
  let url: String

  private let padding: CGFloat = 5
  private let cornerRadius: CGFloat = 9

  var body: some View {
    ZStack {
      HStack {
        Spacer()
        VStack {
          Spacer()
          bannerText
            .background(
              UnevenRoundedRectangle(cornerRadii: .init(topLeading: cornerRadius))
                .fill(.background)
            )
            .opacity(isHoveringLeft ? 1 : 0)
        }
      }

      HStack {
        VStack {
          Spacer()
          bannerText
            .background(
              UnevenRoundedRectangle(cornerRadii: .init(topTrailing: cornerRadius))
                .fill(.background)
            )
            .opacity(isHoveringLeft ? 0 : 1)
            .onHover { isHoveringLeft = $0 }
        }
        Spacer()
      }
    }
  }

  private var bannerText: some View {
    Text(verbatim: url)
      .font(.callout)
      .lineLimit(1)
      .truncationMode(.middle)
      .padding(padding)
  }
}
