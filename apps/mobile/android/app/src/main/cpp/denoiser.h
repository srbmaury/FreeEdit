#pragma once
#include <cstddef>
#include <cstdint>
#include <memory>
#include <vector>

// DeepFilterNet3 speech enhancement (Schröter et al., MIT / Apache-2.0),
// written for streaming on a CPU. 48 kHz, one channel per Denoiser.
namespace freeedit {

constexpr int kHop = 480;  // 10 ms
constexpr int kDelayHops = 3;  // Output lags input by this many hops.

struct Weights;

// Null when the data isn't the expected model.
std::shared_ptr<const Weights> loadWeights(const uint8_t* data, size_t bytes);

class Denoiser {
 public:
  explicit Denoiser(std::shared_ptr<const Weights> weights);
  ~Denoiser();

  // Reads kHop samples in -1..1 and writes the kHop samples from kDelayHops ago.
  // `keep` is how much of the original to leave in: 0 removes the most noise.
  void process(const float* in, float* out, float keep);
  // Continues from where another channel is.
  void copy(const Denoiser& other);

 private:
  struct State;
  std::shared_ptr<const Weights> weights_;
  std::unique_ptr<State> state_;
};

}  // namespace freeedit
