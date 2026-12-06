// StandChillow F1 — v8
// 数据落文件版：初始化建 txt，每个按钮实时写入，最后导出分享
// 主线程调用 Unity API（修掉 v5/v6 的 ExecutionEngineException）

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#import <mach/vm_region.h>
#include <setjmp.h>
#include <signal.h>

#pragma mark - il2cpp 签名

typedef void    *(*fn_domain_get)(void);
typedef void    *(*fn_thread_attach)(void *);
typedef void   **(*fn_domain_get_assemblies)(void *, size_t *);
typedef void    *(*fn_assembly_get_image)(void *);
typedef const char *(*fn_image_get_name)(void *);
typedef void    *(*fn_class_from_name)(void *, const char *, const char *);
typedef void    *(*fn_class_get_fields)(void *, void **);
typedef const char *(*fn_field_get_name)(void *);
typedef size_t   (*fn_field_get_offset)(void *);
typedef void    *(*fn_field_get_type)(void *);
typedef const char *(*fn_type_get_name)(void *);
typedef void    *(*fn_class_get_type)(void *);
typedef void    *(*fn_type_get_object)(void *);
typedef void    *(*fn_class_get_method_from_name)(void *, const char *, int);
typedef void    *(*fn_runtime_invoke)(void *, void *, void **, void **);
typedef size_t   (*fn_array_length)(void *);
typedef void    *(*fn_object_get_class)(void *);
typedef const char *(*fn_class_get_name)(void *);

#pragma mark - 全局

static uintptr_t gUnity = 0;
static NSMutableString *gLog = nil;
static UITextView *gTV = nil;
static NSString *gDumpPath = nil;
static NSUInteger gFileBytes = 0;
static const NSUInteger kMaxFileBytes = 4 * 1024 * 1024;   // 4MB 上限

typedef struct { float x, y, z; } V3;

static struct {
    void *domain, *clientImage, *coreImage, *objClass;
    void *pcClass, *botClass, *mcClass, *wcClass, *pmClass, *hitClass, *aimClass;
    void *tfClass, *camClass;
    fn_class_from_name cfn;
    fn_domain_get dg; fn_thread_attach ta; fn_domain_get_assemblies dga;
    fn_assembly_get_image agi; fn_image_get_name ign;
    fn_class_get_method_from_name cgmfn; fn_runtime_invoke invoke;
    fn_class_get_type cgt; fn_type_get_object tgo;
    fn_array_length alen; fn_object_get_class ogc; fn_class_get_name cgn;
    fn_class_get_fields cgf; fn_field_get_name fgn; fn_field_get_offset fgo;
    fn_field_get_type fgt; fn_type_get_name tgn;
} C;

static void L(NSString *fmt, ...);

#pragma mark - 崩溃保护

static sigjmp_buf gJmp;
static volatile int gGuarded = 0;
static NSString *gPhase = nil;

static void on_crash_signal(int sig) {
    if (gGuarded) {
        gGuarded = 0;
        siglongjmp(gJmp, sig ? sig : 1);
    }
    signal(sig, SIG_DFL);
    raise(sig);
}

static void install_crash_guard(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        signal(SIGSEGV, on_crash_signal);
        signal(SIGBUS,  on_crash_signal);
        signal(SIGILL,  on_crash_signal);
        signal(SIGFPE,  on_crash_signal);
        signal(SIGABRT, on_crash_signal);
    });
}

// 返回 YES = 正常跑完；NO = 捕获到崩溃
static BOOL guarded(NSString *phase, void (^blk)(void)) {
    install_crash_guard();
    sigjmp_buf outer;
    memcpy(&outer, &gJmp, sizeof(sigjmp_buf));
    int outerGuarded = gGuarded;
    NSString *outerPhase = gPhase;

    gPhase = phase;
    int r = sigsetjmp(gJmp, 1);
    if (r == 0) {
        gGuarded = 1;
        blk();
        gGuarded = outerGuarded;
        gPhase = outerPhase;
        memcpy(&gJmp, &outer, sizeof(sigjmp_buf));
        return YES;
    }
    L(@"!!! CRASH caught in [%@] signal=%d", phase, r);
    gGuarded = outerGuarded;
    gPhase = outerPhase;
    memcpy(&gJmp, &outer, sizeof(sigjmp_buf));
    return NO;
}

#pragma mark - 主线程执行

static void ensure_attach(void);
static void *find_method(void *klass, const char *name, int argc);
static void *method_ptr(void *klass, const char *name, int argc);

static void onMain(void (^block)(void)) {
    if ([NSThread isMainThread]) {
        ensure_attach();
        block();
        return;
    }
    dispatch_sync(dispatch_get_main_queue(), ^{
        ensure_attach();
        block();
    });
}

// 每个线程只需 attach 一次；用线程字典标记
static void ensure_attach(void) {
    static NSMutableSet<NSString *> *done = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ done = [NSMutableSet set]; });
    if (!C.ta || !C.domain) return;
    NSString *key = [NSString stringWithFormat:@"%p", [NSThread currentThread]];
    @synchronized (done) {
        if ([done containsObject:key]) return;
        [done addObject:key];
    }
    C.ta(C.domain);
}

#pragma mark - 日志（屏幕 + 文件）

static void openDumpFile(void) {
    if (gDumpPath) return;
    NSString *dir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!dir) dir = NSTemporaryDirectory();
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"MMdd_HHmmss";
    NSString *name = [NSString stringWithFormat:@"f1_dump_%@.txt", [df stringFromDate:[NSDate date]]];
    gDumpPath = [dir stringByAppendingPathComponent:name];
    [[NSString stringWithFormat:@"# F1 v8 dump  %@\n# 设备 %@ / iOS %@\n\n",
       [NSDate date], [[UIDevice currentDevice] model], [[UIDevice currentDevice] systemVersion]]
     writeToFile:gDumpPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    gFileBytes = 0;
}

static void appendToFile(NSString *text) {
    if (!gDumpPath || gFileBytes > kMaxFileBytes) return;
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:gDumpPath];
    if (!fh) return;
    @try {
        [fh seekToEndOfFile];
        NSData *d = [text dataUsingEncoding:NSUTF8StringEncoding];
        [fh writeData:d];
        gFileBytes += d.length;
    } @catch (NSException *e) {
    } @finally {
        [fh closeFile];
    }
}

static void L(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (!gLog) gLog = [NSMutableString new];
    [gLog appendFormat:@"%@\n", s];
    appendToFile([s stringByAppendingString:@"\n"]);
}

static void flush(void) {
    NSString *snapshot = gLog ? [gLog copy] : @"";
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gTV) {
            gTV.text = snapshot;
            if (snapshot.length > 0)
                [gTV scrollRangeToVisible:NSMakeRange(snapshot.length - 1, 1)];
        }
    });
}

#pragma mark - 初始化上下文

static int ctx_init(void) {
    memset(&C, 0, sizeof(C));
    C.dg    = (fn_domain_get)dlsym(RTLD_DEFAULT, "il2cpp_domain_get");
    C.ta    = (fn_thread_attach)dlsym(RTLD_DEFAULT, "il2cpp_thread_attach");
    C.dga   = (fn_domain_get_assemblies)dlsym(RTLD_DEFAULT, "il2cpp_domain_get_assemblies");
    C.agi   = (fn_assembly_get_image)dlsym(RTLD_DEFAULT, "il2cpp_assembly_get_image");
    C.ign   = (fn_image_get_name)dlsym(RTLD_DEFAULT, "il2cpp_image_get_name");
    C.cfn   = (fn_class_from_name)dlsym(RTLD_DEFAULT, "il2cpp_class_from_name");
    C.cgmfn = (fn_class_get_method_from_name)dlsym(RTLD_DEFAULT, "il2cpp_class_get_method_from_name");
    C.invoke= (fn_runtime_invoke)dlsym(RTLD_DEFAULT, "il2cpp_runtime_invoke");
    C.cgt   = (fn_class_get_type)dlsym(RTLD_DEFAULT, "il2cpp_class_get_type");
    C.tgo   = (fn_type_get_object)dlsym(RTLD_DEFAULT, "il2cpp_type_get_object");
    C.alen  = (fn_array_length)dlsym(RTLD_DEFAULT, "il2cpp_array_length");
    C.ogc   = (fn_object_get_class)dlsym(RTLD_DEFAULT, "il2cpp_object_get_class");
    C.cgn   = (fn_class_get_name)dlsym(RTLD_DEFAULT, "il2cpp_class_get_name");
    C.cgf   = (fn_class_get_fields)dlsym(RTLD_DEFAULT, "il2cpp_class_get_fields");
    C.fgn   = (fn_field_get_name)dlsym(RTLD_DEFAULT, "il2cpp_field_get_name");
    C.fgo   = (fn_field_get_offset)dlsym(RTLD_DEFAULT, "il2cpp_field_get_offset");
    C.fgt   = (fn_field_get_type)dlsym(RTLD_DEFAULT, "il2cpp_field_get_type");
    C.tgn   = (fn_type_get_name)dlsym(RTLD_DEFAULT, "il2cpp_type_get_name");
    if (!C.dg || !C.dga || !C.cfn) return 0;

    __block void *dom = NULL;
    onMain(^{ dom = C.dg(); });
    if (!dom) return 0;
    C.domain = dom;
    if (C.ta) onMain(^{ C.ta(dom); });

    __block size_t n = 0; __block void **asms = NULL;
    onMain(^{ asms = C.dga(dom, &n); });
    for (size_t i = 0; i < n; i++) {
        void *img = C.agi ? C.agi(asms[i]) : NULL;
        const char *nm = (img && C.ign) ? C.ign(img) : NULL;
        if (!nm) continue;
        if (!C.clientImage && !strcmp(nm, "Chillow.StandChillow.Client.dll")) C.clientImage = img;
        if (!C.coreImage   && !strcmp(nm, "UnityEngine.CoreModule.dll"))   C.coreImage = img;
    }
    if (!C.clientImage) return 0;

    void *ci = C.clientImage, *ui = C.coreImage;
    C.pcClass  = C.cfn(ci, "Chillow.StandChillow.Player", "PlayerController");
    C.mcClass  = C.cfn(ci, "Chillow.StandChillow.Player.Movement", "MovementController");
    C.wcClass  = C.cfn(ci, "Chillow.StandChillow.Inventory", "WeaponController");
    C.pmClass  = C.cfn(ci, "Chillow.StandChillow.Player", "PlayerManager");
    C.botClass = C.cfn(ci, "Chillow.StandChillow.Bots.Core", "BotPlayerController");
    C.hitClass = C.cfn(ci, "Chillow.StandChillow.Player.Hit", "PlayerHitController");
    C.aimClass = C.cfn(ci, "Chillow.StandChillow.Player.Aim", "AimController");
    if (ui) {
        C.objClass = C.cfn(ui, "UnityEngine", "Object");
        C.tfClass  = C.cfn(ui, "UnityEngine", "Transform");
        C.camClass = C.cfn(ui, "UnityEngine", "Camera");
    }
    return C.pcClass != NULL;
}

#pragma mark - Unity 取值

static void *call_noarg(void *klass, const char *name, void *obj) {
    void *p = method_ptr(klass, name, 0);
    if (!p) return NULL;
    __block void *r = NULL;
    onMain(^{
        typedef void *(*F)(void *);
        r = ((F)p)(obj);
    });
    return r;
}

// 调 get_position 之类返回 Vector3 的方法
static int call_v3(void *klass, const char *name, void *obj, V3 *out) {
    void *p = method_ptr(klass, name, 0);
    if (!p) return 0;
    __block V3 v = {0,0,0};
    onMain(^{
        typedef V3 (*F)(void *);
        v = ((F)p)(obj);
    });
    *out = v;
    return 1;
}

// 调带一个 Vector3 参数的方法（WorldToScreenPoint）
static int call_w2s(void *cam, V3 world, V3 *out) {
    void *p = method_ptr(C.camClass, "WorldToScreenPoint", 1);
    if (!p || !cam) return 0;
    __block V3 v = {0,0,0};
    onMain(^{
        typedef V3 (*F)(void *, V3);
        v = ((F)p)(cam, world);
    });
    *out = v;
    return 1;
}

typedef void *(*fn_class_get_parent)(void *);

// 取方法的原生函数地址（MethodInfo 第一个字段就是 methodPointer）
static void *method_ptr(void *klass, const char *name, int argc) {
    void *m = find_method(klass, name, argc);
    if (!m) return NULL;
    void *p = *(void **)m;
    return p;
}

// 沿继承链找方法（get_transform 在 Component 上）
static void *find_method(void *klass, const char *name, int argc) {
    if (!klass || !C.cgmfn) return NULL;
    fn_class_get_parent gp = (fn_class_get_parent)dlsym(RTLD_DEFAULT, "il2cpp_class_get_parent");
    void *k = klass;
    for (int depth = 0; k && depth < 8; depth++) {
        void *m = C.cgmfn(k, name, argc);
        if (m && *(void **)m) return m;
        k = gp ? gp(k) : NULL;
    }
    return NULL;
}

// 调返回 float 的方法（get_fieldOfView）
static int call_float(void *klass, const char *name, void *obj, float *out) {
    void *p = method_ptr(klass, name, 0);
    if (!p) return 0;
    __block float v = 0;
    onMain(^{
        typedef float (*F)(void *);
        v = ((F)p)(obj);
    });
    *out = v;
    return 1;
}

static void *camera_main(void) {
    return call_noarg(C.camClass, "get_main", NULL);
}

static NSString *il2str(void *s) {
    if (!s) return nil;
    int32_t len = *(int32_t *)((char *)s + 16);
    if (len <= 0 || len > 256) return nil;
    const uint16_t *ch = (const uint16_t *)((char *)s + 20);
    return [[NSString alloc] initWithCharacters:(const unichar *)ch length:len];
}

#pragma mark - 玩家枚举

#define MAX_PLAYERS 24

typedef struct {
    void *pc;        // PlayerController*
    void *mc;        // MovementController*
    void *tf;        // Transform*
    V3    pos;
    int   posOK;
    uint8_t team;
    int   isBot;
    char  name[64];
} PlayerSnap;

static PlayerSnap gPlayers[MAX_PLAYERS];
static int gPlayerCount = 0;

static int snapshot_players(void) {
    gPlayerCount = 0;
    if (!C.pcClass) return 0;

    uint64_t tPlayer = (uint64_t)C.pcClass;
    uint64_t tBot    = (uint64_t)C.botClass;
    mach_port_t task = mach_task_self();
    vm_address_t addr = 0;
    vm_size_t size = 0;
    natural_t depth = 0;
    vm_region_submap_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
    int regions = 0;
    int rawHits = 0;

    while (vm_region_recurse_64(task, &addr, &size, &depth,
                                (vm_region_recurse_info_t)&info, &count) == KERN_SUCCESS) {
        if (info.is_submap) { depth++; continue; }
        regions++;
        BOOL rw = (info.protection & VM_PROT_READ) && (info.protection & VM_PROT_WRITE);
        if (rw && size > 0 && size < (256ull << 20)) {
            uint8_t *base = (uint8_t *)addr;
            uint8_t *endp = base + size;
            for (uint8_t *q = base; q + 0x200 <= endp; q += 8) {
                uint64_t kv = *(uint64_t *)q;
                if (kv != tPlayer && kv != tBot) continue;
                rawHits++;
                if (gPlayerCount >= MAX_PLAYERS) break;
                char *pc = (char *)q;
                // 验证：名字或队伍必须合理
                uint8_t team = *(uint8_t *)(pc + 0x79);
                void *nameObj = *(void **)(pc + 0x160);
                NSString *nm = il2str(nameObj);
                void *mc = *(void **)(pc + 0xe8);
                BOOL teamOK = (team <= 3);
                BOOL nameOK = (nm != nil) || (nameObj == NULL);
                if (!teamOK) continue;
                if (!nameOK) continue;
                // 已经是同一对象？
                BOOL dup = NO;
                for (int k = 0; k < gPlayerCount; k++)
                    if (gPlayers[k].pc == (void *)pc) { dup = YES; break; }
                if (dup) continue;

                PlayerSnap *pp = &gPlayers[gPlayerCount];
                memset(pp, 0, sizeof(*pp));
                pp->pc = pc;
                pp->team = team;
                pp->isBot = (kv == tBot) ? 1 : 0;
                pp->mc = mc;
                if (nm) {
                    const char *u = [nm UTF8String];
                    if (u) strncpy(pp->name, u, sizeof(pp->name) - 1);
                }
                if (mc) {
                    void *tf = *(void **)((char *)mc + 0x70);
                    pp->tf = tf;
                    if (tf) pp->posOK = call_v3(C.tfClass, "get_position", tf, &pp->pos);
                }
                gPlayerCount++;
            }
        }
        addr += size;
        count = VM_REGION_SUBMAP_INFO_COUNT_64;
        if (regions > 6000) break;
    }
    L(@"[scan] regions=%d rawHits=%d accepted=%d", regions, rawHits, gPlayerCount);
    return gPlayerCount;
}

#pragma mark - ESP 绘制层

@interface ESPView : UIView
@end

static ESPView *gESP = nil;
static CADisplayLink *gLink = nil;
static BOOL gESPOn = NO;
static int gESPDrawn = 0;
static float gFOVUser = 0;

@implementation ESPView
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        self.userInteractionEnabled = NO;
        self.opaque = NO;
    }
    return self;
}
- (void)drawRect:(CGRect)rect {
    if (!gESPOn) return;
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    CGRect scr = self.bounds;
    void *cam = camera_main();
    if (!cam) return;

    gESPDrawn = 0;
    for (int i = 0; i < gPlayerCount; i++) {
        PlayerSnap *p = &gPlayers[i];
        if (!p->posOK) continue;
        V3 sp;
        if (!call_w2s(cam, p->pos, &sp)) continue;
        if (sp.z <= 0.0f) continue;                     // 背面
        float sx = sp.x;
        float sy = (float)scr.size.height - sp.y;        // Unity 原点左下
        if (sx < -200 || sx > scr.size.width + 200) continue;
        if (sy < -200 || sy > scr.size.height + 200) continue;

        // 用距离估算框高
        float dist = 0;
        V3 camPos = {0,0,0};
        void *camTf = call_noarg(C.camClass, "get_transform", cam);
        if (camTf) call_v3(C.tfClass, "get_position", camTf, &camPos);
        float dx = p->pos.x - camPos.x, dy = p->pos.y - camPos.y, dz = p->pos.z - camPos.z;
        dist = sqrtf(dx*dx + dy*dy + dz*dz);
        float h = 1800.0f / (dist + 1.0f);
        if (h < 12) h = 12;
        if (h > 300) h = 300;
        float w = h * 0.45f;

        BOOL enemy = (p->team != 0);
        UIColor *col = enemy
            ? [UIColor colorWithRed:1.0 green:0.25 blue:0.25 alpha:0.95]
            : [UIColor colorWithRed:0.3 green:1.0 blue:0.4 alpha:0.95];
        CGContextSetStrokeColorWithColor(ctx, col.CGColor);
        CGContextSetLineWidth(ctx, 1.5);
        CGContextStrokeRect(ctx, CGRectMake(sx - w/2, sy - h, w, h));

        // 名字
        NSString *label = [NSString stringWithFormat:@"%s  %.0fm", p->name, dist];
        [label drawAtPoint:CGPointMake(sx - w/2, sy - h - 14)
            withAttributes:@{ NSFontAttributeName: [UIFont boldSystemFontOfSize:10],
                              NSForegroundColorAttributeName: col }];
        gESPDrawn++;
    }
}
@end

static NSTimer *gESPTimer = nil;
static int gESPFrames = 0;

static void esp_tick(void) {
    if (!gESPOn) return;
    gESPFrames++;
    // 玩家列表每 10 帧刷新一次（FindObjectsOfType 较重）
    if (gESPFrames % 10 == 1) snapshot_players();
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gESP) [gESP setNeedsDisplay];
    });
}

static void esp_start(void) {
    if (gESPTimer) return;
    gESPOn = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        gESPTimer = [NSTimer scheduledTimerWithTimeInterval:1.0/30.0 repeats:YES block:^(NSTimer *t) {
            if (!gESPOn) { [t invalidate]; gESPTimer = nil; return; }
            dispatch_async(dispatch_get_global_queue(0, 0), ^{ esp_tick(); });
        }];
    });
}

static void esp_stop(void) {
    gESPOn = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        [gESPTimer invalidate];
        gESPTimer = nil;
        if (gESP) [gESP setNeedsDisplay];
    });
}

#pragma mark - 面板

@interface F1Panel : UIViewController
@end

@implementation F1Panel

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.99];
    CGRect r = self.view.bounds;

    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(12, 40, 300, 24)];
    t.text = @"StandChillow F1 · v8";
    t.textColor = UIColor.whiteColor;
    t.font = [UIFont boldSystemFontOfSize:17];
    [self.view addSubview:t];

    gTV = [[UITextView alloc] initWithFrame:CGRectMake(6, 70, r.size.width - 12, r.size.height - 180)];
    gTV.backgroundColor = [UIColor colorWithWhite:0.11 alpha:1];
    gTV.textColor = [UIColor colorWithRed:0.5 green:1 blue:0.62 alpha:1];
    gTV.font = [UIFont fontWithName:@"Menlo" size:9];
    gTV.editable = NO;
    gTV.text = gLog ?: @"";
    [self.view addSubview:gTV];

    NSArray<NSString *> *names = @[@"初始化", @"玩家", @"字段PC", @"字段子", @"Bot字段",
                                   @"ESP", @"FOV90", @"FOV130", @"自瞄角", @"导出", @"关闭"];
    CGFloat w = 62, h = 38, gap = 4;
    for (NSInteger i = 0; i < names.count; i++) {
        NSInteger row = i / 6, col = i % 6;
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.frame = CGRectMake(6 + col * (w + gap), r.size.height - 148 + row * (h + gap), w, h);
        [b setTitle:names[i] forState:UIControlStateNormal];
        [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:11];
        b.backgroundColor = [UIColor colorWithWhite:0.22 alpha:1];
        b.layer.cornerRadius = 6;
        b.tag = i;
        [b addTarget:self action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:b];
    }

    UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(10, r.size.height - 36, r.size.width - 20, 30)];
    hint.font = [UIFont systemFontOfSize:9];
    hint.textColor = [UIColor colorWithWhite:0.55 alpha:1];
    hint.numberOfLines = 2;
    hint.text = gDumpPath ? [@"文件: " stringByAppendingString:[gDumpPath lastPathComponent]] : @"未创建文件，先点初始化";
    hint.tag = 0xF2;
    [self.view addSubview:hint];
}

- (void)tap:(UIButton *)b {
    NSInteger tag = b.tag;
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        [self run:tag];
        flush();
    });
}

- (void)updateHint {
    dispatch_async(dispatch_get_main_queue(), ^{
        UILabel *l = (UILabel *)[self.view viewWithTag:0xF2];
        if (l && gDumpPath) {
            l.text = [NSString stringWithFormat:@"文件: %@  (%lu KB)",
                      [gDumpPath lastPathComponent], (unsigned long)(gFileBytes / 1024)];
        }
    });
}

- (void)runInner:(NSInteger)tag {
    switch (tag) {
        case 0: {   // 初始化 —— 建文件
            [gLog setString:@""];
            openDumpFile();
            L(@"=== INIT %@ ===", [NSDate date]);
            L(@"dump_file=%s", [gDumpPath UTF8String]);
            int ok = ctx_init();
            L(@"ctx_init=%d", ok);
            L(@"domain=%p client=%p core=%p obj=%p", C.domain, C.clientImage, C.coreImage, C.objClass);
            L(@"pc=%p bot=%p mc=%p wc=%p pm=%p hit=%p aim=%p", C.pcClass, C.botClass, C.mcClass, C.wcClass, C.pmClass, C.hitClass, C.aimClass);
            L(@"tf=%p cam=%p", C.tfClass, C.camClass);
            ensure_attach();
            L(@"main_thread_attached=yes");
            L(@"invoke=%p cgmfn=%p alen=%p cgf=%p", C.invoke, C.cgmfn, C.alen, C.cgf);
            // 相机（分步保护）
            __block void *cam = NULL;
            guarded(@"camera_main", ^{ cam = camera_main(); });
            L(@"camera_main=%p", cam);
            if (cam) {
                guarded(@"get_fieldOfView", ^{
                    float fov = 0;
                    if (call_float(C.camClass, "get_fieldOfView", cam, &fov))
                        L(@"camera.fov=%.2f", fov);
                    else
                        L(@"camera.fov 读取失败");
                });
                __block void *ctf = NULL;
                guarded(@"get_transform", ^{ ctf = call_noarg(C.camClass, "get_transform", cam); });
                L(@"camera.transform=%p", ctf);
                if (ctf) {
                    guarded(@"cam_get_position", ^{
                        V3 cp = {0,0,0};
                        if (call_v3(C.tfClass, "get_position", ctf, &cp))
                            L(@"camera.pos=%.3f,%.3f,%.3f", cp.x, cp.y, cp.z);
                    });
                }
            }
            [self updateHint];
            break;
        }
        case 1: {   // 玩家列表
            L(@"\n=== PLAYERS ===");
            int n = snapshot_players();
            L(@"count=%d", n);
            for (int i = 0; i < gPlayerCount; i++) {
                PlayerSnap *p = &gPlayers[i];
                L(@"[%d] bot=%d pc=%p mc=%p tf=%p team=%u name=%s posOK=%d pos=%.2f,%.2f,%.2f",
                  i, p->isBot, p->pc, p->mc, p->tf, p->team, p->name, p->posOK,
                  p->pos.x, p->pos.y, p->pos.z);
            }
            break;
        }
        case 2: {   // PlayerController 字段值
            L(@"\n=== FIELDS PlayerController ===");
            if (!C.pcClass) { L(@"no class"); break; }
            int np = snapshot_players();
            void *sample = np > 0 ? gPlayers[0].pc : NULL;
            L(@"sample=%p players=%d", sample, np);
            void *it = NULL, *f;
            while ((f = C.cgf(C.pcClass, &it)) != NULL) {
                const char *fn = C.fgn(f);
                size_t off = C.fgo(f);
                const char *tn = "?";
                void *ty = C.fgt ? C.fgt(f) : NULL;
                if (ty && C.tgn) tn = C.tgn(ty);
                if (sample) {
                    char *base = (char *)sample + off;
                    uint32_t raw = *(uint32_t *)base;
                    L(@"  +0x%-4zx %-34s %-14s raw=0x%08X", off, tn, fn ? fn : "?", raw);
                } else {
                    L(@"  +0x%-4zx %-34s %s", off, tn, fn ? fn : "?");
                }
            }
            break;
        }
        case 3: {   // 子对象字段值
            if (!C.pcClass) { L(@"no class"); break; }
            int np = snapshot_players();
            void *sample = np > 0 ? gPlayers[0].pc : NULL;
            L(@"\n=== FIELDS MovementController (sample=%p) ===", sample);
            void *mc = sample ? *(void **)((char *)sample + 0xe8) : NULL;
            L(@"mc=%p", mc);
            if (mc && C.mcClass) {
                void *it = NULL, *f;
                while ((f = C.cgf(C.mcClass, &it)) != NULL) {
                    size_t off = C.fgo(f);
                    const char *fn = C.fgn(f);
                    char *base = (char *)mc + off;
                    uint32_t raw = *(uint32_t *)base;
                    float fv = *(float *)base;
                    L(@"  mc+0x%-4zx %-12s raw=0x%08X f=%.4f", off, fn ? fn : "?", raw, fv);
                }
            }
            L(@"\n=== FIELDS WeaponController ===");
            void *wc = sample ? *(void **)((char *)sample + 0xd8) : NULL;
            L(@"wc=%p", wc);
            if (wc && C.wcClass) {
                void *it = NULL, *f;
                while ((f = C.cgf(C.wcClass, &it)) != NULL) {
                    size_t off = C.fgo(f);
                    const char *fn = C.fgn(f);
                    char *base = (char *)wc + off;
                    uint32_t raw = *(uint32_t *)base;
                    float fv = *(float *)base;
                    L(@"  wc+0x%-4zx %-12s raw=0x%08X f=%.4f", off, fn ? fn : "?", raw, fv);
                }
            }
            L(@"\n=== FIELDS AimController ===");
            void *aim = sample ? *(void **)((char *)sample + 0xd0) : NULL;
            L(@"aim=%p", aim);
            if (aim && C.aimClass) {
                void *it = NULL, *f;
                while ((f = C.cgf(C.aimClass, &it)) != NULL) {
                    size_t off = C.fgo(f);
                    const char *fn = C.fgn(f);
                    char *base = (char *)aim + off;
                    uint32_t raw = *(uint32_t *)base;
                    float fv = *(float *)base;
                    L(@"  aim+0x%-4zx %-12s raw=0x%08X f=%.4f", off, fn ? fn : "?", raw, fv);
                }
            }
            break;
        }
        case 4: {    // Bot 字段
            L(@"\n=== FIELDS BotPlayerController ===");
            if (!C.botClass) { L(@"no bot class"); break; }
            int np = snapshot_players();
            void *sample = NULL;
            for (int i = 0; i < np; i++) if (gPlayers[i].isBot) { sample = gPlayers[i].pc; break; }
            L(@"sample_bot=%p accepted=%d", sample, np);
            void *it = NULL, *f;
            while ((f = C.cgf(C.botClass, &it)) != NULL) {
                size_t off = C.fgo(f);
                const char *fn = C.fgn(f);
                const char *tn = "?";
                void *ty = C.fgt ? C.fgt(f) : NULL;
                if (ty && C.tgn) tn = C.tgn(ty);
                if (sample) {
                    uint32_t raw = *(uint32_t *)((char *)sample + off);
                    L(@"  +0x%-4zx %-30s %-14s raw=0x%08X", off, tn, fn ? fn : "?", raw);
                } else {
                    L(@"  +0x%-4zx %-30s %s", off, tn, fn ? fn : "?");
                }
            }
            break;
        }
        case 5: {   // ESP 开关
            if (gESPOn) {
                esp_stop();
                L(@"\n=== ESP OFF ===");
            } else {
                esp_start();
                L(@"\n=== ESP ON ===");
            }
            break;
        }
        case 6: {   // FOV 90
            void *cam = camera_main();
            L(@"\n=== FOV -> 90 (cam=%p) ===", cam);
            if (cam) {
                void *p = method_ptr(C.camClass, "set_fieldOfView", 1);
                if (p) {
                    onMain(^{
                        typedef void (*F)(void *, float);
                        ((F)p)(cam, 90.0f);
                    });
                    float chk = 0;
                    call_float(C.camClass, "get_fieldOfView", cam, &chk);
                    L(@"set 90 -> readback %.2f", chk);
                } else L(@"no setter");
            }
            break;
        }
        case 7: {   // FOV 130
            void *cam = camera_main();
            L(@"\n=== FOV -> 130 ===");
            if (cam) {
                void *p = method_ptr(C.camClass, "set_fieldOfView", 1);
                if (p) {
                    onMain(^{
                        typedef void (*F)(void *, float);
                        ((F)p)(cam, 130.0f);
                    });
                    float chk = 0;
                    call_float(C.camClass, "get_fieldOfView", cam, &chk);
                    L(@"set 130 -> readback %.2f", chk);
                }
            }
            break;
        }
        case 8: {   // 读自瞄角度
            L(@"\n=== AIM ANGLES ===");
            int np = snapshot_players();
            for (int i = 0; i < np && i < 4; i++) {
                void *aim = gPlayers[i].pc ? *(void **)((char *)gPlayers[i].pc + 0xd0) : NULL;
                if (!aim) { L(@"[%d] no aim", i); continue; }
                V3 hd = {0,0,0};
                if (call_v3(C.aimClass, "get__headDirectiveAngles", aim, &hd)) {
                    L(@"[%d] headDir=%.2f,%.2f,%.2f", i, hd.x, hd.y, hd.z);
                } else {
                    // 直接读偏移
                    V3 *p = (V3 *)((char *)aim + 0xb8);
                    L(@"[%d] raw@0xb8=%.2f,%.2f,%.2f", i, p->x, p->y, p->z);
                }
            }
            break;
        }
        case 9: {   // 导出
            if (!gDumpPath) {
                L(@"\n没有文件（先点初始化）");
                break;
            }
            L(@"\n=== EXPORT %s ===", [gDumpPath UTF8String]);
            __weak F1Panel *weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                NSURL *url = [NSURL fileURLWithPath:gDumpPath];
                UIActivityViewController *vc = [[UIActivityViewController alloc]
                    initWithActivityItems:@[url] applicationActivities:nil];
                if (vc.popoverPresentationController) {
                    vc.popoverPresentationController.sourceView = weakSelf.view;
                    vc.popoverPresentationController.sourceRect =
                        CGRectMake(weakSelf.view.bounds.size.width/2, 80, 1, 1);
                }
                [weakSelf presentViewController:vc animated:YES completion:nil];
            });
            break;
        }
        default: {
            __weak F1Panel *weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf dismissViewControllerAnimated:YES completion:nil];
            });
            return;
        }
    }
}

- (void)run:(NSInteger)tag {
    NSString *ph = [NSString stringWithFormat:@"btn%ld", (long)tag];
    guarded(ph, ^{ [self runInner:tag]; });
    flush();
}
@end

#pragma mark - 窗口

@interface F1HostVC : UIViewController
@end
@implementation F1HostVC
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskAllButUpsideDown; }
- (BOOL)prefersStatusBarHidden { return YES; }
@end

@interface F1Window : UIWindow
@end
@implementation F1Window
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *v = [super hitTest:point withEvent:event];
    if (v == self || v == self.rootViewController.view) return nil;   // 穿透
    if (v == gESP) return nil;
    return v;
}
@end

static F1Window *gWin = nil;
static UIButton *gFab = nil;

@interface F1Launcher : NSObject
+ (instancetype)shared;
- (void)open;
@end
@implementation F1Launcher
+ (instancetype)shared {
    static F1Launcher *o; static dispatch_once_t once;
    dispatch_once(&once, ^{ o = [F1Launcher new]; });
    return o;
}
- (void)open {
    if (!gWin.rootViewController || gWin.rootViewController.presentedViewController) return;
    F1Panel *p = [F1Panel new];
    p.modalPresentationStyle = UIModalPresentationFullScreen;
    [gWin.rootViewController presentViewController:p animated:YES completion:nil];
}
@end

static void show_fab(void) {
    UIWindowScene *scene = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if ([s isKindOfClass:UIWindowScene.class]) { scene = (UIWindowScene *)s; break; }
    }
    if (!scene) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)NSEC_PER_SEC),
                       dispatch_get_main_queue(), ^{ show_fab(); });
        return;
    }
    if (!gWin) {
        gWin = [[F1Window alloc] initWithWindowScene:scene];
        gWin.windowLevel = UIWindowLevelAlert + 1;
        gWin.backgroundColor = UIColor.clearColor;
        gWin.rootViewController = [F1HostVC new];
    }
    if (!gESP) {
        gESP = [[ESPView alloc] initWithFrame:gWin.bounds];
        gESP.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [gWin.rootViewController.view addSubview:gESP];
    }
    if (!gFab) {
        gFab = [UIButton buttonWithType:UIButtonTypeSystem];
        gFab.frame = CGRectMake(8, 8, 40, 40);
        [gFab setTitle:@"F1" forState:UIControlStateNormal];
        [gFab setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        gFab.titleLabel.font = [UIFont boldSystemFontOfSize:13];
        gFab.backgroundColor = [UIColor colorWithRed:0.9 green:0.15 blue:0.15 alpha:0.55];
        gFab.layer.cornerRadius = 20;
        [gFab addTarget:[F1Launcher shared] action:@selector(open) forControlEvents:UIControlEventTouchUpInside];
        [gWin.rootViewController.view addSubview:gFab];
    }
    gWin.hidden = NO;
}

__attribute__((constructor))
static void f1_init(void) {
    L(@"v8 loaded pid=%d", getpid());
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        uint32_t n = _dyld_image_count();
        for (uint32_t i = 0; i < n; i++) {
            const char *nm = _dyld_get_image_name(i);
            if (nm && strstr(nm, "UnityFramework")) { gUnity = (uintptr_t)_dyld_get_image_header(i); break; }
        }
        L(@"UnityFramework = %p", (void *)gUnity);
        show_fab();
    });
}
