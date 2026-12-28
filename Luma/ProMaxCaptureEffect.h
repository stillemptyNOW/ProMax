#pragma once
#include "ProMaxLegacyVoiceProcessor.h"
#include <atomic>

// One object per authenticated media factory. Only WebRTC's serialized
// capture callbacks touch DSP state; UI reads/writes atomic mode requests.
class ProMaxCaptureEffect {
 public:
  void initialize(std::size_t sampleRate, std::size_t channels) {
    applied_.store(-1);
    valid_ = !retired_.load() && sampleRate >= 8000 && sampleRate <= 96000 &&
        channels >= 1 && channels <= 2;
    rate_ = sampleRate;
    channels_ = channels;
    processor_ = {};
  }
  void release() {
    valid_ = false;
    applied_.store(-1);
  }
  bool request(int mode) {
    if (mode < 0 || mode > 4 || retired_.load() || appliedMode() < 0) return false;
    requested_.store(mode);
    return true;
  }
  int appliedMode() const {
    return retired_.load() ? -1 : applied_.load();
  }
  void retire() {
    retired_.store(true);
    applied_.store(-1);
  }
  void process(float** channels, std::size_t count, std::size_t frames) {
    if (retired_.load() || !valid_ || !channels || count != channels_ ||
        frames == 0 || frames > 4096) { applied_.store(-1); return; }
    for (std::size_t i=0; i<count; ++i) {
      if (!channels[i]) { applied_.store(-1); return; }
    }
    const int mode = requested_.load();
    processor_.configure(mode, static_cast<double>(rate_));
    processor_.process(channels, count, frames);
    if (!retired_.load()) applied_.store(mode);
  }
 private:
  std::atomic<int> requested_{0};
  std::atomic<int> applied_{-1};
  std::atomic<bool> retired_{false};
  bool valid_ = false;
  std::size_t rate_ = 0, channels_ = 0;
  ProMaxVoiceProcessor processor_;
};
