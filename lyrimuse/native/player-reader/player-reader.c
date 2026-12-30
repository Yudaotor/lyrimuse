// 播放器读数小程序:App 常驻一个(每家播放器各一个),每拍问一次播放状态和当前曲目。
//
// stdin 每行一个请求「<名字> <进程号>」,名字是 music / spotify / kaset / vox / swinsian;回答是一行 JSON,再加一行
// 「__LYRIMUSE_SCRIPT_END__ 0」。stdin 读到 EOF 就退出。回答的字段、读的次序、什么时候回 null 跟
// MediaControlClient.appleScriptServerScript 里那几份 JXA 一一对应,改一边要同步改另一边(没有这个程序时 App 用那份)。
//
// 事件按进程号寻址、带 kAEDontReconnect:播放器中途退出只报错,不会把它重新启动。别换成按 bundle id 或名字寻址。
// 只用 C 接口、不碰 AppKit:这个进程常驻,多带一个框架就多占一份内存。
#include <CoreServices/CoreServices.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>

#ifndef PLAYER_READER_SEND
#define PLAYER_READER_SEND AESendMessage
#endif

enum { kDontReconnect = 0x80, kMissingValue = 'msng', kPlayerTimeoutTicks = 600 };

typedef enum { ValueNull, ValueBool, ValueNumber, ValueText, ValueCode } ValueKind;
typedef struct {
    ValueKind kind;
    double number;
    OSType code;
    char *text;
} Value;

static void valueFree(Value *value) {
    free(value->text);
    *value = (Value){0};
}

static bool isText(const Value *value, const char *text) {
    return value->kind == ValueText && strcmp(value->text, text) == 0;
}

/// `missing value` 和认不出来的类型是 null;枚举和类留四字符码,由调用方换成词。
static Value decode(const AEDesc *desc) {
    Value value = {0};
    AEDesc coerced = {typeNull, NULL};
    switch (desc->descriptorType) {
    case typeNull:
    case kMissingValue:
        break;
    case typeType:
    case typeEnumerated: {
        OSType code = 0;
        AEGetDescData(desc, &code, sizeof code);
        if (desc->descriptorType == typeType && code == kMissingValue) break;
        value.kind = ValueCode;
        value.code = code;
        break;
    }
    case typeTrue:
    case typeFalse:
        value.kind = ValueBool;
        value.number = desc->descriptorType == typeTrue;
        break;
    case typeBoolean: {
        Boolean flag = false;
        AEGetDescData(desc, &flag, sizeof flag);
        value.kind = ValueBool;
        value.number = flag != 0;
        break;
    }
    case typeSInt16:
    case typeSInt32:
    case typeUInt32:
    case typeSInt64:
    case typeUInt64:
    case typeIEEE32BitFloatingPoint:
    case typeIEEE64BitFloatingPoint:
        if (AECoerceDesc(desc, typeIEEE64BitFloatingPoint, &coerced) == noErr
            && AEGetDescData(&coerced, &value.number, sizeof value.number) == noErr) value.kind = ValueNumber;
        break;
    default:
        if (AECoerceDesc(desc, typeUTF8Text, &coerced) == noErr) {
            Size length = AEGetDescDataSize(&coerced);
            value.text = malloc((size_t)length + 1);
            if (value.text && AEGetDescData(&coerced, value.text, length) == noErr) {
                value.text[length] = 0;
                value.kind = ValueText;
            }
        }
    }
    AEDisposeDesc(&coerced);
    return value;
}

/// 发一条事件、等回应。没成时 `*ok` 为 false。
static Value sendEvent(pid_t pid, AEEventClass class, AEEventID event, const AEDesc *object, bool *ok) {
    Value value = {0};
    AEAddressDesc target = {typeNull, NULL};
    AppleEvent request = {typeNull, NULL}, reply = {typeNull, NULL};
    OSStatus error = AECreateDesc(typeKernelProcessID, &pid, sizeof pid, &target);
    if (!error) error = AECreateAppleEvent(class, event, &target, kAutoGenerateReturnID, kAnyTransactionID, &request);
    if (!error && object) error = AEPutParamDesc(&request, keyDirectObject, object);
    if (!error) error = PLAYER_READER_SEND(&request, &reply, kAEWaitReply | kDontReconnect, kPlayerTimeoutTicks);
    if (!error) {
        SInt32 code = 0;
        if (AEGetParamPtr(&reply, keyErrorNumber, typeSInt32, NULL, &code, sizeof code, NULL) == noErr) error = code;
    }
    AEDesc result = {typeNull, NULL};
    if (!error && AEGetParamDesc(&reply, keyDirectObject, typeWildCard, &result) == noErr) value = decode(&result);
    AEDisposeDesc(&result);
    AEDisposeDesc(&reply);
    AEDisposeDesc(&request);
    AEDisposeDesc(&target);
    *ok = error == noErr;
    return value;
}

/// 对象说明符「container 的 property」;`container` 为 NULL 是应用本身。
static AEDesc propertyOf(OSType property, const AEDesc *container) {
    AEDesc record = {typeNull, NULL}, object = {typeNull, NULL};
    const AEDesc application = {typeNull, NULL};
    OSType want = cProperty, form = formPropertyID;
    AECreateList(NULL, 0, true, &record);
    AEPutKeyPtr(&record, keyAEDesiredClass, typeType, &want, sizeof want);
    AEPutKeyPtr(&record, keyAEKeyForm, typeEnumerated, &form, sizeof form);
    AEPutKeyPtr(&record, keyAEKeyData, typeType, &property, sizeof property);
    AEPutKeyDesc(&record, keyAEContainer, container ? container : &application);
    AECoerceDesc(&record, typeObjectSpecifier, &object);
    AEDisposeDesc(&record);
    return object;
}

static Value get(pid_t pid, OSType property, const AEDesc *container, bool *ok) {
    AEDesc object = propertyOf(property, container);
    Value value = sendEvent(pid, kAECoreSuite, kAEGetData, &object, ok);
    AEDisposeDesc(&object);
    return value;
}

typedef struct { OSType code; const char *word; } Word;

/// 表里有的四字符码换成词,没有的写成四字符码本身;不是四字符码的原样。
static void nameCode(Value *value, const Word *words, size_t count) {
    if (value->kind != ValueCode) return;
    OSType code = value->code;
    char raw[5] = {(char)(code >> 24), (char)(code >> 16), (char)(code >> 8), (char)code, 0};
    const char *word = raw;
    for (size_t i = 0; i < count; i++) if (words[i].code == code) word = words[i].word;
    value->text = strdup(word);
    value->kind = value->text ? ValueText : ValueNull;
}

static const Word playerStates[] = {
    {'kPSS', "stopped"}, {'kPSP', "playing"}, {'kPSp', "paused"}, {'kPSF', "fast forwarding"}, {'kPSR', "rewinding"},
};
static const Word mediaKinds[] = {{'kVdV', "music video"}};
static const Word trackClasses[] = {{'SLTK', "libraryTrack"}, {'STrk', "track"}};
#define NAME_CODE(value, words) nameCode(value, words, sizeof(words) / sizeof((words)[0]))

// MARK: - 写 JSON

static void putText(FILE *out, const char *text) {
    fputc('"', out);
    for (const unsigned char *c = (const unsigned char *)text; *c; c++) {
        if (*c == '"' || *c == '\\') fprintf(out, "\\%c", *c);
        else if (*c < 0x20) fprintf(out, "\\u%04x", *c);
        else fputc(*c, out);
    }
    fputc('"', out);
}

static void putValue(FILE *out, const char *key, const Value *value) {
    fprintf(out, "\"%s\":", key);
    switch (value->kind) {
    case ValueBool: fputs(value->number ? "true" : "false", out); break;
    case ValueNumber: fprintf(out, "%.17g", value->number); break;
    case ValueText: putText(out, value->text); break;
    default: fputs("null", out);
    }
}

/// JS 的 `value || ""`:null、空串、0、false 都写成空串。
static void putOrEmpty(FILE *out, const char *key, const Value *value) {
    static const Value empty = {ValueText, 0, 0, ""};
    bool falsy = value->kind == ValueNull || ((value->kind == ValueNumber || value->kind == ValueBool) && value->number == 0);
    putValue(out, key, falsy ? &empty : value);
}

static void putPlaying(FILE *out, bool playing, const char *bundleID) {
    fprintf(out, ",\"playing\":%s,\"playbackRate\":%d,\"isMusicApp\":true,\"bundleIdentifier\":\"%s\"",
            playing ? "true" : "false", playing ? 1 : 0, bundleID);
}

// MARK: - 各家(返回 false:这一次读不到)

static bool readMusic(FILE *out, pid_t pid) {
    bool ok = false, done = false;
    Value state = get(pid, 'pPlS', NULL, &ok);
    NAME_CODE(&state, playerStates);
    if (!ok || isText(&state, "stopped")) {
        valueFree(&state);
        return false;
    }
    AEDesc track = propertyOf('pTrk', NULL);
    Value exists = sendEvent(pid, kAECoreSuite, kAEDoObjectsExist, &track, &ok);
    if (ok && exists.kind == ValueBool && exists.number) {
        Value kind = get(pid, 'pMdK', &track, &ok);
        NAME_CODE(&kind, mediaKinds);
        bool isVideo = ok && isText(&kind, "music video");
        valueFree(&kind);
        static const struct { const char *key; OSType code; } fields[] = {
            {"title", 'pnam'}, {"artist", 'pArt'}, {"album", 'pAlb'}, {"duration", 'pDur'}, {"elapsedTime", 'pPos'},
        };
        done = true;
        for (size_t i = 0; done && i < 5; i++) {
            Value value = get(pid, fields[i].code, fields[i].code == 'pPos' ? NULL : &track, &done);
            fputc(i ? ',' : '{', out);
            putValue(out, fields[i].key, &value);
            valueFree(&value);
        }
        putPlaying(out, isText(&state, "playing"), "com.apple.Music");
        fprintf(out, ",\"isMusicVideo\":%s}", isVideo ? "true" : "false");
    }
    valueFree(&exists);
    AEDisposeDesc(&track);
    valueFree(&state);
    return done;
}

static bool sameValue(const Value *a, const Value *b) {
    return a->kind == b->kind && (a->kind != ValueText || strcmp(a->text, b->text) == 0);
}

/// 标签夹在两次读曲目地址之间,两次一样才算同一首的;换歌撞上时最多读三遍。
static bool readSpotify(FILE *out, pid_t pid) {
    bool ok = false, done = false;
    Value state = get(pid, 'pPlS', NULL, &ok);
    NAME_CODE(&state, playerStates);
    if (!ok || isText(&state, "stopped")) {
        valueFree(&state);
        return false;
    }
    static const OSType codes[] = {'pnam', 'pArt', 'pAlb', 'pDur'};
    AEDesc track = propertyOf('pTrk', NULL);
    Value fields[4] = {{0}}, position = {0};
    bool uriRead = false;
    Value uri = get(pid, 'spur', &track, &uriRead);
    bool matched = false;
    ok = true;
    for (int round = 0; ok && !matched && round < 3; round++) {
        for (int i = 0; ok && i < 4; i++) {
            valueFree(&fields[i]);
            fields[i] = get(pid, codes[i], &track, &ok);
        }
        if (!ok) break;
        Value after = get(pid, 'spur', &track, &uriRead);
        matched = sameValue(&uri, &after);
        valueFree(&uri);
        uri = after;
    }
    if (matched) position = get(pid, 'pPos', NULL, &done);
    if (done) {
        fields[3] = (Value){ValueNumber, fields[3].kind == ValueNumber ? fields[3].number / 1000 : 0, 0, NULL};
        fputc('{', out);
        putValue(out, "spotifyURI", &uri);
        static const char *const keys[] = {"title", "artist", "album", "duration"};
        for (int i = 0; i < 4; i++) {
            fputc(',', out);
            putValue(out, keys[i], &fields[i]);
        }
        fputc(',', out);
        putValue(out, "elapsedTime", &position);
        putPlaying(out, isText(&state, "playing"), "com.spotify.client");
        fputc('}', out);
    }
    valueFree(&position);
    for (int i = 0; i < 4; i++) valueFree(&fields[i]);
    valueFree(&uri);
    AEDisposeDesc(&track);
    valueFree(&state);
    return done;
}

static bool readVox(FILE *out, pid_t pid) {
    bool ok = false;
    Value state = get(pid, 'pSta', NULL, &ok);
    bool usable = ok && state.kind == ValueNumber && (state.number == 0 || state.number == 1);
    bool playing = state.number == 1;
    valueFree(&state);
    if (!usable) return false;
    static const struct { const char *key; OSType code; bool raw; } fields[] = {
        {"title", 'trNm', false}, {"artist", 'trAr', false}, {"album", 'trAl', false}, {"duration", 'pTtl', true},
        {"fileURL", 'trUr', false}, {"uniqueID", 'trUd', false}, {"elapsedTime", 'pCrt', true},
    };
    for (size_t i = 0; i < 7; i++) {
        Value value = get(pid, fields[i].code, NULL, &ok);
        bool untitled = i == 0 && (value.kind != ValueText || !value.text[0]);
        if (ok && !untitled) {
            fputc(i ? ',' : '{', out);
            (fields[i].raw ? putValue : putOrEmpty)(out, fields[i].key, &value);
        }
        valueFree(&value);
        if (!ok || untitled) return false;
    }
    putPlaying(out, playing, "com.coppertino.Vox");
    fputc('}', out);
    return true;
}

static bool readSwinsian(FILE *out, pid_t pid) {
    bool ok = false;
    Value state = get(pid, 'pPIS', NULL, &ok);
    NAME_CODE(&state, playerStates);
    if (!ok || !(isText(&state, "playing") || isText(&state, "paused"))) {
        valueFree(&state);
        return false;
    }
    fputc('{', out);
    putValue(out, "state", &state);
    valueFree(&state);
    static const struct { const char *key; OSType code; } fields[] = {{"title", 'pnam'}, {"path", 'SWTp'}, {"kind", 'pcls'}};
    AEDesc track = propertyOf('pTrk', NULL);
    for (size_t i = 0; i < 3; i++) {
        Value value = get(pid, fields[i].code, &track, &ok);
        NAME_CODE(&value, trackClasses);
        fputc(',', out);
        putOrEmpty(out, fields[i].key, &value);
        valueFree(&value);
    }
    AEDisposeDesc(&track);
    Value position = get(pid, 'pPos', NULL, &ok);
    fputc(',', out);
    putValue(out, "position", &position);
    fputc('}', out);
    valueFree(&position);
    return ok;
}

static bool readKaset(FILE *out, pid_t pid) {
    bool ok = false;
    Value info = sendEvent(pid, 'Kast', 'info', NULL, &ok);
    if (ok) {
        struct timeval now;
        gettimeofday(&now, NULL);
        fprintf(out, "{\"readAtMs\":%lld,", (long long)now.tv_sec * 1000 + now.tv_usec / 1000);
        putValue(out, "info", &info);
        fputc('}', out);
    }
    valueFree(&info);
    return ok;
}

/// 答一次。`out` 只收读全了的回答;读不到时 Kaset 回空串,别家回 null。
static void answer(FILE *out, const char *name, pid_t pid) {
    static const struct { const char *name; bool (*read)(FILE *, pid_t); const char *nothing; } players[] = {
        {"music", readMusic, "null"}, {"spotify", readSpotify, "null"}, {"kaset", readKaset, ""},
        {"vox", readVox, "null"}, {"swinsian", readSwinsian, "null"},
    };
    for (size_t i = 0; i < sizeof players / sizeof players[0]; i++) {
        if (strcmp(players[i].name, name) != 0) continue;
        char *text = NULL;
        size_t length = 0;
        FILE *buffer = open_memstream(&text, &length);
        bool done = buffer && pid > 0 && players[i].read(buffer, pid);
        if (buffer) fclose(buffer);
        fputs(done ? text : players[i].nothing, out);
        free(text);
    }
}

#ifndef PLAYER_READER_NO_MAIN
int main(void) {
    char line[256];
    while (fgets(line, sizeof line, stdin)) {
        char name[32] = "";
        int pid = 0;
        sscanf(line, "%31s %d", name, &pid);
        answer(stdout, name, pid);
        fputs("\n__LYRIMUSE_SCRIPT_END__ 0\n", stdout);
        fflush(stdout);
    }
    return 0;
}
#endif
