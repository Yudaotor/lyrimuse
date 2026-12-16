// lyrics-translate-bergamot:机翻链里的本机 Bergamot 一级(Firefox 的翻译引擎),引擎用子进程调它。
//
// stdin / stdout 各一段 JSON:
//   翻译    入 {"source":"ja","target":"zh-Hans","lines":["…"],"models":"<模型根目录>"}
//           出 {"ok":true,"source":"ja","target":"en","lines":["…"]}
//   解压    入 {"mode":"unpack","input":"<.zst>","output":"<目标文件>"}
//           出 {"ok":true,"bytes":123}
//   失败    出 {"ok":false,"reason":"<原因>",…},退出码 1
// reason:model-missing(另带 missing:["ja-en"]) / undetected-source / same-language / bad-input / engine-error: …
// source 不给就用 NaturalLanguage 认。lines 一行一段、行数原样返回,空行回空串。
//
// 一次进程只翻一跳:源和目标都不是英语、又没有直达模型时只翻到英语,出参 target 写 "en",由调用方再起一个进程翻第二跳。
// 一个模型建图要 0.6～0.8 GB,两跳放在同一个进程里会叠加。两跳的模型缺任何一个都不开始翻。
//
// 模型目录:<models>/<from>-<to>/{model.bin,srcvocab.spm,trgvocab.spm,lex.bin}(App 下载后放好)。

#import <Foundation/Foundation.h>
#import <NaturalLanguage/NaturalLanguage.h>

#include <cstdio>
#include <memory>
#include <string>
#include <vector>

#include "translator/parser.h"
#include "translator/response.h"
#include "translator/response_options.h"
#include "translator/service.h"
#include "translator/translation_model.h"
#include "zstd.h"

using namespace marian::bergamot;

[[noreturn]] static void emit(NSDictionary *out) {
  NSData *data = [NSJSONSerialization dataWithJSONObject:out options:NSJSONWritingWithoutEscapingSlashes error:nil];
  fwrite(data.bytes, 1, data.length, stdout);
  fputc('\n', stdout);
  fflush(stdout);
  _exit([out[@"ok"] boolValue] ? 0 : 1);
}

[[noreturn]] static void fail(NSString *reason, NSDictionary *extra = nil) {
  NSMutableDictionary *out = [@{@"ok": @NO, @"reason": reason} mutableCopy];
  if (extra) [out addEntriesFromDictionary:extra];
  emit(out);
}

static NSString *stringField(NSDictionary *in, NSString *key) {
  id v = in[key];
  return [v isKindOfClass:NSString.class] && [v length] ? v : nil;
}

// 归到模型目录名用的代码:中文只分简繁,其余去掉地区。
static NSString *modelLang(NSString *code) {
  NSString *c = code.lowercaseString;
  if ([c hasPrefix:@"zh-hant"] || [c isEqualToString:@"zh-tw"] || [c isEqualToString:@"zh-hk"]) return @"zh-Hant";
  if ([c isEqualToString:@"zh"] || [c hasPrefix:@"zh-"]) return @"zh-Hans";
  NSRange dash = [c rangeOfString:@"-"];
  return dash.location == NSNotFound ? c : [c substringToIndex:dash.location];
}

static NSString *detectSource(NSArray<NSString *> *lines) {
  NSString *lang = [NLLanguageRecognizer dominantLanguageForString:[lines componentsJoinedByString:@"\n"]];
  return lang.length && ![lang isEqualToString:NLLanguageUndetermined] ? modelLang(lang) : nil;
}

static std::string yamlQuoted(NSString *path) {
  NSString *escaped = [path stringByReplacingOccurrencesOfString:@"'" withString:@"''"];
  return "'" + std::string(escaped.UTF8String) + "'";
}

// 参数跟 Firefox 用这批模型时一致。
static std::string modelConfig(NSString *dir) {
  auto file = [&](NSString *name) { return yamlQuoted([dir stringByAppendingPathComponent:name]); };
  return "models:\n  - " + file(@"model.bin") + "\n"
         "vocabs:\n  - " + file(@"srcvocab.spm") + "\n  - " + file(@"trgvocab.spm") + "\n"
         "shortlist:\n  - " + file(@"lex.bin") + "\n  - false\n"
         "beam-size: 1\nnormalize: 1.0\nword-penalty: 0\nmax-length-break: 128\nmini-batch-words: 1024\n"
         "workspace: 128\nmax-length-factor: 2.0\nskip-cost: true\ncpu-threads: 0\nquiet: true\n"
         "quiet-translation: true\ngemm-precision: int8shiftAlphaAll\nalignment: soft\n";
}

[[noreturn]] static void unpack(NSDictionary *in) {
  NSString *input = stringField(in, @"input"), *output = stringField(in, @"output");
  if (!input || !output) fail(@"bad-input");
  FILE *src = fopen(input.fileSystemRepresentation, "rb");
  if (!src) fail(@"engine-error: cannot open input");
  FILE *dst = fopen(output.fileSystemRepresentation, "wb");
  if (!dst) fail(@"engine-error: cannot open output");
  std::vector<char> inBuf(ZSTD_DStreamInSize()), outBuf(ZSTD_DStreamOutSize());
  ZSTD_DCtx *ctx = ZSTD_createDCtx();
  size_t pending = 0, n = 0;
  unsigned long long total = 0;
  while ((n = fread(inBuf.data(), 1, inBuf.size(), src)) > 0) {
    ZSTD_inBuffer ib{inBuf.data(), n, 0};
    while (ib.pos < ib.size) {
      ZSTD_outBuffer ob{outBuf.data(), outBuf.size(), 0};
      pending = ZSTD_decompressStream(ctx, &ob, &ib);
      if (ZSTD_isError(pending)) fail([NSString stringWithFormat:@"engine-error: %s", ZSTD_getErrorName(pending)]);
      if (fwrite(outBuf.data(), 1, ob.pos, dst) != ob.pos) fail(@"engine-error: write failed");
      total += ob.pos;
    }
  }
  if (ferror(src)) fail(@"engine-error: read failed");
  // pending 不为 0 = 最后一帧没完,文件被截断。
  if (pending != 0 || total == 0) fail(@"engine-error: truncated input");
  if (fclose(dst) != 0) fail(@"engine-error: write failed");
  emit(@{@"ok": @YES, @"bytes": @(total)});
}

[[noreturn]] static void translate(NSDictionary *in) {
  NSArray *lines = in[@"lines"];
  NSString *target = stringField(in, @"target"), *models = stringField(in, @"models");
  if (![lines isKindOfClass:NSArray.class] || !target || !models) fail(@"bad-input");
  for (id line in lines)
    if (![line isKindOfClass:NSString.class]) fail(@"bad-input");

  NSString *tgt = modelLang(target);
  NSString *given = stringField(in, @"source");
  NSString *src = given ? modelLang(given) : detectSource(lines);
  if (!src) fail(@"undetected-source");
  if ([src isEqualToString:tgt]) fail(@"same-language", @{@"source": src});

  auto pair = [](NSString *a, NSString *b) { return [NSString stringWithFormat:@"%@-%@", a, b]; };
  auto installed = [&](NSString *p) {
    NSString *dir = [models stringByAppendingPathComponent:p];
    for (NSString *name in @[@"model.bin", @"srcvocab.spm", @"trgvocab.spm", @"lex.bin"])
      if (![NSFileManager.defaultManager fileExistsAtPath:[dir stringByAppendingPathComponent:name]]) return false;
    return true;
  };
  NSString *hop = pair(src, tgt), *reached = target;
  NSArray<NSString *> *needed = @[hop];
  if (![src isEqualToString:@"en"] && ![tgt isEqualToString:@"en"] && !installed(hop)) {
    hop = pair(src, @"en");
    reached = @"en";
    needed = @[hop, pair(@"en", tgt)];
  }
  NSMutableArray<NSString *> *missing = [NSMutableArray array];
  for (NSString *p in needed)
    if (!installed(p)) [missing addObject:p];
  if (missing.count) fail(@"model-missing", @{@"source": src, @"missing": missing});

  std::vector<std::string> texts;
  std::vector<NSUInteger> at;
  NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:lines.count];
  for (NSUInteger i = 0; i < lines.count; i++) {
    [out addObject:@""];
    NSString *t = [lines[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!t.length) continue;
    texts.emplace_back(t.UTF8String);
    at.push_back(i);
  }

  try {
    BlockingService::Config config;
    config.cacheSize = 0;
    BlockingService service(config);
    auto options = parseOptionsFromString(modelConfig([models stringByAppendingPathComponent:hop]), /*validate=*/false);
    auto model = std::make_shared<TranslationModel>(options);
    std::vector<ResponseOptions> responseOptions(texts.size());
    auto responses = service.translateMultiple(model, std::move(texts), responseOptions);
    if (responses.size() != at.size()) fail(@"engine-error: line count mismatch", @{@"source": src});
    for (size_t k = 0; k < responses.size(); k++)
      out[at[k]] = [NSString stringWithUTF8String:responses[k].target.text.c_str()] ?: @"";
  } catch (const std::exception &e) {
    fail([NSString stringWithFormat:@"engine-error: %s", e.what()], @{@"source": src});
  }
  emit(@{@"ok": @YES, @"source": src, @"target": reached, @"lines": out});
}

int main() {
  @autoreleasepool {
    NSData *data = [NSFileHandle.fileHandleWithStandardInput readDataToEndOfFile];
    NSDictionary *in = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![in isKindOfClass:NSDictionary.class]) fail(@"bad-input");
    if ([stringField(in, @"mode") isEqualToString:@"unpack"]) unpack(in);
    translate(in);
  }
}
