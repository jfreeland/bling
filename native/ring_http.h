#ifndef BLING_RING_HTTP_H
#define BLING_RING_HTTP_H
#import <Foundation/Foundation.h>

static NSURLSessionConfiguration *ringConfiguration(void) {
    NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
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

static NSURLSessionAuthChallengeDisposition ringTrust(NSURLAuthenticationChallenge *challenge) {
    return [challenge.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust]
        ? NSURLSessionAuthChallengePerformDefaultHandling
        : NSURLSessionAuthChallengeCancelAuthenticationChallenge;
}
#endif
