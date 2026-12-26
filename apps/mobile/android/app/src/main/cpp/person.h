#pragma once

#include <cstddef>
#include <cstdint>
#include <memory>
#include <vector>

namespace freeedit {

/// Finds people in pictures, with MediaPipe's selfie segmenter like the web editor.
class PersonFinder {
 public:
  static constexpr int kSide = 256;

  /// Null if `data` isn't the file that tool/export_person_model.py writes.
  static std::shared_ptr<const PersonFinder> load(const uint8_t* data, size_t size);

  /// Working memory, one for each video.
  class Run {
   public:
    explicit Run(std::shared_ptr<const PersonFinder> model);

    /// `rgba` is the picture stretched to kSide x kSide. Returns how much of
    /// every pixel belongs to a person, from 0 to 255, and stays valid until the
    /// next call. The mask follows the last one a little, so edges don't
    /// flicker, unless `fresh`.
    const uint8_t* find(const uint8_t* rgba, bool fresh);

    /// What the model itself says, from 0 to 1.
    const float* confidence(const uint8_t* rgba);

   private:
    std::shared_ptr<const PersonFinder> model_;
    std::vector<std::vector<float>> buffers_;
    std::vector<float> mask_, last_;
    std::vector<uint8_t> result_;
  };

 private:
  struct Step {
    int32_t kind, a, b, out, height, width, channels, kernel, stride, weight, bias;
  };
  std::vector<Step> steps_;
  std::vector<float> weights_;
  int buffers_ = 0;
};

}  // namespace freeedit
