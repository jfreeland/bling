#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include "live.h"

static BlingPlayCamera playCamera;
static BlingStopCamera stopCamera;
static BlingShutdownPlayer shutDownPlayer;

bool bling_play_camera(int64_t id, bool portrait,
    const uint8_t *name, size_t nameLength, const uint8_t *token, size_t tokenLength,
    const uint8_t *device, size_t deviceLength) {
    @autoreleasepool {
        if (!playCamera) {
            NSURL *url = [NSBundle.mainBundle.privateFrameworksURL
                URLByAppendingPathComponent:@"libBlingLive.dylib"];
            if (!url) return false;
            void *library = dlopen(url.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
            if (!library) return false;
            BlingPlayCamera play = (BlingPlayCamera)dlsym(library, "bling_live_open");
            BlingStopCamera stop = (BlingStopCamera)dlsym(library, "bling_live_stop");
            BlingShutdownPlayer shutDown = (BlingShutdownPlayer)dlsym(library, "bling_live_shutdown");
            if (!play || !stop || !shutDown) {
                dlclose(library);
                return false;
            }
            playCamera = play;
            stopCamera = stop;
            shutDownPlayer = shutDown;
        }
        return playCamera(id, portrait, name, nameLength, token, tokenLength, device, deviceLength);
    }
}

void bling_stop_camera(void) {
    if (stopCamera) stopCamera();
}

void bling_shutdown_player(void) {
    if (shutDownPlayer) shutDownPlayer();
}
