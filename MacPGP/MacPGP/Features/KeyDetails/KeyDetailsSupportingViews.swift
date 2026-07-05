import SwiftUI

struct KeyBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption)
            .fontWeight(.medium)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

#if DEBUG
#Preview {
    let keyringService = KeyringService()

    KeyDetailsView(key: .preview)
        .environment(keyringService)
        .frame(width: 500, height: 600)
}
#endif
