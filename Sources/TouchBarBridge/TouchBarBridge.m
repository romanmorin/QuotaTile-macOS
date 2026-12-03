#import "TouchBarBridge.h"
#import <objc/runtime.h>
#include <stdlib.h>
#include <string.h>

// Presentation selectors and placement adapted from codex-usage-bar (MIT).
// Provenance and license: THIRD_PARTY_NOTICES.md. No other private API is used.
static SEL PresentSelector(void) {
    return NSSelectorFromString(@"presentSystemModalTouchBar:placement:systemTrayItemIdentifier:");
}

static SEL DismissSelector(void) {
    return NSSelectorFromString(@"dismissSystemModalTouchBar:");
}

static BOOL MatchesType(char *actual, const char *expected) {
    BOOL matches = actual != NULL && strcmp(actual, expected) == 0;
    free(actual);
    return matches;
}

static BOOL MatchesMethod(Method method, BOOL presentation) {
    if (method == NULL || method_getNumberOfArguments(method) != (presentation ? 5 : 3)) {
        return NO;
    }
    if (!MatchesType(method_copyReturnType(method), @encode(void)) ||
        !MatchesType(method_copyArgumentType(method, 0), @encode(id)) ||
        !MatchesType(method_copyArgumentType(method, 1), @encode(SEL)) ||
        !MatchesType(method_copyArgumentType(method, 2), @encode(id))) {
        return NO;
    }
    return !presentation ||
        (MatchesType(method_copyArgumentType(method, 3), @encode(NSInteger)) &&
         MatchesType(method_copyArgumentType(method, 4), @encode(id)));
}

CUTouchBarBridgeResult CUTouchBarCheckAPI(void) {
    return CUTouchBarValidateClass(NSTouchBar.class);
}

CUTouchBarBridgeResult CUTouchBarValidateClass(Class candidate) {
    Method present = class_getClassMethod(candidate, PresentSelector());
    Method dismiss = class_getClassMethod(candidate, DismissSelector());
    if (present == NULL || dismiss == NULL) { return CUTouchBarBridgeResultUnavailable; }
    if (!MatchesMethod(present, YES) || !MatchesMethod(dismiss, NO)) {
        return CUTouchBarBridgeResultSignatureMismatch;
    }
    return CUTouchBarBridgeResultReady;
}

CUTouchBarBridgeResult CUTouchBarPresent(NSTouchBar *bar) {
    if (!NSThread.isMainThread) { return CUTouchBarBridgeResultWrongThread; }
    CUTouchBarBridgeResult status = CUTouchBarCheckAPI();
    if (status != CUTouchBarBridgeResultReady) { return status; }
    Method method = class_getClassMethod(NSTouchBar.class, PresentSelector());
    void (*invoke)(id, SEL, NSTouchBar *, NSInteger, NSString *) = (void *)method_getImplementation(method);
    @try {
        invoke(NSTouchBar.class, PresentSelector(), bar, 1, @"local.personal.CodexUsage.touchbar");
        return CUTouchBarBridgeResultReady;
    } @catch (NSException *exception) {
        // Exception prose is untrusted and must not enter diagnostics.
        return CUTouchBarBridgeResultException;
    }
}

CUTouchBarBridgeResult CUTouchBarDismiss(NSTouchBar *bar) {
    if (!NSThread.isMainThread) { return CUTouchBarBridgeResultWrongThread; }
    CUTouchBarBridgeResult status = CUTouchBarCheckAPI();
    if (status != CUTouchBarBridgeResultReady) { return status; }
    Method method = class_getClassMethod(NSTouchBar.class, DismissSelector());
    void (*invoke)(id, SEL, NSTouchBar *) = (void *)method_getImplementation(method);
    @try {
        invoke(NSTouchBar.class, DismissSelector(), bar);
        return CUTouchBarBridgeResultReady;
    } @catch (NSException *exception) {
        return CUTouchBarBridgeResultException;
    }
}
