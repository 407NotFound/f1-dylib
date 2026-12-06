// StandChillow F1 — 诊断版 dylib
// 只验证三件事：dylib 能进、UnityFramework 能定位、il2cpp 符号能不能拿到。
// 不写任何游戏内存，崩也只崩一次，便于定位。

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>

typedef void *(*fn_domain_get)(void);
typedef void **(*fn_domain_get_assemblies)(void *domain, uint32_t *count);

static uintptr_t gUnityBase = 0;
static NSMutableString *gLog = nil;

@interface F1Launcher : NSObject
+ (instancetype)shared;
- (void)openPanel;
@end

static void f1log(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSLog(@"[F1] %@", s);
    if (!gLog) gLog = [NSMutableString new];
    [gLog appendFormat:@"%@\n", s];
}

static uintptr_t f1_unity_base(void) {
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *nm = _dyld_get_image_name(i);
        if (nm && strstr(nm, "UnityFramework")) {
            return (uintptr_t)_dyld_get_image_header(i);
        }
    }
    return 0;
}

// 在已映射的段里找 C 字符串，返回其虚拟地址
static uintptr_t f1_scan_str(uintptr_t base, const char *needle) {
    if (!base) return 0;
    const struct mach_header_64 *mh = (const struct mach_header_64 *)base;
    if (mh->magic != MH_MAGIC_64) return 0;
    const uint8_t *p = (const uint8_t *)base + sizeof(struct mach_header_64);
    size_t nl = strlen(needle);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (seg->filesize > nl && seg->filesize < (1ull << 32)) {
                const char *s = (const char *)(base + seg->vmaddr);
                const char *hit = memmem(s, (size_t)seg->filesize, needle, nl);
                if (hit) return (uintptr_t)hit;
            }
        }
        p += lc->cmdsize;
    }
    return 0;
}

#pragma mark - 面板

@interface F1Panel : UIViewController
@end

@implementation F1Panel {
    UITextView *_tv;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.07 alpha:0.97];

    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(16, 50, 320, 28)];
    t.text = @"StandChillow F1 · 诊断";
    t.textColor = UIColor.whiteColor;
    t.font = [UIFont boldSystemFontOfSize:19];
    [self.view addSubview:t];

    CGRect r = self.view.bounds;
    _tv = [[UITextView alloc] initWithFrame:CGRectMake(10, 86, r.size.width - 20, r.size.height - 220)];
    _tv.backgroundColor = [UIColor colorWithWhite:0.13 alpha:1];
    _tv.textColor = [UIColor colorWithRed:0.55 green:1.0 blue:0.7 alpha:1];
    _tv.font = [UIFont fontWithName:@"Menlo" size:11];
    _tv.editable = NO;
    _tv.text = gLog.length ? gLog : @"(空)";
    [self.view addSubview:_tv];

    NSArray<NSString *> *names = @[@"扫符号", @"domain_get", @"列 assemblies", @"清空", @"关闭"];
    CGFloat w = (r.size.width - 32 - 4 * 8) / 5.0;
    for (NSInteger i = 0; i < names.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.frame = CGRectMake(16 + i * (w + 8), r.size.height - 110, w, 44);
        [b setTitle:names[i] forState:UIControlStateNormal];
        [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:12];
        b.backgroundColor = [UIColor colorWithWhite:0.24 alpha:1];
        b.layer.cornerRadius = 8;
        b.tag = i;
        [b addTarget:self action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:b];
    }
}

- (void)refresh {
    _tv.text = gLog.length ? gLog : @"(空)";
    [_tv scrollRangeToVisible:NSMakeRange(_tv.text.length, 0)];
}

- (void)tap:(UIButton *)b {
    switch (b.tag) {
        case 0: {
            [gLog setString:@""];
            f1log(@"unity base = %p", (void *)gUnityBase);
            const char *syms[] = {"il2cpp_domain_get", "il2cpp_domain_get_assemblies",
                                  "il2cpp_class_from_name", "il2cpp_thread_attach",
                                  "il2cpp_resolve_icall", "il2cpp_field_get_offset",
                                  "il2cpp_image_get_class_count"};
            for (int i = 0; i < 7; i++) {
                void *g = dlsym(RTLD_DEFAULT, syms[i]);
                void *u = gUnityBase ? dlsym((void *)gUnityBase, syms[i]) : NULL;
                f1log(@"%-30s global=%p unity=%p", syms[i], g, u);
            }
            f1log(@"scan 'mscorlib'         = %p", (void *)f1_scan_str(gUnityBase, "mscorlib"));
            f1log(@"scan 'Assembly-CSharp'  = %p", (void *)f1_scan_str(gUnityBase, "Assembly-CSharp"));
            f1log(@"scan 'PlayerController' = %p", (void *)f1_scan_str(gUnityBase, "PlayerController"));
            break;
        }
        case 1: {
            fn_domain_get dg = (fn_domain_get)dlsym(RTLD_DEFAULT, "il2cpp_domain_get");
            if (!dg && gUnityBase) dg = (fn_domain_get)dlsym((void *)gUnityBase, "il2cpp_domain_get");
            if (!dg) { f1log(@"domain_get 拿不到"); break; }
            @try { f1log(@"domain = %p", dg()); }
            @catch (NSException *e) { f1log(@"异常: %@", e.reason); }
            break;
        }
        case 2: {
            fn_domain_get dg = (fn_domain_get)dlsym(RTLD_DEFAULT, "il2cpp_domain_get");
            fn_domain_get_assemblies dga = (fn_domain_get_assemblies)dlsym(RTLD_DEFAULT, "il2cpp_domain_get_assemblies");
            if (!dg || !dga) { f1log(@"API 不全，先点「扫符号」"); break; }
            @try {
                void *dom = dg();
                uint32_t n = 0;
                void **a = dga(dom, &n);
                f1log(@"assemblies = %u @ %p", n, a);
                if (n > 40) n = 40;
                for (uint32_t i = 0; i < n && a; i++) f1log(@"  [%u] %p", i, a[i]);
            } @catch (NSException *e) { f1log(@"异常: %@", e.reason); }
            break;
        }
        case 3:
            [gLog setString:@""];
            break;
        default:
            [self dismissViewControllerAnimated:YES completion:nil];
            return;
    }
    [self refresh];
}
@end

#pragma mark - 启动器

static UIWindow *gWin = nil;

@implementation F1Launcher
+ (instancetype)shared {
    static F1Launcher *o;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ o = [F1Launcher new]; });
    return o;
}
- (void)openPanel {
    if (!gWin || !gWin.rootViewController) { f1log(@"窗口未就绪"); return; }
    if (gWin.rootViewController.presentedViewController) return;
    F1Panel *p = [F1Panel new];
    p.modalPresentationStyle = UIModalPresentationFullScreen;
    [gWin.rootViewController presentViewController:p animated:YES completion:nil];
}
@end

static void f1_show_fab(void) {
    UIWindowScene *scene = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if ([s isKindOfClass:UIWindowScene.class]) { scene = (UIWindowScene *)s; break; }
    }
    if (!scene) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)NSEC_PER_SEC),
                       dispatch_get_main_queue(), ^{ f1_show_fab(); });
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
        [fab addTarget:[F1Launcher shared] action:@selector(openPanel) forControlEvents:UIControlEventTouchUpInside];
        [gWin.rootViewController.view addSubview:fab];
    }
}

__attribute__((constructor))
static void f1_init(void) {
    f1log(@"dylib loaded pid=%d", getpid());
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        gUnityBase = f1_unity_base();
        f1log(@"UnityFramework = %p", (void *)gUnityBase);
        f1_show_fab();
    });
}
