#include "CMultitouch.h"
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <pthread.h>

typedef struct {
    float x;
    float y;
} MTPoint;

typedef struct {
    MTPoint position;
    MTPoint velocity;
} MTVector;

// Exact 96-byte MultitouchSupport.framework contact struct (matches OpenMultitouchSupport).
// Note: zTotal / zDensity represent capacitive contact area, NOT physical Force Touch strain;
// physical Force Touch stage/pressure comes from macOS NSEvent.EventType.pressure (stage == 2).
typedef struct {
    int32_t frame;
    double timestamp;
    int32_t pathIndex;
    int32_t state;
    int32_t fingerID;
    int32_t handID;
    MTVector normalizedVector;
    float zTotal;
    int32_t field9;
    float angle;
    float majorAxis;
    float minorAxis;
    MTVector absoluteVector;
    int32_t field14;
    int32_t field15;
    float zDensity;
} MTTouch;

typedef int (*MTContactCallbackFn)(void *device, MTTouch *touches, int numTouches, double timestamp, int frame);
typedef CFArrayRef (*MTDeviceCreateListFn)(void);
typedef void (*MTRegisterContactFrameCallbackFn)(void *device, MTContactCallbackFn callback);
typedef void (*MTUnregisterContactFrameCallbackFn)(void *device, MTContactCallbackFn callback);
typedef void (*MTDeviceStartFn)(void *device, int mode);
typedef void (*MTDeviceStopFn)(void *device);

static void *gFramework = NULL;
static MTDeviceCreateListFn fnCreateList = NULL;
static MTRegisterContactFrameCallbackFn fnRegister = NULL;
static MTUnregisterContactFrameCallbackFn fnUnregister = NULL;
static MTDeviceStartFn fnStart = NULL;
static MTDeviceStopFn fnStop = NULL;

static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;
static CFArrayRef gDevices = NULL;
static FacetTouchCallback gCallback = NULL;
static void *gUserInfo = NULL;
static int32_t gLastActiveFingers = -1;

static int load_framework(void) {
    if (gFramework != NULL) return 1;
    gFramework = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY);
    if (!gFramework) return 0;
    fnCreateList = (MTDeviceCreateListFn)dlsym(gFramework, "MTDeviceCreateList");
    fnRegister = (MTRegisterContactFrameCallbackFn)dlsym(gFramework, "MTRegisterContactFrameCallback");
    fnUnregister = (MTUnregisterContactFrameCallbackFn)dlsym(gFramework, "MTUnregisterContactFrameCallback");
    fnStart = (MTDeviceStartFn)dlsym(gFramework, "MTDeviceStart");
    fnStop = (MTDeviceStopFn)dlsym(gFramework, "MTDeviceStop");
    return (fnCreateList && fnRegister && fnUnregister && fnStart && fnStop) ? 1 : 0;
}

static int internal_touch_callback(void *device, MTTouch *touches, int numTouches, double timestamp, int frame);

static void stop_devices(CFArrayRef devices) {
    if (devices == NULL) return;
    if (fnUnregister && fnStop) {
        CFIndex count = CFArrayGetCount(devices);
        for (CFIndex i = 0; i < count; i++) {
            void *dev = (void *)CFArrayGetValueAtIndex(devices, i);
            if (dev) {
                fnUnregister(dev, internal_touch_callback);
                fnStop(dev);
            }
        }
    }
    CFRelease(devices);
}

static int internal_touch_callback(void *device, MTTouch *touches, int numTouches, double timestamp, int frame) {
    (void)device;
    (void)frame;

    FacetTouchFrame out = {0, 0.0f, timestamp};
    for (int i = 0; i < numTouches; i++) {
        // States 3 (making), 4 (touching), 5 (breaking) represent active finger contact on the glass
        if (touches[i].state >= 3 && touches[i].state <= 5) {
            out.activeFingers += 1;
            if (touches[i].zTotal > out.maxCapacitance) {
                out.maxCapacitance = touches[i].zTotal;
            }
        }
    }

    pthread_mutex_lock(&gLock);
    FacetTouchCallback cb = gCallback;
    void *ctx = gUserInfo;
    if (!cb) {
        pthread_mutex_unlock(&gLock);
        return 0;
    }
    // Skip redundant 100Hz+ Swift callbacks during continuous 1-2 finger pointing/scrolling;
    // notify only when finger count transitions or while 3+ fingers are down (Force Touch candidate).
    if (out.activeFingers == gLastActiveFingers && out.activeFingers < 3) {
        pthread_mutex_unlock(&gLock);
        return 0;
    }
    gLastActiveFingers = out.activeFingers;
    // Invoke while holding gLock so facet_multitouch_stop() cannot return while ctx is still in use.
    // The Swift callback never re-enters facet_multitouch_start/stop.
    cb(out, ctx);
    pthread_mutex_unlock(&gLock);
    return 0;
}

int32_t facet_multitouch_start(FacetTouchCallback callback, void *userInfo) {
    pthread_mutex_lock(&gLock);
    if (!load_framework()) {
        pthread_mutex_unlock(&gLock);
        return 0;
    }

    CFArrayRef oldDevices = gDevices;
    gDevices = NULL;
    gCallback = NULL;
    gUserInfo = NULL;
    gLastActiveFingers = -1;
    pthread_mutex_unlock(&gLock);

    // Stop previous devices outside gLock to avoid lock-order inversion with MultitouchSupport threads.
    stop_devices(oldDevices);

    CFArrayRef list = fnCreateList();
    if (!list) {
        return 0;
    }

    pthread_mutex_lock(&gLock);
    gCallback = callback;
    gUserInfo = userInfo;
    gLastActiveFingers = -1;
    gDevices = list;
    CFIndex count = CFArrayGetCount(gDevices);
    for (CFIndex i = 0; i < count; i++) {
        void *dev = (void *)CFArrayGetValueAtIndex(gDevices, i);
        if (dev) {
            fnRegister(dev, internal_touch_callback);
            fnStart(dev, 0);
        }
    }
    pthread_mutex_unlock(&gLock);
    return (int32_t)count;
}

void facet_multitouch_stop(void) {
    pthread_mutex_lock(&gLock);
    gCallback = NULL;
    gUserInfo = NULL;
    gLastActiveFingers = -1;
    CFArrayRef oldDevices = gDevices;
    gDevices = NULL;
    pthread_mutex_unlock(&gLock);

    stop_devices(oldDevices);
}
