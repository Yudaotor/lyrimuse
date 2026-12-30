// 替身播放器:按「属性码」查表回话,不发真事件、不碰真播放器。
#include <CoreServices/CoreServices.h>
#include <stdbool.h>

static OSStatus fakeSend(const AppleEvent *event, AppleEvent *reply, AESendMode mode, long timeout);
#define PLAYER_READER_SEND fakeSend
#define PLAYER_READER_NO_MAIN
#include "player-reader.c"

typedef enum { Text, Code, Class, Double, Long, True, Missing, Fails, Empty } Kind;
typedef struct { OSType property; Kind kind; const char *text; double number; OSType code; bool ofTrack; } Row;

static const Row *table;
static int sent, checks, failures, dieAfter, swapAfter;
static const Row *swapped;
static bool badEvent;

static OSType propertyIn(const AEDesc *object, bool *ofTrack) {
    AEDesc record = {typeNull, NULL}, container = {typeNull, NULL}, inner = {typeNull, NULL};
    OSType property = 0, outer = 0;
    AECoerceDesc(object, typeAERecord, &record);
    AEGetKeyPtr(&record, keyAEKeyData, typeType, NULL, &property, sizeof property, NULL);
    AEGetKeyDesc(&record, keyAEContainer, typeWildCard, &container);
    if (container.descriptorType == typeObjectSpecifier) {
        AECoerceDesc(&container, typeAERecord, &inner);
        AEGetKeyPtr(&inner, keyAEKeyData, typeType, NULL, &outer, sizeof outer, NULL);
    }
    *ofTrack = outer == 'pTrk';
    AEDisposeDesc(&record);
    AEDisposeDesc(&container);
    AEDisposeDesc(&inner);
    return property;
}

static OSStatus fakeSend(const AppleEvent *event, AppleEvent *reply, AESendMode mode, long timeout) {
    sent++;
    pid_t pid = 0;
    DescType type = 0;
    AEGetAttributePtr(event, keyAddressAttr, typeKernelProcessID, &type, &pid, sizeof pid, NULL);
    if (pid != 42 || mode != (kAEWaitReply | 0x80) || timeout != 600) badEvent = true;
    if (dieAfter && sent > dieAfter) return procNotFound;
    if (swapAfter && sent > swapAfter) { table = swapped; swapAfter = 0; }
    OSType class = 0, id = 0;
    AEGetAttributePtr(event, keyEventClassAttr, typeType, NULL, &class, sizeof class, NULL);
    AEGetAttributePtr(event, keyEventIDAttr, typeType, NULL, &id, sizeof id, NULL);
    AEDesc object = {typeNull, NULL};
    bool ofTrack = false;
    OSType property = id;
    if (AEGetParamDesc(event, keyDirectObject, typeWildCard, &object) == noErr) property = propertyIn(&object, &ofTrack);
    AEDisposeDesc(&object);
    if (id == 'doex') property = 'doex';
    pid_t me = getpid();
    AEAddressDesc target = {typeNull, NULL};
    AECreateDesc(typeKernelProcessID, &me, sizeof me, &target);
    AECreateAppleEvent(kCoreEventClass, kAEAnswer, &target, kAutoGenerateReturnID, kAnyTransactionID, reply);
    AEDisposeDesc(&target);
    for (const Row *row = table; row->property; row++) {
        if (row->property != property || (class == 'core' && id == 'getd' && row->ofTrack != ofTrack)) continue;
        SInt32 number = (SInt32)row->number, error = -1728;
        OSType missing = 'msng';
        switch (row->kind) {
        case Text: AEPutParamPtr(reply, keyDirectObject, typeUTF8Text, row->text, (Size)strlen(row->text)); break;
        case Code: AEPutParamPtr(reply, keyDirectObject, typeEnumerated, &row->code, 4); break;
        case Class: AEPutParamPtr(reply, keyDirectObject, typeType, &row->code, 4); break;
        case Double: AEPutParamPtr(reply, keyDirectObject, typeIEEE64BitFloatingPoint, &row->number, 8); break;
        case Long: AEPutParamPtr(reply, keyDirectObject, typeSInt32, &number, 4); break;
        case True: AEPutParamPtr(reply, keyDirectObject, typeTrue, NULL, 0); break;
        case Missing: AEPutParamPtr(reply, keyDirectObject, typeType, &missing, 4); break;
        case Fails: AEPutParamPtr(reply, keyErrorNumber, typeSInt32, &error, 4); break;
        case Empty: break;
        }
        return noErr;
    }
    SInt32 error = -1728;
    AEPutParamPtr(reply, keyErrorNumber, typeSInt32, &error, 4);
    return noErr;
}

static char *ask(const char *name, const Row *rows, pid_t pid) {
    static char *text;
    static size_t length;
    free(text);
    text = NULL;
    table = rows;
    sent = 0;
    FILE *out = open_memstream(&text, &length);
    answer(out, name, pid);
    fclose(out);
    return text;
}

static void expect(const char *got, const char *want, const char *label) {
    checks++;
    if (strcmp(got, want) == 0) return;
    failures++;
    printf("FAIL %s\n  得到 %s\n  应为 %s\n", label, got, want);
}

int main(void) {
    const Row music[] = {
        {'pPlS', Code, 0, 0, 'kPSP', false}, {'doex', True, 0, 0, 0, false}, {'pMdK', Code, 0, 0, 'kVdV', true},
        {'pnam', Text, "引\"号\\与\n换行", 0, 0, true}, {'pArt', Text, "歌手🎵", 0, 0, true}, {'pAlb', Missing, 0, 0, 0, true},
        {'pDur', Double, 0, 239.5749969482422, 0, true}, {'pPos', Double, 0, 14.406999588012695, 0, false}, {0},
    };
    expect(ask("music", music, 42),
           "{\"title\":\"引\\\"号\\\\与\\u000a换行\",\"artist\":\"歌手🎵\",\"album\":null,\"duration\":239.57499694824219,"
           "\"elapsedTime\":14.406999588012695,\"playing\":true,\"playbackRate\":1,\"isMusicApp\":true,"
           "\"bundleIdentifier\":\"com.apple.Music\",\"isMusicVideo\":true}", "Apple Music 在放");
    expect(ask("music", music, 0), "null", "没带进程号不发事件");
    checks++;
    if (sent) { failures++; printf("FAIL 没带进程号发了 %d 条\n", sent); }
    for (int n = 1; n < 8; n++) {
        dieAfter = n;
        expect(ask("music", music, 42), "null", "Apple Music 读到一半退出");
    }
    dieAfter = 0;
    const Row stopped[] = {{'pPlS', Code, 0, 0, 'kPSS', false}, {0}};
    expect(ask("music", stopped, 42), "null", "Apple Music 停住");
    expect(ask("spotify", stopped, 42), "null", "Spotify 停住");
    const Row noTrack[] = {{'pPlS', Code, 0, 0, 'kPSp', false}, {'doex', Fails, 0, 0, 0, false}, {0}};
    expect(ask("music", noTrack, 42), "null", "Apple Music 没有曲目");
    const Row noKind[] = {
        {'pPlS', Code, 0, 0, 'kPSp', false}, {'doex', True, 0, 0, 0, false}, {'pMdK', Fails, 0, 0, 0, true},
        {'pnam', Text, "a", 0, 0, true}, {'pArt', Text, "b", 0, 0, true}, {'pAlb', Text, "", 0, 0, true},
        {'pDur', Double, 0, 100, 0, true}, {'pPos', Double, 0, 0, 0, false}, {0},
    };
    expect(ask("music", noKind, 42),
           "{\"title\":\"a\",\"artist\":\"b\",\"album\":\"\",\"duration\":100,\"elapsedTime\":0,\"playing\":false,\"playbackRate\":0,"
           "\"isMusicApp\":true,\"bundleIdentifier\":\"com.apple.Music\",\"isMusicVideo\":false}", "Apple Music 暂停、问不出媒体类型");

    const Row spotify[] = {
        {'pPlS', Code, 0, 0, 'kPSP', false}, {'spur', Text, "spotify:track:1", 0, 0, true}, {'pnam', Text, "一", 0, 0, true},
        {'pArt', Text, "甲", 0, 0, true}, {'pAlb', Text, "A", 0, 0, true}, {'pDur', Long, 0, 239575, 0, true},
        {'pPos', Double, 0, 3.5, 0, false}, {0},
    };
    const Row next[] = {
        {'pPlS', Code, 0, 0, 'kPSP', false}, {'spur', Text, "spotify:track:2", 0, 0, true}, {'pnam', Text, "二", 0, 0, true},
        {'pArt', Text, "乙", 0, 0, true}, {'pAlb', Text, "B", 0, 0, true}, {'pDur', Long, 0, 100000, 0, true},
        {'pPos', Double, 0, 0.25, 0, false}, {0},
    };
    const char *first = "{\"spotifyURI\":\"spotify:track:1\",\"title\":\"一\",\"artist\":\"甲\",\"album\":\"A\",\"duration\":239.57499999999999,"
        "\"elapsedTime\":3.5,\"playing\":true,\"playbackRate\":1,\"isMusicApp\":true,\"bundleIdentifier\":\"com.spotify.client\"}";
    const char *second = "{\"spotifyURI\":\"spotify:track:2\",\"title\":\"二\",\"artist\":\"乙\",\"album\":\"B\",\"duration\":100,"
        "\"elapsedTime\":0.25,\"playing\":true,\"playbackRate\":1,\"isMusicApp\":true,\"bundleIdentifier\":\"com.spotify.client\"}";
    expect(ask("spotify", spotify, 42), first, "Spotify 在放");
    swapped = next;
    for (int n = 1; n <= 6; n++) {
        swapAfter = n;
        expect(ask("spotify", spotify, 42), second, "Spotify 读到一半换歌:整份都是新歌的");
    }
    swapAfter = 0;
    const Row local[] = {
        {'pPlS', Code, 0, 0, 'kPSp', false}, {'spur', Fails, 0, 0, 0, true}, {'pnam', Text, "本地", 0, 0, true},
        {'pArt', Text, "", 0, 0, true}, {'pAlb', Text, "", 0, 0, true}, {'pDur', Missing, 0, 0, 0, true},
        {'pPos', Double, 0, 1, 0, false}, {0},
    };
    expect(ask("spotify", local, 42),
           "{\"spotifyURI\":null,\"title\":\"本地\",\"artist\":\"\",\"album\":\"\",\"duration\":0,\"elapsedTime\":1,\"playing\":false,"
           "\"playbackRate\":0,\"isMusicApp\":true,\"bundleIdentifier\":\"com.spotify.client\"}", "Spotify 问不出地址、没有时长");

    const Row vox[] = {
        {'pSta', Long, 0, 1, 0, false}, {'trNm', Text, "曲", 0, 0, false}, {'trAr', Missing, 0, 0, 0, false},
        {'trAl', Text, "碟", 0, 0, false}, {'pTtl', Double, 0, 200.5, 0, false}, {'trUr', Text, "file:///a.flac", 0, 0, false},
        {'trUd', Text, "u1", 0, 0, false}, {'pCrt', Double, 0, 9, 0, false}, {0},
    };
    expect(ask("vox", vox, 42),
           "{\"title\":\"曲\",\"artist\":\"\",\"album\":\"碟\",\"duration\":200.5,\"fileURL\":\"file:///a.flac\",\"uniqueID\":\"u1\","
           "\"elapsedTime\":9,\"playing\":true,\"playbackRate\":1,\"isMusicApp\":true,\"bundleIdentifier\":\"com.coppertino.Vox\"}", "VOX 在放");
    const Row voxIdle[] = {{'pSta', Long, 0, 2, 0, false}, {0}};
    expect(ask("vox", voxIdle, 42), "null", "VOX 别的状态");
    const Row voxUntitled[] = {{'pSta', Long, 0, 0, 0, false}, {'trNm', Text, "", 0, 0, false}, {0}};
    expect(ask("vox", voxUntitled, 42), "null", "VOX 没有歌名");

    const Row swinsian[] = {
        {'pPIS', Code, 0, 0, 'kPSp', false}, {'pnam', Text, "s", 0, 0, true}, {'SWTp', Fails, 0, 0, 0, true},
        {'pcls', Class, 0, 0, 'SLTK', true}, {'pPos', Long, 0, 12, 0, false}, {0},
    };
    expect(ask("swinsian", swinsian, 42),
           "{\"state\":\"paused\",\"title\":\"s\",\"path\":\"\",\"kind\":\"libraryTrack\",\"position\":12}", "Swinsian 暂停、问不出路径");

    const Row kaset[] = {{'info', Text, "{\"a\":1}", 0, 0, false}, {0}};
    const char *info = strstr(ask("kaset", kaset, 42), ",\"info\"");
    expect(info ? info : "(没有)", ",\"info\":\"{\\\"a\\\":1}\"}", "Kaset 原样交回");
    const Row none[] = {{0}};
    expect(ask("kaset", none, 42), "", "Kaset 没答回空串");
    expect(ask("nobody", music, 42), "", "不认的名字回空串");
    checks++;
    if (badEvent) { failures++; printf("FAIL 有事件没按进程号发、没带不重连或时限不对\n"); }

    if (failures) { printf("player-reader: %d / %d 条没过\n", failures, checks); return 1; }
    printf("player-reader: %d checks ALL PASS\n", checks);
    return 0;
}
