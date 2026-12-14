#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#include "Lua/DesktopCamera.h"

@interface DoraCameraSink : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate> {
@public
	std::weak_ptr<Dora::DesktopCamera> _owner;
}
@property(nonatomic, strong) CIContext *context;
@end

@implementation DoraCameraSink
- (void)captureOutput:(AVCaptureOutput*)output didOutputSampleBuffer:(CMSampleBufferRef)buffer fromConnection:(AVCaptureConnection*)connection {
	auto owner = _owner.lock();
	if (!owner) return;
	{
		std::lock_guard lock(owner->mutex);
		if (owner->status != "running" || !owner->latest.jpeg.empty()) return;
	}
	auto pixels = CMSampleBufferGetImageBuffer(buffer);
	if (!pixels) return;
	CIImage* image = [CIImage imageWithCVPixelBuffer:pixels];
	CGColorSpaceRef colors = CGColorSpaceCreateDeviceRGB();
	NSData* jpeg = [self.context JPEGRepresentationOfImage:image colorSpace:colors options:@{}];
	CGColorSpaceRelease(colors);
	if (!jpeg.length || jpeg.length > (8u << 20)) return;
	Dora::CameraFrame frame;
	frame.width = static_cast<int>(CVPixelBufferGetWidth(pixels));
	frame.height = static_cast<int>(CVPixelBufferGetHeight(pixels));
	frame.jpeg.assign(static_cast<const char*>(jpeg.bytes), jpeg.length);
	auto pts = CMSampleBufferGetPresentationTimeStamp(buffer);
	frame.timestampUs = CMTIME_IS_NUMERIC(pts) ? CMTimeConvertScale(pts, 1000000, kCMTimeRoundingMethod_Default).value : 0;
	std::lock_guard lock(owner->mutex);
	if (owner->status == "running") owner->latest = std::move(frame);
}
@end

namespace Dora {
struct AppleCapture final : DesktopCamera {
	dispatch_queue_t queue = dispatch_queue_create("org.ippclub.dora.camera", DISPATCH_QUEUE_SERIAL);
	AVCaptureSession* capture = [[AVCaptureSession alloc] init];
	DoraCameraSink* sink = [[DoraCameraSink alloc] init];
	void close() override {
		{
			std::lock_guard lock(mutex);
			status = "closed";
			latest = {};
		}
		auto session = capture;
		dispatch_async(queue, ^{ [session stopRunning]; });
	}
};

std::shared_ptr<DesktopCamera> openDesktopCamera(const std::string& selector) {
	auto state = std::make_shared<AppleCapture>();
	auto position = selector == "front" ? AVCaptureDevicePositionFront :
		selector == "back" ? AVCaptureDevicePositionBack : AVCaptureDevicePositionUnspecified;
	state->sink->_owner = state;
	auto begin = ^(BOOL allowed) {
		dispatch_async(state->queue, ^{
			{
				std::lock_guard lock(state->mutex);
				if (state->status == "closed") return;
				if (!allowed) { state->status = "permission denied"; return; }
			}
			AVCaptureDevice* device = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
			if (position != AVCaptureDevicePositionUnspecified)
				device = [AVCaptureDevice defaultDeviceWithDeviceType:AVCaptureDeviceTypeBuiltInWideAngleCamera mediaType:AVMediaTypeVideo position:position];
			NSError* error = nil;
			AVCaptureDeviceInput* input = device ? [AVCaptureDeviceInput deviceInputWithDevice:device error:&error] : nil;
			auto session = state->capture;
			auto output = [[AVCaptureVideoDataOutput alloc] init];
			if (!input || ![session canAddInput:input]) {
				std::lock_guard lock(state->mutex);
				if (state->status != "closed") state->status = error ? error.localizedDescription.UTF8String : "unavailable";
				return;
			}
			[session addInput:input];
			if (![session canAddOutput:output]) {
				std::lock_guard lock(state->mutex);
				if (state->status != "closed") state->status = "camera output unavailable";
				return;
			}
			if ([session canSetSessionPreset:AVCaptureSessionPresetLow]) session.sessionPreset = AVCaptureSessionPresetLow;
			state->sink.context = [CIContext contextWithOptions:nil];
			output.alwaysDiscardsLateVideoFrames = YES;
			output.videoSettings = @{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA)};
			[output setSampleBufferDelegate:state->sink queue:state->queue];
			[session addOutput:output];
			[session startRunning];
			std::lock_guard lock(state->mutex);
			if (state->status != "closed") state->status = session.isRunning ? "running" : "unable to start camera";
		});
	};
	if ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo] == AVAuthorizationStatusNotDetermined)
		[AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:begin];
	else begin([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo] == AVAuthorizationStatusAuthorized);
	return state;
}
}
