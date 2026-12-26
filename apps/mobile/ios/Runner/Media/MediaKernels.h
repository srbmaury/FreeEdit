#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, HideStyle) { HideStyleBlack, HideStylePixels, HideStyleBlur };

/// Hides pixels [left, right) x [top, bottom) of a BGRA picture.
#ifdef __cplusplus
extern "C"
#endif
void HideArea(uint8_t *pixels, size_t bytesPerRow, int left, int top, int right, int bottom,
              int columns, int rows, HideStyle style);

/// DeepFilterNet3 for 48 kHz sound, shared with Android (android/app/src/main/cpp).
@interface NoiseModel : NSObject
/// Samples per channel handled at a time, and how far the output lags behind.
@property(class, readonly) NSInteger hop;
@property(class, readonly) NSInteger delay;

- (nullable instancetype)initWithChannels:(NSInteger)channels;
/// Both hold one hop of interleaved samples. `keep` is the share of the original left in.
- (void)process:(const int16_t *)input output:(int16_t *)output keep:(float)keep;
@end

/// Tells people from what is behind them, shared with Android. One for each video.
@interface PersonFinder : NSObject
@property(class, readonly) NSInteger side;
/// Null if the model is missing.
- (nullable instancetype)init;

/// `bgra` holds side x side pixels. Returns side x side bytes, from 0 to 255 for a
/// person. The mask follows the last one a little unless `fresh`.
- (NSData *)find:(const uint8_t *)bgra bytesPerRow:(size_t)bytesPerRow fresh:(BOOL)fresh;
@end

/// Brings quiet and loud speech closer together, shared with Android.
@interface SpeechLeveler : NSObject
- (instancetype)initWithRate:(NSInteger)rate channels:(NSInteger)channels;
/// Interleaved samples, changed in place.
- (void)process:(int16_t *)samples frames:(NSInteger)frames;
@end

NS_ASSUME_NONNULL_END
