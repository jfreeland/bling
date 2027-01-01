#ifndef BLING_LIVE_H
#define BLING_LIVE_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef bool (*BlingPlayCamera)(int64_t id, bool portrait,
    const uint8_t *name, size_t nameLength, const uint8_t *token, size_t tokenLength,
    const uint8_t *device, size_t deviceLength);
typedef void (*BlingStopCamera)(void);
typedef void (*BlingShutdownPlayer)(void);

#endif
