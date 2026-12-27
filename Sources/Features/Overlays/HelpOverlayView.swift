import SwiftUI

public struct HelpOverlayView: View {
    public let palette: NekoxThemePalette
    public let onDismiss: () -> Void

    public init(palette: NekoxThemePalette, onDismiss: @escaping () -> Void) {
        self.palette = palette
        self.onDismiss = onDismiss
    }

    public var body: some View {
        OverlayBackdrop(palette: palette, alignment: .center, onDismiss: onDismiss) {
            OverlayGlassCard(palette: palette, cornerRadius: 14) {
                VStack(spacing: 0) {
                    header
                    Divider().overlay(palette.borderSubtle.swiftUIColor)
                    columns
                    Divider().overlay(palette.borderSubtle.swiftUIColor)
                    footer
                }
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 24)
        }
    }

    private var header: some View {
        HStack {
            Text("Nekox 快捷键速查")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
            Spacer()
            OverlayKeycap("?", palette: palette)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var columns: some View {
        HStack(alignment: .top, spacing: 22) {
            VStack(alignment: .leading, spacing: 14) {
                section("全局热键（任意焦点生效）", rows: [
                    ("⌘J / ⌘K", "侧边栏下一个 / 上一个（焦点留在终端）"),
                    ("⌃Tab", "切回上一个打开的 Agent"),
                    ("⌘F", "快速模糊跳转面板"),
                    ("⇧⌘J", "未读与待确认 Agent 队列"),
                    ("⇧⌘F", "Axon 跨节点全局搜索（屏幕 / 对话 / 元数据）"),
                    ("⇧⌘H", "Axon 历史会话搜索与一键续聊"),
                    ("⌘G", "Agent 派单关系画板"),
                    ("⌘O", "打开当前 Agent 的 Markdown 文档"),
                    ("⌥Space", "临时终端，开在当前 Agent 的机器上"),
                    ("⌘,", "打开设置（主题 / 通用 / 主机）"),
                    ("⌘E/⌥H/⌃⇧H", "聚焦左侧边栏"),
                    ("⌥L / ⌃⇧L", "聚焦右侧终端"),
                    ("⌘T", "新建终端 Tab（优先 Axon default）"),
                    ("⌘W", "关闭标签页或本地分屏（远端不杀进程）"),
                    ("⌘← / ⌘→", "切换上 / 下一个 Tab（亦支持 ⌘⇧[ / ]）"),
                    ("⌘1..9", "直达顶部第 1..9 个 Tab"),
                    ("⌃⌥V / ⌃⌥S", "左右 / 上下分屏"),
                    ("⌃⌥P / ⌃⌥B", "拉入 Pane 并排 / 移出到新窗口或其他窗口"),
                    ("⌃⌥H/J/K/L", "分屏焦点左 / 下 / 上 / 右移"),
                    ("⌃⌥Q / ⌃⌥Z", "关闭/移出当前分屏 · 缩放还原"),
                    ("⌘U / ⌘D", "终端向上 / 向下翻页"),
                    ("⌥⌘Y", "复制模式：hjkl 移动 · v/V/⌃V 选择 · / 搜索 · y 复制 · q 退出"),
                    ("⌘Y", "复制当前 Pane ID"),
                    ("⇧⌘P", "切换当前 Agent 持久化"),
                    ("⌘B / ⌥\\", "Zen 禅模式（收起/展开侧栏）"),
                    ("⌥[/⌥]/⌥=", "调整 / 重置侧栏宽度"),
                    ("⌘Q", "干净退出 Nekox"),
                ])

                section("浮层键位", rows: [
                    ("搜索 /", "↑/↓/⌃J/⌃K 选择 · Tab 待办"),
                    ("主题 T", "h/j/k/l 预览 · / 搜扩展 · ↵ 应用"),
                    ("看图片", "点图放大 · ←/→ 切换 · +/− 缩放"),
                    ("杀进程 K", "y / ↵ 确认 · Esc / n 取消"),
                    ("规则管理 v", "j/k 移 · d/↵ 删 · 1-4 加 · C 清"),
                    ("速查 ?", "? / q / Esc 关闭"),
                ])
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 14) {
                section("侧栏 Vim 导航（IME 免疫）", rows: [
                    ("j/k · ↑/↓", "移动光标并防抖预览"),
                    ("⌥ + 两个字母", "浮现标签并直达对应 Agent"),
                    ("g / G", "跳到顶部 / 底部"),
                    ("↵ / l / →", "固化独立 Tab 并聚焦终端"),
                    ("t", "后台打开独立 Tab"),
                    ("Space", "Agent 标为已读 / 分组折叠"),
                    ("z / h / ←", "折叠 / 展开节点（z 先折叠子 Agent）"),
                    ("Z", "全部折叠 / 展开会话"),
                    ("Tab", "进入下一个待办 Agent 的终端"),
                    ("1..9", "直达第 1..9 个可见项"),
                    ("p / P", "置顶 / 持久化 Agent"),
                    ("c", "展开 / 收起子 Agent"),
                    ("y / d", "复制 Pane ID / 派单关系画板"),
                    ("a / b / w", "全部 / 待办 / 工作中"),
                    ("s", "显示 / 隐藏普通 Shell"),
                    ("f", "循环切换主机过滤"),
                    ("o", "按主机分组 / 按状态平铺"),
                ])

                section("运维与隐藏", rows: [
                    ("/", "打开快速模糊搜索"),
                    ("⇧X / u", "隐藏（偷看下取消）/ 撤销"),
                    ("H / v", "偷看隐藏项 / 隐藏规则管理"),
                    ("r / R", "重命名显示名 / tmux window"),
                    ("n / N", "新建 window / session"),
                    ("A", "用模板或 Agent 新开窗口"),
                    ("T", "切换配色主题（12 预设 + 485 扩展）"),
                    ("x", "向选中 pane 发送 Esc"),
                    ("K", "确认并清理整个进程树"),
                    ("M / ⌃R", "静音通知 / 强制刷新"),
                ])
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private func section(_ title: String, rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 10.5, weight: .bold))
                .tracking(0.4)
                .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                .padding(.bottom, 1)

            ForEach(rows, id: \.0) { pair in
                HStack(spacing: 8) {
                    OverlayKeycap(pair.0, palette: palette)
                        .frame(minWidth: 82, alignment: .leading)
                    Text(pair.1)
                        .font(.system(size: 11.2))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Text("侧栏单键与非文本浮层采用物理 keyCode 匹配，中文输入法激活时照样秒响应")
                .font(.system(size: 10.5))
                .foregroundStyle(palette.textMuted.swiftUIColor)
            Spacer()
            HStack(spacing: 4) {
                OverlayKeycap("?", palette: palette)
                OverlayKeycap("q", palette: palette)
                OverlayKeycap("Esc", palette: palette)
                Text("关闭")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(palette.bgHeader.swiftUIColor.opacity(0.65))
    }
}
