#pragma once
#include <stdint.h>

/// Implemented in Swift (CoreEntry.swift). Returns a malloc'd reply of `*outLength` bytes; the shim frees it.
uint8_t *sm_core_call(const char *method, const uint8_t *input, int32_t inputLength, int32_t *outLength);
