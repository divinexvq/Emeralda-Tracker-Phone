import Lottie
import SwiftUI

struct UploadCompleteBurst: View {
    var onFinished: () -> Void
    @State private var opacity = 0.0

    var body: some View {
        LottieView(animation: .named("upload-complete"))
            .playing(loopMode: .playOnce)
            .animationSpeed(3.75)
            .resizable()
            .scaledToFit()
            .opacity(opacity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.4)) {
                    opacity = 1
                }
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    await MainActor.run {
                        withAnimation(.easeInOut(duration: 0.4)) {
                            opacity = 0
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(400))
                    await MainActor.run {
                        onFinished()
                    }
                }
            }
    }
}
