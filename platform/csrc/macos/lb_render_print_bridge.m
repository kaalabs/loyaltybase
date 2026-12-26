#import "lb_platform.h"

#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import <Foundation/Foundation.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

static CGColorSpaceRef lb_rp_srgb(void) {
    static CGColorSpaceRef cs = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (!cs) cs = CGColorSpaceCreateDeviceRGB();
    });
    return cs;
}

static CGColorSpaceRef lb_rp_gray(void) {
    static CGColorSpaceRef cs = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cs = CGColorSpaceCreateDeviceGray();
    });
    return cs;
}

static CGColorRef lb_gray_white(void) {
    static CGColorRef c = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CGFloat comps[2] = {1.0, 1.0};
        c = CGColorCreate(lb_rp_gray(), comps);
    });
    return c;
}

static CGColorRef lb_gray_black(void) {
    static CGColorRef c = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CGFloat comps[2] = {0.0, 1.0};
        c = CGColorCreate(lb_rp_gray(), comps);
    });
    return c;
}

static CGImageRef lb_rp_cgimage_from_rgba(const uint8_t *rgba, size_t len, int32_t w, int32_t h) {
    if (!rgba || w <= 0 || h <= 0) return NULL;
    size_t expected = (size_t)w * (size_t)h * 4;
    if (len < expected) return NULL;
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
        lb_rp_srgb(),
        (CGBitmapInfo)(kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast),
        provider,
        NULL,
        true,
        kCGRenderingIntentDefault
    );
    CGDataProviderRelease(provider);
    return img;
}

static CTFontRef lb_make_font(double capHeightMM, BOOL semibold, BOOL monospaced, CGFloat scaleY) {
    CGFloat targetCap = (CGFloat)capHeightMM * scaleY;
    if (targetCap < 0.5) targetCap = 0.5;
    CGFloat probeSize = 100.0;
    CTFontRef probe = NULL;
    if (monospaced) {
        probe = CTFontCreateWithName(CFSTR("Menlo"), probeSize, NULL);
    } else {
        CTFontRef sys = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, probeSize, NULL);
        if (sys) {
            if (semibold) {
                NSDictionary *traits = @{ (__bridge NSString *)kCTFontWeightTrait : @(0.3) };
                NSDictionary *attrs = @{ (__bridge NSString *)kCTFontTraitsAttribute : traits };
                CTFontDescriptorRef origDesc = CTFontCopyFontDescriptor(sys);
                CTFontDescriptorRef newDesc = CTFontDescriptorCreateCopyWithAttributes(origDesc, (__bridge CFDictionaryRef)attrs);
                probe = CTFontCreateWithFontDescriptor(newDesc, probeSize, NULL);
                CFRelease(origDesc);
                CFRelease(newDesc);
                CFRelease(sys);
            } else {
                probe = sys;
            }
        } else {
            probe = CTFontCreateWithName(semibold ? CFSTR("Helvetica-Bold") : CFSTR("Helvetica"), probeSize, NULL);
        }
    }
    CGFloat measured = CTFontGetCapHeight(probe);
    CGFloat ratio = measured > 0 ? (measured / probeSize) : 0.7;
    CTFontRef out = CTFontCreateCopyWithAttributes(probe, targetCap / ratio, NULL, NULL);
    CFRelease(probe);
    return out;
}

static double lb_text_width_mm(NSString *str, double capHeightMM, BOOL semibold, BOOL monospaced, CGFloat scaleY) {
    if (!str || str.length == 0 || scaleY <= 0) return 0.0;
    CTFontRef f = lb_make_font(capHeightMM, semibold, monospaced, scaleY);
    NSDictionary *attrs = @{ (__bridge NSString *)kCTFontAttributeName : (__bridge id)f };
    NSAttributedString *attr = [[NSAttributedString alloc] initWithString:str attributes:attrs];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)attr);
    double w = (double)CTLineGetTypographicBounds(line, NULL, NULL, NULL) / (double)scaleY;
    CFRelease(line);
    CFRelease(f);
    return w;
}

static void lb_draw_line(NSString *str, CGFloat x, CGFloat baseline, double capHeightMM, BOOL semibold, BOOL monospaced, CGColorRef color, CGFloat scaleY, CGContextRef ctx) {
    if (!str || str.length == 0) return;
    CTFontRef f = lb_make_font(capHeightMM, semibold, monospaced, scaleY);
    NSDictionary *attrs = @{
        (__bridge NSString *)kCTFontAttributeName : (__bridge id)f,
        (__bridge NSString *)kCTForegroundColorAttributeName : (__bridge id)color,
    };
    NSAttributedString *attr = [[NSAttributedString alloc] initWithString:str attributes:attrs];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)attr);
    CGContextSetTextMatrix(ctx, CGAffineTransformIdentity);
    CGContextSetTextPosition(ctx, x, baseline);
    CTLineDraw(line, ctx);
    CFRelease(line);
    CFRelease(f);
}

static NSString *lb_fit_member_name(NSString *raw, double capMM, double limitMM, CGFloat scaleY) {
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0 || limitMM <= 0) return @"";
    if (lb_text_width_mm(trimmed, capMM, YES, NO, scaleY) <= limitMM) return trimmed;
    NSString *ell = @"\u2026";
    if (lb_text_width_mm(ell, capMM, YES, NO, scaleY) > limitMM) return @"";
    NSUInteger len = trimmed.length;
    NSUInteger lo = 0, hi = len;
    NSString *best = ell;
    while (lo <= hi) {
        NSUInteger mid = (lo + hi) / 2;
        NSRange range = [trimmed rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, mid)];
        NSString *prefix = [[trimmed substringToIndex:NSMaxRange(range)] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSString *cand = [prefix stringByAppendingString:ell];
        if (lb_text_width_mm(cand, capMM, YES, NO, scaleY) <= limitMM) {
            best = cand;
            lo = mid + 1;
        } else {
            if (mid == 0) break;
            hi = mid - 1;
        }
    }
    return best;
}

static NSString *lb_middle_truncate(NSString *text, double capMM, double limitMM, CGFloat scaleY) {
    if (limitMM <= 0) return @"";
    if (lb_text_width_mm(text, capMM, NO, YES, scaleY) <= limitMM) return text;
    NSUInteger count = text.length;
    if (count <= 2) return @"\u2026";
    NSUInteger lo = 1, hi = count - 1;
    NSString *best = @"\u2026";
    while (lo <= hi) {
        NSUInteger keep = (lo + hi) / 2;
        NSUInteger head = (keep + 1) / 2;
        NSUInteger tail = keep - head;
        NSString *cand = [NSString stringWithFormat:@"%@\u2026%@",
            [text substringToIndex:head],
            tail > 0 ? [text substringFromIndex:(count - tail)] : @""];
        if (lb_text_width_mm(cand, capMM, NO, YES, scaleY) <= limitMM) {
            best = cand;
            lo = keep + 1;
        } else {
            if (keep == 0) break;
            hi = keep - 1;
        }
    }
    return best;
}

static void lb_draw_artwork_aspect_fill(CGImageRef image, CGRect rect, CGContextRef ctx) {
    if (rect.size.width <= 0 || rect.size.height <= 0 || !image) return;
    size_t iw = CGImageGetWidth(image);
    size_t ih = CGImageGetHeight(image);
    if (iw == 0 || ih == 0) return;
    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx, rect);
    CGContextSetFillColorWithColor(ctx, lb_gray_white());
    CGContextFillRect(ctx, rect);
    CGFloat fill = fmax(rect.size.width / (CGFloat)iw, rect.size.height / (CGFloat)ih);
    CGFloat dw = (CGFloat)iw * fill;
    CGFloat dh = (CGFloat)ih * fill;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGContextDrawImage(ctx, CGRectMake(CGRectGetMidX(rect) - dw / 2.0, CGRectGetMidY(rect) - dh / 2.0, dw, dh), image);
    CGContextRestoreGState(ctx);
}

static void lb_draw_scrim(CGContextRef ctx, CGRect rect) {
    if (rect.size.width <= 0 || rect.size.height <= 0) return;
    size_t height = (size_t)fmax(64.0, ceil(rect.size.height * 4.0));
    CGContextRef bmp = CGBitmapContextCreate(
        NULL, 1, height, 8, 4, lb_rp_srgb(),
        (CGBitmapInfo)(kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast)
    );
    if (!bmp) return;
    CGFloat comps[8] = {0, 0, 0, 0.55, 0, 0, 0, 0.0};
    CGFloat locs[2] = {0.0, 1.0};
    CGGradientRef grad = CGGradientCreateWithColorComponents(lb_rp_srgb(), comps, locs, 2);
    if (grad) {
        CGContextDrawLinearGradient(bmp, grad, CGPointMake(0.5, 0.0), CGPointMake(0.5, (CGFloat)height), 0);
        CGGradientRelease(grad);
    }
    CGImageRef strip = CGBitmapContextCreateImage(bmp);
    CGContextRelease(bmp);
    if (strip) {
        CGContextSaveGState(ctx);
        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        CGContextDrawImage(ctx, rect, strip);
        CGContextRestoreGState(ctx);
        CGImageRelease(strip);
    }
}

static void lb_draw_1d_modules(NSString *bits, CGRect barRect, CGFloat bwr, CGContextRef ctx) {
    NSUInteger count = bits.length;
    if (count == 0 || barRect.size.width <= 0 || barRect.size.height <= 0) return;
    CGFloat modW = barRect.size.width / (CGFloat)count;
    CGFloat clamped = fmin(fmax(0.0, bwr), modW * 0.08);
    CGFloat inset = clamped / 2.0;

    CGRect *rects = (CGRect *)malloc(sizeof(CGRect) * (count / 2 + 2));
    if (!rects) return;
    size_t nRects = 0;
    NSInteger runStart = -1;
    for (NSUInteger i = 0; i < count; i++) {
        unichar c = [bits characterAtIndex:i];
        if (c == '1') {
            if (runStart < 0) runStart = (NSInteger)i;
        } else if (runStart >= 0) {
            CGFloat rawW = (CGFloat)((NSInteger)i - runStart) * modW;
            rects[nRects++] = CGRectMake(
                barRect.origin.x + (CGFloat)runStart * modW + inset,
                barRect.origin.y,
                fmax(0.01, rawW - clamped),
                barRect.size.height
            );
            runStart = -1;
        }
    }
    if (runStart >= 0) {
        CGFloat rawW = (CGFloat)((NSInteger)count - runStart) * modW;
        rects[nRects++] = CGRectMake(
            barRect.origin.x + (CGFloat)runStart * modW + inset,
            barRect.origin.y,
            fmax(0.01, rawW - clamped),
            barRect.size.height
        );
    }
    if (nRects > 0) {
        CGContextSaveGState(ctx);
        CGContextSetShouldAntialias(ctx, false);
        CGContextSetFillColorWithColor(ctx, lb_gray_black());
        CGContextFillRects(ctx, rects, nRects);
        CGContextRestoreGState(ctx);
    }
    free(rects);
}

static void lb_draw_qr_matrix(NSString *bits, NSInteger size, CGRect symRect, CGContextRef ctx) {
    if (size <= 0 || (NSInteger)bits.length < size * size || symRect.size.width <= 0 || symRect.size.height <= 0) return;
    CGFloat modW = symRect.size.width / (CGFloat)size;
    CGFloat modH = symRect.size.height / (CGFloat)size;
    size_t cap = (size_t)(size * size);
    CGRect *rects = (CGRect *)malloc(sizeof(CGRect) * cap);
    if (!rects) return;
    size_t nRects = 0;

    for (NSInteger r = 0; r < size; r++) {
        CGFloat y = CGRectGetMaxY(symRect) - (CGFloat)(r + 1) * modH;
        NSInteger runStart = -1;
        for (NSInteger c = 0; c < size; c++) {
            unichar ch = [bits characterAtIndex:(NSUInteger)(r * size + c)];
            if (ch == '1') {
                if (runStart < 0) runStart = c;
            } else if (runStart >= 0) {
                rects[nRects++] = CGRectMake(
                    symRect.origin.x + (CGFloat)runStart * modW,
                    y,
                    (CGFloat)(c - runStart) * modW,
                    modH
                );
                runStart = -1;
            }
        }
        if (runStart >= 0) {
            rects[nRects++] = CGRectMake(
                symRect.origin.x + (CGFloat)runStart * modW,
                y,
                (CGFloat)(size - runStart) * modW,
                modH
            );
        }
    }
    if (nRects > 0) {
        CGContextSaveGState(ctx);
        CGContextSetShouldAntialias(ctx, false);
        CGContextSetFillColorWithColor(ctx, lb_gray_black());
        CGContextFillRects(ctx, rects, nRects);
        CGContextRestoreGState(ctx);
    }
    free(rects);
}

static double lb_num(NSDictionary *d, NSString *key, double fallback) {
    id v = d[key];
    return [v isKindOfClass:[NSNumber class]] ? [v doubleValue] : fallback;
}

static void lb_draw_card_dict(CGImageRef art, NSDictionary *card, NSDictionary *tpl, CGRect rect, BOOL rot180, double bwrMM, CGContextRef ctx) {
    double cardWMM = lb_num(tpl, @"cardWidthMM", 85.60);
    double cardHMM = lb_num(tpl, @"cardHeightMM", 53.98);
    if (rect.size.width <= 0 || rect.size.height <= 0 || cardWMM <= 0 || cardHMM <= 0) return;

    CGContextSaveGState(ctx);
    if (rot180) {
        CGContextConcatCTM(ctx, CGAffineTransformMake(-1, 0, 0, -1, 2.0 * CGRectGetMidX(rect), 2.0 * CGRectGetMidY(rect)));
    }

    CGFloat scaleX = rect.size.width / (CGFloat)cardWMM;
    CGFloat scaleY = rect.size.height / (CGFloat)cardHMM;

    double bandHMM = lb_num(tpl, @"bandHeightMM", 19.0);
    double barcodeHMM = lb_num(tpl, @"barcodeHeightMM", 12.2);
    double barcodeTopPadMM = lb_num(tpl, @"barcodeTopPaddingMM", 1.3);
    double scrimHMM = lb_num(tpl, @"scrimHeightMM", 14.0);
    double idBaseMM = lb_num(tpl, @"identityBaselineOffsetMM", 2.0);
    double idGapMM = lb_num(tpl, @"identityGapMM", 6.0);
    double hInsetMM = lb_num(tpl, @"horizontalInsetMM", 4.0);
    double nameCapMM = lb_num(tpl, @"memberNameCapHeightMM", 2.6);
    double expCapMM = lb_num(tpl, @"expiryCapHeightMM", 2.1);
    double numCapMM = lb_num(tpl, @"displayNumberCapHeightMM", 2.1);
    double numBandHMM = lb_num(tpl, @"displayNumberBandHeightMM", 5.5);
    double qrPanelWMM = lb_num(tpl, @"qrPanelWidthMM", 40.0);
    double qrNumBandHMM = lb_num(tpl, @"qrNumberBandHeightMM", 8.0);
    double qrHInsetMM = lb_num(tpl, @"qrHorizontalInsetMM", 2.5);

    NSString *memberName = [card[@"memberName"] isKindOfClass:[NSString class]] ? card[@"memberName"] : @"";
    NSString *expiry = [card[@"expiryDisplay"] isKindOfClass:[NSString class]] ? card[@"expiryDisplay"] : nil;
    if (expiry && expiry.length == 0) expiry = nil;
    NSString *displayNumber = [card[@"displayNumber"] isKindOfClass:[NSString class]] ? card[@"displayNumber"] : @"";
    BOOL isQR = [card[@"isQR"] boolValue];

    NSDictionary *placements = [card[@"placements"] isKindOfClass:[NSDictionary class]] ? card[@"placements"] : nil;
    NSString *tplID = [tpl[@"id"] isKindOfClass:[NSString class]] ? tpl[@"id"] : nil;
    NSDictionary *placement = (placements && tplID && [placements[tplID] isKindOfClass:[NSDictionary class]]) ? placements[tplID] : card;

    if (!isQR) {
        lb_draw_artwork_aspect_fill(art, rect, ctx);
        CGFloat bandH = (CGFloat)bandHMM * scaleY;
        CGFloat bandTop = rect.origin.y + bandH;
        CGContextSetFillColorWithColor(ctx, lb_gray_white());
        CGContextFillRect(ctx, CGRectMake(rect.origin.x, rect.origin.y, rect.size.width, bandH));

        NSString *bits = [card[@"barcodeBits"] isKindOfClass:[NSString class]] ? card[@"barcodeBits"] : @"";
        double leftQuiet = lb_num(placement, @"leftQuietMM", 0.0);
        double barsW = lb_num(placement, @"barsWidthMM", 0.0);
        if (bits.length > 0 && barsW > 0) {
            CGFloat barsH = (CGFloat)barcodeHMM * scaleY;
            CGFloat barsMaxY = bandTop - (CGFloat)barcodeTopPadMM * scaleY;
            CGRect barRect = CGRectMake(
                rect.origin.x + (CGFloat)leftQuiet * scaleX,
                barsMaxY - barsH,
                (CGFloat)barsW * scaleX,
                barsH
            );
            lb_draw_1d_modules(bits, barRect, (CGFloat)fmax(0.0, bwrMM) * scaleX, ctx);
        }

        lb_draw_scrim(ctx, CGRectMake(rect.origin.x, bandTop, rect.size.width, (CGFloat)scrimHMM * scaleY));
        CGFloat baseline = bandTop + (CGFloat)idBaseMM * scaleY;
        double expWMM = expiry ? lb_text_width_mm(expiry, expCapMM, NO, NO, scaleY) : 0.0;
        double limit = expiry ? (cardWMM - hInsetMM * 2.0 - expWMM - idGapMM) : (cardWMM - hInsetMM * 2.0);
        NSString *fitted = lb_fit_member_name(memberName, nameCapMM, fmax(0.0, limit), scaleY);
        lb_draw_line(fitted, rect.origin.x + (CGFloat)hInsetMM * scaleX, baseline, nameCapMM, YES, NO, lb_gray_white(), scaleY, ctx);
        if (expiry) {
            CGFloat pxW = (CGFloat)expWMM * scaleY;
            lb_draw_line(expiry, CGRectGetMaxX(rect) - (CGFloat)hInsetMM * scaleX - pxW, baseline, expCapMM, NO, NO, lb_gray_white(), scaleY, ctx);
        }

        CGRect numRect = CGRectMake(
            rect.origin.x + (CGFloat)hInsetMM * scaleX,
            rect.origin.y,
            rect.size.width - (CGFloat)(hInsetMM * 2.0) * scaleX,
            (CGFloat)numBandHMM * scaleY
        );
        double cap = numCapMM;
        double maxWMM = fmax(1.0, cardWMM - hInsetMM * 2.0);
        double nw = lb_text_width_mm(displayNumber, cap, NO, YES, scaleY);
        if (nw > maxWMM && nw > 0) {
            cap *= maxWMM / nw;
            nw = maxWMM;
        }
        CGFloat pxW = (CGFloat)nw * scaleY;
        lb_draw_line(displayNumber, CGRectGetMidX(numRect) - pxW / 2.0, CGRectGetMidY(numRect) - (CGFloat)cap * scaleY / 2.0, cap, NO, YES, lb_gray_black(), scaleY, ctx);
    } else {
        double pWMM = fmin(qrPanelWMM, cardWMM * 0.6);
        double artWMM = fmax(0.0, cardWMM - pWMM);
        CGFloat pW = (CGFloat)pWMM * scaleX;
        CGRect artRect = CGRectMake(rect.origin.x, rect.origin.y, fmax(0.0, rect.size.width - pW), rect.size.height);
        CGRect panelRect = CGRectMake(CGRectGetMaxX(artRect), rect.origin.y, pW, rect.size.height);

        CGContextSetFillColorWithColor(ctx, lb_gray_white());
        CGContextFillRect(ctx, rect);
        lb_draw_artwork_aspect_fill(art, artRect, ctx);
        lb_draw_scrim(ctx, CGRectMake(artRect.origin.x, artRect.origin.y, artRect.size.width, (CGFloat)scrimHMM * scaleY));

        CGFloat baseline = artRect.origin.y + (CGFloat)idBaseMM * scaleY;
        double gap = fmin(idGapMM, 4.0);
        double expWMM = expiry ? lb_text_width_mm(expiry, expCapMM, NO, NO, scaleY) : 0.0;
        double limit = expiry ? (artWMM - hInsetMM * 2.0 - expWMM - gap) : (artWMM - hInsetMM * 2.0);
        NSString *fitted = lb_fit_member_name(memberName, nameCapMM, fmax(0.0, limit), scaleY);
        lb_draw_line(fitted, artRect.origin.x + (CGFloat)hInsetMM * scaleX, baseline, nameCapMM, YES, NO, lb_gray_white(), scaleY, ctx);
        if (expiry) {
            CGFloat pxW = (CGFloat)expWMM * scaleY;
            lb_draw_line(expiry, CGRectGetMaxX(artRect) - (CGFloat)hInsetMM * scaleX - pxW, baseline, expCapMM, NO, NO, lb_gray_white(), scaleY, ctx);
        }

        CGContextSetFillColorWithColor(ctx, lb_gray_white());
        CGContextFillRect(ctx, panelRect);

        CGFloat numBandH = (CGFloat)qrNumBandHMM * scaleY;
        CGRect qrRegion = CGRectMake(panelRect.origin.x, panelRect.origin.y + numBandH, panelRect.size.width, fmax(0.0, panelRect.size.height - numBandH));

        NSString *qrBits = [card[@"qrBits"] isKindOfClass:[NSString class]] ? card[@"qrBits"] : @"";
        NSInteger qrSize = (NSInteger)lb_num(card, @"qrSize", 0);
        double symSideMM = lb_num(placement, @"qrSymbolSideMM", 0.0);
        if (qrSize > 0 && symSideMM > 0) {
            CGFloat sw = (CGFloat)symSideMM * scaleX;
            CGFloat sh = (CGFloat)symSideMM * scaleY;
            CGRect symRect = CGRectMake(CGRectGetMidX(qrRegion) - sw / 2.0, CGRectGetMidY(qrRegion) - sh / 2.0, sw, sh);
            lb_draw_qr_matrix(qrBits, qrSize, symRect, ctx);
        }

        CGRect numRect = CGRectMake(
            panelRect.origin.x + (CGFloat)qrHInsetMM * scaleX,
            panelRect.origin.y,
            fmax(0.0, panelRect.size.width - (CGFloat)(qrHInsetMM * 2.0) * scaleX),
            numBandH
        );
        NSString *singleLine = [[[[[displayNumber stringByReplacingOccurrencesOfString:@"\r\n" withString:@" "]
            stringByReplacingOccurrencesOfString:@"\n" withString:@" "]
            stringByReplacingOccurrencesOfString:@"\r" withString:@" "]
            stringByReplacingOccurrencesOfString:@"\t" withString:@" "]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (singleLine.length > 0 && numRect.size.width > 0 && numRect.size.height > 0) {
            double maxWMM = fmax(1.0, pWMM - qrHInsetMM * 2.0);
            double baseCap = numCapMM * 0.85;
            double minCap = fmax(1.1, baseCap * 0.60);
            double cap = baseCap;
            double nw = lb_text_width_mm(singleLine, cap, NO, YES, scaleY);
            if (nw > maxWMM && nw > 0) {
                cap = fmax(minCap, baseCap * (maxWMM / nw));
                nw = lb_text_width_mm(singleLine, cap, NO, YES, scaleY);
            }
            NSString *rendered = singleLine;
            if (nw > maxWMM) {
                rendered = lb_middle_truncate(singleLine, cap, maxWMM, scaleY);
                nw = lb_text_width_mm(rendered, cap, NO, YES, scaleY);
            }
            CGFloat pxW = (CGFloat)nw * scaleY;
            lb_draw_line(rendered, CGRectGetMidX(numRect) - pxW / 2.0, CGRectGetMidY(numRect) - (CGFloat)cap * scaleY / 2.0, cap, NO, YES, lb_gray_black(), scaleY, ctx);
        }
    }

    CGContextRestoreGState(ctx);
}

int32_t lb_render_card_rgba(
    const uint8_t *art_rgba,
    size_t art_len,
    int32_t art_w,
    int32_t art_h,
    const uint8_t *params_json,
    size_t params_len,
    uint64_t *out_meta,
    size_t meta_len
) {
    @autoreleasepool {
        if (!params_json || params_len == 0 || !out_meta || meta_len < 4) return -1;
        NSData *jdata = [NSData dataWithBytesNoCopy:(void *)params_json length:params_len freeWhenDone:NO];
        NSDictionary *params = [NSJSONSerialization JSONObjectWithData:jdata options:0 error:nil];
        if (![params isKindOfClass:[NSDictionary class]]) return -1;

        NSDictionary *tpl = [params[@"template"] isKindOfClass:[NSDictionary class]] ? params[@"template"] : @{};
        double ppm = lb_num(params, @"ppm", 8.0);
        if (!isfinite(ppm) || ppm <= 0) ppm = 1.0;
        double cardWMM = lb_num(tpl, @"cardWidthMM", 85.60);
        double cardHMM = lb_num(tpl, @"cardHeightMM", 53.98);
        size_t w = (size_t)fmax(1.0, round(cardWMM * ppm));
        size_t h = (size_t)fmax(1.0, round(cardHMM * ppm));
        size_t total = w * h * 4;

        uint8_t *buf = (uint8_t *)calloc(total, 1);
        if (!buf) return -1;
        CGContextRef ctx = CGBitmapContextCreate(
            buf, w, h, 8, w * 4, lb_rp_srgb(),
            (CGBitmapInfo)(kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast)
        );
        if (!ctx) {
            free(buf);
            return -1;
        }

        CGImageRef art = lb_rp_cgimage_from_rgba(art_rgba, art_len, art_w, art_h);
        BOOL rot180 = [params[@"rotation180"] boolValue];
        double bwrMM = lb_num(params, @"bwrMM", 0.0);
        lb_draw_card_dict(art, params, tpl, CGRectMake(0, 0, (CGFloat)w, (CGFloat)h), rot180, bwrMM, ctx);
        if (art) CGImageRelease(art);
        CGContextRelease(ctx);

        // Unpremultiply alpha to straight RGBA8 for Blood RgbaImage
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

int32_t lb_current_printer_ppd(uint64_t *out_meta, size_t meta_len) {
    @autoreleasepool {
        if (!out_meta || meta_len < 2) return -1;
        NSPrintInfo *info = [NSPrintInfo sharedPrintInfo];
        NSString *name = info.printer.name ?: @"";
        NSString *type = info.printer.type ?: @"";
        NSString *ppd = @"";

        PMPrintSession session = (PMPrintSession)[info PMPrintSession];
        PMPrinter printer = NULL;
        if (session && PMSessionGetCurrentPrinter(session, &printer) == noErr && printer) {
            CFURLRef urlRef = NULL;
            if (PMPrinterCopyDescriptionURL(printer, kPMPPDDescriptionType, &urlRef) == noErr && urlRef) {
                NSURL *url = (__bridge_transfer NSURL *)urlRef;
                NSData *data = [NSData dataWithContentsOfURL:url];
                if (data) {
                    NSString *s = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                    if (!s) s = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
                    if (s) ppd = s;
                }
            }
        }
        NSDictionary *obj = @{ @"name" : name, @"type" : type, @"ppd" : ppd };
        NSData *out = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
        if (!out) return -1;
        uint8_t *buf = (uint8_t *)malloc(out.length > 0 ? out.length : 1);
        if (!buf) return -1;
        memcpy(buf, out.bytes, out.length);
        out_meta[0] = (uint64_t)(uintptr_t)buf;
        out_meta[1] = (uint64_t)out.length;
        return 0;
    }
}

// --- Native NSPrintPanel + LBCardPrintView + LBPrintTemplateAccessoryController ---

static double lb_mm_from_pts(CGFloat pts) { return (double)pts * 25.4 / 72.0; }
static CGFloat lb_pts_from_mm(double mm) { return (CGFloat)(mm * 72.0 / 25.4); }

static NSString *const LBPrintTemplateKey = @"app.loyaltybase.printTemplateID";
static NSString *const LBPrintBookletKey = @"app.loyaltybase.printBooklet";

@interface LBPrintCardItem : NSObject
@property (nonatomic, strong) NSDictionary *dict;
@property (nonatomic, assign) CGImageRef art;
@end

@implementation LBPrintCardItem
- (void)dealloc {
    if (_art) CGImageRelease(_art);
}
@end

@interface LBPrintLayoutResult : NSObject
@property (nonatomic, assign) BOOL paperTooSmall;
@property (nonatomic, assign) NSInteger sheetCount;
@property (nonatomic, assign) NSInteger cardsPerSheet;
@property (nonatomic, assign) NSInteger sheetCols;
@property (nonatomic, assign) NSInteger sheetRows;
@property (nonatomic, assign) NSInteger targetPagesPerSheet;
@property (nonatomic, assign) NSInteger cardsPerTargetPage;
@property (nonatomic, assign) BOOL isBooklet;
@property (nonatomic, strong) NSArray<NSDictionary *> *pages;
@end

@implementation LBPrintLayoutResult
@end

static NSInteger lb_grid_capacity(double available, double item, double gutter) {
    if (!isfinite(available) || !isfinite(item) || !isfinite(gutter) || item <= 0.0 || gutter < 0.0 || available < item) {
        return 0;
    }
    return (NSInteger)floor((available + gutter) / (item + gutter));
}

static NSArray<NSArray<NSNumber *> *> *lb_crop_marks(double x, double y, double w, double h, double gap, double length) {
    double r = x + w, b = y + h;
    double near = gap;
    double far = gap + length;
    return @[
        @[@(x - far), @(y), @(x - near), @(y)],
        @[@(x), @(y - far), @(x), @(y - near)],
        @[@(r + near), @(y), @(r + far), @(y)],
        @[@(r), @(y - far), @(r), @(y - near)],
        @[@(x - far), @(b), @(x - near), @(b)],
        @[@(x), @(b + near), @(x), @(b + far)],
        @[@(r + near), @(b), @(r + far), @(b)],
        @[@(r), @(b + near), @(r), @(b + far)],
    ];
}

static NSArray<NSNumber *> *lb_shift_seg(double x1, double y1, double x2, double y2, double ox, double oy) {
    return @[@(x1 - ox), @(y1 - oy), @(x2 - ox), @(y2 - oy)];
}

static NSArray<NSArray<NSNumber *> *> *lb_booklet_trim_marks(
    double halfW, double halfH, double pageW, double pageH,
    double pMinX, double pMinY, double pMaxX, double pMaxY,
    double ox, double oy
) {
    NSMutableArray *marks = [NSMutableArray array];
    if (halfW - pageW > 0.5) {
        double lx = halfW - pageW;
        if (lx >= pMinX && lx <= pMaxX) {
            [marks addObject:lb_shift_seg(lx, pMinY, lx, pMaxY, ox, oy)];
        }
        double rx = halfW + pageW;
        if (rx >= pMinX && rx <= pMaxX) {
            [marks addObject:lb_shift_seg(rx, pMinY, rx, pMaxY, ox, oy)];
        }
    }
    if (halfH - pageH > 0.5) {
        double ty = halfH - pageH;
        if (ty >= pMinY && ty <= pMaxY) {
            [marks addObject:lb_shift_seg(pMinX, ty, pMaxX, ty, ox, oy)];
        }
        double by = halfH + pageH;
        if (by >= pMinY && by <= pMaxY) {
            [marks addObject:lb_shift_seg(pMinX, by, pMaxX, by, ox, oy)];
        }
    }
    return marks;
}

static NSArray<NSArray<NSNumber *> *> *lb_booklet_fold_marks(
    double midX, double midY, double pageW, double pageH,
    double pMinX, double pMinY, double pMaxX, double pMaxY,
    double ox, double oy, double minClearX, double minClearY
) {
    NSMutableArray *marks = [NSMutableArray array];
    double edgeInset = 2.0;
    double tickLen = 6.0;
    double crossX = fmin(4.0, fmax(1.0, minClearX - 1.0));
    double crossY = fmin(4.0, fmax(1.0, minClearY - 1.0));
    BOOL hasRightTrim = (midX - pageW) > 0.5;
    BOOL hasBottomTrim = (midY - pageH) > 0.5;

    double lStart = pMinX + edgeInset;
    double lLim = hasRightTrim ? fmin(midX - crossX - 2.0, (midX - pageW) - 2.0) : (midX - crossX - 2.0);
    double lEnd = fmin(lStart + tickLen, lLim);
    if (lEnd - lStart > 0.5) {
        [marks addObject:lb_shift_seg(lStart, midY, lEnd, midY, ox, oy)];
    }

    double rEnd = pMaxX - edgeInset;
    double rLim = hasRightTrim ? fmax(midX + crossX + 2.0, (midX + pageW) + 2.0) : (midX + crossX + 2.0);
    double rStart = fmax(rEnd - tickLen, rLim);
    if (rEnd - rStart > 0.5) {
        [marks addObject:lb_shift_seg(rStart, midY, rEnd, midY, ox, oy)];
    }

    double tStart = pMinY + edgeInset;
    double tLim = hasBottomTrim ? fmin(midY - crossY - 2.0, (midY - pageH) - 2.0) : (midY - crossY - 2.0);
    double tEnd = fmin(tStart + tickLen, tLim);
    if (tEnd - tStart > 0.5) {
        [marks addObject:lb_shift_seg(midX, tStart, midX, tEnd, ox, oy)];
    }

    double bEnd = pMaxY - edgeInset;
    double bLim = hasBottomTrim ? fmax(midY + crossY + 2.0, (midY + pageH) + 2.0) : (midY + crossY + 2.0);
    double bStart = fmax(bEnd - tickLen, bLim);
    if (bEnd - bStart > 0.5) {
        [marks addObject:lb_shift_seg(midX, bStart, midX, bEnd, ox, oy)];
    }

    [marks addObject:lb_shift_seg(midX - crossX, midY, midX + crossX, midY, ox, oy)];
    [marks addObject:lb_shift_seg(midX, midY - crossY, midX, midY + crossY, ox, oy)];
    return marks;
}

static LBPrintLayoutResult *lb_compute_layout_sheet(
    NSInteger count,
    double paperW, double paperH,
    double imgX, double imgY, double imgW, double imgH,
    NSDictionary *tpl,
    BOOL booklet
) {
    LBPrintLayoutResult *res = [[LBPrintLayoutResult alloc] init];
    double cardW = lb_num(tpl, @"cardWidthMM", 75.00);
    double cardH = lb_num(tpl, @"cardHeightMM", 47.30);
    double gap = lb_num(tpl, @"cardGapMM", 8.0);
    double cropGap = lb_num(tpl, @"cropMarkGapMM", 1.0);
    double cropLen = lb_num(tpl, @"cropMarkLengthMM", 2.5);
    BOOL showsCropMarks = tpl[@"showsCropMarks"] != nil ? [tpl[@"showsCropMarks"] boolValue] : YES;

    if (count <= 0 || !isfinite(cardW) || cardW <= 0.0 || !isfinite(cardH) || cardH <= 0.0 || !isfinite(gap) || gap < 0.0) {
        res.paperTooSmall = YES;
        return res;
    }

    double tw = lb_num(tpl, @"targetPageWidthMM", 0.0);
    double th = lb_num(tpl, @"targetPageHeightMM", 0.0);
    BOOL hasTarget = (tw > 0.0 && th > 0.0);

    if (booklet && hasTarget && [tpl[@"supportsBooklet"] boolValue]) {
        NSInteger tCols = (NSInteger)lb_num(tpl, @"targetPageColumns", 0);
        NSInteger tRows = (NSInteger)lb_num(tpl, @"targetPageRows", 0);
        if (!isfinite(paperW) || paperW <= 0.0 || !isfinite(paperH) || paperH <= 0.0
            || !isfinite(imgX) || !isfinite(imgY) || !isfinite(imgW) || imgW <= 0.0
            || !isfinite(imgH) || imgH <= 0.0 || tCols <= 0 || tRows <= 0) {
            res.paperTooSmall = YES;
            return res;
        }
        double pMinX = fmax(0.0, imgX);
        double pMinY = fmax(0.0, imgY);
        double pMaxX = fmin(paperW, imgX + imgW);
        double pMaxY = fmin(paperH, imgY + imgH);
        if (pMaxX <= pMinX || pMaxY <= pMinY) {
            res.paperTooSmall = YES;
            return res;
        }
        double halfW = paperW / 2.0;
        double halfH = paperH / 2.0;
        if (halfW < tw - 1e-9 || halfH < th - 1e-9) {
            res.paperTooSmall = YES;
            return res;
        }

        double innerW = (double)tCols * cardW + (double)(tCols - 1) * gap;
        double innerH = (double)tRows * cardH + (double)(tRows - 1) * gap;

        // Saddle-stitch nested booklet quadrants (exact parity with core/src/print/layout.blood):
        // 0: TL (rot 180), 1: BL (rot 0), 2: BR (rot 0), 3: TR (rot 180)
        NSInteger qCol[4] = { 0, 0, 1, 1 };
        NSInteger qRow[4] = { 0, 1, 1, 0 };
        BOOL qRot[4] = { YES, NO, NO, YES };
        double innerOx[4];
        double innerOy[4];
        double minClearX = INFINITY;
        double minClearY = INFINITY;

        for (int q = 0; q < 4; q++) {
            double pageX = qCol[q] == 0 ? (halfW - tw) : halfW;
            double pageY = qRow[q] == 0 ? (halfH - th) : halfH;
            double sMinX = fmax(pageX, pMinX);
            double sMaxX = fmin(pageX + tw, pMaxX);
            double sMinY = fmax(pageY, pMinY);
            double sMaxY = fmin(pageY + th, pMaxY);
            if (sMaxX - sMinX < innerW - 1e-9 || sMaxY - sMinY < innerH - 1e-9) {
                res.paperTooSmall = YES;
                return res;
            }
            double idealX = pageX + (tw - innerW) / 2.0;
            double idealY = pageY + (th - innerH) / 2.0;
            double originX = fmin(fmax(idealX, sMinX), sMaxX - innerW);
            double originY = fmin(fmax(idealY, sMinY), sMaxY - innerH);

            double cxClear = qCol[q] == 0 ? (halfW - (originX + innerW)) : (originX - halfW);
            double cyClear = qRow[q] == 0 ? (halfH - (originY + innerH)) : (originY - halfH);
            minClearX = fmin(minClearX, cxClear);
            minClearY = fmin(minClearY, cyClear);

            innerOx[q] = originX - imgX;
            innerOy[q] = originY - imgY;
        }

        NSArray *foldMarks = lb_booklet_fold_marks(halfW, halfH, tw, th, pMinX, pMinY, pMaxX, pMaxY, imgX, imgY, minClearX, minClearY);
        NSArray *trimMarks = lb_booklet_trim_marks(halfW, halfH, tw, th, pMinX, pMinY, pMaxX, pMaxY, imgX, imgY);

        NSInteger perTp = tCols * tRows;
        NSInteger tpPerSheet = 4;
        NSInteger totalTps = (count + perTp - 1) / perTp;
        NSInteger sheetCount = (totalTps + tpPerSheet - 1) / tpPerSheet;
        NSInteger totalBookletPages = sheetCount * tpPerSheet;

        res.sheetCount = sheetCount;
        res.cardsPerSheet = tpPerSheet * perTp;
        res.sheetCols = 2;
        res.sheetRows = 2;
        res.targetPagesPerSheet = tpPerSheet;
        res.cardsPerTargetPage = perTp;
        res.isBooklet = YES;

        NSMutableArray *pages = [NSMutableArray arrayWithCapacity:(NSUInteger)sheetCount];
        for (NSInteger s = 0; s < sheetCount; s++) {
            NSInteger qPages[4] = {
                2 * s,
                2 * s + 1,
                totalBookletPages - 2 - 2 * s,
                totalBookletPages - 1 - 2 * s,
            };
            NSMutableArray *placed = [NSMutableArray array];
            for (int qi = 0; qi < 4; qi++) {
                NSInteger bp = qPages[qi];
                NSInteger firstCard = bp * perTp;
                if (firstCard >= count) continue;
                BOOL rot = qRot[qi];
                NSInteger avail = count - firstCard;
                NSInteger nCards = avail < perTp ? avail : perTp;
                for (NSInteger si = 0; si < nCards; si++) {
                    NSInteger ucol = si % tCols;
                    NSInteger urow = si / tCols;
                    NSInteger pcol = rot ? (tCols - 1 - ucol) : ucol;
                    NSInteger prow = rot ? (tRows - 1 - urow) : urow;
                    double cx = innerOx[qi] + (double)pcol * (cardW + gap);
                    double cy = innerOy[qi] + (double)prow * (cardH + gap);
                    [placed addObject:@{
                        @"cardIndex" : @(firstCard + si),
                        @"x" : @(cx), @"y" : @(cy), @"w" : @(cardW), @"h" : @(cardH),
                        @"rot180" : @(rot),
                        @"cropMarks" : @[],
                    }];
                }
            }
            [pages addObject:@{ @"cards" : placed, @"targetCrops" : @[], @"foldMarks" : foldMarks, @"trimMarks" : trimMarks }];
        }
        res.pages = pages;
        return res;
    }

    if (hasTarget) {
        double pg = lb_num(tpl, @"targetPageGutterMM", 6.0);
        NSInteger tCols = (NSInteger)lb_num(tpl, @"targetPageColumns", 0);
        NSInteger tRows = (NSInteger)lb_num(tpl, @"targetPageRows", 0);
        NSInteger perTp = tCols * tRows;
        NSInteger capCols = lb_grid_capacity(imgW, tw, pg);
        NSInteger capRows = lb_grid_capacity(imgH, th, pg);
        if (capCols <= 0 || capRows <= 0 || perTp <= 0) {
            res.paperTooSmall = YES;
            return res;
        }
        BOOL showsPageCrops = tpl[@"showsTargetPageCropMarks"] != nil ? [tpl[@"showsTargetPageCropMarks"] boolValue] : YES;
        BOOL showsCardCrops = tpl[@"showsTargetCardCropMarks"] != nil ? [tpl[@"showsTargetCardCropMarks"] boolValue] : NO;
        double pageCropGap = lb_num(tpl, @"targetPageCropMarkGapMM", 1.0);
        double pageCropLen = lb_num(tpl, @"targetPageCropMarkLengthMM", 1.8);

        NSInteger tpPerSheet = capCols * capRows;
        NSInteger totalTps = (count + perTp - 1) / perTp;
        NSInteger sheetCount = (totalTps + tpPerSheet - 1) / tpPerSheet;

        res.sheetCount = sheetCount;
        res.cardsPerSheet = tpPerSheet * perTp;
        res.sheetCols = capCols;
        res.sheetRows = capRows;
        res.targetPagesPerSheet = tpPerSheet;
        res.cardsPerTargetPage = perTp;
        res.isBooklet = NO;

        double innerW = (double)tCols * cardW + (double)(tCols - 1) * gap;
        double innerH = (double)tRows * cardH + (double)(tRows - 1) * gap;
        double innerOx = (tw - innerW) / 2.0;
        double innerOy = (th - innerH) / 2.0;

        NSMutableArray *pages = [NSMutableArray arrayWithCapacity:(NSUInteger)sheetCount];
        NSInteger remTps = totalTps;
        NSInteger remCards = count;
        NSInteger nextCard = 0;

        while (remTps > 0) {
            NSInteger sheetTps = remTps < tpPerSheet ? remTps : tpPerSheet;
            NSInteger cols = sheetTps < capCols ? sheetTps : capCols;
            NSInteger rows = (sheetTps + cols - 1) / cols;
            double gridW = (double)cols * tw + (double)(cols - 1) * pg;
            double gridH = (double)rows * th + (double)(rows - 1) * pg;
            double ox = (imgW - gridW) / 2.0;
            double oy = (imgH - gridH) / 2.0;

            NSMutableArray *placed = [NSMutableArray array];
            NSMutableArray *tcrops = [NSMutableArray array];
            for (NSInteger tpI = 0; tpI < sheetTps; tpI++) {
                NSInteger tc = tpI % cols;
                NSInteger tr = tpI / cols;
                double px = ox + (double)tc * (tw + pg);
                double py = oy + (double)tr * (th + pg);
                if (showsPageCrops) {
                    [tcrops addObjectsFromArray:lb_crop_marks(px, py, tw, th, pageCropGap, pageCropLen)];
                }
                NSInteger nCards = remCards < perTp ? remCards : perTp;
                for (NSInteger slot = 0; slot < nCards; slot++) {
                    NSInteger cc = slot % tCols;
                    NSInteger cr = slot / tCols;
                    double cx = px + innerOx + (double)cc * (cardW + gap);
                    double cy = py + innerOy + (double)cr * (cardH + gap);
                    NSArray *cmarks = showsCardCrops ? lb_crop_marks(cx, cy, cardW, cardH, cropGap, cropLen) : @[];
                    [placed addObject:@{
                        @"cardIndex" : @(nextCard),
                        @"x" : @(cx), @"y" : @(cy), @"w" : @(cardW), @"h" : @(cardH),
                        @"rot180" : @NO,
                        @"cropMarks" : cmarks,
                    }];
                    nextCard += 1;
                }
                remCards -= nCards;
            }
            [pages addObject:@{ @"cards" : placed, @"targetCrops" : tcrops, @"foldMarks" : @[], @"trimMarks" : @[] }];
            remTps -= sheetTps;
        }
        res.pages = pages;
        return res;
    }

    NSInteger capCols = lb_grid_capacity(imgW, cardW, gap);
    NSInteger capRows = lb_grid_capacity(imgH, cardH, gap);
    NSInteger perPage = capCols * capRows;
    if (capCols <= 0 || capRows <= 0) {
        res.paperTooSmall = YES;
        return res;
    }
    NSInteger sheetCount = (count + perPage - 1) / perPage;
    res.sheetCount = sheetCount;
    res.cardsPerSheet = perPage;
    res.sheetCols = capCols;
    res.sheetRows = capRows;
    res.isBooklet = NO;

    NSMutableArray *pages = [NSMutableArray arrayWithCapacity:(NSUInteger)sheetCount];
    NSInteger remaining = count;
    NSInteger nextIdx = 0;
    while (remaining > 0) {
        NSInteger pageCount = remaining < perPage ? remaining : perPage;
        NSInteger cols = pageCount < capCols ? pageCount : capCols;
        NSInteger rows = (pageCount + cols - 1) / cols;
        double gridW = (double)cols * cardW + (double)(cols - 1) * gap;
        double gridH = (double)rows * cardH + (double)(rows - 1) * gap;
        double ox = (imgW - gridW) / 2.0;
        double oy = (imgH - gridH) / 2.0;

        NSMutableArray *placed = [NSMutableArray arrayWithCapacity:(NSUInteger)pageCount];
        for (NSInteger idx = 0; idx < pageCount; idx++) {
            NSInteger col = idx % cols;
            NSInteger row = idx / cols;
            double cx = ox + (double)col * (cardW + gap);
            double cy = oy + (double)row * (cardH + gap);
            NSArray *marks = showsCropMarks ? lb_crop_marks(cx, cy, cardW, cardH, cropGap, cropLen) : @[];
            [placed addObject:@{
                @"cardIndex" : @(nextIdx),
                @"x" : @(cx), @"y" : @(cy), @"w" : @(cardW), @"h" : @(cardH),
                @"rot180" : @NO,
                @"cropMarks" : marks,
            }];
            nextIdx += 1;
        }
        [pages addObject:@{ @"cards" : placed, @"targetCrops" : @[], @"foldMarks" : @[], @"trimMarks" : @[] }];
        remaining -= pageCount;
    }
    res.pages = pages;
    return res;
}

static LBPrintLayoutResult *lb_compute_layout(NSInteger count, NSPrintInfo *info, NSDictionary *tpl, BOOL booklet) {
    double paperW = lb_mm_from_pts(info.paperSize.width);
    double paperH = lb_mm_from_pts(info.paperSize.height);
    NSRect img = info.imageablePageBounds;
    double imgX = lb_mm_from_pts(img.origin.x);
    double imgY = lb_mm_from_pts(info.paperSize.height - NSMaxY(img));
    double imgW = lb_mm_from_pts(img.size.width);
    double imgH = lb_mm_from_pts(img.size.height);
    return lb_compute_layout_sheet(count, paperW, paperH, imgX, imgY, imgW, imgH, tpl, booklet);
}

static NSDictionary *lb_find_template(NSArray<NSDictionary *> *templates, NSString *tplId) {
    for (NSDictionary *t in templates) {
        if ([t[@"id"] isEqualToString:tplId]) return t;
    }
    return templates.firstObject ?: @{};
}

@interface LBPrintTemplateAccessoryController : NSViewController <NSPrintPanelAccessorizing>
@property (nonatomic, strong) NSArray<NSDictionary *> *templates;
@property (nonatomic, assign) NSInteger cardCount;
@property (nonatomic, copy) NSString *selectedTemplateID;
@property (nonatomic, assign) BOOL bookletEnabled;
@property (nonatomic, strong) NSPopUpButton *popup;
@property (nonatomic, strong) NSButton *bookletCheckbox;
@property (nonatomic, strong) NSTextField *summaryLabel;
@property (nonatomic, strong) NSTextField *warningLabel;
- (void)refreshStatus;
@end

@implementation LBPrintTemplateAccessoryController

- (instancetype)initWithTemplates:(NSArray<NSDictionary *> *)templates initialId:(NSString *)initialId cardCount:(NSInteger)cardCount {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _templates = templates;
        _cardCount = cardCount;
        _selectedTemplateID = initialId ?: (templates.firstObject[@"id"] ?: @"compact");
        _bookletEnabled = NO;
        self.title = @"Card Template";
    }
    return self;
}

- (NSDictionary *)currentTemplate {
    return lb_find_template(self.templates, self.selectedTemplateID);
}

- (void)setRepresentedObject:(id)representedObject {
    [super setRepresentedObject:representedObject];
    if ([representedObject isKindOfClass:[NSPrintInfo class]]) {
        NSPrintInfo *info = (NSPrintInfo *)representedObject;
        NSDictionary *tpl = [self currentTemplate];
        info.dictionary[LBPrintTemplateKey] = tpl[@"id"] ?: @"compact";
        info.dictionary[LBPrintBookletKey] = @(self.bookletEnabled && [tpl[@"supportsBooklet"] boolValue]);
    }
    [self refreshStatus];
}

- (void)loadView {
    NSView *root = [[NSView alloc] initWithFrame:NSZeroRect];
    root.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField *caption = [NSTextField labelWithString:@"Template:"];
    caption.font = [NSFont systemFontOfSize:[NSFont systemFontSize]];

    self.popup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    for (NSDictionary *t in self.templates) {
        [self.popup addItemWithTitle:(t[@"menuTitle"] ?: t[@"name"] ?: @"Card")];
        self.popup.lastItem.representedObject = t[@"id"];
    }
    self.popup.target = self;
    self.popup.action = @selector(templateChanged:);

    NSStackView *row = [NSStackView stackViewWithViews:@[caption, self.popup]];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.spacing = 8;

    self.bookletCheckbox = [NSButton checkboxWithTitle:@"Print as folded booklet" target:self action:@selector(bookletChanged:)];
    self.bookletCheckbox.toolTip = @"Arrange 4 pocket pages per A4 sheet so folding each sheet twice in half and nesting them in order forms a single upright booklet.";
    self.summaryLabel = [NSTextField wrappingLabelWithString:@""];
    self.summaryLabel.font = [NSFont systemFontOfSize:[NSFont smallSystemFontSize]];
    self.summaryLabel.textColor = [NSColor secondaryLabelColor];

    self.warningLabel = [NSTextField wrappingLabelWithString:@""];
    self.warningLabel.font = [NSFont systemFontOfSize:[NSFont smallSystemFontSize]];
    self.warningLabel.textColor = [NSColor systemRedColor];
    self.warningLabel.hidden = YES;

    NSStackView *stack = [NSStackView stackViewWithViews:@[row, self.bookletCheckbox, self.summaryLabel, self.warningLabel]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 6;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:root.topAnchor constant:8],
        [stack.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:12],
        [stack.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-12],
        [stack.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-8],
        [row.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [self.summaryLabel.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [self.warningLabel.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
    ]];
    self.view = root;
    [self refreshStatus];
}

- (void)templateChanged:(NSPopUpButton *)sender {
    NSString *chosenId = sender.selectedItem.representedObject;
    if (!chosenId) return;
    NSDictionary *tpl = lb_find_template(self.templates, chosenId);
    BOOL nextBooklet = [tpl[@"supportsBooklet"] boolValue] ? self.bookletEnabled : NO;
    if ([self.representedObject isKindOfClass:[NSPrintInfo class]]) {
        NSPrintInfo *info = (NSPrintInfo *)self.representedObject;
        info.dictionary[LBPrintTemplateKey] = tpl[@"id"];
        info.dictionary[LBPrintBookletKey] = @(nextBooklet);
    }
    self.bookletEnabled = nextBooklet;
    self.selectedTemplateID = tpl[@"id"];
    [self refreshStatus];
}

- (void)bookletChanged:(NSButton *)sender {
    NSDictionary *tpl = [self currentTemplate];
    BOOL enabled = [tpl[@"supportsBooklet"] boolValue] && (sender.state == NSControlStateValueOn);
    if ([self.representedObject isKindOfClass:[NSPrintInfo class]]) {
        ((NSPrintInfo *)self.representedObject).dictionary[LBPrintBookletKey] = @(enabled);
    }
    self.bookletEnabled = enabled;
    [self refreshStatus];
}

- (NSString *)formatSummary:(LBPrintLayoutResult *)layout {
    NSString *sheetWord = layout.sheetCount == 1 ? @"sheet" : @"sheets";
    if (layout.targetPagesPerSheet > 0 && layout.cardsPerTargetPage > 0) {
        NSString *pageWord = layout.targetPagesPerSheet == 1 ? @"page" : @"pages";
        NSString *cardWord = layout.cardsPerTargetPage == 1 ? @"card" : @"cards";
        if (layout.isBooklet) {
            NSString *instructions = layout.sheetCount > 1
                ? @"Fold each sheet horizontally (blank sides together), then vertically, nest in order (sheet 1 outside), and trim right & bottom edges."
                : @"Fold horizontally (blank sides together), then vertically, and trim right & bottom edges.";
            return [NSString stringWithFormat:@"Booklet: %ld %@/sheet (2 × 2) • %ld %@/page • %ld %@\n%@",
                (long)layout.targetPagesPerSheet, pageWord,
                (long)layout.cardsPerTargetPage, cardWord,
                (long)layout.sheetCount, sheetWord,
                instructions];
        }
        return [NSString stringWithFormat:@"%ld template %@/sheet (%ld × %ld) • %ld %@/page • %ld %@",
            (long)layout.targetPagesPerSheet, pageWord,
            (long)layout.sheetCols, (long)layout.sheetRows,
            (long)layout.cardsPerTargetPage, cardWord,
            (long)layout.sheetCount, sheetWord];
    }
    NSString *cardWord = layout.cardsPerSheet == 1 ? @"card" : @"cards";
    return [NSString stringWithFormat:@"%ld %@/sheet (%ld × %ld) • %ld %@",
        (long)layout.cardsPerSheet, cardWord,
        (long)layout.sheetCols, (long)layout.sheetRows,
        (long)layout.sheetCount, sheetWord];
}

- (void)refreshStatus {
    NSDictionary *tpl = [self currentTemplate];
    for (NSInteger i = 0; i < (NSInteger)self.templates.count; i++) {
        if ([self.templates[i][@"id"] isEqualToString:tpl[@"id"]]) {
            [self.popup selectItemAtIndex:i];
            break;
        }
    }
    BOOL supports = [tpl[@"supportsBooklet"] boolValue];
    BOOL active = supports && self.bookletEnabled;
    self.bookletCheckbox.enabled = supports;
    self.bookletCheckbox.state = active ? NSControlStateValueOn : NSControlStateValueOff;
    self.bookletCheckbox.title = supports ? @"Print as folded booklet" : @"Print as folded booklet (Pocket Page only)";

    NSMutableArray<NSString *> *warnings = [NSMutableArray array];
    if ([self.representedObject isKindOfClass:[NSPrintInfo class]]) {
        LBPrintLayoutResult *layout = lb_compute_layout(self.cardCount, (NSPrintInfo *)self.representedObject, tpl, active);
        if (layout.paperTooSmall) {
            self.summaryLabel.stringValue = active
                ? @"Does not fit as a 4-page folded booklet on current paper at real size."
                : @"Does not fit on current paper at real size.";
            [warnings addObject:(active
                ? @"This paper is too small for a 4-page folded booklet at real size. Choose portrait A4 or a larger paper size. Cards are never scaled down."
                : @"This paper is too small for the selected template at real size. Choose a larger paper size or a different template. Cards are never scaled down.")];
        } else {
            self.summaryLabel.stringValue = [self formatSummary:layout];
        }
    }

    NSString *bcWarn = [tpl[@"barcodeWarning"] isKindOfClass:[NSString class]] ? tpl[@"barcodeWarning"] : @"";
    if (bcWarn.length > 0) {
        [warnings addObject:bcWarn];
    }

    if (warnings.count == 0) {
        self.warningLabel.stringValue = @"";
        self.warningLabel.hidden = YES;
    } else {
        self.warningLabel.stringValue = [warnings componentsJoinedByString:@"\n"];
        self.warningLabel.hidden = NO;
    }
}

- (NSArray<NSDictionary<NSPrintPanelAccessorySummaryKey, NSString *> *> *)localizedSummaryItems {
    NSDictionary *tpl = [self currentTemplate];
    NSMutableArray *items = [NSMutableArray arrayWithObject:@{
        NSPrintPanelAccessorySummaryItemNameKey : @"Card Template",
        NSPrintPanelAccessorySummaryItemDescriptionKey : (tpl[@"menuTitle"] ?: @"Card"),
    }];
    if ([tpl[@"supportsBooklet"] boolValue]) {
        [items addObject:@{
            NSPrintPanelAccessorySummaryItemNameKey : @"Booklet Format",
            NSPrintPanelAccessorySummaryItemDescriptionKey : (self.bookletEnabled ? @"Folded booklet (4 pages/sheet)" : @"Cut pages"),
        }];
    }
    return items;
}

- (NSSet<NSString *> *)keyPathsForValuesAffectingPreview {
    return [NSSet setWithObjects:@"selectedTemplateID", @"bookletEnabled", nil];
}

@end

@interface LBCardPrintPanel : NSPrintPanel
@property (nonatomic, strong) NSArray<NSDictionary *> *templates;
@property (nonatomic, assign) NSInteger cardCount;
@property (nonatomic, copy) NSString *confirmBlockTitle;
@property (nonatomic, copy) NSString *confirmBlockDetail;
@end

@implementation LBCardPrintPanel

- (NSInteger)runModalWithPrintInfo:(NSPrintInfo *)printInfo {
    self.confirmBlockTitle = nil;
    self.confirmBlockDetail = nil;
    NSInteger result = [super runModalWithPrintInfo:printInfo];
    if (result != NSModalResponseOK) {
        return result;
    }
    NSString *tplId = printInfo.dictionary[LBPrintTemplateKey] ?: @"compact";
    NSDictionary *tpl = lb_find_template(self.templates, tplId);
    BOOL booklet = [tpl[@"supportsBooklet"] boolValue] && [printInfo.dictionary[LBPrintBookletKey] boolValue];
    LBPrintLayoutResult *layout = lb_compute_layout(self.cardCount, printInfo, tpl, booklet);
    if (layout.paperTooSmall) {
        NSString *menuTitle = tpl[@"menuTitle"] ?: tpl[@"name"] ?: @"Card";
        if (booklet) {
            self.confirmBlockTitle = @"This paper is too small for a 4-page folded booklet at real size. Choose portrait A4 or a larger paper size. Cards are never scaled down.";
            self.confirmBlockDetail = [NSString stringWithFormat:@"Selected template: %@ (Folded booklet).", menuTitle];
        } else {
            self.confirmBlockTitle = @"This paper is too small for the selected template at real size. Choose a larger paper size or a different template. Cards are never scaled down.";
            self.confirmBlockDetail = [NSString stringWithFormat:@"Selected template: %@.", menuTitle];
        }
        return NSModalResponseCancel;
    }
    NSString *bcWarn = [tpl[@"barcodeWarning"] isKindOfClass:[NSString class]] ? tpl[@"barcodeWarning"] : @"";
    if (bcWarn.length > 0) {
        self.confirmBlockTitle = @"One or more selected cards have a barcode too dense for this template. Choose a template with wider cards.";
        self.confirmBlockDetail = bcWarn;
        return NSModalResponseCancel;
    }
    return result;
}

@end

@interface LBCardPrintView : NSView
@property (nonatomic, strong) NSArray<LBPrintCardItem *> *items;
@property (nonatomic, strong) NSArray<NSDictionary *> *templates;
@property (nonatomic, strong) NSPrintInfo *configuredInfo;
@property (nonatomic, strong) LBPrintLayoutResult *layout;
@property (nonatomic, assign) double bwrMM;
@property (nonatomic, copy) void (^onPageLayoutChange)(void);
@end

@implementation LBCardPrintView

- (instancetype)initWithItems:(NSArray<LBPrintCardItem *> *)items templates:(NSArray<NSDictionary *> *)templates printInfo:(NSPrintInfo *)info bwrMM:(double)bwrMM {
    self = [super initWithFrame:NSMakeRect(0, 0, info.paperSize.width, info.paperSize.height)];
    if (self) {
        _items = items;
        _templates = templates;
        _configuredInfo = info;
        _bwrMM = bwrMM;
    }
    return self;
}

- (NSAttributedString *)pageHeader { return [[NSAttributedString alloc] initWithString:@""]; }
- (NSAttributedString *)pageFooter { return [[NSAttributedString alloc] initWithString:@""]; }
- (NSPoint)locationOfPrintRect:(NSRect)aRect { return NSZeroPoint; }

- (BOOL)knowsPageRange:(NSRangePointer)range {
    NSPrintInfo *info = [NSPrintOperation currentOperation].printInfo ?: self.configuredInfo;
    info.scalingFactor = 1.0;
    info.horizontalPagination = NSPrintingPaginationModeClip;
    info.verticalPagination = NSPrintingPaginationModeClip;
    [self setFrameSize:info.paperSize];
    NSString *tplId = info.dictionary[LBPrintTemplateKey] ?: @"compact";
    NSDictionary *tpl = lb_find_template(self.templates, tplId);
    BOOL booklet = [tpl[@"supportsBooklet"] boolValue] && [info.dictionary[LBPrintBookletKey] boolValue];
    self.layout = lb_compute_layout((NSInteger)self.items.count, info, tpl, booklet);
    if (self.layout.paperTooSmall || self.layout.pages.count == 0) {
        *range = NSMakeRange(1, 0);
    } else {
        *range = NSMakeRange(1, self.layout.pages.count);
    }
    if (self.onPageLayoutChange) {
        self.onPageLayoutChange();
    }
    return YES;
}

- (NSRect)rectForPage:(NSInteger)page {
    if (!self.layout || page < 1 || (NSUInteger)page > self.layout.pages.count) return NSZeroRect;
    NSPrintInfo *info = [NSPrintOperation currentOperation].printInfo ?: self.configuredInfo;
    return NSMakeRect(0, 0, info.paperSize.width, info.paperSize.height);
}

- (void)strokeMarks:(NSArray<NSArray<NSNumber *> *> *)marks gray:(CGFloat)gray lineWidth:(CGFloat)lw dashed:(BOOL)dashed minX:(CGFloat)minX maxY:(CGFloat)maxY ctx:(CGContextRef)ctx {
    if (marks.count == 0) return;
    CGContextSaveGState(ctx);
    CGContextSetGrayStrokeColor(ctx, gray, 1.0);
    CGContextSetLineWidth(ctx, lw);
    CGContextSetLineCap(ctx, kCGLineCapButt);
    if (dashed) {
        CGFloat pat[2] = {4.0, 3.0};
        CGContextSetLineDash(ctx, 0.0, pat, 2);
    }
    CGContextBeginPath(ctx);
    for (NSArray<NSNumber *> *seg in marks) {
        if (seg.count < 4) continue;
        CGContextMoveToPoint(ctx, minX + lb_pts_from_mm(seg[0].doubleValue), maxY - lb_pts_from_mm(seg[1].doubleValue));
        CGContextAddLineToPoint(ctx, minX + lb_pts_from_mm(seg[2].doubleValue), maxY - lb_pts_from_mm(seg[3].doubleValue));
    }
    CGContextStrokePath(ctx);
    CGContextRestoreGState(ctx);
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = [NSGraphicsContext currentContext].CGContext;
    if (!ctx || !self.layout) return;
    NSPrintInfo *info = [NSPrintOperation currentOperation].printInfo ?: self.configuredInfo;
    info.scalingFactor = 1.0;
    NSInteger pageIdx = ([NSPrintOperation currentOperation].currentPage ?: 1) - 1;
    if (pageIdx < 0 || (NSUInteger)pageIdx >= self.layout.pages.count) return;
    NSDictionary *page = self.layout.pages[(NSUInteger)pageIdx];
    NSString *tplId = info.dictionary[LBPrintTemplateKey] ?: @"compact";
    NSDictionary *tpl = lb_find_template(self.templates, tplId);

    NSRect imgBounds = info.imageablePageBounds;
    CGFloat minX = imgBounds.origin.x;
    CGFloat maxY = NSMaxY(imgBounds);

    for (NSDictionary *placed in page[@"cards"]) {
        NSInteger idx = [placed[@"cardIndex"] integerValue];
        if (idx < 0 || (NSUInteger)idx >= self.items.count) continue;
        LBPrintCardItem *item = self.items[(NSUInteger)idx];
        double rx = [placed[@"x"] doubleValue];
        double ry = [placed[@"y"] doubleValue];
        double rw = [placed[@"w"] doubleValue];
        double rh = [placed[@"h"] doubleValue];
        CGRect paperRect = CGRectMake(
            minX + lb_pts_from_mm(rx),
            maxY - lb_pts_from_mm(ry + rh),
            lb_pts_from_mm(rw),
            lb_pts_from_mm(rh)
        );
        lb_draw_card_dict(item.art, item.dict, tpl, paperRect, [placed[@"rot180"] boolValue], self.bwrMM, ctx);
        [self strokeMarks:placed[@"cropMarks"] gray:0.0 lineWidth:0.25 dashed:NO minX:minX maxY:maxY ctx:ctx];
    }
    [self strokeMarks:page[@"targetCrops"] gray:0.0 lineWidth:0.25 dashed:NO minX:minX maxY:maxY ctx:ctx];
    [self strokeMarks:page[@"foldMarks"] gray:0.55 lineWidth:0.5 dashed:NO minX:minX maxY:maxY ctx:ctx];
    [self strokeMarks:page[@"trimMarks"] gray:0.25 lineWidth:0.5 dashed:YES minX:minX maxY:maxY ctx:ctx];
}

@end

int32_t lb_print_cards_panel(
    const uint8_t *job_json,
    size_t job_len,
    const uint8_t *images_blob,
    size_t images_len,
    uint64_t *out_meta,
    size_t meta_len
) {
    @autoreleasepool {
        if (!job_json || job_len == 0 || !out_meta || meta_len < 2) return -1;
        NSData *jdata = [NSData dataWithBytesNoCopy:(void *)job_json length:job_len freeWhenDone:NO];
        NSDictionary *job = [NSJSONSerialization JSONObjectWithData:jdata options:0 error:nil];
        if (![job isKindOfClass:[NSDictionary class]]) return -1;

        NSArray<NSDictionary *> *templates = [job[@"templates"] isKindOfClass:[NSArray class]] ? job[@"templates"] : @[];
        NSArray<NSDictionary *> *cards = [job[@"cards"] isKindOfClass:[NSArray class]] ? job[@"cards"] : @[];
        NSArray<NSDictionary *> *ppdSettings = [job[@"ppdSettings"] isKindOfClass:[NSArray class]] ? job[@"ppdSettings"] : @[];
        NSString *initialTpl = [job[@"initialTemplateId"] isKindOfClass:[NSString class]] ? job[@"initialTemplateId"] : @"compact";
        double bwrMM = lb_num(job, @"bwrMM", 0.02);

        NSMutableArray<LBPrintCardItem *> *items = [NSMutableArray arrayWithCapacity:cards.count];
        for (NSDictionary *c in cards) {
            LBPrintCardItem *item = [[LBPrintCardItem alloc] init];
            item.dict = c;
            size_t off = (size_t)lb_num(c, @"imgOffset", 0);
            size_t len = (size_t)lb_num(c, @"imgLen", 0);
            int32_t w = (int32_t)lb_num(c, @"imgW", 0);
            int32_t h = (int32_t)lb_num(c, @"imgH", 0);
            if (images_blob && len > 0 && off + len <= images_len) {
                item.art = lb_rp_cgimage_from_rgba(images_blob + off, len, w, h);
            }
            [items addObject:item];
        }

        __block NSDictionary *resultDict = @{ @"printed" : @NO, @"selectedTemplateId" : initialTpl, @"error" : @"" };
        dispatch_block_t runPanel = ^{
            NSPrintInfo *printInfo = [[NSPrintInfo sharedPrintInfo] copy];
            printInfo.horizontalPagination = NSPrintingPaginationModeClip;
            printInfo.verticalPagination = NSPrintingPaginationModeClip;
            printInfo.scalingFactor = 1.0;
            printInfo.horizontallyCentered = NO;
            printInfo.verticallyCentered = NO;
            printInfo.topMargin = 0.0;
            printInfo.bottomMargin = 0.0;
            printInfo.leftMargin = 0.0;
            printInfo.rightMargin = 0.0;
            printInfo.dictionary[NSPrintHeaderAndFooter] = @NO;
            printInfo.dictionary[LBPrintTemplateKey] = initialTpl;
            printInfo.dictionary[LBPrintBookletKey] = @NO;

            // Apply Blood-resolved PPD printer preset via PMPrintSettingsSetValue
            if (ppdSettings.count > 0) {
                PMPrintSettings pmSettings = (PMPrintSettings)[printInfo PMPrintSettings];
                if (pmSettings) {
                    for (NSDictionary *kv in ppdSettings) {
                        NSString *k = kv[@"key"];
                        NSString *v = kv[@"value"];
                        if (k.length > 0 && v.length > 0) {
                            PMPrintSettingsSetValue(pmSettings, (__bridge CFStringRef)k, (__bridge CFStringRef)v, false);
                        }
                    }
                    [printInfo updateFromPMPrintSettings];
                }
            }

            LBCardPrintView *view = [[LBCardPrintView alloc] initWithItems:items templates:templates printInfo:printInfo bwrMM:bwrMM];
            NSPrintOperation *op = [NSPrintOperation printOperationWithView:view printInfo:printInfo];
            LBCardPrintPanel *panel = [[LBCardPrintPanel alloc] init];
            panel.templates = templates;
            panel.cardCount = (NSInteger)items.count;
            panel.options = (op.printPanel.options | NSPrintPanelShowsPreview | NSPrintPanelShowsPaperSize | NSPrintPanelShowsOrientation) & ~NSPrintPanelShowsScaling;

            LBPrintTemplateAccessoryController *acc = [[LBPrintTemplateAccessoryController alloc] initWithTemplates:templates initialId:initialTpl cardCount:(NSInteger)items.count];
            [panel addAccessoryController:acc];
            __weak LBPrintTemplateAccessoryController *weakAcc = acc;
            view.onPageLayoutChange = ^{
                [weakAcc refreshStatus];
            };

            op.printPanel = panel;
            op.showsPrintPanel = YES;
            op.showsProgressPanel = YES;

            BOOL printed = [op runOperation];
            if (panel.confirmBlockTitle.length > 0) {
                NSAlert *alert = [[NSAlert alloc] init];
                alert.messageText = panel.confirmBlockTitle;
                alert.informativeText = panel.confirmBlockDetail ?: @"";
                [alert runModal];
                printed = NO;
            }
            NSString *chosen = printInfo.dictionary[LBPrintTemplateKey] ?: initialTpl;
            resultDict = @{ @"printed" : @(printed), @"selectedTemplateId" : chosen, @"error" : @"" };
        };

        if ([NSThread isMainThread]) {
            runPanel();
        } else {
            dispatch_sync(dispatch_get_main_queue(), runPanel);
        }

        NSData *out = [NSJSONSerialization dataWithJSONObject:resultDict options:0 error:nil];
        if (!out) return -1;
        uint8_t *buf = (uint8_t *)malloc(out.length > 0 ? out.length : 1);
        if (!buf) return -1;
        memcpy(buf, out.bytes, out.length);
        out_meta[0] = (uint64_t)(uintptr_t)buf;
        out_meta[1] = (uint64_t)out.length;
        return 0;
    }
}
