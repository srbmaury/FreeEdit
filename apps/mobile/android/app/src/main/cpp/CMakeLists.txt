cmake_minimum_required(VERSION 3.22.1)
project(freeedit CXX)

add_library(freeedit SHARED denoiser.cpp denoiser_jni.cpp person.cpp person_jni.cpp)
target_compile_features(freeedit PRIVATE cxx_std_17)
# Optimised in debug builds too: unoptimised, it can't keep up with playback.
target_compile_options(freeedit PRIVATE -O3 -Wall -Wextra -fvisibility=hidden)
target_link_options(freeedit PRIVATE -Wl,-z,max-page-size=16384)
