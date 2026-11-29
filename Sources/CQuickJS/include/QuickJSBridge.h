#ifndef SWIFT_TERMINAL_QUICKJS_BRIDGE_H
#define SWIFT_TERMINAL_QUICKJS_BRIDGE_H

#include "quickjs.h"

// Swift cannot import these compound-value macros or the variadic throw helper.
static inline JSValue ST_JS_Undefined(void) { return JS_UNDEFINED; }
static inline JSValue ST_JS_Exception(void) { return JS_EXCEPTION; }
static inline JSValue ST_JS_ThrowTypeError(JSContext *ctx, const char *message) {
    return JS_ThrowTypeError(ctx, "%s", message);
}

#endif
