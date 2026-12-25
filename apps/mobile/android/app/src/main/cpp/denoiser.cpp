#include "denoiser.h"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace freeedit {
namespace {

// std::complex checks every product for infinities, which costs more than the product.
struct Complex {
  float re = 0, im = 0;
};
inline Complex operator+(Complex a, Complex b) { return {a.re + b.re, a.im + b.im}; }
inline Complex operator-(Complex a, Complex b) { return {a.re - b.re, a.im - b.im}; }
inline Complex operator*(Complex a, Complex b) {
  return {a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re};
}
inline Complex operator*(Complex a, float k) { return {a.re * k, a.im * k}; }
inline float power(Complex a) { return a.re * a.re + a.im * a.im; }

constexpr int kFft = 960;
constexpr int kBins = kFft / 2 + 1;
constexpr int kBands = 32;
constexpr int kLow = 96;  // Bins that get the deep filter.
constexpr int kOrder = 5;
constexpr int kLookahead = 2;
constexpr int kCh = 64;
constexpr int kHidden = 256;
constexpr int kEmb = 512;
constexpr int kTaps = 2 * kOrder;
constexpr float kAlpha = .99f;
constexpr float kPi = 3.14159265358979323846f;
constexpr int kWidths[kBands] = {2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 5, 5, 7,
                                 7, 8, 10, 12, 13, 15, 18, 20, 24, 28, 31, 37, 42, 50, 56, 67};

float half(uint16_t h) {
  const uint32_t sign = uint32_t(h & 0x8000) << 16;
  const int exponent = (h >> 10) & 31;
  const uint32_t fraction = h & 1023;
  if (exponent == 0) {
    const float v = std::ldexp(float(fraction), -24);
    return sign ? -v : v;
  }
  const uint32_t bits = sign | uint32_t(exponent + 112) << 23 | fraction << 13;
  float v;
  std::memcpy(&v, &bits, 4);
  return v;
}

using Floats = std::vector<float>;

// The recurrent layers hold most of the weights and read them all for every
// hop, so memory is the bottleneck. 64-bit Arm widens half floats for free.
#ifdef __aarch64__
using Weight = __fp16;
#else
using Weight = float;
#endif

struct Reader {
  const uint8_t* data;
  size_t left;
  bool ok = true;

  template <typename T = float>
  std::vector<T> take(size_t n) {
    std::vector<T> v(n);
    if (n > left) {
      ok = false;
      return v;
    }
    for (size_t i = 0; i < n; i++) v[i] = half(uint16_t(data[2 * i] | data[2 * i + 1] << 8));
    data += 2 * n;
    left -= n;
    return v;
  }
};

// out += in * w, with w stored [input][output].
template <typename T>
void multiply(const T* __restrict w, const float* __restrict in, int n, float* __restrict out, int m) {
  int i = 0;
  for (; i + 8 <= n; i += 8) {
    const float* x = in + i;
    const T* __restrict r = w + size_t(i) * m;
    for (int j = 0; j < m; j++) {
      out[j] += x[0] * r[j] + x[1] * r[m + j] + x[2] * r[2 * m + j] + x[3] * r[3 * m + j] +
                x[4] * r[4 * m + j] + x[5] * r[5 * m + j] + x[6] * r[6 * m + j] + x[7] * r[7 * m + j];
    }
  }
  for (; i < n; i++) {
    const float a = in[i];
    const T* __restrict r = w + size_t(i) * m;
    for (int j = 0; j < m; j++) out[j] += a * r[j];
  }
}

void relu(float* x, int n) {
  for (int i = 0; i < n; i++) x[i] = std::max(x[i], 0.f);
}

// Accurate to about 1e-7, and simple enough for the compiler to vectorise.
inline float exponential(float x) {
  x = std::min(std::max(x, -80.f), 80.f) * 1.44269504f;
  const float whole = std::floor(x);
  const float t = (x - whole) * .693147181f;
  const float e = 1 + t * (1 + t * (.5f + t * (.166666667f + t * (.0416666667f + t * (.00833333333f +
                  t * (.00138888889f + t * .000198412698f))))));
  const int32_t bits = (int32_t(whole) + 127) << 23;
  float scale;
  std::memcpy(&scale, &bits, 4);
  return e * scale;
}
inline float sigmoid(float x) { return 1.f / (1.f + exponential(-x)); }
inline float tanh(float x) { return 2.f / (1.f + exponential(-2 * x)) - 1.f; }

struct Norm {
  Floats scale, offset;
  void read(Reader& r, int n) {
    scale = r.take(n);
    offset = r.take(n);
  }
  void operator()(float* x) const {
    for (size_t i = 0; i < scale.size(); i++) x[i] = x[i] * scale[i] + offset[i];
  }
};

struct Grouped {
  int groups = 0, in = 0, out = 0;
  Floats w;
  void read(Reader& r, int g, int inputs, int outputs) {
    groups = g;
    in = inputs / g;
    out = outputs / g;
    w = r.take(size_t(g) * in * out);
  }
  void add(const float* x, float* y) const {
    for (int g = 0; g < groups; g++) multiply(&w[size_t(g) * in * out], x + g * in, in, y + g * out, out);
  }
  void operator()(const float* x, float* y) const {
    std::fill(y, y + groups * out, 0.f);
    add(x, y);
  }
};

struct Gru {
  std::vector<Weight> input, hidden;
  Floats inputBias, hiddenBias;
  void read(Reader& r) {
    input = r.take<Weight>(3 * kHidden * kHidden);
    hidden = r.take<Weight>(3 * kHidden * kHidden);
    inputBias = r.take(3 * kHidden);
    hiddenBias = r.take(3 * kHidden);
  }
  void operator()(const float* x, float* h) const {
    float a[3 * kHidden], b[3 * kHidden];
    std::copy(inputBias.begin(), inputBias.end(), a);
    std::copy(hiddenBias.begin(), hiddenBias.end(), b);
    multiply(input.data(), x, kHidden, a, 3 * kHidden);
    multiply(hidden.data(), h, kHidden, b, 3 * kHidden);
#pragma clang loop vectorize(enable)
    for (int i = 0; i < kHidden; i++) {
      const float reset = sigmoid(a[i] + b[i]);
      const float update = sigmoid(a[kHidden + i] + b[kHidden + i]);
      const float next = tanh(a[2 * kHidden + i] + reset * b[2 * kHidden + i]);
      h[i] = (1 - update) * next + update * h[i];
    }
  }
};

// Per-channel filter, 1x1 mix, norm. Pictures are [frequency][channel].
struct Conv {
  Floats taps, mix;
  Norm norm;
  void read(Reader& r, int n) {
    taps = r.take(size_t(n) * kCh);
    mix = r.take(kCh * kCh);
    norm.read(r, kCh);
  }
  void finish(const float* filtered, float* y) const {
    std::fill(y, y + kCh, 0.f);
    multiply(mix.data(), filtered, kCh, y, kCh);
    norm(y);
    relu(y, kCh);
  }
  void down(const float* x, int bins, int stride, float* y) const {
    for (int f = 0; f < bins / stride; f++) {
      float t[kCh] = {};
      for (int k = 0; k < 3; k++) {
        const int from = f * stride + k - 1;
        if (from < 0 || from >= bins) continue;
        for (int c = 0; c < kCh; c++) t[c] += x[from * kCh + c] * taps[k * kCh + c];
      }
      finish(t, y + f * kCh);
    }
  }
  void up(const float* x, int bins, float* y) const {
    for (int f = 0; f < bins * 2; f++) {
      float t[kCh] = {};
      for (int k = 0; k < 3; k++) {
        const int twice = f + 1 - k;
        if (twice < 0 || twice % 2 || twice / 2 >= bins) continue;
        for (int c = 0; c < kCh; c++) t[c] += x[twice / 2 * kCh + c] * taps[k * kCh + c];
      }
      finish(t, y + f * kCh);
    }
  }
};

struct Path {
  Floats w;
  Norm norm;
  void read(Reader& r) {
    w = r.take(kCh);
    norm.read(r, kCh);
  }
  void add(const float* x, int bins, float* y) const {
    for (int f = 0; f < bins; f++) {
      for (int c = 0; c < kCh; c++) {
        const int i = f * kCh + c;
        y[i] += std::max(x[i] * w[c] * norm.scale[c] + norm.offset[c], 0.f);
      }
    }
  }
};

// Mixed-radix transform for the one size the model uses: 960 = 4 * 4 * 4 * 15.
class Fft {
 public:
  Fft() {
    for (int i = 0; i < kFft; i++) {
      const double a = -2 * 3.14159265358979323846 * i / kFft;
      twiddle_[i] = {float(std::cos(a)), float(std::sin(a))};
    }
  }
  void operator()(const Complex* in, Complex* out) const { run(in, out, kFft, 1); }

 private:
  void run(const Complex* in, Complex* out, int n, int stride) const {
    if (n == 15) {
      fifteen(in, out, stride);
      return;
    }
    const int m = n / 4;
    for (int r = 0; r < 4; r++) run(in + r * stride, out + r * m, m, stride * 4);
    for (int k = 0; k < m; k++) {
      const Complex a = out[k];
      const Complex b = out[m + k] * twiddle_[k * stride];
      const Complex c = out[2 * m + k] * twiddle_[2 * k * stride];
      const Complex d = out[3 * m + k] * twiddle_[3 * k * stride];
      const Complex e = a + c, f = a - c, g = b + d, h = b - d;
      out[k] = e + g;
      out[m + k] = {f.re + h.im, f.im - h.re};
      out[2 * m + k] = e - g;
      out[3 * m + k] = {f.re - h.im, f.im + h.re};
    }
  }

  void fifteen(const Complex* in, Complex* out, int stride) const {
    Complex parts[3][5];
    for (int r = 0; r < 3; r++) five(in + r * stride, 3 * stride, parts[r]);
    for (int k = 0; k < 5; k++) {
      const Complex a = parts[0][k];
      const Complex b = parts[1][k] * twiddle_[k * stride];
      const Complex c = parts[2][k] * twiddle_[2 * k * stride];
      const Complex sum = b + c, d = (b - c) * .866025404f;
      const Complex middle = a - sum * .5f;
      out[k] = a + sum;
      out[5 + k] = {middle.re + d.im, middle.im - d.re};
      out[10 + k] = {middle.re - d.im, middle.im + d.re};
    }
  }

  static void five(const Complex* in, int step, Complex* out) {
    constexpr float c1 = .309016994f, c2 = -.809016994f, s1 = .951056516f, s2 = .587785252f;
    const Complex a = in[0];
    const Complex p = in[step] + in[4 * step], q = in[step] - in[4 * step];
    const Complex r = in[2 * step] + in[3 * step], t = in[2 * step] - in[3 * step];
    const Complex u = a + p * c1 + r * c2, v = a + p * c2 + r * c1;
    const Complex x = q * s1 + t * s2, y = q * s2 - t * s1;
    out[0] = a + p + r;
    out[1] = {u.re + x.im, u.im - x.re};
    out[2] = {v.re + y.im, v.im - y.re};
    out[3] = {v.re - y.im, v.im + y.re};
    out[4] = {u.re - x.im, u.im + x.re};
  }

  Complex twiddle_[kFft];
};

const Fft& fft() {
  static const Fft instance;
  return instance;
}

const float* window() {
  static const Floats values = [] {
    Floats w(kFft);
    for (int i = 0; i < kFft; i++) {
      const float s = std::sin(kPi * (i + .5f) / kFft);
      w[i] = std::sin(kPi / 2 * s * s);
    }
    return w;
  }();
  return values.data();
}

}  // namespace

struct Weights {
  Floats erb0;  // [time][frequency][channel]
  Norm erb0Norm;
  Conv erb1, erb2, erb3, spec0, spec1;
  Grouped specEmb, encIn, encOut;
  Gru enc;
  Grouped maskIn, maskOut;
  Gru mask[2];
  Path path3, path2, path1, path0;
  Conv up3, up2, up1;
  Floats maskFinal;  // [frequency][channel]
  Norm maskNorm;
  Floats low, lowMix;  // [output][input][time]
  Norm lowNorm;
  Grouped lowIn, lowSkip, lowOut;
  Gru lowGru[2];

  bool read(Reader r) {
    erb0 = r.take(9 * kCh);
    erb0Norm.read(r, kCh);
    erb1.read(r, 3);
    erb2.read(r, 3);
    erb3.read(r, 3);
    spec0.read(r, 9);
    spec1.read(r, 3);
    specEmb.read(r, 32, kCh * kLow / 2, kEmb);
    encIn.read(r, 16, kEmb, kHidden);
    enc.read(r);
    encOut.read(r, 16, kHidden, kEmb);
    maskIn.read(r, 16, kEmb, kHidden);
    for (auto& g : mask) g.read(r);
    maskOut.read(r, 16, kHidden, kEmb);
    path3.read(r);
    up3.read(r, 3);
    path2.read(r);
    up2.read(r, 3);
    path1.read(r);
    up1.read(r, 3);
    path0.read(r);
    maskFinal = r.take(3 * kCh);
    maskNorm.read(r, 1);
    low = r.take(kTaps * kCh / 2 * kOrder);
    lowMix = r.take(kTaps * kTaps);
    lowNorm.read(r, kTaps);
    lowIn.read(r, 8, kEmb, kHidden);
    for (auto& g : lowGru) g.read(r);
    lowSkip.read(r, 16, kEmb, kHidden);
    lowOut.read(r, 16, kHidden, kLow * kTaps);
    return r.ok && r.left == 0;
  }
};

std::shared_ptr<const Weights> loadWeights(const uint8_t* data, size_t bytes) {
  if (bytes % 2) return nullptr;
  auto weights = std::make_shared<Weights>();
  return weights->read(Reader{data, bytes / 2}) ? weights : nullptr;
}

struct Denoiser::State {
  int frame = 0;
  float previous[kHop] = {};  // Input overlap.
  float tail[kHop] = {};      // Output overlap.
  float bandMean[kBands];
  float binMean[kLow];
  Complex spectra[kOrder][kBins] = {};      // Newest last.
  float bands[3][kBands] = {};              // Newest last.
  float bins[3][2][kLow] = {};              // Newest last.
  float low[kOrder][kLow * kCh] = {};       // Newest last.
  float encGru[kHidden] = {};
  float maskGru[2][kHidden] = {};
  float lowGru[2][kHidden] = {};

  State() {
    for (int i = 0; i < kBands; i++) bandMean[i] = -60.f - 30.f * i / (kBands - 1);
    for (int i = 0; i < kLow; i++) binMean[i] = .001f + (.0001f - .001f) * i / (kLow - 1);
  }
};

Denoiser::Denoiser(std::shared_ptr<const Weights> weights)
    : weights_(std::move(weights)), state_(new State) {}
Denoiser::~Denoiser() = default;
void Denoiser::copy(const Denoiser& other) { *state_ = *other.state_; }

void Denoiser::process(const float* in, float* out, float keep) {
  const Weights& w = *weights_;
  State& s = *state_;
  const float* win = window();

  // Spectrum of the last two hops.
  Complex time[kFft], full[kFft];
  for (int i = 0; i < kHop; i++) {
    time[i].re = s.previous[i] * win[i] / kFft;
    time[kHop + i].re = in[i] * win[kHop + i] / kFft;
  }
  std::copy(in, in + kHop, s.previous);
  fft()(time, full);
  std::memmove(s.spectra[0], s.spectra[1], sizeof(s.spectra[0]) * (kOrder - 1));
  Complex* newest = s.spectra[kOrder - 1];
  std::copy(full, full + kBins, newest);

  // Features, normalised by running means.
  std::memmove(s.bands[0], s.bands[1], sizeof(s.bands[0]) * 2);
  std::memmove(s.bins[0], s.bins[1], sizeof(s.bins[0]) * 2);
  for (int b = 0, bin = 0; b < kBands; b++) {
    float energy = 0;
    for (int i = 0; i < kWidths[b]; i++) energy += power(newest[bin++]);
    const float db = 10 * std::log10(energy / kWidths[b] + 1e-10f);
    s.bandMean[b] = db * (1 - kAlpha) + s.bandMean[b] * kAlpha;
    s.bands[2][b] = (db - s.bandMean[b]) / 40;
  }
  for (int i = 0; i < kLow; i++) {
    s.binMean[i] = std::sqrt(power(newest[i])) * (1 - kAlpha) + s.binMean[i] * kAlpha;
    const float scale = 1 / std::sqrt(s.binMean[i]);
    s.bins[2][0][i] = newest[i].re * scale;
    s.bins[2][1][i] = newest[i].im * scale;
  }

  if (s.frame < kLookahead) {
    // The model never sees the first frames' features.
    std::memset(s.bands, 0, sizeof(s.bands));
    std::memset(s.bins, 0, sizeof(s.bins));
    s.frame++;
    std::fill(out, out + kHop, 0.f);
    return;
  }

  // Encoder.
  static thread_local float e0[32 * kCh], e1[16 * kCh], e2[8 * kCh], e3[kEmb], c1[48 * kCh];
  for (int f = 0; f < kBands; f++) {
    float* y = e0 + f * kCh;
    std::fill(y, y + kCh, 0.f);
    for (int t = 0; t < 3; t++) {
      for (int k = 0; k < 3; k++) {
        const int from = f + k - 1;
        if (from < 0 || from >= kBands) continue;
        const float x = s.bands[t][from];
        const float* taps = &w.erb0[(t * 3 + k) * kCh];
        for (int c = 0; c < kCh; c++) y[c] += x * taps[c];
      }
    }
    w.erb0Norm(y);
    relu(y, kCh);
  }
  w.erb1.down(e0, 32, 2, e1);
  w.erb2.down(e1, 16, 2, e2);
  w.erb3.down(e2, 8, 1, e3);

  std::memmove(s.low[0], s.low[1], sizeof(s.low[0]) * (kOrder - 1));
  float* c0 = s.low[kOrder - 1];
  for (int f = 0; f < kLow; f++) {
    float y[kCh] = {};
    for (int t = 0; t < 3; t++) {
      for (int k = 0; k < 3; k++) {
        const int from = f + k - 1;
        if (from < 0 || from >= kLow) continue;
        const float re = s.bins[t][0][from], im = s.bins[t][1][from];
        const float* taps = &w.spec0.taps[(t * 3 + k) * kCh];
        for (int c = 0; c < kCh / 2; c++) y[c] += re * taps[c];
        for (int c = kCh / 2; c < kCh; c++) y[c] += im * taps[c];
      }
    }
    w.spec0.finish(y, c0 + f * kCh);
  }
  w.spec1.down(c0, kLow, 2, c1);

  float emb[kEmb], squeezed[kHidden];
  w.specEmb(c1, emb);
  relu(emb, kEmb);
  for (int i = 0; i < kEmb; i++) emb[i] += e3[i];
  w.encIn(emb, squeezed);
  relu(squeezed, kHidden);
  w.enc(squeezed, s.encGru);
  w.encOut(s.encGru, emb);
  relu(emb, kEmb);

  // One gain per band.
  float gains[kBands];
  {
    static thread_local float d3[kEmb], d2[8 * kCh], d1[16 * kCh], d0[32 * kCh];
    w.maskIn(emb, squeezed);
    relu(squeezed, kHidden);
    w.mask[0](squeezed, s.maskGru[0]);
    w.mask[1](s.maskGru[0], s.maskGru[1]);
    w.maskOut(s.maskGru[1], d3);
    relu(d3, kEmb);
    w.path3.add(e3, 8, d3);
    w.up3.down(d3, 8, 1, d2);
    w.path2.add(e2, 8, d2);
    w.up2.up(d2, 8, d1);
    w.path1.add(e1, 16, d1);
    w.up1.up(d1, 16, d0);
    w.path0.add(e0, 32, d0);
    for (int f = 0; f < kBands; f++) {
      float sum = 0;
      for (int k = 0; k < 3; k++) {
        const int from = f + k - 1;
        if (from < 0 || from >= kBands) continue;
        for (int c = 0; c < kCh; c++) sum += d0[from * kCh + c] * w.maskFinal[k * kCh + c];
      }
      w.maskNorm(&sum);
      gains[f] = sigmoid(sum);
    }
  }

  // A short complex filter over time for each low bin.
  static thread_local float taps[kLow * kTaps];
  {
    float hidden[kHidden];
    w.lowIn(emb, squeezed);
    relu(squeezed, kHidden);
    w.lowGru[0](squeezed, s.lowGru[0]);
    w.lowGru[1](s.lowGru[0], s.lowGru[1]);
    std::copy(s.lowGru[1], s.lowGru[1] + kHidden, hidden);
    w.lowSkip.add(emb, hidden);
    w.lowOut(hidden, taps);
    for (int f = 0; f < kLow; f++) {
      float raw[kTaps] = {}, mixed[kTaps] = {};
      for (int o = 0; o < kTaps; o++) {
        const float* kernel = &w.low[o * kCh / 2 * kOrder];
        const int first = o < kTaps / 2 ? 0 : kCh / 2;
        for (int c = 0; c < kCh / 2; c++) {
          for (int t = 0; t < kOrder; t++) raw[o] += s.low[t][f * kCh + first + c] * kernel[c * kOrder + t];
        }
      }
      multiply(w.lowMix.data(), raw, kTaps, mixed, kTaps);
      w.lowNorm(mixed);
      relu(mixed, kTaps);
      for (int o = 0; o < kTaps; o++) taps[f * kTaps + o] = tanh(taps[f * kTaps + o]) + mixed[o];
    }
  }

  const Complex* noisy = s.spectra[kOrder - 1 - kLookahead];
  Complex clean[kFft];
  for (int b = 0, bin = 0; b < kBands; b++) {
    for (int i = 0; i < kWidths[b]; i++, bin++) clean[bin] = noisy[bin] * gains[b];
  }
  for (int f = 0; f < kLow; f++) {
    Complex sum;
    for (int t = 0; t < kOrder; t++) {
      const float* c = &taps[f * kTaps + 2 * t];
      sum = sum + s.spectra[t][f] * Complex{c[0], c[1]};
    }
    clean[f] = sum;
  }
  for (int i = 0; i < kBins; i++) clean[i] = noisy[i] * keep + clean[i] * (1 - keep);

  // Back to samples. The input is real, so conj(FFT(conj(x))) reduces to FFT(conj(x)).
  clean[0].im = 0;
  clean[kBins - 1].im = 0;
  for (int i = 1; i < kBins - 1; i++) {
    clean[kFft - i] = clean[i];
    clean[i].im = -clean[i].im;
  }
  fft()(clean, full);
  for (int i = 0; i < kHop; i++) {
    out[i] = s.tail[i] + full[i].re * win[i];
    s.tail[i] = full[kHop + i].re * win[kHop + i];
  }
}

}  // namespace freeedit
