// 宿主在插件脚本之前求值的那一段:装全局(AbortController、TextEncoder、console、setTimeout …),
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

  class TextEncoder {
    get encoding() { return "utf-8"; }
    encode(input) {
      return new Uint8Array(native.utf8Encode(input === undefined ? "" : String(input)));
    }
  }

  class TextDecoder {
    constructor(label, options) {
      const name = label === undefined ? "utf-8" : String(label).trim().toLowerCase();
      if (name !== "utf-8" && name !== "utf8" && name !== "unicode-1-1-utf-8") {
        throw new RangeError("TextDecoder: the encoding '" + label + "' is not supported");
      }
      const o = options === null || typeof options !== "object" ? {} : options;
      Object.defineProperties(this, {
        encoding: { value: "utf-8", enumerable: true },
        fatal: { value: o.fatal === true, enumerable: true },
        ignoreBOM: { value: o.ignoreBOM === true, enumerable: true },
      });
    }
    decode(input, options) {
      if (options !== null && typeof options === "object" && options.stream === true) {
        throw new TypeError("TextDecoder: stream decoding is not supported");
      }
      if (input === undefined) return "";
      const text = native.utf8Decode(toArrayBuffer(input, "input"), this.fatal, this.ignoreBOM);
      if (text === null) throw new TypeError("TextDecoder: the input is not valid UTF-8");
      return text;
    }
  }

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

  const globals = { AbortController, AbortSignal, TextEncoder, TextDecoder, setTimeout, clearTimeout, console };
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
    return {
      query,
      signal: ownSignal,
      deadline,
      host: hostInfo,
      error: pluginError,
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
    };
  }

  // ---- 加载与调用 ----

  const hostInfo = freeze({ apiVersion: native.apiVersion, experimental: true, version: native.engineVersion, features: freeze(native.features.slice()) });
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
