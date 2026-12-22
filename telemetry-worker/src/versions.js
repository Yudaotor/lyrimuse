// 按点分的数字段比较(1.9.0 < 1.12.0);数字段相同时测试版排在正式版前面(1.16.0-beta.1 < 1.16.0-beta.2 < 1.16.0)。
export function compareVersions(a, b) {
  const [ca, pa] = splitPrerelease(a), [cb, pb] = splitPrerelease(b);
  const core = compareParts(ca, cb);
  if (core || pa === pb) return core;
  if (!pa || !pb) return pa ? -1 : 1;
  return compareParts(pa, pb);
}

function splitPrerelease(v) {
  const i = v.indexOf("-");
  return i < 0 ? [v, ""] : [v.slice(0, i), v.slice(i + 1)];
}

function compareParts(a, b) {
  const pa = a.split(/[.-]/), pb = b.split(/[.-]/);
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const x = pa[i] ?? "", y = pb[i] ?? "";
    const nx = /^\d+$/.test(x) ? Number(x) : NaN, ny = /^\d+$/.test(y) ? Number(y) : NaN;
    if (!Number.isNaN(nx) && !Number.isNaN(ny)) { if (nx !== ny) return nx - ny; continue; }
    if (x !== y) return x < y ? -1 : 1;
  }
  return 0;
}
