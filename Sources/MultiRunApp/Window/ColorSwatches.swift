import SwiftUI
import MultiRunCore

// 8 个可以点的颜色圆，新建和分身设置共用。
struct ColorSwatches: View {
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(ProfileIcon.colors.indices, id: \.self) { index in
                Button { selection = index } label: {
                    Circle().fill(Color(nsColor: ProfileIcon.colors[index])).frame(width: 18, height: 18)
                        .overlay { if selection == index { Circle().fill(.white).frame(width: 7, height: 7) } }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(ProfileIcon.colorNames[index])
                .accessibilityLabel(ProfileIcon.colorNames[index])
                .accessibilityAddTraits(selection == index ? .isSelected : [])
            }
        }
    }
}
