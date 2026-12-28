#include "../../Luma/ProMaxCaptureEffect.h"
#include <cassert>
#include <vector>

int main() {
  ProMaxCaptureEffect processor;
  std::vector<float> signal(480, 7000.0f);
  float *channel[] = {signal.data()};
  // Controls remain unavailable until a genuine capture buffer arrived.
  assert(processor.appliedMode() == -1 && !processor.request(3));
  processor.initialize(48000, 1);
  assert(processor.appliedMode() == -1);
  processor.process(channel, 1, signal.size());
  assert(processor.appliedMode() == 0);
  assert(signal == std::vector<float>(480, 7000.0f));
  assert(!processor.request(-1) && !processor.request(5));
  assert(processor.request(3));
  assert(processor.appliedMode() == 0); // merely requesting is not applying
  processor.process(channel, 1, signal.size());
  assert(processor.appliedMode() == 3);
  assert(signal != std::vector<float>(480, 7000.0f));
  for (auto sample: signal) assert(std::isfinite(sample) && std::abs(sample) <= 32768);
  processor.release();
  assert(processor.appliedMode() == -1 && !processor.request(2));
  processor.initialize(16000,1);
  processor.process(channel, 1,160);
  assert(processor.appliedMode() == 3); // same-call format change preserves preference
  processor.retire();
  assert(!processor.request(0) && processor.appliedMode() == -1);
  const auto original = signal;
  processor.initialize(48000,1); // retired owner cannot resurrect
  processor.process(channel, 1, signal.size());
  assert(processor.appliedMode() == -1 && signal == original);
  ProMaxCaptureEffect next;
  next.initialize(48000,1);
  next.process(channel,1,signal.size());
  assert(next.appliedMode() == 0 && signal == original); // independent next caller
  next.process(channel,2,signal.size());
  assert(next.appliedMode() == -1 && !next.request(4)); // mismatched channels
  next.process(channel,1,signal.size());
  assert(next.appliedMode() == 0);
  next.process(nullptr,1,signal.size());
  assert(next.appliedMode() == -1);
  next.initialize(0,1);
  next.process(channel,1,signal.size());
  assert(next.appliedMode() == -1 && signal == original);
  return 0;
}
