#import "MediaKernels.h"

#include <algorithm>
#include <cmath>
#include <memory>
#include <vector>

#include "../../../android/app/src/main/cpp/denoiser.h"
#include "../../../android/app/src/main/cpp/leveler.h"
#include "../../../android/app/src/main/cpp/person.h"

void HideArea(uint8_t *pixels, size_t stride, int left, int top, int right, int bottom,
              int columns, int rows, HideStyle style) {
  const int w = right - left, h = bottom - top;
  if (w <= 0 || h <= 0) return;
  if (style == HideStyleBlack) {
    for (int y = top; y < bottom; y++) {
      auto *row = reinterpret_cast<uint32_t *>(pixels + y * stride) + left;
      std::fill(row, row + w, 0xFF000000u);
    }
    return;
  }
  columns = std::clamp(columns, 1, w);
  rows = std::clamp(rows, 1, h);
  // The average of every pixel in each cell.
  std::vector<uint64_t> sums(size_t(columns) * rows * 3);
  std::vector<uint32_t> counts(size_t(columns) * rows);
  std::vector<int> cellOf(w);
  for (int x = 0; x < w; x++) cellOf[x] = int(int64_t(x) * columns / w);
  for (int y = 0; y < h; y++) {
    const uint8_t *p = pixels + (top + y) * stride + left * 4;
    const size_t first = size_t(int64_t(y) * rows / h) * columns;
    for (int x = 0; x < w; x++, p += 4) {
      const size_t c = first + cellOf[x];
      for (int k = 0; k < 3; k++) sums[c * 3 + k] += p[k];
      counts[c]++;
    }
  }
  std::vector<float> cells(sums.size());
  for (size_t c = 0; c < counts.size(); c++) {
    for (int k = 0; k < 3; k++) cells[c * 3 + k] = float(sums[c * 3 + k]) / std::max(1u, counts[c]);
  }
  if (style == HideStylePixels) {
    for (int y = 0; y < h; y++) {
      uint8_t *p = pixels + (top + y) * stride + left * 4;
      const size_t first = size_t(int64_t(y) * rows / h) * columns;
      for (int x = 0; x < w; x++, p += 4) {
        const float *c = &cells[(first + cellOf[x]) * 3];
        for (int k = 0; k < 3; k++) p[k] = uint8_t(c[k] + .5f);
        p[3] = 255;
      }
    }
    return;
  }
  // Blur mixes the four nearest averages, which hides as much as large pixels do.
  struct Mix {
    int a, b;
    float t;
  };
  auto mixes = [](int length, int count) {
    std::vector<Mix> result(length);
    for (int i = 0; i < length; i++) {
      const float at = (i + .5f) / length * count - .5f;
      const float base = std::floor(at), f = at - base;
      result[i] = {std::clamp(int(base), 0, count - 1), std::clamp(int(base) + 1, 0, count - 1),
                   f * f * (3 - 2 * f)};
    }
    return result;
  };
  const auto across = mixes(w, columns), down = mixes(h, rows);
  std::vector<float> line(size_t(columns) * 3);
  for (int y = 0; y < h; y++) {
    const float *a = &cells[size_t(down[y].a) * columns * 3];
    const float *b = &cells[size_t(down[y].b) * columns * 3];
    for (size_t i = 0; i < line.size(); i++) line[i] = a[i] + (b[i] - a[i]) * down[y].t;
    uint8_t *p = pixels + (top + y) * stride + left * 4;
    for (int x = 0; x < w; x++, p += 4) {
      const float *l = &line[size_t(across[x].a) * 3], *r = &line[size_t(across[x].b) * 3];
      for (int k = 0; k < 3; k++) p[k] = uint8_t(l[k] + (r[k] - l[k]) * across[x].t + .5f);
      p[3] = 255;
    }
  }
}

using freeedit::Denoiser;
using freeedit::kHop;

@implementation NoiseModel {
  std::vector<std::unique_ptr<Denoiser>> _channels;
  BOOL _same;  // Every channel has been identical so far, as in most mono recordings.
}

+ (NSInteger)hop { return kHop; }
+ (NSInteger)delay { return kHop * freeedit::kDelayHops; }

- (instancetype)initWithChannels:(NSInteger)channels {
  static std::shared_ptr<const freeedit::Weights> weights;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSURL *url = [NSBundle.mainBundle URLForResource:@"deepfilternet3" withExtension:@"bin"];
    NSData *data = url ? [NSData dataWithContentsOfURL:url] : nil;
    if (data) weights = freeedit::loadWeights(static_cast<const uint8_t *>(data.bytes), data.length);
  });
  if (!weights || channels < 1 || !(self = [super init])) return nil;
  for (NSInteger i = 0; i < channels; i++) _channels.push_back(std::make_unique<Denoiser>(weights));
  _same = YES;
  return self;
}

- (void)process:(const int16_t *)in output:(int16_t *)out keep:(float)keep {
  const size_t n = _channels.size();
  if (_same) {
    for (size_t i = 0; i < kHop * n && _same; i++) _same = in[i] == in[i - i % n];
    if (!_same) {
      for (size_t c = 1; c < n; c++) _channels[c]->copy(*_channels[0]);
    }
  }
  float noisy[kHop], clean[kHop];
  for (size_t c = 0; c < (_same ? 1 : n); c++) {
    for (int i = 0; i < kHop; i++) noisy[i] = in[i * n + c] / 32768.f;
    _channels[c]->process(noisy, clean, keep);
    for (int i = 0; i < kHop; i++) {
      out[i * n + c] = int16_t(std::lround(std::clamp(clean[i] * 32768.f, -32768.f, 32767.f)));
    }
  }
  if (_same) {
    for (size_t i = 0; i < kHop * n; i++) out[i] = out[i - i % n];
  }
}

@end

@implementation PersonFinder {
  std::unique_ptr<freeedit::PersonFinder::Run> _run;
  std::vector<uint8_t> _rgba;
}

+ (NSInteger)side { return freeedit::PersonFinder::kSide; }

- (instancetype)init {
  static std::shared_ptr<const freeedit::PersonFinder> model;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSURL *url = [NSBundle.mainBundle URLForResource:@"person" withExtension:@"bin"];
    NSData *data = url ? [NSData dataWithContentsOfURL:url] : nil;
    if (data) model = freeedit::PersonFinder::load(static_cast<const uint8_t *>(data.bytes), data.length);
  });
  if (!model || !(self = [super init])) return nil;
  _run = std::make_unique<freeedit::PersonFinder::Run>(model);
  _rgba.resize(freeedit::PersonFinder::kSide * freeedit::PersonFinder::kSide * 4);
  return self;
}

- (NSData *)find:(const uint8_t *)bgra bytesPerRow:(size_t)bytesPerRow fresh:(BOOL)fresh {
  constexpr int side = freeedit::PersonFinder::kSide;
  for (int y = 0; y < side; y++) {
    const uint8_t *p = bgra + y * bytesPerRow;
    uint8_t *out = &_rgba[size_t(y) * side * 4];
    for (int x = 0; x < side * 4; x += 4) {
      out[x] = p[x + 2];
      out[x + 1] = p[x + 1];
      out[x + 2] = p[x];
      out[x + 3] = 255;
    }
  }
  return [NSData dataWithBytes:_run->find(_rgba.data(), fresh) length:side * side];
}

@end

@implementation SpeechLeveler {
  std::unique_ptr<freeedit::Leveler> _leveler;
}

- (instancetype)initWithRate:(NSInteger)rate channels:(NSInteger)channels {
  if ((self = [super init])) _leveler = std::make_unique<freeedit::Leveler>(int(rate), int(channels));
  return self;
}

- (void)process:(int16_t *)samples frames:(NSInteger)frames {
  _leveler->process(samples, size_t(frames));
}

@end
