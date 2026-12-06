// StandChillow F1 — v7 全量探测版
// 1) 悬浮窗：hitTest 穿透（没点中按钮 = 事件交给游戏），方向跟随横屏
// 2) 10 个探测块，每个独立、崩了不影响其他，最后一行就是死点

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#import <mach/vm_region.h>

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
typedef const char *(*fn_class_get_namespace)(void *);
typedef void    *(*fn_class_get_methods)(void *, void **);
typedef const char *(*fn_method_get_name)(void *);
typedef uint32_t (*fn_method_get_param_count)(void *);
typedef size_t   (*fn_image_get_class_count)(void *);
typedef void    *(*fn_image_get_class)(void *, size_t);
typedef void     (*fn_field_static_get_value)(void *, void *);
typedef void    *(*fn_class_get_parent)(void *);
typedef int32_t  (*fn_class_get_flags)(void *);

static uintptr_t gUnity = 0;
static NSMutableString *gLog = nil;
static UITextView *gTV = nil;
static UIScrollView *gScroll = nil;

static void L(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (!gLog) gLog = [NSMutableString new];
    [gLog appendFormat:@"%@\n", s];
}
static void pump(void) {
    dispatch_sync(dispatch_get_main_queue(), ^{
        if (gTV) { gTV.text = gLog ?: @""; }
        if (gScroll) {
            CGFloat h = gTV.contentSize.height;
            [gScroll setContentSize:CGSizeMake(gScroll.bounds.size.width, h + 40)];
        }
    });
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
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

static struct {
    void *domain, *clientImage, *coreImage, *objClass;
    void *pcClass, *mcClass, *wcClass, *pmClass, *hitClass, *aimClass;
    void *tfClass, *camClass, *goClass;
    fn_class_from_name cfn;
    fn_domain_get dg; fn_thread_attach ta; fn_domain_get_assemblies dga;
    fn_assembly_get_image agi; fn_image_get_name ign;
    fn_class_get_methods cgm; fn_method_get_name mgn;
    fn_method_get_param_count mpc;
    fn_class_get_fields cgf; fn_field_get_name fgn; fn_field_get_offset fgo;
    fn_field_get_type fgt; fn_type_get_name tgn;
    fn_class_get_type cgt; fn_type_get_object tgo;
    fn_class_get_method_from_name cgmfn; fn_runtime_invoke invoke;
    fn_array_length alen; fn_object_get_class ogc; fn_class_get_name cgn;
    fn_field_static_get_value fsv;
} C;

static int ctx_init(void) {
    memset(&C, 0, sizeof(C));
    C.dg    = (fn_domain_get)dlsym(RTLD_DEFAULT, "il2cpp_domain_get");
    C.ta    = (fn_thread_attach)dlsym(RTLD_DEFAULT, "il2cpp_thread_attach");
    C.dga   = (fn_domain_get_assemblies)dlsym(RTLD_DEFAULT, "il2cpp_domain_get_assemblies");
    C.agi   = (fn_assembly_get_image)dlsym(RTLD_DEFAULT, "il2cpp_assembly_get_image");
    C.ign   = (fn_image_get_name)dlsym(RTLD_DEFAULT, "il2cpp_image_get_name");
    C.cfn   = (fn_class_from_name)dlsym(RTLD_DEFAULT, "il2cpp_class_from_name");
    C.cgm   = (fn_class_get_methods)dlsym(RTLD_DEFAULT, "il2cpp_class_get_methods");
    C.mgn   = (fn_method_get_name)dlsym(RTLD_DEFAULT, "il2cpp_method_get_name");
    C.mpc   = (fn_method_get_param_count)dlsym(RTLD_DEFAULT, "il2cpp_method_get_param_count");
    C.cgf   = (fn_class_get_fields)dlsym(RTLD_DEFAULT, "il2cpp_class_get_fields");
    C.fgn   = (fn_field_get_name)dlsym(RTLD_DEFAULT, "il2cpp_field_get_name");
    C.fgo   = (fn_field_get_offset)dlsym(RTLD_DEFAULT, "il2cpp_field_get_offset");
    C.fgt   = (fn_field_get_type)dlsym(RTLD_DEFAULT, "il2cpp_field_get_type");
    C.tgn   = (fn_type_get_name)dlsym(RTLD_DEFAULT, "il2cpp_type_get_name");
    C.cgt   = (fn_class_get_type)dlsym(RTLD_DEFAULT, "il2cpp_class_get_type");
    C.tgo   = (fn_type_get_object)dlsym(RTLD_DEFAULT, "il2cpp_type_get_object");
    C.cgmfn = (fn_class_get_method_from_name)dlsym(RTLD_DEFAULT, "il2cpp_class_get_method_from_name");
    C.invoke= (fn_runtime_invoke)dlsym(RTLD_DEFAULT, "il2cpp_runtime_invoke");
    C.alen  = (fn_array_length)dlsym(RTLD_DEFAULT, "il2cpp_array_length");
    C.ogc   = (fn_object_get_class)dlsym(RTLD_DEFAULT, "il2cpp_object_get_class");
    C.cgn   = (fn_class_get_name)dlsym(RTLD_DEFAULT, "il2cpp_class_get_name");
    C.fsv   = (fn_field_static_get_value)dlsym(RTLD_DEFAULT, "il2cpp_field_static_get_value");
    if (!C.dg || !C.dga || !C.cfn) return 0;
    C.domain = C.dg();
    if (!C.domain) return 0;
    if (C.ta) C.ta(C.domain);
    size_t n = 0; void **asms = C.dga(C.domain, &n);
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
    C.hitClass = C.cfn(ci, "Chillow.StandChillow.Player.Hit", "PlayerHitController");
    C.aimClass = C.cfn(ci, "Chillow.StandChillow.Player.Aim", "AimController");
    if (ui) {
        C.objClass = C.cfn(ui, "UnityEngine", "Object");
        C.tfClass  = C.cfn(ui, "UnityEngine", "Transform");
        C.camClass = C.cfn(ui, "UnityEngine", "Camera");
        C.goClass  = C.cfn(ui, "UnityEngine", "GameObject");
    }
    return C.pcClass != NULL;
}

static void dump_fields(const char *tag, void *klass, int limit) {
    if (!klass) { L(@"[%s] class = NULL", tag); return; }
    L(@"\n### %s @ %p", tag, klass);
    if (!C.cgf || !C.fgn || !C.fgo) return;
    void *it = NULL; void *f; int c = 0;
    while ((f = C.cgf(klass, &it)) != NULL && c < limit) {
        const char *fn = C.fgn(f);
        size_t off = C.fgo(f);
        const char *tn = "?";
        if (C.fgt && C.tgn) { void *t = C.fgt(f); if (t) tn = C.tgn(t); }
        L(@"  +0x%-4zx %-42s %s", off, tn ? tn : "?", fn ? fn : "?");
        c++;
    }
    L(@"  -- %d 字段", c);
    pump();
}

static void dump_method_ptrs(const char *tag, void *klass, int limit) {
    if (!klass || !C.cgm || !C.mgn) { L(@"[%s] 不可用", tag); return; }
    L(@"\n### %s 方法指针", tag);
    void *it = NULL; void *m; int c = 0, alive = 0;
    while ((m = C.cgm(klass, &it)) != NULL && c < limit) {
        const char *n = C.mgn(m);
        void *mp = *(void **)m;
        if (mp) alive++;
        L(@"  %-22s p%-2u ptr=%p", n ? n : "?", C.mpc ? C.mpc(m) : 0, mp);
        c++;
        if (c % 20 == 0) pump();
    }
    L(@"  -- %d/%d 存活", alive, c);
}

#pragma mark - 探测块

static void probe_classes(int maxOut) {
    if (!C.clientImage) { L(@"no client image"); return; }
    fn_image_get_class_count icc = (fn_image_get_class_count)dlsym(RTLD_DEFAULT, "il2cpp_image_get_class_count");
    fn_image_get_class igc = (fn_image_get_class)dlsym(RTLD_DEFAULT, "il2cpp_image_get_class");
    fn_class_get_namespace cgns = (fn_class_get_namespace)dlsym(RTLD_DEFAULT, "il2cpp_class_get_namespace");
    if (!icc || !igc || !C.cgn) { L(@"缺 image/class 枚举 API"); return; }
    size_t n = icc(C.clientImage);
    L(@"Client.dll 类总数 = %zu", n);
    size_t out = 0;
    for (size_t i = 0; i < n && out < maxOut; i++) {
        void *k = igc(C.clientImage, i);
        if (!k) continue;
        const char *nm = C.cgn(k);
        const char *ns = cgns ? cgns(k) : "";
        if (!nm) continue;
        // 只打印含关键词的类
        if (strstr(nm, "Player") || strstr(nm, "Weapon") || strstr(nm, "Hit") ||
            strstr(nm, "Aim") || strstr(nm, "Camera") || strstr(nm, "Movement") ||
            strstr(nm, "Network") || strstr(nm, "Manager") || strstr(nm, "Bot")) {
            L(@"  %s.%s", ns, nm);
            out++;
            if (out % 20 == 0) pump();
        }
    }
    L(@"-- 命中 %zu / 总 %zu", out, n);
}

// 内存扫描：找对象头 klass == pcClass 的实例
static void probe_heap_scan(void) {
    if (!C.pcClass) { L(@"no PlayerController"); return; }
    uint64_t target = (uint64_t)C.pcClass;
    L(@"扫描 klass = %p", C.pcClass);
    mach_port_t task = mach_task_self();
    vm_address_t addr = 0;
    vm_size_t size = 0;
    natural_t depth = 0;
    int regions = 0, hits = 0;
    vm_region_submap_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
    while (vm_region_recurse_64(task, &addr, &size, &depth,
                                (vm_region_recurse_info_t)&info, &count) == KERN_SUCCESS) {
        if (info.is_submap) { depth++; continue; }
        regions++;
        if ((info.protection & VM_PROT_READ) && size > 0 && size < (512ull << 20)) {
            // 只扫私有可写区（堆通常在这里）
            if (info.protection & VM_PROT_WRITE) {
                uint8_t *p = (uint8_t *)addr;
                uint8_t *end = p + size;
                for (uint8_t *q = p; q + 8 <= end; q += 8) {
                    if (*(uint64_t *)q == target) {
                        hits++;
                        if (hits <= 20) L(@"  命中 @ %p", q);
                        if (hits >= 200) break;
                    }
                }
            }
        }
        addr += size;
        count = VM_REGION_SUBMAP_INFO_COUNT_64;
        if (regions > 4000) break;
    }
    L(@"扫描完成: region=%d 命中=%d", regions, hits);
}

#pragma mark - 面板

@interface F1Panel : UIViewController <UIScrollViewDelegate>
@end

@implementation F1Panel

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.99];
    CGRect r = self.view.bounds;

    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(14, 44, 360, 24)];
    t.text = @"StandChillow F1 · v7 全量探测";
    t.textColor = UIColor.whiteColor;
    t.font = [UIFont boldSystemFontOfSize:17];
    [self.view addSubview:t];

    gTV = [[UITextView alloc] initWithFrame:CGRectMake(6, 74, r.size.width - 12, r.size.height - 150)];
    gTV.backgroundColor = [UIColor colorWithWhite:0.11 alpha:1];
    gTV.textColor = [UIColor colorWithRed:0.5 green:1 blue:0.62 alpha:1];
    gTV.font = [UIFont fontWithName:@"Menlo" size:9];
    gTV.editable = NO;
    gTV.text = gLog ?: @"";
    [self.view addSubview:gTV];

    // 按钮区：两行，每行 5 个，可横向滚动
    NSArray<NSString *> *names = @[@"①初始化", @"②类清单", @"③PC字段", @"④子对象字段", @"⑤Find指针",
                                   @"⑥方法指针", @"⑦Transform", @"⑧Camera", @"⑨堆扫描", @"⑩清空"];
    CGFloat y0 = r.size.height - 132;
    CGFloat w = 68, h = 40;
    for (NSInteger i = 0; i < names.count; i++) {
        NSInteger row = i / 5, col = i % 5;
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.frame = CGRectMake(8 + col * (w + 6), y0 + row * (h + 6), w, h);
        [b setTitle:names[i] forState:UIControlStateNormal];
        [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:11];
        b.backgroundColor = [UIColor colorWithWhite:0.22 alpha:1];
        b.layer.cornerRadius = 6;
        b.tag = i;
        [b addTarget:self action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:b];
    }

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.frame = CGRectMake(r.size.width - 62, 40, 52, 30);
    [close setTitle:@"关闭" forState:UIControlStateNormal];
    [close setTitleColor:[UIColor colorWithRed:1 green:0.4 blue:0.4 alpha:1] forState:UIControlStateNormal];
    close.tag = 99;
    [close addTarget:self action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:close];
}

- (void)tap:(UIButton *)b {
    NSInteger tag = b.tag;
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        [self run:tag];
        pump();
    });
}

- (void)run:(NSInteger)tag {
    switch (tag) {
        case 0:
            [gLog setString:@""];
            L(@"=== ①初始化 ===");
            L(@"ok = %d", ctx_init());
            L(@"domain=%p client=%p core=%p obj=%p", C.domain, C.clientImage, C.coreImage, C.objClass);
            L(@"PC=%p MC=%p WC=%p PM=%p HIT=%p AIM=%p",
              C.pcClass, C.mcClass, C.wcClass, C.pmClass, C.hitClass, C.aimClass);
            L(@"TF=%p CAM=%p GO=%p", C.tfClass, C.camClass, C.goClass);
            L(@"invoke=%p cgm=%p cgf=%p fsv=%p", C.invoke, C.cgm, C.cgf, C.fsv);
            break;
        case 1:
            L(@"\n=== ②类清单 ===");
            probe_classes(120);
            break;
        case 2:
            L(@"\n=== ③PlayerController 字段 ===");
            dump_fields("PlayerController", C.pcClass, 60);
            break;
        case 3:
            L(@"\n=== ④子对象字段 ===");
            dump_fields("PlayerHitController", C.hitClass, 40);
            dump_fields("AimController", C.aimClass, 40);
            dump_fields("WeaponController", C.wcClass, 40);
            dump_fields("MovementController", C.mcClass, 60);
            dump_fields("PlayerManager", C.pmClass, 20);
            break;
        case 4: {
            L(@"\n=== ⑤Object.Find* 指针 ===");
            if (!C.objClass) { L(@"no class"); break; }
            void *it = NULL; void *m; int c = 0;
            while ((m = C.cgm(C.objClass, &it)) != NULL && c < 500) {
                c++;
                const char *n = C.mgn(m);
                if (!n || !strstr(n, "Find")) continue;
                L(@"  %-32s p%-2u ptr=%p", n, C.mpc ? C.mpc(m) : 0, *(void **)m);
                pump();
            }
            break;
        }
        case 5:
            L(@"\n=== ⑥方法指针 ===");
            dump_method_ptrs("PlayerController", C.pcClass, 140);
            break;
        case 6:
            L(@"\n=== ⑦Transform ===");
            dump_method_ptrs("UnityEngine.Transform", C.tfClass, 60);
            break;
        case 7:
            L(@"\n=== ⑧Camera ===");
            dump_method_ptrs("UnityEngine.Camera", C.camClass, 80);
            break;
        case 8:
            L(@"\n=== ⑨堆扫描 ===");
            probe_heap_scan();
            break;
        case 99: {
            __weak UIViewController *weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf dismissViewControllerAnimated:YES completion:nil];
            });
            return;
        }
        default:
            [gLog setString:@""];
            break;
    }
}
@end

#pragma mark - 窗口（穿透 + 横屏）

@interface F1HostVC : UIViewController
@end
@implementation F1HostVC
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskAllButUpsideDown; }
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    return UIInterfaceOrientationLandscapeRight;
}
- (BOOL)prefersStatusBarHidden { return YES; }
@end

@interface F1Window : UIWindow
@end
@implementation F1Window
// 只有点中按钮才算命中；空白处返回 nil，事件继续传给游戏的 window
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *v = [super hitTest:point withEvent:event];
    if (v == self || v == self.rootViewController.view) return nil;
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
        gWin = [[F1Window alloc] initWithWindowScene:scene];
        gWin.windowLevel = UIWindowLevelAlert + 1;
        gWin.backgroundColor = UIColor.clearColor;
        gWin.rootViewController = [F1HostVC new];
        gWin.hidden = NO;
    }
    if (!gFab) {
        gFab = [UIButton buttonWithType:UIButtonTypeSystem];
        gFab.frame = CGRectMake(8, 8, 40, 40);   // 左上角，横屏下也不挡准星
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
    L(@"v7 loaded pid=%d", getpid());
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        gUnity = unity_base();
        L(@"UnityFramework = %p", (void *)gUnity);
        show_fab();
    });
}
