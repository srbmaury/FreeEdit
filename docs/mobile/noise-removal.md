# Noise removal

The Android app runs the web editor's model, DeepFilterNet3, on the phone. Nothing is uploaded.

## Why a small engine of our own

The web editor runs the model with Python and PyTorch, which can't ship in an app. The network has about 2.1 million weights and uses only convolutions, recurrent layers and an FFT, so `android/app/src/main/cpp/denoiser.cpp` implements it directly. This adds no dependency, and no general AI runtime to the download.

`NoiseProcessor.kt` runs it inside the Media3 audio pipeline, so the preview and the export share it. It removes the model's 30 ms delay, so sound stays in sync. Each clip starts fresh. Straight after a cut the result is within -16 dB of an uncut run for the first quarter second, and within -23 dB after that.

## Benchmark

25 seconds of synthetic speech with noise 5 dB below it, at the strongest setting. SDR is measured against the clean speech; higher is better.

| Noise | Before | Web model | This engine |
|---|---|---|---|
| Pink hiss | 5.0 dB | 15.6 dB | 15.6 dB |
| Rumble | 5.0 dB | 23.9 dB | 23.9 dB |
| Mains hum | 5.0 dB | 18.0 dB | 18.0 dB |
| Pulsing traffic | 5.0 dB | 17.6 dB | 17.6 dB |

- The two outputs differ by less than -74 dB.
- Speed: about 50 times real time per channel on one core, in an Android 16 emulator on an Apple M5. Physical phones are not measured.
- Size: 4.3 MB of weights and about 0.4 MB of code per processor type.
- Memory: about 25 MB for a small test program running it, including the model.

## Licence and origin

The authors license "all code and model weights" under MIT or Apache 2.0. The MIT text is shown under Settings, Open-source licenses.

The weights come from `model_120.ckpt.best` in DeepFilterNet3 (SHA-256 `23b92884f63ccf54bb026014604625ab231657b6480df65db4095c4c171e6003`), stored as 16-bit floats by `tool/export_noise_model.py`.
