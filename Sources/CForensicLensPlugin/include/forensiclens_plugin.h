#ifndef FORENSICLENS_PLUGIN_H
#define FORENSICLENS_PLUGIN_H

/*
 * The binary interface between ForensicLens and a plugin library.
 *
 * A plugin is a shared library (.dylib on macOS, .so on Linux) that exports
 * one C function, FL_PLUGIN_ENTRY_SYMBOL, returning a pointer to a
 * FLPluginV1 table that stays valid for the life of the process. Everything
 * crossing this boundary is plain bytes: requests and results are JSON plus
 * raw pixel or sample data (see ForensicLensPluginAPI's wire format), so the
 * host and the plugin never share Swift types and can be built separately.
 *
 * Plugin authors don't use this header directly: ForensicLensPluginAPI
 * builds the table from Swift `ForensicDetector` values.
 */

#include <stdint.h>

/* The plugin API version this header describes. */
#define FL_PLUGIN_API_VERSION 1

/* The exported entry point's name. */
#define FL_PLUGIN_ENTRY_SYMBOL "forensiclens_plugin_v1"

/* A byte buffer allocated by the plugin; give it back with `release`. */
typedef struct FLBuffer {
    uint8_t *data;
    int64_t length;
} FLBuffer;

/* JSON describing the detectors the library provides. */
typedef FLBuffer (*FLDescribeFunction)(void);

/* Runs a detector on an encoded request; returns an encoded response. */
typedef FLBuffer (*FLAnalyzeFunction)(const uint8_t *request, int64_t length);

/* Frees a buffer this library returned. */
typedef void (*FLReleaseFunction)(FLBuffer buffer);

typedef struct FLPluginV1 {
    /* FL_PLUGIN_API_VERSION as the plugin was built against it. */
    uint32_t api_version;
    FLDescribeFunction describe;
    FLAnalyzeFunction analyze;
    FLReleaseFunction release;
} FLPluginV1;

#endif
