import LyrimuseCoreBase

/// 八个节日在卡片边上各堆什么。写法同 `OrnamentTables`(`浅色|深色`、贴图的笔画),贴图能用摆件表里现成的就用现成的,
/// 这里只补没有的几张。别往里放图片。
///
///     bank 厚 面色 底色 边线色                       连成一片的雪
///     heap up|down 件数少 多 每件占宽 间隔窄 宽 散落 缩小   一堆一堆的东西:`up` 立在上沿,`down` 顶在下沿;`散落` 是两堆之间最多零星几件,
///                                                      `缩小` 是一堆里最后来的比最先来的小几成
///     贴图 宽 最多歪几度 占几份 [飞着时换哪张]
///
/// 宽和厚的单位是 pt,卡片之间只有 14pt(`FestivalPile.reach`),放不下的那件不画。雪那一档的「贴图」只用来飘落和抖落。
enum PileTables {
    static func table(_ festival: SeasonalEasterEgg.Festival) -> String {
        switch festival {
        case .christmas: return """
            bank 13 #FFFFFF|#F4F8FF #D3DEEE|#9DB2DA #9BADC8:85|#FFFFFF
            grain 4 0 3
            grain 6.5 0 1
            """
        case .newYear: return """
            heap down 5 20 2.3 14 80 2 .3
            bead 9 0 2
            bead 6 0 4
            bead 3.6 0 4
            star 9 20 2
            """
        case .springFestival: return """
            heap up 24 130 .6 2 66 6 .2
            c 5.2 180 6
            dark 5.2 180 6
            a 4.4 180 3
            ingot 10.5 16 1
            """
        case .valentine: return """
            heap down 2 12 3.1 16 84 1 .4
            a 9.4 24 3
            b 8 30 4
            c 6.8 34 3
            """
        case .halloween: return """
            heap down 1 2 18 24 96 0 .1
            roost 13 6 6 bat
            bat 20 14 2
            jack 13 5 2 bat
            spider 7 0 1 bat
            """
        case .aprilFools: return """
            heap down 1 7 5.6 18 80 1 .45
            flip 11.5 26 4
            ask 7 30 3
            flap 10 26 3
            """
        case .midAutumn: return """
            heap up 18 100 .72 2 66 6 .25
            petal 6.6 45 6
            bud 4.8 45 5
            leaf 7 70 1
            """
        case .worldMusicDay: return """
            heap up 1 7 5.8 16 80 1 .45
            a 11.5 20 1
            b 11.5 18 1
            c 10 24 1
            d 11.5 18 1
            e 10 24 1
            f 11 18 1
            """
        }
    }

    /// 摆件表里没有的贴图。
    static let stamps = """
    %grain 8 8
    o 4 4 4 #8FA8D0|#FFFFFF
    %bead 16 16
    o 8 8 8 #F2B63A:75|#FFCC57:75
    r 6.6 6.4 6.2 #FFF6D2 #FFD566 #E39A1E|#F0AE35 O 8 8 4.6
    %star 16 16
    o 8 8 7 #F2B63A:55|#FFCC57:60
    f #E8A322|#FFE08A M 8 0 Q 8.8 7.2 16 8 Q 8.8 8.8 8 16 Q 7.2 8.8 0 8 Q 7.2 7.2 8 0 Z
    %dark 5 5
    v #E0402E #B4161A R .6 .6 3.8 3.8 .8
    %bud 8 8
    { 4 4
    * 4 90
    f #F7CC62|#E8942C O 1.8 0 1.7
    }
    }
    %leaf 14 8
    v #7DA85A #4F7F3C M 0 4 Q 6 -2 14 4 Q 6 10 0 4 Z
    s .6 #DCEBC0:70 M 1 4 L 12 4
    %flip 18 18
    { 9 9 180
    @tiny 0 0 .02226 #8452CC|#BD94FA
    }
    %flap 18 18
    { 9 9 180
    { 0 0 0 .0652
    f #DE9A1C|#F4C452 E -56 76 42 34 U E 86 52 42 34 M -40 -86 L 128 -114 128 54 102 54 102 -52 -14 -33 -14 78 -40 78 Z
    }
    }
    %ask 12 18
    s 3.2 #1A8A8A|#5CD6CC M 2.4 5.6 C 2.4 0 9.8 .4 9.6 5.4 C 9.4 8.6 6 8.4 6 12
    f #1A8A8A|#5CD6CC O 6 15.8 1.9
    %roost 26 27
    s 1.3 #3A1C66|#8E6BD6 M 11 0 L 11.6 6 M 15 0 L 14.4 6
    f #3A1C66|#8E6BD6 M 12 4 C 8 1 2.6 3 1 9 -.4 14.6 .6 19.4 3.4 24.6 3.8 21.6 5 20 7 19.4 7.2 16.8 8.6 15 10.6 14.4 Z M 14 4 C 18 1 23.4 3 25 9 26.4 14.6 25.4 19.4 22.6 24.6 22.2 21.6 21 20 19 19.4 18.8 16.8 17.4 15 15.4 14.4 Z
    s .8 #FFFFFF:30 M 10.6 5 Q 5 9 3.6 21 M 15.4 5 Q 21 9 22.4 21
    f #7C58B4|#C9B2F6 E 13 10.4 4.2 7 M 8.4 19 L 12.4 22.6 8.2 27 Z M 17.6 19 L 17.8 27 13.6 22.6 Z O 13 18.8 5
    f #FFD24E|#3A1C66 O 11 18.8 1.3 O 15 18.8 1.3
    %jack 27 27
    s 1.4 #6B8A3A M 13.5 0 Q 12 4 13.5 8
    { 13.5 17 0 .25
    @pumpkin
    v #3A1204 #641F04 grin
    }
    %spider 14 27
    s .7 #6A5A80:80|#C8B8E8:70 M 7 0 L 7 16
    s 1 #3A1C66|#B69AEC M 1 14 Q 2.6 17 7 19 Q 11.4 17 13 14 M .8 20 Q 3 18.6 7 20 Q 11 18.6 13.2 20 M 1.6 26 Q 2.6 21.6 7 21 Q 11.4 21.6 12.4 26
    f #3A1C66|#B69AEC O 7 20.4 3.4 O 7 16.4 2
    """
}
