#import "ProMaxVoiceBridge.h"
#import <WebRTC/RTCAudioBuffer.h>
#import <WebRTC/RTCDefaultAudioProcessingModule.h>
#import <WebRTC/RTCAudioDeviceModule.h>
#include "ProMaxCaptureEffect.h"

@interface ProMaxCallVoiceProcessor ()
@property(nonatomic, strong) RTCDefaultAudioProcessingModule *ownedModule;
@end

@implementation ProMaxCallVoiceProcessor {
  ProMaxCaptureEffect _capture;
}
- (NSInteger)appliedMode { return _capture.appliedMode(); }
- (BOOL)requestMode:(NSInteger)mode {
  return mode >= 0 && mode <= 4 && _capture.request(static_cast<int>(mode));
}
- (void)retire { _capture.retire(); }
- (void)audioProcessingInitializeWithSampleRate:(size_t)rate channels:(size_t)channels {
  _capture.initialize(rate, channels);
}
- (void)audioProcessingRelease { _capture.release(); }
- (void)audioProcessingProcess:(RTCAudioBuffer *)buffer {
  // The buffer and pointers are only valid during this SDK callback.
  float *channels[2] = {nullptr, nullptr};
  if (buffer.channels >= 1 && buffer.channels <= 2) {
    for (size_t i=0; i<buffer.channels; ++i) channels[i] = [buffer rawBufferForChannel:i];
  }
  _capture.process(channels, buffer.channels, buffer.frames);
}
@end

@implementation ProMaxVoiceFactory
+ (RTCPeerConnectionFactory *)makeWithProcessor:(ProMaxCallVoiceProcessor *)processor {
  RTCDefaultAudioProcessingModule *apm =
      [[RTCDefaultAudioProcessingModule alloc] initWithConfig:nil
         capturePostProcessingDelegate:processor renderPreProcessingDelegate:nil];
  // The SDK delegate is weak. Keep both wrapper and processor alive for
  // the media owner until the peer/factory close.
  processor.ownedModule = apm;
  // Retain normal platform audio device + voice processing. Only the
  // factory-owned outgoing APM delegate is custom, never inbound render.
  return [[RTCPeerConnectionFactory alloc]
      initWithAudioDeviceModuleType:RTCAudioDeviceModuleTypePlatformDefault
      bypassVoiceProcessing:NO encoderFactory:nil decoderFactory:nil audioProcessingModule:apm];
}
@end
