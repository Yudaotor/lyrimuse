// 宿主基础件的探针:按 query.title 算一样东西,结果写进 lyrics.plain,由线上的另一头核对。不发任何 host/* 请求。
// 这一组测的是脚本接口(清单的 apiVersion)里宿主自己提供的全局对象和 ctx 成员,不是线上的报文。
const hex = (buf) => Array.from(new Uint8Array(buf)).map((b) => b.toString(16).padStart(2, "0")).join("");
const unhex = (s) => new Uint8Array((s.match(/../g) || []).map((h) => parseInt(h, 16)));
const utf8 = (s) => new TextEncoder().encode(s);
const bytesOf = (text) => Uint8Array.from(atob(text), (c) => c.charCodeAt(0));
const failure = async (f) => {
  try {
    await f();
    return "ok";
  } catch (e) {
    return e.name;
  }
};

// "Paper lanterns in the rain\n" 重复 40 遍(1080 字节)压成的三种格式。
const packed = {
  "gzip": "H4sIAAAAAAAC/wtILEgtUshJzCtJLcorVsjMUyjJSFUoSszM4woYlRqVGpUalcImBQAtvctBOAQAAA==",
  "zlib": "eNoLSCxILVLIScwrSS3KK1bIzFMoyUhVKErMzOMKGJUalRqVGpXCJgUAdVuCyA==",
  "deflate-raw": "C0gsSC1SyEnMK0ktyitWyMxTKMlIVShKzMzjChiVGpUalRqVwiYFAA==",
};

const ttml = '<?xml version="1.0"?><tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body><div>' +
  '<p begin="1.0s" end="5.5s" ttm:agent="v1">Paper &amp; <span>lanterns</span><![CDATA[ <in> ]]>the rain</p><p begin="5.5s"/></div></body></tt>';

const probes = {
  "digest": async () => {
    const lines = [];
    for (const name of ["SHA-1", "SHA-256", "SHA-384", "SHA-512"]) lines.push(hex(await crypto.subtle.digest(name, utf8("abc"))));
    lines.push(await failure(() => crypto.subtle.digest("MD5", utf8("abc"))));
    return lines.join("\n");
  },
  "hmac": async () => {
    const key = await crypto.subtle.importKey("raw", utf8("Jefe"), { name: "HMAC", hash: "SHA-256" }, false, ["sign", "verify"]);
    const data = utf8("what do ya want for nothing?");
    const signature = await crypto.subtle.sign("HMAC", key, data);
    return [
      hex(signature),
      await crypto.subtle.verify("HMAC", key, signature, data),
      await crypto.subtle.verify("HMAC", key, signature, utf8("something else")),
      await failure(() => crypto.subtle.encrypt({ name: "AES-GCM", iv: new Uint8Array(12) }, key, data)),
    ].join("\n");
  },
  "aes": async () => {
    const zeros = new Uint8Array(16);
    const iv = new Uint8Array(12);
    const gcm = await crypto.subtle.importKey("raw", zeros, "AES-GCM", false, ["encrypt", "decrypt"]);
    const sealed = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, gcm, zeros);
    const broken = new Uint8Array(sealed.slice(0));
    broken[0] ^= 1;
    const raw = unhex("2b7e151628aed2a6abf7158809cf4f3c");
    const block = unhex("6bc1bee22e409f96e93d7e117393172a");
    const cbc = await crypto.subtle.importKey("raw", raw, "AES-CBC", false, ["encrypt", "decrypt"]);
    const cbcIV = unhex("000102030405060708090a0b0c0d0e0f");
    const chained = await crypto.subtle.encrypt({ name: "AES-CBC", iv: cbcIV }, cbc, block);
    const ctr = await crypto.subtle.importKey("raw", raw, "AES-CTR", false, ["encrypt", "decrypt"]);
    const counter = unhex("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff");
    return [
      hex(sealed),
      hex(await crypto.subtle.decrypt({ name: "AES-GCM", iv }, gcm, sealed)),
      await failure(() => crypto.subtle.decrypt({ name: "AES-GCM", iv }, gcm, broken)),
      hex(chained),
      hex(await crypto.subtle.decrypt({ name: "AES-CBC", iv: cbcIV }, cbc, chained)),
      hex(await crypto.subtle.encrypt({ name: "AES-CTR", counter, length: 64 }, ctr, block)),
    ].join("\n");
  },
  "random": async () => {
    const bytes = crypto.getRandomValues(new Uint8Array(32));
    const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
    return [
      bytes.some((b) => b !== 0),
      uuid.test(crypto.randomUUID()),
      crypto.randomUUID() !== crypto.randomUUID(),
      await failure(() => crypto.getRandomValues(new Uint8Array(65537))),
      await failure(() => crypto.getRandomValues(new Float32Array(4))),
    ].join("\n");
  },
  "text-decoder": async () => [
    new TextDecoder("gbk").decode(unhex("c4e3bac3")),
    new TextDecoder("gb2312").decode(unhex("d6bda8a6")),
    new TextDecoder("big5").decode(unhex("ba71b5fc")),
    new TextDecoder("utf-16le").decode(unhex("680069003dd800de")),
    new TextDecoder().decode(unhex("e7bab8")),
    new TextDecoder("gbk").decode(unhex("61ff62")).length,
    await failure(() => new TextDecoder("gbk", { fatal: true }).decode(unhex("61ff62"))),
    await failure(() => new TextDecoder("shift_jis")),
  ].join("\n"),
  "inflate": async (ctx) => {
    const lines = [];
    for (const format of ["gzip", "zlib", "deflate-raw"]) {
      const out = await ctx.zlib.inflate(bytesOf(packed[format]), { format });
      lines.push(format + " " + out.length + " " + new TextDecoder().decode(out.subarray(0, 26)));
    }
    lines.push(await failure(() => ctx.zlib.inflate(bytesOf(packed.gzip), { format: "gzip", maxBytes: 1079 })));
    lines.push((await ctx.zlib.inflate(bytesOf(packed.gzip), { format: "gzip", maxBytes: 1080 })).length);
    lines.push(await failure(() => ctx.zlib.inflate(bytesOf(packed.zlib), { format: "gzip" })));
    lines.push(await failure(() => ctx.zlib.inflate(bytesOf(packed.zlib))));
    return lines.join("\n");
  },
  "xml": async (ctx) => {
    const doc = ctx.xml.parse(ttml);
    const root = doc.documentElement;
    const lines = doc.getElementsByTagName("p");
    return [
      root.tagName + " " + root.attributes.map((a) => a.name).join(","),
      doc.getElementsByTagName("*").map((e) => e.tagName).join(","),
      lines[0].textContent,
      lines[0].getAttribute("begin") + " " + lines[0].getAttribute("ttm:agent") + " " + lines[0].getAttribute("missing"),
      lines[0].children.map((e) => e.localName + "=" + e.textContent).join(","),
      lines[1].children.length + " " + JSON.stringify(lines[1].textContent),
    ].join("\n");
  },
  "xml-refused": async (ctx) => {
    const parsing = (text) => failure(() => ctx.xml.parse(text));
    return [
      await parsing("<a><b></a>"),
      await parsing('<!DOCTYPE a [<!ENTITY x "expanded">]><a>&x;</a>'),
      await parsing('<!DOCTYPE a [<!ENTITY x SYSTEM "file:///etc/passwd">]><a>&x;</a>'),
      ctx.xml.parse('<!DOCTYPE a [<!ENTITY x "expanded">]><a>kept</a>').documentElement.textContent,
      await parsing("<a>".repeat(1000) + "</a>".repeat(1000)),
    ].join("\n");
  },
};

module.exports = {
  lyrics: {
    async search(q, ctx) {
      return [{ id: q.title, title: q.title, artist: q.artist, lyrics: { plain: await probes[q.title](ctx) } }];
    },
  },
};
