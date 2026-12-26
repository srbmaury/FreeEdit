#include <jni.h>

#include <cstring>
#include <memory>

#include "person.h"

using freeedit::PersonFinder;

namespace {
std::shared_ptr<const PersonFinder> model;
}  // namespace

extern "C" {

JNIEXPORT jboolean JNICALL
Java_com_srbmaury_freeedit_media_PersonModel_load(JNIEnv* env, jobject, jbyteArray data) {
  const jsize size = env->GetArrayLength(data);
  jbyte* bytes = env->GetByteArrayElements(data, nullptr);
  if (!bytes) return false;
  model = PersonFinder::load(reinterpret_cast<uint8_t*>(bytes), size);
  env->ReleaseByteArrayElements(data, bytes, JNI_ABORT);
  return model != nullptr;
}

JNIEXPORT jlong JNICALL
Java_com_srbmaury_freeedit_media_PersonModel_create(JNIEnv*, jobject) {
  return reinterpret_cast<jlong>(new PersonFinder::Run(model));
}

JNIEXPORT void JNICALL
Java_com_srbmaury_freeedit_media_PersonModel_free(JNIEnv*, jobject, jlong handle) {
  delete reinterpret_cast<PersonFinder::Run*>(handle);
}

// Both buffers are direct: SIDE x SIDE pixels of RGBA, and as many bytes for the mask.
JNIEXPORT void JNICALL
Java_com_srbmaury_freeedit_media_PersonModel_find(
    JNIEnv* env, jobject, jlong handle, jobject rgba, jobject mask, jboolean fresh) {
  const auto* in = static_cast<const uint8_t*>(env->GetDirectBufferAddress(rgba));
  const uint8_t* found = reinterpret_cast<PersonFinder::Run*>(handle)->find(in, fresh);
  std::memcpy(env->GetDirectBufferAddress(mask), found, PersonFinder::kSide * PersonFinder::kSide);
}

}  // extern "C"
