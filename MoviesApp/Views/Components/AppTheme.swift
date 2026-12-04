import SwiftUI

/// Centralized design tokens for consistent Apple-native dark cinema UI across iOS, iPadOS, and tvOS.
enum DesignTokens {
    // MARK: - Colors
    static let background = Color.black
    static let surface = Color.white.opacity(0.06)
    static let surfaceElevated = Color.white.opacity(0.11)
    static let borderSubtle = Color.white.opacity(0.12)
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.72)
    static let textTertiary = Color.white.opacity(0.48)
    static let accent = Color.red
    static let liveBadge = Color.red
    
    // MARK: - Corner Radii
    static let radiusSmall: CGFloat = 8
    static let radiusMedium: CGFloat = 12
    static let radiusLarge: CGFloat = 16
    
    // MARK: - Spacing
    static let spacingXS: CGFloat = 4
    static let spacingSM: CGFloat = 8
    static let spacingMD: CGFloat = 16
    static let spacingLG: CGFloat = 24
    static let spacingXL: CGFloat = 32
    
    // MARK: - Animation
    static let quickSpring = Animation.spring(response: 0.3, dampingFraction: 0.8)
    static let smoothEase = Animation.easeInOut(duration: 0.25)
    
    // MARK: - Gradients
    static let heroBottomGradient = LinearGradient(
        colors: [.clear, .black.opacity(0.55), .black],
        startPoint: .top,
        endPoint: .bottom
    )
}
