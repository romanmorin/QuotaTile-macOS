#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, CUTouchBarBridgeResult) {
    CUTouchBarBridgeResultReady = 0,
    CUTouchBarBridgeResultUnavailable,
    CUTouchBarBridgeResultSignatureMismatch,
    CUTouchBarBridgeResultWrongThread,
    CUTouchBarBridgeResultException
};

// Ready means compatible method signatures, never proof of hardware or display.
FOUNDATION_EXPORT CUTouchBarBridgeResult CUTouchBarCheckAPI(void);
// Pure signature validation; permits deterministic missing/mismatched API tests.
FOUNDATION_EXPORT CUTouchBarBridgeResult CUTouchBarValidateClass(Class candidate);
FOUNDATION_EXPORT CUTouchBarBridgeResult CUTouchBarPresent(NSTouchBar *bar);
FOUNDATION_EXPORT CUTouchBarBridgeResult CUTouchBarDismiss(NSTouchBar *bar);

NS_ASSUME_NONNULL_END
