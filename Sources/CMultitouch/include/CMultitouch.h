#pragma once
#include <stdint.h>

typedef struct {
    int32_t activeFingers;
    float maxCapacitance;
    double timestamp;
} FacetTouchFrame;

typedef void (*FacetTouchCallback)(FacetTouchFrame frame, void * _Nullable userInfo);

/// Starts listening to all available built-in / Magic Trackpad multitouch devices.
/// Returns the number of devices attached, or 0 if unavailable.
int32_t facet_multitouch_start(FacetTouchCallback _Nullable callback, void * _Nullable userInfo);

/// Stops listening and releases multitouch device handles.
void facet_multitouch_stop(void);
