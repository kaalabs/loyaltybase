#import "lb_platform.h"

#import <CoreGraphics/CoreGraphics.h>
#import <CoreImage/CoreImage.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <Vision/Vision.h>
#import <stdlib.h>
#import <string.h>

void lb_free_bytes(uint64_t addr) {
    if (addr != 0) {
        free((void *)(uintptr_t)addr);
    }
}

int32_t lb_read_and_free_buf(uint64_t addr, uint8_t *dst, size_t dst_len) {
    if (addr == 0) return -1;
    void *src = (void *)(uintptr_t)addr;
    if (dst && dst_len > 0) {
        memcpy(dst, src, dst_len);
    }
    free(src);
    return 0;
}

static int32_t lb_return_nsdata(NSData *data, uint64_t *out_meta, size_t meta_len) {
    if (!data || !out_meta || meta_len < 2) return -1;
    size_t n = data.length;
    uint8_t *buf = (uint8_t *)malloc(n > 0 ? n : 1);
    if (!buf) return -1;
    if (n > 0) {
        memcpy(buf, data.bytes, n);
    }
    out_meta[0] = (uint64_t)(uintptr_t)buf;
    out_meta[1] = (uint64_t)n;
    return 0;
}

static int32_t lb_return_json(id obj, uint64_t *out_meta, size_t meta_len) {
    if (!obj) return -1;
    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:obj options:0 error:&err];
    if (!data || err) return -1;
    return lb_return_nsdata(data, out_meta, meta_len);
}

static CGColorSpaceRef lb_srgb_space(void) {
    static CGColorSpaceRef space = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (!space) space = CGColorSpaceCreateDeviceRGB();
    });
    return space;
}

static CGImageRef lb_cgimage_from_rgba(const uint8_t *rgba, size_t len, int32_t w, int32_t h) {
    if (!rgba || w <= 0 || h <= 0) return NULL;
    size_t expected = (size_t)w * (size_t)h * 4;
    if (len < expected) return NULL;
    // Copy into CFData and premultiply alpha for CoreGraphics compatibility.
    NSMutableData *pm = [NSMutableData dataWithLength:expected];
    uint8_t *dst = (uint8_t *)pm.mutableBytes;
    for (size_t i = 0; i < expected; i += 4) {
        uint32_t a = rgba[i + 3];
        if (a == 255) {
            dst[i] = rgba[i];
            dst[i + 1] = rgba[i + 1];
            dst[i + 2] = rgba[i + 2];
            dst[i + 3] = 255;
        } else if (a == 0) {
            dst[i] = dst[i + 1] = dst[i + 2] = dst[i + 3] = 0;
        } else {
            dst[i] = (uint8_t)((rgba[i] * a + 127) / 255);
            dst[i + 1] = (uint8_t)((rgba[i + 1] * a + 127) / 255);
            dst[i + 2] = (uint8_t)((rgba[i + 2] * a + 127) / 255);
            dst[i + 3] = (uint8_t)a;
        }
    }
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)pm);
    if (!provider) return NULL;
    CGImageRef img = CGImageCreate(
        (size_t)w,
        (size_t)h,
        8,
        32,
        (size_t)w * 4,
        lb_srgb_space(),
        (CGBitmapInfo)(kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast),
        provider,
        NULL,
        true,
        kCGRenderingIntentDefault
    );
    CGDataProviderRelease(provider);
    return img;
}

int32_t lb_imageio_decode_rgba(const uint8_t *data, size_t len, uint64_t *out_meta, size_t meta_len) {
    @autoreleasepool {
        if (!data || len == 0 || !out_meta || meta_len < 4) return -1;
        NSData *nsData = [NSData dataWithBytesNoCopy:(void *)data length:len freeWhenDone:NO];
        CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)nsData, NULL);
        if (!src) return -1;
        NSDictionary *opts = @{
            (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
            (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform : @YES,
            (__bridge NSString *)kCGImageSourceShouldCacheImmediately : @YES,
        };
        CGImageRef img = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
        if (!img) {
            img = CGImageSourceCreateImageAtIndex(src, 0, NULL);
        }
        CFRelease(src);
        if (!img) return -1;

        size_t w = CGImageGetWidth(img);
        size_t h = CGImageGetHeight(img);
        if (w == 0 || h == 0 || w > 16384 || h > 16384) {
            CGImageRelease(img);
            return -1;
        }
        size_t total = w * h * 4;
        uint8_t *buf = (uint8_t *)calloc(total, 1);
        if (!buf) {
            CGImageRelease(img);
            return -1;
        }
        CGContextRef ctx = CGBitmapContextCreate(
            buf,
            w,
            h,
            8,
            w * 4,
            lb_srgb_space(),
            (CGBitmapInfo)(kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast)
        );
        if (!ctx) {
            free(buf);
            CGImageRelease(img);
            return -1;
        }
        CGContextDrawImage(ctx, CGRectMake(0, 0, (CGFloat)w, (CGFloat)h), img);
        CGContextRelease(ctx);
        CGImageRelease(img);

        // Unpremultiply alpha to straight RGBA8
        for (size_t i = 0; i < total; i += 4) {
            uint32_t a = buf[i + 3];
            if (a > 0 && a < 255) {
                uint32_t r = (buf[i] * 255 + a / 2) / a;
                uint32_t g = (buf[i + 1] * 255 + a / 2) / a;
                uint32_t b = (buf[i + 2] * 255 + a / 2) / a;
                buf[i] = (uint8_t)(r > 255 ? 255 : r);
                buf[i + 1] = (uint8_t)(g > 255 ? 255 : g);
                buf[i + 2] = (uint8_t)(b > 255 ? 255 : b);
            }
        }
        out_meta[0] = (uint64_t)(uintptr_t)buf;
        out_meta[1] = (uint64_t)total;
        out_meta[2] = (uint64_t)w;
        out_meta[3] = (uint64_t)h;
        return 0;
    }
}

int32_t lb_imageio_encode_png(const uint8_t *rgba, size_t len, int32_t w, int32_t h, uint64_t *out_meta, size_t meta_len) {
    @autoreleasepool {
        CGImageRef img = lb_cgimage_from_rgba(rgba, len, w, h);
        if (!img) return -1;
        NSMutableData *out = [NSMutableData data];
        CGImageDestinationRef dest = CGImageDestinationCreateWithData(
            (__bridge CFMutableDataRef)out,
            (__bridge CFStringRef)UTTypePNG.identifier,
            1,
            NULL
        );
        if (!dest) {
            CGImageRelease(img);
            return -1;
        }
        CGImageDestinationAddImage(dest, img, NULL);
        BOOL ok = CGImageDestinationFinalize(dest);
        CFRelease(dest);
        CGImageRelease(img);
        if (!ok) return -1;
        return lb_return_nsdata(out, out_meta, meta_len);
    }
}

static int lb_symbology_priority(VNBarcodeSymbology sym) {
    if ([sym isEqualToString:VNBarcodeSymbologyEAN13]) return 0;
    if ([sym isEqualToString:VNBarcodeSymbologyCode128]) return 1;
    if ([sym isEqualToString:VNBarcodeSymbologyEAN8] || [sym isEqualToString:VNBarcodeSymbologyUPCE]) return 2;
    if ([sym isEqualToString:VNBarcodeSymbologyCode39] ||
        [sym isEqualToString:VNBarcodeSymbologyCode93] ||
        [sym isEqualToString:VNBarcodeSymbologyI2of5] ||
        [sym isEqualToString:VNBarcodeSymbologyITF14] ||
        [sym isEqualToString:VNBarcodeSymbologyCodabar]) return 3;
    if ([sym isEqualToString:VNBarcodeSymbologyQR]) return 4;
    return 5;
}

int32_t lb_vision_locate_barcodes(const uint8_t *rgba, size_t len, int32_t w, int32_t h, uint64_t *out_meta, size_t meta_len) {
    @autoreleasepool {
        CGImageRef img = lb_cgimage_from_rgba(rgba, len, w, h);
        if (!img) return -1;

        VNDetectBarcodesRequest *req = [[VNDetectBarcodesRequest alloc] init];
        req.symbologies = @[
            VNBarcodeSymbologyEAN13,
            VNBarcodeSymbologyCode128,
            VNBarcodeSymbologyUPCE,
            VNBarcodeSymbologyEAN8,
            VNBarcodeSymbologyCode39,
            VNBarcodeSymbologyCode93,
            VNBarcodeSymbologyI2of5,
            VNBarcodeSymbologyITF14,
            VNBarcodeSymbologyCodabar,
            VNBarcodeSymbologyQR,
            VNBarcodeSymbologyPDF417,
            VNBarcodeSymbologyAztec,
            VNBarcodeSymbologyDataMatrix,
        ];

        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:img options:@{}];
        NSError *err = nil;
        [handler performRequests:@[req] error:&err];
        CGImageRelease(img);
        if (err) {
            return lb_return_json(@[], out_meta, meta_len);
        }

        NSArray<VNBarcodeObservation *> *results = req.results ?: @[];
        NSArray<VNBarcodeObservation *> *sorted = [results sortedArrayUsingComparator:^NSComparisonResult(VNBarcodeObservation *a, VNBarcodeObservation *b) {
            int pa = lb_symbology_priority(a.symbology);
            int pb = lb_symbology_priority(b.symbology);
            if (pa < pb) return NSOrderedAscending;
            if (pa > pb) return NSOrderedDescending;
            return NSOrderedSame;
        }];

        NSMutableArray *hits = [NSMutableArray array];
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        double imgW = (double)w;
        double imgH = (double)h;

        for (VNBarcodeObservation *obs in sorted) {
            NSString *raw = [obs.payloadStringValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (!raw || raw.length == 0) continue;
            if ([seen containsObject:raw]) continue;
            [seen addObject:raw];

            BOOL isQR = [obs.symbology isEqualToString:VNBarcodeSymbologyQR];
            CGRect box = obs.boundingBox;
            double bx = box.origin.x * imgW;
            double by = (1.0 - box.origin.y - box.size.height) * imgH;
            double bw = box.size.width * imgW;
            double bh = box.size.height * imgH;

            [hits addObject:@{
                @"payload" : raw,
                @"template" : isQR ? @"qrCode" : @"barcode",
                @"x" : @(bx),
                @"y" : @(by),
                @"w" : @(bw),
                @"h" : @(bh),
                @"tlx" : @(obs.topLeft.x * imgW),
                @"tly" : @((1.0 - obs.topLeft.y) * imgH),
                @"trx" : @(obs.topRight.x * imgW),
                @"try" : @((1.0 - obs.topRight.y) * imgH),
                @"brx" : @(obs.bottomRight.x * imgW),
                @"bry" : @((1.0 - obs.bottomRight.y) * imgH),
                @"blx" : @(obs.bottomLeft.x * imgW),
                @"bly" : @((1.0 - obs.bottomLeft.y) * imgH),
            }];
        }

        return lb_return_json(hits, out_meta, meta_len);
    }
}

static CIDetector *lb_shared_rect_detector(void) {
    static CIDetector *detector = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CIContext *ctx = [CIContext contextWithOptions:@{ kCIContextCacheIntermediates : @NO }];
        detector = [CIDetector detectorOfType:CIDetectorTypeRectangle
                                      context:ctx
                                      options:@{ CIDetectorAccuracy : CIDetectorAccuracyHigh }];
    });
    return detector;
}

int32_t lb_vision_detect_outlines(const uint8_t *rgba, size_t len, int32_t w, int32_t h, uint64_t *out_meta, size_t meta_len) {
    @autoreleasepool {
        CGImageRef img = lb_cgimage_from_rgba(rgba, len, w, h);
        if (!img) return -1;

        double imgW = (double)w;
        double imgH = (double)h;
        NSMutableArray *outlines = [NSMutableArray array];

        VNDetectDocumentSegmentationRequest *docReq = [[VNDetectDocumentSegmentationRequest alloc] init];
        VNDetectRectanglesRequest *rectReq = [[VNDetectRectanglesRequest alloc] init];
        rectReq.minimumAspectRatio = 0.45f;
        rectReq.maximumAspectRatio = 1.0f;
        rectReq.minimumSize = 0.18f;
        rectReq.maximumObservations = 6;
        rectReq.minimumConfidence = 0.4f;
        rectReq.quadratureTolerance = 25.0f;

        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:img options:@{}];
        NSError *err = nil;
        if ([handler performRequests:@[docReq, rectReq] error:&err]) {
            NSMutableArray<VNRectangleObservation *> *obsList = [NSMutableArray array];
            if (docReq.results) [obsList addObjectsFromArray:docReq.results];
            if (rectReq.results) [obsList addObjectsFromArray:rectReq.results];
            for (VNRectangleObservation *obs in obsList) {
                if (obs.confidence < 0.2f) continue;
                [outlines addObject:@{
                    @"tlx" : @(obs.topLeft.x * imgW),
                    @"tly" : @((1.0 - obs.topLeft.y) * imgH),
                    @"trx" : @(obs.topRight.x * imgW),
                    @"try" : @((1.0 - obs.topRight.y) * imgH),
                    @"brx" : @(obs.bottomRight.x * imgW),
                    @"bry" : @((1.0 - obs.bottomRight.y) * imgH),
                    @"blx" : @(obs.bottomLeft.x * imgW),
                    @"bly" : @((1.0 - obs.bottomLeft.y) * imgH),
                }];
            }
        }

        // Also run Core Image rectangle detector as in Swift CardOutline.swift
        CIImage *ci = [CIImage imageWithCGImage:img];
        CIDetector *detector = lb_shared_rect_detector();
        if (detector && ci) {
            @synchronized(detector) {
                NSArray<CIFeature *> *features = [detector featuresInImage:ci options:@{
                    CIDetectorAspectRatio : @(85.60 / 53.98),
                    CIDetectorFocalLength : @0,
                }];
                for (CIFeature *f in features) {
                    if (![f isKindOfClass:[CIRectangleFeature class]]) continue;
                    CIRectangleFeature *r = (CIRectangleFeature *)f;
                    [outlines addObject:@{
                        @"tlx" : @(r.topLeft.x),
                        @"tly" : @(imgH - r.topLeft.y),
                        @"trx" : @(r.topRight.x),
                        @"try" : @(imgH - r.topRight.y),
                        @"brx" : @(r.bottomRight.x),
                        @"bry" : @(imgH - r.bottomRight.y),
                        @"blx" : @(r.bottomLeft.x),
                        @"bly" : @(imgH - r.bottomLeft.y),
                    }];
                }
            }
        }

        CGImageRelease(img);
        return lb_return_json(outlines, out_meta, meta_len);
    }
}

int32_t lb_vision_recognize_text(const uint8_t *rgba, size_t len, int32_t w, int32_t h, uint64_t *out_meta, size_t meta_len) {
    @autoreleasepool {
        CGImageRef img = lb_cgimage_from_rgba(rgba, len, w, h);
        if (!img) return -1;

        VNRecognizeTextRequest *req = [[VNRecognizeTextRequest alloc] init];
        req.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
        req.usesLanguageCorrection = YES;

        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:img options:@{}];
        NSError *err = nil;
        [handler performRequests:@[req] error:&err];
        CGImageRelease(img);

        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        if (!err && req.results) {
            for (VNRecognizedTextObservation *obs in req.results) {
                VNRecognizedText *top = [obs topCandidates:1].firstObject;
                if (top && top.string.length > 0) {
                    [lines addObject:top.string];
                }
            }
        }
        return lb_return_json(lines, out_meta, meta_len);
    }
}
