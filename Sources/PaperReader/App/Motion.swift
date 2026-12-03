import AppKit
import SwiftUI

/// 动效强度。系统打开“减弱动态效果”时最多只用到“简洁”
enum MotionLevel: String, Codable, CaseIterable, Identifiable {
    case full, calm, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .full: return "完整"
        case .calm: return "简洁"
        case .off: return "关闭"
        }
    }
}

/// 全应用共用的动效参数：同一类动作用同一条曲线，快慢才统一
@MainActor
enum Motion {
    /// 设置里选的强度（AppModel 负责同步）
    static var preferred: MotionLevel = .full

    static var level: MotionLevel {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, preferred == .full { return .calm }
        return preferred
    }
    /// 有没有环境动画（雾、飞鸟、视差）和大幅度的转场
    static var isFull: Bool { level == .full }

    /// 环境动画只在 app 处于前台时播放（录制演示时一直播放，免得录到一半停住）
    static var isFront: Bool {
        #if DEMO
        true
        #else
        NSApp?.isActive != false
        #endif
    }

    private static func of(_ a: Animation) -> Animation? { level == .off ? nil : level == .calm ? .easeOut(duration: 0.16) : a }

    /// 按下、悬停、勾选
    static var quick: Animation? { of(.spring(response: 0.24, dampingFraction: 0.82)) }
    /// 选中标记滑动、面板内容切换
    static var glide: Animation? { of(.spring(response: 0.34, dampingFraction: 0.84)) }
    /// 面板、卡片出现
    static var appear: Animation? { of(.spring(response: 0.42, dampingFraction: 0.80)) }
    /// 大块内容展开、封面打开
    static var grand: Animation? { of(.spring(response: 0.62, dampingFraction: 0.86)) }
    /// 盖章：落下时干脆
    static var stamp: Animation? { of(.spring(response: 0.30, dampingFraction: 0.58)) }

    /// 一组东西依次出现：第 i 个晚多久
    static func stagger(_ i: Int, step: Double = 0.035, cap: Int = 14) -> Double { isFull ? Double(min(i, cap)) * step : 0 }
}

extension View {
    /// 依次浮现：从下方一点淡入
    func rises(_ shown: Bool, _ index: Int = 0, distance: CGFloat = 14) -> some View {
        opacity(shown ? 1 : 0)
            .offset(y: shown || !Motion.isFull ? 0 : distance)
            .animation(Motion.appear?.delay(Motion.stagger(index)), value: shown)
    }

    /// 鼠标悬停时轻轻抬起
    func lifts(_ hover: Bool, by scale: CGFloat = 1.02) -> some View {
        scaleEffect(hover && Motion.isFull ? scale : 1).animation(Motion.quick, value: hover)
    }
}

/// 按下去有一点回弹的按钮样式
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && Motion.level != .off ? scale : 1)
            .animation(Motion.quick, value: configuration.isPressed)
    }
}
