#pragma once

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>

namespace freeedit {

/// Brings quiet and loud speech closer together, like the web editor. Quiet sound
/// is at most doubled, so silence never turns into noise.
class Leveler {
 public:
  Leveler(int rate, int channels)
      : channels_(channels), attack_(step(rate, .020f)), release_(step(rate, .250f)), recover_(step(rate, .050f)) {}

  /// Interleaved samples, changed in place.
  void process(int16_t* samples, size_t frames) {
    for (size_t i = 0; i < frames; i++, samples += channels_) {
      float peak = 0;
      for (int c = 0; c < channels_; c++) peak = std::max(peak, std::abs(samples[c] / 32768.f));
      level_ += (peak - level_) * (peak > level_ ? attack_ : release_);
      float gain = kMakeup;
      // Above the threshold, three times louder sound comes out less than half as much louder.
      if (level_ > kThreshold) gain *= std::pow(level_ / kThreshold, 1 / kRatio - 1);
      limit_ += (1 - limit_) * recover_;
      if (peak * gain * limit_ > kCeiling) limit_ = kCeiling / (peak * gain);
      for (int c = 0; c < channels_; c++) {
        samples[c] = int16_t(std::lround(std::clamp(samples[c] * gain * limit_, -32768.f, 32767.f)));
      }
    }
  }

 private:
  static constexpr float kThreshold = .125f, kRatio = 3, kMakeup = 2, kCeiling = .891f;
  static float step(int rate, float seconds) { return 1 - std::exp(-1 / (rate * seconds)); }

  int channels_;
  float attack_, release_, recover_;
  float level_ = 0, limit_ = 1;
};

}  // namespace freeedit
