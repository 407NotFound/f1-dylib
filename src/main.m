// StandChillow F1 — v4
// 目标：拿到 PlayerController 实例 → 读队伍/名字/坐标 → 验证字段偏移
// 手段：UnityEngine.Object.FindObjectsOfType(Type)，纯 il2cpp API，不需要 inline hook

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>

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
typedef void    *(*fn_class_get_methods)(void *, void **);
typedef const char *(*fn_method_get_name)(void *);
typedef uint32_t (*fn_method_get_param_count)(void *);
typedef void    *(*fn_class_get_method_from_name)(void *, const char *, int);

static uintptr_t gUnity = 0;
static NSMutableString *gLog = nil;
static UITextView *gTV = nil;

static void L(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSLog(@"[F1] %@", s);
    if (!gLog) gLog = [NSMutableString new];
    [gLog appendFormat:@"%@\n", s];
}
static void pump(void) {
    dispatch_sync(dispatch_get_main_queue(), ^{ if (gTV) gTV.text = gLog ?: @""; });
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
}
static uintptr_t unity_base(void) {
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *nm = _dyld_get_image_name(i);
        if (nm && strstr(nm, "UnityFramework")) return (uintptr_t)_dyld_get_image_header(i);
    }
    return 0;
}

#pragma mark - 上下文

typedef struct {
    void *domain, *clientImage, *coreImage;
    void *pcClass, *objClass;           // PlayerController / UnityEngine.Object
    fn_class_from_name cfn;
    fn_domain_get dg;
    fn_thread_attach ta;
    fn_domain_get_assemblies dga;
    fn_assembly_get_image agi;
    fn_image_get_name ign;
    fn_class_get_method_from_name cgmfn;
    fn_runtime_invoke invoke;
    fn_type_get_object tgo;
    fn_class_get_type cgt;
    fn_array_length alen;
    fn_object_get_class ogc;
    fn_class_get_name cgn;
} Ctx;

static Ctx gCtx;

static int ctx_init(void) {
    memset(&gCtx, 0, sizeof(gCtx));
    gCtx.dg      = (fn_domain_get)dlsym(RTLD_DEFAULT, "il2cpp_domain_get");
    gCtx.ta      = (fn_thread_attach)dlsym(RTLD_DEFAULT, "il2cpp_thread_attach");
    gCtx.dga     = (fn_domain_get_assemblies)dlsym(RTLD_DEFAULT, "il2cpp_domain_get_assemblies");
    gCtx.agi     = (fn_assembly_get_image)dlsym(RTLD_DEFAULT, "il2cpp_assembly_get_image");
    gCtx.ign     = (fn_image_get_name)dlsym(RTLD_DEFAULT, "il2cpp_image_get_name");
    gCtx.cfn     = (fn_class_from_name)dlsym(RTLD_DEFAULT, "il2cpp_class_from_name");
    gCtx.cgmfn   = (fn_class_get_method_from_name)dlsym(RTLD_DEFAULT, "il2cpp_class_get_method_from_name");
    gCtx.invoke  = (fn_runtime_invoke)dlsym(RTLD_DEFAULT, "il2cpp_runtime_invoke");
    gCtx.tgo     = (fn_type_get_object)dlsym(RTLD_DEFAULT, "il2cpp_type_get_object");
    gCtx.cgt     = (fn_class_get_type)dlsym(RTLD_DEFAULT, "il2cpp_class_get_type");
    gCtx.alen    = (fn_array_length)dlsym(RTLD_DEFAULT, "il2cpp_array_length");
    gCtx.ogc     = (fn_object_get_class)dlsym(RTLD_DEFAULT, "il2cpp_object_get_class");
    gCtx.cgn     = (fn_class_get_name)dlsym(RTLD_DEFAULT, "il2cpp_class_get_name");

    if (!gCtx.dg || !gCtx.dga || !gCtx.cfn) return 0;
    gCtx.domain = gCtx.dg();
    if (!gCtx.domain) return 0;
    if (gCtx.ta) gCtx.ta(gCtx.domain);

    size_t n = 0;
    void **asms = gCtx.dga(gCtx.domain, &n);
    for (size_t i = 0; i < n; i++) {
        void *img = gCtx.agi ? gCtx.agi(asms[i]) : NULL;
        const char *nm = (img && gCtx.ign) ? gCtx.ign(img) : NULL;
        if (!nm) continue;
        if (!gCtx.clientImage && strcmp(nm, "Chillow.StandChillow.Client.dll") == 0) gCtx.clientImage = img;
        if (!gCtx.coreImage && strcmp(nm, "UnityEngine.CoreModule.dll") == 0) gCtx.coreImage = img;
    }
    if (!gCtx.clientImage) return 0;
    gCtx.pcClass = gCtx.cfn(gCtx.clientImage, "Chillow.StandChillow.Player", "PlayerController");
    if (gCtx.coreImage) gCtx.objClass = gCtx.cfn(gCtx.coreImage, "UnityEngine", "Object");
    return gCtx.pcClass != NULL;
}

// Il2CppString → NSString
static NSString *il2str(void *s) {
    if (!s) return nil;
    int32_t len = *(int32_t *)((char *)s + 16);
    if (len <= 0 || len > 512) return nil;
    const uint16_t *ch = (const uint16_t *)((char *)s + 20);
    return [[NSString alloc] initWithCharacters:(const unichar *)ch length:len];
}

#pragma mark - 面板

@interface F1Panel : UIViewController
@end

@implementation F1Panel

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.98];
    CGRect r = self.view.bounds;

    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(14, 46, 340, 26)];
    t.text = @"StandChillow F1 · v4";
    t.textColor = UIColor.whiteColor;
    t.font = [UIFont boldSystemFontOfSize:18];
    [self.view addSubview:t];

    gTV = [[UITextView alloc] initWithFrame:CGRectMake(6, 78, r.size.width - 12, r.size.height - 190)];
    gTV.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1];
    gTV.textColor = [UIColor colorWithRed:0.5 green:1 blue:0.65 alpha:1];
    gTV.font = [UIFont fontWithName:@"Menlo" size:10];
    gTV.editable = NO;
    gTV.text = gLog ?: @"";
    [self.view addSubview:gTV];

    NSArray<NSString *> *names = @[@"初始化", @"找实例", @"读实例", @"清空", @"关闭"];
    CGFloat w = (r.size.width - 24 - 4 * 8) / 5.0;
    for (NSInteger i = 0; i < names.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.frame = CGRectMake(12 + i * (w + 8), r.size.height - 92, w, 42);
        [b setTitle:names[i] forState:UIControlStateNormal];
        [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:12];
        b.backgroundColor = [UIColor colorWithWhite:0.23 alpha:1];
        b.layer.cornerRadius = 7;
        b.tag = i;
        [b addTarget:self action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:b];
    }
}

- (void)tap:(UIButton *)b {
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        [self run:b.tag];
        pump();
    });
}

- (void)run:(NSInteger)tag {
    switch (tag) {
        case 0: {
            [gLog setString:@""];
            BOOL ok = ctx_init();
            L(@"init = %@", ok ? @"OK" : @"FAIL");
            L(@"domain=%p client=%p core=%p", gCtx.domain, gCtx.clientImage, gCtx.coreImage);
            L(@"PlayerController=%p  UnityEngine.Object=%p", gCtx.pcClass, gCtx.objClass);
            L(@"invoke=%p cgmfn=%p tgo=%p cgt=%p alen=%p",
              gCtx.invoke, gCtx.cgmfn, gCtx.tgo, gCtx.cgt, gCtx.alen);
            break;
        }
        case 1: {
            if (!gCtx.objClass) { L(@"先点「初始化」"); break; }
            fn_class_get_methods cgm = (fn_class_get_methods)dlsym(RTLD_DEFAULT, "il2cpp_class_get_methods");
            fn_method_get_name mgn = (fn_method_get_name)dlsym(RTLD_DEFAULT, "il2cpp_method_get_name");
            fn_method_get_param_count mpc = (fn_method_get_param_count)dlsym(RTLD_DEFAULT, "il2cpp_method_get_param_count");
            if (!cgm || !mgn) { L(@"缺 API"); break; }
            void *it = NULL; void *m; int total = 0, alive = 0, dead = 0;
            while ((m = cgm(gCtx.objClass, &it)) != NULL && total < 400) {
                total++;
                const char *n = mgn(m);
                if (!n) continue;
                if (!strstr(n, "Find")) continue;
                void *mp = *(void **)m;              // MethodInfo.methodPointer
                uint32_t pc = mpc ? mpc(m) : 0;
                L(@"%-34s params=%u  ptr=%p", n, pc, mp);
                pump();
                if (mp) alive++; else dead++;
            }
            L(@"\n共 %d 方法，含 Find 的存活 %d / 空壳 %d", total, alive, dead);
            break;
        }
        case 2: {
            // 安全读取：不再调用 invoke，只探测内存结构
            if (!gCtx.pcClass) { L(@"先点「初始化」"); break; }
            L(@"PlayerController class = %p", gCtx.pcClass);
            L(@"（此版本只做方法指针诊断，实例获取改走 SceneManager / hook 路线）");
            break;
        }
        case 3:
            [gLog setString:@""];
            break;
        default:
            dispatch_async(dispatch_get_main_queue(), ^{
                [self dismissViewControllerAnimated:YES completion:nil];
            });
            return;
    }
}
@end

#pragma mark - 启动

static UIWindow *gWin = nil;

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
        gWin = [[UIWindow alloc] initWithWindowScene:scene];
        gWin.windowLevel = UIWindowLevelAlert + 100;
        gWin.backgroundColor = UIColor.clearColor;
        gWin.rootViewController = [UIViewController new];
    }
    gWin.hidden = NO;
    if (![gWin.rootViewController.view viewWithTag:0xF1]) {
        UIButton *fab = [UIButton buttonWithType:UIButtonTypeSystem];
        fab.tag = 0xF1;
        fab.frame = CGRectMake(10, 140, 46, 46);
        [fab setTitle:@"F1" forState:UIControlStateNormal];
        [fab setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        fab.titleLabel.font = [UIFont boldSystemFontOfSize:15];
        fab.backgroundColor = [UIColor colorWithRed:0.88 green:0.18 blue:0.18 alpha:0.9];
        fab.layer.cornerRadius = 23;
        [fab addTarget:[F1Launcher shared] action:@selector(open) forControlEvents:UIControlEventTouchUpInside];
        [gWin.rootViewController.view addSubview:fab];
    }
}

__attribute__((constructor))
static void f1_init(void) {
    L(@"v4 loaded pid=%d", getpid());
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        gUnity = unity_base();
        L(@"UnityFramework = %p", (void *)gUnity);
        show_fab();
    });
}
