import Foundation
import LyrimuseCore

private typealias SFCTrackSeed = (disc: Int, track: Int, title: String, durationMs: Int64)

private func sfcFingerprint(
    artist: String = "Artist",
    album: String = "Evidence Album",
    title: String = "Unrelated",
    durationMs: Int64 = 300_000
) -> SingleFileAlbumFingerprint {
    SingleFileAlbumFingerprint(
        player: "TestPlayer",
        bundleIdentifier: "com.example.test",
        title: title,
        artist: artist,
        album: album,
        durationMs: durationMs,
        localFile: "/tmp/album.flac"
    )
}

private func sfcCandidate(
    artist: String = "Artist",
    album: String = "Evidence Album",
    tracks: [SFCTrackSeed]
) -> SingleFileAlbumCandidate {
    SingleFileAlbumCandidate(
        artist: artist,
        album: album,
        tracks: tracks.map {
            SingleFileAlbumCandidateTrack(
                disc: $0.disc,
                track: $0.track,
                title: $0.title,
                durationMs: $0.durationMs
            )
        }
    )
}

private func sfcTrack(
    disc: Int = 1,
    track: Int,
    title: String,
    durationMs: Int64,
    startMs: Int64,
    endMs: Int64
) -> SingleFileAlbumTrack {
    SingleFileAlbumTrack(
        disc: disc,
        track: track,
        title: title,
        durationMs: durationMs,
        startMs: startMs,
        endMs: endMs
    )
}

private func sfcPlan(
    artist: String = "Artist",
    album: String = "Evidence Album",
    selectedDisc: Int? = 1,
    tracks: [SingleFileAlbumTrack],
    totalDurationMs: Int64,
    source: SingleFileAlbumSource = .appleCatalog
) -> SingleFileAlbumPlan {
    SingleFileAlbumPlan(
        artist: artist,
        album: album,
        selectedDisc: selectedDisc,
        tracks: tracks,
        totalDurationMs: totalDurationMs,
        source: source
    )
}

private func sfcAcceptedPlan(_ outcome: SingleFileAlbumValidationOutcome) -> SingleFileAlbumPlan? {
    guard case .accepted(let plan) = outcome else { return nil }
    return plan
}

private func sfcIsRejected(_ outcome: SingleFileAlbumValidationOutcome) -> Bool {
    if case .rejected = outcome { return true }
    return false
}

@MainActor
func runSingleFileAlbumCoreTests() {
    print("\n== 单文件专辑 core：严格校验与时间轴 ==")

    let baseSeeds: [SFCTrackSeed] = [
        (disc: 1, track: 1, title: "One", durationMs: 100_000),
        (disc: 1, track: 2, title: "Two", durationMs: 200_000),
    ]
    let baseCandidate = sfcCandidate(tracks: baseSeeds)
    let baseTracks = [
        sfcTrack(track: 1, title: "One", durationMs: 100_000, startMs: 0, endMs: 100_000),
        sfcTrack(track: 2, title: "Two", durationMs: 200_000, startMs: 100_000, endMs: 300_000),
    ]
    let basePlan = sfcPlan(tracks: baseTracks, totalDurationMs: 300_000)
    let baseFingerprint = sfcFingerprint()

    // ---- 候选选择：标题 / 专辑证据与拒绝条件 ----
    do {
        let titleEvidence = SingleFileAlbumValidator.select(
            fingerprint: sfcFingerprint(album: "Unknown Album", title: "Two"),
            candidates: [baseCandidate],
            source: .appleCatalog
        )
        expectEqual(
            sfcAcceptedPlan(titleEvidence),
            basePlan,
            "校验: 当前标题直接命中候选曲目时接受"
        )

        let albumEvidence = SingleFileAlbumValidator.select(
            fingerprint: sfcFingerprint(album: "Evidence Album", title: "完全不同的标题"),
            candidates: [baseCandidate],
            source: .appleCatalog
        )
        expectEqual(
            sfcAcceptedPlan(albumEvidence),
            basePlan,
            "校验: 当前有效专辑名直接命中时接受"
        )

        let duplicateTitles = sfcCandidate(tracks: [
            (disc: 1, track: 1, title: "Interlude", durationMs: 120_000),
            (disc: 1, track: 2, title: "Interlude", durationMs: 180_000),
        ])
        let duplicatePlan = sfcPlan(
            tracks: [
                sfcTrack(track: 1, title: "Interlude", durationMs: 120_000, startMs: 0, endMs: 120_000),
                sfcTrack(track: 2, title: "Interlude", durationMs: 180_000, startMs: 120_000, endMs: 300_000),
            ],
            totalDurationMs: 300_000
        )
        expectEqual(
            sfcAcceptedPlan(SingleFileAlbumValidator.select(
                fingerprint: sfcFingerprint(album: "Evidence Album", title: "Interlude"),
                candidates: [duplicateTitles],
                source: .appleCatalog
            )),
            duplicatePlan,
            "校验: 合法的同名曲目 / 间奏不被当成重复曲目拒绝"
        )
    }

    do {
        let tooShort = sfcCandidate(tracks: [
            (disc: 1, track: 1, title: "Only", durationMs: 300_000),
        ])
        expectEqual(
            sfcIsRejected(SingleFileAlbumValidator.select(
                fingerprint: baseFingerprint,
                candidates: [tooShort],
                source: .appleCatalog
            )),
            true,
            "校验: 少于两首曲目拒绝"
        )
        expectEqual(
            sfcIsRejected(SingleFileAlbumValidator.select(
                fingerprint: baseFingerprint,
                candidates: [],
                source: .appleCatalog
            )),
            true,
            "校验: 空候选集合拒绝"
        )
        expectEqual(
            sfcIsRejected(SingleFileAlbumValidator.select(
                fingerprint: sfcFingerprint(durationMs: 0),
                candidates: [baseCandidate],
                source: .appleCatalog
            )),
            true,
            "校验: 父文件零时长拒绝"
        )
        expectEqual(
            sfcIsRejected(SingleFileAlbumValidator.select(
                fingerprint: sfcFingerprint(durationMs: -1),
                candidates: [baseCandidate],
                source: .appleCatalog
            )),
            true,
            "校验: 父文件负时长拒绝"
        )
        expectEqual(
            sfcIsRejected(SingleFileAlbumValidator.select(
                fingerprint: sfcFingerprint(artist: "Other Artist"),
                candidates: [baseCandidate],
                source: .appleCatalog
            )),
            true,
            "校验: 歌手不一致拒绝"
        )
        expectEqual(
            sfcIsRejected(SingleFileAlbumValidator.select(
                fingerprint: sfcFingerprint(album: "Unknown Album", title: "Not A Track"),
                candidates: [baseCandidate],
                source: .appleCatalog
            )),
            true,
            "校验: 标题与专辑均无直接证据时拒绝"
        )
    }

    // ---- 候选结构：时长、编号与溢出 ----
    do {
        let invalidStructures: [(String, SingleFileAlbumCandidate)] = [
            ("零时长", sfcCandidate(tracks: [
                (disc: 1, track: 1, title: "One", durationMs: 0),
                (disc: 1, track: 2, title: "Two", durationMs: 300_000),
            ])),
            ("负时长", sfcCandidate(tracks: [
                (disc: 1, track: 1, title: "One", durationMs: -1),
                (disc: 1, track: 2, title: "Two", durationMs: 300_001),
            ])),
            ("总时长溢出", sfcCandidate(tracks: [
                (disc: 1, track: 1, title: "One", durationMs: Int64.max),
                (disc: 1, track: 2, title: "Two", durationMs: 1),
            ])),
            ("空白歌手", sfcCandidate(artist: "  ", tracks: baseSeeds)),
            ("空白专辑", sfcCandidate(album: "  ", tracks: baseSeeds)),
            ("空白曲名", sfcCandidate(tracks: [
                (disc: 1, track: 1, title: "  ", durationMs: 100_000),
                (disc: 1, track: 2, title: "Two", durationMs: 200_000),
            ])),
            ("曲号不从 1 开始", sfcCandidate(tracks: [
                (disc: 1, track: 2, title: "One", durationMs: 100_000),
                (disc: 1, track: 3, title: "Two", durationMs: 200_000),
            ])),
            ("曲号有空洞", sfcCandidate(tracks: [
                (disc: 1, track: 1, title: "One", durationMs: 100_000),
                (disc: 1, track: 3, title: "Two", durationMs: 200_000),
            ])),
            ("曲号重复", sfcCandidate(tracks: [
                (disc: 1, track: 1, title: "One", durationMs: 100_000),
                (disc: 1, track: 1, title: "Two", durationMs: 200_000),
            ])),
            ("曲号为零", sfcCandidate(tracks: [
                (disc: 1, track: 0, title: "One", durationMs: 100_000),
                (disc: 1, track: 1, title: "Two", durationMs: 200_000),
            ])),
            ("碟号为零", sfcCandidate(tracks: [
                (disc: 0, track: 1, title: "One", durationMs: 100_000),
                (disc: 0, track: 2, title: "Two", durationMs: 200_000),
            ])),
            ("碟号跳号", sfcCandidate(tracks: [
                (disc: 1, track: 1, title: "One", durationMs: 100_000),
                (disc: 3, track: 1, title: "Two", durationMs: 200_000),
            ])),
            ("碟号倒序", sfcCandidate(tracks: [
                (disc: 2, track: 1, title: "One", durationMs: 100_000),
                (disc: 1, track: 1, title: "Two", durationMs: 200_000),
            ])),
            ("碟号回退", sfcCandidate(tracks: [
                (disc: 1, track: 1, title: "One", durationMs: 100_000),
                (disc: 2, track: 1, title: "Two", durationMs: 100_000),
                (disc: 1, track: 2, title: "Three", durationMs: 100_000),
            ])),
            ("第二碟曲号不从 1 开始", sfcCandidate(tracks: [
                (disc: 1, track: 1, title: "One", durationMs: 100_000),
                (disc: 1, track: 2, title: "Two", durationMs: 100_000),
                (disc: 2, track: 2, title: "Three", durationMs: 100_000),
            ])),
        ]
        for (label, candidate) in invalidStructures {
            expectEqual(
                sfcIsRejected(SingleFileAlbumValidator.select(
                    fingerprint: baseFingerprint,
                    candidates: [candidate],
                    source: .appleCatalog
                )),
                true,
                "结构: \(label)拒绝"
            )
        }
    }

    // ---- 候选歧义与同 plan 去重 ----
    do {
        let first = sfcCandidate(album: "Shared", tracks: [
            (disc: 1, track: 1, title: "One", durationMs: 100_000),
            (disc: 1, track: 2, title: "Two", durationMs: 200_000),
        ])
        let second = sfcCandidate(album: "Shared", tracks: [
            (disc: 1, track: 1, title: "Three", durationMs: 150_000),
            (disc: 1, track: 2, title: "Four", durationMs: 150_000),
        ])
        let sharedFingerprint = sfcFingerprint(album: "Shared")
        expectEqual(
            sfcIsRejected(SingleFileAlbumValidator.select(
                fingerprint: sharedFingerprint,
                candidates: [first, second],
                source: .appleCatalog
            )),
            true,
            "校验: 两个不同的匹配候选判为歧义"
        )

        var mirror = first
        mirror.identifier = "mirror"
        let expected = sfcPlan(
            album: "Shared",
            tracks: [
                sfcTrack(track: 1, title: "One", durationMs: 100_000, startMs: 0, endMs: 100_000),
                sfcTrack(track: 2, title: "Two", durationMs: 200_000, startMs: 100_000, endMs: 300_000),
            ],
            totalDurationMs: 300_000
        )
        expectEqual(
            sfcAcceptedPlan(SingleFileAlbumValidator.select(
                fingerprint: sharedFingerprint,
                candidates: [first, mirror],
                source: .appleCatalog
            )),
            expected,
            "校验: 标识符不同但 plan 完全相同的候选去重后接受"
        )
    }

    // ---- 时长容差边界 ----
    do {
        let atLimit = sfcCandidate(album: "Tolerance", tracks: [
            (disc: 1, track: 1, title: "One", durationMs: 500_000),
            (disc: 1, track: 2, title: "Two", durationMs: 502_500),
        ])
        let atLimitPlan = sfcPlan(
            album: "Tolerance",
            tracks: [
                sfcTrack(track: 1, title: "One", durationMs: 500_000, startMs: 0, endMs: 500_000),
                sfcTrack(track: 2, title: "Two", durationMs: 502_500, startMs: 500_000, endMs: 1_002_500),
            ],
            totalDurationMs: 1_002_500
        )
        expectEqual(
            sfcAcceptedPlan(SingleFileAlbumValidator.select(
                fingerprint: sfcFingerprint(album: "Tolerance", durationMs: 1_000_000),
                candidates: [atLimit],
                source: .appleCatalog
            )),
            atLimitPlan,
            "容差: 1000000ms 的 2500ms 上边界接受"
        )

        let overLimit = sfcCandidate(album: "Tolerance", tracks: [
            (disc: 1, track: 1, title: "One", durationMs: 500_000),
            (disc: 1, track: 2, title: "Two", durationMs: 502_501),
        ])
        expectEqual(
            sfcIsRejected(SingleFileAlbumValidator.select(
                fingerprint: sfcFingerprint(album: "Tolerance", durationMs: 1_000_000),
                candidates: [overLimit],
                source: .appleCatalog
            )),
            true,
            "容差: 超过 2500ms 上边界 1ms 即拒绝"
        )

        let minimumLimit = sfcCandidate(tracks: [
            (disc: 1, track: 1, title: "One", durationMs: 50_000),
            (disc: 1, track: 2, title: "Two", durationMs: 52_000),
        ])
        expectEqual(
            sfcAcceptedPlan(SingleFileAlbumValidator.select(
                fingerprint: sfcFingerprint(durationMs: 100_000),
                candidates: [minimumLimit],
                source: .appleCatalog
            ))?.totalDurationMs,
            102_000,
            "容差: 短文件至少保留 2000ms 容差"
        )
        let minimumOver = sfcCandidate(tracks: [
            (disc: 1, track: 1, title: "One", durationMs: 50_000),
            (disc: 1, track: 2, title: "Two", durationMs: 52_001),
        ])
        expectEqual(
            sfcIsRejected(SingleFileAlbumValidator.select(
                fingerprint: sfcFingerprint(durationMs: 100_000),
                candidates: [minimumOver],
                source: .appleCatalog
            )),
            true,
            "容差: 短文件超过 2000ms 上边界 1ms 即拒绝"
        )
    }

    // ---- 多碟：整套选择、显式选碟与 roundtrip ----
    do {
        let multiCandidate = sfcCandidate(album: "Multi Album", tracks: [
            (disc: 1, track: 1, title: "D1-1", durationMs: 40_000),
            (disc: 1, track: 2, title: "D1-2", durationMs: 50_000),
            (disc: 2, track: 1, title: "D2-1", durationMs: 60_000),
            (disc: 2, track: 2, title: "D2-2", durationMs: 70_000),
        ])
        let fullPlan = sfcPlan(
            album: "Multi Album",
            selectedDisc: nil,
            tracks: [
                sfcTrack(disc: 1, track: 1, title: "D1-1", durationMs: 40_000, startMs: 0, endMs: 40_000),
                sfcTrack(disc: 1, track: 2, title: "D1-2", durationMs: 50_000, startMs: 40_000, endMs: 90_000),
                sfcTrack(disc: 2, track: 1, title: "D2-1", durationMs: 60_000, startMs: 90_000, endMs: 150_000),
                sfcTrack(disc: 2, track: 2, title: "D2-2", durationMs: 70_000, startMs: 150_000, endMs: 220_000),
            ],
            totalDurationMs: 220_000,
            source: .musicBrainz
        )
        let fullFingerprint = sfcFingerprint(album: "Multi Album", durationMs: 220_000)
        expectEqual(
            sfcAcceptedPlan(SingleFileAlbumValidator.select(
                fingerprint: fullFingerprint,
                candidates: [multiCandidate],
                source: .musicBrainz
            )),
            fullPlan,
            "多碟: 无显式碟号且总时长匹配整张套装时选中全部曲目"
        )
        expectEqual(
            SingleFileAlbumValidator.validate(plan: fullPlan, fingerprint: fullFingerprint),
            true,
            "多碟: selectedDisc=nil 的完整 plan 通过 validate"
        )

        let discTwoPlan = sfcPlan(
            album: "Multi Album",
            selectedDisc: 2,
            tracks: [
                sfcTrack(disc: 2, track: 1, title: "D2-1", durationMs: 60_000, startMs: 0, endMs: 60_000),
                sfcTrack(disc: 2, track: 2, title: "D2-2", durationMs: 70_000, startMs: 60_000, endMs: 130_000),
            ],
            totalDurationMs: 130_000
        )
        let discTwoFingerprint = sfcFingerprint(album: "Multi Album CD2", durationMs: 130_000)
        expectEqual(
            sfcAcceptedPlan(SingleFileAlbumValidator.select(
                fingerprint: discTwoFingerprint,
                candidates: [multiCandidate],
                source: .appleCatalog
            )),
            discTwoPlan,
            "多碟: 专辑名带 CD2 时只选第二碟并重建从零开始的子时间轴"
        )
        expectEqual(
            sfcAcceptedPlan(SingleFileAlbumValidator.select(
                fingerprint: sfcFingerprint(album: "Multi Album (Disc 2)", durationMs: 130_000),
                candidates: [multiCandidate],
                source: .appleCatalog
            )),
            discTwoPlan,
            "多碟: 括号形式的 Disc 2 提示同样可选碟"
        )
        expectEqual(
            sfcAcceptedPlan(SingleFileAlbumValidator.select(
                fingerprint: sfcFingerprint(album: "Unknown Album", title: "D2-1", durationMs: 130_000),
                candidates: [multiCandidate],
                source: .appleCatalog
            )),
            discTwoPlan,
            "多碟: 曲目标题证据与时长可共同定位第二碟"
        )
        expectEqual(
            SingleFileAlbumValidator.validate(plan: discTwoPlan, fingerprint: discTwoFingerprint),
            true,
            "多碟: selectedDisc=2 的单碟 plan 通过 validate roundtrip"
        )
        expectEqual(
            SingleFileAlbumValidator.validate(
                plan: discTwoPlan,
                fingerprint: sfcFingerprint(album: "Multi Album CD1", durationMs: 130_000)
            ),
            false,
            "多碟: 父文件显式指定 CD1 时拒绝 selectedDisc=2 的 plan"
        )
        expectEqual(
            SingleFileAlbumValidator.validate(
                plan: fullPlan,
                fingerprint: sfcFingerprint(album: "Multi Album CD2", durationMs: 220_000)
            ),
            false,
            "多碟: 父文件显式指定 CD2 时拒绝 selectedDisc=nil 的整套 plan"
        )
    }

    // ---- 完整 plan 的畸形时间轴、编号与证据 ----
    do {
        expectEqual(
            SingleFileAlbumValidator.validate(plan: basePlan, fingerprint: baseFingerprint),
            true,
            "plan 校验: 基准 plan 有效"
        )

        var gap = basePlan
        gap.tracks[1].startMs += 1
        gap.tracks[1].durationMs -= 1
        expectEqual(
            SingleFileAlbumValidator.validate(plan: gap, fingerprint: baseFingerprint),
            false,
            "plan 校验: 曲目间有 1ms 空洞拒绝"
        )

        var overlap = basePlan
        overlap.tracks[1].startMs -= 1
        overlap.tracks[1].durationMs += 1
        expectEqual(
            SingleFileAlbumValidator.validate(plan: overlap, fingerprint: baseFingerprint),
            false,
            "plan 校验: 曲目边界重叠 1ms 拒绝"
        )

        var wrongEnd = basePlan
        wrongEnd.tracks[0].endMs -= 1
        expectEqual(
            SingleFileAlbumValidator.validate(plan: wrongEnd, fingerprint: baseFingerprint),
            false,
            "plan 校验: 曲目 endMs 与 startMs + durationMs 不一致拒绝"
        )

        var wrongDuration = basePlan
        wrongDuration.tracks[0].durationMs -= 1
        expectEqual(
            SingleFileAlbumValidator.validate(plan: wrongDuration, fingerprint: baseFingerprint),
            false,
            "plan 校验: 曲目 durationMs 与区间长度不一致拒绝"
        )

        var wrongTotal = basePlan
        wrongTotal.totalDurationMs += 1
        expectEqual(
            SingleFileAlbumValidator.validate(plan: wrongTotal, fingerprint: baseFingerprint),
            false,
            "plan 校验: totalDurationMs 与末尾 endMs 不一致拒绝"
        )

        var blankTitle = basePlan
        blankTitle.tracks[1].title = "  "
        expectEqual(
            SingleFileAlbumValidator.validate(plan: blankTitle, fingerprint: baseFingerprint),
            false,
            "plan 校验: 空白曲名拒绝"
        )

        var blankArtist = basePlan
        blankArtist.artist = "  "
        expectEqual(
            SingleFileAlbumValidator.validate(plan: blankArtist, fingerprint: baseFingerprint),
            false,
            "plan 校验: 空白歌手拒绝"
        )

        var blankAlbum = basePlan
        blankAlbum.album = "  "
        expectEqual(
            SingleFileAlbumValidator.validate(plan: blankAlbum, fingerprint: baseFingerprint),
            false,
            "plan 校验: 空白专辑拒绝"
        )

        var tooFew = basePlan
        tooFew.tracks = [baseTracks[0]]
        tooFew.totalDurationMs = 100_000
        expectEqual(
            SingleFileAlbumValidator.validate(
                plan: tooFew,
                fingerprint: sfcFingerprint(durationMs: 100_000)
            ),
            false,
            "plan 校验: 少于两首曲目拒绝"
        )

        var zeroDuration = basePlan
        zeroDuration.tracks[0].durationMs = 0
        zeroDuration.tracks[0].endMs = 0
        expectEqual(
            SingleFileAlbumValidator.validate(plan: zeroDuration, fingerprint: baseFingerprint),
            false,
            "plan 校验: 零时长曲目拒绝"
        )

        expectEqual(
            SingleFileAlbumValidator.validate(
                plan: basePlan,
                fingerprint: sfcFingerprint(artist: "Other Artist")
            ),
            false,
            "plan 校验: 歌手证据不一致拒绝"
        )
        expectEqual(
            SingleFileAlbumValidator.validate(
                plan: basePlan,
                fingerprint: sfcFingerprint(album: "Different Album", title: "Different Title")
            ),
            false,
            "plan 校验: 标题与专辑均无直接证据拒绝"
        )
        expectEqual(
            SingleFileAlbumValidator.validate(
                plan: basePlan,
                fingerprint: sfcFingerprint(durationMs: 302_501)
            ),
            false,
            "plan 校验: 父文件时长超出容差拒绝"
        )

        var wrongSelectedDisc = basePlan
        wrongSelectedDisc.selectedDisc = 2
        expectEqual(
            SingleFileAlbumValidator.validate(plan: wrongSelectedDisc, fingerprint: baseFingerprint),
            false,
            "plan 校验: selectedDisc 与曲目碟号不一致拒绝"
        )

        var zeroSelectedDisc = basePlan
        zeroSelectedDisc.selectedDisc = 0
        expectEqual(
            SingleFileAlbumValidator.validate(plan: zeroSelectedDisc, fingerprint: baseFingerprint),
            false,
            "plan 校验: selectedDisc=0 拒绝"
        )

        var badTrackNumber = basePlan
        badTrackNumber.tracks[1].track = 3
        expectEqual(
            SingleFileAlbumValidator.validate(plan: badTrackNumber, fingerprint: baseFingerprint),
            false,
            "plan 校验: 曲号跳号拒绝"
        )

        let missingDiscOne = sfcPlan(
            selectedDisc: nil,
            tracks: [
                sfcTrack(disc: 2, track: 1, title: "One", durationMs: 100_000, startMs: 0, endMs: 100_000),
                sfcTrack(disc: 2, track: 2, title: "Two", durationMs: 200_000, startMs: 100_000, endMs: 300_000),
            ],
            totalDurationMs: 300_000
        )
        expectEqual(
            SingleFileAlbumValidator.validate(plan: missingDiscOne, fingerprint: baseFingerprint),
            false,
            "plan 校验: selectedDisc=nil 时碟号必须从第一碟开始"
        )

        let overflowing = sfcPlan(
            tracks: [
                sfcTrack(track: 1, title: "Huge", durationMs: Int64.max, startMs: 0, endMs: Int64.max),
                sfcTrack(track: 2, title: "One", durationMs: 1, startMs: Int64.max, endMs: Int64.max),
            ],
            totalDurationMs: Int64.max
        )
        expectEqual(
            SingleFileAlbumValidator.validate(
                plan: overflowing,
                fingerprint: sfcFingerprint(durationMs: Int64.max)
            ),
            false,
            "plan 校验: 时间轴 endMs 累加溢出拒绝"
        )
    }

    // ---- 时间轴定位与父 / 子时间换算 ----
    do {
        let tracks = [
            sfcTrack(track: 1, title: "One", durationMs: 100_000, startMs: 0, endMs: 100_000),
            sfcTrack(track: 2, title: "Two", durationMs: 150_000, startMs: 100_000, endMs: 250_000),
            sfcTrack(track: 3, title: "Three", durationMs: 50_000, startMs: 250_000, endMs: 300_000),
        ]
        let plan = sfcPlan(tracks: tracks, totalDurationMs: 300_000)
        let timeline = SingleFileAlbumTimeline(plan: plan)

        expectEqual(
            timeline.locate(parentMs: -1),
            .some(SingleFileAlbumPosition(trackIndex: 0, track: tracks[0], parentMs: 0, childMs: 0)),
            "时间轴: 负位置夹到开头第一首"
        )
        expectEqual(
            timeline.locate(parentMs: 0),
            .some(SingleFileAlbumPosition(trackIndex: 0, track: tracks[0], parentMs: 0, childMs: 0)),
            "时间轴: 零位置落在第一首起点"
        )
        expectEqual(
            timeline.locate(parentMs: 42_345),
            .some(SingleFileAlbumPosition(trackIndex: 0, track: tracks[0], parentMs: 42_345, childMs: 42_345)),
            "时间轴: 曲目内部位置换算为子曲目偏移"
        )
        expectEqual(
            timeline.locate(parentMs: 100_000),
            .some(SingleFileAlbumPosition(trackIndex: 1, track: tracks[1], parentMs: 100_000, childMs: 0)),
            "时间轴: 精确曲目边界归属下一首半开区间"
        )
        expectEqual(
            timeline.locate(parentMs: 249_999),
            .some(SingleFileAlbumPosition(trackIndex: 1, track: tracks[1], parentMs: 249_999, childMs: 149_999)),
            "时间轴: 边界前 1ms 仍属当前曲目"
        )
        expectEqual(
            timeline.locate(parentMs: 250_000),
            .some(SingleFileAlbumPosition(trackIndex: 2, track: tracks[2], parentMs: 250_000, childMs: 0)),
            "时间轴: 第二个精确边界同样归属下一首"
        )
        expectEqual(
            timeline.locate(parentMs: 300_000),
            .some(SingleFileAlbumPosition(trackIndex: 2, track: tracks[2], parentMs: 300_000, childMs: 50_000)),
            "时间轴: 恰好总时长停在最后一首的曲末而非越界"
        )
        expectEqual(
            timeline.locate(parentMs: 500_000),
            .some(SingleFileAlbumPosition(trackIndex: 2, track: tracks[2], parentMs: 300_000, childMs: 50_000)),
            "时间轴: 超过总时长夹到最后一首曲末"
        )

        expectEqual(timeline.track(at: -1), nil, "时间轴: 负下标无曲目")
        expectEqual(timeline.track(at: 0), tracks[0], "时间轴: 首曲下标可读")
        expectEqual(timeline.track(at: 2), tracks[2], "时间轴: 末曲下标可读")
        expectEqual(timeline.track(at: 3), nil, "时间轴: 越界下标无曲目")

        expectEqual(timeline.parentMs(forTrackIndex: 0, childMs: -1), .some(0), "时间轴: 负子偏移夹到首曲起点")
        expectEqual(timeline.parentMs(forTrackIndex: 0, childMs: 42_000), .some(42_000), "时间轴: 首曲子偏移直接加到 0")
        expectEqual(timeline.parentMs(forTrackIndex: 0, childMs: 100_001), .some(100_000), "时间轴: 子偏移夹到首曲时长")
        expectEqual(timeline.parentMs(forTrackIndex: 1, childMs: -1), .some(100_000), "时间轴: 中间曲负子偏移夹到其起点")
        expectEqual(timeline.parentMs(forTrackIndex: 1, childMs: 50_000), .some(150_000), "时间轴: 中间曲子偏移加曲首")
        expectEqual(timeline.parentMs(forTrackIndex: 1, childMs: 999_999), .some(250_000), "时间轴: 中间曲子偏移夹到其终点")
        expectEqual(timeline.parentMs(forTrackIndex: 2, childMs: 50_000), .some(300_000), "时间轴: 末曲子偏移可到总时长")
        expectEqual(timeline.parentMs(forTrackIndex: -1, childMs: 0), nil, "时间轴: 负曲目下标拒绝反查")
        expectEqual(timeline.parentMs(forTrackIndex: 3, childMs: 0), nil, "时间轴: 越界曲目下标拒绝反查")

        let overflowTrack = sfcTrack(
            track: 1,
            title: "Huge",
            durationMs: 1,
            startMs: Int64.max,
            endMs: Int64.max
        )
        let overflowTimeline = SingleFileAlbumTimeline(plan: sfcPlan(
            tracks: [overflowTrack],
            totalDurationMs: Int64.max
        ))
        expectEqual(
            overflowTimeline.parentMs(forTrackIndex: 0, childMs: 1),
            nil,
            "时间轴: 父时间戳加法溢出时返回 nil"
        )

        let emptyTimeline = SingleFileAlbumTimeline(plan: sfcPlan(tracks: [], totalDurationMs: 0))
        expectEqual(emptyTimeline.locate(parentMs: 0), nil, "时间轴: 空 plan 无法定位")
        expectEqual(emptyTimeline.parentMs(forTrackIndex: 0, childMs: 0), nil, "时间轴: 空 plan 无法反查")
        expectEqual(emptyTimeline.control(.previous, parentMs: 0), .nativePrevious, "时间轴: 空 plan 上一首交给原生")
        expectEqual(emptyTimeline.control(.next, parentMs: 0), .nativeNext, "时间轴: 空 plan 下一首交给原生")
    }

    // ---- 上一首 / 下一首控制边界 ----
    do {
        let tracks = [
            sfcTrack(track: 1, title: "One", durationMs: 100_000, startMs: 0, endMs: 100_000),
            sfcTrack(track: 2, title: "Two", durationMs: 150_000, startMs: 100_000, endMs: 250_000),
            sfcTrack(track: 3, title: "Three", durationMs: 50_000, startMs: 250_000, endMs: 300_000),
        ]
        let timeline = SingleFileAlbumTimeline(plan: sfcPlan(tracks: tracks, totalDurationMs: 300_000))

        expectEqual(
            timeline.control(.previous, parentMs: -1),
            .nativePrevious,
            "控制: 首曲起点之前上一首交给原生"
        )
        expectEqual(
            timeline.control(.previous, parentMs: 2_999),
            .nativePrevious,
            "控制: 首曲 3000ms 之前上一首交给原生"
        )
        expectEqual(
            timeline.control(.previous, parentMs: 3_000),
            .seek(parentMs: 0),
            "控制: 首曲恰好 3000ms 时上一首回到文件开头"
        )
        expectEqual(
            timeline.control(.previous, parentMs: 100_000),
            .seek(parentMs: 0),
            "控制: 后续曲起始 3000ms 内上一首跳到前一首"
        )
        expectEqual(
            timeline.control(.previous, parentMs: 102_999),
            .seek(parentMs: 0),
            "控制: 后续曲 2999ms 时上一首仍跳前一首"
        )
        expectEqual(
            timeline.control(.previous, parentMs: 103_000),
            .seek(parentMs: 100_000),
            "控制: 后续曲恰好 3000ms 时上一首重播当前曲"
        )
        expectEqual(
            timeline.control(.previous, parentMs: 250_000),
            .seek(parentMs: 100_000),
            "控制: 末曲起点上一首跳到第二首"
        )
        expectEqual(
            timeline.control(.previous, parentMs: 253_000),
            .seek(parentMs: 250_000),
            "控制: 末曲 3000ms 后上一首重播末曲"
        )
        expectEqual(
            timeline.control(.previous, parentMs: 500_000),
            .seek(parentMs: 250_000),
            "控制: 超过总时长时上一首重播末曲"
        )

        expectEqual(
            timeline.control(.next, parentMs: -1),
            .seek(parentMs: 100_000),
            "控制: 负位置下一首跳到第二首"
        )
        expectEqual(
            timeline.control(.next, parentMs: 99_999),
            .seek(parentMs: 100_000),
            "控制: 首曲末 1ms 下一首跳到第二首"
        )
        expectEqual(
            timeline.control(.next, parentMs: 100_000),
            .seek(parentMs: 250_000),
            "控制: 精确边界下一首跳到第三首"
        )
        expectEqual(
            timeline.control(.next, parentMs: 249_999),
            .seek(parentMs: 250_000),
            "控制: 第二首末 1ms 下一首跳到第三首"
        )
        expectEqual(
            timeline.control(.next, parentMs: 250_000),
            .nativeNext,
            "控制: 末曲起点下一首交给原生"
        )
        expectEqual(
            timeline.control(.next, parentMs: 300_000),
            .nativeNext,
            "控制: 曲末下一首交给原生"
        )
        expectEqual(
            timeline.control(.next, parentMs: 500_000),
            .nativeNext,
            "控制: 超过总时长下一首交给原生"
        )
    }
    do {
        let sourceURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift")
        let source = (try? String(contentsOf: sourceURL, encoding: .utf8)) ?? ""
        let seek = sourceBody(
            "private func performSeek(toMs targetMs: Int, singleFileAlbumTarget: SingleFileAlbumPosition?) -> SeekResult? {",
            in: source
        )
        expectEqual(
            sourceHas(seek, "if let parent = singleFileAlbumParentSnapshot, singleFileAlbumPlan != nil {\nsingleFileAlbumPendingSeek = nil\napply(parent.withSingleFileAlbumParentElapsed(parentSeconds, capturedAt: now))")
                && sourceHas(seek, "applySentSeek(seconds: seconds, clampedMs: clampedMs, now: now)\nif let parentKey = singleFileAlbumParentKey, let previousParentMs {\nsingleFileAlbumPendingSeek = ("),
            true,
            "控制: 曲内与跨曲跳转都立即同步父位置，再记录防旧读数窗口"
        )
    }
    do {
        let controllerURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local/MusicPlaybackController.swift")
        let controller = (try? String(contentsOf: controllerURL, encoding: .utf8)) ?? ""
        for action in ["next", "previous"] {
            let body = sourceBody("public static func \(action)Track(completion:", in: controller)
            expectEqual(
                sourceHas(body, "let route = LocalPlaybackSource.shared.seekSingleFileAlbumParent(toMs: parentMs)\ncompletion?(route)"),
                true,
                "控制: \(action) 不传 completion 仍执行子曲目跳转"
            )
        }
    }
}
