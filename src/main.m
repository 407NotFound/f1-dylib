// StandChillow F1 — v2 探针
// 修正：size_t 计数、il2cpp_thread_attach、逐段刷新 UI（崩之前能看到最后一步）
// 新增：找 Assembly-CSharp → 找 PlayerController → 列方法与字段

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>

typedef void    *(*fn_domain_get)(void);
typedef void    *(*fn_thread_attach)(void *domain);
typedef void   **(*fn_domain_get_assemblies)(void *domain, size_t *count);
typedef void    *(*fn_assembly_get_image)(void *assembly);
typedef const char *(*fn_image_get_name)(void *image);
typedef void    *(*fn_class_from_name)(void *image, const char *ns, const char *name);
typedef size_t   (*fn_image_get_class_count)(void *image);
typedef void    *(*fn_image_get_class)(void *image, size_t index);
typedef const char *(*fn_class_get_name)(void *klass);
typedef const char *(*fn_class_get_namespace)(void *klass);
typedef void    *(*fn_class_get_methods)(void *klass, void **iter);
typedef size_t   (*fn_class_get_method_count)(void *klass);   // 非标准，仅试探
typedef void    *(*fn_method_get_name)(void *method);
typedef uint32_t (*fn_method_get_param_count)(void *method);
typedef void    *(*fn_class_get_fields)(void *klass, void **iter);
typedef const char *(*fn_field_get_name)(void *field);
typedef size_t   (*fn_field_get_offset)(void *field);
typedef void    *(*fn_field_get_type)(void *field);
typedef const char *(*fn_type_get_name)(void *type);
typedef void    *(*fn_class_get_type)(void *klass);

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

// 让 UI 立刻刷一次，避免崩溃时什么都看不到
static void pump(void) {
    dispatch_sync(dispatch_get_main_queue(), ^{
        if (gTV) gTV.text = gLog ?: @"";
    });
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
}

static uintptr_t unity_base(void) {
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *nm = _dyld_get_image_name(i);
        if (nm && strstr(nm, "UnityFramework")) return (uintptr_t)_dyld_get_image_header(i);
    }
    return 0;
}

static uintptr_t scan_str(uintptr_t base, const char *needle) {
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
                const char *hit = memmem((const char *)(base + seg->vmaddr),
                                         (size_t)seg->filesize, needle, nl);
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

@implementation F1Panel

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.07 alpha:0.98];
    CGRect r = self.view.bounds;

    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(14, 48, 340, 26)];
    t.text = @"StandChillow F1 · v2";
    t.textColor = UIColor.whiteColor;
    t.font = [UIFont boldSystemFontOfSize:18];
    [self.view addSubview:t];

    gTV = [[UITextView alloc] initWithFrame:CGRectMake(8, 82, r.size.width - 16, r.size.height - 200)];
    gTV.backgroundColor = [UIColor colorWithWhite:0.13 alpha:1];
    gTV.textColor = [UIColor colorWithRed:0.55 green:1 blue:0.7 alpha:1];
    gTV.font = [UIFont fontWithName:@"Menlo" size:10];
    gTV.editable = NO;
    gTV.text = gLog ?: @"";
    [self.view addSubview:gTV];

    NSArray<NSString *> *names = @[@"扫符号", @"域+attach", @"列程序集", @"找类", @"清空", @"关闭"];
    CGFloat w = (r.size.width - 24 - 5 * 6) / 6.0;
    for (NSInteger i = 0; i < names.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.frame = CGRectMake(12 + i * (w + 6), r.size.height - 96, w, 42);
        [b setTitle:names[i] forState:UIControlStateNormal];
        [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:11];
        b.backgroundColor = [UIColor colorWithWhite:0.24 alpha:1];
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
            L(@"unity=%p", (void *)gUnity);
            const char *syms[] = {"il2cpp_domain_get","il2cpp_domain_get_assemblies",
                                  "il2cpp_thread_attach","il2cpp_class_from_name",
                                  "il2cpp_assembly_get_image","il2cpp_image_get_name",
                                  "il2cpp_image_get_class_count","il2cpp_image_get_class",
                                  "il2cpp_class_get_name","il2cpp_class_get_namespace",
                                  "il2cpp_class_get_methods","il2cpp_method_get_name",
                                  "il2cpp_method_get_param_count","il2cpp_field_get_offset"};
            for (int i = 0; i < 14; i++) {
                void *p = dlsym(RTLD_DEFAULT, syms[i]);
                L(@"%-32s %p", syms[i], p);
            }
            break;
        }
        case 1: {
            fn_domain_get dg = (fn_domain_get)dlsym(RTLD_DEFAULT, "il2cpp_domain_get");
            fn_thread_attach ta = (fn_thread_attach)dlsym(RTLD_DEFAULT, "il2cpp_thread_attach");
            if (!dg) { L(@"no domain_get"); break; }
            void *dom = dg();
            L(@"domain = %p", dom);
            pump();
            if (!dom) { L(@"domain 为空，放弃"); break; }
            if (ta) {
                void *th = ta(dom);
                L(@"thread_attach = %p", th);
            } else {
                L(@"没有 thread_attach");
            }
            break;
        }
        case 2: {
            fn_domain_get dg = (fn_domain_get)dlsym(RTLD_DEFAULT, "il2cpp_domain_get");
            fn_thread_attach ta = (fn_thread_attach)dlsym(RTLD_DEFAULT, "il2cpp_thread_attach");
            fn_domain_get_assemblies dga = (fn_domain_get_assemblies)dlsym(RTLD_DEFAULT, "il2cpp_domain_get_assemblies");
            fn_assembly_get_image agi = (fn_assembly_get_image)dlsym(RTLD_DEFAULT, "il2cpp_assembly_get_image");
            fn_image_get_name ign = (fn_image_get_name)dlsym(RTLD_DEFAULT, "il2cpp_image_get_name");
            if (!dg || !dga) { L(@"API 不足"); break; }
            void *dom = dg();
            L(@"domain = %p", dom);
            if (!dom) break;
            if (ta) ta(dom);
            size_t n = 0;
            void **asms = dga(dom, &n);          // size_t 计数，v1 的崩溃点
            L(@"assemblies = %zu @ %p", n, asms);
            if (!asms) break;
            size_t lim = n > 80 ? 80 : n;
            BOOL sawCS = NO;
            for (size_t i = 0; i < lim; i++) {
                void *img = agi ? agi(asms[i]) : NULL;
                const char *nm = (img && ign) ? ign(img) : "?";
                L(@"  [%zu] %s", i, nm ? nm : "(null)");
                if (nm && strstr(nm, "Assembly-CSharp")) sawCS = YES;
            }
            L(@"Assembly-CSharp 命中: %@", sawCS ? @"是" : @"否");
            break;
        }
        case 3: {
            fn_domain_get dg = (fn_domain_get)dlsym(RTLD_DEFAULT, "il2cpp_domain_get");
            fn_thread_attach ta = (fn_thread_attach)dlsym(RTLD_DEFAULT, "il2cpp_thread_attach");
            fn_domain_get_assemblies dga = (fn_domain_get_assemblies)dlsym(RTLD_DEFAULT, "il2cpp_domain_get_assemblies");
            fn_assembly_get_image agi = (fn_assembly_get_image)dlsym(RTLD_DEFAULT, "il2cpp_assembly_get_image");
            fn_image_get_name ign = (fn_image_get_name)dlsym(RTLD_DEFAULT, "il2cpp_image_get_name");
            fn_class_from_name cfn = (fn_class_from_name)dlsym(RTLD_DEFAULT, "il2cpp_class_from_name");
            fn_class_get_fields cgf = (fn_class_get_fields)dlsym(RTLD_DEFAULT, "il2cpp_class_get_fields");
            fn_field_get_name fgn = (fn_field_get_name)dlsym(RTLD_DEFAULT, "il2cpp_field_get_name");
            fn_field_get_offset fgo = (fn_field_get_offset)dlsym(RTLD_DEFAULT, "il2cpp_field_get_offset");
            fn_field_get_type fgt = (fn_field_get_type)dlsym(RTLD_DEFAULT, "il2cpp_field_get_type");
            fn_type_get_name tgn = (fn_type_get_name)dlsym(RTLD_DEFAULT, "il2cpp_type_get_name");
            fn_class_get_methods cgm = (fn_class_get_methods)dlsym(RTLD_DEFAULT, "il2cpp_class_get_methods");
            fn_method_get_name mgn = (fn_method_get_name)dlsym(RTLD_DEFAULT, "il2cpp_method_get_name");
            fn_method_get_param_count mpc = (fn_method_get_param_count)dlsym(RTLD_DEFAULT, "il2cpp_method_get_param_count");

            if (!dg || !dga || !cfn) { L(@"API 不足"); break; }
            void *dom = dg();
            if (!dom) { L(@"no domain"); break; }
            if (ta) ta(dom);
            size_t n = 0;
            void **asms = dga(dom, &n);
            void *target = NULL;
            for (size_t i = 0; i < n; i++) {
                void *img = agi ? agi(asms[i]) : NULL;
                const char *nm = (img && ign) ? ign(img) : NULL;
                if (nm && strcmp(nm, "Chillow.StandChillow.Client.dll") == 0) { target = img; break; }
            }
            L(@"Client.dll image = %p", target);
            if (!target) { L(@"没找到 Chillow.StandChillow.Client.dll"); break; }

            struct { const char *ns, *cls; } ts[] = {
                {"Chillow.StandChillow.Player", "PlayerController"},
                {"Chillow.StandChillow.Inventory", "WeaponController"},
                {"Chillow.StandChillow.Player.Movement", "MovementController"},
            };
            for (int t = 0; t < 3; t++) {
                void *k = cfn(target, ts[t].ns, ts[t].cls);
                L(@"\n== %s = %p", ts[t].cls, k);
                if (!k) continue;
                if (cgf && fgn && fgo) {
                    void *it = NULL; void *f; int c = 0;
                    while ((f = cgf(k, &it)) != NULL && c < 60) {
                        const char *fn2 = fgn(f);
                        size_t off = fgo(f);
                        const char *tn = "?";
                        if (fgt && tgn) { void *ty = fgt(f); if (ty) tn = tgn(ty); }
                        L(@"  +0x%-4zx %-24s %s", off, tn ? tn : "?", fn2 ? fn2 : "?");
                        c++;
                    }
                    L(@"  -- %d 字段", c);
                }
                if (cgm && mgn) {
                    void *it = NULL; void *m; int c = 0;
                    while ((m = cgm(k, &it)) != NULL && c < 20) {
                        const char *mn = mgn(m);
                        uint32_t pc = mpc ? mpc(m) : 0;
                        L(@"  m %s/%u", mn ? mn : "?", pc);
                        c++;
                    }
                }
            }
            break;
        }
        case 4:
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
    if (!gWin.rootViewController) return;
    if (gWin.rootViewController.presentedViewController) return;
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
    L(@"v2 loaded pid=%d", getpid());
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        gUnity = unity_base();
        L(@"UnityFramework = %p", (void *)gUnity);
        L(@"scan PlayerController = %p", (void *)scan_str(gUnity, "PlayerController"));
        show_fab();
    });
}
