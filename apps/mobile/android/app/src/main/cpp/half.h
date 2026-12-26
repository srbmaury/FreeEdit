#pragma once

#include <cmath>
#include <cstdint>
#include <cstring>

namespace freeedit {

inline float half(uint16_t h) {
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

}  // namespace freeedit
