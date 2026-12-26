#import "lb_platform.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

static int32_t lb_cam_return_json(id obj, uint64_t *out_meta, size_t meta_len) {
    if (!obj || !out_meta || meta_len < 2) return -1;
    NSData *data = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    if (!data) return -1;
    size_t n = data.length;
    uint8_t *buf = (uint8_t *)malloc(n > 0 ? n : 1);
    if (!buf) return -1;
    if (n > 0) memcpy(buf, data.bytes, n);
    out_meta[0] = (uint64_t)(uintptr_t)buf;
    out_meta[1] = (uint64_t)n;
    return 0;
}

static int lb_cam_device_priority(AVCaptureDeviceType type) {
    if ([type isEqualToString:AVCaptureDeviceTypeBuiltInWideAngleCamera]) return 0;
    if (@available(macOS 14.0, *)) {
        if ([type isEqualToString:AVCaptureDeviceTypeExternal]) return 1;
        if ([type isEqualToString:AVCaptureDeviceTypeContinuityCamera]) return 2;
    }
    return 3;
}

static NSArray<AVCaptureDevice *> *lb_discover_cameras(void) {
    NSMutableArray<AVCaptureDeviceType> *types = [NSMutableArray arrayWithObject:AVCaptureDeviceTypeBuiltInWideAngleCamera];
    if (@available(macOS 14.0, *)) {
        [types addObject:AVCaptureDeviceTypeExternal];
        [types addObject:AVCaptureDeviceTypeContinuityCamera];
    }
    AVCaptureDeviceDiscoverySession *disc = [AVCaptureDeviceDiscoverySession
        discoverySessionWithDeviceTypes:types
                              mediaType:AVMediaTypeVideo
                               position:AVCaptureDevicePositionUnspecified];
    return [disc.devices sortedArrayUsingComparator:^NSComparisonResult(AVCaptureDevice *a, AVCaptureDevice *b) {
        int pa = lb_cam_device_priority(a.deviceType);
        int pb = lb_cam_device_priority(b.deviceType);
        if (pa < pb) return NSOrderedAscending;
        if (pa > pb) return NSOrderedDescending;
        return NSOrderedSame;
    }];
}

static NSDictionary *lb_camera_option_dict(AVCaptureDevice *dev) {
    BOOL isBuiltIn = [dev.deviceType isEqualToString:AVCaptureDeviceTypeBuiltInWideAngleCamera];
    return @{
        @"id" : dev.uniqueID ?: @"",
        @"name" : dev.localizedName ?: @"Camera",
        @"isBuiltInFront" : @(isBuiltIn),
        @"defaultZoom" : @(isBuiltIn ? 1.6 : 1.0),
    };
}

@interface LBCameraBridge : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate>
@property (nonatomic, strong) AVCaptureSession *session;
@property (nonatomic, strong) AVCaptureVideoDataOutput *output;
@property (nonatomic, strong) AVCaptureDevice *activeDevice;
@property (nonatomic, strong) AVCaptureDeviceInput *activeInput;
@property (nonatomic, strong) dispatch_queue_t sessionQueue;
@property (nonatomic, strong) dispatch_queue_t sampleQueue;
@property (nonatomic, assign) BOOL outputAdded;
@property (nonatomic, assign) int32_t availability; // 0=starting, 1=ready, 2=denied, 3=unavailable, 4=failed
@property (nonatomic, assign) int32_t wakeFd;
@property (nonatomic, assign) uint64_t frameSeq;
@property (nonatomic, assign) int32_t frameW;
@property (nonatomic, assign) int32_t frameH;
@property (nonatomic, assign) uint8_t *frameRGBA;
@property (nonatomic, assign) size_t frameCap;
@property (nonatomic, assign) BOOL savedCenterStageValid;
@property (nonatomic, assign) BOOL savedCenterStageEnabled;
@property (nonatomic, assign) AVCaptureCenterStageControlMode savedCenterStageMode;
@end

@implementation LBCameraBridge

+ (instancetype)shared {
    static LBCameraBridge *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        inst = [[LBCameraBridge alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _session = [[AVCaptureSession alloc] init];
        _output = [[AVCaptureVideoDataOutput alloc] init];
        _sessionQueue = dispatch_queue_create("app.loyaltybase.camera.session", DISPATCH_QUEUE_SERIAL);
        _sampleQueue = dispatch_queue_create("app.loyaltybase.camera.samples", DISPATCH_QUEUE_SERIAL);
        _wakeFd = -1;
        _availability = 0;
    }
    return self;
}

- (void)dealloc {
    if (_frameRGBA) free(_frameRGBA);
}

- (void)signalWake {
    int32_t fd = -1;
    @synchronized(self) { fd = self.wakeFd; }
    if (fd >= 0) {
        uint8_t b = 1;
        ssize_t _ = write(fd, &b, 1);
        (void)_;
    }
}

- (void)startWithPreferredId:(NSString *)preferred wakeFd:(int32_t)wakeFd {
    @synchronized(self) {
        self.wakeFd = wakeFd;
        self.availability = 0;
    }
    dispatch_async(self.sessionQueue, ^{
        AVAuthorizationStatus st = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
        if (st == AVAuthorizationStatusAuthorized) {
            [self configureAndRunPreferred:preferred];
        } else if (st == AVAuthorizationStatusNotDetermined) {
            [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {
                dispatch_async(self.sessionQueue, ^{
                    if (granted) {
                        [self configureAndRunPreferred:preferred];
                    } else {
                        @synchronized(self) { self.availability = 2; }
                        [self signalWake];
                    }
                });
            }];
        } else {
            @synchronized(self) { self.availability = 2; }
            [self signalWake];
        }
    });
}

- (void)selectDevice:(NSString *)devId {
    dispatch_async(self.sessionQueue, ^{
        [self configureAndRunPreferred:devId];
    });
}

- (void)stop {
    @synchronized(self) {
        self.wakeFd = -1;
    }
    dispatch_async(self.sessionQueue, ^{
        if (self.session.isRunning) {
            [self.session stopRunning];
        }
        [self.output setSampleBufferDelegate:nil queue:nil];
        if (self.savedCenterStageValid) {
            AVCaptureDevice.centerStageControlMode = self.savedCenterStageMode;
            if (self.savedCenterStageMode != AVCaptureCenterStageControlModeUser) {
                AVCaptureDevice.centerStageEnabled = self.savedCenterStageEnabled;
            }
            self.savedCenterStageValid = NO;
        }
    });
}

- (void)configureAndRunPreferred:(NSString *)preferred {
    NSArray<AVCaptureDevice *> *devices = lb_discover_cameras();
    if (devices.count == 0) {
        @synchronized(self) { self.availability = 3; }
        [self signalWake];
        return;
    }

    NSMutableArray<AVCaptureDevice *> *ordered = [NSMutableArray array];
    if (preferred.length > 0) {
        for (AVCaptureDevice *d in devices) {
            if ([d.uniqueID isEqualToString:preferred]) {
                [ordered addObject:d];
                break;
            }
        }
    }
    for (AVCaptureDevice *d in devices) {
        if (![ordered containsObject:d]) [ordered addObject:d];
    }

    for (AVCaptureDevice *dev in ordered) {
        if ([self tryStartDevice:dev]) {
            return;
        }
    }
    @synchronized(self) { self.availability = 4; }
    [self signalWake];
}

- (BOOL)tryStartDevice:(AVCaptureDevice *)dev {
    BOOL needsReconfig = ![self.activeDevice.uniqueID isEqualToString:dev.uniqueID] || !self.outputAdded;
    if (needsReconfig) {
        [self.session beginConfiguration];
        if ([self.session canSetSessionPreset:AVCaptureSessionPresetHigh]) {
            self.session.sessionPreset = AVCaptureSessionPresetHigh;
        }
        if (self.activeInput) {
            [self.session removeInput:self.activeInput];
            self.activeInput = nil;
            self.activeDevice = nil;
        }
        NSError *err = nil;
        AVCaptureDeviceInput *input = [AVCaptureDeviceInput deviceInputWithDevice:dev error:&err];
        if (!input || err || ![self.session canAddInput:input]) {
            [self.session commitConfiguration];
            return NO;
        }
        [self.session addInput:input];
        self.activeInput = input;
        self.activeDevice = dev;

        if (!self.outputAdded) {
            if (![self.session canAddOutput:self.output]) {
                [self.session commitConfiguration];
                return NO;
            }
            self.output.videoSettings = @{
                (NSString *)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)
            };
            self.output.alwaysDiscardsLateVideoFrames = YES;
            [self.session addOutput:self.output];
            self.outputAdded = YES;
        }

        if ([self.session canSetSessionPreset:AVCaptureSessionPreset3840x2160]) {
            self.session.sessionPreset = AVCaptureSessionPreset3840x2160;
        } else if ([self.session canSetSessionPreset:AVCaptureSessionPreset1920x1080]) {
            self.session.sessionPreset = AVCaptureSessionPreset1920x1080;
        } else if ([self.session canSetSessionPreset:AVCaptureSessionPreset1280x720]) {
            self.session.sessionPreset = AVCaptureSessionPreset1280x720;
        }

        AVCaptureConnection *conn = [self.output connectionWithMediaType:AVMediaTypeVideo];
        if (conn && conn.isVideoMirroringSupported) {
            conn.automaticallyAdjustsVideoMirroring = NO;
            conn.videoMirrored = NO;
        }
        [self.session commitConfiguration];

        if ([dev lockForConfiguration:nil]) {
            CGPoint center = CGPointMake(0.5, 0.5);
            if (dev.isFocusPointOfInterestSupported) dev.focusPointOfInterest = center;
            if ([dev isFocusModeSupported:AVCaptureFocusModeContinuousAutoFocus]) dev.focusMode = AVCaptureFocusModeContinuousAutoFocus;
            if (dev.isExposurePointOfInterestSupported) dev.exposurePointOfInterest = center;
            if ([dev isExposureModeSupported:AVCaptureExposureModeContinuousAutoExposure]) dev.exposureMode = AVCaptureExposureModeContinuousAutoExposure;
            if ([dev isWhiteBalanceModeSupported:AVCaptureWhiteBalanceModeContinuousAutoWhiteBalance]) dev.whiteBalanceMode = AVCaptureWhiteBalanceModeContinuousAutoWhiteBalance;
            [dev unlockForConfiguration];
        }
    }

    if (dev.activeFormat.isCenterStageSupported) {
        if (!self.savedCenterStageValid) {
            self.savedCenterStageMode = AVCaptureDevice.centerStageControlMode;
            self.savedCenterStageEnabled = AVCaptureDevice.isCenterStageEnabled;
            self.savedCenterStageValid = YES;
        }
        AVCaptureDevice.centerStageControlMode = AVCaptureCenterStageControlModeCooperative;
        AVCaptureDevice.centerStageEnabled = NO;
    }

    [self.output setSampleBufferDelegate:self queue:self.sampleQueue];
    if (!self.session.isRunning) {
        [self.session startRunning];
    }
    if (!self.session.isRunning) return NO;

    @synchronized(self) { self.availability = 1; }
    [self signalWake];
    return YES;
}

- (void)captureOutput:(AVCaptureOutput *)output didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer fromConnection:(AVCaptureConnection *)connection {
    CVImageBufferRef buf = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (!buf) return;
    CVPixelBufferLockBaseAddress(buf, kCVPixelBufferLock_ReadOnly);
    size_t w = CVPixelBufferGetWidth(buf);
    size_t h = CVPixelBufferGetHeight(buf);
    size_t bpr = CVPixelBufferGetBytesPerRow(buf);
    const uint8_t *base = (const uint8_t *)CVPixelBufferGetBaseAddress(buf);
    if (base && w > 0 && h > 0) {
        size_t needed = w * h * 4;
        @synchronized(self) {
            if (self.frameCap < needed) {
                uint8_t *nb = (uint8_t *)realloc(self.frameRGBA, needed);
                if (nb) {
                    self.frameRGBA = nb;
                    self.frameCap = needed;
                }
            }
            if (self.frameRGBA && self.frameCap >= needed) {
                for (size_t y = 0; y < h; y++) {
                    const uint8_t *src = base + y * bpr;
                    uint8_t *dst = self.frameRGBA + y * w * 4;
                    for (size_t x = 0; x < w; x++) {
                        // BGRA -> RGBA
                        dst[x * 4 + 0] = src[x * 4 + 2];
                        dst[x * 4 + 1] = src[x * 4 + 1];
                        dst[x * 4 + 2] = src[x * 4 + 0];
                        dst[x * 4 + 3] = 255;
                    }
                }
                self.frameW = (int32_t)w;
                self.frameH = (int32_t)h;
                self.frameSeq += 1;
            }
        }
        [self signalWake];
    }
    CVPixelBufferUnlockBaseAddress(buf, kCVPixelBufferLock_ReadOnly);
}

@end

int32_t lb_camera_list_devices(uint64_t *out_meta, size_t meta_len) {
    @autoreleasepool {
        NSArray<AVCaptureDevice *> *devs = lb_discover_cameras();
        NSMutableArray *arr = [NSMutableArray arrayWithCapacity:devs.count];
        for (AVCaptureDevice *d in devs) {
            [arr addObject:lb_camera_option_dict(d)];
        }
        return lb_cam_return_json(arr, out_meta, meta_len);
    }
}

int32_t lb_camera_start(const uint8_t *preferred_id, size_t preferred_len, int32_t wake_fd) {
    @autoreleasepool {
        NSString *pref = @"";
        if (preferred_id && preferred_len > 0) {
            pref = [[NSString alloc] initWithBytes:preferred_id length:preferred_len encoding:NSUTF8StringEncoding] ?: @"";
        }
        [[LBCameraBridge shared] startWithPreferredId:pref wakeFd:wake_fd];
        return 0;
    }
}

int32_t lb_camera_select_device(const uint8_t *device_id, size_t len) {
    @autoreleasepool {
        if (!device_id || len == 0) return -1;
        NSString *did = [[NSString alloc] initWithBytes:device_id length:len encoding:NSUTF8StringEncoding];
        if (!did) return -1;
        [[LBCameraBridge shared] selectDevice:did];
        return 0;
    }
}

void lb_camera_stop(void) {
    @autoreleasepool {
        [[LBCameraBridge shared] stop];
    }
}

int32_t lb_camera_poll_state(uint64_t *out_meta, size_t meta_len) {
    @autoreleasepool {
        LBCameraBridge *cam = [LBCameraBridge shared];
        int32_t avail = 0;
        AVCaptureDevice *dev = nil;
        @synchronized(cam) {
            avail = cam.availability;
            dev = cam.activeDevice;
        }
        BOOL adjusting = NO;
        if (dev) {
            adjusting = dev.isAdjustingFocus || dev.isAdjustingExposure || dev.isAdjustingWhiteBalance;
        }
        NSMutableDictionary *st = [NSMutableDictionary dictionaryWithDictionary:@{
            @"availability" : @(avail),
            @"isAdjusting" : @(adjusting),
        }];
        if (dev) {
            st[@"activeDevice"] = lb_camera_option_dict(dev);
        }
        return lb_cam_return_json(st, out_meta, meta_len);
    }
}

int32_t lb_camera_copy_latest_frame(uint64_t last_seq, uint64_t *out_meta, size_t meta_len) {
    @autoreleasepool {
        if (!out_meta || meta_len < 5) return -1;
        LBCameraBridge *cam = [LBCameraBridge shared];
        @synchronized(cam) {
            if (cam.frameSeq == 0 || cam.frameSeq == last_seq || !cam.frameRGBA || cam.frameW <= 0 || cam.frameH <= 0) {
                return 0;
            }
            size_t total = (size_t)cam.frameW * (size_t)cam.frameH * 4;
            uint8_t *copy = (uint8_t *)malloc(total);
            if (!copy) return -1;
            memcpy(copy, cam.frameRGBA, total);
            out_meta[0] = (uint64_t)(uintptr_t)copy;
            out_meta[1] = (uint64_t)total;
            out_meta[2] = (uint64_t)cam.frameW;
            out_meta[3] = (uint64_t)cam.frameH;
            out_meta[4] = cam.frameSeq;
            return 1;
        }
    }
}
