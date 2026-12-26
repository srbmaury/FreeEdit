#include <jni.h>

#include <algorithm>
#include <cmath>
#include <memory>
#include <vector>

#include "denoiser.h"
#include "leveler.h"

using freeedit::Denoiser;
using freeedit::kHop;

namespace {
struct Channels {
  std::vector<std::unique_ptr<Denoiser>> list;
  bool same = true;  // Every channel has been identical so far, as in most mono recordings.
};
std::shared_ptr<const freeedit::Weights> weights;
}  // namespace

extern "C" {

JNIEXPORT jboolean JNICALL
Java_com_srbmaury_freeedit_media_NoiseModel_load(JNIEnv* env, jobject, jbyteArray data) {
  const jsize size = env->GetArrayLength(data);
  jbyte* bytes = env->GetByteArrayElements(data, nullptr);
  if (!bytes) return false;
  weights = freeedit::loadWeights(reinterpret_cast<uint8_t*>(bytes), size);
  env->ReleaseByteArrayElements(data, bytes, JNI_ABORT);
  return weights != nullptr;
}

JNIEXPORT jlong JNICALL
Java_com_srbmaury_freeedit_media_NoiseModel_create(JNIEnv*, jobject, jint count) {
  auto channels = std::make_unique<Channels>();
  for (int i = 0; i < count; i++) channels->list.push_back(std::make_unique<Denoiser>(weights));
  return reinterpret_cast<jlong>(channels.release());
}

JNIEXPORT void JNICALL
Java_com_srbmaury_freeedit_media_NoiseModel_free(JNIEnv*, jobject, jlong handle) {
  delete reinterpret_cast<Channels*>(handle);
}

// Both buffers are direct and hold one hop of interleaved 16-bit samples.
JNIEXPORT void JNICALL
Java_com_srbmaury_freeedit_media_NoiseModel_process(
    JNIEnv* env, jobject, jlong handle, jobject input, jobject output, jfloat keep) {
  auto& channels = *reinterpret_cast<Channels*>(handle);
  const auto* in = static_cast<const int16_t*>(env->GetDirectBufferAddress(input));
  auto* out = static_cast<int16_t*>(env->GetDirectBufferAddress(output));
  const size_t n = channels.list.size();
  if (channels.same) {
    for (size_t i = 0; i < kHop * n && channels.same; i++) channels.same = in[i] == in[i - i % n];
    if (!channels.same) {
      for (size_t c = 1; c < n; c++) channels.list[c]->copy(*channels.list[0]);
    }
  }
  float noisy[kHop], clean[kHop];
  for (size_t c = 0; c < (channels.same ? 1 : n); c++) {
    for (int i = 0; i < kHop; i++) noisy[i] = in[i * n + c] / 32768.f;
    channels.list[c]->process(noisy, clean, keep);
    for (int i = 0; i < kHop; i++) {
      out[i * n + c] = int16_t(std::lround(std::clamp(clean[i] * 32768.f, -32768.f, 32767.f)));
    }
  }
  if (channels.same) {
    for (size_t i = 0; i < kHop * n; i++) out[i] = out[i - i % n];
  }
}

JNIEXPORT jlong JNICALL
Java_com_srbmaury_freeedit_media_LevelProcessor_create(JNIEnv*, jobject, jint rate, jint channels) {
  return reinterpret_cast<jlong>(new freeedit::Leveler(rate, channels));
}

JNIEXPORT void JNICALL
Java_com_srbmaury_freeedit_media_LevelProcessor_free(JNIEnv*, jobject, jlong handle) {
  delete reinterpret_cast<freeedit::Leveler*>(handle);
}

JNIEXPORT void JNICALL
Java_com_srbmaury_freeedit_media_LevelProcessor_process(
    JNIEnv* env, jobject, jlong handle, jobject samples, jint frames) {
  auto* data = static_cast<int16_t*>(env->GetDirectBufferAddress(samples));
  reinterpret_cast<freeedit::Leveler*>(handle)->process(data, frames);
}

}  // extern "C"
