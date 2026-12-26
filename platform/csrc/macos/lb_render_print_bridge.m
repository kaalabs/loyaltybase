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

    if (!isQR) {
        lb_draw_artwork_aspect_fill(art, rect, ctx);
        CGFloat bandH = (CGFloat)bandHMM * scaleY;
        CGFloat bandTop = rect.origin.y + bandH;
        CGContextSetFillColorWithColor(ctx, lb_gray_white());
        CGContextFillRect(ctx, CGRectMake(rect.origin.x, rect.origin.y, rect.size.width, bandH));

        NSString *bits = [card[@"barcodeBits"] isKindOfClass:[NSString class]] ? card[@"barcodeBits"] : @"";
        double leftQuiet = lb_num(card, @"leftQuietMM", 0.0);
        double barsW = lb_num(card, @"barsWidthMM", 0.0);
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
        double symSideMM = lb_num(card, @"qrSymbolSideMM", 0.0);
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

static NSArray<NSArray<NSNumber *> *> *lb_crop_marks(double x, double y, double w, double h, double len, double offset) {
    double r = x + w, b = y + h;
    return @[
        @[@(x - offset - len), @(y), @(x - offset), @(y)],
        @[@(x), @(y - offset - len), @(x), @(y - offset)],
        @[@(r + offset), @(y), @(r + offset + len), @(y)],
        @[@(r), @(y - offset - len), @(r), @(y - offset)],
        @[@(x - offset - len), @(b), @(x - offset), @(b)],
        @[@(x), @(b + offset), @(x), @(b + offset + len)],
        @[@(r + offset), @(b), @(r + offset + len), @(b)],
        @[@(r), @(b + offset), @(r), @(b + offset + len)],
    ];
}

static LBPrintLayoutResult *lb_compute_layout(NSInteger count, NSPrintInfo *info, NSDictionary *tpl, BOOL booklet) {
    LBPrintLayoutResult *res = [[LBPrintLayoutResult alloc] init];
    double cardW = lb_num(tpl, @"cardWidthMM", 85.60);
    double cardH = lb_num(tpl, @"cardHeightMM", 53.98);
    double gap = lb_num(tpl, @"cardGapMM", 6.0);
    double cropLen = 4.0, cropOff = 1.0, cropExt = 5.0;
    double pad = 8.0;

    double paperW = lb_mm_from_pts(info.paperSize.width);
    double paperH = lb_mm_from_pts(info.paperSize.height);
    NSRect img = info.imageablePageBounds;
    double imgX = lb_mm_from_pts(img.origin.x);
    double imgY = lb_mm_from_pts(info.paperSize.height - NSMaxY(img));
    double imgW = lb_mm_from_pts(img.size.width);
    double imgH = lb_mm_from_pts(img.size.height);

    BOOL hasTarget = tpl[@"targetPageWidthMM"] != nil && [tpl[@"targetPageWidthMM"] doubleValue] > 0;
    if (booklet && hasTarget && [tpl[@"supportsBooklet"] boolValue]) {
        double tw = lb_num(tpl, @"targetPageWidthMM", 0);
        double th = lb_num(tpl, @"targetPageHeightMM", 0);
        double tmargin = lb_num(tpl, @"targetPageMarginMM", 6.0);
        double usableW = tw - 2 * tmargin;
        double usableH = th - 2 * tmargin;
        NSInteger pCols = usableW >= cardW ? 1 + (NSInteger)floor((usableW - cardW) / (cardW + gap)) : 0;
        NSInteger pRows = usableH >= cardH ? 1 + (NSInteger)floor((usableH - cardH) / (cardH + gap)) : 0;
        NSInteger cpp = pCols * pRows;
        double sheetW = paperW / 2.0, sheetH = paperH / 2.0;
        if (cpp <= 0 || tw > sheetW + 0.01 || th > sheetH + 0.01 || imgW < cardW || imgH < cardH) {
            res.paperTooSmall = YES;
            return res;
        }
        NSInteger perSheet = cpp * 4;
        NSInteger totalSheets = count > 0 ? (count + perSheet - 1) / perSheet : 1;
        res.sheetCount = totalSheets;
        res.cardsPerSheet = perSheet;
        res.sheetCols = 2;
        res.sheetRows = 2;
        res.targetPagesPerSheet = 4;
        res.cardsPerTargetPage = cpp;
        res.isBooklet = YES;
        NSMutableArray *pages = [NSMutableArray array];
        double halfX = paperW / 2.0 - imgX;
        double halfY = paperH / 2.0 - imgY;
        for (NSInteger s = 0; s < totalSheets; s++) {
            NSMutableArray *placed = [NSMutableArray array];
            NSInteger qPages[4] = { 2 * totalSheets - 1 - s, 2 * totalSheets + s, s, 4 * totalSheets - 1 - s };
            BOOL qRot[4] = { YES, YES, NO, NO };
            double qOx[4] = { halfX - tw, halfX, halfX - tw, halfX };
            double qOy[4] = { halfY - th, halfY - th, halfY, halfY };
            for (int q = 0; q < 4; q++) {
                NSInteger logicalPage = qPages[q];
                double ox = qOx[q], oy = qOy[q];
                double gw = pCols * cardW + (pCols - 1) * gap;
                double gh = pRows * cardH + (pRows - 1) * gap;
                double startX = ox + (tw - gw) / 2.0;
                double startY = oy + (th - gh) / 2.0;
                for (NSInteger slot = 0; slot < cpp; slot++) {
                    NSInteger cardIdx = logicalPage * cpp + slot;
                    if (cardIdx >= count) continue;
                    NSInteger r = slot / pCols;
                    NSInteger c = slot % pCols;
                    double cx = qRot[q] ? (ox + tw - (startX - ox) - (c + 1) * cardW - c * gap) : (startX + c * (cardW + gap));
                    double cy = qRot[q] ? (oy + th - (startY - oy) - (r + 1) * cardH - r * gap) : (startY + r * (cardH + gap));
                    [placed addObject:@{
                        @"cardIndex" : @(cardIdx),
                        @"x" : @(cx), @"y" : @(cy), @"w" : @(cardW), @"h" : @(cardH),
                        @"rot180" : @(qRot[q]),
                        @"cropMarks" : lb_crop_marks(cx, cy, cardW, cardH, cropLen, cropOff),
                    }];
                }
            }
            NSArray *foldMarks = @[
                @[@(0.0), @(halfY), @(imgW), @(halfY)],
                @[@(halfX), @(0.0), @(halfX), @(imgH)],
            ];
            NSArray *trimMarks = @[
                @[@(halfX - tw), @(0.0), @(halfX - tw), @(imgH)],
                @[@(halfX + tw), @(0.0), @(halfX + tw), @(imgH)],
                @[@(0.0), @(halfY - th), @(imgW), @(halfY - th)],
                @[@(0.0), @(halfY + th), @(imgW), @(halfY + th)],
            ];
            [pages addObject:@{ @"cards" : placed, @"targetCrops" : @[], @"foldMarks" : foldMarks, @"trimMarks" : trimMarks }];
        }
        res.pages = pages;
        return res;
    }

    if (hasTarget) {
        double tw = lb_num(tpl, @"targetPageWidthMM", 0);
        double th = lb_num(tpl, @"targetPageHeightMM", 0);
        double tmargin = lb_num(tpl, @"targetPageMarginMM", 6.0);
        double usableW = tw - 2 * tmargin;
        double usableH = th - 2 * tmargin;
        NSInteger pCols = usableW >= cardW ? 1 + (NSInteger)floor((usableW - cardW) / (cardW + gap)) : 0;
        NSInteger pRows = usableH >= cardH ? 1 + (NSInteger)floor((usableH - cardH) / (cardH + gap)) : 0;
        NSInteger cpp = pCols * pRows;
        double sAvailW = imgW - 2 * pad - 2 * cropExt;
        double sAvailH = imgH - 2 * pad - 2 * cropExt;
        NSInteger sCols = sAvailW >= tw ? 1 + (NSInteger)floor((sAvailW - tw) / (tw + gap)) : 0;
        NSInteger sRows = sAvailH >= th ? 1 + (NSInteger)floor((sAvailH - th) / (th + gap)) : 0;
        NSInteger pps = sCols * sRows;
        if (cpp <= 0 || pps <= 0) {
            res.paperTooSmall = YES;
            return res;
        }
        NSInteger perSheet = cpp * pps;
        NSInteger totalSheets = count > 0 ? (count + perSheet - 1) / perSheet : 1;
        res.sheetCount = totalSheets;
        res.cardsPerSheet = perSheet;
        res.sheetCols = sCols;
        res.sheetRows = sRows;
        res.targetPagesPerSheet = pps;
        res.cardsPerTargetPage = cpp;
        double gridW = sCols * tw + (sCols - 1) * gap;
        double gridH = sRows * th + (sRows - 1) * gap;
        double baseOriginX = (imgW - gridW) / 2.0;
        double baseOriginY = (imgH - gridH) / 2.0;
        NSMutableArray *pages = [NSMutableArray array];
        for (NSInteger s = 0; s < totalSheets; s++) {
            NSMutableArray *placed = [NSMutableArray array];
            NSMutableArray *tcrops = [NSMutableArray array];
            for (NSInteger p = 0; p < pps; p++) {
                NSInteger pr = p / sCols, pc = p % sCols;
                double px = baseOriginX + pc * (tw + gap);
                double py = baseOriginY + pr * (th + gap);
                BOOL anyCard = NO;
                double cgw = pCols * cardW + (pCols - 1) * gap;
                double cgh = pRows * cardH + (pRows - 1) * gap;
                double csx = px + (tw - cgw) / 2.0;
                double csy = py + (th - cgh) / 2.0;
                for (NSInteger sl = 0; sl < cpp; sl++) {
                    NSInteger idx = s * perSheet + p * cpp + sl;
                    if (idx >= count) break;
                    anyCard = YES;
                    NSInteger cr = sl / pCols, cc = sl % pCols;
                    double cx = csx + cc * (cardW + gap);
                    double cy = csy + cr * (cardH + gap);
                    [placed addObject:@{
                        @"cardIndex" : @(idx),
                        @"x" : @(cx), @"y" : @(cy), @"w" : @(cardW), @"h" : @(cardH),
                        @"rot180" : @NO,
                        @"cropMarks" : lb_crop_marks(cx, cy, cardW, cardH, cropLen, cropOff),
                    }];
                }
                if (anyCard) {
                    [tcrops addObjectsFromArray:lb_crop_marks(px, py, tw, th, cropLen, cropOff)];
                }
            }
            [pages addObject:@{ @"cards" : placed, @"targetCrops" : tcrops, @"foldMarks" : @[], @"trimMarks" : @[] }];
        }
        res.pages = pages;
        return res;
    }

    double availW = imgW - 2 * pad - 2 * cropExt;
    double availH = imgH - 2 * pad - 2 * cropExt;
    NSInteger cols = availW >= cardW ? 1 + (NSInteger)floor((availW - cardW) / (cardW + gap)) : 0;
    NSInteger rows = availH >= cardH ? 1 + (NSInteger)floor((availH - cardH) / (cardH + gap)) : 0;
    NSInteger perSheet = cols * rows;
    if (perSheet <= 0) {
        res.paperTooSmall = YES;
        return res;
    }
    NSInteger totalSheets = count > 0 ? (count + perSheet - 1) / perSheet : 1;
    res.sheetCount = totalSheets;
    res.cardsPerSheet = perSheet;
    res.sheetCols = cols;
    res.sheetRows = rows;
    double gridW = cols * cardW + (cols - 1) * gap;
    double gridH = rows * cardH + (rows - 1) * gap;
    double startX = (imgW - gridW) / 2.0;
    double startY = (imgH - gridH) / 2.0;
    NSMutableArray *pages = [NSMutableArray array];
    for (NSInteger s = 0; s < totalSheets; s++) {
        NSMutableArray *placed = [NSMutableArray array];
        for (NSInteger sl = 0; sl < perSheet; sl++) {
            NSInteger idx = s * perSheet + sl;
            if (idx >= count) break;
            NSInteger r = sl / cols, c = sl % cols;
            double cx = startX + c * (cardW + gap);
            double cy = startY + r * (cardH + gap);
            [placed addObject:@{
                @"cardIndex" : @(idx),
                @"x" : @(cx), @"y" : @(cy), @"w" : @(cardW), @"h" : @(cardH),
                @"rot180" : @NO,
                @"cropMarks" : lb_crop_marks(cx, cy, cardW, cardH, cropLen, cropOff),
            }];
        }
        [pages addObject:@{ @"cards" : placed, @"targetCrops" : @[], @"foldMarks" : @[], @"trimMarks" : @[] }];
    }
    res.pages = pages;
    return res;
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
@end

@implementation LBPrintTemplateAccessoryController

- (instancetype)initWithTemplates:(NSArray<NSDictionary *> *)templates initialId:(NSString *)initialId cardCount:(NSInteger)cardCount {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _templates = templates;
        _cardCount = cardCount;
        _selectedTemplateID = initialId ?: (templates.firstObject[@"id"] ?: @"id1");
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
        info.dictionary[LBPrintTemplateKey] = tpl[@"id"] ?: @"id1";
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

    if ([self.representedObject isKindOfClass:[NSPrintInfo class]]) {
        LBPrintLayoutResult *layout = lb_compute_layout(self.cardCount, (NSPrintInfo *)self.representedObject, tpl, active);
        if (layout.paperTooSmall) {
            self.summaryLabel.stringValue = active
                ? @"Does not fit as a 4-page folded booklet on current paper at real size."
                : @"Does not fit on current paper at real size.";
            self.warningLabel.stringValue = @"Choose a larger paper size or a smaller template.";
            self.warningLabel.hidden = NO;
        } else {
            self.summaryLabel.stringValue = [NSString stringWithFormat:@"%ld cards/sheet (%ld × %ld) • %ld sheet(s)",
                (long)layout.cardsPerSheet, (long)layout.sheetCols, (long)layout.sheetRows, (long)layout.sheetCount];
            self.warningLabel.hidden = YES;
        }
    }
}

- (NSArray<NSDictionary<NSPrintPanelAccessorySummaryKey, NSString *> *> *)localizedSummaryItems {
    NSDictionary *tpl = [self currentTemplate];
    return @[@{
        NSPrintPanelAccessorySummaryItemNameKey : @"Card Template",
        NSPrintPanelAccessorySummaryItemDescriptionKey : (tpl[@"menuTitle"] ?: @"Card"),
    }];
}

- (NSSet<NSString *> *)keyPathsForValuesAffectingPreview {
    return [NSSet setWithObjects:@"selectedTemplateID", @"bookletEnabled", nil];
}

@end

@interface LBCardPrintView : NSView
@property (nonatomic, strong) NSArray<LBPrintCardItem *> *items;
@property (nonatomic, strong) NSArray<NSDictionary *> *templates;
@property (nonatomic, strong) NSPrintInfo *configuredInfo;
@property (nonatomic, strong) LBPrintLayoutResult *layout;
@property (nonatomic, assign) double bwrMM;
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
    NSString *tplId = info.dictionary[LBPrintTemplateKey] ?: @"id1";
    BOOL booklet = [info.dictionary[LBPrintBookletKey] boolValue];
    NSDictionary *tpl = lb_find_template(self.templates, tplId);
    self.layout = lb_compute_layout((NSInteger)self.items.count, info, tpl, booklet);
    if (self.layout.paperTooSmall || self.layout.pages.count == 0) {
        *range = NSMakeRange(1, 0);
    } else {
        *range = NSMakeRange(1, self.layout.pages.count);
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
    NSInteger pageIdx = ([NSPrintOperation currentOperation].currentPage ?: 1) - 1;
    if (pageIdx < 0 || (NSUInteger)pageIdx >= self.layout.pages.count) return;
    NSDictionary *page = self.layout.pages[(NSUInteger)pageIdx];
    NSString *tplId = info.dictionary[LBPrintTemplateKey] ?: @"id1";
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
        NSString *initialTpl = [job[@"initialTemplateId"] isKindOfClass:[NSString class]] ? job[@"initialTemplateId"] : @"id1";
        double bwrMM = lb_num(job, @"bwrMM", 0.015);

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
            op.showsPrintPanel = YES;
            op.showsProgressPanel = YES;
            op.printPanel.options = (op.printPanel.options | NSPrintPanelShowsPreview | NSPrintPanelShowsPaperSize | NSPrintPanelShowsOrientation) & ~NSPrintPanelShowsScaling;

            LBPrintTemplateAccessoryController *acc = [[LBPrintTemplateAccessoryController alloc] initWithTemplates:templates initialId:initialTpl cardCount:(NSInteger)items.count];
            [op.printPanel addAccessoryController:acc];

            BOOL printed = [op runOperation];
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
