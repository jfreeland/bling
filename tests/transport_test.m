#import <Foundation/Foundation.h>
#include <assert.h>
#include <stdio.h>
#include <time.h>

#import "../native/transport.m"

static NSString *const OAuthURL = @"https://oauth.ring.com/oauth/token";
static NSString *const DevicesURL = @"https://api.ring.com/clients_api/ring_devices";

@interface RingFixtureProtocol : NSURLProtocol
@end

@implementation RingFixtureProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    // Intercept every request in the fixture session, including an unexpected URL.
    return request != nil;
}
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    NSString *fixture = [self.request valueForHTTPHeaderField:@"hardware_id"];
    assert([self.request.URL.absoluteString isEqualToString:DevicesURL]);
    assert([self.request.HTTPMethod isEqualToString:@"GET"]);
    assert([[self.request valueForHTTPHeaderField:@"Authorization"] isEqualToString:@"Bearer synthetic"]);
    assert([self.request valueForHTTPHeaderField:@"Cookie"] == nil);
    if ([fixture isEqualToString:@"hold"]) return;
    BOOL untrusted = [fixture isEqualToString:@"untrusted"];
    if (untrusted || [fixture isEqualToString:@"offline"]) {
        [self.client URLProtocol:self didFailWithError:
            [NSError errorWithDomain:NSURLErrorDomain
                code:untrusted ? NSURLErrorServerCertificateUntrusted : NSURLErrorNotConnectedToInternet
                userInfo:nil]];
        return;
    }
    BOOL large = [fixture isEqualToString:@"large"];
    BOOL declared = [fixture isEqualToString:@"declared"];
    BOOL invalidUTF8 = [fixture isEqualToString:@"invalid-utf8"];
    BOOL badStatus = [fixture isEqualToString:@"unfollowable-redirect"];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL
        statusCode:badStatus ? 302 : 200 HTTPVersion:@"HTTP/1.1"
        headerFields:declared ? @{@"Content-Length": @"1048577"} : @{@"Set-Cookie": @"test=fixture"}];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageAllowed];
    if (large) {
        NSData *chunk = [NSMutableData dataWithLength:65536];
        for (int i = 0; i < 17; i++) [self.client URLProtocol:self didLoadData:chunk];
    } else if (invalidUTF8) {
        const unsigned char bytes[] = {0xff};
        [self.client URLProtocol:self didLoadData:[NSData dataWithBytes:bytes length:sizeof(bytes)]];
    } else {
        [self.client URLProtocol:self didLoadData:[@"{\"doorbots\":" dataUsingEncoding:NSUTF8StringEncoding]];
        [self.client URLProtocol:self didLoadData:[@"[]}" dataUsingEncoding:NSUTF8StringEncoding]];
    }
    [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {}
@end

static uint64_t startFixture(RingHTTPS *bridge, NSString *fixture) {
    NSData *headers = [NSJSONSerialization dataWithJSONObject:@{
        @"Authorization": @"Bearer synthetic", @"hardware_id": fixture
    } options:0 error:NULL];
    NSData *url = [DevicesURL dataUsingEncoding:NSUTF8StringEncoding];
    return [bridge startRequest:ringRequest(
        (const uint8_t *)"GET", 3, url.bytes, url.length, headers.bytes, headers.length, NULL, 0)];
}

static void expectResult(RingHTTPS *bridge, uint64_t expectedTicket, int32_t expectedStatus, const char *body) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
    while ([bridge readyLength] < 0 && deadline.timeIntervalSinceNow > 0) {
        [NSThread sleepForTimeInterval:0.001];
    }
    assert([bridge readyLength] == (int64_t)strlen(body));
    uint64_t ticket = 0;
    int32_t status = 0;
    uint8_t bytes[32] = {0};
    assert([bridge takeTicket:&ticket status:&status body:bytes capacity:sizeof(bytes)]);
    assert(ticket == expectedTicket && status == expectedStatus && strcmp((char *)bytes, body) == 0);
    assert([bridge readyLength] == -1);
}

static NSURLRequest *makeRequest(NSString *method, NSString *url, NSString *headers, NSString *body) {
    NSData *m = [method dataUsingEncoding:NSUTF8StringEncoding];
    NSData *u = [url dataUsingEncoding:NSUTF8StringEncoding];
    NSData *h = [headers dataUsingEncoding:NSUTF8StringEncoding];
    NSData *b = [body dataUsingEncoding:NSUTF8StringEncoding];
    return ringRequest(m.bytes, m.length, u.bytes, u.length, h.bytes, h.length, b.bytes, b.length);
}

int main(void) {
    @autoreleasepool {
        assert(makeRequest(@"POST", OAuthURL, @"{\"2fa-code\":\"001234\"}", @"{}").HTTPBody.length == 2);
        assert([[[makeRequest(@"POST", OAuthURL, @"{\"2fa-code\":\"001234\"}", @"{}")
            allHTTPHeaderFields] allValues] containsObject:@"001234"]);
        assert(makeRequest(@"GET", DevicesURL, @"{}", @"").HTTPBody == nil);
        assert(!makeRequest(@"GET", OAuthURL, @"{}", @""));
        assert(!makeRequest(@"POST", DevicesURL, @"{}", @"{}"));
        assert(!makeRequest(@"GET", @"http://api.ring.com/clients_api/ring_devices", @"{}", @""));
        assert(!makeRequest(@"GET", [DevicesURL stringByAppendingString:@"?x=1"], @"{}", @""));
        assert(!makeRequest(@"POST", @"https://oauth.ring.com@other.invalid/oauth/token", @"{}", @"{}"));
        assert(!makeRequest(@"POST", OAuthURL, @"{\"Host\":\"other.invalid\"}", @"{}"));
        assert(!makeRequest(@"POST", OAuthURL, @"{\"2fa-code\":1234}", @"{}"));
        assert(!makeRequest(@"POST", OAuthURL, @"{\"2fa-code\":\"1\\r\\nX: injected\"}", @"{}"));

        NSURLSessionConfiguration *configuration = ringConfiguration();
        assert(!configuration.URLCache && !configuration.URLCredentialStorage && !configuration.HTTPCookieStorage);
        assert(!configuration.HTTPShouldSetCookies);
        assert(configuration.TLSMinimumSupportedProtocolVersion == tls_protocol_version_TLSv12);
        configuration.protocolClasses = @[[RingFixtureProtocol class]];
        RingHTTPS *bridge = [[RingHTTPS alloc] initWithConfiguration:configuration];

        uint64_t hold = startFixture(bridge, @"hold");
        assert(hold && [bridge readyLength] == -1 && startFixture(bridge, @"hold") == 0);
        NSURLSessionDataTask *oldTask = bridge.activeTask;
        [bridge cancel];
        uint64_t newTicket = startFixture(bridge, @"hold");
        assert(newTicket > hold);
        [bridge URLSession:bridge.session task:oldTask didCompleteWithError:nil];
        assert([bridge readyLength] == -1);
        NSURLSessionDataTask *newTask = bridge.activeTask;
        NSHTTPURLResponse *redirect = [[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:DevicesURL]
            statusCode:307 HTTPVersion:@"HTTP/1.1" headerFields:@{@"Location": @"https://other.invalid/"}];
        NSURLRequest *destination = [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://other.invalid/"]];
        __block BOOL refused = NO;
        [bridge URLSession:bridge.session task:newTask willPerformHTTPRedirection:redirect
            newRequest:destination completionHandler:^(NSURLRequest *forwarded) { refused = forwarded == nil; }];
        assert(refused);
        expectResult(bridge, newTicket, RingRedirect, "");

        expectResult(bridge, startFixture(bridge, @"ok"), 200, "{\"doorbots\":[]}");
        expectResult(bridge, startFixture(bridge, @"large"), RingTooLarge, "");
        expectResult(bridge, startFixture(bridge, @"declared"), RingTooLarge, "");
        expectResult(bridge, startFixture(bridge, @"invalid-utf8"), RingBadResponse, "");
        expectResult(bridge, startFixture(bridge, @"unfollowable-redirect"), RingRedirect, "");
        expectResult(bridge, startFixture(bridge, @"offline"), RingOffline, "");
        expectResult(bridge, startFixture(bridge, @"untrusted"), RingFailed, "");
        uint64_t discard = startFixture(bridge, @"ok");
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
        while ([bridge readyLength] < 0 && deadline.timeIntervalSinceNow > 0) {
            [NSThread sleepForTimeInterval:0.001];
        }
        assert(discard && [bridge readyLength] > 0);
        [bridge cancel];
        assert([bridge readyLength] == -1);
        [bridge.session invalidateAndCancel];
        uint64_t continuous = bling_ring_continuous_ns();
        uint64_t raw = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
        uint64_t gap = continuous > raw ? continuous - raw : raw - continuous;
        assert(continuous > 0 && raw > 0 && gap < 1000000000);
        puts("Native transport fixtures passed");
    }
    return 0;
}
