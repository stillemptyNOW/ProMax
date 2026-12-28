#import <Foundation/Foundation.h>
#import <WebRTC/RTCPeerConnectionFactory.h>
#import <WebRTC/RTCAudioCustomProcessingDelegate.h>

NS_ASSUME_NONNULL_BEGIN

@interface ProMaxCallVoiceProcessor : NSObject <RTCAudioCustomProcessingDelegate>
// -1 means no actual valid outgoing capture callback has run.
@property(nonatomic, readonly) NSInteger appliedMode;
- (BOOL)requestMode:(NSInteger)mode NS_SWIFT_NAME(requestMode(_:));
- (void)retire;
@end

@interface ProMaxVoiceFactory : NSObject
+ (RTCPeerConnectionFactory *)makeWithProcessor:(ProMaxCallVoiceProcessor *)processor
    NS_SWIFT_NAME(make(processor:));
@end

NS_ASSUME_NONNULL_END
