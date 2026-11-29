#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const kServerURLKey = @"TikCollector_ServerURL";
static NSString *const kDefaultServerURL = @"http://192.168.1.100:3000";

typedef void (*TTRequestJSONFn)(
    id, SEL, NSString *, NSDictionary *, NSString *, BOOL,
    NSDictionary *, id, id, BOOL, void (^)(NSError *, id, id)
);

@interface TikCollector : NSObject
@property (nonatomic, assign) BOOL isRunning;
@property (nonatomic, strong) UIButton *statusButton;
@property (nonatomic, copy) NSString *serverURL;
+ (instancetype)shared;
- (void)setupUI;
@end

@implementation TikCollector

+ (instancetype)shared {
    static TikCollector *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[TikCollector alloc] init];
        NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:kServerURLKey];
        instance.serverURL = saved.length > 0 ? saved : kDefaultServerURL;
    });
    return instance;
}

- (void)logToServer:(NSString *)msg {
    NSLog(@"[TikCollector] %@", msg);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.statusButton) {
            NSString *prefix = self.isRunning ? @"采集中" : @"已暂停";
            [self.statusButton setTitle:[NSString stringWithFormat:@"%@ | %@", prefix, msg]
                               forState:UIControlStateNormal];
        }
    });

    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/log", self.serverURL]];
    if (!url) return;
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    req.timeoutInterval = 5.0;
    NSData *body = [NSJSONSerialization dataWithJSONObject:@{@"msg": msg ?: @""} options:0 error:nil];
    req.HTTPBody = body;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req] resume];
}

- (id)getNetworkManager {
    Class cls = NSClassFromString(@"TTNetworkManager");
    if (!cls) return nil;
    for (NSString *selName in @[@"shareInstance", @"sharedInstance", @"sharedManager"]) {
        SEL sel = NSSelectorFromString(selName);
        if ([cls respondsToSelector:sel]) {
            return ((id (*)(id, SEL))objc_msgSend)(cls, sel);
        }
    }
    return nil;
}

- (void)setupUI {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *win = nil;
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                    if (w.isKeyWindow) { win = w; break; }
                }
            }
            if (win) break;
        }
        if (!win) win = [UIApplication sharedApplication].windows.firstObject;
        if (!win || self.statusButton) return;

        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.frame = CGRectMake(16, 54, 210, 32);
        btn.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.75];
        btn.layer.cornerRadius = 16;
        btn.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
        btn.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [btn setTitle:@"已暂停 | 点此设置/开始" forState:UIControlStateNormal];
        [btn addTarget:self action:@selector(onTapButton) forControlEvents:UIControlEventTouchUpInside];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPan:)];
        [btn addGestureRecognizer:pan];

        [win addSubview:btn];
        self.statusButton = btn;
    });
}

- (void)onPan:(UIPanGestureRecognizer *)pan {
    UIView *v = pan.view;
    CGPoint delta = [pan translationInView:v.superview];
    v.center = CGPointMake(v.center.x + delta.x, v.center.y + delta.y);
    [pan setTranslation:CGPointZero inView:v.superview];
}

- (void)onTapButton {
    UIViewController *rootVC = self.statusButton.window.rootViewController;
    while (rootVC.presentedViewController) rootVC = rootVC.presentedViewController;

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"极简评论采集"
                                                                   message:[NSString stringWithFormat:@"当前后台: %@", self.serverURL]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = self.serverURL;
        tf.placeholder = @"http://192.168.x.x:3000";
    }];

    [alert addAction:[UIAlertAction actionWithTitle:(self.isRunning ? @"暂停采集" : @"保存并开始采集")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        NSString *input = alert.textFields.firstObject.text;
        if (input.length > 0) {
            self.serverURL = [input stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            [[NSUserDefaults standardUserDefaults] setObject:self.serverURL forKey:kServerURLKey];
            [[NSUserDefaults standardUserDefaults] synchronize];
        }
        if (self.isRunning) {
            self.isRunning = NO;
            [self logToServer:@"手动暂停"];
        } else {
            self.isRunning = YES;
            [self fetchNextTask];
        }
    }]];

    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [rootVC presentViewController:alert animated:YES completion:nil];
}

- (void)fetchNextTask {
    if (!self.isRunning) return;

    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/task", self.serverURL]];
    NSURLRequest *req = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:8.0];
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (!self.isRunning) return;
        if (err || !data) {
            [self logToServer:@"后台连接失败, 5秒后重试"];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_global_queue(0, 0), ^{
                [self fetchNextTask];
            });
            return;
        }
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSString *awemeId = json[@"aweme_id"];
        NSInteger maxCount = [json[@"max_count"] integerValue] ?: 2000;
        if (![awemeId isKindOfClass:[NSString class]] || awemeId.length == 0) {
            [self logToServer:@"暂无任务, 5秒后重试"];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_global_queue(0, 0), ^{
                [self fetchNextTask];
            });
            return;
        }
        [self logToServer:[NSString stringWithFormat:@"开始 %@", awemeId]];
        [self fetchCommentsForAweme:awemeId cursor:0 collected:0 maxCount:maxCount];
    }] resume];
}

- (void)fetchCommentsForAweme:(NSString *)awemeId cursor:(NSInteger)cursor collected:(NSInteger)collected maxCount:(NSInteger)maxCount {
    if (!self.isRunning) return;

    NSArray *hosts = @[
        @"https://api22-normal-c-alisg.tiktokv.com",
        @"https://api22-normal-c-useast1a.tiktokv.com",
        @"https://api22-normal-c-useast2a.tiktokv.com"
    ];
    [self fetchCommentsForAweme:awemeId cursor:cursor collected:collected maxCount:maxCount hosts:hosts hostIndex:0];
}

- (void)fetchCommentsForAweme:(NSString *)awemeId cursor:(NSInteger)cursor collected:(NSInteger)collected maxCount:(NSInteger)maxCount hosts:(NSArray *)hosts hostIndex:(NSInteger)hostIndex {
    if (!self.isRunning) return;

    id mgr = [self getNetworkManager];
    SEL sel = NSSelectorFromString(@"requestForJSONWithResponse:params:method:needCommonParams:headerField:requestSerializer:responseSerializer:autoResume:callback:");
    if (!mgr || ![mgr respondsToSelector:sel]) {
        [self logToServer:@"未找到 TTNetworkManager"];
        self.isRunning = NO;
        return;
    }

    NSString *host = hosts[hostIndex];
    NSString *apiURL = [NSString stringWithFormat:@"%@/aweme/v2/comment/list/", host];
    NSDictionary *params = @{
        @"aweme_id": awemeId,
        @"cursor": @(cursor).stringValue,
        @"count": @"20",
        @"channel_id": @"0",
        @"insert_ids": @"",
        @"forward_page_type": @"1",
        @"user_avatar_shrink": @"64_64"
    };

    TTRequestJSONFn fn = (TTRequestJSONFn)objc_msgSend;
    fn(mgr, sel, apiURL, params, @"GET", YES, nil, nil, nil, YES, ^(NSError *error, id jsonObj, id response) {
        if (!self.isRunning) return;

        if (error || ![jsonObj isKindOfClass:[NSDictionary class]]) {
            if (hostIndex + 1 < hosts.count) {
                [self logToServer:[NSString stringWithFormat:@"切换线路(%ld)...", (long)(hostIndex + 2)]];
                [self fetchCommentsForAweme:awemeId cursor:cursor collected:collected maxCount:maxCount hosts:hosts hostIndex:(hostIndex + 1)];
                return;
            }
            [self logToServer:[NSString stringWithFormat:@"请求失败: %@", error.localizedDescription ?: @"格式错误"]];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_global_queue(0, 0), ^{
                [self fetchNextTask];
            });
            return;
        }

        NSDictionary *dict = (NSDictionary *)jsonObj;
        NSArray *comments = dict[@"comments"];
        NSInteger count = [comments isKindOfClass:[NSArray class]] ? comments.count : 0;
        BOOL hasMore = [dict[@"has_more"] boolValue];
        NSInteger nextCursor = [dict[@"cursor"] integerValue];

        if (count > 0) {
            [self uploadComments:comments awemeId:awemeId cursor:cursor];
        }

        NSInteger newCollected = collected + count;
        [self logToServer:[NSString stringWithFormat:@"%@: %ld条", awemeId, (long)newCollected]];

        if (hasMore && count > 0 && newCollected < maxCount && nextCursor > cursor) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_global_queue(0, 0), ^{
                [self fetchCommentsForAweme:awemeId cursor:nextCursor collected:newCollected maxCount:maxCount hosts:hosts hostIndex:hostIndex];
            });
        } else {
            [self logToServer:[NSString stringWithFormat:@"完成 %@ (%ld条)", awemeId, (long)newCollected]];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_global_queue(0, 0), ^{
                [self fetchNextTask];
            });
        }
    });
}

- (void)uploadComments:(NSArray *)comments awemeId:(NSString *)awemeId cursor:(NSInteger)cursor {
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/comments", self.serverURL]];
    if (!url) return;
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    req.timeoutInterval = 10.0;

    NSDictionary *payload = @{
        @"aweme_id": awemeId,
        @"cursor": @(cursor),
        @"comments": comments
    };
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!body) return;
    req.HTTPBody = body;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req] resume];
}

@end

__attribute__((constructor))
static void TikCollectorInit(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[TikCollector shared] setupUI];
    });
}
