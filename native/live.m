#import <AppKit/AppKit.h>
#import <WebRTC/WebRTC.h>
#import <WebRTC/RTCMTLNSVideoView.h>
#include <time.h>
#include "live.h"
#include "ring_http.h"

typedef enum { LiveStart, LiveOptions, LiveEnd } LiveOperation;
static const NSUInteger signalLimit = 128 * 1024;

static BOOL validHeader(NSString *value) {
    return value.length > 0 && value.length <= 8192 &&
        [value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound;
}

static NSURLRequest *liveRequest(LiveOperation operation, NSString *sessionID, int64_t deviceID,
    NSString *offer, NSString *token, NSString *device) {
    if (!validHeader(token) || !validHeader(device)) return nil;
    NSMutableDictionary *body = [@{@"session_id": sessionID} mutableCopy];
    NSString *action;
    switch (operation) {
        case LiveStart:
            if (deviceID <= 0 || offer.length == 0) return nil;
            action = @"start";
            body[@"device_id"] = @(deviceID);
            body[@"sdp"] = offer;
            body[@"protocol"] = @"webrtc";
            break;
        case LiveOptions:
            action = @"options";
            body[@"actions"] = @[@"turn_off_stealth_mode"];
            break;
        case LiveEnd:
            action = @"end";
            break;
    }
    NSURL *url = [NSURL URLWithString:[@"https://api.ring.com/integrations/v1/liveview/" stringByAppendingString:action]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = operation == LiveOptions ? @"PATCH" : @"POST";
    request.HTTPShouldHandleCookies = NO;
    [request setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [request setValue:@"android:com.ringapp" forHTTPHeaderField:@"User-Agent"];
    if (operation != LiveEnd) [request setValue:device forHTTPHeaderField:@"hardware_id"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
    return request.HTTPBody.length > 0 && request.HTTPBody.length <= signalLimit ? request : nil;
}

static NSString *liveAnswer(NSData *data) {
    id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![object isKindOfClass:NSDictionary.class]) return nil;
    id sdp = object[@"sdp"];
    return [sdp isKindOfClass:NSString.class] && [sdp hasPrefix:@"v=0"] ? sdp : nil;
}

static RTCPeerConnectionFactory *playerFactory(void) {
    static RTCPeerConnectionFactory *factory;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        RTCSetMinDebugLogLevel(RTCLoggingSeverityNone);
        if (RTCInitializeSSL()) {
            factory = [[RTCPeerConnectionFactory alloc] initWithEncoderFactory:nil
                decoderFactory:[[RTCDefaultVideoDecoderFactory alloc] init]];
        }
    });
    return factory;
}

@interface BlingVideoRenderer : NSObject <RTCVideoRenderer>
- (instancetype)initWithView:(RTCMTLNSVideoView *)view firstFrame:(dispatch_block_t)firstFrame;
- (void)invalidate;
@end

@implementation BlingVideoRenderer {
    RTCMTLNSVideoView *_view;
    dispatch_block_t _firstFrame;
    RTCVideoFrame *_nextFrame;
    BOOL _queued;
    BOOL _invalidated;
}
- (instancetype)initWithView:(RTCMTLNSVideoView *)view firstFrame:(dispatch_block_t)firstFrame {
    if ((self = [super init])) {
        _view = view;
        _firstFrame = [firstFrame copy];
    }
    return self;
}
- (void)setSize:(CGSize)size {
    dispatch_async(dispatch_get_main_queue(), ^{ [self->_view setSize:size]; });
}
- (void)renderFrame:(RTCVideoFrame *)frame {
    if (!frame) return;
    @synchronized (self) {
        if (_invalidated) return;
        _nextFrame = frame;
        if (_queued) return;
        _queued = YES;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        RTCVideoFrame *latest;
        @synchronized (self) {
            latest = self->_nextFrame;
            self->_nextFrame = nil;
            self->_queued = NO;
        }
        if (!latest || !self->_view) return;
        [self->_view renderFrame:latest];
        if (self->_firstFrame) {
            dispatch_block_t first = self->_firstFrame;
            self->_firstFrame = nil;
            first();
        }
    });
}
- (void)invalidate {
    @synchronized (self) {
        _invalidated = YES;
        _nextFrame = nil;
    }
    _view = nil;
    _firstFrame = nil;
}
@end

typedef void (^SignalReply)(NSInteger status, NSData *data);

@interface BlingPlayer : NSObject <RTCPeerConnectionDelegate, NSURLSessionDataDelegate, NSWindowDelegate>
- (void)open:(NSString *)name portrait:(BOOL)portrait deviceID:(int64_t)deviceID
       token:(NSString *)token device:(NSString *)device;
- (void)close;
@end

// Apart from WebRTC's renderer, player state and task callbacks run on the main thread.
static BlingPlayer *activePlayer;
static NSUInteger retiringPlayers;

static NSPanel *makeLiveWindow(NSString *name, BOOL portrait) {
    NSRect bounds = portrait ? NSMakeRect(0, 0, 350, 560) : NSMakeRect(0, 0, 640, 360);
    NSPanel *window = [[NSPanel alloc] initWithContentRect:bounds
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO;
    window.title = name.length ? name : @"Ring Live View";
    window.level = NSFloatingWindowLevel;
    // A permission prompt or another app may take focus while live view starts.
    window.hidesOnDeactivate = NO;
    window.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace |
        NSWindowCollectionBehaviorCanJoinAllApplications;
    window.contentMinSize = NSMakeSize(260, 190);
    NSPoint pointer = NSEvent.mouseLocation;
    NSScreen *screen = NSScreen.mainScreen;
    for (NSScreen *candidate in NSScreen.screens) {
        if (NSPointInRect(pointer, candidate.frame)) {
            screen = candidate;
            break;
        }
    }
    if (screen) {
        NSRect visible = screen.visibleFrame;
        NSRect frame = window.frame;
        frame.size.width = MIN(NSWidth(frame), NSWidth(visible));
        frame.size.height = MIN(NSHeight(frame), NSHeight(visible));
        frame.origin = NSMakePoint(NSMidX(visible) - NSWidth(frame) / 2, NSMidY(visible) - NSHeight(frame) / 2);
        [window setFrame:frame display:NO];
    } else [window center];
    return window;
}

@implementation BlingPlayer {
    NSPanel *_window;
    NSTextField *_message;
    RTCMTLNSVideoView *_video;
    BlingVideoRenderer *_renderer;
    RTCVideoTrack *_track;
    RTCPeerConnection *_peer;
    NSURLSession *_http;
    NSURLSessionDataTask *_request;
    NSURLSessionDataTask *_endRequest;
    NSMutableData *_body;
    SignalReply _reply;
    NSString *_sessionID;
    NSString *_token;
    NSString *_device;
    int64_t _deviceID;
    BOOL _finished;
    BOOL _offerReady;
    BOOL _startSent;
    BOOL _retiring;
    BOOL _firstFrame;
}

- (void)open:(NSString *)name portrait:(BOOL)portrait deviceID:(int64_t)deviceID
       token:(NSString *)token device:(NSString *)device {
    _sessionID = NSUUID.UUID.UUIDString.lowercaseString;
    _token = token;
    _device = device;
    _deviceID = deviceID;
    _window = makeLiveWindow(name, portrait);
    _window.delegate = self;

    NSView *content = _window.contentView;
    content.wantsLayer = YES;
    content.layer.backgroundColor = NSColor.blackColor.CGColor;
    _video = [[RTCMTLNSVideoView alloc] initWithFrame:content.bounds];
    _video.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [content addSubview:_video];
    _message = [NSTextField wrappingLabelWithString:@"Connecting to Ring…"];
    _message.alignment = NSTextAlignmentCenter;
    _message.textColor = NSColor.whiteColor;
    _message.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:_message];
    [NSLayoutConstraint activateConstraints:@[
        [_message.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
        [_message.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        [_message.widthAnchor constraintLessThanOrEqualToAnchor:content.widthAnchor multiplier:0.82]
    ]];
    [NSApp activate];
    [_window makeKeyAndOrderFront:nil];
    if (!NSApp.isActive) [_window orderFrontRegardless];

    __weak BlingPlayer *weakSelf = self;
    _renderer = [[BlingVideoRenderer alloc] initWithView:_video firstFrame:^{
        BlingPlayer *player = weakSelf;
        if (player && !player->_finished) {
            player->_firstFrame = YES;
            player->_message.hidden = YES;
        }
    }];
    NSURLSessionConfiguration *configuration = ringConfiguration();
    configuration.timeoutIntervalForRequest = 10;
    configuration.timeoutIntervalForResource = 12;
    _http = [NSURLSession sessionWithConfiguration:configuration delegate:self delegateQueue:NSOperationQueue.mainQueue];

    RTCConfiguration *rtc = [[RTCConfiguration alloc] init];
    rtc.sdpSemantics = RTCSdpSemanticsUnifiedPlan;
    rtc.bundlePolicy = RTCBundlePolicyMaxBundle;
    rtc.rtcpMuxPolicy = RTCRtcpMuxPolicyRequire;
    // STUN is for address discovery only; no token or media is sent to it.
    rtc.iceServers = @[[[RTCIceServer alloc] initWithURLStrings:
        @[@"stun:stun.kinesisvideo.us-east-1.amazonaws.com:443"]]];
    RTCMediaConstraints *constraints = [[RTCMediaConstraints alloc] initWithMandatoryConstraints:nil optionalConstraints:nil];
    _peer = [playerFactory() peerConnectionWithConfiguration:rtc constraints:constraints delegate:self];
    RTCRtpTransceiverInit *receive = [[RTCRtpTransceiverInit alloc] init];
    receive.direction = RTCRtpTransceiverDirectionRecvOnly;
    [_peer addTransceiverOfType:RTCRtpMediaTypeAudio init:receive];
    if (![_peer addTransceiverOfType:RTCRtpMediaTypeVideo init:receive]) {
        [self fail:@"Could not start the video player."];
        return;
    }

    [_peer offerForConstraints:constraints completionHandler:^(RTCSessionDescription *offer, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf setOffer:error ? nil : offer];
        });
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 24 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        BlingPlayer *player = weakSelf;
        if (player && !player->_finished && !player->_firstFrame)
            [player fail:@"No video arrived. Choose the camera again to retry."];
    });
}

- (void)setOffer:(RTCSessionDescription *)offer {
    if (_finished) return;
    if (!offer) { [self fail:@"Could not prepare the live connection."]; return; }
    __weak BlingPlayer *weakSelf = self;
    [_peer setLocalDescription:offer completionHandler:^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            BlingPlayer *player = weakSelf;
            if (!player || player->_finished) return;
            if (error) { [player fail:@"Could not prepare the live connection."]; return; }
            player->_offerReady = YES;
            if (player->_peer.iceGatheringState == RTCIceGatheringStateComplete) [player sendOffer];
            else dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                [weakSelf sendOffer];
            });
        });
    }];
}

- (void)sendOffer {
    if (_finished || !_offerReady || _startSent) return;
    NSURLRequest *start = liveRequest(LiveStart, _sessionID, _deviceID, _peer.localDescription.sdp, _token, _device);
    if (!start) { [self fail:@"Could not prepare the Ring request."]; return; }
    _startSent = YES;
    __weak BlingPlayer *weakSelf = self;
    [self send:start reply:^(NSInteger status, NSData *data) {
        BlingPlayer *player = weakSelf;
        if (!player || player->_finished) return;
        if (status != 200 && status != 201) {
            [player fail:status == 401 || status == 403
                ? @"Ring denied live view for this camera."
                : @"Ring couldn't start the live view. Choose the camera again to retry."];
            return;
        }
        NSString *sdp = liveAnswer(data);
        if (!sdp) { [player fail:@"Ring returned an invalid live view response."]; return; }
        [player applyAnswer:sdp];
    }];
}

- (void)applyAnswer:(NSString *)sdp {
    __weak BlingPlayer *weakSelf = self;
    RTCSessionDescription *answer = [[RTCSessionDescription alloc] initWithType:RTCSdpTypeAnswer sdp:sdp];
    [_peer setRemoteDescription:answer completionHandler:^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            BlingPlayer *player = weakSelf;
            if (!player || player->_finished) return;
            if (error) { [player fail:@"Could not connect to the camera."]; return; }
            for (RTCRtpReceiver *receiver in player->_peer.receivers) [player attachTrack:receiver.track];
        });
    }];
    NSURLRequest *activate = liveRequest(LiveOptions, _sessionID, _deviceID, nil, _token, _device);
    [self send:activate reply:^(NSInteger status, NSData *data) {
        (void)data;
        // The camera may already be sending; let a real first frame or the
        // connection timeout decide success when Ring doesn't accept this option.
        if (status == 401 || status == 403) [weakSelf fail:@"Ring denied live view for this camera."];
    }];
}

- (void)attachTrack:(RTCMediaStreamTrack *)track {
    if (_finished || !track) return;
    if ([track isKindOfClass:RTCAudioTrack.class]) track.isEnabled = NO;
    if (![track isKindOfClass:RTCVideoTrack.class] || track == _track) return;
    [_track removeRenderer:_renderer];
    _track = (RTCVideoTrack *)track;
    [_track addRenderer:_renderer];
}

- (void)send:(NSURLRequest *)request reply:(SignalReply)reply {
    if (!request) { reply(0, nil); return; }
    _reply = [reply copy];
    _body = [NSMutableData data];
    _request = [_http dataTaskWithRequest:request];
    [_request resume];
}

- (void)URLSession:(NSURLSession *)session
didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
 completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completion {
    (void)session;
    completion(ringTrust(challenge), nil);
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *))completion {
    (void)session; (void)response; (void)request;
    completion(nil);
    [task cancel];
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completion {
    (void)session;
    BOOL accept = task == _request && [response isKindOfClass:NSHTTPURLResponse.class]
        && response.expectedContentLength <= (int64_t)signalLimit;
    completion(accept ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    (void)session;
    if (task != _request) return;
    if (data.length <= signalLimit - _body.length) [_body appendData:data];
    else [task cancel];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    (void)session;
    if (task == _endRequest) {
        _endRequest = nil;
        [self finishHTTP];
        return;
    }
    if (task != _request) return;
    NSInteger status = !error && [task.response isKindOfClass:NSHTTPURLResponse.class]
        ? ((NSHTTPURLResponse *)task.response).statusCode : 0;
    SignalReply reply = _reply;
    NSData *body = _body;
    _request = nil;
    _reply = nil;
    _body = nil;
    if (_finished) [self sendEnd];
    else if (reply) reply(status, body);
}

- (void)stopConnection {
    if (_finished) return;
    _finished = YES;
    [_track removeRenderer:_renderer];
    _track = nil;
    [_renderer invalidate];
    _renderer = nil;
    _peer.delegate = nil;
    [_peer close];
    _peer = nil;
    _reply = nil;
    if (_startSent) {
        _retiring = YES;
        retiringPlayers++;
        // Let a dispatched start settle before ending that server session.
        // The peer and video are already closed; no late reply can apply SDP.
        if ([_request.originalRequest.URL.lastPathComponent isEqualToString:@"start"]) return;
    }
    [_request cancel];
    _request = nil;
    _body = nil;
    [self sendEnd];
}

- (void)sendEnd {
    NSURLRequest *end = _startSent ? liveRequest(LiveEnd, _sessionID, _deviceID, nil, _token, _device) : nil;
    _token = nil;
    _device = nil;
    if (end && _http) {
        _endRequest = [_http dataTaskWithRequest:end];
        [_endRequest resume];
    } else [self finishHTTP];
}

- (void)finishHTTP {
    [_http finishTasksAndInvalidate];
    _http = nil;
    if (_retiring) {
        retiringPlayers--;
        _retiring = NO;
    }
}

- (void)fail:(NSString *)message {
    if (_finished) return;
    [self stopConnection];
    _video.hidden = YES;
    _message.stringValue = message;
    _message.hidden = NO;
}

- (void)close {
    [self stopConnection];
    _window.delegate = nil;
    [_window close];
    _window = nil;
}
- (void)windowWillClose:(NSNotification *)note {
    (void)note;
    [self stopConnection];
    _window = nil;
    if (activePlayer == self) activePlayer = nil;
}

- (void)peerConnection:(RTCPeerConnection *)peer didChangeIceGatheringState:(RTCIceGatheringState)state {
    if (state == RTCIceGatheringStateComplete) dispatch_async(dispatch_get_main_queue(), ^{ [self sendOffer]; });
}
- (void)peerConnection:(RTCPeerConnection *)peer didChangeIceConnectionState:(RTCIceConnectionState)state {
    if (state == RTCIceConnectionStateFailed || state == RTCIceConnectionStateClosed) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self fail:@"The live connection ended. Choose the camera to reconnect."];
        });
    } else if (state == RTCIceConnectionStateDisconnected) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (self->_peer.iceConnectionState == RTCIceConnectionStateDisconnected)
                [self fail:@"The live connection ended. Choose the camera to reconnect."];
        });
    }
}
- (void)peerConnection:(RTCPeerConnection *)peer didAddReceiver:(RTCRtpReceiver *)receiver streams:(NSArray<RTCMediaStream *> *)streams {
    RTCMediaStreamTrack *track = receiver.track;
    dispatch_async(dispatch_get_main_queue(), ^{ [self attachTrack:track]; });
}
- (void)peerConnection:(RTCPeerConnection *)peer didChangeSignalingState:(RTCSignalingState)state {}
- (void)peerConnection:(RTCPeerConnection *)peer didAddStream:(RTCMediaStream *)stream {}
- (void)peerConnection:(RTCPeerConnection *)peer didRemoveStream:(RTCMediaStream *)stream {}
- (void)peerConnectionShouldNegotiate:(RTCPeerConnection *)peer {}
- (void)peerConnection:(RTCPeerConnection *)peer didGenerateIceCandidate:(RTCIceCandidate *)candidate {}
- (void)peerConnection:(RTCPeerConnection *)peer didRemoveIceCandidates:(NSArray<RTCIceCandidate *> *)candidates {}
- (void)peerConnection:(RTCPeerConnection *)peer didOpenDataChannel:(RTCDataChannel *)channel {}
@end

__attribute__((visibility("default")))
void bling_live_stop(void) {
    [activePlayer close];
    activePlayer = nil;
}

__attribute__((visibility("default")))
void bling_live_shutdown(void) {
    bling_live_stop();
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) + NSEC_PER_SEC;
    while (retiringPlayers > 0 && clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) < deadline) {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.025]];
    }
}

static NSString *decode(const uint8_t *bytes, size_t length) {
    return [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
}

__attribute__((visibility("default")))
bool bling_live_open(int64_t id, bool portrait,
    const uint8_t *name, size_t nameLength, const uint8_t *token, size_t tokenLength,
    const uint8_t *device, size_t deviceLength) {
    @autoreleasepool {
        if (!NSThread.isMainThread || id <= 0 || nameLength > 4096 || tokenLength > 8192 || deviceLength > 512)
            return false;
        NSString *auth = decode(token, tokenLength);
        NSString *install = decode(device, deviceLength);
        if (!validHeader(auth) || !validHeader(install)) return false;
        bling_live_stop();
        activePlayer = [[BlingPlayer alloc] init];
        [activePlayer open:decode(name, nameLength) portrait:portrait deviceID:id token:auth device:install];
        return true;
    }
}
