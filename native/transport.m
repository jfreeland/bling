#import <Foundation/Foundation.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include <time.h>

enum { RingOffline = -1, RingBadResponse = -2, RingRedirect = -3, RingTooLarge = -4, RingFailed = -5 };
static const NSUInteger ringBodyLimit = 1024 * 1024;

static NSURLSessionConfiguration *ringConfiguration(void) {
    NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    configuration.URLCache = nil;
    configuration.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    configuration.URLCredentialStorage = nil;
    configuration.HTTPCookieStorage = nil;
    configuration.HTTPShouldSetCookies = NO;
    configuration.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyNever;
    configuration.TLSMinimumSupportedProtocolVersion = tls_protocol_version_TLSv12;
    configuration.timeoutIntervalForRequest = 15;
    configuration.timeoutIntervalForResource = 30;
    return configuration;
}

static BOOL matches(const uint8_t *bytes, size_t length, const char *literal) {
    return length == strlen(literal) && memcmp(bytes, literal, length) == 0;
}

static NSURLRequest *ringRequest(const uint8_t *method, size_t methodLength,
                                const uint8_t *url, size_t urlLength,
                                const uint8_t *headers, size_t headerLength,
                                const uint8_t *body, size_t bodyLength) {
    const char *oauth = "https://oauth.ring.com/oauth/token";
    const char *devices = "https://api.ring.com/clients_api/ring_devices";
    BOOL post = matches(method, methodLength, "POST") && matches(url, urlLength, oauth);
    BOOL get = matches(method, methodLength, "GET") && matches(url, urlLength, devices);
    if ((!post && !get) || headerLength == 0 || headerLength > 16 * 1024 ||
        bodyLength > 128 * 1024 || (post && bodyLength == 0) || (get && bodyLength != 0)) return nil;

    NSData *encodedHeaders = [NSData dataWithBytes:headers length:headerLength];
    id object = [NSJSONSerialization JSONObjectWithData:encodedHeaders options:0 error:NULL];
    if (![object isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *fields = object;
    NSArray *allowed = post
        ? @[@"content-type", @"user-agent", @"hardware_id", @"2fa-support", @"2fa-code"]
        : @[@"authorization", @"accept", @"content-type", @"user-agent", @"hardware_id"];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:post ? @(oauth) : @(devices)]];
    request.HTTPMethod = post ? @"POST" : @"GET";
    request.HTTPShouldHandleCookies = NO;
    for (NSString *field in fields) {
        id value = fields[field];
        if (![allowed containsObject:field.lowercaseString] || ![value isKindOfClass:NSString.class] ||
            [value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return nil;
        [request setValue:value forHTTPHeaderField:field];
    }
    if (post) request.HTTPBody = [NSData dataWithBytes:body length:bodyLength];
    return request;
}

@interface RingHTTPS : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, readonly, strong) NSURLSession *session;
@property (nonatomic, readonly, strong) NSURLSessionDataTask *activeTask;
- (instancetype)initWithConfiguration:(NSURLSessionConfiguration *)configuration;
- (uint64_t)startRequest:(NSURLRequest *)request;
- (int64_t)readyLength;
- (BOOL)takeTicket:(uint64_t *)ticket status:(int32_t *)status body:(uint8_t *)body capacity:(size_t)capacity;
- (void)cancel;
@end

@implementation RingHTTPS {
    uint64_t _ticket;
    int32_t _status;
    NSMutableData *_buffer;
    BOOL _ready;
}

- (instancetype)initWithConfiguration:(NSURLSessionConfiguration *)configuration {
    if ((self = [super init])) {
        _session = [NSURLSession sessionWithConfiguration:configuration delegate:self delegateQueue:nil];
    }
    return self;
}

- (uint64_t)startRequest:(NSURLRequest *)request {
    @synchronized (self) {
        if (_activeTask || _ready) return 0;
        if (++_ticket == 0) ++_ticket;
        _status = 0;
        if (request) _activeTask = [_session dataTaskWithRequest:request];
        if (_activeTask) {
            _buffer = [NSMutableData data];
            [_activeTask resume];
        } else {
            [self finish:RingBadResponse];
        }
        return _ticket;
    }
}

- (int64_t)readyLength {
    @synchronized (self) { return _ready ? (int64_t)_buffer.length : -1; }
}

- (BOOL)takeTicket:(uint64_t *)ticket status:(int32_t *)status
             body:(uint8_t *)body capacity:(size_t)capacity {
    @synchronized (self) {
        if (!_ready || capacity < _buffer.length) return NO;
        *ticket = _ticket;
        *status = _status;
        if (_buffer.length) memcpy(body, _buffer.bytes, _buffer.length);
        _buffer = nil;
        _ready = NO;
        return YES;
    }
}

- (void)cancel {
    NSURLSessionTask *task;
    @synchronized (self) {
        task = _activeTask;
        _activeTask = nil;
        _buffer = nil;
        _ready = NO;
    }
    [task cancel];
}

// The caller holds the lock and has checked task identity (where applicable).
- (void)finish:(int32_t)status {
    _activeTask = nil;
    if (status < 0) _buffer = nil;
    _status = status;
    _ready = YES;
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
        willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
        completionHandler:(void (^)(NSURLRequest *))completion {
    (void)session;
    (void)response;
    (void)request;
    @synchronized (self) {
        if (task == _activeTask) [self finish:RingRedirect];
    }
    completion(nil);
    [task cancel];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
        didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
        completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completion {
    (void)session;
    (void)task;
    // Use macOS server trust and hostname verification. Do not supply any
    // ambient, proposed, or client credentials for other authentication.
    BOOL serverTrust = [challenge.protectionSpace.authenticationMethod
        isEqualToString:NSURLAuthenticationMethodServerTrust];
    completion(serverTrust ? NSURLSessionAuthChallengePerformDefaultHandling
                           : NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
        didReceiveResponse:(NSURLResponse *)response
        completionHandler:(void (^)(NSURLSessionResponseDisposition))completion {
    (void)session;
    NSURLSessionResponseDisposition disposition = NSURLSessionResponseCancel;
    @synchronized (self) {
        if (task == _activeTask) {
            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
                ? [(NSHTTPURLResponse *)response statusCode] : 0;
            if (status < 100 || status > 599) {
                [self finish:RingBadResponse];
            } else if (status >= 300 && status < 400) {
                [self finish:RingRedirect];
            } else if (response.expectedContentLength > (int64_t)ringBodyLimit) {
                [self finish:RingTooLarge];
            } else {
                _status = (int32_t)status;
                disposition = NSURLSessionResponseAllow;
            }
        }
    }
    completion(disposition);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    (void)session;
    @synchronized (self) {
        if (task != _activeTask) return;
        if (data.length <= ringBodyLimit - _buffer.length) {
            [_buffer appendData:data];
            return;
        }
        [self finish:RingTooLarge];
    }
    [task cancel];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    (void)session;
    @synchronized (self) {
        if (task != _activeTask) return;
        if (error) {
            BOOL offline = [error.domain isEqualToString:NSURLErrorDomain] &&
                (error.code == NSURLErrorNotConnectedToInternet || error.code == NSURLErrorNetworkConnectionLost);
            [self finish:offline ? RingOffline : RingFailed];
        } else if (!_status || (_buffer.length &&
                   ![[NSString alloc] initWithData:_buffer encoding:NSUTF8StringEncoding])) {
            [self finish:RingBadResponse];
        } else {
            [self finish:_status];
        }
    }
}
@end

static RingHTTPS *ringBridge(void) {
    static RingHTTPS *bridge;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ bridge = [[RingHTTPS alloc] initWithConfiguration:ringConfiguration()]; });
    return bridge;
}

uint64_t bling_ring_start(const uint8_t *method, size_t methodLength,
                          const uint8_t *url, size_t urlLength,
                          const uint8_t *headers, size_t headerLength,
                          const uint8_t *body, size_t bodyLength) {
    @autoreleasepool {
        return [ringBridge() startRequest:ringRequest(method, methodLength, url, urlLength,
                                                     headers, headerLength, body, bodyLength)];
    }
}

int64_t bling_ring_ready_length(void) {
    @autoreleasepool { return [ringBridge() readyLength]; }
}

bool bling_ring_take(uint64_t *ticket, int32_t *status, uint8_t *body, size_t capacity) {
    @autoreleasepool { return [ringBridge() takeTicket:ticket status:status body:body capacity:capacity]; }
}

void bling_ring_cancel(void) {
    @autoreleasepool { [ringBridge() cancel]; }
}

uint64_t bling_ring_continuous_ns(void) {
    // CLOCK_MONOTONIC_RAW is mach_continuous_time: it advances during sleep and
    // does not follow wall-clock adjustments. CLOCK_UPTIME_RAW pauses in sleep.
    return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
}

void bling_ring_device_id(uint8_t *bytes, size_t capacity) {
    @autoreleasepool {
        if (capacity == 36) memcpy(bytes, NSUUID.UUID.UUIDString.UTF8String, capacity);
    }
}
