import SwiftUI

/// Lightweight shimmer skeleton placeholder for loading states across iOS, iPadOS, and tvOS.
struct LoadingSkeletonView: View {
    var cornerRadius: CGFloat = DesignTokens.radiusMedium
    @State private var isAnimating = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(DesignTokens.surfaceElevated)
            .overlay(
                GeometryReader { geo in
                    if !reduceMotion {
                        LinearGradient(
                            colors: [.clear, .white.opacity(0.12), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: geo.size.width * 0.6)
                        .offset(x: isAnimating ? geo.size.width : -geo.size.width)
                        .animation(
                            .linear(duration: 1.2).repeatForever(autoreverses: false),
                            value: isAnimating
                        )
                    }
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onAppear {
                isAnimating = true
            }
            .accessibilityLabel("Loading")
    }
}

/// Reusable empty state view with SF Symbol, title, subtitle, and optional action.
struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    
    var body: some View {
        VStack(spacing: DesignTokens.spacingMD) {
            Image(systemName: icon)
                .font(.system(size: 44, weight: .light))
                .foregroundColor(DesignTokens.textTertiary)
            
            Text(title)
                .font(.headline)
                .foregroundColor(DesignTokens.textPrimary)
                .multilineTextAlignment(.center)
            
            Text(message)
                .font(.subheadline)
                .foregroundColor(DesignTokens.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(DesignTokens.surfaceElevated)
                        .foregroundColor(DesignTokens.textPrimary)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, DesignTokens.spacingXS)
            }
        }
        .padding(DesignTokens.spacingXL)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Reusable error state view with retry action.
struct ErrorStateView: View {
    let title: String
    let message: String
    var retryAction: (() -> Void)? = nil
    
    var body: some View {
        EmptyStateView(
            icon: "exclamationmark.triangle.fill",
            title: title,
            message: message,
            actionTitle: retryAction != nil ? "Retry" : nil,
            action: retryAction
        )
    }
}
