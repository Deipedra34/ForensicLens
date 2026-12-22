#include "forensiclens_plugin.h"

/* The interface is the header alone; this file only gives the target a
 * translation unit to compile. */
uint32_t fl_plugin_header_api_version(void) {
    return FL_PLUGIN_API_VERSION;
}
