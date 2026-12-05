import CoreGraphics
import LyrimuseCoreBase

/// 悬浮窗里**卡片内容块**和它上方那排**控制按钮**的横向落点 —— 两者必须贴同一条边。
///
/// 为什么要单独一个类型:
///
/// 控制排原来挂在 `LyricsOverlayView` 最外层那个 `VStack(spacing: 0)` 上,吃的是 VStack
/// 默认的 `.center` 对齐;而歌词卡片是 `.frame(maxWidth: .infinity, alignment: duetFrameAlignment)`
/// —— 对唱歌一旦把歌词甩到右半边,按钮排还钉在整扇窗的正中,两者差出大半个窗宽。
/// 普通歌看不出来纯属巧合:`duetSide` 兜底就是 `.center`,两边算出来正好同一个位置。
///
/// 落点的算法很短,但它**必须和卡片那一边逐字一致**,而这个仓库已经为"同一个视觉属性
/// 两条渲染路径"付过三次账(见第 04 章:预览条的对齐写死 `leading`、灵动岛手搓预览、
/// 编辑台简化复刻件)。所以把这份几何搬到 core 里当唯一出处,让 selftest 能直接问它
/// "卡片贴哪条边、按钮贴哪条边",而不是等下一次视觉回归被对拍抓出来 —— 跟
/// `LyricDuetLayout` / `WrapLayoutMath` 摆在 core 而不是 View 里是同一条理由。
///
/// 这里收的 `side` 是**装饰声部**(`OverlayDuetAlignmentOverride.effectiveDecorationSide`
/// 的结果,`nil` = 当成没有对唱信息的普通歌),不是对齐方向。两者在非自动的「对齐方式」
/// 覆盖下会分叉:那时对齐方向是用户选的那一边,而内缩必须整个归零。
public enum OverlayCardGeometry {
    /// **对唱舞台**的基准宽度(「如果歌词已经拉得很宽,这时候遇上对唱类歌词,
    /// 左右两句就会分得很开……哪怕宽度拉得很宽,也尽量还是居中显示;剩余的宽度留给很长的歌词
    /// 做冗余」)。
    ///
    /// 左右声部原来贴的是**卡片**两边:卡片拉到 1400pt,左声部的字从 x≈20 起、右声部的字到
    /// x≈1380 止,两句隔着一整个窗宽。现在左右声部只在卡片正中一条**固定宽度的带**(舞台)里
    /// 分栏:左声部贴舞台左边、右声部贴舞台右边,舞台两侧多出来的宽度是长句的冗余 —— 长句
    /// 从舞台边缘起笔、越过舞台往外长(左声部往右、右声部往左),到远侧内缩处才换行,所以
    /// 换行点跟改动前一样,只是短句不再被推到卡片两端。
    ///
    /// 舞台宽 = `max(基准宽度, 字号 × duetStageMinEm)`,再被可用宽度封顶。基准 448 = 默认窗宽
    /// 488 − 两侧 20pt 卡片内边距:对唱分栏的观感就是按默认窗宽调出来的,窄于或等于默认宽度时
    /// 舞台就是整张卡片、**逐像素不变**,只有用户把窗口拉得比默认宽,多出来的部分才变成冗余。
    /// 字号很大时按 12 个字宽兜底(两侧各放得下 6 个字),免得大字号下舞台窄到两句叠在一起。
    public static let duetStageReferenceWidth: CGFloat = 448
    public static let duetStageMinEm: CGFloat = 12

    /// 舞台两侧各让出多少 —— 就是卡片内容块**近侧**要多缩进的量。可用宽度 ≤ 舞台宽时为 0。
    public static func duetStageInset(availableWidth: CGFloat, fontSize: CGFloat) -> CGFloat {
        guard availableWidth > 0 else { return 0 }
        let stage = min(availableWidth, max(duetStageReferenceWidth, max(0, fontSize) * duetStageMinEm))
        return max(0, (availableWidth - stage) / 2)
    }

    /// 卡片内容块按声部留出的两侧内缩。
    ///
    /// 左右声部只留 `stageInset`(舞台在卡片里居中后两侧各让出的量,见 `duetStageInset`;窗口不比默认宽时为 0),
    /// 且只留在**近侧**(文字实际贴的那一侧),远侧不留:是哪一边在唱看文字贴哪条边。远侧再留一份的话,弹性系数
    /// (`elasticInsetScale`)会把近侧的舞台缩进一起压小,中等长度的句子反而离开舞台(见 04 章决策 28、51)。
    /// 合唱(`.center`)两侧仍留 `unit`(由 `LyricDuetLayout.insets` 按窗宽和字号算好),跟左右声部的排法区分开。
    /// `nil`(普通歌、前奏、「对齐方式」不是自动)一律 0。
    public static func cardInsets(
        for side: LyricDuet.Side?, unit: CGFloat, stageInset: CGFloat = 0
    ) -> (leading: CGFloat, trailing: CGFloat) {
        guard let side else { return (0, 0) }
        let near = max(0, stageInset)
        switch side {
        case .leading: return (near, 0)
        case .trailing: return (0, near)
        case .center: return (unit, unit)
        }
    }

    /// 留白让开之后,内容宽比自然宽多留的这一截。正好等于自然宽时,排版把视图尺寸对齐到像素会少零点几点,
    /// 贴满一行的句子末尾那个词就被挤到第二行(见 04 章决策 45)。
    public static let elasticFitMargin: CGFloat = 2

    /// 两侧留白的**弹性系数** —— 留白只占"这一行本来就用不到"的那部分宽度。
    ///
    /// `cardInsets` 给的是理想留白。真按它缩进,可用宽度就少了那么多,于是一行还没填满就
    /// 换了行:右边空着一截、左边还留着一截。这个函数按"文字要是不换行得多宽"
    /// (`naturalContentWidth`)算出真正的富余,留白最多只吃掉富余那么多:
    ///
    ///   - 富余 ≥ 理想留白 → k == 1,留白照留(短句仍从舞台边起笔,排版逐像素不变);
    ///   - 富余 < 理想留白 → k 按比例退,文字顶到离远侧边缘还有 `elasticFitMargin` 的地方;
    ///   - 一行装不下(富余 ≤ 0)→ k == 0,留白整份让开,换行前先把整宽吃满。
    ///
    /// 富余 = 可用宽 − 自然宽 − `elasticFitMargin`。
    ///
    /// **判据是"这一行填没填满",不是"会不会多折一行"**。两者不等价:一句话不管让不让
    /// 留白都要折成两行,但让开之后第一行能多装一个词、右边那截空白才填得上 —— 按行数判
    /// 会在这种句子上判成"留白不花钱",而那正是用户看到的"左侧都没满就换行了"。
    ///
    /// `naturalContentWidth` 由调用方量,必须跟排版占的宽度同一个口径(主行逐词相加、四周描边预留都算上):
    /// 量少了,留白就把差的那几个点吃掉,贴满一行的句子末尾折到下一行。这里只管算,所以 selftest 能直接喂数字问它。
    public static func elasticInsetScale(
        totalInset: CGFloat, availableWidth: CGFloat, naturalContentWidth: CGFloat
    ) -> CGFloat {
        // 没有留白可让(普通歌、窗口不比默认宽)时直接返回,连量都不用量 —— 绝大多数
        // 时间走的就是这一支。
        guard totalInset > 0.5 else { return 1 }
        guard availableWidth > 0 else { return 0 }
        let slack = availableWidth - max(0, naturalContentWidth) - elasticFitMargin
        guard slack > 0 else { return 0 }
        return min(1, slack / totalInset)
    }

    /// 控制排(播放控制胶囊,锁定态则是解锁按钮)该在两侧留多少白。
    ///
    /// = 卡片内缩 + 卡片自己的水平内边距。这两项加起来正好是"从窗口边缘到卡片内容块边缘"
    /// 的距离 —— 控制排套上同一份留白、再按同一个方向 `.frame(maxWidth:.infinity, alignment:)`
    /// 靠边,它的近侧边缘就跟歌词块的近侧边缘**严格重合**,不是靠肉眼凑。
    ///
    /// 合唱/普通歌(两侧相等)算出来左右对称,`.center` 对齐下位置跟改动前逐像素相同 ——
    /// 这是回归护栏:绝大多数歌不该因为修对唱而挪动一个像素。
    ///
    /// `scale` 是歌词块那边**真的用上了**的那份弹性系数(见 `elasticInsetScale`):留白让开
    /// 多少,按钮排就得跟着让开多少,否则又是一次"按钮跟歌词不对齐"。调用方从歌词块实际
    /// 被摆出来的宽度反推它,而不是自己再算一遍试探。
    public static func controlsInsets(
        for side: LyricDuet.Side?, unit: CGFloat, stageInset: CGFloat = 0, scale: CGFloat = 1,
        cardHorizontalPadding: CGFloat
    ) -> (leading: CGFloat, trailing: CGFloat) {
        let card = cardInsets(for: side, unit: unit, stageInset: stageInset)
        let k = min(1, max(0, scale))
        return (card.leading * k + cardHorizontalPadding, card.trailing * k + cardHorizontalPadding)
    }

    /// 只有整行文字的下一句预览(小字号)拿多宽去折行,好让断点跟开唱后主字号在整宽里折的一致(04 章决策 84、93)。
    /// `width` 是这一行拿到的宽(含两侧描边预留 `inset`);`ratio` = 这一句预览字号宽 ÷ 主字号宽;`unscaledWidth` 是这一句
    /// 用主字号不折行多宽(含描边预留)。主字号一行放得下就不收窄(小字号更放得下,收窄只会把贴边的句子挤成两行);
    /// 放不下时文字那一截按比例收窄,描边预留不跟着缩。
    public static func previewBreakWidth(width: CGFloat, ratio: CGFloat, inset: CGFloat, unscaledWidth: CGFloat?) -> CGFloat {
        guard ratio < 1 else { return width }
        if let unscaledWidth, unscaledWidth <= width { return width }
        return max(0, width - 2 * inset) * max(0, ratio) + 2 * inset
    }
}
