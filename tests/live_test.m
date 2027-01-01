#include <assert.h>
#include <stdatomic.h>
#import "../native/live.m"
#import <WebRTC/RTCCVPixelBuffer.h>

static BOOL waitFor(NSTimeInterval seconds, BOOL (^done)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!done() && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    return done();
}

static RTCSessionDescription *description(RTCPeerConnection *peer, BOOL offer) {
    __block RTCSessionDescription *value;
    __block BOOL done = NO;
    RTCCreateSessionDescriptionCompletionHandler handler = ^(RTCSessionDescription *result, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            assert(!error);
            value = result;
            done = YES;
        });
    };
    RTCMediaConstraints *constraints = [[RTCMediaConstraints alloc] initWithMandatoryConstraints:nil optionalConstraints:nil];
    if (offer) [peer offerForConstraints:constraints completionHandler:handler];
    else [peer answerForConstraints:constraints completionHandler:handler];
    assert(waitFor(4, ^BOOL { return done; }));
    return value;
}

static void setDescription(RTCPeerConnection *peer, RTCSessionDescription *sdp, BOOL local) {
    __block BOOL done = NO;
    RTCSetSessionDescriptionCompletionHandler handler = ^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ assert(!error); done = YES; });
    };
    if (local) [peer setLocalDescription:sdp completionHandler:handler];
    else [peer setRemoteDescription:sdp completionHandler:handler];
    assert(waitFor(4, ^BOOL { return done; }));
    if (local) assert(waitFor(4, ^BOOL { return peer.iceGatheringState == RTCIceGatheringStateComplete; }));
}

static void loopbackVideo(void) {
    RTCConfiguration *configuration = [[RTCConfiguration alloc] init];
    configuration.sdpSemantics = RTCSdpSemanticsUnifiedPlan;
    RTCMediaConstraints *constraints = [[RTCMediaConstraints alloc] initWithMandatoryConstraints:nil optionalConstraints:nil];
    RTCPeerConnection *receiver = [playerFactory() peerConnectionWithConfiguration:configuration constraints:constraints delegate:nil];
    RTCRtpTransceiverInit *receiveOnly = [[RTCRtpTransceiverInit alloc] init];
    receiveOnly.direction = RTCRtpTransceiverDirectionRecvOnly;
    [receiver addTransceiverOfType:RTCRtpMediaTypeAudio init:receiveOnly];
    assert([receiver addTransceiverOfType:RTCRtpMediaTypeVideo init:receiveOnly]);
    RTCSessionDescription *offer = description(receiver, YES);
    assert([offer.sdp containsString:@"H264/90000"] && [offer.sdp containsString:@"a=recvonly"]);
    setDescription(receiver, offer, YES);

    RTCPeerConnectionFactory *senderFactory = [[RTCPeerConnectionFactory alloc]
        initWithEncoderFactory:[[RTCDefaultVideoEncoderFactory alloc] init]
        decoderFactory:[[RTCDefaultVideoDecoderFactory alloc] init]];
    RTCPeerConnection *sender = [senderFactory peerConnectionWithConfiguration:configuration constraints:constraints delegate:nil];
    setDescription(sender, receiver.localDescription, NO);
    RTCVideoSource *source = [senderFactory videoSource];
    RTCVideoTrack *outgoing = [senderFactory videoTrackWithSource:source trackId:@"fixture-video"];
    assert([sender addTrack:outgoing streamIds:@[@"fixture-stream"]]);
    setDescription(sender, description(sender, NO), YES);
    setDescription(receiver, sender.localDescription, NO);

    RTCVideoTrack *incoming;
    for (RTCRtpReceiver *media in receiver.receivers) {
        if ([media.track isKindOfClass:RTCVideoTrack.class]) incoming = (RTCVideoTrack *)media.track;
    }
    assert(incoming);
    __block BOOL rendered = NO;
    [NSApplication sharedApplication];
    RTCMTLNSVideoView *surface = [[RTCMTLNSVideoView alloc] initWithFrame:NSMakeRect(0, 0, 320, 240)];
    BlingVideoRenderer *renderer = [[BlingVideoRenderer alloc] initWithView:surface firstFrame:^{ rendered = YES; }];
    [incoming addRenderer:renderer];

    CVPixelBufferRef pixels = NULL;
    assert(CVPixelBufferCreate(kCFAllocatorDefault, 320, 240, kCVPixelFormatType_32BGRA,
        (__bridge CFDictionaryRef)@{(__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &pixels)
        == kCVReturnSuccess);
    RTCVideoCapturer *capturer = [[RTCVideoCapturer alloc] initWithDelegate:source];
    RTCCVPixelBuffer *buffer = [[RTCCVPixelBuffer alloc] initWithPixelBuffer:pixels];
    CVPixelBufferRelease(pixels);
    for (int i = 0; i < 150 && !rendered; ++i) {
        RTCVideoFrame *frame = [[RTCVideoFrame alloc] initWithBuffer:buffer rotation:RTCVideoRotation_0
            timeStampNs:(int64_t)clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)];
        [capturer.delegate capturer:capturer didCaptureVideoFrame:frame];
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
    }
    assert(rendered);
    [incoming removeRenderer:renderer];
    [receiver close];
    [sender close];
}

static void rejectsUnexpectedHTTP(NSURLRequest *request) {
    BlingPlayer *player = [[BlingPlayer alloc] init];
    NSURLSession *session = [NSURLSession sessionWithConfiguration:ringConfiguration()];
    NSURLSessionDataTask *task = [session dataTaskWithRequest:request];
    [player setValue:task forKey:@"request"];
    NSHTTPURLResponse *large = [[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:200
        HTTPVersion:@"HTTP/1.1" headerFields:@{@"Content-Length": @(signalLimit + 1).stringValue}];
    [player URLSession:session dataTask:task didReceiveResponse:large
        completionHandler:^(NSURLSessionResponseDisposition disposition) {
            assert(disposition == NSURLSessionResponseCancel);
        }];
    NSHTTPURLResponse *redirect = [[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:302
        HTTPVersion:@"HTTP/1.1" headerFields:nil];
    [player URLSession:session task:task willPerformHTTPRedirection:redirect
        newRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://example.invalid"]]
        completionHandler:^(NSURLRequest *next) { assert(next == nil); }];
    [player close];
    [player URLSession:session dataTask:task didReceiveResponse:redirect
        completionHandler:^(NSURLSessionResponseDisposition disposition) {
            assert(disposition == NSURLSessionResponseCancel);
        }];
    [session invalidateAndCancel];
}

static atomic_bool fixtureSawStart, fixtureRepliedStart, fixtureSawEnd, fixtureEndedEarly;

@interface DelayedLiveProtocol : NSURLProtocol
@end
@implementation DelayedLiveProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { return request != nil; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)reply {
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL
        statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:nil];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocolDidFinishLoading:self];
}
- (void)startLoading {
    if ([self.request.URL.path hasSuffix:@"/start"]) {
        atomic_store(&fixtureSawStart, true);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            atomic_store(&fixtureRepliedStart, true);
            [self reply];
        });
    } else {
        assert([self.request.URL.path hasSuffix:@"/end"]);
        atomic_store(&fixtureEndedEarly, !atomic_load(&fixtureRepliedStart));
        atomic_store(&fixtureSawEnd, true);
        [self reply];
    }
}
- (void)stopLoading {}
@end

static void closesAfterPendingStart(NSURLRequest *request) {
    BlingPlayer *player = [[BlingPlayer alloc] init];
    NSURLSessionConfiguration *configuration = ringConfiguration();
    configuration.protocolClasses = @[DelayedLiveProtocol.class];
    [player setValue:[NSURLSession sessionWithConfiguration:configuration delegate:player
        delegateQueue:NSOperationQueue.mainQueue] forKey:@"http"];
    [player setValue:@"fixture-session" forKey:@"sessionID"];
    [player setValue:@"fixture-token" forKey:@"token"];
    [player setValue:@"fixture-device" forKey:@"device"];
    [player setValue:@YES forKey:@"startSent"];
    [player send:request reply:^(NSInteger status, NSData *data) {
        (void)status; (void)data;
        assert(false && "A closed player should never apply the start reply");
    }];
    assert(waitFor(2, ^BOOL { return atomic_load(&fixtureSawStart); }));
    [player close];
    bling_live_shutdown();
    assert(atomic_load(&fixtureSawEnd));
    assert(!atomic_load(&fixtureEndedEarly));
}

@interface MainThreadVideoSurface : RTCMTLNSVideoView
@property (atomic) BOOL resizedOnMain;
@property (atomic) BOOL resized;
@end
@implementation MainThreadVideoSurface
- (void)setSize:(CGSize)size {
    (void)size;
    self.resizedOnMain = NSThread.isMainThread;
    self.resized = YES;
}
@end

static void sizesVideoOnMain(void) {
    [NSApplication sharedApplication];
    MainThreadVideoSurface *surface = [[MainThreadVideoSurface alloc] initWithFrame:NSMakeRect(0, 0, 320, 240)];
    BlingVideoRenderer *renderer = [[BlingVideoRenderer alloc] initWithView:surface firstFrame:^{}];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{ [renderer setSize:CGSizeMake(320, 240)]; });
    assert(waitFor(2, ^BOOL { return surface.resized; }));
    assert(surface.resizedOnMain);
    surface.resized = NO;
    [renderer setSize:CGSizeMake(640, 480)];
    [renderer invalidate];
    assert(!waitFor(0.1, ^BOOL { return surface.resized; }));
}

static void playerWindowSurvivesAppDeactivation(void) {
    [NSApplication sharedApplication];
    NSWindow *window = makeLiveWindow(@"Fixture", YES);
    assert(!window.hidesOnDeactivate);
    assert(window.collectionBehavior & NSWindowCollectionBehaviorMoveToActiveSpace);
    assert(window.collectionBehavior & NSWindowCollectionBehaviorCanJoinAllApplications);
    assert(NSHeight(window.contentView.frame) > NSWidth(window.contentView.frame));
    [window close];
}

int main(void) {
    @autoreleasepool {
        NSURLRequest *start = liveRequest(LiveStart, @"fixture-session", 35,
            @"v=0\r\n", @"fixture-token", @"fixture-device");
        assert([start.URL.absoluteString isEqualToString:
            @"https://api.ring.com/integrations/v1/liveview/start"]);
        assert([start.HTTPMethod isEqualToString:@"POST"]);
        assert([[start valueForHTTPHeaderField:@"Authorization"] isEqualToString:@"Bearer fixture-token"]);
        assert([[start valueForHTTPHeaderField:@"hardware_id"] isEqualToString:@"fixture-device"]);
        NSDictionary *body = [NSJSONSerialization JSONObjectWithData:start.HTTPBody options:0 error:NULL];
        assert([body[@"device_id"] isEqual:@35] && [body[@"protocol"] isEqual:@"webrtc"]);
        assert([body[@"session_id"] isEqual:@"fixture-session"] && [body[@"sdp"] isEqual:@"v=0\r\n"]);

        NSURLRequest *options = liveRequest(LiveOptions, @"fixture-session", 35, nil, @"token", @"device");
        assert([options.URL.path hasSuffix:@"/options"] && [options.HTTPMethod isEqualToString:@"PATCH"]);
        body = [NSJSONSerialization JSONObjectWithData:options.HTTPBody options:0 error:NULL];
        assert([body[@"actions"] isEqual:@[@"turn_off_stealth_mode"]]);

        NSURLRequest *end = liveRequest(LiveEnd, @"fixture-session", 35, nil, @"token", @"device");
        assert([end.URL.path hasSuffix:@"/end"] && [end.HTTPMethod isEqualToString:@"POST"]);
        body = [NSJSONSerialization JSONObjectWithData:end.HTTPBody options:0 error:NULL];
        assert(body.count == 1 && [body[@"session_id"] isEqual:@"fixture-session"]);
        assert(liveRequest(LiveStart, @"session", 35, @"v=0", @"bad\r\ntoken", @"device") == nil);
        NSData *json = [@"{\"sdp\":\"v=0\\r\\nm=video 9 UDP/TLS/RTP/SAVPF 96\\r\\n\"}" dataUsingEncoding:NSUTF8StringEncoding];
        assert([liveAnswer(json) hasPrefix:@"v=0"]);
        assert(liveAnswer([@"{\"sdp\":42}" dataUsingEncoding:NSUTF8StringEncoding]) == nil);
        rejectsUnexpectedHTTP(start);
        closesAfterPendingStart(start);
        sizesVideoOnMain();
        playerWindowSurvivesAppDeactivation();
        loopbackVideo();
    }
    puts("Native live-view signaling and video loopback passed");
    return 0;
}
