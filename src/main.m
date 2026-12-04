#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <AVFoundation/AVFoundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>
#import <dlfcn.h>
#import <unistd.h>

// Private frameworks, loaded at run time. Used to control the Spotify app without Premium.
static void (*MRGetInfo)(dispatch_queue_t, void (^)(CFDictionaryRef));
static void (*MRGetPID)(dispatch_queue_t, void (^)(int));
static Boolean (*MRSend)(int, NSDictionary *);
static void (*MRSetElapsed)(double);
static int (*SBSLaunch)(CFStringRef, Boolean);

static void LoadPrivate(void) {
    void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (mr) {
        MRGetInfo = dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
        MRGetPID = dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationPID");
        MRSend = dlsym(mr, "MRMediaRemoteSendCommand");
        MRSetElapsed = dlsym(mr, "MRMediaRemoteSetElapsedTime");
    }
    void *sb = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_NOW);
    if (sb) SBSLaunch = dlsym(sb, "SBSLaunchApplicationWithIdentifier");
}

static NSString *const kRedirect = @"http://127.0.0.1:8888/callback";

static NSString *B64URL(NSData *d) {
    NSString *s = [d base64EncodedStringWithOptions:0];
    s = [s stringByReplacingOccurrencesOfString:@"+" withString:@"-"];
    s = [s stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    return [s stringByReplacingOccurrencesOfString:@"=" withString:@""];
}

#pragma mark - Spotify sign-in sheet

@interface LoginVC : UIViewController <WKNavigationDelegate>
@property (nonatomic, strong) NSURL *url;
@property (nonatomic, copy) void (^done)(NSString *code);
@end

@implementation LoginVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Sign in to Spotify";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    WKWebView *w = [[WKWebView alloc] initWithFrame:self.view.bounds];
    w.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    w.navigationDelegate = self;
    [self.view addSubview:w];
    [w loadRequest:[NSURLRequest requestWithURL:self.url]];
}
- (void)finish:(NSString *)code {
    void (^cb)(NSString *) = self.done;
    self.done = nil;
    [self dismissViewControllerAnimated:YES completion:^{ if (cb) cb(code); }];
}
- (void)cancel { [self finish:nil]; }
- (void)webView:(WKWebView *)w decidePolicyForNavigationAction:(WKNavigationAction *)a decisionHandler:(void (^)(WKNavigationActionPolicy))h {
    NSURL *u = a.request.URL;
    if ([u.absoluteString hasPrefix:kRedirect]) {
        h(WKNavigationActionPolicyCancel);
        NSString *code = nil;
        for (NSURLQueryItem *q in [NSURLComponents componentsWithURL:u resolvingAgainstBaseURL:NO].queryItems)
            if ([q.name isEqualToString:@"code"]) code = q.value;
        [self finish:code];
        return;
    }
    h(WKNavigationActionPolicyAllow);
}
@end

#pragma mark - Main screen

@interface MainVC : UIViewController <WKScriptMessageHandler, WKNavigationDelegate>
@property (nonatomic, strong) WKWebView *web;
@property (nonatomic, strong) AVPlayer *player;
@property (nonatomic, strong) MPVolumeView *volumeView;
@property (nonatomic, strong) NSMutableDictionary *nowInfo;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic) float rate;
@property (nonatomic) BOOL wantsPlay;
@property (nonatomic, copy) NSString *artKey;
@end

@implementation MainVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];
    self.rate = 1.0;
    LoadPrivate();

    // Off-screen system volume control. Keeping it in the view tree also hides the iOS volume popup.
    self.volumeView = [[MPVolumeView alloc] initWithFrame:CGRectMake(-2000, -2000, 100, 40)];
    [self.view addSubview:self.volumeView];

    WKWebViewConfiguration *c = [WKWebViewConfiguration new];
    [c.userContentController addScriptMessageHandler:self name:@"native"];
    self.web = [[WKWebView alloc] initWithFrame:self.view.bounds configuration:c];
    self.web.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.web.navigationDelegate = self;
    self.web.opaque = NO;
    self.web.backgroundColor = [UIColor blackColor];
    self.web.scrollView.bounces = NO;
    self.web.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self.view addSubview:self.web];

    NSURL *index = [[NSBundle mainBundle] URLForResource:@"index" withExtension:@"html"];
    [self.web loadFileURL:index allowingReadAccessToURL:[index URLByDeletingLastPathComponent]];

    // Playback category only; the session is activated when a podcast starts, so Spotify is not interrupted.
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeSpokenAudio options:0 error:nil];
    [UIDevice currentDevice].batteryMonitoringEnabled = YES;
    [self setupRemoteCommands];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(ended:) name:AVPlayerItemDidPlayToEndTimeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(interrupted:) name:AVAudioSessionInterruptionNotification object:nil];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(tick) userInfo:nil repeats:YES];
}

- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }

#pragma mark JS bridge

- (void)emit:(NSString *)fn payload:(id)payload {
    NSData *d = [NSJSONSerialization dataWithJSONObject:@[payload ?: [NSNull null]] options:0 error:nil];
    if (!d) return;
    NSString *json = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    NSString *js = [NSString stringWithFormat:@"window.%@ && window.%@.apply(null, %@)", fn, fn, json];
    dispatch_async(dispatch_get_main_queue(), ^{ [self.web evaluateJavaScript:js completionHandler:nil]; });
}

- (void)reply:(NSNumber *)ident value:(id)value {
    if (ident) [self emit:@"nativeReply" payload:@{@"id": ident, @"value": value ?: [NSNull null]}];
}

- (void)userContentController:(WKUserContentController *)u didReceiveScriptMessage:(WKScriptMessage *)m {
    NSDictionary *b = m.body;
    if (![b isKindOfClass:[NSDictionary class]]) return;
    NSString *op = b[@"op"];
    NSNumber *ident = b[@"id"];
    NSDictionary *a = b[@"args"] ?: @{};

    if ([op isEqualToString:@"http"]) [self http:a ident:ident];
    else if ([op isEqualToString:@"spotifyLogin"]) [self spotifyLogin:a[@"clientId"] ident:ident];
    else if ([op isEqualToString:@"load"]) { [self load:a]; [self reply:ident value:@YES]; }
    else if ([op isEqualToString:@"play"]) { [self resume]; [self reply:ident value:@YES]; }
    else if ([op isEqualToString:@"pause"]) { [self pause]; [self reply:ident value:@YES]; }
    else if ([op isEqualToString:@"seek"]) { [self seek:[a[@"t"] doubleValue]]; [self reply:ident value:@YES]; }
    else if ([op isEqualToString:@"rate"]) {
        self.rate = [a[@"rate"] floatValue];
        if (self.wantsPlay) self.player.rate = self.rate;
        [self reply:ident value:@YES];
    }
    else if ([op isEqualToString:@"setVolume"]) {
        for (UIView *v in self.volumeView.subviews)
            if ([v isKindOfClass:[UISlider class]]) {
                UISlider *s = (UISlider *)v;
                [s setValue:[a[@"v"] floatValue] animated:NO];
                [s sendActionsForControlEvents:UIControlEventTouchUpInside];
            }
        [self reply:ident value:@YES];
    }
    else if ([op isEqualToString:@"openSpotify"]) {
        [[UIApplication sharedApplication] openURL:[NSURL URLWithString:@"spotify:"] options:@{} completionHandler:^(BOOL ok) { [self reply:ident value:@(ok)]; }];
    }
    else if ([op isEqualToString:@"haptic"]) { [self haptic:a[@"kind"]]; [self reply:ident value:@YES]; }
    else if ([op isEqualToString:@"image"]) [self image:a[@"url"] ident:ident];
    else if ([op isEqualToString:@"mr"]) {
        // If CarDeck is still the "now playing" app the command would restart our own podcast.
        if (MRSend && MRGetPID) MRGetPID(dispatch_get_main_queue(), ^(int pid) {
            BOOL ok = pid != getpid() && MRSend([a[@"cmd"] intValue], nil);
            [self reply:ident value:@(ok)];
        });
        else [self reply:ident value:@NO];
    }
    else if ([op isEqualToString:@"mrSeek"]) {
        if (MRSetElapsed) MRSetElapsed([a[@"t"] doubleValue]);
        [self reply:ident value:@YES];
    }
    else if ([op isEqualToString:@"mrRefresh"]) { self.artKey = nil; [self reply:ident value:@YES]; }
    else if ([op isEqualToString:@"spotifyOpen"]) [self spotifyOpen:a[@"uri"] bounce:[a[@"bounce"] boolValue] ident:ident];
    else [self reply:ident value:nil];
}

- (void)haptic:(NSString *)kind {
    if ([kind isEqualToString:@"tick"]) {
        [[UISelectionFeedbackGenerator new] selectionChanged];
        return;
    }
    UIImpactFeedbackStyle style = UIImpactFeedbackStyleLight;
    if ([kind isEqualToString:@"medium"]) style = UIImpactFeedbackStyleMedium;
    if ([kind isEqualToString:@"heavy"]) style = UIImpactFeedbackStyleHeavy;
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:style] impactOccurred];
}

// Album art is fetched natively so the page can read its pixels for the accent colour.
- (void)image:(NSString *)str ident:(NSNumber *)ident {
    NSURL *url = [NSURL URLWithString:str];
    if (![url.scheme isEqualToString:@"https"]) { [self reply:ident value:nil]; return; }
    [[[NSURLSession sharedSession] dataTaskWithURL:url completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        UIImage *img = d ? [UIImage imageWithData:d] : nil;
        [self reply:ident value:img ? [self dataURL:img] : nil];
    }] resume];
}

- (NSString *)dataURL:(UIImage *)img {
    CGSize size = CGSizeMake(480, 480);
    UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat defaultFormat];
    f.scale = 1;
    NSData *jpg = [[[UIGraphicsImageRenderer alloc] initWithSize:size format:f] JPEGDataWithCompressionQuality:0.85 actions:^(UIGraphicsImageRendererContext *c) {
        [img drawInRect:CGRectMake(0, 0, size.width, size.height)];
    }];
    return [@"data:image/jpeg;base64," stringByAppendingString:[jpg base64EncodedStringWithOptions:0]];
}

// Open a link in Spotify, then (optionally) press play and bring CarDeck back to the front.
- (void)spotifyOpen:(NSString *)uri bounce:(BOOL)bounce ident:(NSNumber *)ident {
    NSURL *url = [NSURL URLWithString:uri];
    if (![url.scheme isEqualToString:@"spotify"]) { [self reply:ident value:@NO]; return; }
    // Give up the audio session so iOS treats Spotify as the playing app.
    self.wantsPlay = NO;
    [self.player pause];
    [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = nil;
    [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];

    UIApplication *app = [UIApplication sharedApplication];
    __block UIBackgroundTaskIdentifier task = [app beginBackgroundTaskWithExpirationHandler:^{
        [app endBackgroundTask:task];
        task = UIBackgroundTaskInvalid;
    }];
    [app openURL:url options:@{} completionHandler:^(BOOL ok) {
        [self reply:ident value:@(ok)];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (ok && bounce) {
                if (MRSend) MRSend(0, nil);
                if (SBSLaunch) SBSLaunch((__bridge CFStringRef)[NSBundle mainBundle].bundleIdentifier, false);
            }
            if (task != UIBackgroundTaskInvalid) [app endBackgroundTask:task];
            task = UIBackgroundTaskInvalid;
        });
    }];
}

// Report what another app (Spotify) is playing.
- (void)pollNowPlaying {
    if (!MRGetInfo || !MRGetPID) return;
    MRGetPID(dispatch_get_main_queue(), ^(int pid) {
        if (pid == getpid()) return;
        MRGetInfo(dispatch_get_main_queue(), ^(CFDictionaryRef ref) {
            NSDictionary *i = (__bridge NSDictionary *)ref;
            NSString *title = i[@"kMRMediaRemoteNowPlayingInfoTitle"];
            if (!title) { [self emit:@"nativeMR" payload:@{}]; return; }
            NSString *artist = i[@"kMRMediaRemoteNowPlayingInfoArtist"] ?: @"";
            double rate = [i[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] doubleValue];
            double pos = [i[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] doubleValue];
            NSDate *stamp = i[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
            if (stamp && rate > 0) pos += -[stamp timeIntervalSinceNow] * rate;
            NSMutableDictionary *out = [@{@"title": title, @"artist": artist,
                @"duration": @([i[@"kMRMediaRemoteNowPlayingInfoDuration"] doubleValue]),
                @"position": @(pos), @"playing": @(rate > 0)} mutableCopy];
            NSData *art = i[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
            NSString *key = [NSString stringWithFormat:@"%@|%@|%lu", title, artist, (unsigned long)art.length];
            if (![key isEqualToString:self.artKey]) {
                self.artKey = key;
                UIImage *img = art ? [UIImage imageWithData:art] : nil;
                out[@"art"] = img ? [self dataURL:img] : @"";
            }
            [self emit:@"nativeMR" payload:out];
        });
    });
}

// Requests go through NSURLSession so the page is not blocked by CORS.
- (void)http:(NSDictionary *)a ident:(NSNumber *)ident {
    NSURL *url = [NSURL URLWithString:a[@"url"]];
    if (![url.scheme isEqualToString:@"https"]) { [self reply:ident value:@{@"status": @0, @"body": @"bad url"}]; return; }
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:url];
    r.HTTPMethod = a[@"method"] ?: @"GET";
    r.timeoutInterval = 20;
    NSDictionary *headers = a[@"headers"];
    for (NSString *k in headers) [r setValue:headers[k] forHTTPHeaderField:k];
    NSString *body = a[@"body"];
    if ([body isKindOfClass:[NSString class]]) r.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];
    else if (![r.HTTPMethod isEqualToString:@"GET"]) r.HTTPBody = [NSData data];
    [[[NSURLSession sharedSession] dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        NSString *text = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
        NSInteger status = [resp isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
        [self reply:ident value:@{@"status": @(status), @"body": text ?: (e.localizedDescription ?: @"")}];
    }] resume];
}

- (void)spotifyLogin:(NSString *)clientId ident:(NSNumber *)ident {
    uint8_t bytes[48];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(bytes), bytes) != errSecSuccess) { [self reply:ident value:nil]; return; }
    NSString *verifier = B64URL([NSData dataWithBytes:bytes length:sizeof(bytes)]);
    NSData *vd = [verifier dataUsingEncoding:NSASCIIStringEncoding];
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(vd.bytes, (CC_LONG)vd.length, hash);

    NSURLComponents *c = [NSURLComponents componentsWithString:@"https://accounts.spotify.com/authorize"];
    NSString *scope = @"user-read-playback-state user-modify-playback-state user-read-currently-playing playlist-read-private playlist-read-collaborative user-library-read user-read-recently-played";
    c.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"client_id" value:clientId],
        [NSURLQueryItem queryItemWithName:@"response_type" value:@"code"],
        [NSURLQueryItem queryItemWithName:@"redirect_uri" value:kRedirect],
        [NSURLQueryItem queryItemWithName:@"code_challenge_method" value:@"S256"],
        [NSURLQueryItem queryItemWithName:@"code_challenge" value:B64URL([NSData dataWithBytes:hash length:sizeof(hash)])],
        [NSURLQueryItem queryItemWithName:@"scope" value:scope]
    ];
    LoginVC *vc = [LoginVC new];
    vc.url = c.URL;
    vc.done = ^(NSString *code) {
        [self reply:ident value:code ? @{@"code": code, @"verifier": verifier, @"redirect": kRedirect} : nil];
    };
    [self presentViewController:[[UINavigationController alloc] initWithRootViewController:vc] animated:YES completion:nil];
}

#pragma mark Podcast player

- (void)load:(NSDictionary *)a {
    NSURL *url = [NSURL URLWithString:a[@"url"]];
    if (!url) return;
    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
    item.audioTimePitchAlgorithm = AVAudioTimePitchAlgorithmTimeDomain;
    if (!self.player) self.player = [AVPlayer playerWithPlayerItem:item];
    else [self.player replaceCurrentItemWithPlayerItem:item];
    double pos = [a[@"position"] doubleValue];
    if (pos > 0) [self.player seekToTime:CMTimeMakeWithSeconds(pos, 600)];

    self.nowInfo = [@{MPMediaItemPropertyTitle: a[@"title"] ?: @"", MPMediaItemPropertyArtist: a[@"artist"] ?: @""} mutableCopy];
    NSString *art = a[@"art"];
    if (art.length) {
        NSMutableDictionary *target = self.nowInfo;
        [[[NSURLSession sharedSession] dataTaskWithURL:[NSURL URLWithString:art] completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            UIImage *img = d ? [UIImage imageWithData:d] : nil;
            if (!img) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                target[MPMediaItemPropertyArtwork] = [[MPMediaItemArtwork alloc] initWithBoundsSize:img.size requestHandler:^UIImage *(CGSize s) { return img; }];
            });
        }] resume];
    }
    [self resume];
}

- (void)resume {
    if (!self.player.currentItem) return;
    [[AVAudioSession sharedInstance] setActive:YES error:nil];
    self.wantsPlay = YES;
    self.player.rate = self.rate;
    [self tick];
}

- (void)pause {
    self.wantsPlay = NO;
    [self.player pause];
    [self tick];
}

- (void)seek:(double)t {
    __weak MainVC *weakSelf = self;
    [self.player seekToTime:CMTimeMakeWithSeconds(MAX(0, t), 600) completionHandler:^(BOOL f) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf tick]; });
    }];
}

- (void)skip:(double)delta {
    [self seek:CMTimeGetSeconds(self.player.currentTime) + delta];
}

- (void)ended:(NSNotification *)n {
    if (n.object != self.player.currentItem) return;
    self.wantsPlay = NO;
    [self emit:@"nativeEnded" payload:@{}];
}

- (void)interrupted:(NSNotification *)n {
    NSUInteger type = [n.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
    NSUInteger opts = [n.userInfo[AVAudioSessionInterruptionOptionKey] unsignedIntegerValue];
    if (type == AVAudioSessionInterruptionTypeBegan) [self.player pause];
    else if (self.wantsPlay && (opts & AVAudioSessionInterruptionOptionShouldResume)) [self resume];
}

- (void)tick {
    [self pollNowPlaying];
    AVPlayerItem *item = self.player.currentItem;
    double pos = item ? CMTimeGetSeconds(self.player.currentTime) : 0;
    double dur = item ? CMTimeGetSeconds(item.duration) : 0;
    if (!isfinite(pos)) pos = 0;
    if (!isfinite(dur)) dur = 0;
    BOOL playing = item && self.wantsPlay && self.player.rate > 0;

    if (item && self.nowInfo && self.wantsPlay) {
        self.nowInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @(pos);
        self.nowInfo[MPMediaItemPropertyPlaybackDuration] = @(dur);
        self.nowInfo[MPNowPlayingInfoPropertyPlaybackRate] = @(self.player.rate);
        [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = self.nowInfo;
    }
    float volume = [AVAudioSession sharedInstance].outputVolume;
    for (UIView *v in self.volumeView.subviews)
        if ([v isKindOfClass:[UISlider class]]) volume = ((UISlider *)v).value;
    [self emit:@"nativeState" payload:@{
        @"position": @(pos), @"duration": @(dur), @"playing": @(playing),
        @"failed": @(item.status == AVPlayerItemStatusFailed),
        @"volume": @(volume),
        @"battery": @([UIDevice currentDevice].batteryLevel)
    }];
}

- (void)setupRemoteCommands {
    MPRemoteCommandCenter *c = [MPRemoteCommandCenter sharedCommandCenter];
    __weak MainVC *w = self;
    [c.playCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) { [w resume]; return MPRemoteCommandHandlerStatusSuccess; }];
    [c.pauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) { [w pause]; return MPRemoteCommandHandlerStatusSuccess; }];
    [c.togglePlayPauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) { w.wantsPlay ? [w pause] : [w resume]; return MPRemoteCommandHandlerStatusSuccess; }];
    c.skipBackwardCommand.preferredIntervals = @[@15];
    c.skipForwardCommand.preferredIntervals = @[@30];
    [c.skipBackwardCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) { [w skip:-15]; return MPRemoteCommandHandlerStatusSuccess; }];
    [c.skipForwardCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) { [w skip:30]; return MPRemoteCommandHandlerStatusSuccess; }];
}

// If iOS kills the web process, reload the interface.
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)w { [w reload]; }
@end

#pragma mark - App

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation AppDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)o {
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    self.window.rootViewController = [MainVC new];
    [self.window makeKeyAndVisible];
    app.idleTimerDisabled = YES;
    return YES;
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class])); }
}
