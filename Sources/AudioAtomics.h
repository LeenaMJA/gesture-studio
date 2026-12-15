#ifndef GESTURE_STUDIO_AUDIO_ATOMICS_H
#define GESTURE_STUDIO_AUDIO_ATOMICS_H

#include <stdint.h>

// A render callback loads targets and publishes the meter without waiting for the UI thread.
static inline uint32_t gesture_studio_relaxed_load(const uint32_t *bits) {
    return __atomic_load_n(bits, __ATOMIC_RELAXED);
}

static inline void gesture_studio_relaxed_store(uint32_t *bits, uint32_t value) {
    __atomic_store_n(bits, value, __ATOMIC_RELAXED);
}

#endif
