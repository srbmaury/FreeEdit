#include "person.h"

#include <algorithm>
#include <cmath>
#include <cstring>

#include "half.h"

namespace freeedit {
namespace {

// The same numbers as in tool/export_person_model.py.
enum { kConv, kDepthwise, kUp, kRelu, kHardSwish, kSigmoid, kAverage, kAdd, kScale, kDouble, kKinds };

struct Shape {
  int height, width, channels;
  size_t size() const { return size_t(height) * width * channels; }
};

/// How far the first kernel reaches over the edge.
int before(int in, int out, int kernel, int stride) { return std::max(0, (out - 1) * stride + kernel - in) / 2; }

/// out[..] += sum over four inputs, which is faster than one at a time.
void addFour(const float* __restrict in, const float* __restrict w, float* __restrict out, int n) {
  const float a = in[0], b = in[1], c = in[2], d = in[3];
  const float *wb = w + n, *wc = wb + n, *wd = wc + n;
  for (int i = 0; i < n; i++) out[i] += a * w[i] + b * wb[i] + c * wc[i] + d * wd[i];
}

void addOne(float in, const float* __restrict w, float* __restrict out, int n) {
  for (int i = 0; i < n; i++) out[i] += in * w[i];
}

void conv(const float* in, Shape from, float* out, Shape to, int kernel, int stride, const float* w, const float* bias) {
  const int top = before(from.height, to.height, kernel, stride), left = before(from.width, to.width, kernel, stride);
  for (int y = 0; y < to.height; y++) {
    for (int x = 0; x < to.width; x++, out += to.channels) {
      std::memcpy(out, bias, to.channels * sizeof(float));
      for (int ky = 0; ky < kernel; ky++) {
        const int sy = y * stride + ky - top;
        if (sy < 0 || sy >= from.height) continue;
        for (int kx = 0; kx < kernel; kx++) {
          const int sx = x * stride + kx - left;
          if (sx < 0 || sx >= from.width) continue;
          const float* p = in + (size_t(sy) * from.width + sx) * from.channels;
          const float* k = w + size_t(ky * kernel + kx) * from.channels * to.channels;
          int c = 0;
          for (; c + 4 <= from.channels; c += 4) addFour(p + c, k + c * to.channels, out, to.channels);
          for (; c < from.channels; c++) addOne(p[c], k + c * to.channels, out, to.channels);
        }
      }
    }
  }
}

void depthwise(
    const float* in, Shape from, float* out, Shape to, int kernel, int stride, const float* w, const float* bias) {
  const int top = before(from.height, to.height, kernel, stride), left = before(from.width, to.width, kernel, stride);
  const int n = to.channels;
  for (int y = 0; y < to.height; y++) {
    for (int x = 0; x < to.width; x++, out += n) {
      std::memcpy(out, bias, n * sizeof(float));
      for (int ky = 0; ky < kernel; ky++) {
        const int sy = y * stride + ky - top;
        if (sy < 0 || sy >= from.height) continue;
        for (int kx = 0; kx < kernel; kx++) {
          const int sx = x * stride + kx - left;
          if (sx < 0 || sx >= from.width) continue;
          const float* __restrict p = in + (size_t(sy) * from.width + sx) * n;
          const float* __restrict k = w + size_t(ky * kernel + kx) * n;
          float* __restrict o = out;
          for (int c = 0; c < n; c++) o[c] += p[c] * k[c];
        }
      }
    }
  }
}

/// Every pixel becomes four, each with weights of its own.
void up(const float* in, Shape from, float* out, Shape to, const float* w, const float* bias) {
  for (int y = 0; y < to.height; y++) {
    for (int x = 0; x < to.width; x++, out += to.channels) {
      std::memcpy(out, bias, to.channels * sizeof(float));
      const float* p = in + (size_t(y / 2) * from.width + x / 2) * from.channels;
      const float* k = w + size_t(y % 2 * 2 + x % 2) * from.channels * to.channels;
      for (int c = 0; c < from.channels; c++) addOne(p[c], k + c * to.channels, out, to.channels);
    }
  }
}

void average(const float* in, Shape from, float* out) {
  std::fill(out, out + from.channels, 0.f);
  const size_t count = size_t(from.height) * from.width;
  for (size_t i = 0; i < count; i++, in += from.channels) {
    for (int c = 0; c < from.channels; c++) out[c] += in[c];
  }
  for (int c = 0; c < from.channels; c++) out[c] /= float(count);
}

/// Twice as wide and high, mixing the nearest four pixels.
void doubled(const float* in, Shape from, float* out, Shape to) {
  const int n = to.channels;
  for (int y = 0; y < to.height; y++) {
    const float sy = std::max(0.f, (y + .5f) / 2 - .5f);
    const int y0 = int(sy), y1 = std::min(y0 + 1, from.height - 1);
    const float ty = sy - y0;
    for (int x = 0; x < to.width; x++, out += n) {
      const float sx = std::max(0.f, (x + .5f) / 2 - .5f);
      const int x0 = int(sx), x1 = std::min(x0 + 1, from.width - 1);
      const float tx = sx - x0;
      const float a = (1 - ty) * (1 - tx), b = (1 - ty) * tx, c = ty * (1 - tx), d = ty * tx;
      const float *pa = in + (size_t(y0) * from.width + x0) * n, *pb = in + (size_t(y0) * from.width + x1) * n;
      const float *pc = in + (size_t(y1) * from.width + x0) * n, *pd = in + (size_t(y1) * from.width + x1) * n;
      float* __restrict o = out;
      for (int i = 0; i < n; i++) o[i] = a * pa[i] + b * pb[i] + c * pc[i] + d * pd[i];
    }
  }
}

}  // namespace

std::shared_ptr<const PersonFinder> PersonFinder::load(const uint8_t* data, size_t size) {
  int32_t head[3];
  if (size < 20 || std::memcmp(data, "PERSON01", 8) != 0) return nullptr;
  std::memcpy(head, data + 8, sizeof head);
  const auto [steps, buffers, weights] = head;
  if (steps < 1 || steps > 1000 || buffers < 2 || buffers > 100 || weights < 1 || weights > 10'000'000 ||
      size != 20 + steps * sizeof(Step) + size_t(weights) * 2) {
    return nullptr;
  }
  auto model = std::make_shared<PersonFinder>();
  model->buffers_ = buffers;
  model->steps_.resize(steps);
  std::memcpy(model->steps_.data(), data + 20, steps * sizeof(Step));
  model->weights_.resize(weights);
  const uint8_t* at = data + 20 + steps * sizeof(Step);
  for (int i = 0; i < weights; i++) model->weights_[i] = half(uint16_t(at[2 * i] | at[2 * i + 1] << 8));
  return model;
}

PersonFinder::Run::Run(std::shared_ptr<const PersonFinder> model)
    : model_(std::move(model)), buffers_(model_->buffers_), result_(kSide * kSide) {
  buffers_[0].resize(kSide * kSide * 3);
  for (const Step& s : model_->steps_) {
    const size_t needs = Shape{s.height, s.width, s.channels}.size();
    if (buffers_[s.out].size() < needs) buffers_[s.out].resize(needs);
  }
}

const float* PersonFinder::Run::confidence(const uint8_t* rgba) {
  float* first = buffers_[0].data();
  for (int i = 0; i < kSide * kSide; i++) {
    for (int c = 0; c < 3; c++) first[i * 3 + c] = rgba[i * 4 + c] / 255.f;
  }
  std::vector<Shape> shapes(buffers_.size());
  shapes[0] = {kSide, kSide, 3};
  int last = 0;
  for (const Step& s : model_->steps_) {
    const Shape from = shapes[s.a], to{s.height, s.width, s.channels};
    const float* __restrict in = buffers_[s.a].data();
    float* __restrict out = buffers_[s.out].data();
    const float* w = s.weight < 0 ? nullptr : &model_->weights_[s.weight];
    const float* bias = s.bias < 0 ? nullptr : &model_->weights_[s.bias];
    const size_t n = to.size();
    switch (s.kind) {
      case kConv: conv(in, from, out, to, s.kernel, s.stride, w, bias); break;
      case kDepthwise: depthwise(in, from, out, to, s.kernel, s.stride, w, bias); break;
      case kUp: up(in, from, out, to, w, bias); break;
      case kRelu:
        for (size_t i = 0; i < n; i++) out[i] = in[i] > 0 ? in[i] : 0;
        break;
      case kHardSwish:
        for (size_t i = 0; i < n; i++) out[i] = in[i] * std::min(std::max(in[i] + 3, 0.f), 6.f) / 6;
        break;
      case kSigmoid:
        for (size_t i = 0; i < n; i++) out[i] = 1 / (1 + std::exp(-in[i]));
        break;
      case kAverage: average(in, from, out); break;
      case kAdd: {
        const float* __restrict b = buffers_[s.b].data();
        for (size_t i = 0; i < n; i++) out[i] = in[i] + b[i];
        break;
      }
      case kScale: {
        const float* __restrict b = buffers_[s.b].data();
        for (size_t i = 0; i < n; i += to.channels) {
          for (int c = 0; c < to.channels; c++) out[i + c] = in[i + c] * b[c];
        }
        break;
      }
      case kDouble: doubled(in, from, out, to); break;
    }
    shapes[s.out] = to;
    last = s.out;
  }
  return buffers_[last].data();
}

const uint8_t* PersonFinder::Run::find(const uint8_t* rgba, bool fresh) {
  const float* sure = confidence(rgba);
  mask_.resize(kSide * kSide);
  // Like on the web: firmer edges, softened by a pixel.
  for (int i = 0; i < kSide * kSide; i++) mask_[i] = std::clamp((sure[i] - .15f) / .7f, 0.f, 1.f);
  if (last_.empty()) {
    last_.resize(mask_.size());
    fresh = true;
  }
  for (int y = 0; y < kSide; y++) {
    const float* above = &mask_[size_t(std::max(y - 1, 0)) * kSide];
    const float* row = &mask_[size_t(y) * kSide];
    const float* below = &mask_[size_t(std::min(y + 1, kSide - 1)) * kSide];
    for (int x = 0; x < kSide; x++) {
      const int l = std::max(x - 1, 0), r = std::min(x + 1, kSide - 1);
      const float v = (above[l] + above[r] + below[l] + below[r] + 2 * (above[x] + below[x] + row[l] + row[r]) + 4 * row[x]) / 16;
      float& last = last_[size_t(y) * kSide + x];
      last = fresh ? v : v * .8f + last * .2f;
      result_[size_t(y) * kSide + x] = uint8_t(last * 255 + .5f);
    }
  }
  return result_.data();
}

}  // namespace freeedit
