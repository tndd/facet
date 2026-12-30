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
static int gSymbolsLoaded = 0;
static MTDeviceCreateListFn fnCreateList = NULL;
static MTRegisterContactFrameCallbackFn fnRegister = NULL;
static MTUnregisterContactFrameCallbackFn fnUnregister = NULL;
static MTDeviceStartFn fnStart = NULL;
static MTDeviceStopFn fnStop = NULL;

static pthread_mutex_t gLifecycleLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;
static CFArrayRef gDevices = NULL;
static FacetTouchCallback gCallback = NULL;
static void *gUserInfo = NULL;
static int32_t gLastActiveFingers = -1;

#define FACET_MAX_MT_DEVICES 8
typedef struct {
    void *device;
    int32_t activeFingers;
} DeviceFingerState;

static DeviceFingerState gDeviceStates[FACET_MAX_MT_DEVICES];
static int gDeviceStateCount = 0;

static void reset_device_states_locked(void) {
    gDeviceStateCount = 0;
    gLastActiveFingers = -1;
}

static int32_t update_device_fingers_locked(void *device, int32_t activeFingers) {
    int idx = -1;
    for (int i = 0; i < gDeviceStateCount; i++) {
        if (gDeviceStates[i].device == device) {
            idx = i;
            break;
        }
    }
    if (idx >= 0) {
        gDeviceStates[idx].activeFingers = activeFingers;
    } else if (gDeviceStateCount < FACET_MAX_MT_DEVICES) {
        gDeviceStates[gDeviceStateCount].device = device;
        gDeviceStates[gDeviceStateCount].activeFingers = activeFingers;
        gDeviceStateCount++;
    }
    int32_t maxFingers = activeFingers;
    for (int i = 0; i < gDeviceStateCount; i++) {
        if (gDeviceStates[i].activeFingers > maxFingers) {
            maxFingers = gDeviceStates[i].activeFingers;
        }
    }
    return maxFingers;
}

static int load_framework(void) {
    if (gSymbolsLoaded) return 1;
    if (gFramework == NULL) {
        gFramework = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY);
        if (!gFramework) return 0;
    }
    fnCreateList = (MTDeviceCreateListFn)dlsym(gFramework, "MTDeviceCreateList");
    fnRegister = (MTRegisterContactFrameCallbackFn)dlsym(gFramework, "MTRegisterContactFrameCallback");
    fnUnregister = (MTUnregisterContactFrameCallbackFn)dlsym(gFramework, "MTUnregisterContactFrameCallback");
    fnStart = (MTDeviceStartFn)dlsym(gFramework, "MTDeviceStart");
    fnStop = (MTDeviceStopFn)dlsym(gFramework, "MTDeviceStop");
    if (fnCreateList && fnRegister && fnUnregister && fnStart && fnStop) {
        gSymbolsLoaded = 1;
        return 1;
    }
    dlclose(gFramework);
    gFramework = NULL;
    fnCreateList = NULL;
    fnRegister = NULL;
    fnUnregister = NULL;
    fnStart = NULL;
    fnStop = NULL;
    return 0;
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
    (void)frame;

    FacetTouchFrame out = {0, 0.0f, timestamp};
    if (touches != NULL && numTouches > 0) {
        for (int i = 0; i < numTouches; i++) {
            // States 3 (making), 4 (touching), 5 (breaking) represent active finger contact on the glass
            if (touches[i].state >= 3 && touches[i].state <= 5) {
                out.activeFingers += 1;
                if (touches[i].zTotal > out.maxCapacitance) {
                    out.maxCapacitance = touches[i].zTotal;
                }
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
    int32_t combinedFingers = update_device_fingers_locked(device, out.activeFingers);
    // Notify Swift strictly on finger-count transitions (edge-only) to avoid 100-125Hz steady-state callbacks.
    if (combinedFingers == gLastActiveFingers) {
        pthread_mutex_unlock(&gLock);
        return 0;
    }
    gLastActiveFingers = combinedFingers;
    out.activeFingers = combinedFingers;
    // Invoke while holding gLock so facet_multitouch_stop() cannot return while ctx is still in use.
    // The Swift callback never re-enters facet_multitouch_start/stop.
    cb(out, ctx);
    pthread_mutex_unlock(&gLock);
    return 0;
}

int32_t facet_multitouch_start(FacetTouchCallback callback, void *userInfo) {
    pthread_mutex_lock(&gLifecycleLock);
    if (!load_framework()) {
        pthread_mutex_unlock(&gLifecycleLock);
        return 0;
    }

    pthread_mutex_lock(&gLock);
    CFArrayRef oldDevices = gDevices;
    gDevices = NULL;
    gCallback = NULL;
    gUserInfo = NULL;
    reset_device_states_locked();
    pthread_mutex_unlock(&gLock);

    // Stop previous devices outside gLock to avoid lock-order inversion with MultitouchSupport threads.
    stop_devices(oldDevices);

    CFArrayRef list = fnCreateList();
    if (!list) {
        pthread_mutex_unlock(&gLifecycleLock);
        return 0;
    }

    pthread_mutex_lock(&gLock);
    gCallback = callback;
    gUserInfo = userInfo;
    reset_device_states_locked();
    gDevices = list;
    pthread_mutex_unlock(&gLock);

    // Register & start devices outside gLock to prevent ABBA deadlock with MultitouchSupport's internal lock.
    CFIndex count = CFArrayGetCount(list);
    for (CFIndex i = 0; i < count; i++) {
        void *dev = (void *)CFArrayGetValueAtIndex(list, i);
        if (dev) {
            fnRegister(dev, internal_touch_callback);
            fnStart(dev, 0);
        }
    }
    pthread_mutex_unlock(&gLifecycleLock);
    return (int32_t)count;
}

void facet_multitouch_stop(void) {
    pthread_mutex_lock(&gLifecycleLock);
    pthread_mutex_lock(&gLock);
    gCallback = NULL;
    gUserInfo = NULL;
    reset_device_states_locked();
    CFArrayRef oldDevices = gDevices;
    gDevices = NULL;
    pthread_mutex_unlock(&gLock);

    stop_devices(oldDevices);
    pthread_mutex_unlock(&gLifecycleLock);
}
