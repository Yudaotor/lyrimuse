// 宿主在插件脚本之前求值的那一段:装全局(AbortController、TextEncoder、crypto、console、setTimeout …),
// 把 ctx.* 接到宿主给的 native 上。整段是一个函数表达式,宿主拿 native 调它,native 只在这个闭包里,插件脚本摸不到。
// 用到的内建函数在这里先取出来:插件脚本之后怎么改全局对象,这一段都不受影响。
(function (native) {
  "use strict";

  const jsonParse = JSON.parse;
  const jsonStringify = JSON.stringify;
  const isArray = Array.isArray;
  const objectKeys = Object.keys;
  const hasOwn = Object.prototype.hasOwnProperty;
  const freeze = Object.freeze;
  const isView = ArrayBuffer.isView;
  const ByteArray = Uint8Array;

  const CALL_CODES = new Set(["NOT_FOUND", "SKIPPED", "RATE_LIMITED", "UNAVAILABLE", "AUTH_FAILED", "NEEDS_SETUP", "BAD_RESPONSE"]);

  function namedError(name, message) {
    const e = new Error(message);
    e.name = name;
    return e;
  }

  // ---- AbortController / AbortSignal ----

  const signalState = new WeakMap();
  const constructing = {};

  class AbortSignal {
    constructor(token) {
      if (token !== constructing) throw new TypeError("Illegal constructor");
      signalState.set(this, { aborted: false, reason: undefined, listeners: [] });
      this.onabort = null;
    }
    get aborted() { return stateOf(this).aborted; }
    get reason() { return stateOf(this).reason; }
    throwIfAborted() {
      const s = stateOf(this);
      if (s.aborted) throw s.reason;
    }
    // abort 只会发生一次,所以 once 选项有没有都一样,不用记。
    addEventListener(type, listener) {
      if (type !== "abort" || typeof listener !== "function") return;
      const s = stateOf(this);
      if (!s.listeners.includes(listener)) s.listeners.push(listener);
    }
    removeEventListener(type, listener) {
      if (type !== "abort") return;
      const s = stateOf(this);
      s.listeners = s.listeners.filter((l) => l !== listener);
    }
    static abort(reason) {
      const signal = new AbortSignal(constructing);
      fireAbort(signal, reason);
      return signal;
    }
  }

  function stateOf(signal) {
    const s = signalState.get(signal);
    if (!s) throw new TypeError("not an AbortSignal");
    return s;
  }

  function fireAbort(signal, reason) {
    const s = stateOf(signal);
    if (s.aborted) return;
    s.aborted = true;
    s.reason = reason === undefined ? namedError("AbortError", "This operation was aborted") : reason;
    const event = { type: "abort", target: signal };
    const listeners = s.listeners;
    s.listeners = [];
    if (typeof signal.onabort === "function") {
      try { signal.onabort.call(signal, event); } catch (e) { /* 监听器抛的错不影响别的监听器 */ }
    }
    for (const listener of listeners) {
      try { listener.call(signal, event); } catch (e) { /* 同上 */ }
    }
  }

  class AbortController {
    constructor() {
      Object.defineProperty(this, "signal", { value: new AbortSignal(constructing), enumerable: true });
    }
    abort(reason) { fireAbort(this.signal, reason); }
  }

  // ---- 文本与 base64 ----

  function toArrayBuffer(value, what) {
    if (value instanceof ArrayBuffer) return value;
    if (isView(value)) return value.buffer.slice(value.byteOffset, value.byteOffset + value.byteLength);
    throw new TypeError(what + " must be an ArrayBuffer or a typed array");
  }

  // 一段字节(ArrayBuffer 或者任意一种视图)的 Uint8Array 视图,不复制;交给 native 的字节都是这个样子。
  function bytesView(value, what) {
    if (value instanceof ArrayBuffer) return new ByteArray(value);
    if (isView(value)) return new ByteArray(value.buffer, value.byteOffset, value.byteLength);
    throw new TypeError(what + " must be an ArrayBuffer or a typed array");
  }

  // TextDecoder 认的编码和各自的标签(照 WHATWG Encoding 的标签表;别的编码一律 RangeError)。
  const ENCODING_LABELS = new Map();
  for (const [encoding, labels] of [
    ["utf-8", ["utf-8", "utf8", "unicode-1-1-utf-8"]],
    ["utf-16le", ["utf-16le", "utf-16", "ucs-2", "unicode", "csunicode", "iso-10646-ucs-2", "unicodefeff"]],
    ["gbk", ["gbk", "gb2312", "chinese", "csgb2312", "csiso58gb231280", "gb_2312", "gb_2312-80", "iso-ir-58", "x-gbk"]],
    ["big5", ["big5", "big5-hkscs", "cn-big5", "csbig5", "x-x-big5"]],
  ]) {
    for (const label of labels) ENCODING_LABELS.set(label, encoding);
  }

  class TextEncoder {
    get encoding() { return "utf-8"; }
    encode(input) {
      return new Uint8Array(native.utf8Encode(input === undefined ? "" : String(input)));
    }
  }

  class TextDecoder {
    constructor(label, options) {
      const encoding = label === undefined ? "utf-8" : ENCODING_LABELS.get(String(label).trim().toLowerCase());
      if (encoding === undefined) {
        throw new RangeError("TextDecoder: the encoding '" + label + "' is not supported");
      }
      const o = options === null || typeof options !== "object" ? {} : options;
      Object.defineProperties(this, {
        encoding: { value: encoding, enumerable: true },
        fatal: { value: o.fatal === true, enumerable: true },
        ignoreBOM: { value: o.ignoreBOM === true, enumerable: true },
      });
    }
    decode(input, options) {
      if (options !== null && typeof options === "object" && options.stream === true) {
        throw new TypeError("TextDecoder: stream decoding is not supported");
      }
      if (input === undefined) return "";
      const text = this.encoding === "utf-8"
        ? native.utf8Decode(toArrayBuffer(input, "input"), this.fatal, this.ignoreBOM)
        : native.decodeText(this.encoding, bytesView(input, "input"), this.fatal, this.ignoreBOM);
      if (text === null) throw new TypeError("TextDecoder: the input is not valid " + this.encoding);
      return text;
    }
  }

  // ---- Web Crypto(子集):随机数、摘要、HMAC、AES-GCM / CBC / CTR ----
  // 算法名、密钥对象、用途在这里核对,计算在 native 里;native 的函数失败时交回的是错误的名字(字符串)。

  const HASHES = new Map([["sha-1", "SHA-1"], ["sha-256", "SHA-256"], ["sha-384", "SHA-384"], ["sha-512", "SHA-512"]]);
  const KEY_ALGORITHMS = new Map([["hmac", "HMAC"], ["aes-gcm", "AES-GCM"], ["aes-cbc", "AES-CBC"], ["aes-ctr", "AES-CTR"]]);
  const AES_USAGES = ["encrypt", "decrypt", "wrapKey", "unwrapKey"];
  const KEY_USAGES = { "HMAC": ["sign", "verify"], "AES-GCM": AES_USAGES, "AES-CBC": AES_USAGES, "AES-CTR": AES_USAGES };
  const GCM_TAG_LENGTHS = [32, 64, 96, 104, 112, 120, 128];
  const INTEGER_ARRAYS = [Int8Array, Uint8Array, Uint8ClampedArray, Int16Array, Uint16Array, Int32Array, Uint32Array];
  if (typeof BigInt64Array === "function") INTEGER_ARRAYS.push(BigInt64Array, BigUint64Array);
  const CRYPTO_FAILURES = {
    NotSupportedError: "the algorithm or this combination of parameters is not supported",
    OperationError: "the operation failed",
    DataError: "the key data is not valid for this algorithm",
  };

  function algorithmOf(value) {
    if (typeof value === "string") return { name: value.toLowerCase(), params: {} };
    if (value !== null && typeof value === "object" && typeof value.name === "string") return { name: value.name.toLowerCase(), params: value };
    throw new TypeError("the algorithm must be a string or an object with a name");
  }

  function hashName(value) {
    const name = HASHES.get(algorithmOf(value).name);
    if (name === undefined) throw namedError("NotSupportedError", "unsupported digest algorithm");
    return name;
  }

  function keyAlgorithm(value) {
    const algorithm = algorithmOf(value);
    const name = KEY_ALGORITHMS.get(algorithm.name);
    if (name === undefined) throw namedError("NotSupportedError", "unsupported algorithm");
    return { name, params: algorithm.params };
  }

  // native 的计算函数交回字符串就是失败了。
  function computed(result) {
    if (typeof result === "string") throw namedError(result, CRYPTO_FAILURES[result] || "the operation failed");
    return result;
  }

  const keyStates = new WeakMap();

  class CryptoKey {
    constructor(token) {
      if (token !== constructing) throw new TypeError("Illegal constructor");
    }
    get type() { return keyState(this).type; }
    get extractable() { return keyState(this).extractable; }
    get algorithm() { return keyState(this).algorithm; }
    get usages() { return keyState(this).usages.slice(); }
  }

  function keyState(key) {
    const state = key !== null && typeof key === "object" ? keyStates.get(key) : undefined;
    if (state === undefined) throw new TypeError("not a CryptoKey");
    return state;
  }

  function usableKey(key, name, usage) {
    const state = keyState(key);
    if (state.algorithm.name !== name) throw namedError("InvalidAccessError", "the key cannot be used with " + name);
    if (!state.usages.includes(usage)) throw namedError("InvalidAccessError", "the key cannot be used to " + usage);
    return state;
  }

  function aesCrypt(encrypting, algorithm, key, data) {
    const { name, params } = keyAlgorithm(algorithm);
    if (name === "HMAC") throw namedError("NotSupportedError", "HMAC cannot encrypt or decrypt");
    const state = usableKey(key, name, encrypting ? "encrypt" : "decrypt");
    const bytes = bytesView(data, "data");
    if (name === "AES-GCM") {
      const additional = params.additionalData === undefined || params.additionalData === null ? null : bytesView(params.additionalData, "additionalData");
      const tagLength = params.tagLength === undefined ? 128 : Number(params.tagLength);
      if (!GCM_TAG_LENGTHS.includes(tagLength)) throw namedError("OperationError", "AES-GCM: tagLength must be one of " + GCM_TAG_LENGTHS.join(", "));
      return computed(native.aesGcm(encrypting, state.material, bytesView(params.iv, "iv"), additional, tagLength, bytes));
    }
    if (name === "AES-CBC") return computed(native.aesCbc(encrypting, state.material, bytesView(params.iv, "iv"), bytes));
    const length = Number(params.length);
    if (!(length >= 1 && length <= 128) || length !== Math.floor(length)) throw namedError("OperationError", "AES-CTR: length must be an integer from 1 to 128");
    return computed(native.aesCtr(state.material, bytesView(params.counter, "counter"), length, bytes));
  }

  const subtle = freeze({
    async digest(algorithm, data) {
      return computed(native.digest(hashName(algorithm), bytesView(data, "data")));
    },
    async importKey(format, keyData, algorithm, extractable, keyUsages) {
      if (format !== "raw") throw namedError("NotSupportedError", "crypto.subtle.importKey: only the \"raw\" format is supported");
      const { name, params } = keyAlgorithm(algorithm);
      const material = bytesView(keyData, "keyData").slice();
      if (!isArray(keyUsages)) throw new TypeError("crypto.subtle.importKey: keyUsages must be an array");
      const usages = [];
      for (const entry of keyUsages) {
        const usage = String(entry);
        if (!KEY_USAGES[name].includes(usage)) throw new SyntaxError("crypto.subtle.importKey: a " + name + " key cannot be used to " + usage);
        if (!usages.includes(usage)) usages.push(usage);
      }
      if (!usages.length) throw new SyntaxError("crypto.subtle.importKey: keyUsages must not be empty");
      let described;
      if (name === "HMAC") {
        const hash = hashName(params.hash);
        let bits = material.length * 8;
        if (bits === 0) throw namedError("DataError", "crypto.subtle.importKey: the key must not be empty");
        if (params.length !== undefined) {
          const wanted = Number(params.length);
          if (!(wanted > bits - 8 && wanted <= bits) || wanted !== Math.floor(wanted)) throw namedError("DataError", "crypto.subtle.importKey: length does not match the key data");
          if (wanted % 8 !== 0) material[material.length - 1] &= 0xff << (8 - wanted % 8);
          bits = wanted;
        }
        described = freeze({ name, hash: freeze({ name: hash }), length: bits });
      } else {
        if (material.length !== 16 && material.length !== 24 && material.length !== 32) {
          throw namedError("DataError", "crypto.subtle.importKey: an AES key must be 128, 192 or 256 bits");
        }
        described = freeze({ name, length: material.length * 8 });
      }
      const key = new CryptoKey(constructing);
      keyStates.set(key, { type: "secret", extractable: extractable === true, algorithm: described, usages: freeze(usages), material });
      return freeze(key);
    },
    async sign(algorithm, key, data) {
      if (keyAlgorithm(algorithm).name !== "HMAC") throw namedError("NotSupportedError", "crypto.subtle.sign: only HMAC is supported");
      const state = usableKey(key, "HMAC", "sign");
      return computed(native.hmacSign(state.algorithm.hash.name, state.material, bytesView(data, "data")));
    },
    async verify(algorithm, key, signature, data) {
      if (keyAlgorithm(algorithm).name !== "HMAC") throw namedError("NotSupportedError", "crypto.subtle.verify: only HMAC is supported");
      const state = usableKey(key, "HMAC", "verify");
      return computed(native.hmacVerify(state.algorithm.hash.name, state.material, bytesView(signature, "signature"), bytesView(data, "data")));
    },
    async encrypt(algorithm, key, data) {
      return aesCrypt(true, algorithm, key, data);
    },
    async decrypt(algorithm, key, data) {
      return aesCrypt(false, algorithm, key, data);
    },
  });

  const crypto = freeze({
    subtle,
    getRandomValues(array) {
      if (!INTEGER_ARRAYS.some((type) => array instanceof type)) {
        throw namedError("TypeMismatchError", "crypto.getRandomValues: the argument must be an integer typed array");
      }
      if (array.byteLength > native.maxRandomBytes) {
        throw namedError("QuotaExceededError", "crypto.getRandomValues: at most " + native.maxRandomBytes + " bytes at a time");
      }
      native.randomFill(new ByteArray(array.buffer, array.byteOffset, array.byteLength));
      return array;
    },
    randomUUID() {
      return native.randomUUID();
    },
  });

  // ---- 定时器与日志 ----

  function setTimeout(callback, delay, ...args) {
    if (typeof callback !== "function") throw new TypeError("setTimeout: the callback must be a function");
    const ms = Number(delay);
    return native.setTimer(args.length ? () => callback(...args) : callback, ms > 0 ? ms : 0);
  }

  function clearTimeout(id) {
    native.clearTimer(Number(id));
  }

  function describeValue(v) {
    if (typeof v === "string") return v;
    if (v instanceof Error) return v.name + ": " + v.message;
    if (v !== null && typeof v === "object") {
      try {
        const text = jsonStringify(v);
        if (typeof text === "string") return text;
      } catch (e) { /* 转不成 JSON 的走下面 */ }
    }
    try { return String(v); } catch (e) { return "[unprintable]"; }
  }

  function formatLog(args) {
    return args.map(describeValue).join(" ");
  }

  // 第一个参数是调用的句柄;0 表示记在当前这段脚本所属的调用头上(console 不知道自己在哪次调用里)。
  const consoleMethod = (level) => (...args) => { native.log(0, level, formatLog(args)); };
  const console = freeze({
    log: consoleMethod("info"),
    info: consoleMethod("info"),
    debug: consoleMethod("debug"),
    warn: consoleMethod("warn"),
    error: consoleMethod("error"),
  });

  const globals = { AbortController, AbortSignal, TextEncoder, TextDecoder, setTimeout, clearTimeout, console, crypto, CryptoKey };
  globals.atob = (data) => {
    const binary = native.atob(String(data));
    if (binary === null) throw namedError("InvalidCharacterError", "atob: the string is not correctly encoded");
    return binary;
  };
  globals.btoa = (data) => {
    const encoded = native.btoa(String(data));
    if (encoded === null) throw namedError("InvalidCharacterError", "btoa: the string contains characters outside of the Latin1 range");
    return encoded;
  };
  for (const name of objectKeys(globals)) {
    Object.defineProperty(globalThis, name, { value: globals[name], writable: true, configurable: true, enumerable: false });
  }
  const URLSearchParams = globalThis.URLSearchParams;
  // goja_nodejs 的 URL:改过 searchParams 之后 href 的取值函数不带查询串,toString 是对的;那个属性又不许重新定义。
  // 所以全局的 URL 是它的一个子类,href 走 toString。
  const NativeURL = globalThis.URL;
  const nativeHref = Object.getOwnPropertyDescriptor(NativeURL.prototype, "href");
  const nativeURLToString = NativeURL.prototype.toString;
  class URL extends NativeURL {
    get href() { return nativeURLToString.call(this); }
    set href(value) { nativeHref.set.call(this, value); }
  }
  Object.defineProperty(globalThis, "URL", { value: URL, writable: true, configurable: true, enumerable: false });

  // ---- ctx ----

  const pluginErrors = new WeakMap();

  function pluginError(code, data) {
    const e = namedError("PluginError", String(code));
    e.code = code;
    pluginErrors.set(e, { code, data });
    return e;
  }

  // 引擎回的错误应答在脚本里的样子:code 是协议错误码,reason / limit / retryAfterMs 取自 data;
  // 被取消的叫 AbortError,过了截止的叫 TimeoutError,其余叫 HostError。
  function hostError(err) {
    const source = err !== null && typeof err === "object" ? err : {};
    const name = source.code === -32800 ? "AbortError" : source.code === -32801 ? "TimeoutError" : "HostError";
    const e = namedError(name, typeof source.message === "string" ? source.message : "host request failed");
    e.code = source.code;
    const data = source.data;
    if (data !== null && typeof data === "object") {
      e.data = data;
      if (typeof data.reason === "string") e.reason = data.reason;
      if (typeof data.limit === "string") e.limit = data.limit;
      if (typeof data.retryAfterMs === "number") e.retryAfterMs = data.retryAfterMs;
    }
    return e;
  }

  function hostRequest(call, method, params, signal) {
    let text;
    try {
      text = jsonStringify(params);
    } catch (e) {
      return Promise.reject(new TypeError(method + ": the arguments cannot be serialized as JSON"));
    }
    if (signal !== undefined && signal.aborted) return Promise.reject(signal.reason);
    const sent = native.request(call.handle, method, text);
    const settled = sent.promise.then(jsonParse, (errText) => { throw hostError(jsonParse(errText)); });
    if (signal === undefined) return settled;
    return new Promise((resolve, reject) => {
      const onAbort = () => {
        native.cancelRequest(sent.id);
        reject(signal.reason);
      };
      signal.addEventListener("abort", onAbort);
      settled.then(
        (value) => { signal.removeEventListener("abort", onAbort); resolve(value); },
        (error) => { signal.removeEventListener("abort", onAbort); reject(error); },
      );
    });
  }

  class Headers {
    constructor(pairs) {
      const list = [];
      if (isArray(pairs)) {
        for (const pair of pairs) {
          if (isArray(pair) && pair.length >= 2) list.push([String(pair[0]).toLowerCase(), String(pair[1])]);
        }
      }
      Object.defineProperty(this, "_list", { value: list });
    }
    get(name) {
      const wanted = String(name).toLowerCase();
      const values = this._list.filter((p) => p[0] === wanted).map((p) => p[1]);
      return values.length ? values.join(", ") : null;
    }
    has(name) {
      const wanted = String(name).toLowerCase();
      return this._list.some((p) => p[0] === wanted);
    }
    getSetCookie() {
      return this._list.filter((p) => p[0] === "set-cookie").map((p) => p[1]);
    }
    entries() {
      return this._list.map((p) => [p[0], p[1]])[Symbol.iterator]();
    }
    [Symbol.iterator]() {
      return this.entries();
    }
  }

  function appendQuery(url, query) {
    const parts = [];
    for (const key of objectKeys(query)) {
      const value = query[key];
      if (value === undefined || value === null) continue;
      parts.push(encodeURIComponent(key) + "=" + encodeURIComponent(String(value)));
    }
    if (!parts.length) return url;
    const hashAt = url.indexOf("#");
    const head = hashAt < 0 ? url : url.slice(0, hashAt);
    const tail = hashAt < 0 ? "" : url.slice(hashAt);
    return head + (head.includes("?") ? "&" : "?") + parts.join("&") + tail;
  }

  function buildFetchRequest(url, init) {
    const request = { url: init.query !== undefined && init.query !== null ? appendQuery(String(url), init.query) : String(url) };
    if (init.method !== undefined) request.method = String(init.method);
    let headers;
    if (init.headers !== undefined && init.headers !== null) {
      headers = {};
      for (const name of objectKeys(init.headers)) headers[name] = String(init.headers[name]);
    }
    const body = init.body;
    if (typeof body === "string") {
      request.body = { encoding: "utf8", data: body };
    } else if (URLSearchParams !== undefined && body instanceof URLSearchParams) {
      request.body = { encoding: "utf8", data: body.toString() };
      headers = headers || {};
      if (!objectKeys(headers).some((name) => name.toLowerCase() === "content-type")) {
        headers["Content-Type"] = "application/x-www-form-urlencoded;charset=UTF-8";
      }
    } else if (body !== undefined && body !== null) {
      request.body = { encoding: "base64", data: native.base64Encode(toArrayBuffer(body, "init.body")) };
    }
    if (headers !== undefined) request.headers = headers;
    const responseType = init.responseType === undefined ? "text" : init.responseType;
    if (responseType !== "text" && responseType !== "json" && responseType !== "bytes") {
      throw new TypeError("ctx.fetch: responseType must be \"text\", \"json\" or \"bytes\"");
    }
    if (responseType === "bytes") request.responseType = "bytes";
    if (init.timeoutMs !== undefined) {
      const ms = Math.floor(Number(init.timeoutMs));
      if (!(ms > 0)) throw new TypeError("ctx.fetch: timeoutMs must be a positive number");
      request.timeoutMs = ms;
    }
    if (init.redirect !== undefined) {
      if (init.redirect !== "follow" && init.redirect !== "manual") throw new TypeError("ctx.fetch: redirect must be \"follow\" or \"manual\"");
      request.redirect = init.redirect;
    }
    return { request, responseType };
  }

  function buildFetchResponse(res, responseType) {
    const wire = res.body !== null && typeof res.body === "object" ? res.body : { encoding: "utf8", data: "" };
    let body;
    if (responseType === "bytes") {
      body = new Uint8Array(wire.encoding === "base64" ? native.base64Decode(String(wire.data)) : native.utf8Encode(String(wire.data)));
    } else {
      body = wire.encoding === "base64" ? native.utf8Decode(native.base64Decode(String(wire.data)), false, false) : String(wire.data);
      if (responseType === "json") {
        try {
          body = jsonParse(body);
        } catch (e) {
          throw pluginError("BAD_RESPONSE");
        }
      }
    }
    return { status: res.status, headers: new Headers(res.headers), url: res.url, redirected: res.redirected === true, body };
  }

  // ---- ctx.zlib / ctx.xml ----

  const INFLATE_FORMATS = ["zlib", "deflate-raw", "gzip"];

  const zlibApi = freeze({
    async inflate(bytes, options) {
      const o = options === undefined || options === null ? {} : options;
      if (!INFLATE_FORMATS.includes(o.format)) throw new TypeError("ctx.zlib.inflate: format must be \"zlib\", \"deflate-raw\" or \"gzip\"");
      let limit = native.maxInflateBytes;
      if (o.maxBytes !== undefined) {
        const wanted = Math.floor(Number(o.maxBytes));
        if (!(wanted > 0)) throw new TypeError("ctx.zlib.inflate: maxBytes must be a positive number");
        if (wanted < limit) limit = wanted;
      }
      const out = native.inflate(o.format, bytesView(bytes, "bytes"), limit);
      if (out === "RangeError") throw new RangeError("ctx.zlib.inflate: the output is larger than " + limit + " bytes");
      if (typeof out === "string") throw namedError("DataError", "ctx.zlib.inflate: the data is not valid " + o.format);
      return new ByteArray(out);
    },
  });

  // 元素在 native 那头是一个数组:[标签名, 属性个数, 属性名, 属性值, …, 子节点 …],子节点是字符串(文本)或数组(元素)。
  // 脚本拿到的是包着它的只读对象,子元素、属性表用到时才建。
  const xmlStates = new WeakMap();

  function xmlState(element) {
    const state = element !== null && typeof element === "object" ? xmlStates.get(element) : undefined;
    if (state === undefined) throw new TypeError("not an XML element");
    return state;
  }

  function xmlText(raw) {
    let text = "";
    for (let i = 2 + 2 * raw[1]; i < raw.length; i++) text += typeof raw[i] === "string" ? raw[i] : xmlText(raw[i]);
    return text;
  }

  function xmlDescendants(element, name, out) {
    for (const child of element.children) {
      if (name === "*" || child.tagName === name) out.push(child);
      xmlDescendants(child, name, out);
    }
    return out;
  }

  class XMLElement {
    constructor(token, raw) {
      if (token !== constructing) throw new TypeError("Illegal constructor");
      xmlStates.set(this, { raw, children: null, attributes: null });
    }
    get tagName() { return xmlState(this).raw[0]; }
    get localName() {
      const name = xmlState(this).raw[0];
      const colon = name.indexOf(":");
      return colon < 0 ? name : name.slice(colon + 1);
    }
    get attributes() {
      const state = xmlState(this);
      if (state.attributes === null) {
        const list = [];
        for (let i = 0; i < state.raw[1]; i++) list.push(freeze({ name: state.raw[2 + 2 * i], value: state.raw[3 + 2 * i] }));
        state.attributes = freeze(list);
      }
      return state.attributes;
    }
    getAttribute(name) {
      const raw = xmlState(this).raw;
      const wanted = String(name);
      for (let i = 0; i < raw[1]; i++) {
        if (raw[2 + 2 * i] === wanted) return raw[3 + 2 * i];
      }
      return null;
    }
    get children() {
      const state = xmlState(this);
      if (state.children === null) {
        const list = [];
        for (let i = 2 + 2 * state.raw[1]; i < state.raw.length; i++) {
          if (typeof state.raw[i] !== "string") list.push(freeze(new XMLElement(constructing, state.raw[i])));
        }
        state.children = freeze(list);
      }
      return state.children;
    }
    get textContent() { return xmlText(xmlState(this).raw); }
    getElementsByTagName(name) {
      xmlState(this);
      return xmlDescendants(this, String(name), []);
    }
  }

  const xmlApi = freeze({
    parse(text) {
      if (typeof text !== "string") throw new TypeError("ctx.xml.parse: text must be a string");
      const parsed = native.parseXML(text);
      if (!isArray(parsed)) {
        if (parsed.error === "RangeError") throw new RangeError("ctx.xml.parse: " + parsed.message);
        throw new SyntaxError("ctx.xml.parse: " + parsed.message);
      }
      const root = freeze(new XMLElement(constructing, parsed));
      return freeze({
        documentElement: root,
        getElementsByTagName(name) {
          const wanted = String(name);
          return xmlDescendants(root, wanted, wanted === "*" || root.tagName === wanted ? [root] : []);
        },
      });
    },
  });

  function makeCtx(call, query, deadline) {
    const ownSignal = call.controller.signal;
    const pickSignal = (init) => {
      const signal = init.signal;
      if (signal === undefined || signal === null || signal === ownSignal) return undefined;
      if (!(signal instanceof AbortSignal)) throw new TypeError("ctx.fetch: signal must be an AbortSignal");
      return signal;
    };
    const requireKey = (key) => {
      if (typeof key !== "string") throw new TypeError("ctx.storage: the key must be a string");
      return key;
    };
    // 引擎没报 host.settings(清单没声明设置项)时不发请求,当作一项都没填。
    const readSetting = async (name) => {
      if (typeof name !== "string") throw new TypeError("ctx.settings: the name must be a string");
      if (!settingsOffered) return { found: false };
      return hostRequest(call, "host/settings.get", { call: call.id, name });
    };
    // 引擎没报 host.folder(清单没声明文件夹)时不发请求,原因是 folderNotDeclared:跟用户还没选文件夹(folderNotSet)分开。
    const folderRequest = (method, params) => {
      if (!folderOffered) {
        return Promise.reject(hostError({ code: -32803, message: "the manifest does not declare a folder", data: { reason: "folderNotDeclared" } }));
      }
      return hostRequest(call, method, params);
    };
    return {
      query,
      signal: ownSignal,
      deadline,
      host: hostInfo,
      error: pluginError,
      zlib: zlibApi,
      xml: xmlApi,
      log(...args) {
        native.log(call.handle, "info", formatLog(args));
      },
      async fetch(url, init) {
        const options = init === undefined || init === null ? {} : init;
        const built = buildFetchRequest(url, options);
        const res = await hostRequest(call, "host/fetch", { call: call.id, request: built.request }, pickSignal(options));
        return buildFetchResponse(res, built.responseType);
      },
      async match(items) {
        if (!isArray(items)) throw new TypeError("ctx.match: items must be an array");
        const asked = items.slice(0, native.maxMatchItems);
        const res = await hostRequest(call, "host/match", { call: call.id, items: asked });
        const verdicts = isArray(res.verdicts) ? res.verdicts : [];
        return verdicts.slice(0, asked.length).map((verdict, i) => {
          const out = { item: asked[i], accepted: verdict !== null && typeof verdict === "object" && verdict.accepted === true };
          if (!out.accepted && verdict !== null && typeof verdict === "object" && typeof verdict.reason === "string") out.reason = verdict.reason;
          return out;
        });
      },
      storage: freeze({
        async get(key) {
          const res = await hostRequest(call, "host/storage.get", { call: call.id, key: requireKey(key) });
          return res.found === true ? res.value : undefined;
        },
        async set(key, value, options) {
          const params = { call: call.id, key: requireKey(key), value: value === undefined ? null : value };
          if (options !== undefined && options !== null && options.ttlSecs !== undefined) params.ttlSecs = options.ttlSecs;
          await hostRequest(call, "host/storage.set", params);
        },
        async delete(key) {
          const res = await hostRequest(call, "host/storage.delete", { call: call.id, key: requireKey(key) });
          return res.deleted === true;
        },
        async keys() {
          const res = await hostRequest(call, "host/storage.keys", { call: call.id });
          return isArray(res.keys) ? res.keys : [];
        },
      }),
      settings: freeze({
        async get(name) {
          const res = await readSetting(name);
          return res.found === true && typeof res.value === "string" ? res.value : undefined;
        },
        async has(name) {
          const res = await readSetting(name);
          return res.found === true;
        },
      }),
      folder: freeze({
        async list() {
          const res = await folderRequest("host/folder.list", { call: call.id });
          return { entries: isArray(res.entries) ? res.entries : [], truncated: res.truncated === true };
        },
        async read(name) {
          if (typeof name !== "string") throw new TypeError("ctx.folder.read: the name must be a string");
          const res = await folderRequest("host/folder.read", { call: call.id, name });
          return res.found === true && typeof res.text === "string" ? res.text : null;
        },
      }),
    };
  }

  // ---- 加载与调用 ----

  const hostInfo = freeze({ apiVersion: native.apiVersion, experimental: true, version: native.engineVersion, features: freeze(native.features.slice()) });
  const settingsOffered = native.features.indexOf("settings") >= 0;
  const folderOffered = native.features.indexOf("folder") >= 0;
  const calls = new Map();
  let plugin = null;

  function errorMessage(e) {
    try {
      if (e !== null && typeof e === "object" && typeof e.message === "string") {
        return typeof e.name === "string" && e.name !== "Error" ? e.name + ": " + e.message : e.message;
      }
      return String(e);
    } catch (inner) {
      return "unprintable error";
    }
  }

  function settleError(call, e) {
    const tagged = e !== null && typeof e === "object" ? pluginErrors.get(e) : undefined;
    if (tagged !== undefined && typeof tagged.code === "string" && CALL_CODES.has(tagged.code)) {
      const data = tagged.data;
      const retryAfter = data !== null && typeof data === "object" && typeof data.retryAfter === "number" && data.retryAfter >= 0 && data.retryAfter < Infinity
        ? data.retryAfter : undefined;
      native.finish(call.handle, "plugin", tagged.code, retryAfter);
      return;
    }
    native.finish(call.handle, "script", errorMessage(e));
  }

  function settleValue(call, kind, value) {
    const shapeOK = kind === "search" ? isArray(value) : value !== null && typeof value === "object" && !isArray(value);
    if (!shapeOK) {
      native.finish(call.handle, "bad", kind === "search" ? "lyrics.search must resolve to an array" : "lyrics.getLyrics must resolve to an object");
      return;
    }
    let text;
    try {
      text = jsonStringify(value);
    } catch (e) {
      native.finish(call.handle, "bad", "the result cannot be serialized as JSON: " + errorMessage(e));
      return;
    }
    if (typeof text !== "string") {
      native.finish(call.handle, "bad", "the result cannot be serialized as JSON");
      return;
    }
    native.finish(call.handle, "ok", text);
  }

  return freeze({
    // load 执行插件的模块体(宿主把脚本包成 function (module, exports) 编好交进来),返回它导出了 lyrics 下的哪些函数;
    // 导出对不上返回 null。
    load(body) {
      const module = { exports: {} };
      body.call(module.exports, module, module.exports);
      const exported = module.exports;
      const lyrics = exported !== null && (typeof exported === "object" || typeof exported === "function") ? exported.lyrics : undefined;
      if (lyrics === null || (typeof lyrics !== "object" && typeof lyrics !== "function") || typeof lyrics.search !== "function") return null;
      plugin = { lyrics, search: lyrics.search, getLyrics: typeof lyrics.getLyrics === "function" ? lyrics.getLyrics : null };
      return plugin.getLyrics ? ["search", "getLyrics"] : ["search"];
    },
    // start 开始一次调用。结果不走返回值:脚本的函数结束时经 native.finish 报给宿主。
    start(handle, kind, id, deadline, queryText, itemText) {
      const call = { handle, id, controller: new AbortController() };
      calls.set(handle, call);
      let pending;
      try {
        const query = jsonParse(queryText);
        const ctx = makeCtx(call, query, deadline);
        pending = kind === "search" ? plugin.search.call(plugin.lyrics, query, ctx) : plugin.getLyrics.call(plugin.lyrics, jsonParse(itemText), ctx);
      } catch (e) {
        settleError(call, e);
        return;
      }
      Promise.resolve(pending).then((value) => settleValue(call, kind, value), (e) => settleError(call, e));
    },
    // abort 触发这次调用的 ctx.signal。
    abort(handle, name, message) {
      const call = calls.get(handle);
      if (call !== undefined) call.controller.abort(namedError(name, message));
    },
    forget(handle) {
      calls.delete(handle);
    },
  });
})
