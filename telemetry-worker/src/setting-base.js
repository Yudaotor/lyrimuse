// 多选一设置取值(心跳功能快照的 setting_values)的精简存法,见 14 章决策 357。
//
// App 每次把名单里的设置全报一遍;入库时挑一份底表(SETTING_BASES),只存跟它不一样的项,features.setting_base 记底表的号:
//   没写的项     = 跟底表一样
//   值是 null    = 底表里有、这台没报(那一版 App 还没有这个设置)
//   没有 setting_base = 整份照存(没精简过的行,或本来就没几项),没写的项就是没报
// 每一行单独就能还原出 App 报的那份,不靠版本号,也不靠「改没改过默认值」。底表跟 App 的默认值对不上只会多占几个字节,数不会错。
//
// 底表只加不改:存着的行按号回来查它,改一个字旧行就全读错(test/setting-base.test.mjs 按摘要守着)。App 加多选一设置、改默认值时,
// 在末尾加一号({ ...上一号, 设置: "默认值" })并在测试里登记摘要。漏了新设置 node 测试红,默认值跟 App 源码对不上 selftest telemetry 组红。
const BASE_1 = {
  lyricsChineseVariant: "off",
  japaneseReadingStyle: "romaji",
  perWordReadingPosition: "below",
  obsSongCard: "off",
  discordStatusDisplay: "title",
  discordListeningName: "player",
  discordBadge: "lyrimuse",
  discordLine1: "title",
  discordLine2: "artist",
  discordLine3: "album",
  overlayDuetAlignmentOverride: "automatic",
  overlayLineOverflow: "wrap",
  overlayNextLineArrangement: "below",
  touchBarLyricsColorMode: "cover",
  touchBarSecondaryLine: "nextLine",
  touchBarSecondaryFallback: "nextLine",
  touchBarArtworkSide: "leading",
  touchBarControlsSide: "leading",
  touchBarLyricsAlignment: "automatic",
  menuBarLyricsAlignment: "leading",
  menuBarLyricsWidthMode: "adaptive",
  menuBarLyricsIconPosition: "leading",
  menuBarLyricsPlacement: "statusItem",
  menuBarLyricsFontWeight: "regular",
  menuBarSecondaryLine: "nextLine",
  menuBarSecondaryFallback: "nextLine",
  menuBarIconStyle: "classic",
  menuBarIconShowsArtwork: "false",
  menuBarIconSize: "standard",
  menuBarLyricsContent: "lyrics",
  textStrokeWidth: "standard",
  notchProgressLineStyle: "ears",
  overlayPlacementMode: "free",
  appearanceMode: "system",
  notchCardStyle: "coverArt",
  notchExpandedCardStyle: "inherit",
  lyricsWindowBackgroundMode: "artwork",
  lyricsWindowFontWeight: "bold",
  lyricsWindowKaraokeFill: "text",
  lyricsWindowLyricsAlignment: "automatic",
  lyricsWindowRomanizationFontWeight: "inherit",
  lyricsWindowTranslationFontWeight: "inherit",
  lyricsWindowMiniBackgroundMode: "artwork",
  lyricsWindowMiniGradientDirection: "vertical",
  lyricsWindowMiniLineOverflow: "wrap",
  lyricsWindowMiniLyricsLayout: "compact",
  lyricsWindowMiniFontWeight: "bold",
  lyricsWindowMiniKaraokeFill: "text",
  lyricsWindowTextColorMode: "auto",
  lyricsWindowMiniTextColorMode: "auto",
  lyricsWindowGlassIntensity: "regular",
  lyricsWindowMiniGlassIntensity: "regular",
  lyricsWindowGradientDirection: "vertical",
  notchEqualizerEar: "right",
  notchExpandedLyricListLines: "5",
  notchLyricRowArtworkPosition: "right",
  notchLyricsAlignment: "automatic",
  notchLyricsColor: "accent",
  notchSecondaryLine: "nextLine",
  notchSecondaryFallback: "nextLine",
  notchFontWeight: "semibold",
  notchLeftEar: "artwork",
  notchRightEar: "none",
  notchEarLyricsAlignment: "inner",
  overlayFontWeight: "semibold",
  overlayGlassIntensity: "regular",
  lyricsSweepGapSecs: "5",
  lastfmMatchMode: "smart",
  lastfmScrobblePoint: "50",
  weeklyDigestSource: "inherit",
  dailyDigestSource: "inherit",
  monthlyDigestSource: "inherit",
  yearlyDigestSource: "inherit",
  lyricsTranslationLanguage: "auto",
  networkProxy: "auto",
};
const BASE_2 = { ...BASE_1, lyricsTranslationService: "off", listenBrainzScrobblePoint: "50", listenBrainzWriteMode: "smart" };
export const SETTING_BASES = {
  1: BASE_1,
  2: BASE_2,
  3: { ...BASE_2, notchFontSize: "13", notchContentWidth: "252", notchExpandedContentWidth: "482" },
};

// 按各份底表算出要存的样子,取最短的,同长取号大的;都不比整份照存短时不带 setting_base。返回 { setting_values, setting_base? }。
export function packSettingValues(values) {
  let best = { setting_values: values }, size = JSON.stringify(best).length;
  for (const [id, base] of Object.entries(SETTING_BASES)) {
    const diff = {};
    for (const [k, v] of Object.entries(values)) if (base[k] !== v) diff[k] = v;
    for (const k of Object.keys(base)) if (!Object.hasOwn(values, k)) diff[k] = null;
    const packed = { setting_values: diff, setting_base: Number(id) };
    const n = JSON.stringify(packed).length;
    if (n < size || (n === size && best.setting_base)) { best = packed; size = n; }
  }
  return best;
}

// features 还原成 App 报的那份取值;没报这一项(旧版 App)为 null。
export function unpackSettingValues(features) {
  const stored = features.setting_values;
  if (!stored || typeof stored !== "object") return null;
  const out = { ...SETTING_BASES[features.setting_base], ...stored };
  for (const k of Object.keys(out)) if (out[k] === null) delete out[k];
  return out;
}

// 各设置各取值的台数。list 是各台的 features,choices 是 { 设置: [取值…] }。每台只走它存下的那几项,底表里没被改写的按
// 「用这份底表的台数 − 改写了这一项的台数」一次补上;别逐台还原再数,几千台 × 几十项,一次请求还要算好几份。
// 菜单栏图标开着专辑封面的记到 artwork 下,不算进它的样式。
export function countSettingValues(list, choices, artwork) {
  const counts = new Map(Object.entries(choices).map(([setting, values]) =>
    [setting, new Map((setting === "menuBarIconStyle" ? [...values, artwork] : values).map((v) => [v, 0]))]));
  const add = (setting, value, n) => {
    const c = counts.get(setting);
    if (c && c.has(value)) c.set(value, c.get(value) + n);
  };
  const usedBases = new Map();
  let reports = 0;
  for (const f of list) {
    const sv = f.setting_values;
    if (!sv || typeof sv !== "object") continue;
    reports += 1;
    const base = SETTING_BASES[f.setting_base];
    let used;
    if (base) {
      used = usedBases.get(base);
      if (!used) usedBases.set(base, (used = { n: 0, changed: new Map() }));
      used.n += 1;
    }
    for (const k in sv) {
      add(k, sv[k], 1);
      if (used) used.changed.set(k, (used.changed.get(k) || 0) + 1);
    }
    const value = (k) => (k in sv ? sv[k] : base && base[k]);
    if (value("menuBarIconShowsArtwork") === "true") {
      add("menuBarIconStyle", value("menuBarIconStyle"), -1);
      add("menuBarIconStyle", artwork, 1);
    }
  }
  for (const [base, { n, changed }] of usedBases) {
    for (const k in base) add(k, base[k], n - (changed.get(k) || 0));
  }
  return { reports, counts };
}
