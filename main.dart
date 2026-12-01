import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:share_plus/share_plus.dart';
import 'package:archive/archive.dart';
import 'package:excel/excel.dart' as xl;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:image/image.dart' as img_lib;
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

const String kGithubRepo =
    String.fromEnvironment('GITHUB_REPO', defaultValue: 'krishna977047-hub/Id-card-maker-krishna');
const String kCurrentBuildTag =
    String.fromEnvironment('BUILD_TAG', defaultValue: 'local');

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const KrishnaIdMakerApp());
}

// ============================================================================
// OFFLINE AI FACE-FRAMING, STUDIO BG REMOVER, LOGO TRIM & SIGN CLEANER
// ============================================================================

bool _isSkinPixel(int r, int g, int b) {
  final double y = 0.299 * r + 0.587 * g + 0.114 * b;
  final double cb = 128.0 - 0.168736 * r - 0.331264 * g + 0.5 * b;
  final double cr = 128.0 + 0.5 * r - 0.418688 * g - 0.081312 * b;
  return y > 38 &&
      y < 245 &&
      cb >= 75 &&
      cb <= 130 &&
      cr >= 131 &&
      cr <= 178 &&
      r > g &&
      r > b &&
      (r - b) > 10;
}

double _weightedColorDist(int r1, int g1, int b1, int r2, int g2, int b2) {
  final int dr = r1 - r2;
  final int dg = g1 - g2;
  final int db = b1 - b2;
  final int rMean = (r1 + r2) >> 1;
  return math.sqrt(
    (((512 + rMean) * dr * dr) >> 8) +
        4 * dg * dg +
        (((767 - rMean) * db * db) >> 8),
  );
}

List<int>? _detectFaceRect(img_lib.Image src) {
  final int origW = src.width;
  final int origH = src.height;
  if (origW < 40 || origH < 40) return null;

  const int sw = 120;
  final int sh = math.max(40, (origH * sw / origW).round());
  final small = img_lib.copyResize(src, width: sw, height: sh);

  final int stride = sw + 1;
  final skinSum = Int32List((sh + 1) * stride);
  final darkSum = Int32List((sh + 1) * stride);

  for (int y = 0; y < sh; y++) {
    int rowSkin = 0;
    int rowDark = 0;
    final int rowOff = (y + 1) * stride;
    final int prevOff = y * stride;
    for (int x = 0; x < sw; x++) {
      final p = small.getPixel(x, y);
      final r = p.r.toInt();
      final g = p.g.toInt();
      final b = p.b.toInt();
      if (_isSkinPixel(r, g, b)) rowSkin++;
      final int lum = (0.299 * r + 0.587 * g + 0.114 * b).round();
      if (lum < 95) rowDark++;
      skinSum[rowOff + x + 1] = skinSum[prevOff + x + 1] + rowSkin;
      darkSum[rowOff + x + 1] = darkSum[prevOff + x + 1] + rowDark;
    }
  }

  int rectSum(Int32List table, int x, int y, int w, int h) {
    final int x1 = x.clamp(0, sw).toInt();
    final int y1 = y.clamp(0, sh).toInt();
    final int x2 = (x + w).clamp(0, sw).toInt();
    final int y2 = (y + h).clamp(0, sh).toInt();
    if (x2 <= x1 || y2 <= y1) return 0;
    return table[y2 * stride + x2] -
        table[y1 * stride + x2] -
        table[y2 * stride + x1] +
        table[y1 * stride + x1];
  }

  double bestScore = 0.0;
  int bestX = 0;
  int bestY = 0;
  int bestW = 0;
  int bestH = 0;

  final int minFw = math.max(12, (sw * 0.13).round());
  final int maxFw = math.min(sw - 4, (sw * 0.62).round());
  final int stepFw = math.max(3, (maxFw - minFw) ~/ 12);

  for (int fw = minFw; fw <= maxFw; fw += stepFw) {
    final int fh = (fw * 1.22).round();
    if (fh >= sh - 2) continue;
    final int maxY = math.min(sh - fh, (sh * 0.72).round());
    final int stepXY = math.max(2, fw ~/ 7);
    final double area = (fw * fh).toDouble();

    final int minX = (sw * 0.16).round();
    final int maxX = math.max(minX, (sw * 0.84).round() - fw);
    for (int y = 0; y <= maxY; y += stepXY) {
      for (int x = minX; x <= maxX; x += stepXY) {
        final double insideSkin = rectSum(skinSum, x, y, fw, fh) / area;
        if (insideSkin < 0.30 || insideSkin > 0.96) continue;

        final int lowerH = math.max(2, fh ~/ 2);
        final double lowerSkin =
            rectSum(skinSum, x, y + fh - lowerH, fw, lowerH) / (fw * lowerH);
        if (lowerSkin < 0.30) continue;

        final int eyeH = math.max(2, (fh * 0.32).round());
        final double eyeDark =
            rectSum(darkSum, x, y + (fh * 0.18).round(), fw, eyeH) /
                (fw * eyeH);

        final int sideW = math.max(3, fw ~/ 3);
        final int leftS = rectSum(skinSum, x - sideW, y, sideW, fh);
        final int rightS = rectSum(skinSum, x + fw, y, sideW, fh);
        final double sideSkin = (leftS + rightS) / (2.0 * sideW * fh);

        final double contrastRatio = (insideSkin - sideSkin * 0.75);
        if (contrastRatio <= 0.12) continue;

        final double cx = x + fw * 0.5;
        final double cy = y + fh * 0.5;
        final double centerBias =
            1.0 - 0.65 * ((cx - sw * 0.5).abs() / (sw * 0.5));
        final double upperBias = 1.0 - 0.30 * (cy / sh);
        final double eyeBonus = 1.0 + math.min(0.28, eyeDark * 0.9);
        final double sizeBonus = math.sqrt(fw / sw);

        final double score = contrastRatio *
            insideSkin *
            centerBias *
            upperBias *
            eyeBonus *
            sizeBonus;

        if (score > bestScore) {
          bestScore = score;
          bestX = x;
          bestY = y;
          bestW = fw;
          bestH = fh;
        }
      }
    }
  }

  if (bestScore < 0.06 || bestW == 0) return null;

  final double scaleX = origW / sw;
  final double scaleY = origH / sh;
  return [
    (bestX * scaleX).round(),
    (bestY * scaleY).round(),
    (bestW * scaleX).round(),
    (bestH * scaleY).round(),
  ];
}

img_lib.Image _smartFacePassportCrop(img_lib.Image image, bool faceAutoZoom) {
  final int w = image.width;
  final int h = image.height;

  if (faceAutoZoom) {
    final face = _detectFaceRect(image);
    if (face != null) {
      final double fx = face[0].toDouble();
      final double fy = face[1].toDouble();
      final double fw = face[2].toDouble();
      final double fh = face[3].toDouble();

      double cropW = fw * 2.25;
      final double minW = w * 0.24;
      final double maxW = math.min(w.toDouble(), h * 3.0 / 4.0);
      if (cropW < minW) cropW = math.min(minW, maxW);
      if (cropW > maxW) cropW = maxW;
      double cropH = cropW * 4.0 / 3.0;
      if (cropH > h) {
        cropH = h.toDouble();
        cropW = cropH * 3.0 / 4.0;
      }

      final int cw = cropW.round().clamp(1, w).toInt();
      final int ch = cropH.round().clamp(1, h).toInt();
      final double faceCenterX = fx + fw * 0.5;
      // Blend toward image horizontal center if face is slightly off so person stays centered in box
      final double targetCx = (faceCenterX * 0.85 + (w * 0.5) * 0.15) - cw * 0.5;
      final int cx = targetCx.round().clamp(0, w - cw).toInt();
      final int cy = (fy - fh * 0.52).round().clamp(0, h - ch).toInt();

      return img_lib.copyCrop(image, x: cx, y: cy, width: cw, height: ch);
    }
  }

  int targetW = w;
  int targetH = (w * 4 / 3).round();
  if (targetH > h) {
    targetH = h;
    targetW = (h * 3 / 4).round();
  }
  final int maxY = h - targetH;
  final int cropX = (w - targetW) ~/ 2;
  final int cropY =
      (maxY * 0.22).round().clamp(0, maxY > 0 ? maxY : 0).toInt();
  return img_lib.copyCrop(
    image,
    x: cropX,
    y: cropY,
    width: targetW,
    height: targetH,
  );
}

img_lib.Image _smartStudioBackgroundRemove(
  img_lib.Image image,
  int targetBgHex,
  double sensitivity,
) {
  final int w = image.width;
  final int h = image.height;
  final int total = w * h;

  final rArr = Uint8List(total);
  final gArr = Uint8List(total);
  final bArr = Uint8List(total);
  for (int y = 0; y < h; y++) {
    final int rowOff = y * w;
    for (int x = 0; x < w; x++) {
      final p = image.getPixel(x, y);
      rArr[rowOff + x] = p.r.toInt();
      gArr[rowOff + x] = p.g.toInt();
      bArr[rowOff + x] = p.b.toInt();
    }
  }

  List<int> avgZone(int x0, int y0, int x1, int y1) {
    int rs = 0, gs = 0, bs = 0, c = 0;
    for (int y = y0.clamp(0, h - 1).toInt();
        y <= y1.clamp(0, h - 1).toInt();
        y += 2) {
      for (int x = x0.clamp(0, w - 1).toInt();
          x <= x1.clamp(0, w - 1).toInt();
          x += 2) {
        final idx = y * w + x;
        if (_isSkinPixel(rArr[idx], gArr[idx], bArr[idx])) continue;
        rs += rArr[idx];
        gs += gArr[idx];
        bs += bArr[idx];
        c++;
      }
    }
    if (c == 0) return [235, 235, 235];
    return [(rs / c).round(), (gs / c).round(), (bs / c).round()];
  }

  final List<List<int>> bgSeeds = [
    avgZone(0, 0, w ~/ 3, 18),
    avgZone(w ~/ 3, 0, (w * 2) ~/ 3, 16),
    avgZone((w * 2) ~/ 3, 0, w - 1, 18),
    avgZone(0, h ~/ 5, 16, (h * 0.62).round()),
    avgZone(w - 17, h ~/ 5, w - 1, (h * 0.62).round()),
  ];

  double minSeedDist(int r, int g, int b) {
    double best = 9999.0;
    for (final s in bgSeeds) {
      final d = _weightedColorDist(r, g, b, s[0], s[1], s[2]);
      if (d < best) best = d;
    }
    return best;
  }

  bool isProtectedCore(int x, int y) {
    // Generous head + face + ears oval so background color NEVER bleeds onto face
    final double fx = (x - w * 0.50) / (w * 0.27);
    final double fy = (y - h * 0.39) / (h * 0.23);
    if (fx * fx + fy * fy <= 1.0) return true;
    // Neck + shoulders + torso protection
    if (y >= (h * 0.56).round()) {
      final double t = (y - h * 0.56) / (h * 0.44);
      final double halfSpan = w * (0.20 + 0.24 * t);
      if ((x - w * 0.50).abs() <= halfSpan) return true;
    }
    return false;
  }

  final visited = Uint8List(total);
  final bgMask = Uint8List(total);
  final queue = Queue<int>();

  void trySeed(int x, int y) {
    final idx = y * w + x;
    if (visited[idx] != 0) return;
    if (isProtectedCore(x, y)) return;
    final r = rArr[idx], g = gArr[idx], b = bArr[idx];
    if (_isSkinPixel(r, g, b)) return;
    visited[idx] = 1;
    bgMask[idx] = 255;
    queue.add(idx);
  }

  for (int x = 0; x < w; x++) {
    trySeed(x, 0);
    trySeed(x, 1);
  }
  final int sideLimit = (h * 0.80).round();
  for (int y = 0; y < sideLimit; y++) {
    trySeed(0, y);
    trySeed(w - 1, y);
  }

  final double strictThresh = sensitivity * 2.15;
  final double softThresh = sensitivity * 3.05;
  final double localStepThresh = sensitivity * 0.62;

  while (queue.isNotEmpty) {
    final int cur = queue.removeFirst();
    final int cx = cur % w;
    final int cy = cur ~/ w;
    final int cr = rArr[cur], cg = gArr[cur], cb = bArr[cur];

    for (int d = 0; d < 4; d++) {
      final int nx = d == 0
          ? cx + 1
          : d == 1
              ? cx - 1
              : cx;
      final int ny = d == 2
          ? cy + 1
          : d == 3
              ? cy - 1
              : cy;
      if (nx < 0 || nx >= w || ny < 0 || ny >= h) continue;
      final int nIdx = ny * w + nx;
      if (visited[nIdx] != 0) continue;
      if (isProtectedCore(nx, ny)) continue;

      final int nr = rArr[nIdx], ng = gArr[nIdx], nb = bArr[nIdx];
      if (_isSkinPixel(nr, ng, nb) || (nr > 75 && nr > nb + 14 && ng > nb + 6)) continue;

      final double seedD = minSeedDist(nr, ng, nb);
      final double localD = _weightedColorDist(cr, cg, cb, nr, ng, nb);

      if (seedD <= strictThresh ||
          (localD <= localStepThresh && seedD <= softThresh)) {
        visited[nIdx] = 1;
        bgMask[nIdx] = 255;
        queue.add(nIdx);
      }
    }
  }

  var alphaMask = Uint8List.fromList(bgMask);
  for (int pass = 0; pass < 2; pass++) {
    final next = Uint8List(total);
    for (int y = 1; y < h - 1; y++) {
      final int row = y * w;
      for (int x = 1; x < w - 1; x++) {
        final int sum = alphaMask[row - w + x - 1] +
            alphaMask[row - w + x] +
            alphaMask[row - w + x + 1] +
            alphaMask[row + x - 1] +
            alphaMask[row + x] * 2 +
            alphaMask[row + x + 1] +
            alphaMask[row + w + x - 1] +
            alphaMask[row + w + x] +
            alphaMask[row + w + x + 1];
        next[row + x] = (sum ~/ 10).clamp(0, 255).toInt();
      }
    }
    for (int x = 0; x < w; x++) {
      next[x] = alphaMask[x];
      next[(h - 1) * w + x] = alphaMask[(h - 1) * w + x];
    }
    for (int y = 0; y < h; y++) {
      next[y * w] = alphaMask[y * w];
      next[y * w + w - 1] = alphaMask[y * w + w - 1];
    }
    alphaMask = next;
  }

  final int bgR = (targetBgHex >> 16) & 0xFF;
  final int bgG = (targetBgHex >> 8) & 0xFF;
  final int bgB = targetBgHex & 0xFF;

  // Pure uniform solid background color (zero mixed shades / gradient patches)
  for (int y = 0; y < h; y++) {
    final int row = y * w;
    for (int x = 0; x < w; x++) {
      final int idx = row + x;
      final int aInt = alphaMask[idx];
      if (aInt == 0) continue;

      if (aInt >= 200) {
        image.setPixel(x, y, img_lib.ColorRgb8(bgR, bgG, bgB));
      } else {
        final double a = aInt / 255.0;
        final double inv = 1.0 - a;
        final int fr =
            (rArr[idx] * inv + bgR * a).round().clamp(0, 255).toInt();
        final int fg =
            (gArr[idx] * inv + bgG * a).round().clamp(0, 255).toInt();
        final int fb =
            (bArr[idx] * inv + bgB * a).round().clamp(0, 255).toInt();
        image.setPixel(x, y, img_lib.ColorRgb8(fr, fg, fb));
      }
    }
  }

  return image;
}

Uint8List _photoAutoCorrectWorker(Map<String, dynamic> args) {
  final Uint8List rawBytes = args['bytes'] as Uint8List;
  final bool autoCorrect = args['autoCorrect'] as bool;
  final bool faceAutoCrop = args['faceAutoCrop'] as bool;
  final bool removeBg = args['removeBg'] as bool;
  final int targetBgHex = args['bgHex'] as int;
  final double bgSensitivity = (args['bgSensitivity'] as num).toDouble();

  final decoded = img_lib.decodeImage(rawBytes);
  if (decoded == null) return rawBytes;

  var image = img_lib.bakeOrientation(decoded);

  if (autoCorrect || faceAutoCrop) {
    image = _smartFacePassportCrop(image, faceAutoCrop);
    image = img_lib.copyResize(image, width: 450, height: 600);
  } else if (image.width > 900) {
    image = img_lib.copyResize(image, width: 720);
  }

  if (removeBg) {
    image = _smartStudioBackgroundRemove(image, targetBgHex, bgSensitivity);
  }

  if (autoCorrect) {
    image = img_lib.adjustColor(
      image,
      brightness: 1.06,
      contrast: 1.10,
      saturation: 1.07,
    );
  }

  return Uint8List.fromList(img_lib.encodeJpg(image, quality: 92));
}

/// Auto-removes outer white margins of ANY School Logo and tightly crops it into a crisp 360x360 transparent PNG!
Uint8List _logoCleanTrimWorker(Uint8List rawBytes) {
  final decoded = img_lib.decodeImage(rawBytes);
  if (decoded == null) return rawBytes;
  var src = img_lib.bakeOrientation(decoded);
  if (src.width > 900 || src.height > 900) {
    src = src.width >= src.height
        ? img_lib.copyResize(src, width: 800)
        : img_lib.copyResize(src, height: 800);
  }

  final int w = src.width;
  final int h = src.height;
  final out = img_lib.Image(width: w, height: h, numChannels: 4);

  // Copy pixels into RGBA
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final p = src.getPixel(x, y);
      final int a = src.numChannels >= 4 ? p.a.toInt() : 255;
      out.setPixel(x, y, img_lib.ColorRgba8(p.r.toInt(), p.g.toInt(), p.b.toInt(), a));
    }
  }

  // Border flood-fill to remove outer white/light-gray rectangle while preserving inner white (like book pages!)
  final visited = Uint8List(w * h);
  final queue = Queue<int>();

  bool isOuterWhite(int x, int y) {
    final p = out.getPixel(x, y);
    if (p.a.toInt() < 30) return true;
    final r = p.r.toInt(), g = p.g.toInt(), b = p.b.toInt();
    final int maxC = math.max(r, math.max(g, b));
    final int minC = math.min(r, math.min(g, b));
    return r > 225 && g > 225 && b > 225 && (maxC - minC) < 28;
  }

  void seed(int x, int y) {
    final idx = y * w + x;
    if (visited[idx] != 0) return;
    if (!isOuterWhite(x, y)) return;
    visited[idx] = 1;
    out.setPixel(x, y, img_lib.ColorRgba8(255, 255, 255, 0));
    queue.add(idx);
  }

  for (int x = 0; x < w; x++) {
    seed(x, 0);
    seed(x, h - 1);
  }
  for (int y = 0; y < h; y++) {
    seed(0, y);
    seed(w - 1, y);
  }

  while (queue.isNotEmpty) {
    final cur = queue.removeFirst();
    final cx = cur % w;
    final cy = cur ~/ w;
    for (int d = 0; d < 4; d++) {
      final nx = d == 0
          ? cx + 1
          : d == 1
              ? cx - 1
              : cx;
      final ny = d == 2
          ? cy + 1
          : d == 3
              ? cy - 1
              : cy;
      if (nx < 0 || nx >= w || ny < 0 || ny >= h) continue;
      final nIdx = ny * w + nx;
      if (visited[nIdx] != 0) continue;
      if (!isOuterWhite(nx, ny)) continue;
      visited[nIdx] = 1;
      out.setPixel(nx, ny, img_lib.ColorRgba8(255, 255, 255, 0));
      queue.add(nIdx);
    }
  }

  // Tight bounding box of visible logo pixels
  int minX = w, minY = h, maxX = -1, maxY = -1;
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final p = out.getPixel(x, y);
      if (p.a.toInt() > 40) {
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
    }
  }

  if (maxX <= minX || maxY <= minY) {
    return Uint8List.fromList(img_lib.encodePng(out));
  }

  final int pad = math.max(2, (math.max(maxX - minX, maxY - minY) * 0.03).round());
  final int cx = (minX - pad).clamp(0, w - 1).toInt();
  final int cy = (minY - pad).clamp(0, h - 1).toInt();
  final int cw = ((maxX + pad) - cx + 1).clamp(1, w - cx).toInt();
  final int ch = ((maxY + pad) - cy + 1).clamp(1, h - cy).toInt();

  final cropped = img_lib.copyCrop(out, x: cx, y: cy, width: cw, height: ch);

  // Place centered inside crisp 360x360 square transparent canvas
  final int side = math.max(cw, ch);
  final square = img_lib.Image(width: side, height: side, numChannels: 4);
  final int ox = (side - cw) ~/ 2;
  final int oy = (side - ch) ~/ 2;
  img_lib.compositeImage(square, cropped, dstX: ox, dstY: oy);

  final resized = img_lib.copyResize(square, width: 360, height: 360);
  return Uint8List.fromList(img_lib.encodePng(resized));
}

/// Cleans paper background from Principal Signature, bolds ink strokes, and tightly auto-crops all white space!
Uint8List _signatureCleanTrimWorker(Uint8List rawBytes) {
  final decoded = img_lib.decodeImage(rawBytes);
  if (decoded == null) return rawBytes;
  var src = img_lib.bakeOrientation(decoded);
  if (src.width > 1000) {
    src = img_lib.copyResize(src, width: 900);
  }

  final int w = src.width;
  final int h = src.height;

  // Estimate paper background luminance from corners
  int bgSum = 0, bgC = 0;
  for (int y = 0; y < math.min(20, h); y += 2) {
    for (int x = 0; x < math.min(20, w); x += 2) {
      final p = src.getPixel(x, y);
      bgSum += (0.299 * p.r + 0.587 * p.g + 0.114 * p.b).round();
      bgC++;
    }
  }
  final int paperLum = bgC > 0 ? (bgSum ~/ bgC) : 235;
  final int cutLum = (paperLum - 32).clamp(145, 215).toInt();

  final out = img_lib.Image(width: w, height: h, numChannels: 4);
  int minX = w, minY = h, maxX = -1, maxY = -1;

  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final p = src.getPixel(x, y);
      final int r = p.r.toInt(), g = p.g.toInt(), b = p.b.toInt();
      final int aIn = src.numChannels >= 4 ? p.a.toInt() : 255;
      final int lum = (0.299 * r + 0.587 * g + 0.114 * b).round();
      final int chroma = math.max(r, math.max(g, b)) - math.min(r, math.min(g, b));

      // Keep colored ink (blue/red/purple) OR dark pen strokes; remove paper texture/shadows
      final bool isInk = aIn > 40 && (lum < cutLum || (chroma > 30 && lum < paperLum - 15));
      if (!isInk) {
        out.setPixel(x, y, img_lib.ColorRgba8(0, 0, 0, 0));
      } else {
        // Slightly darken ink so handwritten signature looks bold & crisp on ID card
        final int nr = (r * 0.72).round().clamp(0, 255).toInt();
        final int ng = (g * 0.72).round().clamp(0, 255).toInt();
        final int nb = (b * 0.85).round().clamp(0, 255).toInt();
        out.setPixel(x, y, img_lib.ColorRgba8(nr, ng, nb, 255));
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
    }
  }

  if (maxX <= minX || maxY <= minY) {
    return Uint8List.fromList(img_lib.encodePng(out));
  }

  // Tight crop around ink so signature fills the entire signature box (no microscopic sign!)
  final int pad = math.max(4, ((maxY - minY) * 0.08).round());
  final int cx = (minX - pad).clamp(0, w - 1).toInt();
  final int cy = (minY - pad).clamp(0, h - 1).toInt();
  final int cw = ((maxX + pad) - cx + 1).clamp(1, w - cx).toInt();
  final int ch = ((maxY + pad) - cy + 1).clamp(1, h - cy).toInt();

  final cropped = img_lib.copyCrop(out, x: cx, y: cy, width: cw, height: ch);
  final finalImg = cw > 500 ? img_lib.copyResize(cropped, width: 500) : cropped;
  return Uint8List.fromList(img_lib.encodePng(finalImg));
}


/// Analyzes a CorelDRAW template image to auto-detect header height, footer height,
/// and the clean white/light content zone so Student Photo & Data never overlap!
Map<String, double> _analyzeCorelTemplateWorker(Map<String, dynamic> args) {
  final Uint8List bytes = args['bytes'] as Uint8List;
  final bool isHorizontal = args['isHorizontal'] as bool;
  final decoded = img_lib.decodeImage(bytes);
  if (decoded == null) {
    return {'headerScale': 1.0, 'footerScale': 1.0, 'photoScale': 0.92, 'gap': 10.0, 'textY': 0.0};
  }
  final src = img_lib.copyResize(img_lib.bakeOrientation(decoded), width: 160);
  final int w = src.width;
  final int h = src.height;

  // Compute how "light/blank" each horizontal row is (0.0 = solid colored graphic, 1.0 = blank white/light)
  final List<double> rowLight = List<double>.filled(h, 0.0);
  for (int y = 0; y < h; y++) {
    int lightPx = 0;
    int totalPx = 0;
    for (int x = (w * 0.12).round(); x < (w * 0.88).round(); x++) {
      final p = src.getPixel(x, y);
      final int r = p.r.toInt(), g = p.g.toInt(), b = p.b.toInt();
      final int lum = (0.299 * r + 0.587 * g + 0.114 * b).round();
      final int chroma = math.max(r, math.max(g, b)) - math.min(r, math.min(g, b));
      if (lum > 218 && chroma < 38) lightPx++;
      totalPx++;
    }
    rowLight[y] = totalPx > 0 ? lightPx / totalPx : 0.0;
  }

  // Find where top header artwork ends (first sustained blank/light band after top 10%)
  int headerEndY = (h * (isHorizontal ? 0.25 : 0.21)).round();
  for (int y = (h * 0.10).round(); y < (h * 0.45).round(); y++) {
    if (rowLight[y] > 0.62 && rowLight[math.min(h - 1, y + 2)] > 0.62) {
      headerEndY = y;
      break;
    }
  }

  // Find where bottom footer artwork starts (scan upward from bottom 8%)
  int footerStartY = (h * (isHorizontal ? 0.86 : 0.89)).round();
  for (int y = (h * 0.92).round(); y > (h * 0.65).round(); y--) {
    if (rowLight[y] > 0.62 && rowLight[math.max(0, y - 2)] > 0.62) {
      footerStartY = y;
      break;
    }
  }

  final double baseHeadPct = isHorizontal ? 0.255 : 0.21;
  final double baseFootPct = isHorizontal ? 0.14 : 0.108;
  final double detectedHeadPct = (headerEndY / h).clamp(0.14, 0.36);
  final double detectedFootPct = ((h - footerStartY) / h).clamp(0.06, 0.24);

  final double headerScale = (detectedHeadPct / baseHeadPct).clamp(0.72, 1.38);
  final double footerScale = (detectedFootPct / baseFootPct).clamp(0.72, 1.35);

  // If safe middle area is tighter than usual, slightly scale photo down so zero overlap occurs
  final double safeMiddlePct = (footerStartY - headerEndY) / h;
  final double photoScale = safeMiddlePct < 0.56 ? 0.84 : (safeMiddlePct < 0.64 ? 0.92 : 0.98);
  final double gap = safeMiddlePct < 0.58 ? 8.0 : 12.0;

  return {
    'headerScale': headerScale,
    'footerScale': footerScale,
    'photoScale': photoScale,
    'gap': gap,
    'textY': 2.0,
  };
}

class PcFontEntry {
  final String name;
  final String path;
  const PcFontEntry(this.name, this.path);
}

class AppFonts {
  static const List<String> families = [
    'Poppins', 'Roboto', 'Montserrat', 'Inter', 'Open Sans', 'Lato', 'Oswald', 'Raleway',
    'Ubuntu', 'Merriweather', 'Playfair Display', 'Nunito', 'Lora', 'PT Sans', 'Work Sans',
    'Quicksand', 'Mulish', 'Rubik', 'Noto Sans', 'Fira Sans', 'Bitter', 'Cabin', 'Inconsolata',
    'Cinzel', 'Abel', 'Barlow', 'Catamaran', 'Comfortaa', 'Dosis', 'EB Garamond', 'Exo 2',
    'Josefin Sans', 'Kanit', 'Oxygen', 'Pacifico', 'Prompt', 'Archivo', 'Cairo',
    'Cinzel Decorative', 'Cookie', 'Courgette', 'Dancing Script', 'Fredoka', 'Great Vibes',
    'Karla', 'Libre Baskerville', 'Lobster', 'Maven Pro', 'Monda',
    'Overpass', 'Parisienne', 'Patua One', 'Philosopher', 'Prata', 'Questrial',
    'Sacramento', 'Satisfy', 'Signika', 'Titillium Web', 'Varela Round',
    'Yanone Kaffeesatz', 'Zilla Slab'
  ];

  static final Map<String, String> _registeredPcFonts = {};
  static final Map<String, pw.Font> _pdfFontCache = {};
  static List<PcFontEntry> _pcFontsCache = [];

  static Future<List<PcFontEntry>> scanPcInstalledFonts() async {
    if (_pcFontsCache.isNotEmpty) return _pcFontsCache;
    final List<PcFontEntry> found = [];
    final Set<String> seen = {};
    final List<String> dirs = [];

    if (!kIsWeb && Platform.isWindows) {
      dirs.add(r'C:\Windows\Fonts');
      final localApp = Platform.environment['LOCALAPPDATA'];
      if (localApp != null && localApp.isNotEmpty) {
        dirs.add('$localApp\Microsoft\Windows\Fonts');
      }
    } else if (!kIsWeb && Platform.isLinux) {
      dirs.addAll(['/usr/share/fonts', '/usr/local/share/fonts']);
    } else if (!kIsWeb && Platform.isMacOS) {
      dirs.addAll(['/System/Library/Fonts', '/Library/Fonts']);
    }

    for (final dPath in dirs) {
      try {
        final d = Directory(dPath);
        if (!d.existsSync()) continue;
        for (final entity in d.listSync(recursive: true)) {
          if (entity is File) {
            final lower = entity.path.toLowerCase();
            if (lower.endsWith('.ttf') || lower.endsWith('.otf')) {
              final fname = entity.path.split(Platform.pathSeparator).last;
              final cleanName = fname
                  .replaceAll(RegExp(r'\.(ttf|otf)$', caseSensitive: false), '')
                  .replaceAll('_', ' ')
                  .trim();
              if (cleanName.isNotEmpty && seen.add(cleanName.toLowerCase())) {
                found.add(PcFontEntry(cleanName, entity.path));
              }
            }
          }
        }
      } catch (_) {}
    }

    found.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    _pcFontsCache = found;
    return found;
  }

  static Future<String?> loadCustomFontFile(String filePath, {String? customName}) async {
    try {
      final f = File(filePath);
      if (!f.existsSync()) return null;
      final fname = filePath.split(Platform.pathSeparator).last;
      final family = customName ??
          'PC_${fname.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')}';
      if (!_registeredPcFonts.containsKey(family)) {
        final bytes = await f.readAsBytes();
        final loader = FontLoader(family);
        loader.addFont(Future.value(ByteData.view(bytes.buffer)));
        await loader.load();
        _registeredPcFonts[family] = filePath;
        try {
          _pdfFontCache[filePath] = pw.Font.ttf(ByteData.view(bytes.buffer));
        } catch (_) {}
      }
      return family;
    } catch (_) {
      return null;
    }
  }

  static pw.Font? getPdfFontForPath(String? path) {
    if (path == null || path.isEmpty) return null;
    if (_pdfFontCache.containsKey(path)) return _pdfFontCache[path];
    try {
      final f = File(path);
      if (f.existsSync()) {
        final bytes = f.readAsBytesSync();
        final font = pw.Font.ttf(ByteData.view(bytes.buffer));
        _pdfFontCache[path] = font;
        return font;
      }
    } catch (_) {}
    return null;
  }

  static TextStyle style(String family, TextStyle base, {String? customFontPath}) {
    if (customFontPath != null &&
        customFontPath.isNotEmpty &&
        _registeredPcFonts.containsKey(family)) {
      return base.copyWith(fontFamily: family);
    }
    try {
      return GoogleFonts.getFont(family, textStyle: base);
    } catch (_) {
      return base.copyWith(fontFamily: family);
    }
  }
}


// ============================================================================
// OFFLINE 1-YEAR DEVICE-LOCKED LICENSE ENGINE (SYNCED WITH KEYGEN APP)
// ============================================================================

class LicenseResult {
  final bool valid;
  final bool expired;
  final DateTime? expiryDate;
  final String expYmd;
  final String message;

  const LicenseResult({
    required this.valid,
    this.expired = false,
    this.expiryDate,
    this.expYmd = '',
    this.message = '',
  });
}

class LicenseEngine {
  static const String _secretSalt = 'SKG#KRISHNA_PRO_2026_JBP_8770179858';
  static const String _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  static String generateDeviceId() {
    final rng = math.Random.secure();
    String part(int n) =>
        List.generate(n, (_) => _alphabet[rng.nextInt(_alphabet.length)]).join();
    return 'SKG-${part(4)}-${part(4)}';
  }

  static String computeSignature(String deviceId, String expYmd) {
    final String payload = '$_secretSalt|${deviceId.trim().toUpperCase()}|${expYmd.trim()}';
    int h1 = 0x811c9dc5;
    int h2 = 0x9e3779b9;
    for (int i = 0; i < payload.length; i++) {
      final int c = payload.codeUnitAt(i);
      h1 = ((h1 ^ c) * 0x01000193) & 0xFFFFFFFF;
      h2 = (((h2 ^ ((c + i * 31) & 0xFFFFFFFF)) * 0x85ebca6b) ^ (h1 >> 13)) & 0xFFFFFFFF;
    }
    h1 = ((h1 ^ (h1 >> 16)) * 0x85ebca6b) & 0xFFFFFFFF;
    h1 = ((h1 ^ (h1 >> 13)) * 0xc2b2ae35) & 0xFFFFFFFF;
    h1 = (h1 ^ (h1 >> 16)) & 0xFFFFFFFF;

    h2 = ((h2 ^ (h2 >> 16)) * 0xc2b2ae35) & 0xFFFFFFFF;
    h2 = ((h2 ^ (h2 >> 13)) * 0x85ebca6b) & 0xFFFFFFFF;
    h2 = (h2 ^ (h2 >> 16)) & 0xFFFFFFFF;

    final StringBuffer sb = StringBuffer();
    for (int k = 0; k < 4; k++) {
      sb.write(_alphabet[(h1 >> (k * 5)) & 31]);
    }
    for (int k = 0; k < 4; k++) {
      sb.write(_alphabet[(h2 >> (k * 5)) & 31]);
    }
    return sb.toString();
  }

  static LicenseResult validateKey(String rawKey, String deviceId) {
    final cleaned = rawKey.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '');
    final parts = cleaned.split('-');
    if (parts.length != 3 || parts[0] != 'SKG' || parts[1].length != 8 || parts[2].length != 8) {
      return const LicenseResult(
        valid: false,
        message: 'Invalid Key Format! Format: SKG-YYYYMMDD-XXXXXXXX',
      );
    }
    final expYmd = parts[1];
    final sig = parts[2];
    final year = int.tryParse(expYmd.substring(0, 4));
    final month = int.tryParse(expYmd.substring(4, 6));
    final day = int.tryParse(expYmd.substring(6, 8));
    if (year == null || month == null || day == null || month < 1 || month > 12 || day < 1 || day > 31) {
      return const LicenseResult(valid: false, message: 'Invalid Expiry Date in Key!');
    }
    final expected = computeSignature(deviceId, expYmd);
    if (sig != expected) {
      return const LicenseResult(
        valid: false,
        message: 'Galat License Key ya yeh key kisi aur Device ID ke liye bani hai!',
      );
    }
    final expDate = DateTime(year, month, day, 23, 59, 59);
    final now = DateTime.now();
    if (now.isAfter(expDate)) {
      return LicenseResult(
        valid: false,
        expired: true,
        expiryDate: expDate,
        expYmd: expYmd,
        message: 'Aapka 1-Year License ($day/$month/$year) expire ho chuka hai. Renew karwayein.',
      );
    }
    return LicenseResult(
      valid: true,
      expired: false,
      expiryDate: expDate,
      expYmd: expYmd,
      message: 'License Active!',
    );
  }
}

class KrishnaIdMakerApp extends StatelessWidget {
  const KrishnaIdMakerApp({super.key});

  @override
  Widget build(BuildContext context) {
    final bool isDesktop =
        !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);
    return MaterialApp(
      title: 'CardNova PRO v10.4',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorSchemeSeed: const Color(0xFF2563EB),
        scaffoldBackgroundColor: const Color(0xFF0B1120),
        visualDensity:
            isDesktop ? VisualDensity.compact : VisualDensity.standard,
      ),
      builder: (context, child) {
        if (!isDesktop || child == null) return child ?? const SizedBox();
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(0.88),
          ),
          child: child,
        );
      },
      home: const MainShell(),
    );
  }
}

// ======================= DATA MODELS & 200 CURVED 3-COLOR TEMPLATES =======================

class BrandPalette {
  final int primary;
  final int accent;
  const BrandPalette(this.primary, this.accent);
}

class StyleDef {
  final String key;
  final String label;
  const StyleDef(this.key, this.label);
}

class PaletteDef {
  final String name;
  final int p;
  final int s; // rich secondary blend color
  final int a; // bright accent
  final int bg;
  const PaletteDef(this.name, this.p, this.s, this.a, this.bg);
}

class CardTemplate {
  final int id; // 0..99
  final bool isHorizontal;
  final String code; // V-001..V-100 or H-001..H-100
  final String name;
  final String style;
  final String styleLabel;
  final Color primary;
  final Color secondary;
  final Color accent;
  final Color bgTint;
  final String defaultPhotoShape; // 'rounded', 'circle', 'square'

  const CardTemplate({
    required this.id,
    required this.isHorizontal,
    required this.code,
    required this.name,
    required this.style,
    required this.styleLabel,
    required this.primary,
    required this.secondary,
    required this.accent,
    required this.bgTint,
    required this.defaultPhotoShape,
  });
}

class TemplateCatalog {
  static const List<StyleDef> styles = [
    StyleDef('royal_wave', 'Royal Wave'),
    StyleDef('double_swoosh', 'Double Swoosh'),
    StyleDef('prism_slant', 'Prism Slant'),
    StyleDef('crest_shield', 'Crest Shield'),
    StyleDef('orbit_arc', 'Orbit Curve'),
    StyleDef('ribbon_flow', 'Ribbon Flow'),
    StyleDef('aurora_split', 'Aurora Split'),
    StyleDef('cyber_hex', 'Tech Curve'),
    StyleDef('luxe_badge', 'Luxe Arch'),
    StyleDef('mosaic_pro', 'Mosaic Wave'),
  ];

  static const List<PaletteDef> palettes = [
    PaletteDef('Navy Gold', 0xFF1E3A8A, 0xFF2563EB, 0xFFF59E0B, 0xFFEEF4FF),
    PaletteDef('Royal Purple', 0xFF581C87, 0xFF9333EA, 0xFFF43F5E, 0xFFFAF0FF),
    PaletteDef('Emerald Mint', 0xFF065F46, 0xFF059669, 0xFFF59E0B, 0xFFEAFBF3),
    PaletteDef('Crimson Gold', 0xFF991B1B, 0xFFDC2626, 0xFFFBBF24, 0xFFFFF1F1),
    PaletteDef('Ocean Cyan', 0xFF0C4A6E, 0xFF0284C7, 0xFF22D3EE, 0xFFEDF8FF),
    PaletteDef('Saffron Royal', 0xFF9A3412, 0xFFEA580C, 0xFFFACC15, 0xFFFFF5EB),
    PaletteDef('Indigo Magenta', 0xFF312E81, 0xFF4F46E5, 0xFFEC4899, 0xFFF2F0FF),
    PaletteDef('Teal Coral', 0xFF115E59, 0xFF0D9488, 0xFFFB7185, 0xFFECFCFA),
    PaletteDef('Maroon Amber', 0xFF7F1D1D, 0xFFB91C1C, 0xFFF59E0B, 0xFFFFF3F0),
    PaletteDef('Slate Electric', 0xFF0F172A, 0xFF1E293B, 0xFF38BDF8, 0xFFEFF5FB),
  ];

  static const List<String> _shapes = ['rounded', 'circle', 'square'];

  static final List<CardTemplate> vertical100 = _build(false);
  static final List<CardTemplate> horizontal100 = _build(true);

  static List<CardTemplate> _build(bool horizontal) {
    final prefix = horizontal ? 'H' : 'V';
    final List<CardTemplate> list = [];
    int idx = 0;
    for (int s = 0; s < styles.length; s++) {
      for (int p = 0; p < palettes.length; p++) {
        final st = styles[s];
        final pal = palettes[p];
        final numStr = (idx + 1).toString().padLeft(3, '0');
        list.add(CardTemplate(
          id: idx,
          isHorizontal: horizontal,
          code: '$prefix-$numStr',
          name: '${pal.name} ${st.label}',
          style: st.key,
          styleLabel: st.label,
          primary: Color(pal.p),
          secondary: Color(pal.s),
          accent: Color(pal.a),
          bgTint: Color(pal.bg),
          defaultPhotoShape: _shapes[(s + p) % 3],
        ));
        idx++;
      }
    }
    return list;
  }

  static CardTemplate getTemplate(int index, bool isHorizontal) {
    final list = isHorizontal ? horizontal100 : vertical100;
    final int safeIndex = index.clamp(0, list.length - 1).toInt();
    return list[safeIndex];
  }
}


class Student {
  String id;
  String rollNo;
  String name;
  String className;
  String fatherName;
  String dob;
  String mobile;
  String bloodGroup;
  String address;
  String pinCode;
  String customBackText;
  String customField1;
  String customField2;
  String? photoPath;
  String? rawPhotoPath;
  final Map<String, dynamic> preservedJson;

  Student({
    required this.id,
    required this.rollNo,
    required this.name,
    required this.className,
    required this.fatherName,
    required this.dob,
    required this.mobile,
    required this.bloodGroup,
    required this.address,
    required this.pinCode,
    this.customBackText = '',
    this.customField1 = '',
    this.customField2 = '',
    this.photoPath,
    this.rawPhotoPath,
    this.preservedJson = const <String, dynamic>{},
  });

  Map<String, dynamic> toJson() => {
        ...preservedJson,
        'id': id,
        'rollNo': rollNo,
        'name': name,
        'className': className,
        'fatherName': fatherName,
        'dob': dob,
        'mobile': mobile,
        'bloodGroup': bloodGroup,
        'address': address,
        'pinCode': pinCode,
        'customBackText': customBackText,
        'customField1': customField1,
        'customField2': customField2,
        'photoPath': photoPath,
        'rawPhotoPath': rawPhotoPath,
      };

  factory Student.fromJson(Map<String, dynamic> m) => Student(
        id: m['id']?.toString() ??
            DateTime.now().millisecondsSinceEpoch.toString(),
        rollNo: m['rollNo']?.toString() ?? '',
        name: m['name']?.toString() ?? '',
        className: m['className']?.toString() ?? '',
        fatherName: m['fatherName']?.toString() ?? '',
        dob: m['dob']?.toString() ?? '',
        mobile: m['mobile']?.toString() ?? '',
        bloodGroup: m['bloodGroup']?.toString() ?? '',
        address: m['address']?.toString() ?? '',
        pinCode: m['pinCode']?.toString() ?? '',
        customBackText: m['customBackText']?.toString() ?? '',
        customField1: m['customField1']?.toString() ?? '',
        customField2: m['customField2']?.toString() ?? '',
        photoPath: m['photoPath']?.toString(),
        rawPhotoPath: m['rawPhotoPath']?.toString(),
        preservedJson: Map<String, dynamic>.from(m),
      );
}



Path _editorRegularShapePath(Size size, {required bool star, int points = 5, List<Offset>? nodes}) {
  if (nodes != null && nodes.length >= 3) {
    final path = Path()..moveTo(nodes.first.dx * size.width, nodes.first.dy * size.height);
    for (final node in nodes.skip(1)) { path.lineTo(node.dx * size.width, node.dy * size.height); }
    return path..close();
  }
  final int count = star ? points * 2 : points;
  final double cx = size.width / 2;
  final double cy = size.height / 2;
  final double outer = math.min(size.width, size.height) * 0.48;
  final double inner = outer * 0.46;
  final path = Path();
  for (int i = 0; i < count; i++) {
    final double radius = star && i.isOdd ? inner : outer;
    final double angle = -math.pi / 2 + (2 * math.pi * i / count);
    final point = Offset(cx + math.cos(angle) * radius, cy + math.sin(angle) * radius);
    if (i == 0) { path.moveTo(point.dx, point.dy); } else { path.lineTo(point.dx, point.dy); }
  }
  return path..close();
}

String _editorShapeSvg(String type, int fill, int stroke, double strokeWidth, [List<Offset>? nodes, double smoothing = 0.0, List<Offset>? inHandles, List<Offset>? outHandles, bool closed = false, String dash = 'solid', String cap = 'round', String join = 'round', int gradientColor = 0xFF2563EB, bool gradientEnabled = false, bool gradientVertical = false, bool gradientRadial = false, double fillOpacity = 1.0, String strokeAlignment = 'center', double shadowBlur = 0.0, double shadowOffsetX = 0.0, double shadowOffsetY = 0.0, int shadowColor = 0xFF000000]) {
  if (type == 'freehand' || type == 'bezier') {
    final points = nodes ?? const <Offset>[];
    String pathData;
    if (type == 'bezier' && points.length >= 2 && inHandles?.length == points.length && outHandles?.length == points.length) {
      final buffer = StringBuffer('M ${(points.first.dx * 100).toStringAsFixed(2)} ${(points.first.dy * 100).toStringAsFixed(2)}');
      final segmentCount = closed ? points.length : points.length - 1;
      for (int i = 0; i < segmentCount; i++) {
        final j = (i + 1) % points.length;
        final p = points[i], next = points[j];
        final c1 = p + outHandles![i], c2 = next + inHandles![j];
        buffer.write(' C ${(c1.dx * 100).toStringAsFixed(2)} ${(c1.dy * 100).toStringAsFixed(2)} ${(c2.dx * 100).toStringAsFixed(2)} ${(c2.dy * 100).toStringAsFixed(2)} ${(next.dx * 100).toStringAsFixed(2)} ${(next.dy * 100).toStringAsFixed(2)}');
      }
      if (closed) buffer.write(' Z');
      pathData = buffer.toString();
    } else if (points.length < 3 || smoothing <= 0.001) {
      pathData = points.map((p) => '${(p.dx * 100).toStringAsFixed(2)},${(p.dy * 100).toStringAsFixed(2)}').toList().asMap().entries.map((e) => '${e.key == 0 ? 'M' : 'L'} ${e.value}').join(' ');
    } else {
      final buffer = StringBuffer('M ${(points.first.dx * 100).toStringAsFixed(2)} ${(points.first.dy * 100).toStringAsFixed(2)}');
      for (int i = 1; i < points.length - 1; i++) {
        final p = points[i], next = points[i + 1];
        final endX = p.dx + ((p.dx + next.dx) / 2 - p.dx) * smoothing;
        final endY = p.dy + ((p.dy + next.dy) / 2 - p.dy) * smoothing;
        buffer.write(' Q ${(p.dx * 100).toStringAsFixed(2)} ${(p.dy * 100).toStringAsFixed(2)} ${(endX * 100).toStringAsFixed(2)} ${(endY * 100).toStringAsFixed(2)}');
      }
      final last = points.last;
      buffer.write(' L ${(last.dx * 100).toStringAsFixed(2)} ${(last.dy * 100).toStringAsFixed(2)}');
      pathData = buffer.toString();
    }
    final strokeHex = '#${(fill & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
    final dashArray = dash == 'dashed' ? '6 4' : (dash == 'dotted' ? '1 3' : '');
    final bool canAlign = closed && strokeAlignment != 'center';
    final String clipShape = '<path d="$pathData" fill-rule="evenodd"/>';
    final String clipRegion = strokeAlignment == 'inside' ? clipShape : '<path d="M0 0H100V100H0Z $pathData" fill-rule="evenodd"/>';
    final String clipDef = canAlign ? '<defs><clipPath id="strokeClip">$clipRegion</clipPath></defs>' : '';
    final shadowHex = '#${(shadowColor & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
    final shadowOpacity = (((shadowColor >> 24) & 0xFF) / 255).toStringAsFixed(3);
    final shadowDx = shadowOffsetX.toStringAsFixed(2), shadowDy = shadowOffsetY.toStringAsFixed(2);
    final shadowSize = shadowBlur.clamp(0.0, 30.0);
    final shadowSvg = closed && (shadowBlur > 0 || shadowOffsetX.abs() > 0.01 || shadowOffsetY.abs() > 0.01)
        ? '<g transform="translate($shadowDx $shadowDy)" fill="$shadowHex" fill-opacity="$shadowOpacity" stroke="$shadowHex" stroke-linejoin="round"><path d="$pathData" stroke-width="${(shadowSize * 1.8 + 0.8).toStringAsFixed(2)}" stroke-opacity="0.10"/><path d="$pathData" stroke-width="${(shadowSize * 1.1 + 0.5).toStringAsFixed(2)}" stroke-opacity="0.18"/><path d="$pathData" stroke-width="0.35" stroke-opacity="0.32"/></g>'
        : '';
    return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">$shadowSvg$clipDef<path d="$pathData" fill="none" stroke="$strokeHex" stroke-width="${strokeWidth.clamp(0.5, 20)}" stroke-linecap="$cap" stroke-linejoin="$join" ${dashArray.isEmpty ? '' : 'stroke-dasharray="$dashArray"'} ${canAlign ? 'clip-path="url(#strokeClip)"' : ''}/></svg>';
  }
  final bool star = type == 'star';
  final int count = star ? 10 : 6;
  const double outer = 48;
  const double inner = outer * 0.46;
  final points = <String>[];
  if (nodes != null && nodes.length >= 3) {
    for (final node in nodes) { points.add('${(node.dx * 100).toStringAsFixed(2)},${(node.dy * 100).toStringAsFixed(2)}'); }
  } else {
    for (int i = 0; i < count; i++) {
      final double radius = star && i.isOdd ? inner : outer;
      final double angle = -math.pi / 2 + (2 * math.pi * i / count);
      points.add('${(50 + math.cos(angle) * radius).toStringAsFixed(2)},${(50 + math.sin(angle) * radius).toStringAsFixed(2)}');
    }
  }
  final String fillHex = '#${(fill & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  final String strokeHex = '#${(stroke & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  final String gradientHex = '#${(gradientColor & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  final String fillValue = gradientEnabled ? 'url(#layerGradient)' : fillHex;
  final String opacity = fillOpacity.clamp(0.0, 1.0).toStringAsFixed(3);
  final String defs = gradientEnabled ? (gradientRadial ? '<defs><radialGradient id="layerGradient"><stop offset="0%" stop-color="$fillHex" stop-opacity="$opacity"/><stop offset="100%" stop-color="$gradientHex" stop-opacity="$opacity"/></radialGradient></defs>' : '<defs><linearGradient id="layerGradient" x1="0%" y1="0%" x2="${gradientVertical ? '0%' : '100%'}" y2="${gradientVertical ? '100%' : '0%'}"><stop offset="0%" stop-color="$fillHex" stop-opacity="$opacity"/><stop offset="100%" stop-color="$gradientHex" stop-opacity="$opacity"/></linearGradient></defs>') : '';
  final String clipShape = '<polygon points="${points.join(' ')}"/>';
  final String clipRegion = strokeAlignment == 'inside' ? clipShape : '<path d="M0 0H100V100H0Z M ${points.join(' L ')} Z" fill-rule="evenodd"/>';
  final String clipDef = strokeAlignment == 'center' ? '' : '<defs><clipPath id="strokeClip">$clipRegion</clipPath></defs>';
  final shadowHex = '#${(shadowColor & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  final shadowOpacity = (((shadowColor >> 24) & 0xFF) / 255).toStringAsFixed(3);
  final shadowDx = shadowOffsetX.toStringAsFixed(2), shadowDy = shadowOffsetY.toStringAsFixed(2);
  final shadowSize = shadowBlur.clamp(0.0, 30.0);
  final shadowSvg = (shadowBlur > 0 || shadowOffsetX.abs() > 0.01 || shadowOffsetY.abs() > 0.01)
      ? '<g transform="translate($shadowDx $shadowDy)" fill="$shadowHex" fill-opacity="$shadowOpacity" stroke="$shadowHex" stroke-linejoin="round"><polygon points="${points.join(' ')}" stroke-width="${(shadowSize * 1.8 + 0.8).toStringAsFixed(2)}" stroke-opacity="0.10"/><polygon points="${points.join(' ')}" stroke-width="${(shadowSize * 1.1 + 0.5).toStringAsFixed(2)}" stroke-opacity="0.18"/><polygon points="${points.join(' ')}" stroke-width="0.35" stroke-opacity="0.32"/></g>'
      : '';
  return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">$defs$shadowSvg$clipDef<polygon points="${points.join(' ')}" fill="$fillValue" fill-opacity="$opacity" stroke="$strokeHex" stroke-width="${strokeWidth.clamp(0, 10)}" ${strokeAlignment == 'center' ? '' : 'clip-path="url(#strokeClip)"'}/></svg>';
}

String _editorBoxStrokeSvg(String type, double width, double height, double radius, int strokeColor, double strokeWidth, String alignment) {
  final color = '#${(strokeColor & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  final opacity = (((strokeColor >> 24) & 0xFF) / 255).toStringAsFixed(3);
  final shape = type == 'circle'
      ? '<ellipse cx="50" cy="50" rx="49" ry="49"/>'
      : '<rect x="1" y="1" width="98" height="98" rx="${(radius / math.max(1.0, width) * 100).clamp(0, 49).toStringAsFixed(2)}" ry="${(radius / math.max(1.0, height) * 100).clamp(0, 49).toStringAsFixed(2)}"/>';
  final clipRegion = alignment == 'inside'
      ? shape
      : '<path d="M0 0H100V100H0Z ${type == 'circle' ? 'M50 1 A49 49 0 1 0 50 99 A49 49 0 1 0 50 1Z' : 'M1 1H99V99H1Z'}" fill-rule="evenodd"/>';
  final clip = alignment == 'center' ? '' : '<defs><clipPath id="boxStrokeClip">$clipRegion</clipPath></defs>';
  return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">$clip<g fill="none" stroke="$color" stroke-opacity="$opacity" stroke-width="${strokeWidth.clamp(0, 20).toStringAsFixed(2)}" ${alignment == 'center' ? '' : 'clip-path="url(#boxStrokeClip)"'}>$shape</g></svg>';
}

Path _editorFreehandPath(List<Offset> points, double smoothing, [List<Offset>? inHandles, List<Offset>? outHandles, bool closed = false]) {
  if (points.isEmpty) return Path();
  final path = Path()..moveTo(points.first.dx, points.first.dy);
  if (inHandles?.length == points.length && outHandles?.length == points.length) {
    final segmentCount = closed ? points.length : points.length - 1;
    for (int i = 0; i < segmentCount; i++) {
      final j = (i + 1) % points.length;
      final c1 = points[i] + outHandles![i], c2 = points[j] + inHandles![j];
      path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, points[j].dx, points[j].dy);
    }
    if (closed) path.close();
    return path;
  }
  if (points.length < 3 || smoothing <= 0.001) {
    for (final point in points.skip(1)) { path.lineTo(point.dx, point.dy); }
    return path;
  }
  for (int i = 1; i < points.length - 1; i++) {
    final point = points[i], next = points[i + 1];
    final end = Offset(
      point.dx + ((point.dx + next.dx) / 2 - point.dx) * smoothing,
      point.dy + ((point.dy + next.dy) / 2 - point.dy) * smoothing,
    );
    path.quadraticBezierTo(point.dx, point.dy, end.dx, end.dy);
  }
  path.lineTo(points.last.dx, points.last.dy);
  return path;
}

class _EditorShapePainter extends CustomPainter {
  final String type;
  final int fillColor;
  final int strokeColor;
  final double strokeWidth;
  final List<Offset> nodes;
  final double smoothing;
  final List<Offset> inHandles;
  final List<Offset> outHandles;
  final bool closed;
  final String dash;
  final String cap;
  final String join;
  final int gradientColor;
  final bool gradientEnabled;
  final bool gradientVertical;
  final bool gradientRadial;
  final double fillOpacity;
  final String strokeAlignment;
  final double shadowBlur;
  final double shadowOffsetX;
  final double shadowOffsetY;
  final int shadowColor;
  const _EditorShapePainter(this.type, this.fillColor, this.strokeColor, this.strokeWidth, [this.nodes = const <Offset>[], this.smoothing = 0.0, this.inHandles = const <Offset>[], this.outHandles = const <Offset>[], this.closed = false, this.dash = 'solid', this.cap = 'round', this.join = 'round', this.gradientColor = 0xFF2563EB, this.gradientEnabled = false, this.gradientVertical = false, this.gradientRadial = false, this.fillOpacity = 1.0, this.strokeAlignment = 'center', this.shadowBlur = 0.0, this.shadowOffsetX = 0.0, this.shadowOffsetY = 0.0, this.shadowColor = 0x66000000]);
  @override
  void paint(Canvas canvas, Size size) {
    if (type == 'freehand' || type == 'bezier') {
      if (nodes.isEmpty) return;
      final points = nodes.map((p) => Offset(p.dx * size.width, p.dy * size.height)).toList();
      final scaledIn = inHandles.map((p) => Offset(p.dx * size.width, p.dy * size.height)).toList();
      final scaledOut = outHandles.map((p) => Offset(p.dx * size.width, p.dy * size.height)).toList();
      final path = _editorFreehandPath(points, smoothing, scaledIn, scaledOut, closed);
      final width = strokeWidth.clamp(0.5, 20).toDouble();
      final paint = Paint()..color = Color(fillColor)..style = PaintingStyle.stroke..strokeWidth = width
        ..strokeCap = cap == 'butt' ? StrokeCap.butt : (cap == 'square' ? StrokeCap.square : StrokeCap.round)
        ..strokeJoin = join == 'miter' ? StrokeJoin.miter : (join == 'bevel' ? StrokeJoin.bevel : StrokeJoin.round);
      if (closed && strokeAlignment != 'center') {
        canvas.save();
        canvas.clipPath(strokeAlignment == 'inside' ? path : Path.combine(PathOperation.difference, Path()..addRect(Offset.zero & size), path));
      }
      if (dash == 'solid') { canvas.drawPath(path, paint); } else {
        final pattern = dash == 'dotted' ? <double>[0.1, width * 2.4] : <double>[width * 6, width * 4];
        for (final metric in path.computeMetrics()) {
          var distance = 0.0; var draw = true; var index = 0;
          while (distance < metric.length) {
            final length = pattern[index % pattern.length];
            final end = math.min(distance + length, metric.length);
            if (draw && end > distance) canvas.drawPath(metric.extractPath(distance, end), paint);
            distance = end; draw = !draw; index++;
          }
        }
      }
      if (closed && strokeAlignment != 'center') canvas.restore();
      return;
    }
    final path = _editorRegularShapePath(size, star: type == 'star', nodes: nodes);
    final bool alignClosed = type == 'polygon' || type == 'star' || closed;
    if (shadowBlur > 0 && (type == 'polygon' || type == 'star' || (type == 'bezier' && closed))) {
      canvas.drawShadow(path.shift(Offset(shadowOffsetX, shadowOffsetY)), Color(shadowColor), shadowBlur, true);
    }
    final fillPaint = Paint()..style = PaintingStyle.fill;
    if (gradientEnabled) {
      fillPaint.shader = (gradientRadial ? RadialGradient(colors: [Color(fillColor).withOpacity(fillOpacity), Color(gradientColor).withOpacity(fillOpacity)]) : LinearGradient(colors: [Color(fillColor).withOpacity(fillOpacity), Color(gradientColor).withOpacity(fillOpacity)], begin: gradientVertical ? Alignment.topCenter : Alignment.centerLeft, end: gradientVertical ? Alignment.bottomCenter : Alignment.centerRight)).createShader(Offset.zero & size);
    } else { fillPaint.color = Color(fillColor).withOpacity(fillOpacity); }
    canvas.drawPath(path, fillPaint);
    if (strokeWidth > 0) {
      final width = strokeWidth;
      final paint = Paint()..style = PaintingStyle.stroke..strokeWidth = width..color = Color(strokeColor)
        ..strokeCap = cap == 'butt' ? StrokeCap.butt : (cap == 'square' ? StrokeCap.square : StrokeCap.round)
        ..strokeJoin = join == 'miter' ? StrokeJoin.miter : (join == 'bevel' ? StrokeJoin.bevel : StrokeJoin.round);
      if (alignClosed && strokeAlignment != 'center') {
        canvas.save();
        canvas.clipPath(strokeAlignment == 'inside' ? path : Path.combine(PathOperation.difference, Path()..addRect(Offset.zero & size), path));
      }
      if (dash == 'solid') { canvas.drawPath(path, paint); } else {
        final pattern = dash == 'dotted' ? <double>[0.1, width * 2.4] : <double>[width * 6, width * 4];
        for (final metric in path.computeMetrics()) {
          var distance = 0.0; var draw = true; var index = 0;
          while (distance < metric.length) {
            final length = pattern[index % pattern.length];
            final end = math.min(distance + length, metric.length);
            if (draw && end > distance) canvas.drawPath(metric.extractPath(distance, end), paint);
            distance = end; draw = !draw; index++;
          }
        }
      }
      if (alignClosed && strokeAlignment != 'center') canvas.restore();
    }
  }
  @override
  bool shouldRepaint(covariant _EditorShapePainter old) => type != old.type || fillColor != old.fillColor || strokeColor != old.strokeColor || strokeWidth != old.strokeWidth || dash != old.dash || cap != old.cap || join != old.join || gradientColor != old.gradientColor || gradientEnabled != old.gradientEnabled || gradientVertical != old.gradientVertical || gradientRadial != old.gradientRadial || fillOpacity != old.fillOpacity || strokeAlignment != old.strokeAlignment || shadowBlur != old.shadowBlur || shadowOffsetX != old.shadowOffsetX || shadowOffsetY != old.shadowOffsetY || shadowColor != old.shadowColor || smoothing != old.smoothing || closed != old.closed || nodes.toString() != old.nodes.toString() || inHandles.toString() != old.inHandles.toString() || outHandles.toString() != old.outHandles.toString();
}

class CardLayer {
  String id;
  String layerName;
  String type; // 'text', 'rect', 'circle', 'line', 'image', 'polygon', 'star', 'freehand', 'bezier'
  bool isBack;
  double x;
  double y;
  double width;
  double height;
  double rotation;
  String text;
  double fontSize;
  bool bold;
  bool italic;
  bool underline;
  int color;
  int borderColor;
  double borderWidth;
  double borderRadius;
  double opacity;
  String? imagePath;
  String imageFit; // contain, cover (center crop), fill
  double imageBrightness;
  double imageContrast;
  double imageSaturation;
  bool imageGrayscale;
  String textAlign;
  String fontFamily;
  bool visible;
  bool locked;
  String? groupId;
  List<Offset> customNodes;
  double strokeSmoothing;
  List<Offset> customInHandles;
  List<Offset> customOutHandles;
  bool closedPath;
  double letterSpacing;
  double lineSpacing;
  bool textAutoFit;
  double imageCropX;
  double imageCropY;
  bool lockAspectRatio;
  String strokeDash;
  String strokeCap;
  String strokeJoin;
  String strokeAlignment;
  double shadowBlur;
  double shadowOffsetX;
  double shadowOffsetY;
  int shadowColor;
  bool gradientEnabled;
  int gradientColor;
  bool gradientVertical;
  bool gradientRadial;
  double fillOpacity;
  String imageMask;
  final Map<String, dynamic> preservedJson;

  CardLayer({
    required this.id,
    this.layerName = '',
    required this.type,
    this.isBack = false,
    this.x = 40.0,
    this.y = 80.0,
    this.width = 110.0,
    this.height = 36.0,
    this.rotation = 0.0,
    this.text = 'Custom Text',
    this.fontSize = 11.0,
    this.bold = true,
    this.italic = false,
    this.underline = false,
    this.color = 0xFF1E3A8A,
    this.borderColor = 0xFFF59E0B,
    this.borderWidth = 0.0,
    this.borderRadius = 4.0,
    this.opacity = 1.0,
    this.imagePath,
    this.imageFit = 'contain',
    this.imageBrightness = 1.0,
    this.imageContrast = 1.0,
    this.imageSaturation = 1.0,
    this.imageGrayscale = false,
    this.textAlign = 'left',
    this.fontFamily = '',
    this.visible = true,
    this.locked = false,
    this.groupId,
    this.customNodes = const <Offset>[],
    this.strokeSmoothing = 0.0,
    this.customInHandles = const <Offset>[],
    this.customOutHandles = const <Offset>[],
    this.closedPath = false,
    this.letterSpacing = 0.0,
    this.lineSpacing = 1.0,
    this.textAutoFit = false,
    this.imageCropX = 0.5,
    this.imageCropY = 0.5,
    this.lockAspectRatio = false,
    this.strokeDash = 'solid',
    this.strokeCap = 'round',
    this.strokeJoin = 'round',
    this.strokeAlignment = 'center',
    this.shadowBlur = 0.0,
    this.shadowOffsetX = 0.0,
    this.shadowOffsetY = 2.0,
    this.shadowColor = 0x66000000,
    this.gradientEnabled = false,
    this.gradientColor = 0xFF2563EB,
    this.gradientVertical = false,
    this.gradientRadial = false,
    this.fillOpacity = 1.0,
    this.imageMask = 'rectangle',
    this.preservedJson = const <String, dynamic>{},
  });

  Map<String, dynamic> toJson() => {
        ...preservedJson,
        'id': id,
        'layerName': layerName,
        'type': type,
        'isBack': isBack,
        'x': x,
        'y': y,
        'width': width,
        'height': height,
        'rotation': rotation,
        'text': text,
        'fontSize': fontSize,
        'bold': bold,
        'italic': italic,
        'underline': underline,
        'color': color,
        'borderColor': borderColor,
        'borderWidth': borderWidth,
        'borderRadius': borderRadius,
        'opacity': opacity,
        'imagePath': imagePath,
        'imageFit': imageFit,
        'imageBrightness': imageBrightness,
        'imageContrast': imageContrast,
        'imageSaturation': imageSaturation,
        'imageGrayscale': imageGrayscale,
        'textAlign': textAlign,
        'fontFamily': fontFamily,
        'visible': visible,
        'locked': locked,
        'groupId': groupId,
        'customNodes': customNodes.map((p) => {'x': p.dx, 'y': p.dy}).toList(),
        'strokeSmoothing': strokeSmoothing,
        'customInHandles': customInHandles.map((p) => {'x': p.dx, 'y': p.dy}).toList(),
        'customOutHandles': customOutHandles.map((p) => {'x': p.dx, 'y': p.dy}).toList(),
        'closedPath': closedPath,
        'letterSpacing': letterSpacing,
        'lineSpacing': lineSpacing,
        'textAutoFit': textAutoFit,
        'imageCropX': imageCropX,
        'imageCropY': imageCropY,
        'lockAspectRatio': lockAspectRatio,
        'strokeDash': strokeDash,
        'strokeCap': strokeCap,
        'strokeJoin': strokeJoin,
        'strokeAlignment': strokeAlignment,
        'shadowBlur': shadowBlur,
        'shadowOffsetX': shadowOffsetX,
        'shadowOffsetY': shadowOffsetY,
        'shadowColor': shadowColor,
        'gradientEnabled': gradientEnabled,
        'gradientColor': gradientColor,
        'gradientVertical': gradientVertical,
        'gradientRadial': gradientRadial,
        'fillOpacity': fillOpacity,
        'imageMask': imageMask,
      };

  factory CardLayer.fromJson(Map<String, dynamic> m) => CardLayer(
        id: m['id']?.toString() ?? DateTime.now().millisecondsSinceEpoch.toString(),
        layerName: m['layerName']?.toString() ?? '',
        type: m['type']?.toString() ?? 'text',
        isBack: (m['isBack'] ?? false) == true,
        x: ((m['x'] ?? 40.0) as num).toDouble(),
        y: ((m['y'] ?? 80.0) as num).toDouble(),
        width: ((m['width'] ?? 110.0) as num).toDouble(),
        height: ((m['height'] ?? 36.0) as num).toDouble(),
        rotation: ((m['rotation'] ?? 0.0) as num).toDouble(),
        text: m['text']?.toString() ?? 'Custom Text',
        fontSize: ((m['fontSize'] ?? 11.0) as num).toDouble(),
        bold: (m['bold'] ?? true) == true,
        italic: (m['italic'] ?? false) == true,
        underline: (m['underline'] ?? false) == true,
        color: ((m['color'] ?? 0xFF1E3A8A) as num).toInt(),
        borderColor: ((m['borderColor'] ?? 0xFFF59E0B) as num).toInt(),
        borderWidth: ((m['borderWidth'] ?? 0.0) as num).toDouble(),
        borderRadius: ((m['borderRadius'] ?? 4.0) as num).toDouble(),
        opacity: ((m['opacity'] ?? 1.0) as num).clamp(0.05, 1.0).toDouble(),
        imagePath: m['imagePath']?.toString(),
        imageFit: ['contain', 'cover', 'fill'].contains(m['imageFit']?.toString()) ? m['imageFit'].toString() : 'contain',
        imageBrightness: ((m['imageBrightness'] ?? 1.0) as num).clamp(0.5, 1.5).toDouble(),
        imageContrast: ((m['imageContrast'] ?? 1.0) as num).clamp(0.0, 2.0).toDouble(),
        imageSaturation: ((m['imageSaturation'] ?? 1.0) as num).clamp(0.0, 2.0).toDouble(),
        imageGrayscale: (m['imageGrayscale'] ?? false) == true,
        textAlign: m['textAlign']?.toString() ?? 'left',
        fontFamily: m['fontFamily']?.toString() ?? '',
        visible: (m['visible'] ?? true) == true,
        locked: (m['locked'] ?? false) == true,
        groupId: m['groupId']?.toString(),
        customNodes: (m['customNodes'] is List) ? (m['customNodes'] as List).whereType<Map>().map((p) => Offset(((p['x'] ?? 0.5) as num).toDouble().clamp(0.0, 1.0), ((p['y'] ?? 0.5) as num).toDouble().clamp(0.0, 1.0))).toList() : <Offset>[],
        strokeSmoothing: ((m['strokeSmoothing'] ?? 0.0) as num).clamp(0.0, 1.0).toDouble(),
        customInHandles: (m['customInHandles'] is List) ? (m['customInHandles'] as List).whereType<Map>().map((p) => Offset(((p['x'] ?? 0.0) as num).toDouble().clamp(-1.0, 1.0), ((p['y'] ?? 0.0) as num).toDouble().clamp(-1.0, 1.0))).toList() : <Offset>[],
        customOutHandles: (m['customOutHandles'] is List) ? (m['customOutHandles'] as List).whereType<Map>().map((p) => Offset(((p['x'] ?? 0.0) as num).toDouble().clamp(-1.0, 1.0), ((p['y'] ?? 0.0) as num).toDouble().clamp(-1.0, 1.0))).toList() : <Offset>[],
        closedPath: (m['closedPath'] ?? false) == true,
        letterSpacing: ((m['letterSpacing'] ?? 0.0) as num).clamp(-2.0, 10.0).toDouble(),
        lineSpacing: ((m['lineSpacing'] ?? 1.0) as num).clamp(0.5, 3.0).toDouble(),
        textAutoFit: (m['textAutoFit'] ?? false) == true,
        imageCropX: ((m['imageCropX'] ?? 0.5) as num).clamp(0.0, 1.0).toDouble(),
        imageCropY: ((m['imageCropY'] ?? 0.5) as num).clamp(0.0, 1.0).toDouble(),
        lockAspectRatio: (m['lockAspectRatio'] ?? false) == true,
        strokeDash: ['solid', 'dashed', 'dotted'].contains(m['strokeDash']?.toString()) ? m['strokeDash'].toString() : 'solid',
        strokeCap: ['butt', 'round', 'square'].contains(m['strokeCap']?.toString()) ? m['strokeCap'].toString() : 'round',
        strokeJoin: ['miter', 'round', 'bevel'].contains(m['strokeJoin']?.toString()) ? m['strokeJoin'].toString() : 'round',
        strokeAlignment: ['inside', 'center', 'outside'].contains(m['strokeAlignment']?.toString()) ? m['strokeAlignment'].toString() : 'center',
        shadowBlur: ((m['shadowBlur'] ?? 0.0) as num).clamp(0.0, 30.0).toDouble(),
        shadowOffsetX: ((m['shadowOffsetX'] ?? 0.0) as num).clamp(-30.0, 30.0).toDouble(),
        shadowOffsetY: ((m['shadowOffsetY'] ?? 2.0) as num).clamp(-30.0, 30.0).toDouble(),
        shadowColor: ((m['shadowColor'] ?? 0x66000000) as num).toInt(),
        gradientEnabled: (m['gradientEnabled'] ?? false) == true,
        gradientColor: ((m['gradientColor'] ?? 0xFF2563EB) as num).toInt(),
        gradientVertical: (m['gradientVertical'] ?? false) == true,
        gradientRadial: (m['gradientRadial'] ?? false) == true,
        fillOpacity: ((m['fillOpacity'] ?? 1.0) as num).clamp(0.0, 1.0).toDouble(),
        imageMask: ['rectangle', 'rounded', 'circle'].contains(m['imageMask']?.toString()) ? m['imageMask'].toString() : 'rectangle',
        preservedJson: Map<String, dynamic>.from(m),
      );
}


/// Shared, cached image adjustments for the live canvas and PDF export.
class _CardLayerImageProcessor {
  static final Map<String, Uint8List> _cache = <String, Uint8List>{};

  static String keyFor(CardLayer layer) {
    final path = layer.imagePath;
    if (path == null || path.isEmpty) return '';
    try {
      final file = File(path);
      if (!file.existsSync()) return '';
      final stat = file.statSync();
      return path + '|' + stat.modified.millisecondsSinceEpoch.toString() +
          '|' + stat.size.toString() + '|' + layer.imageBrightness.toStringAsFixed(3) +
          '|' + layer.imageContrast.toStringAsFixed(3) +
          '|' + layer.imageSaturation.toStringAsFixed(3) +
          '|' + layer.imageGrayscale.toString();
    } catch (_) {
      return '';
    }
  }

  static Uint8List? bytesFor(CardLayer layer) {
    final key = keyFor(layer);
    if (key.isEmpty) return null;
    final cached = _cache[key];
    if (cached != null) return cached;
    try {
      final file = File(layer.imagePath!);
      final raw = file.readAsBytesSync();
      if (layer.imageBrightness == 1.0 &&
          layer.imageContrast == 1.0 &&
          layer.imageSaturation == 1.0 &&
          !layer.imageGrayscale) {
        if (_cache.length > 120) _cache.clear();
        _cache[key] = raw;
        return raw;
      }
      final decoded = img_lib.decodeImage(raw);
      if (decoded == null) return raw;
      var adjusted = img_lib.adjustColor(
        decoded,
        brightness: layer.imageBrightness,
        contrast: layer.imageContrast,
        saturation: layer.imageSaturation,
      );
      if (layer.imageGrayscale) adjusted = img_lib.grayscale(adjusted);
      final result = Uint8List.fromList(img_lib.encodePng(adjusted));
      if (_cache.length > 120) _cache.clear();
      _cache[key] = result;
      return result;
    } catch (_) {
      return null;
    }
  }
}

class CardDesign {
  String category;
  String orgName;
  String tagline;
  String orgAddress;
  String emergencyPhone;
  String sessionText;
  String backRules;
  String signLabel;
  int templateIndex; // 0..99
  bool isHorizontal;
  int primaryColor;
  int accentColor;
  int orgTextColor;
  int taglineTextColor;
  int detailsTextColor;
  double orgFontSize;
  double taglineFontSize;
  double detailsFontSize;
  double detailsYOffset;
  bool showQr;
  bool showPrincipalSign;
  bool showSignBox;
  bool showName;
  bool showClass;
  bool showRollNo;
  bool showFather;
  bool showDob;
  bool showMobile;
  bool showBloodGroup;
  bool showAddress;
  bool showPinCode;
  bool showCustomField1;
  bool showCustomField2;
  String customField1Label;
  String customField2Label;
  double overlayPhotoOffsetX;
  double overlayPhotoOffsetY;
  double overlayPhotoScale;
  double overlayTextOffsetX;
  double overlayTextOffsetY;
  double overlayPhotoTextGap;
  bool showBarcode;
  bool showCenterLogoWatermark;
  double centerLogoOpacity;
  double centerLogoScale;
  double centerLogoOffsetY;
  String orgFontFamily;
  String taglineFontFamily;
  String studentNameFontFamily;
  String detailsFontFamily;
  String addressFontFamily;
  String photoShape; // 'rounded', 'circle', 'square'
  String logoShape; // 'circle', 'rounded', 'square'
  double logoLeftPadding;
  double orgStretchX;
  double taglineStretchX;
  double addressStretchX;
  double footerAddressFontSize;
  double footerPhoneFontSize;
  int footerTextColor;
  bool showFooterAddress;
  bool showFooterPhone;
  bool footerPhoneBold;
  String? logoPath;
  String? backLogoPath;
  bool showBackLogo;
  bool centerLogoUnderName;
  String? signPath;
  String? corelDrawOverlayPath;
  double customHeaderHeight;
  double customFooterHeight;
  double customPhotoBorderWidth;
  int photoBorderColor;
  double customPhotoWidthScale;
  double customPhotoHeightScale;
  double customDetailsLineSpacing;
  bool applyOverlay;
  bool useSignTransparent;
  bool usePhotoBackgroundChanger;
  bool useAutoPhotoCorrection;
  bool useAutoFaceCrop;
  double bgRemoveSensitivity;
  int photoBgColor;
  String fontFamily;
  String? customFontPath;
  String customFontName;
  double cardWidthMm;
  double cardHeightMm;
  double backShiftXMm;
  double backShiftYMm;
  List<CardLayer> layers;
  final Map<String, dynamic> preservedJson;

  CardDesign({
    this.category = 'School',
    this.orgName = 'VIDYA JYOTI CONVENT HIGH SCHOOL',
    this.tagline = 'Affiliated to CBSE, New Delhi | Excellence in Education',
    this.orgAddress = 'Plot No. 45, Napier Town, Jabalpur (M.P.) - 482001',
    this.emergencyPhone = '+91 87701 79858',
    this.sessionText = 'Session: 2026-2027',
    this.backRules =
        '1. This ID card must be worn daily on campus.\n2. Non-transferable & property of the institution.\n3. If found, please return to the school office.',
    this.signLabel = 'Principal Sign',
    this.templateIndex = 0,
    this.isHorizontal = false,
    this.primaryColor = 0xFF1E3A8A,
    this.accentColor = 0xFFF59E0B,
    this.orgTextColor = 0xFFFFFFFF,
    this.taglineTextColor = 0xFFFFFFFF,
    this.detailsTextColor = 0xFF0F172A,
    this.orgFontSize = 10.0,
    this.taglineFontSize = 5.8,
    this.detailsFontSize = 7.4,
    this.detailsYOffset = 2.0,
    this.showQr = true,
    this.showPrincipalSign = true,
    this.showSignBox = true,
    this.showName = true,
    this.showClass = true,
    this.showRollNo = true,
    this.showFather = true,
    this.showDob = true,
    this.showMobile = true,
    this.showBloodGroup = true,
    this.showAddress = true,
    this.showPinCode = true,
    this.showCustomField1 = false,
    this.showCustomField2 = false,
    this.customField1Label = 'Bus Route',
    this.customField2Label = 'House',
    this.overlayPhotoOffsetX = 0.0,
    this.overlayPhotoOffsetY = 0.0,
    this.overlayPhotoScale = 1.0,
    this.overlayTextOffsetX = 0.0,
    this.overlayTextOffsetY = 0.0,
    this.overlayPhotoTextGap = 8.0,
    this.showBarcode = false,
    this.showCenterLogoWatermark = true,
    this.centerLogoOpacity = 0.14,
    this.centerLogoScale = 1.0,
    this.centerLogoOffsetY = 0.0,
    this.orgFontFamily = '',
    this.taglineFontFamily = '',
    this.studentNameFontFamily = '',
    this.detailsFontFamily = '',
    this.addressFontFamily = '',
    this.photoShape = 'rounded',
    this.logoShape = 'circle',
    this.logoLeftPadding = 6.0,
    this.orgStretchX = 1.0,
    this.taglineStretchX = 1.0,
    this.addressStretchX = 1.0,
    this.footerAddressFontSize = 5.9,
    this.footerPhoneFontSize = 6.3,
    this.footerTextColor = 0xFFFFFFFF,
    this.showFooterAddress = true,
    this.showFooterPhone = true,
    this.footerPhoneBold = true,
    this.logoPath,
    this.backLogoPath,
    this.showBackLogo = true,
    this.centerLogoUnderName = false,
    this.signPath,
    this.corelDrawOverlayPath,
    this.customHeaderHeight = 1.0,
    this.customFooterHeight = 1.0,
    this.customPhotoBorderWidth = 2.2,
    this.photoBorderColor = 0xFFF59E0B,
    this.customPhotoWidthScale = 1.0,
    this.customPhotoHeightScale = 1.0,
    this.customDetailsLineSpacing = 1.3,
    this.applyOverlay = false,
    this.useSignTransparent = true,
    this.usePhotoBackgroundChanger = true,
    this.useAutoPhotoCorrection = true,
    this.useAutoFaceCrop = true,
    this.bgRemoveSensitivity = 48.0,
    this.photoBgColor = 0xFF1D4ED8,
    this.fontFamily = 'Poppins',
    this.customFontPath,
    this.customFontName = '',
    this.cardWidthMm = 54.0,
    this.cardHeightMm = 86.0,
    this.backShiftXMm = 0.0,
    this.backShiftYMm = 0.0,
    List<CardLayer>? layers,
    this.preservedJson = const <String, dynamic>{},
  }) : layers = layers ?? [];

  CardDesign copyWithTemplate(CardTemplate t) => CardDesign(
        category: category,
        orgName: orgName,
        tagline: tagline,
        orgAddress: orgAddress,
        emergencyPhone: emergencyPhone,
        sessionText: sessionText,
        backRules: backRules,
        signLabel: signLabel,
        templateIndex: t.id,
        isHorizontal: t.isHorizontal,
        primaryColor: t.primary.value,
        accentColor: t.accent.value,
        orgTextColor: orgTextColor,
        taglineTextColor: taglineTextColor,
        detailsTextColor: detailsTextColor,
        orgFontSize: orgFontSize,
        taglineFontSize: taglineFontSize,
        detailsFontSize: detailsFontSize,
        detailsYOffset: detailsYOffset,
        showQr: showQr,
        showPrincipalSign: showPrincipalSign,
        showSignBox: showSignBox,
        showName: showName,
        showClass: showClass,
        showRollNo: showRollNo,
        showFather: showFather,
        showDob: showDob,
        showMobile: showMobile,
        showBloodGroup: showBloodGroup,
        showAddress: showAddress,
        showPinCode: showPinCode,
        showCustomField1: showCustomField1,
        showCustomField2: showCustomField2,
        customField1Label: customField1Label,
        customField2Label: customField2Label,
        overlayPhotoOffsetX: overlayPhotoOffsetX,
        overlayPhotoOffsetY: overlayPhotoOffsetY,
        overlayPhotoScale: overlayPhotoScale,
        overlayTextOffsetX: overlayTextOffsetX,
        overlayTextOffsetY: overlayTextOffsetY,
        overlayPhotoTextGap: overlayPhotoTextGap,
        showBarcode: showBarcode,
        showCenterLogoWatermark: showCenterLogoWatermark,
        centerLogoOpacity: centerLogoOpacity,
        centerLogoScale: centerLogoScale,
        centerLogoOffsetY: centerLogoOffsetY,
        orgFontFamily: orgFontFamily,
        taglineFontFamily: taglineFontFamily,
        studentNameFontFamily: studentNameFontFamily,
        detailsFontFamily: detailsFontFamily,
        addressFontFamily: addressFontFamily,
        photoShape: t.defaultPhotoShape,
        logoShape: logoShape,
        logoLeftPadding: logoLeftPadding,
        orgStretchX: orgStretchX,
        taglineStretchX: taglineStretchX,
        addressStretchX: addressStretchX,
        footerAddressFontSize: footerAddressFontSize,
        footerPhoneFontSize: footerPhoneFontSize,
        footerTextColor: footerTextColor,
        showFooterAddress: showFooterAddress,
        showFooterPhone: showFooterPhone,
        footerPhoneBold: footerPhoneBold,
        logoPath: logoPath,
        backLogoPath: backLogoPath,
        showBackLogo: showBackLogo,
        centerLogoUnderName: centerLogoUnderName,
        signPath: signPath,
        corelDrawOverlayPath: corelDrawOverlayPath,
        customHeaderHeight: customHeaderHeight,
        customFooterHeight: customFooterHeight,
        customPhotoBorderWidth: customPhotoBorderWidth,
        photoBorderColor: photoBorderColor,
        customPhotoWidthScale: customPhotoWidthScale,
        customPhotoHeightScale: customPhotoHeightScale,
        customDetailsLineSpacing: customDetailsLineSpacing,
        applyOverlay: false,
        useSignTransparent: useSignTransparent,
        usePhotoBackgroundChanger: usePhotoBackgroundChanger,
        useAutoPhotoCorrection: useAutoPhotoCorrection,
        useAutoFaceCrop: useAutoFaceCrop,
        bgRemoveSensitivity: bgRemoveSensitivity,
        photoBgColor: photoBgColor,
        fontFamily: fontFamily,
        customFontPath: customFontPath,
        customFontName: customFontName,
        cardWidthMm: cardWidthMm,
        cardHeightMm: cardHeightMm,
        backShiftXMm: backShiftXMm,
        backShiftYMm: backShiftYMm,
        layers: layers.map((e) => CardLayer.fromJson(e.toJson())).toList(),
        preservedJson: preservedJson,
      );

  Map<String, dynamic> toJson() => {
        ...preservedJson,
        'category': category,
        'orgName': orgName,
        'tagline': tagline,
        'orgAddress': orgAddress,
        'emergencyPhone': emergencyPhone,
        'sessionText': sessionText,
        'backRules': backRules,
        'signLabel': signLabel,
        'templateIndex': templateIndex,
        'isHorizontal': isHorizontal,
        'primaryColor': primaryColor,
        'accentColor': accentColor,
        'orgTextColor': orgTextColor,
        'taglineTextColor': taglineTextColor,
        'detailsTextColor': detailsTextColor,
        'orgFontSize': orgFontSize,
        'taglineFontSize': taglineFontSize,
        'detailsFontSize': detailsFontSize,
        'detailsYOffset': detailsYOffset,
        'showQr': showQr,
        'showPrincipalSign': showPrincipalSign,
        'showSignBox': showSignBox,
        'showName': showName,
        'showClass': showClass,
        'showRollNo': showRollNo,
        'showFather': showFather,
        'showDob': showDob,
        'showMobile': showMobile,
        'showBloodGroup': showBloodGroup,
        'showAddress': showAddress,
        'showPinCode': showPinCode,
        'showCustomField1': showCustomField1,
        'showCustomField2': showCustomField2,
        'customField1Label': customField1Label,
        'customField2Label': customField2Label,
        'overlayPhotoOffsetX': overlayPhotoOffsetX,
        'overlayPhotoOffsetY': overlayPhotoOffsetY,
        'overlayPhotoScale': overlayPhotoScale,
        'overlayTextOffsetX': overlayTextOffsetX,
        'overlayTextOffsetY': overlayTextOffsetY,
        'overlayPhotoTextGap': overlayPhotoTextGap,
        'showBarcode': showBarcode,
        'showCenterLogoWatermark': showCenterLogoWatermark,
        'centerLogoOpacity': centerLogoOpacity,
        'centerLogoScale': centerLogoScale,
        'centerLogoOffsetY': centerLogoOffsetY,
        'orgFontFamily': orgFontFamily,
        'taglineFontFamily': taglineFontFamily,
        'studentNameFontFamily': studentNameFontFamily,
        'detailsFontFamily': detailsFontFamily,
        'addressFontFamily': addressFontFamily,
        'photoShape': photoShape,
        'logoShape': logoShape,
        'logoLeftPadding': logoLeftPadding,
        'orgStretchX': orgStretchX,
        'taglineStretchX': taglineStretchX,
        'addressStretchX': addressStretchX,
        'footerAddressFontSize': footerAddressFontSize,
        'footerPhoneFontSize': footerPhoneFontSize,
        'footerTextColor': footerTextColor,
        'showFooterAddress': showFooterAddress,
        'showFooterPhone': showFooterPhone,
        'footerPhoneBold': footerPhoneBold,
        'logoPath': logoPath,
        'backLogoPath': backLogoPath,
        'showBackLogo': showBackLogo,
        'centerLogoUnderName': centerLogoUnderName,
        'signPath': signPath,
        'corelDrawOverlayPath': corelDrawOverlayPath,
        'customHeaderHeight': customHeaderHeight,
        'customFooterHeight': customFooterHeight,
        'customPhotoBorderWidth': customPhotoBorderWidth,
        'photoBorderColor': photoBorderColor,
        'customPhotoWidthScale': customPhotoWidthScale,
        'customPhotoHeightScale': customPhotoHeightScale,
        'customDetailsLineSpacing': customDetailsLineSpacing,
        'applyOverlay': applyOverlay,
        'useSignTransparent': useSignTransparent,
        'usePhotoBackgroundChanger': usePhotoBackgroundChanger,
        'useAutoPhotoCorrection': useAutoPhotoCorrection,
        'useAutoFaceCrop': useAutoFaceCrop,
        'bgRemoveSensitivity': bgRemoveSensitivity,
        'photoBgColor': photoBgColor,
        'fontFamily': fontFamily,
        'customFontPath': customFontPath,
        'customFontName': customFontName,
        'cardWidthMm': cardWidthMm,
        'cardHeightMm': cardHeightMm,
        'backShiftXMm': backShiftXMm,
        'backShiftYMm': backShiftYMm,
        'layers': layers.map((e) => e.toJson()).toList(),
      };

  factory CardDesign.fromJson(Map<String, dynamic> m) => CardDesign(
        category: m['category']?.toString() ?? 'School',
        orgName: m['orgName']?.toString() ?? 'VIDYA JYOTI CONVENT HIGH SCHOOL',
        tagline: m['tagline']?.toString() ?? 'Affiliated to CBSE, New Delhi',
        orgAddress: m['orgAddress']?.toString() ?? 'Jabalpur (M.P.) - 482001',
        emergencyPhone: m['emergencyPhone']?.toString() ?? '+91 87701 79858',
        sessionText: m['sessionText']?.toString() ?? 'Session: 2026-2027',
        backRules: m['backRules']?.toString() ??
            '1. Wear card daily.\n2. Return if found.',
        signLabel: m['signLabel']?.toString() ?? 'Principal Sign',
        templateIndex:
            ((m['templateIndex'] ?? 0) as num).clamp(0, 99).toInt(),
        isHorizontal: (m['isHorizontal'] ?? false) == true,
        primaryColor: ((m['primaryColor'] ?? 0xFF1E3A8A) as num).toInt(),
        accentColor: ((m['accentColor'] ?? 0xFFF59E0B) as num).toInt(),
        orgTextColor: ((m['orgTextColor'] ?? 0xFFFFFFFF) as num).toInt(),
        taglineTextColor: ((m['taglineTextColor'] ?? m['orgTextColor'] ?? 0xFFFFFFFF) as num).toInt(),
        detailsTextColor:
            ((m['detailsTextColor'] ?? 0xFF0F172A) as num).toInt(),
        orgFontSize: ((m['orgFontSize'] ?? 10.0) as num).toDouble(),
        taglineFontSize: ((m['taglineFontSize'] ?? 5.8) as num).toDouble(),
        detailsFontSize: ((m['detailsFontSize'] ?? 7.4) as num).toDouble(),
        detailsYOffset: ((m['detailsYOffset'] ?? 2.0) as num).toDouble(),
        showQr: (m['showQr'] ?? true) == true,
        showPrincipalSign: (m['showPrincipalSign'] ?? true) == true,
        showSignBox: (m['showSignBox'] ?? true) == true,
        showName: (m['showName'] ?? true) == true,
        showClass: (m['showClass'] ?? true) == true,
        showRollNo: (m['showRollNo'] ?? true) == true,
        showFather: (m['showFather'] ?? true) == true,
        showDob: (m['showDob'] ?? true) == true,
        showMobile: (m['showMobile'] ?? true) == true,
        showBloodGroup: (m['showBloodGroup'] ?? true) == true,
        showAddress: (m['showAddress'] ?? true) == true,
        showPinCode: (m['showPinCode'] ?? true) == true,
        showCustomField1: (m['showCustomField1'] ?? false) == true,
        showCustomField2: (m['showCustomField2'] ?? false) == true,
        customField1Label: m['customField1Label']?.toString() ?? 'Bus Route',
        customField2Label: m['customField2Label']?.toString() ?? 'House',
        overlayPhotoOffsetX: ((m['overlayPhotoOffsetX'] ?? 0.0) as num).toDouble(),
        overlayPhotoOffsetY: ((m['overlayPhotoOffsetY'] ?? 0.0) as num).toDouble(),
        overlayPhotoScale: ((m['overlayPhotoScale'] ?? 1.0) as num).clamp(0.5, 1.6).toDouble(),
        overlayTextOffsetX: ((m['overlayTextOffsetX'] ?? 0.0) as num).toDouble(),
        overlayTextOffsetY: ((m['overlayTextOffsetY'] ?? 0.0) as num).toDouble(),
        overlayPhotoTextGap: ((m['overlayPhotoTextGap'] ?? 8.0) as num).clamp(0.0, 40.0).toDouble(),
        showBarcode: (m['showBarcode'] ?? false) == true,
        showCenterLogoWatermark: (m['showCenterLogoWatermark'] ?? true) == true,
        centerLogoOpacity: ((m['centerLogoOpacity'] ?? 0.14) as num).clamp(0.05, 1.0).toDouble(),
        centerLogoScale: ((m['centerLogoScale'] ?? 1.0) as num).clamp(0.4, 2.0).toDouble(),
        centerLogoOffsetY: ((m['centerLogoOffsetY'] ?? 0.0) as num).clamp(-90.0, 90.0).toDouble(),
        orgFontFamily: m['orgFontFamily']?.toString() ?? '',
        taglineFontFamily: m['taglineFontFamily']?.toString() ?? '',
        studentNameFontFamily: m['studentNameFontFamily']?.toString() ?? '',
        detailsFontFamily: m['detailsFontFamily']?.toString() ?? '',
        addressFontFamily: m['addressFontFamily']?.toString() ?? '',
        photoShape: m['photoShape']?.toString() ?? 'rounded',
        logoShape: m['logoShape']?.toString() ?? 'circle',
        logoLeftPadding: ((m['logoLeftPadding'] ?? 6.0) as num).clamp(0.0, 28.0).toDouble(),
        orgStretchX: ((m['orgStretchX'] ?? 1.0) as num).clamp(0.7, 1.5).toDouble(),
        taglineStretchX: ((m['taglineStretchX'] ?? 1.0) as num).clamp(0.7, 1.5).toDouble(),
        addressStretchX: ((m['addressStretchX'] ?? 1.0) as num).clamp(0.7, 1.5).toDouble(),
        footerAddressFontSize: ((m['footerAddressFontSize'] ?? 5.9) as num).clamp(4.0, 11.0).toDouble(),
        footerPhoneFontSize: ((m['footerPhoneFontSize'] ?? 6.3) as num).clamp(4.0, 11.0).toDouble(),
        footerTextColor: ((m['footerTextColor'] ?? 0xFFFFFFFF) as num).toInt(),
        showFooterAddress: (m['showFooterAddress'] ?? true) == true,
        showFooterPhone: (m['showFooterPhone'] ?? true) == true,
        footerPhoneBold: (m['footerPhoneBold'] ?? true) == true,
        logoPath: m['logoPath']?.toString(),
        backLogoPath: m['backLogoPath']?.toString(),
        showBackLogo: (m['showBackLogo'] ?? true) == true,
        centerLogoUnderName: (m['centerLogoUnderName'] ?? false) == true,
        signPath: m['signPath']?.toString(),
        corelDrawOverlayPath: m['corelDrawOverlayPath']?.toString(),
        customHeaderHeight:
            ((m['customHeaderHeight'] ?? 1.0) as num).clamp(0.7, 1.4).toDouble(),
        customFooterHeight:
            ((m['customFooterHeight'] ?? 1.0) as num).clamp(0.7, 1.4).toDouble(),
        customPhotoBorderWidth:
            ((m['customPhotoBorderWidth'] ?? 2.2) as num).clamp(0.5, 5.0).toDouble(),
        photoBorderColor: ((m['photoBorderColor'] ?? 0xFFF59E0B) as num).toInt(),
        customPhotoWidthScale: ((m['customPhotoWidthScale'] ?? 1.0) as num).clamp(0.5, 2.0).toDouble(),
        customPhotoHeightScale: ((m['customPhotoHeightScale'] ?? 1.0) as num).clamp(0.5, 2.0).toDouble(),
        customDetailsLineSpacing:
            ((m['customDetailsLineSpacing'] ?? 1.3) as num).clamp(0.5, 4.0).toDouble(),
        applyOverlay: (m['applyOverlay'] ?? false) == true,
        useSignTransparent: (m['useSignTransparent'] ?? true) == true,
        usePhotoBackgroundChanger:
            (m['usePhotoBackgroundChanger'] ?? true) == true,
        useAutoPhotoCorrection: (m['useAutoPhotoCorrection'] ?? true) == true,
        useAutoFaceCrop: (m['useAutoFaceCrop'] ?? true) == true,
        bgRemoveSensitivity: ((m['bgRemoveSensitivity'] ?? 48.0) as num)
            .clamp(20.0, 85.0)
            .toDouble(),
        photoBgColor: ((m['photoBgColor'] ?? 0xFF1D4ED8) as num).toInt(),
        fontFamily: m['fontFamily']?.toString() ?? 'Poppins',
        customFontPath: m['customFontPath']?.toString(),
        customFontName: m['customFontName']?.toString() ?? '',
        cardWidthMm: ((m['cardWidthMm'] ?? 54.0) as num).clamp(40.0, 120.0).toDouble(),
        cardHeightMm: ((m['cardHeightMm'] ?? 86.0) as num).clamp(40.0, 140.0).toDouble(),
        backShiftXMm: ((m['backShiftXMm'] ?? 0.0) as num).clamp(-5.0, 5.0).toDouble(),
        backShiftYMm: ((m['backShiftYMm'] ?? 0.0) as num).clamp(-5.0, 5.0).toDouble(),
        layers: ((m['layers'] as List?) ?? []).map((e) => CardLayer.fromJson(Map<String, dynamic>.from(e))).toList(),
        preservedJson: Map<String, dynamic>.from(m),
      );
}


class SchoolProject {
  String id;
  String name;
  String updatedAt;
  CardDesign design;
  List<Student> students;
  final Map<String, dynamic> preservedJson;

  SchoolProject({
    required this.id,
    required this.name,
    required this.updatedAt,
    required this.design,
    required this.students,
    this.preservedJson = const <String, dynamic>{},
  });

  Map<String, dynamic> toJson() => {
        ...preservedJson,
        'id': id,
        'name': name,
        'updatedAt': updatedAt,
        'design': design.toJson(),
        'students': students.map((e) => e.toJson()).toList(),
      };

  factory SchoolProject.fromJson(Map<String, dynamic> m) => SchoolProject(
        id: m['id']?.toString() ??
            DateTime.now().millisecondsSinceEpoch.toString(),
        name: m['name']?.toString() ?? 'Saved School',
        updatedAt: m['updatedAt']?.toString() ?? '',
        design: CardDesign.fromJson(
            Map<String, dynamic>.from(m['design'] ?? {})),
        students: ((m['students'] as List?) ?? [])
            .map((e) => Student.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        preservedJson: Map<String, dynamic>.from(m),
      );
}

// ======================= IMAGE PROCESSING ENGINE =======================

class ProcessedPhotoResult {
  final String processedPath;
  final String rawPath;
  const ProcessedPhotoResult(this.processedPath, this.rawPath);
}

class ImageFxEngine {
  static Future<ProcessedPhotoResult> processAndSaveStudentPhoto({
    required String inputPath,
    required String studentId,
    required bool autoCorrect,
    required bool faceAutoCrop,
    required bool removeBg,
    required int targetBgHexColor,
    required double bgSensitivity,
    String? existingRawPath,
  }) async {
    final dir = await getApplicationDocumentsDirectory();
    final safeId = studentId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final ts = DateTime.now().millisecondsSinceEpoch;

    String rawPath = existingRawPath ?? '';
    if (rawPath.isEmpty || !File(rawPath).existsSync()) {
      rawPath = '${dir.path}/raw_${safeId}_$ts.jpg';
      await File(inputPath).copy(rawPath);
    }

    final outPath = '${dir.path}/photo_${safeId}_$ts.jpg';
    try {
      final rawBytes = await File(rawPath).readAsBytes();
      if (!autoCorrect && !faceAutoCrop && !removeBg) {
        await File(outPath).writeAsBytes(rawBytes);
        return ProcessedPhotoResult(outPath, rawPath);
      }
      final processed = await compute(_photoAutoCorrectWorker, {
        'bytes': rawBytes,
        'autoCorrect': autoCorrect,
        'faceAutoCrop': faceAutoCrop,
        'removeBg': removeBg,
        'bgHex': targetBgHexColor,
        'bgSensitivity': bgSensitivity,
      });
      await File(outPath).writeAsBytes(processed);
      return ProcessedPhotoResult(outPath, rawPath);
    } catch (_) {
      final copied = await File(rawPath).copy(outPath);
      return ProcessedPhotoResult(copied.path, rawPath);
    }
  }

  static Future<String> processLogoClean(String inputPath) async {
    try {
      final bytes = await File(inputPath).readAsBytes();
      final cleaned = await compute(_logoCleanTrimWorker, bytes);
      final dir = await getApplicationDocumentsDirectory();
      final outPath =
          '${dir.path}/logo_clean_${DateTime.now().millisecondsSinceEpoch}.png';
      await File(outPath).writeAsBytes(cleaned);
      return outPath;
    } catch (_) {
      return inputPath;
    }
  }

  static Future<String> processSignatureTransparent(String inputPath) async {
    try {
      final bytes = await File(inputPath).readAsBytes();
      final cleaned = await compute(_signatureCleanTrimWorker, bytes);
      final dir = await getApplicationDocumentsDirectory();
      final outPath =
          '${dir.path}/sig_clean_${DateTime.now().millisecondsSinceEpoch}.png';
      await File(outPath).writeAsBytes(cleaned);
      return outPath;
    } catch (_) {
      return inputPath;
    }
  }

  static Future<BrandPalette> extractBrandingAIColors(String logoPath) async {
    try {
      final file = File(logoPath);
      final bytes = await file.readAsBytes();
      final image = img_lib.decodeImage(bytes);
      if (image == null) return const BrandPalette(0xFF1E3A8A, 0xFFF59E0B);

      int rSum = 0;
      int gSum = 0;
      int bSum = 0;
      int count = 0;

      for (int y = 0; y < image.height; y += 3) {
        for (int x = 0; x < image.width; x += 3) {
          final pixel = image.getPixel(x, y);
          if (image.numChannels >= 4 && pixel.a.toInt() < 50) continue;
          final r = pixel.r.toInt();
          final g = pixel.g.toInt();
          final b = pixel.b.toInt();
          if (r > 235 && g > 235 && b > 235) continue;
          rSum += r;
          gSum += g;
          bSum += b;
          count++;
        }
      }

      if (count == 0) return const BrandPalette(0xFF1E3A8A, 0xFFF59E0B);

      final avgR = (rSum / count).round();
      final avgG = (gSum / count).round();
      final avgB = (bSum / count).round();

      final primary = 0xFF000000 | (avgR << 16) | (avgG << 8) | avgB;
      final accent = 0xFF000000 |
          ((255 - avgR) << 16) |
          ((255 - avgG) << 8) |
          (255 - avgB);

      return BrandPalette(primary, accent);
    } catch (_) {
      return const BrandPalette(0xFF1E3A8A, 0xFFF59E0B);
    }
  }

  static Future<Map<String, double>> detectCorelSafeZones(
      String templatePath, bool isHorizontal) async {
    try {
      final bytes = await File(templatePath).readAsBytes();
      return await compute(_analyzeCorelTemplateWorker, {
        'bytes': bytes,
        'isHorizontal': isHorizontal,
      });
    } catch (_) {
      return {
        'headerScale': 1.0,
        'footerScale': 1.0,
        'photoScale': 0.92,
        'gap': 10.0,
        'textY': 2.0,
      };
    }
  }
}

// ============================================================================
// FULL-CARD CURVED MULTI-COLOR GRAPHIC PAINTERS (FLUTTER + PDF 1-TO-1 MATCH)
// ZERO PLAIN BOXES, ZERO WHITE HAIRLINE BORDERS!
// ============================================================================

Color _blendColor(Color a, Color b, double t) => Color.lerp(a, b, t) ?? a;

PdfColor _pdfBlend(int hexA, int hexB, double t) {
  final rA = (hexA >> 16) & 0xFF;
  final gA = (hexA >> 8) & 0xFF;
  final bA = hexA & 0xFF;
  final rB = (hexB >> 16) & 0xFF;
  final gB = (hexB >> 8) & 0xFF;
  final bB = hexB & 0xFF;
  final r = (rA + (rB - rA) * t).round().clamp(0, 255).toInt();
  final g = (gA + (gB - gA) * t).round().clamp(0, 255).toInt();
  final b = (bA + (bB - bA) * t).round().clamp(0, 255).toInt();
  return PdfColor(r / 255.0, g / 255.0, b / 255.0);
}

class RichCardArtPainter extends CustomPainter {
  final String style;
  final Color primary;
  final Color secondary;
  final Color accent;
  final Color bgTint;
  final bool isHorizontal;
  final bool isBack;

  RichCardArtPainter({
    required this.style,
    required this.primary,
    required this.secondary,
    required this.accent,
    required this.bgTint,
    required this.isHorizontal,
    this.isBack = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final Color softPrimary = _blendColor(Colors.white, primary, 0.13);
    final Color midPrimary = _blendColor(Colors.white, secondary, 0.25);
    final Color softAccent = _blendColor(Colors.white, accent, 0.19);
    final Color deepPrimary = _blendColor(primary, Colors.black, 0.24);

    // Overscan base gradient (-2..w+2) so zero white hairline ever appears at edges!
    final bgPaint = Paint()
      ..shader = LinearGradient(
        colors: [Colors.white, bgTint, softPrimary],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ).createShader(Rect.fromLTWH(-2, -2, w + 4, h + 4));
    canvas.drawRect(Rect.fromLTWH(-2, -2, w + 4, h + 4), bgPaint);

    // Clean background (diagonal lines removed)
// Circle rings removed per user request

    final double headH = isHorizontal ? h * 0.27 : h * 0.22;
    final double footH = isHorizontal ? h * 0.145 : h * 0.115;

    final pGrad = Paint()
      ..shader = LinearGradient(
        colors: [deepPrimary, primary, secondary],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ).createShader(Rect.fromLTWH(0, 0, w, headH * 1.4));

    final pFootGrad = Paint()
      ..shader = LinearGradient(
        colors: [primary, deepPrimary],
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
      ).createShader(Rect.fromLTWH(0, h - footH * 1.5, w, footH * 1.6));

    final pSecondary = Paint()..color = secondary;
    final pAccent = Paint()..color = accent;
    final pSoftP = Paint()..color = midPrimary;
    final pSoftA = Paint()..color = softAccent;

    if (isBack) {
      final topAcc = Path()
        ..moveTo(-2, -2)
        ..lineTo(w + 2, -2)
        ..lineTo(w + 2, headH * 0.88)
        ..quadraticBezierTo(w * 0.5, headH * 1.24, -2, headH * 0.88)
        ..close();
      canvas.drawPath(topAcc, pAccent);

      final topMain = Path()
        ..moveTo(-2, -2)
        ..lineTo(w + 2, -2)
        ..lineTo(w + 2, headH * 0.78)
        ..quadraticBezierTo(w * 0.5, headH * 1.12, -2, headH * 0.78)
        ..close();
      canvas.drawPath(topMain, pGrad);

      final botAcc = Path()
        ..moveTo(-2, h + 2)
        ..lineTo(w + 2, h + 2)
        ..lineTo(w + 2, h - footH * 1.15)
        ..quadraticBezierTo(w * 0.5, h - footH * 0.78, -2, h - footH * 1.15)
        ..close();
      canvas.drawPath(botAcc, pAccent);

      final botMain = Path()
        ..moveTo(-2, h + 2)
        ..lineTo(w + 2, h + 2)
        ..lineTo(w + 2, h - footH * 1.02)
        ..quadraticBezierTo(w * 0.5, h - footH * 0.70, -2, h - footH * 1.02)
        ..close();
      canvas.drawPath(botMain, pFootGrad);
      return;
    }

    switch (style) {
      case 'royal_wave':
        // Soft translucent halo wave
        final halo = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 1.26)
          ..cubicTo(w * 0.70, headH * 1.56, w * 0.30, headH * 0.86, -2, headH * 1.32)
          ..close();
        canvas.drawPath(halo, pSoftP);

        // Bright accent S-curve
        final accWave = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 1.08)
          ..cubicTo(w * 0.64, headH * 1.42, w * 0.34, headH * 0.74, -2, headH * 1.14)
          ..close();
        canvas.drawPath(accWave, pAccent);

        // Main rich gradient curve
        final mainWave = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 0.96)
          ..cubicTo(w * 0.64, headH * 1.30, w * 0.34, headH * 0.64, -2, headH * 1.04)
          ..close();
        canvas.drawPath(mainWave, pGrad);

        // Bottom dual sweeping wave
        final bAcc = Path()
          ..moveTo(-2, h + 2)
          ..lineTo(w + 2, h + 2)
          ..lineTo(w + 2, h - footH * 1.32)
          ..cubicTo(w * 0.66, h - footH * 0.78, w * 0.34, h - footH * 1.52, -2, h - footH * 1.06)
          ..close();
        canvas.drawPath(bAcc, pAccent);

        final bMain = Path()
          ..moveTo(-2, h + 2)
          ..lineTo(w + 2, h + 2)
          ..lineTo(w + 2, h - footH * 1.12)
          ..cubicTo(w * 0.66, h - footH * 0.65, w * 0.34, h - footH * 1.32, -2, h - footH * 0.92)
          ..close();
        canvas.drawPath(bMain, pFootGrad);
        break;

      case 'double_swoosh':
        // Flowing side graphic bubbles
        canvas.drawCircle(Offset(w * 0.96, h * 0.44), w * 0.24, pSoftA);
        canvas.drawCircle(Offset(w * 0.04, h * 0.66), w * 0.20, pSoftP);

        // Layered asymmetric double swoosh header
        final sw1 = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 1.24)
          ..quadraticBezierTo(w * 0.62, headH * 0.80, -2, headH * 1.26)
          ..close();
        canvas.drawPath(sw1, pSecondary);

        final sw2 = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 0.96)
          ..quadraticBezierTo(w * 0.42, headH * 1.44, -2, headH * 0.96)
          ..close();
        canvas.drawPath(sw2, pAccent);

        final sw3 = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 0.86)
          ..quadraticBezierTo(w * 0.42, headH * 1.32, -2, headH * 0.88)
          ..close();
        canvas.drawPath(sw3, pGrad);

        // Bottom mirrored swoosh
        final bSw1 = Path()
          ..moveTo(-2, h + 2)
          ..lineTo(w + 2, h + 2)
          ..lineTo(w + 2, h - footH * 1.22)
          ..quadraticBezierTo(w * 0.55, h - footH * 0.82, -2, h - footH * 1.28)
          ..close();
        canvas.drawPath(bSw1, pAccent);

        final bSw2 = Path()
          ..moveTo(-2, h + 2)
          ..lineTo(w + 2, h + 2)
          ..lineTo(w + 2, h - footH * 1.06)
          ..quadraticBezierTo(w * 0.55, h - footH * 0.72, -2, h - footH * 1.12)
          ..close();
        canvas.drawPath(bSw2, pFootGrad);
        break;

      case 'prism_slant':
        final midBand = Path()
          ..moveTo(-2, h * 0.36)
          ..lineTo(w + 2, h * 0.18)
          ..lineTo(w + 2, h * 0.52)
          ..lineTo(-2, h * 0.70)
          ..close();
        canvas.drawPath(midBand, pSoftA);

        final topBack = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 0.82)
          ..lineTo(-2, headH * 1.30)
          ..close();
        canvas.drawPath(topBack, pAccent);

        final topFront = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 0.72)
          ..lineTo(-2, headH * 1.16)
          ..close();
        canvas.drawPath(topFront, pGrad);

        final facet = Path()
          ..moveTo(w * 0.70, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 0.82)
          ..close();
        canvas.drawPath(facet, pSecondary);

        final botBack = Path()
          ..moveTo(-2, h + 2)
          ..lineTo(w + 2, h + 2)
          ..lineTo(w + 2, h - footH * 1.42)
          ..lineTo(-2, h - footH * 0.92)
          ..close();
        canvas.drawPath(botBack, pAccent);

        final botFront = Path()
          ..moveTo(-2, h + 2)
          ..lineTo(w + 2, h + 2)
          ..lineTo(w + 2, h - footH * 1.20)
          ..lineTo(-2, h - footH * 0.82)
          ..close();
        canvas.drawPath(botFront, pFootGrad);
        break;

      case 'crest_shield':
        canvas.drawRect(Rect.fromLTWH(-2, 0, w * 0.036, h), pSoftP);
        canvas.drawRect(Rect.fromLTWH(w * 0.964, 0, w * 0.04, h), pSoftP);

        final vAcc = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 0.92)
          ..lineTo(w * 0.5, headH * 1.32)
          ..lineTo(-2, headH * 0.92)
          ..close();
        canvas.drawPath(vAcc, pAccent);

        final vMain = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 0.82)
          ..lineTo(w * 0.5, headH * 1.18)
          ..lineTo(-2, headH * 0.82)
          ..close();
        canvas.drawPath(vMain, pGrad);

        final bvAcc = Path()
          ..moveTo(-2, h + 2)
          ..lineTo(w + 2, h + 2)
          ..lineTo(w + 2, h - footH * 1.05)
          ..lineTo(w * 0.5, h - footH * 1.46)
          ..lineTo(-2, h - footH * 1.05)
          ..close();
        canvas.drawPath(bvAcc, pAccent);

        final bvMain = Path()
          ..moveTo(-2, h + 2)
          ..lineTo(w + 2, h + 2)
          ..lineTo(w + 2, h - footH * 0.88)
          ..lineTo(w * 0.5, h - footH * 1.26)
          ..lineTo(-2, h - footH * 0.88)
          ..close();
        canvas.drawPath(bvMain, pFootGrad);
        break;

      case 'orbit_arc':
        canvas.drawCircle(Offset(w * 0.95, h * 0.34), w * 0.28, pSoftA);
        canvas.drawCircle(Offset(w * 0.05, h * 0.70), w * 0.25, pSoftP);

        final domeAcc = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 0.74)
          ..quadraticBezierTo(w * 0.5, headH * 1.48, -2, headH * 0.74)
          ..close();
        canvas.drawPath(domeAcc, pAccent);

        final domeMain = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 0.64)
          ..quadraticBezierTo(w * 0.5, headH * 1.36, -2, headH * 0.64)
          ..close();
        canvas.drawPath(domeMain, pGrad);

        final botAcc = Path()
          ..moveTo(-2, h + 2)
          ..lineTo(w + 2, h + 2)
          ..lineTo(w + 2, h - footH * 0.96)
          ..quadraticBezierTo(w * 0.5, h - footH * 1.48, -2, h - footH * 0.96)
          ..close();
        canvas.drawPath(botAcc, pAccent);

        final botArc = Path()
          ..moveTo(-2, h + 2)
          ..lineTo(w + 2, h + 2)
          ..lineTo(w + 2, h - footH * 0.86)
          ..quadraticBezierTo(w * 0.5, h - footH * 1.34, -2, h - footH * 0.86)
          ..close();
        canvas.drawPath(botArc, pFootGrad);
        break;

      case 'ribbon_flow':
        final leftRibbon = Path()
          ..moveTo(-2, -2)
          ..lineTo(w * 0.11, -2)
          ..cubicTo(w * 0.16, h * 0.35, w * 0.04, h * 0.65, w * 0.12, h + 2)
          ..lineTo(-2, h + 2)
          ..close();
        canvas.drawPath(leftRibbon, pSoftP);

        final leftRibbonAcc = Path()
          ..moveTo(-2, -2)
          ..lineTo(w * 0.055, -2)
          ..cubicTo(w * 0.095, h * 0.35, w * 0.01, h * 0.65, w * 0.065, h + 2)
          ..lineTo(-2, h + 2)
          ..close();
        canvas.drawPath(leftRibbonAcc, pAccent);

        final rHeadAcc = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 1.04)
          ..quadraticBezierTo(w * 0.6, headH * 1.28, -2, headH * 0.94)
          ..close();
        canvas.drawPath(rHeadAcc, pAccent);

        final rHead = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 0.94)
          ..quadraticBezierTo(w * 0.6, headH * 1.18, -2, headH * 0.84)
          ..close();
        canvas.drawPath(rHead, pGrad);

        final rFoot = Path()
          ..moveTo(-2, h + 2)
          ..lineTo(w + 2, h + 2)
          ..lineTo(w + 2, h - footH * 1.06)
          ..quadraticBezierTo(w * 0.45, h - footH * 0.78, -2, h - footH * 1.18)
          ..close();
        canvas.drawPath(rFoot, pFootGrad);
        break;

      case 'aurora_split':
        final splitPath = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, h * 0.42)
          ..quadraticBezierTo(w * 0.5, h * 0.56, -2, h * 0.60)
          ..close();
        canvas.drawPath(splitPath, pSoftP);

        final sash = Path()
          ..moveTo(-2, h * 0.59)
          ..quadraticBezierTo(w * 0.5, h * 0.55, w + 2, h * 0.41)
          ..lineTo(w + 2, h * 0.44)
          ..quadraticBezierTo(w * 0.5, h * 0.58, -2, h * 0.62)
          ..close();
        canvas.drawPath(sash, pAccent);

        final aHeadAcc = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 1.08)
          ..quadraticBezierTo(w * 0.5, headH * 0.92, -2, headH * 1.14)
          ..close();
        canvas.drawPath(aHeadAcc, pAccent);

        final aHead = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 0.98)
          ..quadraticBezierTo(w * 0.5, headH * 0.84, -2, headH * 1.04)
          ..close();
        canvas.drawPath(aHead, pGrad);

        final bShard = Path()
          ..moveTo(-2, h + 2)
          ..lineTo(w + 2, h + 2)
          ..lineTo(w + 2, h - footH * 1.16)
          ..quadraticBezierTo(w * 0.5, h - footH * 0.90, -2, h - footH * 1.02)
          ..close();
        canvas.drawPath(bShard, pFootGrad);
        break;

      case 'cyber_hex':
        final dotP = Paint()..color = primary.withOpacity(0.11);
        for (double y = headH; y < h - footH; y += 11) {
          for (double x = 8; x < w - 8; x += 11) {
            canvas.drawCircle(Offset(x, y), 1.1, dotP);
          }
        }
        final cAcc = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 0.86)
          ..lineTo(w * 0.82, headH * 1.18)
          ..lineTo(w * 0.18, headH * 1.18)
          ..lineTo(-2, headH * 0.86)
          ..close();
        canvas.drawPath(cAcc, pAccent);

        final cMain = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 0.76)
          ..lineTo(w * 0.82, headH * 1.06)
          ..lineTo(w * 0.18, headH * 1.06)
          ..lineTo(-2, headH * 0.76)
          ..close();
        canvas.drawPath(cMain, pGrad);

        canvas.drawRect(Rect.fromLTWH(0, h * 0.34, w * 0.028, h * 0.28), pAccent);
        canvas.drawRect(
            Rect.fromLTWH(w * 0.972, h * 0.42, w * 0.028, h * 0.28), pSecondary);

        final cfMain = Path()
          ..moveTo(-2, h + 2)
          ..lineTo(w + 2, h + 2)
          ..lineTo(w + 2, h - footH * 0.94)
          ..lineTo(w * 0.84, h - footH * 1.24)
          ..lineTo(w * 0.16, h - footH * 1.24)
          ..lineTo(-2, h - footH * 0.94)
          ..close();
        canvas.drawPath(cfMain, pFootGrad);
        canvas.drawRect(
            Rect.fromLTWH(w * 0.24, h - footH * 1.28, w * 0.52, 2.5), pAccent);
        break;

      case 'luxe_badge':
        final fullGrad = Paint()
          ..shader = LinearGradient(
            colors: [deepPrimary, primary, secondary],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ).createShader(Rect.fromLTWH(-2, -2, w + 4, h + 4));
        canvas.drawRect(Rect.fromLTWH(-2, -2, w + 4, h + 4), fullGrad);

        final c1 = Path()
          ..moveTo(-2, -2)
          ..lineTo(w * 0.42, -2)
          ..quadraticBezierTo(w * 0.20, h * 0.10, -2, h * 0.18)
          ..close();
        canvas.drawPath(c1, pAccent);

        final c2 = Path()
          ..moveTo(w + 2, h + 2)
          ..lineTo(w * 0.58, h + 2)
          ..quadraticBezierTo(w * 0.80, h * 0.90, w + 2, h * 0.80)
          ..close();
        canvas.drawPath(c2, pAccent);

        final panelRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(
            w * 0.042,
            headH * 0.96,
            w * 0.916,
            h - headH * 0.96 - footH * 1.02,
          ),
          const Radius.circular(14),
        );
        canvas.drawRRect(
            panelRect, Paint()..color = Colors.white.withOpacity(0.96));
        canvas.drawRRect(
          panelRect,
          Paint()
            ..color = accent
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6,
        );
        break;

      case 'mosaic_pro':
      default:
        final t2 = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 1.18)
          ..lineTo(w * 0.54, headH * 0.92)
          ..lineTo(-2, headH * 1.16)
          ..close();
        canvas.drawPath(t2, pAccent);

        final t1 = Path()
          ..moveTo(-2, -2)
          ..lineTo(w + 2, -2)
          ..lineTo(w + 2, headH * 0.96)
          ..lineTo(w * 0.54, headH * 0.82)
          ..lineTo(-2, headH * 1.06)
          ..close();
        canvas.drawPath(t1, pGrad);

        final ml = Path()
          ..moveTo(-2, h * 0.30)
          ..lineTo(w * 0.14, h * 0.44)
          ..lineTo(-2, h * 0.58)
          ..close();
        canvas.drawPath(ml, pSoftA);

        final mr = Path()
          ..moveTo(w + 2, h * 0.46)
          ..lineTo(w * 0.86, h * 0.60)
          ..lineTo(w + 2, h * 0.74)
          ..close();
        canvas.drawPath(mr, pSoftP);

        final b1 = Path()
          ..moveTo(-2, h + 2)
          ..lineTo(w + 2, h + 2)
          ..lineTo(w + 2, h - footH * 1.28)
          ..lineTo(w * 0.44, h - footH * 0.90)
          ..lineTo(-2, h - footH * 1.18)
          ..close();
        canvas.drawPath(b1, pAccent);

        final b2 = Path()
          ..moveTo(-2, h + 2)
          ..lineTo(w + 2, h + 2)
          ..lineTo(w + 2, h - footH * 1.08)
          ..lineTo(w * 0.44, h - footH * 0.82)
          ..lineTo(-2, h - footH * 1.02)
          ..close();
        canvas.drawPath(b2, pFootGrad);
        break;
    }
  }

  @override
  bool shouldRepaint(covariant RichCardArtPainter old) =>
      old.style != style ||
      old.primary != primary ||
      old.secondary != secondary ||
      old.accent != accent ||
      old.bgTint != bgTint ||
      old.isHorizontal != isHorizontal ||
      old.isBack != isBack;
}

void _paintPdfRichArt(
  PdfGraphics canvas,
  PdfPoint size, {
  required String style,
  required int primaryHex,
  required int secondaryHex,
  required int accentHex,
  required int bgTintHex,
  required bool isHorizontal,
  bool isBack = false,
}) {
  final double w = size.x;
  final double h = size.y;
  double py(double topY) => h - topY;

  final PdfColor primary = PdfColor.fromInt(primaryHex);
  final PdfColor secondary = PdfColor.fromInt(secondaryHex);
  final PdfColor accent = PdfColor.fromInt(accentHex);
  final PdfColor bgTint = PdfColor.fromInt(bgTintHex);
  final PdfColor softP = _pdfBlend(0xFFFFFFFF, secondaryHex, 0.16);
  final PdfColor softA = _pdfBlend(0xFFFFFFFF, accentHex, 0.18);

  canvas.setFillColor(bgTint);
  canvas.drawRect(0, 0, w, h);
  canvas.fillPath();

  // Clean PDF background (diagonal lines removed)

// PDF circle rings removed per user request

  final double headH = isHorizontal ? h * 0.27 : h * 0.22;
  final double footH = isHorizontal ? h * 0.145 : h * 0.115;

  void fillPoly(List<List<double>> pts, PdfColor color) {
    if (pts.isEmpty) return;
    canvas.setFillColor(color);
    canvas.moveTo(pts[0][0], py(pts[0][1]));
    for (int i = 1; i < pts.length; i++) {
      canvas.lineTo(pts[i][0], py(pts[i][1]));
    }
    canvas.closePath();
    canvas.fillPath();
  }

  if (isBack) {
    canvas.setFillColor(accent);
    canvas.moveTo(0, py(0));
    canvas.lineTo(w, py(0));
    canvas.lineTo(w, py(headH * 0.88));
    canvas.curveTo(w * 0.65, py(headH * 1.18), w * 0.35, py(headH * 1.18), 0, py(headH * 0.88));
    canvas.closePath();
    canvas.fillPath();

    canvas.setFillColor(primary);
    canvas.moveTo(0, py(0));
    canvas.lineTo(w, py(0));
    canvas.lineTo(w, py(headH * 0.78));
    canvas.curveTo(w * 0.65, py(headH * 1.08), w * 0.35, py(headH * 1.08), 0, py(headH * 0.78));
    canvas.closePath();
    canvas.fillPath();

    canvas.setFillColor(accent);
    canvas.moveTo(0, py(h));
    canvas.lineTo(w, py(h));
    canvas.lineTo(w, py(h - footH * 1.15));
    canvas.curveTo(w * 0.65, py(h - footH * 0.82), w * 0.35, py(h - footH * 0.82), 0, py(h - footH * 1.15));
    canvas.closePath();
    canvas.fillPath();

    canvas.setFillColor(primary);
    canvas.moveTo(0, py(h));
    canvas.lineTo(w, py(h));
    canvas.lineTo(w, py(h - footH * 1.02));
    canvas.curveTo(w * 0.65, py(h - footH * 0.72), w * 0.35, py(h - footH * 0.72), 0, py(h - footH * 1.02));
    canvas.closePath();
    canvas.fillPath();
    return;
  }

  switch (style) {
    case 'royal_wave':
      canvas.setFillColor(softP);
      canvas.moveTo(0, py(0));
      canvas.lineTo(w, py(0));
      canvas.lineTo(w, py(headH * 1.26));
      canvas.curveTo(w * 0.70, py(headH * 1.56), w * 0.30, py(headH * 0.86), 0, py(headH * 1.32));
      canvas.closePath();
      canvas.fillPath();

      canvas.setFillColor(accent);
      canvas.moveTo(0, py(0));
      canvas.lineTo(w, py(0));
      canvas.lineTo(w, py(headH * 1.08));
      canvas.curveTo(w * 0.64, py(headH * 1.42), w * 0.34, py(headH * 0.74), 0, py(headH * 1.14));
      canvas.closePath();
      canvas.fillPath();

      canvas.setFillColor(primary);
      canvas.moveTo(0, py(0));
      canvas.lineTo(w, py(0));
      canvas.lineTo(w, py(headH * 0.96));
      canvas.curveTo(w * 0.64, py(headH * 1.30), w * 0.34, py(headH * 0.64), 0, py(headH * 1.04));
      canvas.closePath();
      canvas.fillPath();

      canvas.setFillColor(accent);
      canvas.moveTo(0, py(h));
      canvas.lineTo(w, py(h));
      canvas.lineTo(w, py(h - footH * 1.32));
      canvas.curveTo(w * 0.66, py(h - footH * 0.78), w * 0.34, py(h - footH * 1.52), 0, py(h - footH * 1.06));
      canvas.closePath();
      canvas.fillPath();

      canvas.setFillColor(primary);
      canvas.moveTo(0, py(h));
      canvas.lineTo(w, py(h));
      canvas.lineTo(w, py(h - footH * 1.12));
      canvas.curveTo(w * 0.66, py(h - footH * 0.65), w * 0.34, py(h - footH * 1.32), 0, py(h - footH * 0.92));
      canvas.closePath();
      canvas.fillPath();
      break;

    case 'double_swoosh':
      canvas.setFillColor(softA);
      canvas.drawEllipse(w * 0.96, py(h * 0.44), w * 0.22, w * 0.22);
      canvas.fillPath();
      canvas.setFillColor(softP);
      canvas.drawEllipse(w * 0.04, py(h * 0.66), w * 0.18, w * 0.18);
      canvas.fillPath();

      canvas.setFillColor(secondary);
      canvas.moveTo(0, py(0));
      canvas.lineTo(w, py(0));
      canvas.lineTo(w, py(headH * 1.24));
      canvas.curveTo(w * 0.66, py(headH * 0.85), w * 0.34, py(headH * 0.95), 0, py(headH * 1.26));
      canvas.closePath();
      canvas.fillPath();

      canvas.setFillColor(accent);
      canvas.moveTo(0, py(0));
      canvas.lineTo(w, py(0));
      canvas.lineTo(w, py(headH * 0.96));
      canvas.curveTo(w * 0.55, py(headH * 1.38), w * 0.30, py(headH * 1.32), 0, py(headH * 0.96));
      canvas.closePath();
      canvas.fillPath();

      canvas.setFillColor(primary);
      canvas.moveTo(0, py(0));
      canvas.lineTo(w, py(0));
      canvas.lineTo(w, py(headH * 0.86));
      canvas.curveTo(w * 0.55, py(headH * 1.26), w * 0.30, py(headH * 1.20), 0, py(headH * 0.88));
      canvas.closePath();
      canvas.fillPath();

      canvas.setFillColor(accent);
      canvas.moveTo(0, py(h));
      canvas.lineTo(w, py(h));
      canvas.lineTo(w, py(h - footH * 1.22));
      canvas.curveTo(w * 0.65, py(h - footH * 0.85), w * 0.35, py(h - footH * 0.92), 0, py(h - footH * 1.28));
      canvas.closePath();
      canvas.fillPath();

      canvas.setFillColor(primary);
      canvas.moveTo(0, py(h));
      canvas.lineTo(w, py(h));
      canvas.lineTo(w, py(h - footH * 1.06));
      canvas.curveTo(w * 0.65, py(h - footH * 0.74), w * 0.35, py(h - footH * 0.82), 0, py(h - footH * 1.12));
      canvas.closePath();
      canvas.fillPath();
      break;

    case 'prism_slant':
      fillPoly([[0, h * 0.36], [w, h * 0.18], [w, h * 0.52], [0, h * 0.70]], softA);
      fillPoly([[0, 0], [w, 0], [w, headH * 0.82], [0, headH * 1.30]], accent);
      fillPoly([[0, 0], [w, 0], [w, headH * 0.72], [0, headH * 1.16]], primary);
      fillPoly([[w * 0.70, 0], [w, 0], [w, headH * 0.82]], secondary);
      fillPoly([[0, h], [w, h], [w, h - footH * 1.42], [0, h - footH * 0.92]], accent);
      fillPoly([[0, h], [w, h], [w, h - footH * 1.20], [0, h - footH * 0.82]], primary);
      break;

    case 'crest_shield':
      fillPoly([[0, 0], [w * 0.032, 0], [w * 0.032, h], [0, h]], softP);
      fillPoly([[w * 0.968, 0], [w, 0], [w, h], [w * 0.968, h]], softP);
      fillPoly([[0, 0], [w, 0], [w, headH * 0.92], [w * 0.5, headH * 1.32], [0, headH * 0.92]], accent);
      fillPoly([[0, 0], [w, 0], [w, headH * 0.82], [w * 0.5, headH * 1.18], [0, headH * 0.82]], primary);
      fillPoly([[0, h], [w, h], [w, h - footH * 1.05], [w * 0.5, h - footH * 1.46], [0, h - footH * 1.05]], accent);
      fillPoly([[0, h], [w, h], [w, h - footH * 0.88], [w * 0.5, h - footH * 1.26], [0, h - footH * 0.88]], primary);
      break;

    case 'orbit_arc':
      canvas.setFillColor(softA);
      canvas.drawEllipse(w * 0.95, py(h * 0.34), w * 0.26, w * 0.26);
      canvas.fillPath();
      canvas.setFillColor(softP);
      canvas.drawEllipse(w * 0.05, py(h * 0.70), w * 0.22, w * 0.22);
      canvas.fillPath();

      canvas.setFillColor(accent);
      canvas.moveTo(0, py(0));
      canvas.lineTo(w, py(0));
      canvas.lineTo(w, py(headH * 0.74));
      canvas.curveTo(w * 0.65, py(headH * 1.42), w * 0.35, py(headH * 1.42), 0, py(headH * 0.74));
      canvas.closePath();
      canvas.fillPath();

      canvas.setFillColor(primary);
      canvas.moveTo(0, py(0));
      canvas.lineTo(w, py(0));
      canvas.lineTo(w, py(headH * 0.64));
      canvas.curveTo(w * 0.65, py(headH * 1.30), w * 0.35, py(headH * 1.30), 0, py(headH * 0.64));
      canvas.closePath();
      canvas.fillPath();

      canvas.setFillColor(accent);
      canvas.moveTo(0, py(h));
      canvas.lineTo(w, py(h));
      canvas.lineTo(w, py(h - footH * 0.96));
      canvas.curveTo(w * 0.65, py(h - footH * 1.40), w * 0.35, py(h - footH * 1.40), 0, py(h - footH * 0.96));
      canvas.closePath();
      canvas.fillPath();

      canvas.setFillColor(primary);
      canvas.moveTo(0, py(h));
      canvas.lineTo(w, py(h));
      canvas.lineTo(w, py(h - footH * 0.86));
      canvas.curveTo(w * 0.65, py(h - footH * 1.28), w * 0.35, py(h - footH * 1.28), 0, py(h - footH * 0.86));
      canvas.closePath();
      canvas.fillPath();
      break;

    case 'ribbon_flow':
      canvas.setFillColor(softP);
      canvas.moveTo(0, py(0));
      canvas.lineTo(w * 0.11, py(0));
      canvas.curveTo(w * 0.16, py(h * 0.35), w * 0.04, py(h * 0.65), w * 0.12, py(h));
      canvas.lineTo(0, py(h));
      canvas.closePath();
      canvas.fillPath();

      canvas.setFillColor(accent);
      canvas.moveTo(0, py(0));
      canvas.lineTo(w * 0.055, py(0));
      canvas.curveTo(w * 0.095, py(h * 0.35), w * 0.01, py(h * 0.65), w * 0.065, py(h));
      canvas.lineTo(0, py(h));
      canvas.closePath();
      canvas.fillPath();

      canvas.setFillColor(accent);
      canvas.moveTo(0, py(0));
      canvas.lineTo(w, py(0));
      canvas.lineTo(w, py(headH * 1.04));
      canvas.curveTo(w * 0.65, py(headH * 1.24), w * 0.35, py(headH * 1.12), 0, py(headH * 0.94));
      canvas.closePath();
      canvas.fillPath();

      canvas.setFillColor(primary);
      canvas.moveTo(0, py(0));
      canvas.lineTo(w, py(0));
      canvas.lineTo(w, py(headH * 0.94));
      canvas.curveTo(w * 0.65, py(headH * 1.14), w * 0.35, py(headH * 1.02), 0, py(headH * 0.84));
      canvas.closePath();
      canvas.fillPath();

      canvas.setFillColor(primary);
      canvas.moveTo(0, py(h));
      canvas.lineTo(w, py(h));
      canvas.lineTo(w, py(h - footH * 1.06));
      canvas.curveTo(w * 0.6, py(h - footH * 0.78), w * 0.3, py(h - footH * 0.98), 0, py(h - footH * 1.18));
      canvas.closePath();
      canvas.fillPath();
      break;

    case 'aurora_split':
      fillPoly([[0, 0], [w, 0], [w, h * 0.42], [0, h * 0.60]], softP);
      fillPoly([[0, h * 0.59], [w, h * 0.41], [w, h * 0.44], [0, h * 0.62]], accent);
      fillPoly([[0, 0], [w, 0], [w, headH * 1.06], [0, headH * 1.12]], accent);
      fillPoly([[0, 0], [w, 0], [w, headH * 0.96], [0, headH * 1.02]], primary);
      fillPoly([[0, h], [w, h], [w, h - footH * 1.16], [0, h - footH * 1.02]], primary);
      break;

    case 'cyber_hex':
      fillPoly([[0, 0], [w, 0], [w, headH * 0.86], [w * 0.82, headH * 1.18], [w * 0.18, headH * 1.18], [0, headH * 0.86]], accent);
      fillPoly([[0, 0], [w, 0], [w, headH * 0.76], [w * 0.82, headH * 1.06], [w * 0.18, headH * 1.06], [0, headH * 0.76]], primary);
      fillPoly([[0, h * 0.34], [w * 0.028, h * 0.34], [w * 0.028, h * 0.62], [0, h * 0.62]], accent);
      fillPoly([[w * 0.972, h * 0.42], [w, h * 0.42], [w, h * 0.70], [w * 0.972, h * 0.70]], secondary);
      fillPoly([[0, h], [w, h], [w, h - footH * 0.94], [w * 0.84, h - footH * 1.24], [w * 0.16, h - footH * 1.24], [0, h - footH * 0.94]], primary);
      break;

    case 'luxe_badge':
      fillPoly([[0, 0], [w, 0], [w, h], [0, h]], primary);
      fillPoly([[0, 0], [w * 0.42, 0], [0, h * 0.18]], accent);
      fillPoly([[w, h], [w * 0.58, h], [w, h * 0.80]], accent);
      final double px = w * 0.042;
      final double pyTop = headH * 0.96;
      final double pwRect = w * 0.916;
      final double phRect = h - pyTop - footH * 1.02;
      canvas.setFillColor(PdfColors.white);
      canvas.drawRect(px, py(pyTop + phRect), pwRect, phRect);
      canvas.fillPath();
      canvas.setStrokeColor(accent);
      canvas.setLineWidth(1.2);
      canvas.drawRect(px, py(pyTop + phRect), pwRect, phRect);
      canvas.strokePath();
      break;

    case 'mosaic_pro':
    default:
      fillPoly([[0, 0], [w, 0], [w, headH * 1.18], [w * 0.54, headH * 0.92], [0, headH * 1.16]], accent);
      fillPoly([[0, 0], [w, 0], [w, headH * 0.96], [w * 0.54, headH * 0.82], [0, headH * 1.06]], primary);
      fillPoly([[0, h * 0.30], [w * 0.14, h * 0.44], [0, h * 0.58]], softA);
      fillPoly([[w, h * 0.46], [w * 0.86, h * 0.60], [w, h * 0.74]], softP);
      fillPoly([[0, h], [w, h], [w, h - footH * 1.28], [w * 0.44, h - footH * 0.90], [0, h - footH * 1.18]], accent);
      fillPoly([[0, h], [w, h], [w, h - footH * 1.08], [w * 0.44, h - footH * 0.82], [0, h - footH * 1.02]], primary);
      break;
  }
}


class CardLabels {
  static const List<String> allCategories = [
    'School',
    'College',
    'Coaching',
    'Corporate',
    'Hospital',
    'Press/Media',
    'Event/VIP',
    'Gym/Club',
    'Shop/Staff',
    'Visitor',
  ];

  static String idLabel(String cat) => switch (cat) {
        'College' => 'Enroll No',
        'Coaching' => 'Reg No',
        'Corporate' => 'Emp ID',
        'Hospital' => 'Staff ID',
        'Press/Media' => 'Press ID',
        'Event/VIP' => 'Pass No',
        'Gym/Club' => 'Mem ID',
        'Shop/Staff' => 'Staff ID',
        'Visitor' => 'Pass No',
        _ => 'Roll',
      };

  static String classLabel(String cat) => switch (cat) {
        'College' => 'Course',
        'Coaching' => 'Batch',
        'Corporate' => 'Designation',
        'Hospital' => 'Role/Dept',
        'Press/Media' => 'Designation',
        'Event/VIP' => 'Access Level',
        'Gym/Club' => 'Membership',
        'Shop/Staff' => 'Post/Role',
        'Visitor' => 'Purpose',
        _ => 'Class',
      };

  static String fatherLabel(String cat) => switch (cat) {
        'Corporate' => 'Dept',
        'Hospital' => 'Dept',
        'Press/Media' => 'Bureau',
        'Event/VIP' => 'Org/Team',
        'Gym/Club' => 'Plan',
        'Shop/Staff' => 'Branch',
        'Visitor' => 'Meet/Host',
        _ => 'Father',
      };

  static String dobLabel(String cat) => switch (cat) {
        'Corporate' => 'Joining',
        'Event/VIP' => 'Valid',
        'Press/Media' => 'Valid Till',
        'Gym/Club' => 'Valid Till',
        'Visitor' => 'Date',
        _ => 'DOB',
      };

  static String personTitle(String cat) => switch (cat) {
        'School' || 'College' || 'Coaching' => 'Student',
        'Corporate' => 'Employee',
        'Hospital' => 'Staff / Doctor',
        'Press/Media' => 'Reporter / Press',
        'Event/VIP' => 'Pass Holder',
        'Gym/Club' => 'Member',
        'Shop/Staff' => 'Staff',
        'Visitor' => 'Visitor',
        _ => 'Member',
      };

  static String defaultSignLabel(String cat) => switch (cat) {
        'School' => 'Principal Sign',
        'College' => 'Principal / Dean',
        'Coaching' => 'Director Sign',
        'Corporate' => 'HR / Auth Sign',
        'Hospital' => 'Medical Supt.',
        'Press/Media' => 'Chief Editor',
        'Event/VIP' => 'Organizer Sign',
        'Gym/Club' => 'Manager Sign',
        'Shop/Staff' => 'Proprietor Sign',
        'Visitor' => 'Security Sign',
        _ => 'Authorized Sign',
      };
}

class SimpleBarcodePainter extends CustomPainter {
  final String data;
  SimpleBarcodePainter(this.data);

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = Colors.black;
    final hash = data.codeUnits.fold<int>(17, (a, b) => (a * 31 + b) & 0x7FFFFFFF);
    const int bars = 26;
    final double step = size.width / bars;
    for (int i = 0; i < bars; i++) {
      final bit = ((hash >> (i % 24)) ^ (i * 7)) & 1;
      final bool draw = i == 0 || i == 1 || i == bars - 1 || i == bars - 2 || bit == 1;
      if (draw) {
        final double bw = (i % 3 == 0) ? step * 0.72 : step * 0.48;
        canvas.drawRect(Rect.fromLTWH(i * step, 0, bw, size.height), p);
      }
    }
  }

  @override
  bool shouldRepaint(covariant SimpleBarcodePainter old) => old.data != data;
}

// ======================= PDF & HD RENDER ENGINE (EXACT CR80) =======================

class DuplexSheetPage {
  final int sheetIndex;
  final bool isBack;
  const DuplexSheetPage({required this.sheetIndex, required this.isBack});
}

List<DuplexSheetPage> buildDuplexSheetPageSequence(List<int> sheetIndices, {required bool includeBack}) {
  final pages = <DuplexSheetPage>[];
  for (final sheetIndex in sheetIndices) {
    pages.add(DuplexSheetPage(sheetIndex: sheetIndex, isBack: false));
    if (includeBack) pages.add(DuplexSheetPage(sheetIndex: sheetIndex, isBack: true));
  }
  return pages;
}

int duplexSheetCardIndex(int row, int column, int columns, {required bool isBack}) {
  return row * columns + (isBack ? columns - 1 - column : column);
}

class PdfEngine {
  static final Map<String, pw.MemoryImage> _imgCache = {};

  static pw.MemoryImage? _loadLayerImg(CardLayer layer) {
    final key = _CardLayerImageProcessor.keyFor(layer);
    if (key.isEmpty) return null;
    final cached = _imgCache[key];
    if (cached != null) return cached;
    final bytes = _CardLayerImageProcessor.bytesFor(layer);
    if (bytes == null) return null;
    try {
      if (_imgCache.length > 300) _imgCache.clear();
      final image = pw.MemoryImage(bytes);
      _imgCache[key] = image;
      return image;
    } catch (_) {
      return null;
    }
  }

  static pw.MemoryImage? _loadImg(String? path) {
    if (path == null || path.isEmpty) return null;
    final cached = _imgCache[path];
    if (cached != null) return cached;
    try {
      final f = File(path);
      if (f.existsSync()) {
        if (_imgCache.length > 300) _imgCache.clear();
        final img = pw.MemoryImage(f.readAsBytesSync());
        _imgCache[path] = img;
        return img;
      }
    } catch (_) {}
    return null;
  }


  static List<pw.Widget> _buildPdfLayers(CardDesign d, Student student, bool isBack, double cardW, double cardH, pw.Font? customFont) {
    final double baseW = d.isHorizontal ? 344.0 : 216.0;
    final double baseH = d.isHorizontal ? 216.0 : 344.0;
    final double sx = cardW / baseW;
    final double sy = cardH / baseH;
    final List<pw.Widget> out = [];

    for (final l in d.layers.where((e) => e.isBack == isBack)) {
      pw.Widget child;
      if (l.type == 'text') {
        final resolvedText = resolveCardLayerPlaceholders(l.text, student, d);
        final pdfLines = resolvedText.split('\\n');
        final longestLine = pdfLines.fold<int>(0, (m, line) => line.length > m ? line.length : m);
        final estimatedTextWidth = longestLine * l.fontSize * 0.55 + math.max(0, longestLine - 1) * l.letterSpacing;
        final estimatedTextHeight = pdfLines.length * l.fontSize * l.lineSpacing * 1.2;
        final autoFitScale = l.textAutoFit
            ? math.min(1.0, math.min(
                (l.width / math.max(1.0, estimatedTextWidth)),
                (l.height / math.max(1.0, estimatedTextHeight)),
              )).clamp(0.1, 1.0).toDouble()
            : 1.0;
        child = pw.Container(
          width: l.width * sx,
          height: l.height * sy,
          alignment: l.textAlign == 'center'
              ? pw.Alignment.center
              : (l.textAlign == 'right'
                  ? pw.Alignment.centerRight
                  : pw.Alignment.centerLeft),
          child: pw.Text(
            resolvedText,
            textAlign: l.textAlign == 'center'
                ? pw.TextAlign.center
                : (l.textAlign == 'right' ? pw.TextAlign.right : pw.TextAlign.left),
            style: pw.TextStyle(
              font: customFont,
              fontSize: l.fontSize * autoFitScale * sx,
              fontWeight: l.bold ? pw.FontWeight.bold : pw.FontWeight.normal,
              letterSpacing: l.letterSpacing * sx,
              lineSpacing: l.lineSpacing,
              color: PdfColor.fromInt(l.color),
            ),
          ),
        );
      } else if (l.type == 'rect') {
        child = pw.Container(
          width: l.width * sx,
          height: l.height * sy,
          decoration: pw.BoxDecoration(
            color: l.gradientEnabled ? null : PdfColor.fromInt((l.color & 0x00FFFFFF) | (((((l.color >> 24) & 0xFF) * l.fillOpacity).round()) << 24)),
            gradient: l.gradientEnabled ? (l.gradientRadial ? pw.RadialGradient(colors: [PdfColor.fromInt((l.color & 0x00FFFFFF) | (((((l.color >> 24) & 0xFF) * l.fillOpacity).round()) << 24)), PdfColor.fromInt((l.gradientColor & 0x00FFFFFF) | (((((l.gradientColor >> 24) & 0xFF) * l.fillOpacity).round()) << 24))]) : pw.LinearGradient(begin: l.gradientVertical ? pw.Alignment.topCenter : pw.Alignment.centerLeft, end: l.gradientVertical ? pw.Alignment.bottomCenter : pw.Alignment.centerRight, colors: [PdfColor.fromInt((l.color & 0x00FFFFFF) | (((((l.color >> 24) & 0xFF) * l.fillOpacity).round()) << 24)), PdfColor.fromInt((l.gradientColor & 0x00FFFFFF) | (((((l.gradientColor >> 24) & 0xFF) * l.fillOpacity).round()) << 24))])) : null,
            borderRadius: pw.BorderRadius.circular(l.borderRadius * sx),
            boxShadow: l.shadowBlur > 0 ? [pw.BoxShadow(color: PdfColor.fromInt(l.shadowColor), blurRadius: l.shadowBlur * sx, offset: PdfPoint(l.shadowOffsetX * sx, l.shadowOffsetY * sy))] : null,
            border: null,
          ),
          child: l.borderWidth > 0
              ? pw.SvgImage(svg: _editorBoxStrokeSvg('rect', l.width * sx, l.height * sy, l.borderRadius * sx, l.borderColor, l.borderWidth * sx, l.strokeAlignment))
              : null,
        );
      } else if (l.type == 'circle') {
        child = pw.Container(
          width: l.width * sx,
          height: l.height * sy,
          decoration: pw.BoxDecoration(
            color: l.gradientEnabled ? null : PdfColor.fromInt(l.color),
            gradient: l.gradientEnabled ? (l.gradientRadial ? pw.RadialGradient(colors: [PdfColor.fromInt(l.color), PdfColor.fromInt(l.gradientColor)]) : pw.LinearGradient(begin: l.gradientVertical ? pw.Alignment.topCenter : pw.Alignment.centerLeft, end: l.gradientVertical ? pw.Alignment.bottomCenter : pw.Alignment.centerRight, colors: [PdfColor.fromInt(l.color), PdfColor.fromInt(l.gradientColor)])) : null,
            shape: pw.BoxShape.circle,
            boxShadow: l.shadowBlur > 0 ? [pw.BoxShadow(color: PdfColor.fromInt(l.shadowColor), blurRadius: l.shadowBlur * sx, offset: PdfPoint(l.shadowOffsetX * sx, l.shadowOffsetY * sy))] : null,
            border: null,
          ),
          child: l.borderWidth > 0
              ? pw.SvgImage(svg: _editorBoxStrokeSvg('circle', l.width * sx, l.height * sy, 0, l.borderColor, l.borderWidth * sx, l.strokeAlignment))
              : null,
        );
      } else if (l.type == 'line') {
        child = pw.Container(
          width: l.width * sx,
          height: math.max(1.0, l.height * sy),
          color: PdfColor.fromInt(l.color),
        );
      } else if (l.type == 'freehand' || l.type == 'bezier') {
        child = pw.SizedBox(width: l.width * sx, height: l.height * sy, child: pw.SvgImage(svg: _editorShapeSvg(l.type, l.color, l.color, l.borderWidth * sx, l.customNodes, l.strokeSmoothing, l.customInHandles, l.customOutHandles, l.closedPath, l.strokeDash, l.strokeCap, l.strokeJoin, l.gradientColor, l.gradientEnabled, l.gradientVertical, l.gradientRadial, l.fillOpacity, l.strokeAlignment, l.shadowBlur * 100 / math.max(1.0, math.max(l.width, l.height)), l.shadowOffsetX * 100 / math.max(1.0, l.width), l.shadowOffsetY * 100 / math.max(1.0, l.height), l.shadowColor)));
      } else if (l.type == 'polygon' || l.type == 'star') {
        child = pw.SizedBox(width: l.width * sx, height: l.height * sy, child: pw.SvgImage(svg: _editorShapeSvg(l.type, l.color, l.borderColor, l.borderWidth * sx, l.customNodes, 0.0, null, null, false, l.strokeDash, l.strokeCap, l.strokeJoin, l.gradientColor, l.gradientEnabled, l.gradientVertical, l.gradientRadial, l.fillOpacity, l.strokeAlignment, l.shadowBlur * 100 / math.max(1.0, math.max(l.width, l.height)), l.shadowOffsetX * 100 / math.max(1.0, l.width), l.shadowOffsetY * 100 / math.max(1.0, l.height), l.shadowColor)));
      } else if (l.type == 'image') {
        final img = _loadLayerImg(l);
        if (img == null) {
          child = pw.SizedBox();
        } else {
          pw.Widget imageWidget = pw.SizedBox(
            width: l.width * sx,
            height: l.height * sy,
            child: pw.Image(img, fit: l.imageFit == 'cover' ? pw.BoxFit.cover : (l.imageFit == 'fill' ? pw.BoxFit.fill : pw.BoxFit.contain), alignment: pw.Alignment((l.imageCropX - 0.5) * 2, (l.imageCropY - 0.5) * 2)),
          );
          if (l.imageMask == 'circle') {
            imageWidget = pw.ClipOval(child: imageWidget);
          } else if (l.imageMask == 'rounded') {
            imageWidget = pw.ClipRRect(horizontalRadius: l.borderRadius * sx, verticalRadius: l.borderRadius * sy, child: imageWidget);
          }
          child = imageWidget;
        }
      } else {
        child = pw.SizedBox();
      }

      if (l.opacity < 0.99) {
        child = pw.Opacity(opacity: l.opacity, child: child);
      }
      if (l.rotation.abs() > 0.01) {
        child = pw.Transform.rotate(angle: l.rotation * math.pi / 180.0, child: child);
      }
      out.add(pw.Positioned(left: l.x * sx, top: l.y * sy, child: child));
    }
    return out;
  }

  static pw.Widget buildPdfCard(Student s, CardDesign d, {bool isBack = false, bool isProof = false}) {
    final tpl = TemplateCatalog.getTemplate(d.templateIndex, d.isHorizontal);
    final primary = PdfColor.fromInt(d.primaryColor);
    final accent = PdfColor.fromInt(d.accentColor);
    final orgTxt = PdfColor.fromInt(d.orgTextColor);
    final detTxt = PdfColor.fromInt(d.detailsTextColor);
    final double w = (d.isHorizontal ? d.cardHeightMm : d.cardWidthMm) * PdfPageFormat.mm;
    final double h = (d.isHorizontal ? d.cardWidthMm : d.cardHeightMm) * PdfPageFormat.mm;
    final pw.Font? customPdfFont = AppFonts.getPdfFontForPath(d.customFontPath);
    final signImg = _loadImg(d.signPath);

    pw.Widget signBlock() {
      if (!d.showPrincipalSign) return pw.SizedBox();
      return pw.Column(
        mainAxisSize: pw.MainAxisSize.min,
        children: [
          if (d.showSignBox)
            pw.Container(
              width: 50,
              height: 18,
              padding: const pw.EdgeInsets.all(1.5),
              decoration: pw.BoxDecoration(
                color: PdfColors.white,
                border: pw.Border.all(color: primary, width: 0.6),
                borderRadius: pw.BorderRadius.circular(2.5),
              ),
              alignment: pw.Alignment.center,
              child: signImg != null
                  ? pw.Image(signImg, fit: pw.BoxFit.contain)
                  : pw.SizedBox(),
            )
          else if (signImg != null)
            pw.SizedBox(
              width: 46,
              height: 17,
              child: pw.Image(signImg, fit: pw.BoxFit.contain),
            )
          else
            pw.Container(
              width: 44,
              height: 12,
              decoration: const pw.BoxDecoration(
                border: pw.Border(
                  bottom: pw.BorderSide(color: PdfColors.grey700, width: 0.6),
                ),
              ),
            ),
          pw.SizedBox(height: 1.5),
          pw.Text(
            d.signLabel,
            style: pw.TextStyle(
                fontSize: 5.5, fontWeight: pw.FontWeight.bold, color: primary),
          ),
        ],
      );
    }

    if (isBack) {
      final backLogoImg = _loadImg(d.backLogoPath) ?? _loadImg(d.logoPath);
      final String backTxt = s.customBackText.trim().isNotEmpty
          ? s.customBackText.trim()
          : d.backRules;
      final double backFont = d.isHorizontal
          ? (backTxt.length > 160 ? 5.0 : (backTxt.length > 100 ? 5.6 : 6.2))
          : (backTxt.length > 220 ? 5.2 : (backTxt.length > 140 ? 5.8 : 6.4));

      return pw.Container(
        width: w,
        height: h,
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: primary, width: 0.6),
        ),
        child: pw.Stack(
          children: [
            pw.Positioned.fill(
              child: pw.CustomPaint(
                size: PdfPoint(w, h),
                painter: (canvas, size) => _paintPdfRichArt(
                  canvas,
                  size,
                  style: tpl.style,
                  primaryHex: d.primaryColor,
                  secondaryHex: tpl.secondary.value,
                  accentHex: d.accentColor,
                  bgTintHex: tpl.bgTint.value,
                  isHorizontal: d.isHorizontal,
                  isBack: true,
                ),
              ),
            ),
            if (d.showBackLogo && d.showCenterLogoWatermark && backLogoImg != null)
              pw.Positioned.fill(
                child: pw.Center(
                  child: pw.Padding(
                    padding: pw.EdgeInsets.only(
                      top: d.centerLogoOffsetY > 0 ? d.centerLogoOffsetY * 0.7 : 0,
                      bottom: d.centerLogoOffsetY < 0 ? (-d.centerLogoOffsetY) * 0.7 : 0,
                    ),
                    child: pw.Opacity(
                      opacity: d.centerLogoOpacity.clamp(0.05, 1.0).toDouble(),
                      child: pw.Image(
                        backLogoImg,
                        width: (d.isHorizontal ? 76 : 72) * d.centerLogoScale,
                        height: (d.isHorizontal ? 76 : 72) * d.centerLogoScale,
                        fit: pw.BoxFit.contain,
                      ),
                    ),
                  ),
                ),
              ),
            pw.Column(
              children: [
                pw.Container(
                  width: double.infinity,
                  height: (d.isHorizontal ? h * 0.23 : h * 0.19),
                  alignment: pw.Alignment.center,
                  padding: const pw.EdgeInsets.fromLTRB(6, 0, 6, 4),
                  child: pw.Text(
                    'RULES & INSTRUCTIONS',
                    textAlign: pw.TextAlign.center,
                    style: pw.TextStyle(
                        color: orgTxt,
                        fontSize: d.isHorizontal ? 7.8 : 8.2,
                        fontWeight: pw.FontWeight.bold),
                  ),
                ),
                pw.Expanded(
                  child: pw.Padding(
                    padding: pw.EdgeInsets.fromLTRB(
                        7, d.isHorizontal ? 14 : 20, 7, 3),
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Expanded(
                          child: pw.Text(
                            backTxt,
                            style: pw.TextStyle(
                                fontSize: backFont,
                                color: detTxt,
                                lineSpacing: 1.4),
                          ),
                        ),
                        pw.SizedBox(height: 3),
                        if (d.emergencyPhone.trim().isNotEmpty)
                          pw.Container(
                            width: double.infinity,
                            padding: const pw.EdgeInsets.symmetric(
                                horizontal: 4, vertical: 3),
                            decoration: pw.BoxDecoration(
                              color: PdfColors.red50,
                              border: pw.Border.all(
                                  color: PdfColors.red300, width: 0.6),
                              borderRadius: pw.BorderRadius.circular(3),
                            ),
                            child: pw.Text(
                              'Emergency Contact: ${d.emergencyPhone}',
                              textAlign: pw.TextAlign.center,
                              style: pw.TextStyle(
                                  fontSize: 6.2,
                                  fontWeight: pw.FontWeight.bold,
                                  color: PdfColors.red900),
                            ),
                          ),
                        pw.SizedBox(height: 3),
                        pw.Row(
                          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                          crossAxisAlignment: pw.CrossAxisAlignment.end,
                          children: [
                            pw.Text(d.sessionText,
                                style: pw.TextStyle(
                                    fontSize: 6.0,
                                    fontWeight: pw.FontWeight.bold,
                                    color: detTxt)),
                            signBlock(),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                pw.Container(
                  width: double.infinity,
                  height: (d.isHorizontal ? h * 0.135 : h * 0.105),
                  alignment: pw.Alignment.center,
                  padding: const pw.EdgeInsets.symmetric(horizontal: 6),
                  child: pw.Text(
                    d.orgAddress,
                    textAlign: pw.TextAlign.center,
                    maxLines: 2,
                    style: pw.TextStyle(color: orgTxt, fontSize: 4.8),
                  ),
                ),
              ],
            ),
            ..._buildPdfLayers(d, s, true, w, h, customPdfFont),
            if (isProof)
              pw.Positioned.fill(
                child: pw.Center(
                  child: pw.Transform.rotate(
                    angle: -0.55,
                    child: pw.Opacity(
                      opacity: 0.28,
                      child: pw.Container(
                        padding: const pw.EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: pw.BoxDecoration(
                          border:
                              pw.Border.all(color: PdfColors.red, width: 1.5),
                        ),
                        child: pw.Text(
                          'SAMPLE PROOF',
                          style: pw.TextStyle(
                            color: PdfColors.red,
                            fontSize: 13,
                            fontWeight: pw.FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    final logoImg = _loadImg(d.logoPath);
    final photoImg = _loadImg(s.photoPath);
    final overlayImg = d.applyOverlay ? _loadImg(d.corelDrawOverlayPath) : null;
    final double headH = (d.isHorizontal ? h * 0.25 : h * 0.21) * d.customHeaderHeight;
    final double footH = (d.isHorizontal ? h * 0.135 : h * 0.105) * d.customFooterHeight;

    pw.Widget photoBox(double pwW, double pwH) {
      final isCircle = d.photoShape == 'circle';
      final effW = isCircle ? (pwW < pwH ? pwW : pwH) : pwW;
      final effH = isCircle ? effW : pwH;
      final radius =
          isCircle ? effW / 2 : (d.photoShape == 'rounded' ? 5.5 : 1.0);
      return pw.Container(
        width: effW,
        height: effH,
        padding: const pw.EdgeInsets.all(1.2),
        decoration: pw.BoxDecoration(
          color: PdfColors.white,
          border: pw.Border.all(color: PdfColor.fromInt(d.photoBorderColor), width: d.customPhotoBorderWidth),
          borderRadius: pw.BorderRadius.circular(radius),
        ),
        child: photoImg != null
            ? pw.ClipRRect(
                horizontalRadius: radius > 1 ? radius - 1 : 0.5,
                verticalRadius: radius > 1 ? radius - 1 : 0.5,
                child: pw.Image(photoImg, fit: pw.BoxFit.cover),
              )
            : pw.Container(
                color: PdfColors.grey200,
                alignment: pw.Alignment.center,
                child: pw.Text('PHOTO',
                    style: pw.TextStyle(fontSize: 6, color: PdfColors.grey600)),
              ),
      );
    }

    pw.Widget infoRow(String label, String val, {int maxLines = 1}) {
      if (val.trim().isEmpty) return pw.SizedBox();
      return pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 0.65),
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.SizedBox(
              width: d.isHorizontal ? 36 : 33,
              child: pw.Text(
                label,
                style: pw.TextStyle(
                    fontSize: d.detailsFontSize - 1.0,
                    fontWeight: pw.FontWeight.bold,
                    color: primary),
              ),
            ),
            pw.Text(': ',
                style: pw.TextStyle(
                    fontSize: d.detailsFontSize - 1.0, color: detTxt)),
            pw.Expanded(
              child: pw.Text(
                val,
                maxLines: maxLines,
                style: pw.TextStyle(
                    fontSize: maxLines > 1
                        ? (d.detailsFontSize - 1.3)
                        : (d.detailsFontSize - 1.0),
                    lineSpacing: maxLines > 1 ? 1.1 : 1.0,
                    color: detTxt),
              ),
            ),
          ],
        ),
      );
    }

    final double pdfOrgFont = d.orgName.length > 26
        ? (d.orgFontSize - 1.8).clamp(6.2, 11.0).toDouble()
        : (d.orgFontSize - 0.8).clamp(6.8, 12.0).toDouble();

    final bool pdfLogoCircle = d.logoShape == 'circle';
    final double pdfLogoRad =
        pdfLogoCircle ? 15.0 : (d.logoShape == 'rounded' ? 4.5 : 0.8);
    final headerOverlay = pw.Container(
      width: double.infinity,
      height: headH,
      padding: pw.EdgeInsets.fromLTRB(4 + d.logoLeftPadding * 0.6, 3, 6, 3),
      alignment: pw.Alignment.center,
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          if (logoImg != null)
            pw.Container(
              width: d.isHorizontal ? 26 : 24,
              height: d.isHorizontal ? 26 : 24,
              margin: const pw.EdgeInsets.only(right: 5),
              padding: const pw.EdgeInsets.all(1.0),
              decoration: pw.BoxDecoration(
                color: PdfColors.white,
                shape: pdfLogoCircle ? pw.BoxShape.circle : pw.BoxShape.rectangle,
                borderRadius: pdfLogoCircle ? null : pw.BorderRadius.circular(pdfLogoRad),
                border: pw.Border.all(color: accent, width: 0.8),
              ),
              child: pdfLogoCircle
                  ? pw.ClipOval(child: pw.Image(logoImg, fit: pw.BoxFit.cover))
                  : pw.ClipRRect(
                      horizontalRadius: pdfLogoRad,
                      verticalRadius: pdfLogoRad,
                      child: pw.Image(logoImg, fit: pw.BoxFit.cover),
                    ),
            ),
          pw.Expanded(
            child: pw.Column(
              mainAxisAlignment: pw.MainAxisAlignment.center,
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Text(
                  d.orgName.toUpperCase(),
                  textAlign: pw.TextAlign.center,
                  maxLines: 2,
                  style: pw.TextStyle(
                      color: orgTxt,
                      fontSize: pdfOrgFont,
                      letterSpacing: (d.orgStretchX - 1.0) * 3.2,
                      fontWeight: pw.FontWeight.bold),
                ),
                if (logoImg != null && d.centerLogoUnderName)
                  pw.Container(
                    width: d.isHorizontal ? 22 : 19,
                    height: d.isHorizontal ? 22 : 19,
                    margin: const pw.EdgeInsets.only(top: 1, bottom: 1),
                    child: pw.Image(logoImg, fit: pw.BoxFit.contain),
                  ),
                if (d.tagline.isNotEmpty)
                  pw.Text(
                    d.tagline,
                    textAlign: pw.TextAlign.center,
                    maxLines: 2,
                    style: pw.TextStyle(
                        color: PdfColor.fromInt(d.taglineTextColor),
                        lineSpacing: 1.1,
                        letterSpacing: (d.taglineStretchX - 1.0) * 2.4,
                        fontSize: d.tagline.length > 36
                            ? (d.taglineFontSize - 1.1).clamp(4.2, 7.5).toDouble()
                            : (d.taglineFontSize - 0.5).clamp(4.5, 8.5).toDouble()),
                  ),
              ],
            ),
          ),
        ],
      ),
    );

    return pw.Container(
      width: w,
      height: h,
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: primary, width: 0.6),
      ),
      child: pw.Stack(
        children: [
          if (overlayImg != null)
            pw.Positioned.fill(child: pw.Image(overlayImg, fit: pw.BoxFit.fill))
          else
            pw.Positioned.fill(
              child: pw.CustomPaint(
                size: PdfPoint(w, h),
                painter: (canvas, size) => _paintPdfRichArt(
                  canvas,
                  size,
                  style: tpl.style,
                  primaryHex: d.primaryColor,
                  secondaryHex: tpl.secondary.value,
                  accentHex: d.accentColor,
                  bgTintHex: tpl.bgTint.value,
                  isHorizontal: d.isHorizontal,
                ),
              ),
            ),
          pw.Column(
            children: [
              if (overlayImg == null)
                headerOverlay
              else
                pw.SizedBox(height: headH),
              pw.Expanded(
                child: pw.Padding(
                  padding: pw.EdgeInsets.fromLTRB(
                    tpl.style == 'ribbon_flow' ? 14 : 8,
                    2 + d.detailsYOffset * 0.3,
                    8,
                    8,
                  ),
                  child: d.isHorizontal
                      ? pw.Row(
                          crossAxisAlignment: pw.CrossAxisAlignment.center,
                          children: [
                            pw.Column(
                              mainAxisAlignment: pw.MainAxisAlignment.center,
                              children: [
                                photoBox(42 * d.overlayPhotoScale * d.customPhotoWidthScale, 52 * d.overlayPhotoScale * d.customPhotoHeightScale),
                                pw.SizedBox(height: 1.5),
                                pw.Container(
                                  padding: const pw.EdgeInsets.symmetric(
                                      horizontal: 5, vertical: 1),
                                  decoration: pw.BoxDecoration(
                                    color: primary,
                                    borderRadius: pw.BorderRadius.circular(3),
                                  ),
                                  child: pw.Text(
                                    '${CardLabels.idLabel(d.category)}: ${s.rollNo}',
                                    style: pw.TextStyle(
                                        fontSize: 5.4,
                                        fontWeight: pw.FontWeight.bold,
                                        color: PdfColors.white),
                                  ),
                                ),
                              ],
                            ),
                            pw.SizedBox(width: d.applyOverlay ? (5 + d.overlayPhotoTextGap * 0.5) : 5),
                            pw.Expanded(
                              child: pw.Padding(
                                padding: pw.EdgeInsets.only(
                                  left: d.applyOverlay ? d.overlayTextOffsetX.clamp(0, 40) * 0.6 : 0,
                                  top: d.applyOverlay ? d.overlayTextOffsetY.clamp(0, 40) * 0.6 : 0,
                                ),
                                child: pw.Column(
                                crossAxisAlignment: pw.CrossAxisAlignment.start,
                                mainAxisAlignment: pw.MainAxisAlignment.center,
                                children: [
                                  if (d.showName)
                                    pw.Text(s.name.toUpperCase(),
                                        maxLines: 1,
                                        style: pw.TextStyle(
                                            fontSize: d.detailsFontSize + 0.8,
                                            fontWeight: pw.FontWeight.bold,
                                            color: primary)),
                                  if (d.showClass && s.className.isNotEmpty)
                                    pw.Container(
                                      margin: const pw.EdgeInsets.only(
                                          top: 1, bottom: 1.5),
                                      padding: const pw.EdgeInsets.symmetric(
                                          horizontal: 5, vertical: 0.8),
                                      decoration: pw.BoxDecoration(
                                          color: accent,
                                          borderRadius:
                                              pw.BorderRadius.circular(3)),
                                      child: pw.Text(s.className,
                                          style: pw.TextStyle(
                                              fontSize: 5.5,
                                              fontWeight: pw.FontWeight.bold,
                                              color: PdfColors.white)),
                                    ),
                                  if (d.showFather) infoRow(CardLabels.fatherLabel(d.category), s.fatherName),
                                  if (d.showDob) infoRow(CardLabels.dobLabel(d.category), s.dob),
                                  if (d.showMobile) infoRow('Mobile', s.mobile),
                                  if (d.showBloodGroup) infoRow('Blood', s.bloodGroup),
                                  if (d.showAddress) infoRow('Address', s.address, maxLines: 2),
                                  if (d.showPinCode) infoRow('PIN', s.pinCode),
                                  if (d.showCustomField1) infoRow(d.customField1Label, s.customField1),
                                  if (d.showCustomField2) infoRow(d.customField2Label, s.customField2),
                                ],
                              ),
                              ),
                            ),
                            pw.SizedBox(width: 4),
                            pw.Column(
                              mainAxisAlignment:
                                  pw.MainAxisAlignment.spaceBetween,
                              crossAxisAlignment: pw.CrossAxisAlignment.end,
                              children: [
                                if (d.showQr)
                                  pw.Container(
                                    padding: const pw.EdgeInsets.all(1.5),
                                    color: PdfColors.white,
                                    child: pw.BarcodeWidget(
                                      barcode: pw.Barcode.qrCode(),
                                      data:
                                          '${d.orgName}|${s.rollNo}|${s.name}|${s.mobile}',
                                      width: 24,
                                      height: 24,
                                      drawText: false,
                                    ),
                                  )
                                else if (d.showBarcode)
                                  pw.Container(
                                    padding: const pw.EdgeInsets.all(1.5),
                                    color: PdfColors.white,
                                    child: pw.BarcodeWidget(
                                      barcode: pw.Barcode.code128(),
                                      data: s.rollNo.isEmpty ? s.id : s.rollNo,
                                      width: 44,
                                      height: 15,
                                      drawText: false,
                                    ),
                                  )
                                else
                                  pw.SizedBox(height: 6),
                                signBlock(),
                              ],
                            ),
                          ],
                        )
                      : pw.Column(
                          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                          children: [
                            pw.Column(
                              mainAxisSize: pw.MainAxisSize.min,
                              children: [
                                pw.SizedBox(height: 1),
                                photoBox(42 * d.overlayPhotoScale * d.customPhotoWidthScale, 52 * d.overlayPhotoScale * d.customPhotoHeightScale),
                                pw.SizedBox(height: d.applyOverlay ? (3 + d.overlayPhotoTextGap * 0.55 + d.overlayTextOffsetY.clamp(0, 35) * 0.5) : 2),
                                if (d.showName)
                                  pw.Text(
                                    s.name.toUpperCase(),
                                    textAlign: pw.TextAlign.center,
                                    maxLines: 1,
                                    style: pw.TextStyle(
                                        fontSize: d.detailsFontSize + 0.8,
                                        fontWeight: pw.FontWeight.bold,
                                        color: primary),
                                  ),
                                if (d.showClass || d.showRollNo)
                                  pw.Container(
                                    margin:
                                        const pw.EdgeInsets.only(top: 1, bottom: 2),
                                    padding: const pw.EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 1),
                                    decoration: pw.BoxDecoration(
                                        color: accent,
                                        borderRadius: pw.BorderRadius.circular(8)),
                                    child: pw.Text(
                                      [
                                        if (d.showClass && s.className.isNotEmpty) s.className,
                                        if (d.showRollNo && s.rollNo.isNotEmpty) '${CardLabels.idLabel(d.category)}: ${s.rollNo}',
                                      ].join('  |  '),
                                      style: pw.TextStyle(
                                          fontSize: 5.5,
                                          fontWeight: pw.FontWeight.bold,
                                          color: PdfColors.white),
                                    ),
                                  ),
                                if (d.showFather) infoRow(CardLabels.fatherLabel(d.category), s.fatherName),
                                if (d.showDob) infoRow(CardLabels.dobLabel(d.category), s.dob),
                                if (d.showMobile) infoRow('Mobile', s.mobile),
                                if (d.showBloodGroup) infoRow('Blood Grp', s.bloodGroup),
                                if (d.showAddress) infoRow('Address', s.address, maxLines: 2),
                                if (d.showPinCode) infoRow('PIN Code', s.pinCode),
                                if (d.showCustomField1) infoRow(d.customField1Label, s.customField1),
                                if (d.showCustomField2) infoRow(d.customField2Label, s.customField2),
                              ],
                            ),
                            pw.Row(
                              mainAxisAlignment:
                                  pw.MainAxisAlignment.spaceBetween,
                              crossAxisAlignment: pw.CrossAxisAlignment.end,
                              children: [
                                if (d.showQr)
                                  pw.Container(
                                    padding: const pw.EdgeInsets.all(1.2),
                                    color: PdfColors.white,
                                    child: pw.BarcodeWidget(
                                      barcode: pw.Barcode.qrCode(),
                                      data:
                                          '${d.orgName}|${s.rollNo}|${s.name}|${s.mobile}',
                                      width: 21,
                                      height: 21,
                                      drawText: false,
                                    ),
                                  )
                                else if (d.showBarcode)
                                  pw.Container(
                                    padding: const pw.EdgeInsets.all(1.2),
                                    color: PdfColors.white,
                                    child: pw.BarcodeWidget(
                                      barcode: pw.Barcode.code128(),
                                      data: s.rollNo.isEmpty ? s.id : s.rollNo,
                                      width: 46,
                                      height: 15,
                                      drawText: false,
                                    ),
                                  )
                                else
                                  pw.SizedBox(width: 21),
                                signBlock(),
                              ],
                            ),
                          ],
                        ),
                ),
              ),
              if (overlayImg == null)
                pw.Container(
                  width: double.infinity,
                  height: footH,
                  alignment: pw.Alignment.center,
                  padding: const pw.EdgeInsets.symmetric(
                      horizontal: 6, vertical: 2),
                  child: pw.Column(
                    mainAxisAlignment: pw.MainAxisAlignment.center,
                    children: [
                      if (d.showFooterAddress && d.orgAddress.trim().isNotEmpty)
                        pw.Text(
                          d.orgAddress,
                          textAlign: pw.TextAlign.center,
                          maxLines: 2,
                          style: pw.TextStyle(
                              color: PdfColor.fromInt(d.footerTextColor),
                              fontSize: (d.footerAddressFontSize * 0.78).clamp(3.8, 9.0),
                              letterSpacing: (d.addressStretchX - 1.0) * 2.2),
                        ),
                      if (d.showFooterPhone && d.emergencyPhone.trim().isNotEmpty)
                        pw.Text(
                          'Ph: ${d.emergencyPhone}',
                          textAlign: pw.TextAlign.center,
                          maxLines: 1,
                          style: pw.TextStyle(
                              color: PdfColor.fromInt(d.footerTextColor),
                              fontSize: (d.footerPhoneFontSize * 0.78).clamp(3.8, 9.5),
                              fontWeight: d.footerPhoneBold
                                  ? pw.FontWeight.bold
                                  : pw.FontWeight.normal),
                        ),
                    ],
                  ),
                ),
            ],
          ),
          if (d.showCenterLogoWatermark && logoImg != null)
            pw.Positioned.fill(
              child: pw.Center(
                child: pw.Padding(
                  padding: pw.EdgeInsets.only(
                    top: d.centerLogoOffsetY > 0 ? d.centerLogoOffsetY * 0.7 : 0,
                    bottom: d.centerLogoOffsetY < 0 ? (-d.centerLogoOffsetY) * 0.7 : 0,
                  ),
                  child: pw.Opacity(
                    opacity: d.centerLogoOpacity.clamp(0.05, 1.0).toDouble(),
                    child: pw.Image(
                      logoImg,
                      width: (d.isHorizontal ? 78 : 74) * d.centerLogoScale,
                      height: (d.isHorizontal ? 78 : 74) * d.centerLogoScale,
                      fit: pw.BoxFit.contain,
                    ),
                  ),
                ),
              ),
            ),
          ..._buildPdfLayers(d, s, false, w, h, customPdfFont),
          if (isProof)
            pw.Positioned.fill(
              child: pw.Center(
                child: pw.Transform.rotate(
                  angle: -0.55,
                  child: pw.Opacity(
                    opacity: 0.28,
                    child: pw.Container(
                      padding: const pw.EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: pw.BoxDecoration(
                        border: pw.Border.all(color: PdfColors.red, width: 1.5),
                      ),
                      child: pw.Text(
                        'SAMPLE PROOF',
                        style: pw.TextStyle(
                          color: PdfColors.red,
                          fontSize: 13,
                          fontWeight: pw.FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  static Future<Uint8List> generateSinglePdf(Student s, CardDesign d,
      {bool isBack = false}) async {
    final customFont = AppFonts.getPdfFontForPath(d.customFontPath);
    final pdf = pw.Document(theme: customFont != null ? pw.ThemeData.withFont(base: customFont, bold: customFont) : null);
    final double cardW = (d.isHorizontal ? d.cardHeightMm : d.cardWidthMm) * PdfPageFormat.mm;
    final double cardH = (d.isHorizontal ? d.cardWidthMm : d.cardHeightMm) * PdfPageFormat.mm;
    final format = PdfPageFormat(cardW, cardH);
    pdf.addPage(
      pw.Page(
        pageFormat: format,
        margin: pw.EdgeInsets.zero,
        build: (_) => buildPdfCard(s, d, isBack: isBack),
      ),
    );
    return pdf.save();
  }

  static Future<Uint8List> generateA4ProofPdf(
    List<Student> students,
    CardDesign d, {
    int perPage = 10,
    bool includeBack = false,
    bool isProof = false,
  }) async {
    final customFont = AppFonts.getPdfFontForPath(d.customFontPath);
    final pdf = pw.Document(theme: customFont != null ? pw.ThemeData.withFont(base: customFont, bold: customFont) : null);
    final is10Up = perPage == 10;
    final cols = is10Up ? 2 : 3;
    final rows = is10Up ? 5 : 3;
    final int pageCount =
        (students.length / perPage).ceil().clamp(1, 999).toInt();

    for (final page in buildDuplexSheetPageSequence(
      List<int>.generate(pageCount, (index) => index),
      includeBack: includeBack,
    )) {
      final chunk = students.skip(page.sheetIndex * perPage).take(perPage).toList();
      pdf.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: is10Up
              ? const pw.EdgeInsets.symmetric(
                  horizontal: 9 * PdfPageFormat.mm,
                  vertical: 5 * PdfPageFormat.mm,
                )
              : const pw.EdgeInsets.all(8 * PdfPageFormat.mm),
          build: (_) => _buildGridSheet(chunk, d, cols, rows,
              isBack: page.isBack, rotateFor10Up: is10Up && !d.isHorizontal, isProof: isProof),
        ),
      );
    }
    return pdf.save();
  }


  static Set<int> _parsePageRange(String rangeStr, int maxPages) {
    final cleaned = rangeStr.trim().toLowerCase();
    if (cleaned.isEmpty || cleaned == 'all') {
      return Set<int>.from(List.generate(maxPages, (i) => i + 1));
    }
    final Set<int> pages = {};
    for (final part in cleaned.split(',')) {
      final p = part.trim();
      if (p.contains('-')) {
        final bounds = p.split('-');
        final a = int.tryParse(bounds.first.trim()) ?? 1;
        final b = int.tryParse(bounds.last.trim()) ?? maxPages;
        for (int i = math.min(a, b); i <= math.max(a, b); i++) {
          if (i >= 1 && i <= maxPages) pages.add(i);
        }
      } else {
        final n = int.tryParse(p);
        if (n != null && n >= 1 && n <= maxPages) pages.add(n);
      }
    }
    return pages.isEmpty
        ? Set<int>.from(List.generate(maxPages, (i) => i + 1))
        : pages;
  }

  static Future<Uint8List> generateCustomSheetPdf(
    List<Student> students,
    CardDesign d, {
    required String sheetType,
    bool includeBack = false,
    bool showCropMarks = true,
    bool showSafeAreaGuide = false,
    double safeAreaGuideMm = 5.0,
    double bleedMm = 2.0,
    double marginMm = 5.0,
    bool landscapePage = false,
    double customPageWmm = 210.0,
    double customPageHmm = 297.0,
    String pageRange = 'ALL',
  }) async {
    final customFont = AppFonts.getPdfFontForPath(d.customFontPath);
    final pdf = pw.Document(theme: customFont != null ? pw.ThemeData.withFont(base: customFont, bold: customFont) : null);
    PdfPageFormat format;
    int cols;
    int rows;
    bool rotateCard = false;
    pw.EdgeInsets pageMargin = pw.EdgeInsets.all(marginMm * PdfPageFormat.mm);

    if (sheetType == 'SRA3_12x18_25UP') {
      format = const PdfPageFormat(
          304.8 * PdfPageFormat.mm, 457.2 * PdfPageFormat.mm);
      cols = 5;
      rows = 5;
      rotateCard = d.isHorizontal;
      pageMargin = pw.EdgeInsets.symmetric(
          horizontal: math.min(marginMm, 5.0) * PdfPageFormat.mm,
          vertical: math.min(marginMm, 3.0) * PdfPageFormat.mm);
    } else if (sheetType == 'SRA3_12x18') {
      format = const PdfPageFormat(
          304.8 * PdfPageFormat.mm, 457.2 * PdfPageFormat.mm);
      cols = 3;
      rows = 7;
      rotateCard = !d.isHorizontal;
    } else if (sheetType == 'A4_10UP') {
      format = PdfPageFormat.a4;
      cols = 2;
      rows = 5;
      rotateCard = !d.isHorizontal;
    } else if (sheetType == 'A4_9UP') {
      format = PdfPageFormat.a4;
      cols = 3;
      rows = 3;
      rotateCard = d.isHorizontal;
    } else if (sheetType == 'LEGAL_10UP') {
      format = PdfPageFormat.legal;
      cols = 2;
      rows = 5;
      rotateCard = !d.isHorizontal;
    } else if (sheetType == 'LETTER_10UP') {
      format = PdfPageFormat.letter;
      cols = 2;
      rows = 5;
      rotateCard = !d.isHorizontal;
    } else if (sheetType == 'A3') {
      format = PdfPageFormat.a3;
      cols = 3;
      rows = 6;
      rotateCard = !d.isHorizontal;
    } else if (sheetType == 'CUSTOM') {
      final pwW = (landscapePage ? math.max(customPageWmm, customPageHmm) : customPageWmm)
          .clamp(100.0, 600.0);
      final pwH = (landscapePage ? math.min(customPageWmm, customPageHmm) : customPageHmm)
          .clamp(100.0, 600.0);
      format = PdfPageFormat(pwW * PdfPageFormat.mm, pwH * PdfPageFormat.mm);
      final cW = (d.isHorizontal ? d.cardHeightMm : d.cardWidthMm) + bleedMm * 2;
      final cH = (d.isHorizontal ? d.cardWidthMm : d.cardHeightMm) + bleedMm * 2;
      cols = math.max(1, ((pwW - marginMm * 2) / cW).floor());
      rows = math.max(1, ((pwH - marginMm * 2) / cH).floor());
      rotateCard = false;
    } else {
      format = const PdfPageFormat(
          130.0 * PdfPageFormat.mm, 250.0 * PdfPageFormat.mm);
      cols = 1;
      rows = 2;
      rotateCard = !d.isHorizontal;
    }

    if (landscapePage && sheetType != 'CUSTOM' && format.width < format.height) {
      format = PdfPageFormat(format.height, format.width);
      final tmp = cols;
      cols = rows;
      rows = tmp;
    }

    final int perPage = math.max(1, cols * rows);
    final int pageCount =
        (students.length / perPage).ceil().clamp(1, 999).toInt();
    final selectedPages = _parsePageRange(pageRange, pageCount);
    final double padPt = bleedMm * PdfPageFormat.mm;

    pw.Widget buildPageGrid(List<Student> chunk, bool isBack) {
      final double cardWmm = d.isHorizontal ? d.cardHeightMm : d.cardWidthMm;
      final double cardHmm = d.isHorizontal ? d.cardWidthMm : d.cardHeightMm;
      final double slotW =
          (rotateCard ? cardHmm : cardWmm) * PdfPageFormat.mm + padPt * 2;
      final double slotH =
          (rotateCard ? cardWmm : cardHmm) * PdfPageFormat.mm + padPt * 2;

      final safeInset = safeAreaGuideMm.clamp(0.0, 30.0) * PdfPageFormat.mm;
      return pw.Stack(
        children: [
          pw.Column(
            mainAxisAlignment: pw.MainAxisAlignment.spaceEvenly,
            children: List.generate(rows, (r) {
              return pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceEvenly,
                children: List.generate(cols, (c) {
                  final idx = duplexSheetCardIndex(r, c, cols, isBack: isBack);
                  if (idx >= chunk.length) {
                    return pw.SizedBox(width: slotW, height: slotH);
                  }
                  pw.Widget card = buildPdfCard(chunk[idx], d, isBack: isBack);
                  if (rotateCard) {
                    card = pw.Transform.rotateBox(angle: 1.5707963, child: card);
                  }
                  return pw.Container(
                    padding: pw.EdgeInsets.all(padPt),
                    decoration: showCropMarks
                        ? pw.BoxDecoration(
                            border: pw.Border.all(
                                color: PdfColors.grey600,
                                width: 0.4,
                                style: pw.BorderStyle.dashed),
                          )
                        : null,
                    child: card,
                  );
                }),
              );
            }),
          ),
          if (showSafeAreaGuide && safeInset > 0)
            pw.Positioned(
              left: safeInset,
              top: safeInset,
              right: safeInset,
              bottom: safeInset,
              child: pw.Container(
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(
                    color: PdfColors.blueGrey,
                    width: 0.5,
                    style: pw.BorderStyle.dashed,
                  ),
                ),
              ),
            ),
        ],
      );
    }

    final selectedSheetIndices = List<int>.generate(pageCount, (index) => index)
        .where((index) => selectedPages.contains(index + 1))
        .toList();
    for (final page in buildDuplexSheetPageSequence(
      selectedSheetIndices,
      includeBack: includeBack,
    )) {
      final chunk = students.skip(page.sheetIndex * perPage).take(perPage).toList();
      pdf.addPage(
        pw.Page(
          pageFormat: format,
          margin: pageMargin,
          build: (_) => buildPageGrid(chunk, page.isBack),
        ),
      );
    }
    return pdf.save();
  }

  static pw.Widget _buildGridSheet(
    List<Student> chunk,
    CardDesign d,
    int cols,
    int rows, {
    required bool isBack,
    required bool rotateFor10Up,
    bool isProof = false,
  }) {
    final bool slotWide = d.isHorizontal || rotateFor10Up;
    final double slotW = (slotWide ? 86.0 : 54.0) * PdfPageFormat.mm + 3;
    final double slotH = (slotWide ? 54.0 : 86.0) * PdfPageFormat.mm + 3;

    return pw.Column(
      mainAxisAlignment: pw.MainAxisAlignment.spaceEvenly,
      children: List.generate(rows, (r) {
        return pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceEvenly,
          children: List.generate(cols, (c) {
            final idx = duplexSheetCardIndex(r, c, cols, isBack: isBack);
            if (idx >= chunk.length) {
              return pw.SizedBox(width: slotW, height: slotH);
            }
            pw.Widget card = buildPdfCard(chunk[idx], d, isBack: isBack, isProof: isProof);
            if (isBack && (d.backShiftXMm != 0 || d.backShiftYMm != 0)) {
              card = pw.Padding(padding: pw.EdgeInsets.only(left: d.backShiftXMm.clamp(0, 5) * PdfPageFormat.mm, right: (-d.backShiftXMm).clamp(0, 5) * PdfPageFormat.mm, top: d.backShiftYMm.clamp(0, 5) * PdfPageFormat.mm, bottom: (-d.backShiftYMm).clamp(0, 5) * PdfPageFormat.mm), child: card);
            }
            if (rotateFor10Up) {
              card = pw.Transform.rotateBox(angle: 1.5707963, child: card);
            }
            return pw.Container(
              padding: const pw.EdgeInsets.all(1.5),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(
                    color: PdfColors.grey400,
                    width: 0.3,
                    style: pw.BorderStyle.dashed),
              ),
              child: card,
            );
          }),
        );
      }),
    );
  }
}

// ============================================================================
// AUTO-FITTING CR80 LIVE CARD PREVIEW
// ZERO WHITE BORDER LINE, ZERO ADDRESS CUT, CRISP LOGO & BOLD PRINCIPAL SIGN!
// ============================================================================

String resolveCardLayerPlaceholders(String template, Student student, CardDesign design) {
  final values = <String, String>{
    'student.id': student.id, 'student.name': student.name,
    'student.rollNo': student.rollNo, 'student.roll': student.rollNo,
    'student.className': student.className, 'student.class': student.className,
    'student.fatherName': student.fatherName, 'student.dob': student.dob,
    'student.mobile': student.mobile, 'student.phone': student.mobile,
    'student.bloodGroup': student.bloodGroup, 'student.address': student.address,
    'student.pinCode': student.pinCode, 'student.customBackText': student.customBackText,
    'student.customField1': student.customField1, 'student.customField2': student.customField2,
    'school.name': design.orgName, 'school.tagline': design.tagline,
    'school.address': design.orgAddress, 'school.phone': design.emergencyPhone,
    'school.session': design.sessionText, 'school.backRules': design.backRules,
    'school.signLabel': design.signLabel,
    'school.customField1Label': design.customField1Label,
    'school.customField2Label': design.customField2Label,
  };
  return template.replaceAllMapped(
    RegExp(r'\{\{([a-zA-Z0-9_.]+)\}\}'),
    (match) => values[match.group(1)] ?? match.group(0)!,
  );
}

class LiveIdCardView extends StatelessWidget {
  final Student student;
  final CardDesign design;
  final bool showBack;
  final String? selectedLayerId;
  final Set<String>? selectedLayerIds;
  final void Function(String id)? onSelectLayer;
  final void Function(String id, double dx, double dy)? onDragLayer;
  final void Function(String id, double dx, double dy)? onResizeLayer;
  final void Function(String id, int nodeIndex, double dx, double dy)? onNodeDrag;
  final void Function(String id, int nodeIndex, bool incoming, double dx, double dy)? onTangentDrag;
  final void Function(String id)? onNodeEditStart;

  const LiveIdCardView({
    super.key,
    required this.student,
    required this.design,
    this.showBack = false,
    this.selectedLayerId,
    this.selectedLayerIds,
    this.onSelectLayer,
    this.onDragLayer,
    this.onResizeLayer,
    this.onNodeDrag,
    this.onTangentDrag,
    this.onNodeEditStart,
  });

  File? _validFile(String? path) {
    if (path == null || path.isEmpty) return null;
    final f = File(path);
    return f.existsSync() ? f : null;
  }

  @override
  Widget build(BuildContext context) {
    final double baseW = design.isHorizontal ? 344.0 : 216.0;
    final double baseH = design.isHorizontal ? 216.0 : 344.0;

    return MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
      child: AspectRatio(
        aspectRatio: baseW / baseH,
        child: FittedBox(
          fit: BoxFit.contain,
          child: SizedBox(
            width: baseW,
            height: baseH,
            child: _buildCardCanvas(baseW, baseH),
          ),
        ),
      ),
    );
  }


  List<Widget> _buildLiveLayers(bool isBack) {
    final List<Widget> out = [];
    for (final l in design.layers.where((e) => e.isBack == isBack && e.visible)) {
      final bool isSel = selectedLayerIds?.contains(l.id) ?? selectedLayerId == l.id;
      Widget child;
      if (l.type == 'text') {
        final textAlignment = l.textAlign == 'center'
            ? Alignment.center
            : (l.textAlign == 'right' ? Alignment.centerRight : Alignment.centerLeft);
        final textWidget = Text(
          resolveCardLayerPlaceholders(l.text, student, design),
          textAlign: l.textAlign == 'center'
              ? TextAlign.center
              : (l.textAlign == 'right' ? TextAlign.right : TextAlign.left),
          style: AppFonts.style(
            l.fontFamily.isNotEmpty ? l.fontFamily : design.fontFamily,
            TextStyle(
              fontSize: l.fontSize,
              fontWeight: l.bold ? FontWeight.bold : FontWeight.normal,
              fontStyle: l.italic ? FontStyle.italic : FontStyle.normal,
              decoration: l.underline ? TextDecoration.underline : TextDecoration.none,
              letterSpacing: l.letterSpacing,
              height: l.lineSpacing,
              color: Color(l.color),
            ),
            customFontPath: design.customFontPath,
          ),
        );
        child = SizedBox(
          width: l.width,
          height: l.height,
          child: Align(
            alignment: textAlignment,
            child: l.textAutoFit
                ? FittedBox(fit: BoxFit.scaleDown, alignment: textAlignment, child: textWidget)
                : textWidget,
          ),
        );
      } else if (l.type == 'rect') {
        child = Container(
          width: l.width,
          height: l.height,
          decoration: BoxDecoration(
            color: l.gradientEnabled ? null : Color(l.color).withOpacity(l.fillOpacity),
            gradient: l.gradientEnabled ? (l.gradientRadial ? RadialGradient(colors: [Color(l.color).withOpacity(l.fillOpacity), Color(l.gradientColor).withOpacity(l.fillOpacity)]) : LinearGradient(begin: l.gradientVertical ? Alignment.topCenter : Alignment.centerLeft, end: l.gradientVertical ? Alignment.bottomCenter : Alignment.centerRight, colors: [Color(l.color).withOpacity(l.fillOpacity), Color(l.gradientColor).withOpacity(l.fillOpacity)])) : null,
            borderRadius: BorderRadius.circular(l.borderRadius),
            boxShadow: l.shadowBlur > 0 ? [BoxShadow(color: Color(l.shadowColor), blurRadius: l.shadowBlur, offset: Offset(l.shadowOffsetX, l.shadowOffsetY))] : null,
            border: l.borderWidth > 0
                ? Border.all(
                    color: Color(l.borderColor),
                    width: l.borderWidth,
                    strokeAlign: l.strokeAlignment == 'inside'
                        ? BorderSide.strokeAlignInside
                        : (l.strokeAlignment == 'outside'
                            ? BorderSide.strokeAlignOutside
                            : BorderSide.strokeAlignCenter),
                  )
                : null,
          ),
        );
      } else if (l.type == 'circle') {
        child = Container(
          width: l.width,
          height: l.height,
          decoration: BoxDecoration(
            color: l.gradientEnabled ? null : Color(l.color),
            gradient: l.gradientEnabled ? (l.gradientRadial ? RadialGradient(colors: [Color(l.color), Color(l.gradientColor)]) : LinearGradient(begin: l.gradientVertical ? Alignment.topCenter : Alignment.centerLeft, end: l.gradientVertical ? Alignment.bottomCenter : Alignment.centerRight, colors: [Color(l.color), Color(l.gradientColor)])) : null,
            shape: BoxShape.circle,
            boxShadow: l.shadowBlur > 0 ? [BoxShadow(color: Color(l.shadowColor), blurRadius: l.shadowBlur, offset: Offset(l.shadowOffsetX, l.shadowOffsetY))] : null,
            border: l.borderWidth > 0
                ? Border.all(
                    color: Color(l.borderColor),
                    width: l.borderWidth,
                    strokeAlign: l.strokeAlignment == 'inside'
                        ? BorderSide.strokeAlignInside
                        : (l.strokeAlignment == 'outside'
                            ? BorderSide.strokeAlignOutside
                            : BorderSide.strokeAlignCenter),
                  )
                : null,
          ),
        );
      } else if (l.type == 'line') {
        child = Container(
          width: l.width,
          height: math.max(1.5, l.height),
          color: Color(l.color),
        );
      } else if (l.type == 'freehand') {
        child = SizedBox(width: l.width, height: l.height, child: CustomPaint(painter: _EditorShapePainter(l.type, l.color, l.color, l.borderWidth, l.customNodes, l.strokeSmoothing, const <Offset>[], const <Offset>[], false, l.strokeDash, l.strokeCap, l.strokeJoin, l.gradientColor, l.gradientEnabled, l.gradientVertical, l.gradientRadial, l.fillOpacity, l.strokeAlignment)));
      } else if (l.type == 'polygon' || l.type == 'star' || l.type == 'bezier') {
        child = SizedBox(
          width: l.width,
          height: l.height,
          child: Stack(clipBehavior: Clip.none, children: [
            Positioned.fill(child: CustomPaint(painter: _EditorShapePainter(l.type, l.color, l.type == 'bezier' ? l.color : l.borderColor, l.borderWidth, l.customNodes, l.strokeSmoothing, l.customInHandles, l.customOutHandles, l.closedPath, l.strokeDash, l.strokeCap, l.strokeJoin, l.gradientColor, l.gradientEnabled, l.gradientVertical, l.gradientRadial, l.fillOpacity, l.strokeAlignment, l.shadowBlur, l.shadowOffsetX, l.shadowOffsetY, l.shadowColor))),
            if (isSel && onNodeDrag != null && (l.type == 'bezier' ? l.customNodes.length >= 2 : l.customNodes.length >= 3))
              for (int nodeIndex = 0; nodeIndex < l.customNodes.length; nodeIndex++)
                Positioned(
                  left: l.customNodes[nodeIndex].dx * l.width - 7,
                  top: l.customNodes[nodeIndex].dy * l.height - 7,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onPanStart: (_) => onNodeEditStart?.call(l.id),
                    onPanUpdate: (d) => onNodeDrag?.call(l.id, nodeIndex, d.delta.dx, d.delta.dy),
                    child: MouseRegion(cursor: SystemMouseCursors.precise, child: Container(width: 14, height: 14, decoration: BoxDecoration(color: Colors.white, shape: BoxShape.circle, border: Border.all(color: Colors.deepOrange, width: 2), boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 3)]))),
                  ),
                ),
            if (isSel && l.type == 'bezier' && onTangentDrag != null && l.customInHandles.length == l.customNodes.length && l.customOutHandles.length == l.customNodes.length)
              for (int nodeIndex = 0; nodeIndex < l.customNodes.length; nodeIndex++) ...[
                Positioned(
                  left: (l.customNodes[nodeIndex].dx + l.customInHandles[nodeIndex].dx) * l.width - 5,
                  top: (l.customNodes[nodeIndex].dy + l.customInHandles[nodeIndex].dy) * l.height - 5,
                  child: GestureDetector(behavior: HitTestBehavior.opaque, onPanStart: (_) => onNodeEditStart?.call(l.id), onPanUpdate: (d) => onTangentDrag?.call(l.id, nodeIndex, true, d.delta.dx, d.delta.dy),
                    child: MouseRegion(cursor: SystemMouseCursors.precise, child: Container(width: 10, height: 10, decoration: BoxDecoration(color: Colors.lightBlueAccent, shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 1.5))))),
                ),
                Positioned(
                  left: (l.customNodes[nodeIndex].dx + l.customOutHandles[nodeIndex].dx) * l.width - 5,
                  top: (l.customNodes[nodeIndex].dy + l.customOutHandles[nodeIndex].dy) * l.height - 5,
                  child: GestureDetector(behavior: HitTestBehavior.opaque, onPanStart: (_) => onNodeEditStart?.call(l.id), onPanUpdate: (d) => onTangentDrag?.call(l.id, nodeIndex, false, d.delta.dx, d.delta.dy),
                    child: MouseRegion(cursor: SystemMouseCursors.precise, child: Container(width: 10, height: 10, decoration: BoxDecoration(color: Colors.orangeAccent, shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 1.5))))),
                ),
              ],
          ]),
        );
      } else if (l.type == 'image') {
        final f = _validFile(l.imagePath);
        if (f == null) {
          child = const SizedBox.shrink();
        } else {
          Widget imageWidget = SizedBox(
            width: l.width,
            height: l.height,
            child: Image.memory(_CardLayerImageProcessor.bytesFor(l) ?? f.readAsBytesSync(), fit: l.imageFit == 'cover' ? BoxFit.cover : (l.imageFit == 'fill' ? BoxFit.fill : BoxFit.contain), alignment: Alignment((l.imageCropX - 0.5) * 2, (l.imageCropY - 0.5) * 2)),
          );
          if (l.imageMask == 'circle') {
            imageWidget = ClipOval(child: imageWidget);
          } else if (l.imageMask == 'rounded') {
            imageWidget = ClipRRect(borderRadius: BorderRadius.circular(l.borderRadius), child: imageWidget);
          }
          child = imageWidget;
        }
      } else {
        child = const SizedBox.shrink();
      }

      if (isSel) {
        child = Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              decoration: BoxDecoration(border: Border.all(color: Colors.amber, width: 1.5)),
              child: child,
            ),
            if (onResizeLayer != null && !l.locked)
              Positioned(
                right: -7,
                bottom: -7,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanUpdate: (d) => onResizeLayer?.call(l.id, d.delta.dx, d.delta.dy),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.resizeDownRight,
                    child: Container(width: 14, height: 14, decoration: BoxDecoration(color: Colors.amber, border: Border.all(color: Colors.black, width: 1), borderRadius: BorderRadius.circular(3))),
                  ),
                ),
              ),
          ],
        );
      }
      if (l.opacity < 0.99) {
        child = Opacity(opacity: l.opacity, child: child);
      }
      if (l.rotation.abs() > 0.01) {
        child = Transform.rotate(
            angle: l.rotation * math.pi / 180.0, child: child);
      }

      if (!l.locked && (onDragLayer != null || onSelectLayer != null)) {
        child = GestureDetector(
          onTap: () => onSelectLayer?.call(l.id),
          onPanUpdate: (d) => onDragLayer?.call(l.id, d.delta.dx, d.delta.dy),
          child: MouseRegion(
            cursor: SystemMouseCursors.move,
            child: child,
          ),
        );
      }

      out.add(Positioned(left: l.x, top: l.y, child: child));
    }
    return out;
  }

  Widget _buildCardCanvas(double w, double h) {
    final tpl =
        TemplateCatalog.getTemplate(design.templateIndex, design.isHorizontal);
    final primary = Color(design.primaryColor);
    final accent = Color(design.accentColor);
    final orgTxt = Color(design.orgTextColor);
    final detTxt = Color(design.detailsTextColor);
    final File? signFile = _validFile(design.signPath);
    final double headH = (design.isHorizontal ? h * 0.255 : h * 0.21) * design.customHeaderHeight;
    final double footH = (design.isHorizontal ? h * 0.14 : h * 0.108) * design.customFooterHeight;

    Widget signWidget() {
      if (!design.showPrincipalSign) return const SizedBox.shrink();
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (design.showSignBox)
            Container(
              width: 74,
              height: 26,
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.94),
                border: Border.all(color: primary.withOpacity(0.75), width: 1.0),
                borderRadius: BorderRadius.circular(4),
              ),
              alignment: Alignment.center,
              child: signFile != null
                  ? Image.file(signFile, fit: BoxFit.contain)
                  : const SizedBox.shrink(),
            )
          else if (signFile != null)
            SizedBox(
              width: 72,
              height: 26,
              child: Image.file(signFile, fit: BoxFit.contain),
            )
          else
            Container(
              width: 64,
              height: 16,
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: Colors.grey.shade700, width: 1.0),
                ),
              ),
            ),
          const SizedBox(height: 2),
          Text(
            design.signLabel,
            maxLines: 1,
            style: TextStyle(
              fontSize: 7.2,
              fontWeight: FontWeight.w800,
              color: primary,
            ),
          ),
        ],
      );
    }

    Widget cardShell(Widget child) {
      return Container(
        decoration: BoxDecoration(
          color: primary, // Matches edge color — ZERO white hairline!
          borderRadius: BorderRadius.circular(10),
          boxShadow: const [
            BoxShadow(color: Colors.black54, blurRadius: 10, offset: Offset(0, 3))
          ],
        ),
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: primary, width: 1.4),
        ),
        clipBehavior: Clip.antiAlias,
        child: DefaultTextStyle.merge(
          style: AppFonts.style(design.fontFamily, const TextStyle(), customFontPath: design.customFontPath),
          child: child,
        ),
      );
    }

    if (showBack) {
      final File? backLogoFile =
          _validFile(design.backLogoPath) ?? _validFile(design.logoPath);
      final String backTxt = student.customBackText.trim().isNotEmpty
          ? student.customBackText.trim()
          : design.backRules;
      final double backFont = design.isHorizontal
          ? (backTxt.length > 160 ? 6.8 : (backTxt.length > 100 ? 7.5 : 8.2))
          : (backTxt.length > 220 ? 7.0 : (backTxt.length > 140 ? 7.6 : 8.3));

      return cardShell(
        Stack(
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: RichCardArtPainter(
                  style: tpl.style,
                  primary: primary,
                  secondary: tpl.secondary,
                  accent: accent,
                  bgTint: tpl.bgTint,
                  isHorizontal: design.isHorizontal,
                  isBack: true,
                ),
              ),
            ),
            if (design.showBackLogo && design.showCenterLogoWatermark && backLogoFile != null)
              Positioned.fill(
                child: IgnorePointer(
                  child: Center(
                    child: Transform.translate(
                      offset: Offset(0, design.centerLogoOffsetY),
                      child: Opacity(
                        opacity:
                            design.centerLogoOpacity.clamp(0.05, 1.0).toDouble(),
                        child: Image.file(
                          backLogoFile,
                          width: (design.isHorizontal ? 105 : 96) * design.centerLogoScale,
                          height: (design.isHorizontal ? 105 : 96) * design.centerLogoScale,
                          fit: BoxFit.contain,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            Column(
              children: [
                Container(
                  width: double.infinity,
                  height: design.isHorizontal ? h * 0.23 : h * 0.19,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                  child: Text(
                    'RULES & INSTRUCTIONS',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: orgTxt,
                        fontSize: design.isHorizontal ? 10.2 : 10.8,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.5),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                        11, design.isHorizontal ? 18 : 26, 11, 5),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Align(
                            alignment: Alignment.topLeft,
                            child: Text(
                              backTxt,
                              softWrap: true,
                              overflow: TextOverflow.fade,
                              style: TextStyle(
                                  color: detTxt,
                                  fontSize: backFont,
                                  height: 1.28),
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        if (design.emergencyPhone.trim().isNotEmpty)
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 4.5),
                            decoration: BoxDecoration(
                                color: Colors.red.shade50,
                                border: Border.all(color: Colors.red.shade300),
                                borderRadius: BorderRadius.circular(5)),
                            child: Text('Emergency: ${design.emergencyPhone}',
                                textAlign: TextAlign.center,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    color: Colors.red.shade900,
                                    fontSize: 7.8,
                                    fontWeight: FontWeight.bold)),
                          ),
                        const SizedBox(height: 4),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(design.sessionText,
                                style: TextStyle(
                                    color: detTxt,
                                    fontSize: 7.8,
                                    fontWeight: FontWeight.bold)),
                            signWidget(),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                Container(
                  width: double.infinity,
                  height: footH,
                  alignment: Alignment.center,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  child: Text(design.orgAddress,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style:
                          TextStyle(color: orgTxt, fontSize: 6.2, height: 1.15)),
                ),
              ],
            ),
            ..._buildLiveLayers(true),
          ],
        ),
      );
    }

    final File? overlayFile =
        design.applyOverlay ? _validFile(design.corelDrawOverlayPath) : null;
    final File? photoFile = _validFile(student.photoPath);
    final File? logoFile = _validFile(design.logoPath);

    Widget photoWidget(double pwW, double pwH) {
      final isCircle = design.photoShape == 'circle';
      final effW = isCircle ? math.min(pwW, pwH) : pwW;
      final effH = isCircle ? effW : pwH;
      final rad = isCircle
          ? effW / 2
          : (design.photoShape == 'rounded' ? 8.0 : 1.5);

      return Container(
        width: effW,
        height: effH,
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: Color(design.photoBorderColor), width: design.customPhotoBorderWidth),
          borderRadius: BorderRadius.circular(rad),
          boxShadow: [
            BoxShadow(
              color: primary.withOpacity(0.24),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(rad > 2 ? rad - 2 : 1),
          child: photoFile != null
              ? Image.file(photoFile, fit: BoxFit.cover, alignment: Alignment.topCenter)
              : Container(
                  color: Colors.grey.shade200,
                  child: Icon(Icons.person,
                      color: Colors.grey.shade500, size: effW * 0.55),
                ),
        ),
      );
    }

    Widget infoRow(String k, String v, {int maxLines = 1}) {
      if (v.trim().isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: EdgeInsets.only(bottom: design.customDetailsLineSpacing),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: design.isHorizontal ? 45 : 43,
              child: Text(
                k,
                maxLines: 1,
                style: TextStyle(
                    fontSize: design.detailsFontSize * 1.0,
                    fontWeight: FontWeight.bold,
                    color: primary),
              ),
            ),
            Text(': ',
                style: TextStyle(
                    fontSize: design.detailsFontSize * 1.0, color: detTxt)),
            Expanded(
              child: Text(
                v,
                maxLines: maxLines,
                softWrap: maxLines > 1,
                overflow: maxLines > 1 ? TextOverflow.visible : TextOverflow.ellipsis,
                style: AppFonts.style(
                    design.detailsFontFamily.isNotEmpty
                        ? design.detailsFontFamily
                        : design.fontFamily,
                    TextStyle(
                        fontSize: maxLines > 1
                            ? (design.detailsFontSize * 0.94)
                            : (design.detailsFontSize * 1.0),
                        height: maxLines > 1 ? 1.14 : 1.1,
                        fontWeight: FontWeight.w500,
                        color: detTxt),
                    customFontPath: design.detailsFontFamily.isNotEmpty
                        ? null
                        : design.customFontPath),
              ),
            ),
          ],
        ),
      );
    }

    final double autoOrgSize = design.orgName.length > 26
        ? (design.orgFontSize * 0.88).clamp(7.5, 13.0).toDouble()
        : design.orgFontSize * 1.02;

    final bool liveLogoCircle = design.logoShape == 'circle';
    final double liveLogoRad =
        liveLogoCircle ? 24.0 : (design.logoShape == 'rounded' ? 7.0 : 1.5);
    final headerWidget = Container(
      width: double.infinity,
      height: headH,
      padding: EdgeInsets.fromLTRB(6 + design.logoLeftPadding, 4, 9, 4),
      alignment: Alignment.center,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (logoFile != null && !design.centerLogoUnderName)
            Container(
              width: design.isHorizontal ? 38 : 36,
              height: design.isHorizontal ? 38 : 36,
              margin: const EdgeInsets.only(right: 7),
              padding: const EdgeInsets.all(1.5),
              decoration: BoxDecoration(
                color: Colors.white,
                shape: liveLogoCircle ? BoxShape.circle : BoxShape.rectangle,
                borderRadius:
                    liveLogoCircle ? null : BorderRadius.circular(liveLogoRad),
                border: Border.all(color: accent, width: 1.5),
                boxShadow: const [
                  BoxShadow(color: Colors.black26, blurRadius: 4)
                ],
              ),
              child: liveLogoCircle
                  ? ClipOval(child: Image.file(logoFile, fit: BoxFit.cover))
                  : ClipRRect(
                      borderRadius: BorderRadius.circular(
                          liveLogoRad > 1.5 ? liveLogoRad - 1.5 : 1),
                      child: Image.file(logoFile, fit: BoxFit.cover),
                    ),
            ),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Transform(
                  alignment: Alignment.center,
                  transform: Matrix4.diagonal3Values(design.orgStretchX, 1.0, 1.0),
                  child: Text(
                    design.orgName.toUpperCase(),
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppFonts.style(
                        design.orgFontFamily.isNotEmpty
                            ? design.orgFontFamily
                            : design.fontFamily,
                        TextStyle(
                            color: orgTxt,
                            fontSize: autoOrgSize,
                            fontWeight: FontWeight.w800,
                            height: 1.12),
                        customFontPath: design.orgFontFamily.isNotEmpty
                            ? null
                            : design.customFontPath),
                  ),
                ),
                if (logoFile != null && design.centerLogoUnderName)
                  Padding(
                    padding: const EdgeInsets.only(top: 2, bottom: 1),
                    child: SizedBox(
                      width: design.isHorizontal ? 28 : 25,
                      height: design.isHorizontal ? 28 : 25,
                      child: Image.file(logoFile, fit: BoxFit.contain),
                    ),
                  ),
                if (design.tagline.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 1.5),
                    child: Transform(
                      alignment: Alignment.center,
                      transform: Matrix4.diagonal3Values(
                          design.taglineStretchX, 1.0, 1.0),
                      child: Text(
                        design.tagline,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        softWrap: true,
                        overflow: TextOverflow.visible,
                        style: AppFonts.style(
                            design.taglineFontFamily.isNotEmpty
                                ? design.taglineFontFamily
                                : design.fontFamily,
                            TextStyle(
                                color: Color(design.taglineTextColor),
                                height: 1.12,
                                fontSize: design.tagline.length > 36
                                    ? (design.taglineFontSize * 0.88).clamp(4.8, 8.5).toDouble()
                                    : (design.taglineFontSize * 1.02)),
                            customFontPath: design.taglineFontFamily.isNotEmpty
                                ? null
                                : design.customFontPath),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );

    return cardShell(
      Stack(
        children: [
          if (overlayFile != null)
            Positioned.fill(child: Image.file(overlayFile, fit: BoxFit.fill))
          else
            Positioned.fill(
              child: CustomPaint(
                painter: RichCardArtPainter(
                  style: tpl.style,
                  primary: primary,
                  secondary: tpl.secondary,
                  accent: accent,
                  bgTint: tpl.bgTint,
                  isHorizontal: design.isHorizontal,
                ),
              ),
            ),
          Column(
            children: [
              if (overlayFile == null)
                headerWidget
              else
                SizedBox(height: headH),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    tpl.style == 'ribbon_flow' ? 20 : 12,
                    2 + design.detailsYOffset * 0.4,
                    12,
                    11,
                  ),
                  child: design.isHorizontal
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Transform.translate(
                                  offset: Offset(design.overlayPhotoOffsetX, design.overlayPhotoOffsetY),
                                  child: photoWidget(60 * design.overlayPhotoScale * design.customPhotoWidthScale, 74 * design.overlayPhotoScale * design.customPhotoHeightScale),
                                ),
                                const SizedBox(height: 3.5),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 7, vertical: 1.5),
                                  decoration: BoxDecoration(
                                    color: primary,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    '${CardLabels.idLabel(design.category)}: ${student.rollNo}',
                                    style: const TextStyle(
                                        fontSize: 7.2,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.white),
                                  ),
                                ),
                              ],
                            ),
                            SizedBox(
                              width: design.applyOverlay
                                  ? math.max(9.0, design.overlayPhotoTextGap + math.max(0.0, design.overlayPhotoOffsetX))
                                  : 9.0,
                            ),
                            Expanded(
                              child: Transform.translate(
                                offset: design.applyOverlay
                                    ? Offset(design.overlayTextOffsetX, design.overlayTextOffsetY)
                                    : Offset.zero,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  if (design.showName)
                                    Text(
                                      student.name.toUpperCase(),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppFonts.style(
                                          design.studentNameFontFamily.isNotEmpty
                                              ? design.studentNameFontFamily
                                              : design.fontFamily,
                                          TextStyle(
                                              fontSize:
                                                  (design.detailsFontSize + 2.2),
                                              fontWeight: FontWeight.w800,
                                              color: primary),
                                          customFontPath: design.studentNameFontFamily.isNotEmpty
                                              ? null
                                              : design.customFontPath),
                                    ),
                                  if (design.showClass && student.className.isNotEmpty)
                                    Container(
                                      margin: const EdgeInsets.only(
                                          top: 1.5, bottom: 3.5),
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 7, vertical: 1.5),
                                      decoration: BoxDecoration(
                                          color: accent,
                                          borderRadius: BorderRadius.circular(4)),
                                      child: Text(
                                        student.className,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                            fontSize: 7.2,
                                            fontWeight: FontWeight.bold,
                                            color: Colors.white),
                                      ),
                                    ),
                                  if (design.showFather) infoRow(CardLabels.fatherLabel(design.category), student.fatherName),
                                  if (design.showDob) infoRow(CardLabels.dobLabel(design.category), student.dob),
                                  if (design.showMobile) infoRow('Mobile', student.mobile),
                                  if (design.showBloodGroup) infoRow('Blood', student.bloodGroup),
                                  if (design.showAddress) infoRow('Address', student.address, maxLines: 3),
                                  if (design.showPinCode) infoRow('PIN', student.pinCode),
                                  if (design.showCustomField1) infoRow(design.customField1Label, student.customField1),
                                  if (design.showCustomField2) infoRow(design.customField2Label, student.customField2),
                                ],
                              ),
                              ),
                            ),
                            const SizedBox(width: 5),
                            Column(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                if (design.showQr)
                                  Container(
                                    padding: const EdgeInsets.all(2),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                    child: QrImageView(
                                      data:
                                          '${design.orgName}|${student.rollNo}|${student.name}|${student.mobile}',
                                      size: 32,
                                      padding: EdgeInsets.zero,
                                      backgroundColor: Colors.white,
                                    ),
                                  )
                                else if (design.showBarcode)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
                                    color: Colors.white,
                                    child: CustomPaint(
                                      size: const Size(52, 18),
                                      painter: SimpleBarcodePainter(student.rollNo.isEmpty ? student.id : student.rollNo),
                                    ),
                                  )
                                else
                                  const SizedBox(height: 10),
                                signWidget(),
                              ],
                            ),
                          ],
                        )
                      : Column(
                          children: [
                            const SizedBox(height: 2),
                            Transform.translate(
                              offset: Offset(design.overlayPhotoOffsetX, design.overlayPhotoOffsetY),
                              child: photoWidget(64 * design.overlayPhotoScale * design.customPhotoWidthScale, 80 * design.overlayPhotoScale * design.customPhotoHeightScale),
                            ),
                            SizedBox(
                              height: design.applyOverlay
                                  ? math.max(6.0, design.overlayPhotoTextGap + math.max(0.0, design.overlayPhotoOffsetY) + math.max(0.0, design.overlayTextOffsetY))
                                  : 4.0,
                            ),
                            if (design.showName)
                              Text(
                                student.name.toUpperCase(),
                                textAlign: TextAlign.center,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppFonts.style(
                                    design.studentNameFontFamily.isNotEmpty
                                        ? design.studentNameFontFamily
                                        : design.fontFamily,
                                    TextStyle(
                                        fontSize: (design.detailsFontSize + 2.4),
                                        fontWeight: FontWeight.w800,
                                        color: primary),
                                    customFontPath: design.studentNameFontFamily.isNotEmpty
                                        ? null
                                        : design.customFontPath),
                              ),
                            if (design.showClass || design.showRollNo)
                              Container(
                                margin:
                                    const EdgeInsets.only(top: 2, bottom: 4),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 2),
                                decoration: BoxDecoration(
                                    color: accent,
                                    borderRadius: BorderRadius.circular(10)),
                                child: Text(
                                  [
                                    if (design.showClass && student.className.isNotEmpty) student.className,
                                    if (design.showRollNo && student.rollNo.isNotEmpty) '${CardLabels.idLabel(design.category)}: ${student.rollNo}',
                                  ].join('  |  '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 7.4,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white),
                                ),
                              ),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.start,
                                children: [
                                  if (design.showFather) infoRow(CardLabels.fatherLabel(design.category), student.fatherName),
                                  if (design.showDob) infoRow(CardLabels.dobLabel(design.category), student.dob),
                                  if (design.showMobile) infoRow('Mobile', student.mobile),
                                  if (design.showBloodGroup) infoRow('Blood', student.bloodGroup),
                                  if (design.showAddress) infoRow('Address', student.address, maxLines: 2),
                                  if (design.showPinCode) infoRow('PIN', student.pinCode),
                                  if (design.showCustomField1) infoRow(design.customField1Label, student.customField1),
                                  if (design.showCustomField2) infoRow(design.customField2Label, student.customField2),
                                ],
                              ),
                            ),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                if (design.showQr)
                                  Container(
                                    padding: const EdgeInsets.all(2),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                    child: QrImageView(
                                      data:
                                          '${design.orgName}|${student.rollNo}|${student.name}|${student.mobile}',
                                      size: 28,
                                      padding: EdgeInsets.zero,
                                      backgroundColor: Colors.white,
                                    ),
                                  )
                                else if (design.showBarcode)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
                                    color: Colors.white,
                                    child: CustomPaint(
                                      size: const Size(54, 18),
                                      painter: SimpleBarcodePainter(student.rollNo.isEmpty ? student.id : student.rollNo),
                                    ),
                                  )
                                else
                                  const SizedBox(width: 28),
                                signWidget(),
                              ],
                            ),
                            const SizedBox(height: 2),
                          ],
                        ),
                ),
              ),
              if (overlayFile == null)
                Container(
                  width: double.infinity,
                  height: footH,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 2),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (design.showFooterAddress && design.orgAddress.trim().isNotEmpty)
                        Transform(
                          alignment: Alignment.center,
                          transform: Matrix4.diagonal3Values(
                              design.addressStretchX, 1.0, 1.0),
                          child: Text(
                            design.orgAddress,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppFonts.style(
                                design.addressFontFamily.isNotEmpty
                                    ? design.addressFontFamily
                                    : design.fontFamily,
                                TextStyle(
                                    color: Color(design.footerTextColor),
                                    fontSize: design.footerAddressFontSize,
                                    height: 1.12,
                                    fontWeight: FontWeight.w500),
                                customFontPath: design.addressFontFamily.isNotEmpty
                                    ? null
                                    : design.customFontPath),
                          ),
                        ),
                      if (design.showFooterPhone && design.emergencyPhone.trim().isNotEmpty)
                        Text(
                          'Ph: ${design.emergencyPhone}',
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          style: AppFonts.style(
                              design.addressFontFamily.isNotEmpty
                                  ? design.addressFontFamily
                                  : design.fontFamily,
                              TextStyle(
                                  color: Color(design.footerTextColor),
                                  fontSize: design.footerPhoneFontSize,
                                  fontWeight: design.footerPhoneBold
                                      ? FontWeight.w800
                                      : FontWeight.w500),
                              customFontPath: design.addressFontFamily.isNotEmpty
                                  ? null
                                  : design.customFontPath),
                        ),
                    ],
                  ),
                ),
            ],
          ),
          if (design.showCenterLogoWatermark && logoFile != null)
            Positioned.fill(
              child: IgnorePointer(
                child: Center(
                  child: Transform.translate(
                    offset: Offset(0, design.centerLogoOffsetY),
                    child: Opacity(
                      opacity: design.centerLogoOpacity.clamp(0.05, 1.0).toDouble(),
                      child: Image.file(
                        logoFile,
                        width: (design.isHorizontal ? 105 : 96) * design.centerLogoScale,
                        height: (design.isHorizontal ? 105 : 96) * design.centerLogoScale,
                        fit: BoxFit.contain,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ..._buildLiveLayers(false),
        ],
      ),
    );
  }
}

// ======================= 200-DESIGN GALLERY SCREEN =======================

class DesignLibraryScreen extends StatefulWidget {
  final CardDesign currentDesign;
  final Student sampleStudent;

  const DesignLibraryScreen({
    super.key,
    required this.currentDesign,
    required this.sampleStudent,
  });

  @override
  State<DesignLibraryScreen> createState() => _DesignLibraryScreenState();
}

class _DesignLibraryScreenState extends State<DesignLibraryScreen> {
  String _styleFilter = 'all';

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      initialIndex: widget.currentDesign.isHorizontal ? 1 : 0,
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: const Color(0xFF0F172A),
          title: const Text('200 Curved Graphic Designs',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          bottom: const TabBar(
            indicatorColor: Colors.amber,
            labelColor: Colors.amber,
            tabs: [
              Tab(icon: Icon(Icons.portrait), text: 'Vertical (100)'),
              Tab(icon: Icon(Icons.landscape), text: 'Horizontal (100)'),
            ],
          ),
        ),
        body: Column(
          children: [
            SizedBox(
              height: 48,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: const Text('All (100)'),
                      selected: _styleFilter == 'all',
                      onSelected: (_) => setState(() => _styleFilter = 'all'),
                    ),
                  ),
                  ...TemplateCatalog.styles.map((s) => Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(s.label),
                          selected: _styleFilter == s.key,
                          onSelected: (_) =>
                              setState(() => _styleFilter = s.key),
                        ),
                      )),
                ],
              ),
            ),
            Expanded(
              child: TabBarView(
                children: [
                  _buildGrid(TemplateCatalog.vertical100, false),
                  _buildGrid(TemplateCatalog.horizontal100, true),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGrid(List<CardTemplate> all, bool horizontal) {
    final items = _styleFilter == 'all'
        ? all
        : all.where((t) => t.style == _styleFilter).toList();

    return GridView.builder(
      padding: const EdgeInsets.all(10),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
        childAspectRatio: horizontal ? 1.15 : 0.56,
      ),
      itemCount: items.length,
      itemBuilder: (_, i) {
        final t = items[i];
        final isSelected =
            widget.currentDesign.isHorizontal == t.isHorizontal &&
                widget.currentDesign.templateIndex == t.id;
        final previewDesign = widget.currentDesign.copyWithTemplate(t);

        return InkWell(
          onTap: () => Navigator.pop(context, t),
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: isSelected
                  ? Colors.amber.withOpacity(0.18)
                  : const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                  color: isSelected ? Colors.amber : Colors.white12,
                  width: isSelected ? 2 : 1),
            ),
            child: Column(
              children: [
                Expanded(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: LiveIdCardView(
                        student: widget.sampleStudent,
                        design: previewDesign,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      t.code,
                      style: const TextStyle(
                          color: Colors.amber,
                          fontSize: 11,
                          fontWeight: FontWeight.bold),
                    ),
                    Expanded(
                      child: Text(
                        ' ${t.name}',
                        textAlign: TextAlign.right,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 10, color: Colors.white70),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ======================= COREL-STYLE DESKTOP DESIGN EDITOR =======================

class CorelStyleDesignEditorScreen extends StatefulWidget {
  final CardDesign initialDesign;
  final Student sampleStudent;
  const CorelStyleDesignEditorScreen({super.key, required this.initialDesign, required this.sampleStudent});
  @override
  State<CorelStyleDesignEditorScreen> createState() => _CorelStyleDesignEditorScreenState();
}

class _CorelStyleDesignEditorScreenState extends State<CorelStyleDesignEditorScreen> {
  late CardDesign design;
  String? selectedId;
  final Set<String> selectedIds = <String>{};
  final List<CardLayer> _clipboardLayers = <CardLayer>[];
  int _pasteCascade = 0;
  int _textTokenInsertVersion = 0;
  bool showBack = false;
  bool showGrid = true;
  bool snapToGrid = false;
  bool showRulers = true;
  bool smartGuides = true;
  bool freehandMode = false;
  double brushSmoothing = 0.35;
  final List<Offset> freehandDraft = <Offset>[];
  bool penMode = false;
  bool penClosedDraft = false;
  final List<Offset> penDraft = <Offset>[];
  List<double> smartVerticalGuides = <double>[];
  List<double> smartHorizontalGuides = <double>[];
  double canvasZoom = 1.0;
  bool handPanMode = false;
  final ScrollController _canvasHorizontalController = ScrollController();
  final ScrollController _canvasVerticalController = ScrollController();
  double _fitPageZoom = 1.0;
  Size _canvasViewportSize = Size.zero;
  final List<Map<String, dynamic>> undoStack = [];
  final List<Map<String, dynamic>> redoStack = [];

  @override
  void initState() {
    super.initState();
    design = CardDesign.fromJson(Map<String, dynamic>.from(widget.initialDesign.toJson()));
  }

  @override
  void dispose() {
    _canvasHorizontalController.dispose();
    _canvasVerticalController.dispose();
    super.dispose();
  }

  Map<String, dynamic> snapshot() => jsonDecode(jsonEncode(design.toJson())) as Map<String, dynamic>;
  void recordUndo() {
    undoStack.add(snapshot());
    if (undoStack.length > 50) undoStack.removeAt(0);
    redoStack.clear();
  }

  void undo() {
    if (undoStack.isEmpty) return;
    redoStack.add(snapshot());
    setState(() {
      design = CardDesign.fromJson(undoStack.removeLast());
      if (!design.layers.any((e) => e.id == selectedId)) selectedId = null;
    });
  }

  void redo() {
    if (redoStack.isEmpty) return;
    undoStack.add(snapshot());
    setState(() {
      design = CardDesign.fromJson(redoStack.removeLast());
      if (!design.layers.any((e) => e.id == selectedId)) selectedId = null;
    });
  }

  void selectLayer(String id) {
    final layer = design.layers.firstWhere((x) => x.id == id);
    final groupId = layer.groupId;
    final groupMembers = groupId == null ? <String>[id] : design.layers.where((x) => x.groupId == groupId).map((x) => x.id).toList();
    final additive = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
    setState(() {
      if (additive) {
        for (final member in groupMembers) {
          if (selectedIds.contains(member)) { selectedIds.remove(member); } else { selectedIds.add(member); }
        }
        selectedId = selectedIds.isEmpty ? null : selectedIds.last;
      } else {
        selectedIds..clear()..addAll(groupMembers);
        selectedId = id;
      }
    });
  }

  void groupSelection() {
    if (selectedIds.length < 2) return;
    recordUndo();
    final groupId = 'group_' + DateTime.now().microsecondsSinceEpoch.toString();
    setState(() {
      for (final layer in design.layers.where((x) => selectedIds.contains(x.id))) { layer.groupId = groupId; }
    });
  }

  void ungroupSelection() {
    if (selectedIds.isEmpty) return;
    recordUndo();
    setState(() {
      for (final layer in design.layers.where((x) => selectedIds.contains(x.id))) { layer.groupId = null; }
    });
  }

  CardLayer? get selectedLayer {
    final i = design.layers.indexWhere((e) => e.id == selectedId);
    return i < 0 ? null : design.layers[i];
  }

  void beginFreehand(Offset screenPosition, double scale) {
    recordUndo();
    setState(() { freehandMode = true; freehandDraft..clear()..add(Offset(screenPosition.dx / scale, screenPosition.dy / scale)); });
  }
  void updateFreehand(Offset screenPosition, double scale) {
    if (!freehandMode) return;
    final point = Offset(screenPosition.dx / scale, screenPosition.dy / scale);
    if (freehandDraft.isNotEmpty && (point - freehandDraft.last).distance < 0.7) return;
    setState(() => freehandDraft.add(point));
  }
  void finishFreehand(double baseW, double baseH) {
    if (!freehandMode) return;
    final points = List<Offset>.from(freehandDraft);
    setState(() { freehandMode = false; freehandDraft.clear(); });
    if (points.length < 2) return;
    final minX = points.map((p) => p.dx).reduce((a, b) => a < b ? a : b).clamp(0.0, baseW).toDouble();
    final minY = points.map((p) => p.dy).reduce((a, b) => a < b ? a : b).clamp(0.0, baseH).toDouble();
    final maxX = points.map((p) => p.dx).reduce((a, b) => a > b ? a : b).clamp(0.0, baseW).toDouble();
    final maxY = points.map((p) => p.dy).reduce((a, b) => a > b ? a : b).clamp(0.0, baseH).toDouble();
    final width = math.max(1.0, maxX - minX).toDouble();
    final height = math.max(1.0, maxY - minY).toDouble();
    final normalized = points.map((p) => Offset(((p.dx - minX) / width).clamp(0.0, 1.0).toDouble(), ((p.dy - minY) / height).clamp(0.0, 1.0).toDouble())).toList();
    final id = 'editor_' + DateTime.now().microsecondsSinceEpoch.toString();
    final layer = CardLayer(id: id, type: 'freehand', isBack: showBack, x: minX, y: minY, width: width, height: height, color: design.accentColor, borderWidth: 2.0, customNodes: normalized, strokeSmoothing: brushSmoothing);
    setState(() { design.layers.add(layer); selectedId = id; selectedIds..clear()..add(id); });
  }

  void addPenPoint(Offset screenPosition, double scale, double baseW, double baseH) {
    if (!penMode) return;
    final point = Offset(
      (screenPosition.dx / scale).clamp(0.0, baseW).toDouble(),
      (screenPosition.dy / scale).clamp(0.0, baseH).toDouble(),
    );
    if (penDraft.isNotEmpty && (point - penDraft.last).distance < 3.0) return;
    setState(() => penDraft.add(point));
  }

  void finishPen(double baseW, double baseH) {
    if (!penMode) return;
    final points = List<Offset>.from(penDraft);
    setState(() { penMode = false; penDraft.clear(); });
    if (points.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pen path ke liye kam se kam 2 anchor points banayein.')));
      return;
    }
    recordUndo();
    final minX = points.map((p) => p.dx).reduce((a, b) => a < b ? a : b).clamp(0.0, baseW).toDouble();
    final minY = points.map((p) => p.dy).reduce((a, b) => a < b ? a : b).clamp(0.0, baseH).toDouble();
    final maxX = points.map((p) => p.dx).reduce((a, b) => a > b ? a : b).clamp(0.0, baseW).toDouble();
    final maxY = points.map((p) => p.dy).reduce((a, b) => a > b ? a : b).clamp(0.0, baseH).toDouble();
    final width = math.max(1.0, maxX - minX).toDouble();
    final height = math.max(1.0, maxY - minY).toDouble();
    final normalized = points.map((p) => Offset(
      ((p.dx - minX) / width).clamp(0.0, 1.0).toDouble(),
      ((p.dy - minY) / height).clamp(0.0, 1.0).toDouble(),
    )).toList();
    final id = 'editor_' + DateTime.now().microsecondsSinceEpoch.toString();
    final inHandles = <Offset>[];
    final outHandles = <Offset>[];
    for (int i = 0; i < normalized.length; i++) {
      final bool first = i == 0, last = i == normalized.length - 1;
      final prev = first ? (penClosedDraft ? normalized.last : normalized.first) : normalized[i - 1];
      final next = last ? (penClosedDraft ? normalized.first : normalized.last) : normalized[i + 1];
      final tangent = Offset((next.dx - prev.dx) / 6.0, (next.dy - prev.dy) / 6.0);
      inHandles.add(first && !penClosedDraft ? Offset.zero : Offset(-tangent.dx, -tangent.dy));
      outHandles.add(last && !penClosedDraft ? Offset.zero : tangent);
    }
    final layer = CardLayer(
      id: id, type: 'bezier', isBack: showBack, x: minX, y: minY,
      width: width, height: height, color: design.accentColor,
      borderWidth: 2.5, customNodes: normalized, strokeSmoothing: 1.0,
      customInHandles: inHandles, customOutHandles: outHandles, closedPath: penClosedDraft,
    );
    setState(() { design.layers.add(layer); selectedId = id; selectedIds..clear()..add(id); });
  }

  void addLayer(String type, {String? imagePath}) {
    recordUndo();
    final id = 'editor_' + DateTime.now().microsecondsSinceEpoch.toString();
    final layer = CardLayer(
      id: id, type: type, isBack: showBack, x: 42, y: 72,
      width: type == 'line' ? 120 : (type == 'circle' || type == 'polygon' || type == 'star' ? 58 : 112),
      height: type == 'line' ? 3 : (type == 'circle' || type == 'polygon' || type == 'star' ? 58 : 36),
      text: type == 'text' ? 'Your Text' : '',
      color: type == 'text' ? design.detailsTextColor : design.accentColor,
      borderColor: design.primaryColor,
      borderWidth: type == 'rect' || type == 'circle' || type == 'polygon' || type == 'star' ? 1.5 : 0,
      imagePath: imagePath,
    );
    setState(() { design.layers.add(layer); selectedId = id; });
  }

  Future<void> addImage() async {
    final picked = await FilePicker.platform.pickFiles(type: FileType.image, allowMultiple: false);
    if (picked == null || picked.files.isEmpty) return;
    final path = picked.files.single.path;
    if (path != null && path.isNotEmpty) addLayer('image', imagePath: path);
  }

  Future<void> saveCopy() async {
    final ctrl = TextEditingController(text: 'My Design Copy');
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save as New Design'),
        content: TextField(controller: ctrl, autofocus: true, decoration: const InputDecoration(labelText: 'Design name')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Save Copy')),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    Navigator.pop(context, {'name': name.trim(), 'design': design.toJson()});
  }

  Future<void> pickCustomColor(String label, int current, ValueChanged<int> onPick) async {
    final ctrl = TextEditingController(text: '#' + current.toRadixString(16).padLeft(8, '0').substring(2).toUpperCase());
    final value = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: Text(label),
      content: TextField(controller: ctrl, autofocus: true, decoration: const InputDecoration(labelText: 'HEX or RGB', hintText: '#RRGGBB or 255,0,0')),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Apply'))],
    ));
    if (value == null) return;
    final raw = value.trim();
    int? parsed;
    if (raw.contains(',')) {
      final parts = raw.split(',').map((e) => int.tryParse(e.trim())).toList();
      if (parts.length == 3 && parts.every((e) => e != null && e >= 0 && e <= 255)) {
        parsed = 0xFF000000 | (parts[0]! << 16) | (parts[1]! << 8) | parts[2]!;
      }
    } else {
      var hex = raw.replaceAll('#', '').replaceAll('0x', '');
      if (hex.length == 6) hex = 'FF' + hex;
      if (hex.length == 8) parsed = int.tryParse(hex, radix: 16);
    }
    if (parsed == null) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Invalid color. Use #RRGGBB.')));
      return;
    }
    recordUndo();
    setState(() => onPick(parsed!));
  }

  Widget numberField(String label, double value, ValueChanged<double> changed) {
    final ctrl = TextEditingController(text: value.toStringAsFixed(1));
    return SizedBox(width: 128, child: TextField(
      controller: ctrl, keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(labelText: label, isDense: true, border: const OutlineInputBorder()),
      onSubmitted: (v) { final n = double.tryParse(v); if (n != null) { recordUndo(); setState(() => changed(n)); } },
    ));
  }

  void alignLayer(String mode) {
    final targets = design.layers.where((x) => selectedIds.contains(x.id) && x.isBack == showBack && !x.locked).toList();
    final l = selectedLayer;
    if (targets.isEmpty && l == null) return;
    final items = targets.isNotEmpty ? targets : <CardLayer>[l!];
    recordUndo();
    setState(() {
      if (items.length == 1) {
        final item = items.first;
        if (mode == 'left') item.x = 0;
        if (mode == 'center') item.x = ((design.isHorizontal ? 344.0 : 216.0) - item.width) / 2;
        if (mode == 'right') item.x = (design.isHorizontal ? 344.0 : 216.0) - item.width;
        if (mode == 'top') item.y = 0;
        if (mode == 'middle') item.y = ((design.isHorizontal ? 216.0 : 344.0) - item.height) / 2;
        if (mode == 'bottom') item.y = (design.isHorizontal ? 216.0 : 344.0) - item.height;
      } else {
        final left = items.map((x) => x.x).reduce((a, b) => a < b ? a : b);
        final top = items.map((x) => x.y).reduce((a, b) => a < b ? a : b);
        final right = items.map((x) => x.x + x.width).reduce((a, b) => a > b ? a : b);
        final bottom = items.map((x) => x.y + x.height).reduce((a, b) => a > b ? a : b);
        for (final item in items) {
          if (mode == 'left') item.x = left;
          if (mode == 'center') item.x = (left + right - item.width) / 2;
          if (mode == 'right') item.x = right - item.width;
          if (mode == 'top') item.y = top;
          if (mode == 'middle') item.y = (top + bottom - item.height) / 2;
          if (mode == 'bottom') item.y = bottom - item.height;
        }
      }
    });
  }

  void distributeLayers({required bool horizontal}) {
    final items = design.layers
        .where((x) => selectedIds.contains(x.id) && x.isBack == showBack && !x.locked)
        .toList();
    if (items.length < 3) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Distribute ke liye kam se kam 3 unlocked objects select karein.')),
      );
      return;
    }
    items.sort((a, b) => horizontal ? a.x.compareTo(b.x) : a.y.compareTo(b.y));
    final first = items.first;
    final last = items.last;
    final firstStart = horizontal ? first.x : first.y;
    final lastEnd = horizontal ? last.x + last.width : last.y + last.height;
    final totalSize = items.fold<double>(0, (sum, item) => sum + (horizontal ? item.width : item.height));
    final gap = (lastEnd - firstStart - totalSize) / (items.length - 1);
    if (gap < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Objects overlap too much; increase the outer spacing first.')),
      );
      return;
    }
    recordUndo();
    setState(() {
      var cursor = firstStart;
      for (final item in items) {
        if (horizontal) {
          item.x = cursor;
          cursor += item.width + gap;
        } else {
          item.y = cursor;
          cursor += item.height + gap;
        }
      }
    });
  }

  void changeLayer(void Function(CardLayer) action) {
    final l = selectedLayer;
    if (l == null) return;
    recordUndo();
    setState(() => action(l));
  }

  void deleteLayer() {
    final ids = selectedIds.isNotEmpty ? selectedIds.toSet() : (selectedId == null ? <String>{} : <String>{selectedId!});
    if (ids.isEmpty) return;
    recordUndo();
    setState(() {
      design.layers.removeWhere((e) => ids.contains(e.id));
      selectedIds.clear();
      selectedId = null;
    });
  }

  void copySelection() {
    final ids = selectedIds.isNotEmpty ? selectedIds.toSet() : (selectedId == null ? <String>{} : <String>{selectedId!});
    final selected = design.layers.where((layer) => ids.contains(layer.id) && layer.isBack == showBack).toList();
    if (selected.isEmpty) return;
    _clipboardLayers
      ..clear()
      ..addAll(selected.map((layer) => CardLayer.fromJson(layer.toJson())));
    _pasteCascade = 0;
  }

  void pasteSelection() {
    if (_clipboardLayers.isEmpty) return;
    recordUndo();
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final groupMap = <String, String>{};
    final copies = <CardLayer>[];
    final maxX = design.isHorizontal ? 344.0 : 216.0;
    final maxY = design.isHorizontal ? 216.0 : 344.0;
    final offset = 10.0 * (++_pasteCascade);
    for (final original in _clipboardLayers) {
      final copy = CardLayer.fromJson(original.toJson());
      copy.id = 'editor_${stamp}_${copies.length}';
      copy.isBack = showBack;
      if (copy.groupId != null) {
        groupMap.putIfAbsent(copy.groupId!, () => 'group_${stamp}_${groupMap.length}');
        copy.groupId = groupMap[copy.groupId!];
      }
      copy.x = (copy.x + offset).clamp(0.0, math.max(0.0, maxX - copy.width)).toDouble();
      copy.y = (copy.y + offset).clamp(0.0, math.max(0.0, maxY - copy.height)).toDouble();
      copies.add(copy);
    }
    setState(() {
      design.layers.addAll(copies);
      selectedIds..clear()..addAll(copies.map((layer) => layer.id));
      selectedId = copies.isEmpty ? null : copies.last.id;
    });
  }

  void duplicateLayer() {
    final sourceIds = selectedIds.isNotEmpty ? selectedIds.toList() : (selectedLayer == null ? <String>[] : <String>[selectedLayer!.id]);
    if (sourceIds.isEmpty) return;
    recordUndo();
    final groupMap = <String, String>{};
    final copies = <CardLayer>[];
    for (final id in sourceIds) {
      final original = design.layers.firstWhere((x) => x.id == id);
      final copy = CardLayer.fromJson(original.toJson());
      copy.id = 'editor_' + DateTime.now().microsecondsSinceEpoch.toString() + '_' + copies.length.toString();
      if (copy.groupId != null) { groupMap.putIfAbsent(copy.groupId!, () => 'group_' + DateTime.now().microsecondsSinceEpoch.toString()); copy.groupId = groupMap[copy.groupId!]; }
      copy.x = (copy.x + 10).clamp(0.0, 330.0).toDouble();
      copy.y = (copy.y + 10).clamp(0.0, 330.0).toDouble();
      copies.add(copy);
    }
    setState(() {
      design.layers.addAll(copies);
      selectedIds..clear()..addAll(copies.map((x) => x.id));
      selectedId = copies.isEmpty ? null : copies.last.id;
    });
  }

  void reflectSelection({required bool horizontal}) {
    final items = design.layers
        .where((x) => selectedIds.contains(x.id) && x.isBack == showBack && !x.locked)
        .toList();
    if (items.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Reflect layout ke liye kam se kam 2 unlocked objects select karein.')),
      );
      return;
    }
    final minEdge = items.map((x) => horizontal ? x.x : x.y).reduce((a, b) => a < b ? a : b);
    final maxEdge = items.map((x) => horizontal ? x.x + x.width : x.y + x.height).reduce((a, b) => a > b ? a : b);
    final axisCenter = (minEdge + maxEdge) / 2;
    recordUndo();
    setState(() {
      for (final item in items) {
        if (horizontal) {
          item.x = (2 * axisCenter - item.x - item.width).clamp(0.0, (design.isHorizontal ? 344.0 : 216.0) - item.width).toDouble();
          item.rotation = -item.rotation;
        } else {
          item.y = (2 * axisCenter - item.y - item.height).clamp(0.0, (design.isHorizontal ? 216.0 : 344.0) - item.height).toDouble();
          item.rotation = -item.rotation;
        }
      }
    });
  }

  Set<String> _currentLayerSelectionIds() {
    return selectedIds.isNotEmpty
        ? selectedIds.toSet()
        : (selectedId == null ? <String>{} : <String>{selectedId!});
  }

  void reorderLayer(int direction) {
    final ids = _currentLayerSelectionIds();
    if (ids.isEmpty || direction == 0) return;
    final next = List<CardLayer>.from(design.layers);
    bool changed = false;
    if (direction > 0) {
      for (int i = next.length - 2; i >= 0; i--) {
        if (ids.contains(next[i].id) && !ids.contains(next[i + 1].id)) {
          final item = next.removeAt(i);
          next.insert(i + 1, item);
          changed = true;
        }
      }
    } else {
      for (int i = 1; i < next.length; i++) {
        if (ids.contains(next[i].id) && !ids.contains(next[i - 1].id)) {
          final item = next.removeAt(i);
          next.insert(i - 1, item);
          changed = true;
        }
      }
    }
    if (!changed) return;
    recordUndo();
    setState(() { design.layers..clear()..addAll(next); });
  }

  void reorderSelectionToEdge({required bool front}) {
    final ids = _currentLayerSelectionIds();
    if (ids.isEmpty) return;
    final selected = design.layers.where((x) => ids.contains(x.id)).toList();
    if (selected.isEmpty) return;
    final remaining = design.layers.where((x) => !ids.contains(x.id)).toList();
    final next = front ? <CardLayer>[...remaining, ...selected] : <CardLayer>[...selected, ...remaining];
    final beforeIds = design.layers.map((x) => x.id).join('|');
    if (next.map((x) => x.id).join('|') == beforeIds) return;
    recordUndo();
    setState(() { design.layers..clear()..addAll(next); });
  }

  Future<void> renameLayer(CardLayer layer) async {
    final controller = TextEditingController(
      text: layer.layerName.trim().isNotEmpty
          ? layer.layerName
          : (layer.type == 'text' && layer.text.trim().isNotEmpty
              ? layer.text
              : layer.type[0].toUpperCase() + layer.type.substring(1)),
    );
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename layer'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 48,
          decoration: const InputDecoration(labelText: 'Layer name'),
          onSubmitted: (value) => Navigator.pop(ctx, value.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.trim().isEmpty || !mounted) return;
    recordUndo();
    setState(() => layer.layerName = name.trim());
  }

  Widget tool(IconData icon, String label, VoidCallback action) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: InkWell(
      onTap: action,
      child: Container(
        width: 64, padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 3),
        decoration: BoxDecoration(color: const Color(0xFF1E293B), borderRadius: BorderRadius.circular(8), border: Border.all(color: Colors.white12)),
        child: Column(children: [Icon(icon, size: 21), const SizedBox(height: 4), Text(label, style: const TextStyle(fontSize: 9), textAlign: TextAlign.center)]),
      ),
    ),
  );

  Widget slider(String label, double value, double min, double max, ValueChanged<double> changed) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text(label, style: const TextStyle(fontSize: 11, color: Colors.white70)),
        Text(value.toStringAsFixed(1), style: const TextStyle(fontSize: 11, color: Colors.amber)),
      ]),
      Slider(value: value.clamp(min, max).toDouble(), min: min, max: max, onChangeStart: (_) => recordUndo(), onChanged: changed),
    ],
  );

  Widget colors(String label, int current, ValueChanged<int> onPick) {
    const palette = [0xFF0F172A,0xFFFFFFFF,0xFF1E3A8A,0xFF2563EB,0xFF0D9488,0xFF16A34A,0xFFDC2626,0xFFF59E0B,0xFF9333EA,0xFFEC4899,0xFF64748B,0xFF000000];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: const TextStyle(fontSize: 11, color: Colors.white70)),
      const SizedBox(height: 6),
      Wrap(spacing: 7, runSpacing: 7, children: [
        ...palette.map((c) => InkWell(
          onTap: () { recordUndo(); setState(() => onPick(c)); },
          child: Container(width: 23, height: 23, decoration: BoxDecoration(color: Color(c), shape: BoxShape.circle, border: Border.all(color: current == c ? Colors.amber : Colors.white38, width: current == c ? 2.5 : 1)),)
        )),
        OutlinedButton.icon(onPressed: () => pickCustomColor(label, current, onPick), icon: const Icon(Icons.colorize, size: 14), label: const Text('HEX / RGB')),
      ]),
    ]);
  }

  Widget inspector() {
    final baseW = design.isHorizontal ? 344.0 : 216.0;
    final baseH = design.isHorizontal ? 216.0 : 344.0;
    final l = selectedLayer;
    return Container(width: 300, color: const Color(0xFF111827), child: ListView(padding: const EdgeInsets.all(13), children: [
      const Text('OBJECT PROPERTIES', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.amber)),
      const SizedBox(height: 10),
      if (l == null)
        const Text('Select an object on the card or from Layers to edit it.', style: TextStyle(color: Colors.white60, fontSize: 12))
      else ...[
        Text(l.type.toUpperCase() + (l.isBack ? ' • BACK' : ' • FRONT'), style: const TextStyle(fontSize: 11, color: Colors.white70)),
        if (l.type == 'polygon' || l.type == 'star') ...[
          const SizedBox(height: 10),
          Row(children: [
            const Expanded(child: Text('VECTOR NODES', style: TextStyle(fontSize: 11, color: Colors.amber, fontWeight: FontWeight.bold))),
            TextButton.icon(
              onPressed: () => changeLayer((x) {
                if (x.customNodes.length >= 3) return;
                final bool star = x.type == 'star';
                final int count = star ? 10 : 6;
                x.customNodes = List<Offset>.generate(count, (i) {
                  final double radius = star && i.isOdd ? 0.23 : 0.48;
                  final double angle = -math.pi / 2 + (2 * math.pi * i / count);
                  return Offset((0.5 + math.cos(angle) * radius).clamp(0.02, 0.98).toDouble(), (0.5 + math.sin(angle) * radius).clamp(0.02, 0.98).toDouble());
                });
              }),
              icon: const Icon(Icons.edit, size: 14),
              label: Text(l.customNodes.length >= 3 ? 'Nodes enabled' : 'Enable node editing'),
            ),
          ]),
          if (l.customNodes.length >= 3) ...[
            Text('${l.customNodes.length} editable vertices • normalized 0–100%', style: const TextStyle(fontSize: 10, color: Colors.white54)),
            ...List.generate(l.customNodes.length, (i) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Node ${i + 1}', style: const TextStyle(fontSize: 10, color: Colors.white70)),
              slider('X', l.customNodes[i].dx, 0.0, 1.0, (v) => setState(() { l.customNodes[i] = Offset(v, l.customNodes[i].dy); })),
              slider('Y', l.customNodes[i].dy, 0.0, 1.0, (v) => setState(() { l.customNodes[i] = Offset(l.customNodes[i].dx, v); })),
            ])),
            OutlinedButton.icon(
              onPressed: () => changeLayer((x) => x.customNodes = <Offset>[]),
              icon: const Icon(Icons.restart_alt, size: 14),
              label: const Text('Reset to regular shape'),
            ),
          ] else
            const Text('Enable node editing to expose individual vertex controls. Existing polygon and star designs keep their original appearance until enabled.', style: TextStyle(fontSize: 10, color: Colors.white54)),
        ],
        if (l.type == 'freehand' || l.type == 'bezier') ...[
          const SizedBox(height: 8),
          slider(l.type == 'bezier' ? 'Pen stroke width' : 'Brush width', l.borderWidth, 0.5, 12, (v) => setState(() => l.borderWidth = v)),
          if (l.type == 'bezier') ...[
            SwitchListTile(dense: true, contentPadding: EdgeInsets.zero, title: const Text('Closed path', style: TextStyle(fontSize: 12)), value: l.closedPath, onChanged: (v) => changeLayer((x) => x.closedPath = v)),
            const Text('BEZIER TANGENT HANDLES', style: TextStyle(fontSize: 10, color: Colors.amber, fontWeight: FontWeight.bold)),
            ...List.generate(l.customNodes.length, (i) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Anchor ${i + 1} • incoming', style: const TextStyle(fontSize: 10, color: Colors.white70)),
              slider('In X', l.customInHandles.length == l.customNodes.length ? l.customInHandles[i].dx : 0.0, -0.5, 0.5, (v) => setState(() { while (l.customInHandles.length < l.customNodes.length) { l.customInHandles.add(Offset.zero); } l.customInHandles[i] = Offset(v, l.customInHandles[i].dy); })),
              slider('In Y', l.customInHandles.length == l.customNodes.length ? l.customInHandles[i].dy : 0.0, -0.5, 0.5, (v) => setState(() { while (l.customInHandles.length < l.customNodes.length) { l.customInHandles.add(Offset.zero); } l.customInHandles[i] = Offset(l.customInHandles[i].dx, v); })),
              Text('Anchor ${i + 1} • outgoing', style: const TextStyle(fontSize: 10, color: Colors.white70)),
              slider('Out X', l.customOutHandles.length == l.customNodes.length ? l.customOutHandles[i].dx : 0.0, -0.5, 0.5, (v) => setState(() { while (l.customOutHandles.length < l.customNodes.length) { l.customOutHandles.add(Offset.zero); } l.customOutHandles[i] = Offset(v, l.customOutHandles[i].dy); })),
              slider('Out Y', l.customOutHandles.length == l.customNodes.length ? l.customOutHandles[i].dy : 0.0, -0.5, 0.5, (v) => setState(() { while (l.customOutHandles.length < l.customNodes.length) { l.customOutHandles.add(Offset.zero); } l.customOutHandles[i] = Offset(l.customOutHandles[i].dx, v); })),
            ])),
          ],
          Text(l.type == 'bezier' ? 'Each anchor has independent incoming/outgoing curve controls. Drag anchors on canvas; fine-tune tangent X/Y here. Closed path joins the last anchor to the first.' : 'Brush color is controlled by Fill / Text color below. Smoothing is saved with the vector stroke and used in PDF export.', style: const TextStyle(fontSize: 10, color: Colors.white54)),
        ],
        if (l.type == 'image') ...[
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            value: l.imageFit,
            decoration: const InputDecoration(labelText: 'Image fit / crop', isDense: true),
            items: const [
              DropdownMenuItem(value: 'contain', child: Text('Fit — show full image')),
              DropdownMenuItem(value: 'cover', child: Text('Cover — center crop')),
              DropdownMenuItem(value: 'fill', child: Text('Fill — stretch to box')),
            ],
            onChanged: (v) { if (v != null) changeLayer((x) => x.imageFit = v); },
          ),
          DropdownButtonFormField<String>(
            value: l.imageMask,
            decoration: const InputDecoration(labelText: 'Clipping mask', isDense: true),
            items: const [
              DropdownMenuItem(value: 'rectangle', child: Text('Rectangle')),
              DropdownMenuItem(value: 'rounded', child: Text('Rounded corners')),
              DropdownMenuItem(value: 'circle', child: Text('Circle / Oval')),
            ],
            onChanged: (v) { if (v != null) changeLayer((x) => x.imageMask = v); },
          ),
          if (l.imageMask == 'rounded') slider('Mask corner radius', l.borderRadius, 0, 40, (v) => setState(() => l.borderRadius = v)),
          const Text('Image clipping is applied in the live canvas and PDF export. Crop position remains editable.', style: TextStyle(fontSize: 10, color: Colors.white54)),
          slider('Crop horizontal', l.imageCropX, 0, 1, (v) => setState(() => l.imageCropX = v)),
          slider('Crop vertical', l.imageCropY, 0, 1, (v) => setState(() => l.imageCropY = v)),
          const SizedBox(height: 10),
          slider('Brightness', l.imageBrightness, 0.5, 1.5, (v) => setState(() => l.imageBrightness = v)),
          slider('Contrast', l.imageContrast, 0.0, 2.0, (v) => setState(() => l.imageContrast = v)),
          slider('Saturation', l.imageSaturation, 0.0, 2.0, (v) => setState(() => l.imageSaturation = v)),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Grayscale', style: TextStyle(fontSize: 12)),
            value: l.imageGrayscale,
            onChanged: (v) { recordUndo(); setState(() => l.imageGrayscale = v); },
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () {
                recordUndo();
                setState(() {
                  l.imageBrightness = 1.0;
                  l.imageContrast = 1.0;
                  l.imageSaturation = 1.0;
                  l.imageGrayscale = false;
                });
              },
              icon: const Icon(Icons.restart_alt, size: 16),
              label: const Text('Reset adjustments'),
            ),
          ),
        ],
        if (l.type == 'text') ...[
          const SizedBox(height: 8),
          TextFormField(key: ValueKey('editor_' + l.id), initialValue: l.text, minLines: 1, maxLines: 3,
            decoration: const InputDecoration(labelText: 'Text content', isDense: true, border: OutlineInputBorder()),
            onChanged: (v) { recordUndo(); setState(() => l.text = v); }),
          slider('Font size', l.fontSize, 5, 34, (v) => setState(() => l.fontSize = v)),
          slider('Letter spacing', l.letterSpacing, -2, 10, (v) => setState(() => l.letterSpacing = v)),
          slider('Line spacing', l.lineSpacing, 0.5, 3, (v) => setState(() => l.lineSpacing = v)),
          SwitchListTile(dense: true, contentPadding: EdgeInsets.zero, title: const Text('Auto-fit text to box', style: TextStyle(fontSize: 12)), value: l.textAutoFit, onChanged: (v) => changeLayer((x) => x.textAutoFit = v)),
          DropdownButtonFormField<String>(
            value: AppFonts.families.contains(l.fontFamily) ? l.fontFamily : (AppFonts.families.contains(design.fontFamily) ? design.fontFamily : 'Poppins'),
            decoration: const InputDecoration(labelText: 'Object font family', isDense: true),
            items: AppFonts.families.map((f) => DropdownMenuItem(value: f, child: Text(f, style: const TextStyle(fontSize: 12)))).toList(),
            onChanged: (v) { if (v != null) changeLayer((x) => x.fontFamily = v); },
          ),
          SwitchListTile(dense: true, contentPadding: EdgeInsets.zero, title: const Text('Bold', style: TextStyle(fontSize: 12)), value: l.bold, onChanged: (v) => changeLayer((x) => x.bold = v)),
          SwitchListTile(dense: true, contentPadding: EdgeInsets.zero, title: const Text('Italic', style: TextStyle(fontSize: 12)), value: l.italic, onChanged: (v) => changeLayer((x) => x.italic = v)),
          SwitchListTile(dense: true, contentPadding: EdgeInsets.zero, title: const Text('Underline', style: TextStyle(fontSize: 12)), value: l.underline, onChanged: (v) => changeLayer((x) => x.underline = v)),
          DropdownButtonFormField<String>(value: l.textAlign, decoration: const InputDecoration(labelText: 'Text alignment', isDense: true),
            items: const [DropdownMenuItem(value: 'left', child: Text('Left')), DropdownMenuItem(value: 'center', child: Text('Center')), DropdownMenuItem(value: 'right', child: Text('Right'))],
            onChanged: (v) { if (v != null) changeLayer((x) => x.textAlign = v); }),
        ],
        SwitchListTile(dense: true, contentPadding: EdgeInsets.zero, title: const Text('Lock aspect ratio', style: TextStyle(fontSize: 12)), value: l.lockAspectRatio, onChanged: (v) => changeLayer((x) => x.lockAspectRatio = v)),
        Wrap(spacing: 8, runSpacing: 8, children: [
          numberField('X position', l.x, (v) => l.x = v.clamp(0, baseW)),
          numberField('Y position', l.y, (v) => l.y = v.clamp(0, baseH)),
          numberField('Width', l.width, (v) => l.width = v.clamp(8, baseW)),
          numberField('Height', l.height, (v) => l.height = v.clamp(2, baseH)),
        ]),
        const SizedBox(height: 8),
        Wrap(spacing: 4, children: [
          IconButton(tooltip: 'Align left', onPressed: () => alignLayer('left'), icon: const Icon(Icons.align_horizontal_left)),
          IconButton(tooltip: 'Center horizontally', onPressed: () => alignLayer('center'), icon: const Icon(Icons.align_horizontal_center)),
          IconButton(tooltip: 'Align right', onPressed: () => alignLayer('right'), icon: const Icon(Icons.align_horizontal_right)),
          IconButton(tooltip: 'Align top', onPressed: () => alignLayer('top'), icon: const Icon(Icons.vertical_align_top)),
          IconButton(tooltip: 'Center vertically', onPressed: () => alignLayer('middle'), icon: const Icon(Icons.vertical_align_center)),
          IconButton(tooltip: 'Align bottom', onPressed: () => alignLayer('bottom'), icon: const Icon(Icons.vertical_align_bottom)),
          IconButton(tooltip: 'Distribute horizontally (3+ objects)', onPressed: () => distributeLayers(horizontal: true), icon: const Icon(Icons.swap_horiz)),
          IconButton(tooltip: 'Distribute vertically (3+ objects)', onPressed: () => distributeLayers(horizontal: false), icon: const Icon(Icons.swap_vert)),
        ]),
        slider('Rotation', l.rotation, -180, 180, (v) => setState(() => l.rotation = v)),
        slider('Opacity', l.opacity, 0.05, 1, (v) => setState(() => l.opacity = v)),
        if (l.type == 'rect' || l.type == 'circle' || l.type == 'polygon' || l.type == 'star' || (l.type == 'bezier' && l.closedPath)) ...[
          slider('Shadow blur', l.shadowBlur, 0, 30, (v) => changeLayer((x) => x.shadowBlur = v)),
          slider('Shadow X offset', l.shadowOffsetX, -30, 30, (v) => changeLayer((x) => x.shadowOffsetX = v)),
          slider('Shadow Y offset', l.shadowOffsetY, -30, 30, (v) => changeLayer((x) => x.shadowOffsetY = v)),
          colors('Shadow color', l.shadowColor, (c) => changeLayer((x) => x.shadowColor = c)),
        ],
        const Divider(color: Colors.white12),
        colors('Fill / Text color', l.color, (c) => l.color = c),
        if (l.type == 'rect' || l.type == 'circle' || l.type == 'polygon' || l.type == 'star')
          slider('Fill transparency', l.fillOpacity, 0.0, 1.0, (v) => changeLayer((x) => x.fillOpacity = v)),
        if (l.type == 'rect' || l.type == 'circle' || l.type == 'polygon' || l.type == 'star') ...[
          SwitchListTile(dense: true, contentPadding: EdgeInsets.zero, title: const Text('Gradient fill', style: TextStyle(fontSize: 12)), value: l.gradientEnabled, onChanged: (v) => changeLayer((x) => x.gradientEnabled = v)),
          if (l.gradientEnabled) ...[
            colors('Gradient end color', l.gradientColor, (c) => l.gradientColor = c),
            DropdownButtonFormField<String>(value: l.gradientRadial ? 'radial' : (l.gradientVertical ? 'vertical' : 'horizontal'), decoration: const InputDecoration(labelText: 'Gradient type', isDense: true), items: const [DropdownMenuItem(value: 'horizontal', child: Text('Linear — horizontal')), DropdownMenuItem(value: 'vertical', child: Text('Linear — vertical')), DropdownMenuItem(value: 'radial', child: Text('Radial'))], onChanged: (v) { if (v != null) changeLayer((x) { x.gradientRadial = v == 'radial'; if (v == 'vertical') x.gradientVertical = true; if (v == 'horizontal') x.gradientVertical = false; }); }),
          ],
        ],
        if (l.type == 'rect' || l.type == 'circle' || l.type == 'polygon' || l.type == 'star' || (l.type == 'bezier' && l.closedPath)) ...[
          slider('Border thickness', l.borderWidth, 0, 10, (v) => setState(() => l.borderWidth = v)),
          colors('Border color', l.borderColor, (c) => l.borderColor = c),
          DropdownButtonFormField<String>(value: l.strokeDash, decoration: const InputDecoration(labelText: 'Stroke pattern', isDense: true), items: const [DropdownMenuItem(value: 'solid', child: Text('Solid')), DropdownMenuItem(value: 'dashed', child: Text('Dashed')), DropdownMenuItem(value: 'dotted', child: Text('Dotted'))], onChanged: (v) { if (v != null) changeLayer((x) => x.strokeDash = v); }),
          DropdownButtonFormField<String>(value: l.strokeCap, decoration: const InputDecoration(labelText: 'Stroke cap', isDense: true), items: const [DropdownMenuItem(value: 'butt', child: Text('Butt')), DropdownMenuItem(value: 'round', child: Text('Round')), DropdownMenuItem(value: 'square', child: Text('Square'))], onChanged: (v) { if (v != null) changeLayer((x) => x.strokeCap = v); }),
          DropdownButtonFormField<String>(value: l.strokeJoin, decoration: const InputDecoration(labelText: 'Stroke join', isDense: true), items: const [DropdownMenuItem(value: 'miter', child: Text('Miter')), DropdownMenuItem(value: 'round', child: Text('Round')), DropdownMenuItem(value: 'bevel', child: Text('Bevel'))], onChanged: (v) { if (v != null) changeLayer((x) => x.strokeJoin = v); }),
           if (l.type == 'rect' || l.type == 'circle' || l.type == 'polygon' || l.type == 'star' || (l.type == 'bezier' && l.closedPath)) DropdownButtonFormField<String>(value: l.strokeAlignment, decoration: const InputDecoration(labelText: 'Stroke alignment', isDense: true), items: const [DropdownMenuItem(value: 'inside', child: Text('Inside')), DropdownMenuItem(value: 'center', child: Text('Center')), DropdownMenuItem(value: 'outside', child: Text('Outside'))], onChanged: (v) { if (v != null) changeLayer((x) => x.strokeAlignment = v); }),
        ],
        const SizedBox(height: 10),
        Wrap(spacing: 5, runSpacing: 5, children: [
          OutlinedButton.icon(onPressed: duplicateLayer, icon: const Icon(Icons.copy, size: 14), label: const Text('Duplicate')),
          OutlinedButton.icon(onPressed: () => reflectSelection(horizontal: true), icon: const Icon(Icons.flip, size: 14), label: const Text('Reflect H')),
          OutlinedButton.icon(onPressed: () => reflectSelection(horizontal: false), icon: const Icon(Icons.flip, size: 14), label: const Text('Reflect V')),
          OutlinedButton.icon(onPressed: () => reorderLayer(1), icon: const Icon(Icons.arrow_upward, size: 14), label: const Text('Forward')),
          OutlinedButton.icon(onPressed: () => reorderLayer(-1), icon: const Icon(Icons.arrow_downward, size: 14), label: const Text('Backward')),
          OutlinedButton.icon(onPressed: () => reorderSelectionToEdge(front: true), icon: const Icon(Icons.vertical_align_top, size: 14), label: const Text('To Front')),
          OutlinedButton.icon(onPressed: () => reorderSelectionToEdge(front: false), icon: const Icon(Icons.vertical_align_bottom, size: 14), label: const Text('To Back')),
          OutlinedButton.icon(onPressed: () => changeLayer((x) => x.isBack = !x.isBack), icon: const Icon(Icons.swap_horiz, size: 14), label: const Text('Move side')),
          OutlinedButton.icon(onPressed: deleteLayer, icon: const Icon(Icons.delete_outline, size: 14), label: const Text('Delete')),
        ]),
      ],
      const Divider(color: Colors.white12, height: 28),
      const Text('LAYERS', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.amber)),
      const Text('Ctrl-click to multi-select • Group / Ungroup from toolbar', style: TextStyle(fontSize: 10, color: Colors.white54)),
      const SizedBox(height: 6),
      ...design.layers.where((x) => x.isBack == showBack).toList().reversed.map((x) => Card(
        color: x.id == selectedId ? const Color(0xFF263B66) : const Color(0xFF1E293B),
        child: ListTile(dense: true, leading: Icon(x.type == 'text' ? Icons.title : x.type == 'image' ? Icons.image : x.type == 'circle' ? Icons.circle_outlined : x.type == 'polygon' ? Icons.hexagon_outlined : x.type == 'star' ? Icons.star_outline : x.type == 'line' ? Icons.horizontal_rule : Icons.crop_square, size: 18),
          title: Text(x.layerName.trim().isNotEmpty ? x.layerName : (x.type == 'text' ? x.text : x.type.toUpperCase()), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
          subtitle: Text(x.type.toUpperCase(), style: const TextStyle(fontSize: 9, color: Colors.white54)),
          onTap: () => selectLayer(x.id),
          onLongPress: () => renameLayer(x),
          trailing: SizedBox(width: 112, child: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(tooltip: 'Rename layer', visualDensity: VisualDensity.compact, onPressed: () => renameLayer(x), icon: const Icon(Icons.drive_file_rename_outline, size: 16)),
            IconButton(tooltip: x.visible ? 'Hide layer' : 'Show layer', visualDensity: VisualDensity.compact, onPressed: () { recordUndo(); setState(() => x.visible = !x.visible); }, icon: Icon(x.visible ? Icons.visibility : Icons.visibility_off, size: 16)),
            IconButton(tooltip: x.locked ? 'Unlock layer' : 'Lock layer', visualDensity: VisualDensity.compact, onPressed: () { recordUndo(); setState(() => x.locked = !x.locked); }, icon: Icon(x.locked ? Icons.lock : Icons.lock_open, size: 16)),
          ])),
      ))),
    ]));
  }

  KeyEventResult handleEditorKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final control = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
    final shift = HardwareKeyboard.instance.isShiftPressed;

    if (control && key == LogicalKeyboardKey.keyC) { copySelection(); return KeyEventResult.handled; }
    if (control && key == LogicalKeyboardKey.keyV) { pasteSelection(); return KeyEventResult.handled; }
    if (control && key == LogicalKeyboardKey.keyZ) { undo(); return KeyEventResult.handled; }
    if (control && key == LogicalKeyboardKey.keyY) { redo(); return KeyEventResult.handled; }
    if (control && key == LogicalKeyboardKey.keyD) { duplicateLayer(); return KeyEventResult.handled; }
    if (control && key == LogicalKeyboardKey.keyG) {
      if (shift) { ungroupSelection(); } else { groupSelection(); }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      setState(() { selectedId = null; selectedIds.clear(); });
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.delete || key == LogicalKeyboardKey.backspace) {
      deleteLayer();
      return KeyEventResult.handled;
    }

    double dx = 0, dy = 0;
    final step = shift ? 10.0 : 1.0;
    if (key == LogicalKeyboardKey.arrowLeft) dx = -step;
    if (key == LogicalKeyboardKey.arrowRight) dx = step;
    if (key == LogicalKeyboardKey.arrowUp) dy = -step;
    if (key == LogicalKeyboardKey.arrowDown) dy = step;
    if (dx == 0 && dy == 0) return KeyEventResult.ignored;

    final ids = selectedIds.isNotEmpty ? selectedIds.toList() : (selectedId == null ? <String>[] : <String>[selectedId!]);
    if (ids.isEmpty) return KeyEventResult.ignored;
    recordUndo();
    setState(() {
      for (final id in ids) {
        final layer = design.layers.firstWhere((x) => x.id == id);
        if (layer.locked || layer.isBack != showBack) continue;
        var nx = layer.x + dx;
        var ny = layer.y + dy;
        if (snapToGrid) { nx = (nx / 5).round() * 5.0; ny = (ny / 5).round() * 5.0; }
        layer.x = nx.clamp(0.0, design.isHorizontal ? 344.0 : 216.0).toDouble();
        layer.y = ny.clamp(0.0, design.isHorizontal ? 216.0 : 344.0).toDouble();
      }
    });
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final horizontal = design.isHorizontal;
    final baseW = horizontal ? 344.0 : 216.0;
    final baseH = horizontal ? 216.0 : 344.0;
    return Focus(
      onKeyEvent: handleEditorKeyEvent,
      child: Scaffold(
      backgroundColor: const Color(0xFF090E1A),
      appBar: AppBar(backgroundColor: const Color(0xFF111827), title: const Text('CardNova PRO • Design Editor', style: TextStyle(fontSize: 16)),
        actions: [
          IconButton(tooltip: 'Undo', onPressed: undoStack.isEmpty ? null : undo, icon: const Icon(Icons.undo)),
          IconButton(tooltip: 'Redo', onPressed: redoStack.isEmpty ? null : redo, icon: const Icon(Icons.redo)),
          const SizedBox(width: 8),
          FilledButton.icon(onPressed: saveCopy, icon: const Icon(Icons.save_as, size: 17), label: const Text('Save as New Design')),
          const SizedBox(width: 12),
        ]),
      body: ScrollConfiguration(behavior: const MaterialScrollBehavior().copyWith(dragDevices: {PointerDeviceKind.touch, PointerDeviceKind.mouse, PointerDeviceKind.trackpad}), child: Row(children: [
        Container(width: 78, color: const Color(0xFF111827), padding: const EdgeInsets.all(7), child: SingleChildScrollView(child: Column(children: [
          tool(Icons.mouse, 'Select', () => setState(() { handPanMode = false; selectedId = null; selectedIds.clear(); })),
          tool(Icons.pan_tool_alt, 'Hand / Pan', () => setState(() { handPanMode = !handPanMode; freehandMode = false; penMode = false; })),
          tool(Icons.title, 'Text', () => addLayer('text')),
          tool(Icons.crop_square, 'Rectangle', () => addLayer('rect')),
          tool(Icons.circle_outlined, 'Circle', () => addLayer('circle')),
          tool(Icons.hexagon_outlined, 'Polygon', () => addLayer('polygon')),
          tool(Icons.star_outline, 'Star', () => addLayer('star')),
          tool(Icons.edit, 'Pencil', () => setState(() { freehandMode = !freehandMode; penMode = false; penDraft.clear(); freehandDraft.clear(); selectedId = null; selectedIds.clear(); })),
          tool(Icons.timeline, 'Pen', () => setState(() { penMode = !penMode; freehandMode = false; freehandDraft.clear(); penDraft.clear(); penClosedDraft = false; selectedId = null; selectedIds.clear(); })),
          if (penMode) ...[
            tool(penClosedDraft ? Icons.check_box : Icons.check_box_outline_blank, 'Close path', () => setState(() => penClosedDraft = !penClosedDraft)),
            tool(Icons.check, 'Finish', () => finishPen(baseW, baseH)),
            tool(Icons.close, 'Cancel', () => setState(() { penMode = false; penDraft.clear(); penClosedDraft = false; })),
          ],
          tool(Icons.horizontal_rule, 'Line', () => addLayer('line')),
          tool(Icons.image_outlined, 'Image', addImage),
          tool(Icons.group_work, 'Group', groupSelection),
          tool(Icons.workspaces_outline, 'Ungroup', ungroupSelection),
        ]))),
        Expanded(child: Column(children: [
          Container(height: 48, color: const Color(0xFF0F172A), padding: const EdgeInsets.symmetric(horizontal: 14), child: Row(children: [
            const Icon(Icons.badge_outlined, size: 18, color: Colors.amber),
            const SizedBox(width: 8),
            Text(horizontal ? 'HORIZONTAL ID CARD' : 'VERTICAL ID CARD', style: const TextStyle(fontSize: 11, color: Colors.white70, fontWeight: FontWeight.bold)),
            const Spacer(),
            IconButton(tooltip: 'Toggle grid', onPressed: () => setState(() => showGrid = !showGrid), icon: Icon(Icons.grid_on, color: showGrid ? Colors.amber : Colors.white54)),
            IconButton(tooltip: 'Toggle rulers', onPressed: () => setState(() => showRulers = !showRulers), icon: Icon(Icons.straighten, color: showRulers ? Colors.amber : Colors.white54)),
            IconButton(tooltip: 'Smart guides and alignment snap', onPressed: () => setState(() { smartGuides = !smartGuides; smartVerticalGuides.clear(); smartHorizontalGuides.clear(); }), icon: Icon(Icons.align_horizontal_center, color: smartGuides ? Colors.amber : Colors.white54)),
            IconButton(tooltip: 'Snap to grid', onPressed: () => setState(() => snapToGrid = !snapToGrid), icon: Icon(Icons.grid_4x4, color: snapToGrid ? Colors.amber : Colors.white54)),
            IconButton(tooltip: 'Fit page', onPressed: () { setState(() => canvasZoom = _fitPageZoom); WidgetsBinding.instance.addPostFrameCallback((_) { if (_canvasHorizontalController.hasClients) _canvasHorizontalController.jumpTo(0); if (_canvasVerticalController.hasClients) _canvasVerticalController.jumpTo(0); }); }, icon: const Icon(Icons.fit_screen, size: 17)),
            IconButton(tooltip: 'Zoom to selection', onPressed: () {
              final targets = design.layers.where((x) => (selectedIds.contains(x.id) || x.id == selectedId) && x.isBack == showBack).toList();
              if (targets.isEmpty) { ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Select one or more objects first.'))); return; }
              var left = targets.first.x, top = targets.first.y;
              var right = targets.first.x + targets.first.width, bottom = targets.first.y + targets.first.height;
              for (final item in targets.skip(1)) { left = math.min(left, item.x).toDouble(); top = math.min(top, item.y).toDouble(); right = math.max(right, item.x + item.width).toDouble(); bottom = math.max(bottom, item.y + item.height).toDouble(); }
              final boundsW = math.max(1.0, right - left), boundsH = math.max(1.0, bottom - top);
              final availableW = math.max(120.0, _canvasViewportSize.width - 72.0);
              final availableH = math.max(160.0, _canvasViewportSize.height - 100.0);
              final selectionScale = math.min(math.max(180.0, _canvasViewportSize.height - 36.0), 610.0) / baseH;
              final nextZoom = math.min(2.0, math.max(0.5, math.min(availableW / (boundsW * selectionScale), availableH / (boundsH * selectionScale)) * 0.82)).toDouble();
              setState(() => canvasZoom = nextZoom);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) return;
                final centerX = (left + right) / 2.0;
                final centerY = (top + bottom) / 2.0;
                final scaleNow = (math.min(math.max(180.0, _canvasViewportSize.height - 36.0), 610.0) * canvasZoom) / baseH;
                final contentCenterX = math.max(_canvasViewportSize.width, baseW * scaleNow + 56.0) / 2.0;
                final contentCenterY = math.max(_canvasViewportSize.height, (math.min(math.max(180.0, _canvasViewportSize.height - 36.0), 610.0) * canvasZoom) + 72.0) / 2.0;
                final targetX = (contentCenterX + (centerX - baseW / 2.0) * scaleNow - _canvasViewportSize.width / 2.0).clamp(0.0, _canvasHorizontalController.hasClients ? _canvasHorizontalController.position.maxScrollExtent : 0.0).toDouble();
                final targetY = (contentCenterY + (centerY - baseH / 2.0) * scaleNow - _canvasViewportSize.height / 2.0).clamp(0.0, _canvasVerticalController.hasClients ? _canvasVerticalController.position.maxScrollExtent : 0.0).toDouble();
                if (_canvasHorizontalController.hasClients) _canvasHorizontalController.animateTo(targetX, duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
                if (_canvasVerticalController.hasClients) _canvasVerticalController.animateTo(targetY, duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
              });
            }, icon: const Icon(Icons.center_focus_strong, size: 17)),
            IconButton(tooltip: 'Zoom out', onPressed: () => setState(() => canvasZoom = (canvasZoom - 0.1).clamp(0.5, 2.0)), icon: const Icon(Icons.zoom_out, size: 18)),
            Text('${(canvasZoom * 100).round()}%', style: const TextStyle(fontSize: 10, color: Colors.white70)),
            IconButton(tooltip: 'Zoom in', onPressed: () => setState(() => canvasZoom = (canvasZoom + 0.1).clamp(0.5, 2.0)), icon: const Icon(Icons.zoom_in, size: 18)),
            IconButton(tooltip: 'Copy selected objects (Ctrl+C)', onPressed: copySelection, icon: const Icon(Icons.copy, size: 17)),
            IconButton(tooltip: 'Paste objects (Ctrl+V)', onPressed: pasteSelection, icon: const Icon(Icons.content_paste, size: 17)),
            SegmentedButton<bool>(segments: const [ButtonSegment(value: false, label: Text('Front')), ButtonSegment(value: true, label: Text('Back'))], selected: {showBack}, onSelectionChanged: (v) => setState(() => showBack = v.first), showSelectedIcon: false),
            const SizedBox(width: 12),
            Text(design.layers.length.toString() + ' objects • ' + selectedIds.length.toString() + ' selected', style: const TextStyle(fontSize: 11, color: Colors.white60)),
          ])),
          Expanded(child: LayoutBuilder(builder: (context, c) {
            _canvasViewportSize = Size(c.maxWidth, c.maxHeight);
            final fitHeight = math.min(math.max(180.0, c.maxHeight - 36), 610.0).toDouble();
            _fitPageZoom = math.min(1.0, math.min(math.max(180.0, c.maxHeight - 100.0) / fitHeight, math.max(120.0, c.maxWidth - 100.0) / (baseW * (fitHeight / baseH)))).clamp(0.5, 1.0).toDouble();
            final displayH = fitHeight * canvasZoom;
            final scale = displayH / baseH;
            final canvasWidth = baseW * scale;
            final viewportWidth = math.max(c.maxWidth, canvasWidth + 56).toDouble();
            final viewportHeight = math.max(c.maxHeight, displayH + 72).toDouble();
            return SingleChildScrollView(
              controller: _canvasHorizontalController,
              scrollDirection: Axis.horizontal,
              child: SizedBox(width: viewportWidth, height: viewportHeight,
                child: SingleChildScrollView(
                  controller: _canvasVerticalController,
                  scrollDirection: Axis.vertical,
                  child: SizedBox(width: viewportWidth, height: viewportHeight,
                    child: Center(child: Container(padding: const EdgeInsets.all(18), decoration: BoxDecoration(color: const Color(0xFF151E2E), borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.white12)),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Column(mainAxisSize: MainAxisSize.min, children: [
                  if (showRulers) SizedBox(width: baseW * scale, height: 18, child: CustomPaint(painter: _EditorRulerPainter(baseW))),
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    if (showRulers) SizedBox(width: 18, height: displayH, child: CustomPaint(painter: _EditorRulerPainter(baseH, vertical: true))),
                    SizedBox(width: baseW * scale, height: displayH, child: Stack(children: [
                  IgnorePointer(ignoring: handPanMode, child: LiveIdCardView(
                  student: widget.sampleStudent, design: design, showBack: showBack, selectedLayerId: selectedId, selectedLayerIds: selectedIds,
                  onSelectLayer: selectLayer,
                  onDragLayer: (id, dx, dy) {
                    final i = design.layers.indexWhere((x) => x.id == id);
                    if (i < 0) return;
                    final movingIds = selectedIds.contains(id) ? selectedIds.toList() : <String>[id];
                    setState(() {
                      selectedId = id;
                      selectedIds..clear()..addAll(movingIds);
                      for (final movingId in movingIds) {
                        final layer = design.layers.firstWhere((x) => x.id == movingId);
                        if (layer.locked) continue;
                        var nx = layer.x + dx / scale;
                        var ny = layer.y + dy / scale;
                        if (snapToGrid) { nx = (nx / 5).round() * 5.0; ny = (ny / 5).round() * 5.0; }
                        if (smartGuides && movingId == id) {
                          double bestDx = 5.0, bestDy = 5.0;
                          double? guideX, guideY;
                          final movingSet = movingIds.toSet();
                          final candidateX = nx;
                          final candidateY = ny;
                          final ownXs = <double>[candidateX, candidateX + layer.width / 2, candidateX + layer.width];
                          final ownYs = <double>[candidateY, candidateY + layer.height / 2, candidateY + layer.height];
                          for (final peer in design.layers.where((p) => p.visible && p.isBack == showBack && !p.locked && !movingSet.contains(p.id))) {
                            final peerXs = <double>[peer.x, peer.x + peer.width / 2, peer.x + peer.width];
                            final peerYs = <double>[peer.y, peer.y + peer.height / 2, peer.y + peer.height];
                            for (final own in ownXs) {
                              for (final target in peerXs) {
                                final delta = target - own;
                                if (delta.abs() < bestDx) { bestDx = delta.abs(); guideX = target; }
                              }
                            }
                            for (final own in ownYs) {
                              for (final target in peerYs) {
                                final delta = target - own;
                                if (delta.abs() < bestDy) { bestDy = delta.abs(); guideY = target; }
                              }
                            }
                          }
                          final snappedGuideX = guideX;
                          final snappedGuideY = guideY;
                          if (snappedGuideX != null) {
                            final nearestOwnX = ownXs.reduce((a, b) =>
                                (a - snappedGuideX).abs() < (b - snappedGuideX).abs() ? a : b);
                            nx = candidateX + (snappedGuideX - nearestOwnX);
                          }
                          if (snappedGuideY != null) {
                            final nearestOwnY = ownYs.reduce((a, b) =>
                                (a - snappedGuideY).abs() < (b - snappedGuideY).abs() ? a : b);
                            ny = candidateY + (snappedGuideY - nearestOwnY);
                          }
                          smartVerticalGuides = guideX == null ? <double>[] : <double>[guideX];
                          smartHorizontalGuides = guideY == null ? <double>[] : <double>[guideY];
                        } else { smartVerticalGuides.clear(); smartHorizontalGuides.clear(); }
                        layer.x = nx.clamp(0.0, baseW).toDouble();
                        layer.y = ny.clamp(0.0, baseH).toDouble();
                      }
                    });
                  },
                  onNodeEditStart: (id) { recordUndo(); },
                  onNodeDrag: (id, nodeIndex, dx, dy) {
                    final layer = design.layers.firstWhere((x) => x.id == id, orElse: () => design.layers.first);
                    if (layer.id != id || nodeIndex < 0 || nodeIndex >= layer.customNodes.length) return;
                    setState(() {
                      selectedId = id;
                      selectedIds..clear()..add(id);
                      final old = layer.customNodes[nodeIndex];
                      layer.customNodes[nodeIndex] = Offset(
                        (old.dx + dx / (scale * layer.width)).clamp(0.0, 1.0).toDouble(),
                        (old.dy + dy / (scale * layer.height)).clamp(0.0, 1.0).toDouble(),
                      );
                    });
                  },
                  onTangentDrag: (id, nodeIndex, incoming, dx, dy) {
                    final layer = design.layers.firstWhere((x) => x.id == id, orElse: () => design.layers.first);
                    if (layer.id != id || nodeIndex < 0 || nodeIndex >= layer.customNodes.length) return;
                    setState(() {
                      selectedId = id;
                      selectedIds..clear()..add(id);
                      final handles = incoming ? layer.customInHandles : layer.customOutHandles;
                      if (handles.length != layer.customNodes.length) return;
                      final old = handles[nodeIndex];
                      handles[nodeIndex] = Offset(
                        (old.dx + dx / (scale * layer.width)).clamp(-1.0, 1.0).toDouble(),
                        (old.dy + dy / (scale * layer.height)).clamp(-1.0, 1.0).toDouble(),
                      );
                    });
                  },
                  onResizeLayer: (id, dx, dy) {
                    final i = design.layers.indexWhere((x) => x.id == id);
                    if (i < 0) return;
                    setState(() {
                      selectedId = id;
                      final layer = design.layers[i];
                      final oldWidth = layer.width;
                      final oldHeight = layer.height;
                      final nextWidth = (oldWidth + dx / scale).clamp(8.0, baseW).toDouble();
                      if (layer.lockAspectRatio && oldWidth > 0 && oldHeight > 0) {
                        final ratio = oldHeight / oldWidth;
                        layer.width = nextWidth;
                        layer.height = (nextWidth * ratio).clamp(2.0, baseH).toDouble();
                      } else {
                        layer.width = nextWidth;
                        layer.height = (oldHeight + dy / scale).clamp(2.0, baseH).toDouble();
                      }
                    });
                  },
                ),
                  ),
                  if (freehandMode && !handPanMode)
                    Positioned.fill(child: GestureDetector(behavior: HitTestBehavior.opaque,
                      onPanStart: (d) => beginFreehand(d.localPosition, scale),
                      onPanUpdate: (d) => updateFreehand(d.localPosition, scale),
                      onPanEnd: (_) => finishFreehand(baseW, baseH),
                      child: CustomPaint(painter: _FreehandPreviewPainter(freehandDraft, scale, brushSmoothing)))),
                  if (penMode && !handPanMode)
                    Positioned.fill(child: GestureDetector(behavior: HitTestBehavior.opaque,
                      onTapUp: (d) => addPenPoint(d.localPosition, scale, baseW, baseH),
                      child: CustomPaint(painter: _FreehandPreviewPainter(penDraft, scale, 1.0)))),
                  if (showGrid)
                    IgnorePointer(child: CustomPaint(size: Size(baseW * scale, displayH), painter: _EditorGridPainter(baseW, baseH))),
                  if (smartGuides && (smartVerticalGuides.isNotEmpty || smartHorizontalGuides.isNotEmpty))
                    IgnorePointer(child: CustomPaint(size: Size(baseW * scale, displayH), painter: _EditorSmartGuidePainter(baseW, baseH, smartVerticalGuides, smartHorizontalGuides))),
                ])),
                  ]),
                ]),
                const SizedBox(height: 8),
                Text(penMode ? 'Pen Tool: tap to add anchor points, then press Finish. Select the path to drag anchors.' : 'Drag objects to move • Select an object to edit properties', style: const TextStyle(fontSize: 10, color: Colors.white54)),
              ]),
            ))),
                  ),
                ),
              );
          })),
        ])),
        inspector(),
      ])),
    ),
    );
  }
}


class _FreehandPreviewPainter extends CustomPainter {
  final List<Offset> points;
  final double scale;
  final double smoothing;
  const _FreehandPreviewPainter(this.points, this.scale, this.smoothing);
  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;
    final scaled = points.map((p) => Offset(p.dx * scale, p.dy * scale)).toList();
    final path = _editorFreehandPath(scaled, smoothing);
    canvas.drawPath(path, Paint()..color = const Color(0xFFFFC107)..style = PaintingStyle.stroke..strokeWidth = 2.5..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round);
  }
  @override
  bool shouldRepaint(covariant _FreehandPreviewPainter old) => points.length != old.points.length || points.toString() != old.points.toString() || scale != old.scale || smoothing != old.smoothing;
}

class _EditorRulerPainter extends CustomPainter {
  final double logicalLength;
  final bool vertical;
  _EditorRulerPainter(this.logicalLength, {this.vertical = false});
  @override
  void paint(Canvas canvas, Size size) {
    final bg = Paint()..color = const Color(0xFF202B3D);
    canvas.drawRect(Offset.zero & size, bg);
    final tick = Paint()..color = const Color(0xFF94A3B8)..strokeWidth = 0.7;
    final scale = (vertical ? size.height : size.width) / logicalLength;
    for (int value = 0; value <= logicalLength; value += 10) {
      final major = value % 20 == 0;
      final p = value * scale;
      if (vertical) {
        canvas.drawLine(Offset(size.width - (major ? 8 : 4), p), Offset(size.width, p), tick);
        if (major) {
          final tp = TextPainter(text: TextSpan(text: '$value', style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 8)), textDirection: TextDirection.ltr)..layout();
          tp.paint(canvas, Offset(0, (p - tp.height / 2).clamp(0.0, size.height - tp.height)));
        }
      } else {
        canvas.drawLine(Offset(p, size.height - (major ? 8 : 4)), Offset(p, size.height), tick);
        if (major) {
          final tp = TextPainter(text: TextSpan(text: '$value', style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 8)), textDirection: TextDirection.ltr)..layout();
          tp.paint(canvas, Offset((p + 2).clamp(0.0, size.width - tp.width), 0));
        }
      }
    }
  }
  @override
  bool shouldRepaint(covariant _EditorRulerPainter old) => old.logicalLength != logicalLength || old.vertical != vertical;
}

class _EditorSmartGuidePainter extends CustomPainter {
  final double cardWidth, cardHeight;
  final List<double> verticalGuides, horizontalGuides;
  _EditorSmartGuidePainter(this.cardWidth, this.cardHeight, this.verticalGuides, this.horizontalGuides);
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = const Color(0xFFFF4D8D)..strokeWidth = 1.0;
    final sx = size.width / cardWidth, sy = size.height / cardHeight;
    for (final x in verticalGuides) canvas.drawLine(Offset(x * sx, 0), Offset(x * sx, size.height), p);
    for (final y in horizontalGuides) canvas.drawLine(Offset(0, y * sy), Offset(size.width, y * sy), p);
  }
  @override
  bool shouldRepaint(covariant _EditorSmartGuidePainter old) => old.verticalGuides != verticalGuides || old.horizontalGuides != horizontalGuides || old.cardWidth != cardWidth || old.cardHeight != cardHeight;
}

class _EditorGridPainter extends CustomPainter {
  final double cardWidth;
  final double cardHeight;
  _EditorGridPainter(this.cardWidth, this.cardHeight);
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = const Color(0x337B8798)..strokeWidth = 0.5;
    final sx = size.width / cardWidth;
    final sy = size.height / cardHeight;
    for (double x = 0; x <= cardWidth; x += 10) canvas.drawLine(Offset(x * sx, 0), Offset(x * sx, size.height), p);
    for (double y = 0; y <= cardHeight; y += 10) canvas.drawLine(Offset(0, y * sy), Offset(size.width, y * sy), p);
  }
  @override
  bool shouldRepaint(covariant _EditorGridPainter old) => old.cardWidth != cardWidth || old.cardHeight != cardHeight;
}

// ======================= BULK PHOTO CANDIDATE HELPER =======================

class _PickedPhotoItem {
  final String path;
  final String name;
  const _PickedPhotoItem(this.path, this.name);
}

// ======================= MAIN SHELL =======================

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _textTokenInsertVersion = 0;
  int _tab = 0;
  bool _showBack = false;
  int _selectedIdx = 0;
  bool _autoAdvanceShoot = true;
  bool _missingPhotoOnly = false;
  bool _busy = false;
  String _busyText = '';
  String _searchQuery = '';
  String _exportClassFilter = 'ALL';

  bool _showProofWall = false;
  bool _dragPhotoMode = false;
  String? _selectedLayerId;
  final Set<String> _selectedStudentIds = {};
  String _appPin = '';
  bool _isAppLocked = false;
  String _enteredPin = '';
  String _pinError = '';
  String _deviceId = '';
  DateTime? _licenseExpiry;
  bool _licenseChecked = false;
  bool _isLicensed = false;
  bool _isClockTampered = false;
  String _licenseError = '';
  final TextEditingController _licenseInputCtrl = TextEditingController();
  List<Map<String, dynamic>> _savedTemplates = [];
  List<SchoolProject> _savedSchools = [];
  String _currentSchoolId = 'default_school';
  CardDesign _design = CardDesign();
  List<Student> _students = [
    Student(
      id: '1',
      rollNo: '101',
      name: 'Aarav Sharma',
      className: 'Class 10-A',
      fatherName: 'Rajesh Sharma',
      dob: '14/08/2011',
      mobile: '9826123456',
      bloodGroup: 'B+',
      address: 'Civil Lines, Jabalpur',
      pinCode: '482001',
    ),
    Student(
      id: '2',
      rollNo: '102',
      name: 'Ananya Verma',
      className: 'Class 10-A',
      fatherName: 'Suresh Verma',
      dob: '22/03/2011',
      mobile: '9425198765',
      bloodGroup: 'O+',
      address: 'Wright Town, Jabalpur',
      pinCode: '482002',
    ),
  ];

  final ImagePicker _picker = ImagePicker();

  @override
  void initState() {
    super.initState();
    _loadSavedData();
    _checkForUpdate();
  }

  bool get _isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  File? _validFile(String? path) {
    if (path == null || path.isEmpty) return null;
    final f = File(path);
    return f.existsSync() ? f : null;
  }

  Future<String?> _pickSingleImagePath(
    ImageSource source, {
    int imageQuality = 95,
    double? maxWidth,
  }) async {
    if (_isDesktop) {
      final res = await FilePicker.platform.pickFiles(type: FileType.image);
      return res?.files.single.path;
    }
    final XFile? file = await _picker.pickImage(
      source: source,
      imageQuality: imageQuality,
      maxWidth: maxWidth,
    );
    return file?.path;
  }

  Future<void> _openUpdateSettingsDialog() async {
    final prefs = await SharedPreferences.getInstance();
    bool autoUpdate = prefs.getBool('krishna_auto_update_v1') ?? true;
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.system_update_alt, color: Colors.amber),
              SizedBox(width: 8),
              Text('App Update Settings'),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Automatic update check'),
                subtitle: const Text(
                  'App khulte hi naya version check karegi aur available hone par update ka prompt degi.',
                ),
                value: autoUpdate,
                onChanged: (value) async {
                  setDialogState(() => autoUpdate = value);
                  await prefs.setBool('krishna_auto_update_v1', value);
                },
              ),
              const SizedBox(height: 8),
              const Text(
                'Android par install se pehle confirmation dena hoga. Windows par update package download karke existing app folder mein apply karna hoga.',
                style: TextStyle(fontSize: 12, color: Colors.white70),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
            FilledButton.icon(
              onPressed: () {
                Navigator.pop(dialogContext);
                _checkForUpdate(manual: true);
              },
              icon: const Icon(Icons.refresh),
              label: const Text('Check Now'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _checkForUpdate({bool manual = false}) async {
    final updatePrefs = await SharedPreferences.getInstance();
    final autoUpdateEnabled =
        updatePrefs.getBool('krishna_auto_update_v1') ?? true;
    if (!manual && !autoUpdateEnabled) return;
    if (kGithubRepo.isEmpty) {
      if (manual) _toast('Auto-update active hoga next GitHub build ke baad.');
      return;
    }
    try {
      final res = await http.get(
        Uri.parse('https://api.github.com/repos/$kGithubRepo/releases/latest'),
      );
      if (res.statusCode != 200) {
        if (manual) _toast('Abhi koi naya release nahi mila.');
        return;
      }

      final data = jsonDecode(res.body);
      final latestTag = (data['tag_name'] ?? '').toString();
      final assets = (data['assets'] as List?) ?? [];
      String? apkUrl;
      final wantedExt = _isDesktop ? '_Windows_PC.zip' : '.apk';
      for (final a in assets) {
        if (a['name'].toString().endsWith(wantedExt)) {
          apkUrl = a['browser_download_url']?.toString();
          break;
        }
      }

      final downloadUrl = apkUrl;
      if (latestTag.isNotEmpty &&
          latestTag != kCurrentBuildTag &&
          downloadUrl != null &&
          mounted) {
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.system_update, color: Colors.amber),
                SizedBox(width: 8),
                Text('New Update Available!'),
              ],
            ),
            content: Text(
              'CardNova PRO ka naya update ($latestTag) aa gaya hai.\n\nUpdate Now dabate hi naya version download hokar seedha install ho jayega (aapka student data safe rahega).',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Baad Me'),
              ),
              FilledButton.icon(
                icon: const Icon(Icons.download),
                label: const Text('Update Now'),
                onPressed: () {
                  Navigator.pop(ctx);
                  _downloadAndInstallApk(downloadUrl, latestTag);
                },
              ),
            ],
          ),
        );
      } else if (manual) {
        _toast('App pehle se latest version ($kCurrentBuildTag) par hai!');
      }
    } catch (_) {
      if (manual) _toast('Update check nahi ho paya (Internet check karein).');
    }
  }

  Future<void> _downloadAndInstallApk(String url, String tag) async {
    setState(() {
      _busy = true;
      _busyText = 'Downloading Update ($tag)...';
    });
    try {
      final res = await http.get(Uri.parse(url));
      if (res.statusCode == 200) {
        final dir = await getTemporaryDirectory();
        final apkFile = File('${dir.path}/krishna_update_$tag.${_isDesktop ? 'zip' : 'apk'}');
        await apkFile.writeAsBytes(res.bodyBytes);
        setState(() => _busy = false);
        await OpenFilex.open(apkFile.path);
      } else {
        setState(() => _busy = false);
        _toast('Download failed: ${res.statusCode}');
      }
    } catch (e) {
      setState(() => _busy = false);
      _toast('Update Error: $e');
    }
  }

  Future<void> _loadSavedData() async {
    final prefs = await SharedPreferences.getInstance();
    final dStr = prefs.getString('krishna_design_v2');
    final sStr = prefs.getString('krishna_students_v2');
    if (dStr != null) {
      final loaded = CardDesign.fromJson(jsonDecode(dStr));
      if (loaded.customFontPath != null && loaded.customFontPath!.isNotEmpty) {
        await AppFonts.loadCustomFontFile(loaded.customFontPath!, customName: loaded.fontFamily);
      }
      setState(() => _design = loaded);
    }
    if (sStr != null) {
      final list =
          (jsonDecode(sStr) as List).map((e) => Student.fromJson(e)).toList();
      if (list.isNotEmpty) {
        setState(() => _students = list);
      }
    }
    final schoolsStr = prefs.getString('krishna_saved_schools_v5');
    if (schoolsStr != null) {
      try {
        final list = (jsonDecode(schoolsStr) as List)
            .map((e) => SchoolProject.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        setState(() => _savedSchools = list);
      } catch (_) {}
    }
    final tplStr = prefs.getString('krishna_custom_templates_v9_3');
    if (tplStr != null) {
      try {
        final list = (jsonDecode(tplStr) as List).map((e) => Map<String, dynamic>.from(e)).toList();
        setState(() => _savedTemplates = list);
      } catch (_) {}
    }
    final savedPin = prefs.getString('krishna_app_pin_v9_6') ?? '';
    if (savedPin.length == 4) {
      setState(() {
        _appPin = savedPin;
        _isAppLocked = true;
      });
    }
    String devId = prefs.getString('krishna_device_id_v1') ?? '';
    if (devId.isEmpty) {
      devId = LicenseEngine.generateDeviceId();
      await prefs.setString('krishna_device_id_v1', devId);
    }
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final int lastSeenMs = prefs.getInt('krishna_last_seen_ms_v1') ?? 0;
    bool clockTampered = false;
    if (lastSeenMs > 0 && nowMs < lastSeenMs - 86400000) {
      clockTampered = true;
    } else if (nowMs > lastSeenMs) {
      await prefs.setInt('krishna_last_seen_ms_v1', nowMs);
    }
    final savedKey = prefs.getString('krishna_license_key_v1') ?? '';
    LicenseResult? licRes;
    if (savedKey.isNotEmpty) {
      licRes = LicenseEngine.validateKey(savedKey, devId);
    }
    setState(() {
      _deviceId = devId;
      _isClockTampered = clockTampered;
      _isLicensed = !clockTampered && (licRes?.valid ?? false);
      _licenseExpiry = licRes?.expiryDate;
      _licenseError = clockTampered
          ? 'System Date galat set hai! Sahi date set karke app dobara kholein.'
          : (savedKey.isNotEmpty && licRes != null && !licRes.valid ? licRes.message : '');
      _licenseChecked = true;
    });
    _currentSchoolId = prefs.getString('krishna_current_school_id') ?? 'default_school';
  }

  Timer? _saveDebounce;

  void _saveData() {
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 380), () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('krishna_design_v2', jsonEncode(_design.toJson()));
      await prefs.setString('krishna_students_v2',
          jsonEncode(_students.map((e) => e.toJson()).toList()));
      await prefs.setString('krishna_saved_schools_v5',
          jsonEncode(_savedSchools.map((e) => e.toJson()).toList()));
      await prefs.setString('krishna_custom_templates_v9_3', jsonEncode(_savedTemplates));
      await prefs.setString('krishna_app_pin_v9_6', _appPin);
      await prefs.setString('krishna_current_school_id', _currentSchoolId);
    });
  }

  void _saveCurrentSchoolToVault({bool showToast = true}) {
    final now = DateTime.now();
    final stamp =
        '${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year}';
    final proj = SchoolProject(
      id: _currentSchoolId,
      name: _design.orgName.trim().isEmpty ? 'Unnamed School' : _design.orgName.trim(),
      updatedAt: stamp,
      design: CardDesign.fromJson(_design.toJson()),
      students: _students.map((s) => Student.fromJson(s.toJson())).toList(),
    );
    setState(() {
      final idx = _savedSchools.indexWhere((e) => e.id == _currentSchoolId);
      if (idx >= 0) {
        _savedSchools[idx] = proj;
      } else {
        _savedSchools.insert(0, proj);
      }
    });
    _saveData();
    if (showToast) _toast('School "${proj.name}" Saved!');
  }

  void _startNewSchool() {
    _saveCurrentSchoolToVault(showToast: false);
    setState(() {
      _currentSchoolId = 'school_${DateTime.now().millisecondsSinceEpoch}';
      _design = CardDesign(orgName: 'NEW SCHOOL NAME');
      _students = [];
      _selectedIdx = 0;
    });
    _saveData();
    _toast('Purani school save ho gayi! Nayi school ready hai.');
  }

  Future<void> _exportFullBackup() async {
    _saveCurrentSchoolToVault(showToast: false);
    setState(() {
      _busy = true;
      _busyText = 'Creating Complete ZIP Backup (Data + Photos + Logo + Sign)...';
    });
    try {
      final archive = Archive();
      final addedPaths = <String, String>{};
      int assetIdx = 0;

      String? packFile(String? path, String prefix) {
        if (path == null || path.isEmpty) return null;
        if (addedPaths.containsKey(path)) return addedPaths[path];
        final f = File(path);
        if (!f.existsSync()) return null;
        final ext = path.toLowerCase().endsWith('.png') ? 'png' : 'jpg';
        final key = 'assets/${prefix}_${assetIdx++}.$ext';
        final bytes = f.readAsBytesSync();
        archive.addFile(ArchiveFile(key, bytes.length, bytes));
        addedPaths[path] = key;
        return key;
      }

      Map<String, dynamic> packDesign(CardDesign d) {
        final m = d.toJson();
        m['logoPath'] = packFile(d.logoPath, 'logo');
        m['signPath'] = packFile(d.signPath, 'sign');
        m['corelDrawOverlayPath'] = packFile(d.corelDrawOverlayPath, 'overlay');
        return m;
      }

      List<Map<String, dynamic>> packStudents(List<Student> list) {
        return list.map((s) {
          final m = s.toJson();
          m['photoPath'] = packFile(s.photoPath, 'stu_${s.rollNo}');
          m['rawPhotoPath'] = null;
          return m;
        }).toList();
      }

      final payload = {
        'version': '6.0',
        'exportedAt': DateTime.now().toIso8601String(),
        'currentSchoolId': _currentSchoolId,
        'design': packDesign(_design),
        'students': packStudents(_students),
        'savedSchools': _savedSchools
            .map((sp) => {
                  'id': sp.id,
                  'name': sp.name,
                  'updatedAt': sp.updatedAt,
                  'design': packDesign(sp.design),
                  'students': packStudents(sp.students),
                })
            .toList(),
      };

      final jsonBytes = utf8.encode(jsonEncode(payload));
      archive.addFile(ArchiveFile('backup_data.json', jsonBytes.length, jsonBytes));
      final zipBytes = ZipEncoder().encode(archive);
      setState(() => _busy = false);

      if (zipBytes != null) {
        final now = DateTime.now();
        final fname =
            'Krishna_FULL_Backup_${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}.zip';
        await _saveBytesWithFolderPopup(
            Uint8List.fromList(zipBytes), fname, 'Save Complete ZIP Backup (Data + Photos)');
      }
    } catch (e) {
      setState(() => _busy = false);
      _toast('Backup Error: $e');
    }
  }

  Future<void> _restoreFullBackup() async {
    try {
      final res = await FilePicker.platform.pickFiles(type: FileType.any);
      final filePath = res?.files.single.path;
      if (filePath == null) return;

      setState(() {
        _busy = true;
        _busyText = 'Restoring Backup...';
      });

      final dir = await getApplicationDocumentsDirectory();
      Map<String, dynamic> data;
      final restoredAssetMap = <String, String>{};

      if (filePath.toLowerCase().endsWith('.zip')) {
        final zipBytes = await File(filePath).readAsBytes();
        final archive = ZipDecoder().decodeBytes(zipBytes);
        ArchiveFile? jsonEntry;
        for (final entry in archive) {
          if (!entry.isFile) continue;
          if (entry.name == 'backup_data.json') {
            jsonEntry = entry;
          } else if (entry.name.startsWith('assets/')) {
            final safeName = entry.name.replaceAll('/', '_');
            final outFile = File('${dir.path}/restored_${DateTime.now().millisecondsSinceEpoch}_$safeName');
            await outFile.writeAsBytes(entry.content as List<int>);
            restoredAssetMap[entry.name] = outFile.path;
          }
        }
        if (jsonEntry == null) {
          setState(() => _busy = false);
          _toast('Invalid Backup ZIP file!');
          return;
        }
        data = jsonDecode(utf8.decode(jsonEntry.content as List<int>));
      } else {
        final raw = await File(filePath).readAsString();
        data = jsonDecode(raw);
      }

      String? resolveAsset(dynamic val) {
        final s = val?.toString();
        if (s == null || s.isEmpty) return null;
        return restoredAssetMap[s] ?? s;
      }

      CardDesign restoreDesign(Map<String, dynamic> m) {
        final copy = Map<String, dynamic>.from(m);
        copy['logoPath'] = resolveAsset(copy['logoPath']);
        copy['signPath'] = resolveAsset(copy['signPath']);
        copy['corelDrawOverlayPath'] = resolveAsset(copy['corelDrawOverlayPath']);
        return CardDesign.fromJson(copy);
      }

      List<Student> restoreStudents(List list) {
        return list.map((e) {
          final copy = Map<String, dynamic>.from(e);
          copy['photoPath'] = resolveAsset(copy['photoPath']);
          return Student.fromJson(copy);
        }).toList();
      }

      setState(() {
        if (data['design'] != null) {
          _design = restoreDesign(Map<String, dynamic>.from(data['design']));
        }
        if (data['students'] is List) {
          _students = restoreStudents(data['students'] as List);
        }
        if (data['savedSchools'] is List) {
          _savedSchools = (data['savedSchools'] as List).map((e) {
            final m = Map<String, dynamic>.from(e);
            return SchoolProject(
              id: m['id']?.toString() ?? DateTime.now().millisecondsSinceEpoch.toString(),
              name: m['name']?.toString() ?? 'Saved School',
              updatedAt: m['updatedAt']?.toString() ?? '',
              design: restoreDesign(Map<String, dynamic>.from(m['design'] ?? {})),
              students: restoreStudents((m['students'] as List?) ?? []),
            );
          }).toList();
        }
        _currentSchoolId = data['currentSchoolId']?.toString() ?? _currentSchoolId;
        _selectedIdx = 0;
        _busy = false;
      });
      _saveData();
      _toast('Complete Backup Restore ho gaya! (${_savedSchools.length} Schools)');
    } catch (e) {
      setState(() => _busy = false);
      _toast('Backup Restore Error: $e');
    }
  }

  Future<void> _openSavedSchoolsSheet() async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF111827),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(18),
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.68,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Saved Projects (All Categories) & Backup',
                  style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: Colors.amber)),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      icon: const Icon(Icons.save, size: 16),
                      label: const Text('Save Current', style: TextStyle(fontSize: 12)),
                      onPressed: () {
                        _saveCurrentSchoolToVault();
                        Navigator.pop(ctx);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      icon: const Icon(Icons.add_business, size: 16),
                      label: const Text('New Project', style: TextStyle(fontSize: 12)),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _startNewSchool();
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.backup, size: 16),
                      label: const Text('Export Backup', style: TextStyle(fontSize: 12)),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _exportFullBackup();
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.restore, size: 16),
                      label: const Text('Restore Backup', style: TextStyle(fontSize: 12)),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _restoreFullBackup();
                      },
                    ),
                  ),
                ],
              ),
              const Divider(height: 20),
              Expanded(
                child: _savedSchools.isEmpty
                    ? const Center(
                        child: Text(
                          'Abhi koi saved school nahi hai.\nUpar "Save Current" dabakar is school ko save karein.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.white60, fontSize: 12),
                        ),
                      )
                    : ListView.builder(
                        itemCount: _savedSchools.length,
                        itemBuilder: (_, i) {
                          final sp = _savedSchools[i];
                          final isCurrent = sp.id == _currentSchoolId;
                          return Card(
                            color: isCurrent
                                ? const Color(0xFF1E3A8A).withOpacity(0.4)
                                : const Color(0xFF1E293B),
                            child: ListTile(
                              title: Text(sp.name,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13.5)),
                              subtitle: Text(
                                  '${sp.students.length} Students • Saved: ${sp.updatedAt}',
                                  style: const TextStyle(fontSize: 11)),
                              trailing: IconButton(
                                icon: const Icon(Icons.delete,
                                    color: Colors.redAccent, size: 19),
                                onPressed: () {
                                  setState(() => _savedSchools.removeAt(i));
                                  _saveData();
                                  Navigator.pop(ctx);
                                  _openSavedSchoolsSheet();
                                },
                              ),
                              onTap: () {
                                _saveCurrentSchoolToVault(showToast: false);
                                setState(() {
                                  _currentSchoolId = sp.id;
                                  _design = CardDesign.fromJson(sp.design.toJson());
                                  _students = sp.students
                                      .map((s) => Student.fromJson(s.toJson()))
                                      .toList();
                                  _selectedIdx = 0;
                                });
                                _saveData();
                                Navigator.pop(ctx);
                                _toast('Switched to "${sp.name}"!');
                              },
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Student get _currentStudent {
    if (_students.isEmpty) {
      return Student(
          id: '0',
          rollNo: '001',
          name: 'Sample Student',
          className: 'Class 1',
          fatherName: 'Parent Name',
          dob: '01/01/2015',
          mobile: '9999999999',
          bloodGroup: 'O+',
          address: 'Jabalpur',
          pinCode: '482001');
    }
    if (_selectedIdx >= _students.length) _selectedIdx = 0;
    return _students[_selectedIdx];
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), duration: const Duration(seconds: 3)));
  }

  Future<void> _pickAndCleanLogo() async {
    final path = await _pickSingleImagePath(ImageSource.gallery);
    if (path == null) return;
    setState(() {
      _busy = true;
      _busyText = 'Auto-trimming & cleaning Logo...';
    });
    final cleanedPath = await ImageFxEngine.processLogoClean(path);
    setState(() {
      _busy = false;
      _design.logoPath = cleanedPath;
    });
    _saveData();
    _toast('Logo Auto-Trimmed & Saved!');
  }

  Future<void> _pickAndCleanBackLogo() async {
    final path = await _pickSingleImagePath(ImageSource.gallery);
    if (path == null) return;
    setState(() {
      _busy = true;
      _busyText = 'Auto-trimming & cleaning Back Logo...';
    });
    final cleanedPath = await ImageFxEngine.processLogoClean(path);
    setState(() {
      _busy = false;
      _design.backLogoPath = cleanedPath;
      _design.showBackLogo = true;
    });
    _saveData();
    _toast('Back Side Logo Added!');
  }

  Future<void> _pickPrincipalSign() async {
    final path = await _pickSingleImagePath(ImageSource.gallery);
    if (path == null) return;
    String finalPath = path;

    if (_design.useSignTransparent) {
      setState(() {
        _busy = true;
        _busyText = 'Auto-trimming & bolding Principal Sign...';
      });
      finalPath = await ImageFxEngine.processSignatureTransparent(path);
      setState(() => _busy = false);
    }

    setState(() {
      _design.signPath = finalPath;
      _design.showPrincipalSign = true;
    });
    _saveData();
    _toast('Principal Signature Cleaned & Enlarged!');
  }

  Future<void> _recleanExistingLogoAndSign() async {
    bool didWork = false;
    setState(() {
      _busy = true;
      _busyText = 'Auto-trimming Logo & Signature...';
    });
    final lp = _validFile(_design.logoPath)?.path;
    if (lp != null) {
      _design.logoPath = await ImageFxEngine.processLogoClean(lp);
      didWork = true;
    }
    final sp = _validFile(_design.signPath)?.path;
    if (sp != null) {
      _design.signPath = await ImageFxEngine.processSignatureTransparent(sp);
      didWork = true;
    }
    setState(() => _busy = false);
    if (didWork) {
      _saveData();
      _toast('Logo & Principal Sign Re-Trimmed!');
    } else {
      _toast('Pehle Logo ya Sign upload karein.');
    }
  }

  Future<void> _openCorelStyleEditor() async {
    final sourceCopy = CardDesign.fromJson(
      Map<String, dynamic>.from(_design.toJson()),
    );
    final result = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
        builder: (_) => CorelStyleDesignEditorScreen(
          initialDesign: sourceCopy,
          sampleStudent: _currentStudent,
        ),
      ),
    );
    if (result == null || !mounted) return;
    final savedDesign = CardDesign.fromJson(
      Map<String, dynamic>.from(result['design'] as Map),
    );
    final designName = result['name']?.toString().trim();
    if (designName == null || designName.isEmpty) return;
    setState(() {
      _design = savedDesign;
      _selectedLayerId = null;
      _savedTemplates.insert(0, {
        'id': DateTime.now().millisecondsSinceEpoch.toString(),
        'name': designName,
        'design': savedDesign.toJson(),
      });
    });
    _saveData();
    _toast('"' + designName + '" saved as a new design. Original template is unchanged.');
  }

  Future<void> _open200DesignsGallery() async {
    final picked = await Navigator.push<CardTemplate>(
      context,
      MaterialPageRoute(
        builder: (_) => DesignLibraryScreen(
          currentDesign: _design,
          sampleStudent: _currentStudent,
        ),
      ),
    );
    if (picked != null) {
      setState(() {
        _design = _design.copyWithTemplate(picked);
      });
      _saveData();
      _toast('Design ${picked.code} (${picked.name}) Applied!');
    }
  }

  Future<void> _saveBytesWithFolderPopup(
      Uint8List bytes, String fileName, String title) async {
    final safeFileName = fileName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final tempDir = await getTemporaryDirectory();
    final tempFile = File('${tempDir.path}/$safeFileName');
    await tempFile.writeAsBytes(bytes, flush: true);
    if (!mounted) return;

    await showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF111827),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title,
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            Text(
                'File: $safeFileName (${(bytes.length / 1024).toStringAsFixed(1)} KB)',
                style: const TextStyle(color: Colors.white70, fontSize: 12)),
            const SizedBox(height: 16),
            if (_isDesktop) ...[
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF16A34A),
                ),
                icon: const Icon(Icons.save_alt),
                label: const Text('Save to PC (Choose Folder / Save As)'),
                onPressed: () async {
                  Navigator.pop(ctx);
                  try {
                    final savePath = await FilePicker.platform.saveFile(
                      dialogTitle: title,
                      fileName: safeFileName,
                    );
                    if (savePath != null) {
                      await File(savePath).writeAsBytes(bytes, flush: true);
                      _toast('Saved to PC: $savePath');
                      return;
                    }
                  } catch (_) {}
                  await OpenFilex.open(tempFile.path);
                },
              ),
              const SizedBox(height: 10),
            ],
            FilledButton.icon(
              icon: const Icon(Icons.open_in_new),
              label: const Text('Open / View File Directly'),
              onPressed: () async {
                Navigator.pop(ctx);
                try {
                  await OpenFilex.open(tempFile.path);
                } catch (_) {
                  await Share.shareXFiles([XFile(tempFile.path)],
                      text: 'CardNova PRO');
                }
              },
            ),
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.share),
              label: const Text('Save to Drive / Send on WhatsApp'),
              onPressed: () async {
                Navigator.pop(ctx);
                await Share.shareXFiles([XFile(tempFile.path)],
                    text: 'CardNova PRO');
              },
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              icon: const Icon(Icons.folder_open),
              label: const Text('Save to Custom Folder (Optional)'),
              onPressed: () async {
                Navigator.pop(ctx);
                try {
                  final String? dirPath = await FilePicker.platform
                      .getDirectoryPath(dialogTitle: 'Select Save Folder');
                  if (dirPath != null) {
                    final file = File('$dirPath/$safeFileName');
                    await file.writeAsBytes(bytes, flush: true);
                    _toast('Saved in: $dirPath/$safeFileName');
                    return;
                  }
                } catch (_) {
                  _toast('Android folder blocked — sharing file instead.');
                }
                await Share.shareXFiles([XFile(tempFile.path)],
                    text: 'Saved from CardNova PRO');
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _directPrintProofPdf(
      {int perPage = 10, bool includeBack = false}) async {
    setState(() {
      _busy = true;
      _busyText = 'Generating HD A4 Proof PDF...';
    });
    try {
      final pdfBytes = await PdfEngine.generateA4ProofPdf(_students, _design,
          perPage: perPage, includeBack: includeBack);
      setState(() => _busy = false);
      await Printing.layoutPdf(
        name: '${_design.orgName.replaceAll(' ', '_')}_A4_Proof.pdf',
        onLayout: (_) async => pdfBytes,
      );
    } catch (e) {
      setState(() => _busy = false);
      _toast('PDF Error: $e');
    }
  }

  Future<void> _exportBulkHdZip() async {
    final int? dpi = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Bulk PNG Export Resolution'),
        content: const Text('Choose resolution for every card in the ZIP. Higher DPI creates larger files.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, 150), child: const Text('150 DPI')),
          TextButton(onPressed: () => Navigator.pop(ctx, 300), child: const Text('300 DPI')),
          TextButton(onPressed: () => Navigator.pop(ctx, 450), child: const Text('450 DPI')),
          FilledButton(onPressed: () => Navigator.pop(ctx, 600), child: const Text('600 DPI')),
        ],
      ),
    );
    if (dpi == null || !mounted) return;
    setState(() {
      _busy = true;
      _busyText = 'Rendering $dpi DPI HD Cards ZIP...';
    });
    try {
      final archive = Archive();
      for (int i = 0; i < _students.length; i++) {
        final s = _students[i];
        if (!mounted) return;
        setState(() =>
            _busyText = 'Rendering $dpi DPI Card ${i + 1}/${_students.length}...');
        final pdfBytes =
            await PdfEngine.generateSinglePdf(s, _design, isBack: false);
        await for (final page in Printing.raster(pdfBytes, dpi: dpi.toDouble())) {
          final png = await page.toPng();
          final safeName =
              '${s.rollNo}_${s.name.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}_HD_${dpi}DPI.png';
          archive.addFile(ArchiveFile(safeName, png.length, png));
          break;
        }
      }
      final zipBytes = ZipEncoder().encode(archive);
      if (!mounted) return;
      setState(() => _busy = false);
      if (zipBytes != null) {
        await _saveBytesWithFolderPopup(
            Uint8List.fromList(zipBytes),
            'Krishna_HD_ID_Cards_${dpi}DPI.zip',
            'Save Bulk $dpi DPI HD Cards ZIP');
      }
    } catch (e) {
      if (mounted) setState(() => _busy = false);
      _toast('ZIP Error: $e');
    }
  }

  Future<void> _capturePhotoForStudent(
    Student target,
    ImageSource source, {
    bool advanceIfShootTab = false,
  }) async {
    final String? pickedPath = await _pickSingleImagePath(
      source,
      imageQuality: 95,
      maxWidth: 1600,
    );
    if (pickedPath == null) return;

    setState(() {
      _busy = true;
      _busyText = _design.usePhotoBackgroundChanger
          ? 'Auto Face-Crop & AI BG Remove (${target.name})...'
          : 'Auto-correcting ${target.name} photo...';
    });

    try {
      final res = await ImageFxEngine.processAndSaveStudentPhoto(
        inputPath: pickedPath,
        studentId: target.id,
        autoCorrect: _design.useAutoPhotoCorrection,
        faceAutoCrop: _design.useAutoFaceCrop,
        removeBg: _design.usePhotoBackgroundChanger,
        targetBgHexColor: _design.photoBgColor,
        bgSensitivity: _design.bgRemoveSensitivity,
      );

      setState(() {
        target.photoPath = res.processedPath;
        target.rawPhotoPath = res.rawPath;
        _busy = false;
        if (advanceIfShootTab &&
            _autoAdvanceShoot &&
            _selectedIdx < _students.length - 1) {
          _selectedIdx++;
        }
      });
      _saveData();
      _toast('${target.name} ki photo auto-set ho gayi!');
    } catch (e) {
      setState(() => _busy = false);
      _toast('Photo Error: $e');
    }
  }



  Future<void> _openSeparateFontsSheet() async {
    Widget fontDrop(String title, String currentVal, void Function(String) onPick) {
      final items = ['', ...AppFonts.families];
      final safeVal = items.contains(currentVal) ? currentVal : '';
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(
          children: [
            SizedBox(
              width: 118,
              child: Text(title,
                  style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Colors.white70)),
            ),
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.white24),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    isDense: true,
                    dropdownColor: const Color(0xFF0F172A),
                    value: safeVal,
                    items: items
                        .map((f) => DropdownMenuItem(
                              value: f,
                              child: Text(
                                f.isEmpty ? 'Default (${_design.fontFamily})' : f,
                                style: f.isEmpty
                                    ? const TextStyle(
                                        fontSize: 12.5, color: Colors.amber)
                                    : AppFonts.style(
                                        f,
                                        const TextStyle(
                                            fontSize: 13, color: Colors.white)),
                              ),
                            ))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) onPick(v);
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0F172A),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                children: [
                  Icon(Icons.text_format, color: Colors.amber),
                  SizedBox(width: 8),
                  Text('Separate Fonts (Har Cheez Ka Alag Font)',
                      style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.bold,
                          color: Colors.amber)),
                ],
              ),
              const SizedBox(height: 12),
              fontDrop('School Name:', _design.orgFontFamily, (v) {
                setState(() => _design.orgFontFamily = v);
                setSheet(() {});
                _saveData();
              }),
              fontDrop('Tagline:', _design.taglineFontFamily, (v) {
                setState(() => _design.taglineFontFamily = v);
                setSheet(() {});
                _saveData();
              }),
              fontDrop('Student Name:', _design.studentNameFontFamily, (v) {
                setState(() => _design.studentNameFontFamily = v);
                setSheet(() {});
                _saveData();
              }),
              fontDrop('Student Details:', _design.detailsFontFamily, (v) {
                setState(() => _design.detailsFontFamily = v);
                setSheet(() {});
                _saveData();
              }),
              fontDrop('Bottom Address:', _design.addressFontFamily, (v) {
                setState(() => _design.addressFontFamily = v);
                setSheet(() {});
                _saveData();
              }),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () {
                        setState(() {
                          _design.orgFontFamily = '';
                          _design.taglineFontFamily = '';
                          _design.studentNameFontFamily = '';
                          _design.detailsFontFamily = '';
                          _design.addressFontFamily = '';
                        });
                        setSheet(() {});
                        _saveData();
                        _toast('Sabhi fonts Default par reset ho gaye!');
                      },
                      child: const Text('Reset All'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Done'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openPcInstalledFontsPicker() async {
    setState(() {
      _busy = true;
      _busyText = 'Scanning PC Installed Fonts (Hindi & English)...';
    });
    final pcFonts = await AppFonts.scanPcInstalledFonts();
    setState(() => _busy = false);
    if (!mounted) return;

    String query = '';
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final filtered = query.isEmpty
              ? pcFonts
              : pcFonts
                  .where((f) => f.name.toLowerCase().contains(query))
                  .toList();
          return AlertDialog(
            backgroundColor: const Color(0xFF0F172A),
            title: Row(
              children: [
                const Icon(Icons.font_download, color: Colors.amber),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('PC Installed Fonts (${pcFonts.length})',
                      style: const TextStyle(fontSize: 16)),
                ),
                TextButton.icon(
                  icon: const Icon(Icons.folder_open, size: 16),
                  label: const Text('Browse .TTF', style: TextStyle(fontSize: 11.5)),
                  onPressed: () async {
                    final res = await FilePicker.platform.pickFiles(
                      type: FileType.custom,
                      allowedExtensions: ['ttf', 'otf'],
                    );
                    final p = res?.files.single.path;
                    if (p != null) {
                      final fam = await AppFonts.loadCustomFontFile(p);
                      if (fam != null) {
                        setState(() {
                          _design.fontFamily = fam;
                          _design.customFontPath = p;
                          _design.customFontName =
                              p.split(Platform.pathSeparator).last;
                        });
                        _saveData();
                        if (ctx.mounted) Navigator.pop(ctx);
                        _toast('Loaded Font: ${_design.customFontName}');
                      }
                    }
                  },
                ),
              ],
            ),
            content: SizedBox(
              width: 440,
              height: 400,
              child: Column(
                children: [
                  TextField(
                    onChanged: (v) =>
                        setDlg(() => query = v.trim().toLowerCase()),
                    decoration: InputDecoration(
                      hintText: 'Search Hindi / English font (e.g. Kruti, Mangal, Noto, Arial)...',
                      prefixIcon: const Icon(Icons.search, size: 18),
                      isDense: true,
                      filled: true,
                      fillColor: const Color(0xFF1E293B),
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide.none),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: filtered.isEmpty
                        ? const Center(
                            child: Text(
                              'Koi PC font nahi mila. Upar "Browse .TTF" se koi bhi Hindi/English .ttf/.otf font select karein.',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 12, color: Colors.white60),
                            ),
                          )
                        : ListView.builder(
                            itemCount: filtered.length,
                            itemBuilder: (_, i) {
                              final f = filtered[i];
                              final isActive = _design.customFontPath == f.path;
                              return ListTile(
                                dense: true,
                                selected: isActive,
                                selectedTileColor:
                                    Colors.amber.withOpacity(0.15),
                                leading: Icon(
                                  isActive
                                      ? Icons.check_circle
                                      : Icons.text_fields,
                                  color: isActive ? Colors.amber : Colors.white54,
                                  size: 18,
                                ),
                                title: Text(f.name,
                                    style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600)),
                                onTap: () async {
                                  final fam = await AppFonts.loadCustomFontFile(
                                      f.path);
                                  if (fam != null) {
                                    setState(() {
                                      _design.fontFamily = fam;
                                      _design.customFontPath = f.path;
                                      _design.customFontName = f.name;
                                    });
                                    _saveData();
                                    if (ctx.mounted) Navigator.pop(ctx);
                                    _toast('Applied PC Font: ${f.name}');
                                  }
                                },
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  setState(() {
                    _design.customFontPath = null;
                    _design.customFontName = '';
                    _design.fontFamily = 'Poppins';
                  });
                  _saveData();
                  Navigator.pop(ctx);
                  _toast('Reset to Google Font (Poppins)');
                },
                child: const Text('Reset to Google Font'),
              ),
              FilledButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Close')),
            ],
          );
        },
      ),
    );
  }

  Future<void> _activateLicenseKey(String rawKey) async {
    final res = LicenseEngine.validateKey(rawKey, _deviceId);
    if (res.valid) {
      final prefs = await SharedPreferences.getInstance();
      final clean = rawKey.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '');
      await prefs.setString('krishna_license_key_v1', clean);
      await prefs.setInt('krishna_last_seen_ms_v1', DateTime.now().millisecondsSinceEpoch);
      setState(() {
        _licenseExpiry = res.expiryDate;
        _isLicensed = true;
        _isClockTampered = false;
        _licenseError = '';
        _licenseInputCtrl.clear();
      });
      final d = res.expiryDate!;
      _toast('License Activated! Valid till ${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}');
    } else {
      setState(() => _licenseError = res.message);
    }
  }

  Future<void> _openLicenseInfoDialog() async {
    final renewC = TextEditingController();
    final exp = _licenseExpiry;
    final int daysLeft = exp != null ? exp.difference(DateTime.now()).inDays : 0;
    final String expStr = exp != null
        ? '${exp.day.toString().padLeft(2, '0')}/${exp.month.toString().padLeft(2, '0')}/${exp.year}'
        : 'Not Active';

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF0F172A),
        title: const Row(
          children: [
            Icon(Icons.verified_user, color: Colors.greenAccent),
            SizedBox(width: 8),
            Text('License & Validity'),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.amber.withOpacity(0.5)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('DEVICE ID:', style: TextStyle(fontSize: 10, color: Colors.white60)),
                    Row(
                      children: [
                        Expanded(
                          child: SelectableText(_deviceId,
                              style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.amber)),
                        ),
                        IconButton(
                          tooltip: 'Copy Device ID',
                          icon: const Icon(Icons.copy, size: 17, color: Colors.amber),
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: _deviceId));
                            _toast('Device ID Copied: $_deviceId');
                          },
                        ),
                      ],
                    ),
                    const Divider(height: 12),
                    Text('Status: ${_isLicensed ? "ACTIVE" : "EXPIRED / LOCKED"}',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: _isLicensed ? Colors.greenAccent : Colors.redAccent)),
                    Text('Valid Till: $expStr (${math.max(0, daysLeft)} Days Left)',
                        style: const TextStyle(fontSize: 12, color: Colors.white70)),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: renewC,
                decoration: const InputDecoration(
                  labelText: 'Enter New / Renewal License Key',
                  hintText: 'SKG-YYYYMMDD-XXXXXXXX',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
          FilledButton(
            onPressed: () async {
              final k = renewC.text.trim();
              if (k.isEmpty) return;
              final res = LicenseEngine.validateKey(k, _deviceId);
              if (res.valid) {
                Navigator.pop(ctx);
                await _activateLicenseKey(k);
              } else {
                _toast(res.message);
              }
            },
            child: const Text('Update Key'),
          ),
        ],
      ),
    );
  }

  Widget _buildLicenseLockOverlay() {
    return Positioned.fill(
      child: Material(
        color: const Color(0xFF0B1120),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Container(
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: Colors.amber.withOpacity(0.55), width: 1.4),
                    boxShadow: const [
                      BoxShadow(color: Colors.black54, blurRadius: 24, offset: Offset(0, 8)),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const CircleAvatar(
                        radius: 30,
                        backgroundColor: Colors.amber,
                        child: Icon(Icons.vpn_key_rounded, size: 30, color: Colors.black87),
                      ),
                      const SizedBox(height: 12),
                      const Text('CardNova PRO',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 4),
                      const Text('1-Year License Activation Required',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12.5, color: Colors.amber, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E293B),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Column(
                          children: [
                            const Text('YOUR DEVICE ID (Send to Admin for License Key)',
                                style: TextStyle(fontSize: 10, color: Colors.white60)),
                            const SizedBox(height: 6),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                SelectableText(
                                  _deviceId.isEmpty ? 'Loading...' : _deviceId,
                                  style: const TextStyle(
                                      fontSize: 18,
                                      letterSpacing: 1.4,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.amber),
                                ),
                                const SizedBox(width: 8),
                                IconButton(
                                  tooltip: 'Copy Device ID',
                                  icon: const Icon(Icons.copy, size: 19, color: Colors.amber),
                                  onPressed: () {
                                    Clipboard.setData(ClipboardData(text: _deviceId));
                                    _toast('Device ID Copied! WhatsApp par bhej kar Key lein.');
                                  },
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: _licenseInputCtrl,
                        textCapitalization: TextCapitalization.characters,
                        onSubmitted: (v) => _activateLicenseKey(v),
                        decoration: const InputDecoration(
                          labelText: 'Enter 1-Year License Key',
                          hintText: 'SKG-20271128-XXXXXXXX',
                          prefixIcon: Icon(Icons.key, color: Colors.amber),
                          border: OutlineInputBorder(),
                        ),
                      ),
                      if (_licenseError.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(_licenseError,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                color: Colors.redAccent,
                                fontSize: 12,
                                fontWeight: FontWeight.bold)),
                      ],
                      const SizedBox(height: 14),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.amber,
                          foregroundColor: Colors.black,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                        icon: const Icon(Icons.lock_open),
                        label: const Text('ACTIVATE LICENSE',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                        onPressed: () => _activateLicenseKey(_licenseInputCtrl.text),
                      ),
                      const SizedBox(height: 14),
                      const Text(
                        'Shree Krishna Graphics • WhatsApp: 8770179858\n1-Year Valid License • Auto-Expires After 1 Year',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 11, color: Colors.white54),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openPinSettingsDialog() async {
    final pinC = TextEditingController();
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF0F172A),
        title: const Row(
          children: [
            Icon(Icons.lock, color: Colors.amber),
            SizedBox(width: 8),
            Text('App PIN Lock (4-Digit)'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _appPin.isEmpty
                  ? 'Abhi koi PIN set nahi hai. 4-digit PIN set karne ke baad app kholne par PIN maangega.'
                  : 'App PIN Lock ACTIVE hai. Naya 4-digit PIN daal kar change kar sakte hain ya Remove kar sakte hain.',
              style: const TextStyle(fontSize: 12, color: Colors.white70),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: pinC,
              keyboardType: TextInputType.number,
              maxLength: 4,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Enter 4-Digit PIN',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          if (_appPin.isNotEmpty) ...[
            TextButton(
              onPressed: () {
                setState(() {
                  _appPin = '';
                  _isAppLocked = false;
                });
                _saveData();
                Navigator.pop(ctx);
                _toast('PIN Lock Removed!');
              },
              child: const Text('Remove PIN',
                  style: TextStyle(color: Colors.redAccent)),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                setState(() {
                  _enteredPin = '';
                  _pinError = '';
                  _isAppLocked = true;
                });
              },
              child: const Text('Lock Now',
                  style: TextStyle(color: Colors.amber)),
            ),
          ],
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final p = pinC.text.trim();
              if (p.length != 4 || int.tryParse(p) == null) {
                _toast('Please enter a valid 4-digit number PIN!');
                return;
              }
              setState(() => _appPin = p);
              _saveData();
              Navigator.pop(ctx);
              _toast('4-Digit App PIN Saved!');
            },
            child: const Text('Save PIN'),
          ),
        ],
      ),
    );
  }

  Widget _buildPinLockOverlay() {
    void onDigit(String d) {
      if (_enteredPin.length >= 4) return;
      setState(() {
        _enteredPin += d;
        _pinError = '';
        if (_enteredPin.length == 4) {
          if (_enteredPin == _appPin) {
            _isAppLocked = false;
            _enteredPin = '';
          } else {
            _pinError = 'Galat PIN! Dobara try karein.';
            _enteredPin = '';
          }
        }
      });
    }

    Widget keyBtn(String label, {VoidCallback? onTap, IconData? icon}) {
      return SizedBox(
        width: 72,
        height: 58,
        child: FilledButton.tonal(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF1E293B),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14)),
          ),
          onPressed: onTap ?? () => onDigit(label),
          child: icon != null
              ? Icon(icon, color: Colors.amber, size: 22)
              : Text(label,
                  style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                      color: Colors.white)),
        ),
      );
    }

    return Positioned.fill(
      child: Focus(
        autofocus: true,
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent) {
            final key = event.logicalKey;
            if (key == LogicalKeyboardKey.backspace) {
              if (_enteredPin.isNotEmpty) {
                setState(() => _enteredPin =
                    _enteredPin.substring(0, _enteredPin.length - 1));
              }
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.escape) {
              setState(() {
                _enteredPin = '';
                _pinError = '';
              });
              return KeyEventResult.handled;
            }
            final Map<LogicalKeyboardKey, String> keyMap = {
              LogicalKeyboardKey.digit0: '0', LogicalKeyboardKey.numpad0: '0',
              LogicalKeyboardKey.digit1: '1', LogicalKeyboardKey.numpad1: '1',
              LogicalKeyboardKey.digit2: '2', LogicalKeyboardKey.numpad2: '2',
              LogicalKeyboardKey.digit3: '3', LogicalKeyboardKey.numpad3: '3',
              LogicalKeyboardKey.digit4: '4', LogicalKeyboardKey.numpad4: '4',
              LogicalKeyboardKey.digit5: '5', LogicalKeyboardKey.numpad5: '5',
              LogicalKeyboardKey.digit6: '6', LogicalKeyboardKey.numpad6: '6',
              LogicalKeyboardKey.digit7: '7', LogicalKeyboardKey.numpad7: '7',
              LogicalKeyboardKey.digit8: '8', LogicalKeyboardKey.numpad8: '8',
              LogicalKeyboardKey.digit9: '9', LogicalKeyboardKey.numpad9: '9',
            };
            final mapped = keyMap[key];
            if (mapped != null) {
              onDigit(mapped);
              return KeyEventResult.handled;
            }
            final ch = event.character;
            if (ch != null && ch.length == 1 && RegExp(r'^[0-9]$').hasMatch(ch)) {
              onDigit(ch);
              return KeyEventResult.handled;
            }
          }
          return KeyEventResult.ignored;
        },
        child: Material(
          color: const Color(0xFF0B1120),
          child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircleAvatar(
                    radius: 32,
                    backgroundColor: Colors.amber,
                    child: Icon(Icons.lock, size: 32, color: Colors.black87),
                  ),
                  const SizedBox(height: 14),
                  const Text('CardNova PRO',
                      style: TextStyle(
                          fontSize: 19, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 4),
                  const Text('Enter 4-Digit PIN to Unlock',
                      style: TextStyle(fontSize: 12.5, color: Colors.white60)),
                  const SizedBox(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(4, (i) {
                      final filled = i < _enteredPin.length;
                      return Container(
                        margin: const EdgeInsets.symmetric(horizontal: 8),
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: filled ? Colors.amber : Colors.transparent,
                          border: Border.all(
                              color: filled ? Colors.amber : Colors.white38,
                              width: 2),
                        ),
                      );
                    }),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 20,
                    child: Text(_pinError,
                        style: const TextStyle(
                            color: Colors.redAccent,
                            fontSize: 12,
                            fontWeight: FontWeight.bold)),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 14,
                    runSpacing: 14,
                    alignment: WrapAlignment.center,
                    children: [
                      keyBtn('1'),
                      keyBtn('2'),
                      keyBtn('3'),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 14,
                    runSpacing: 14,
                    alignment: WrapAlignment.center,
                    children: [
                      keyBtn('4'),
                      keyBtn('5'),
                      keyBtn('6'),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 14,
                    runSpacing: 14,
                    alignment: WrapAlignment.center,
                    children: [
                      keyBtn('7'),
                      keyBtn('8'),
                      keyBtn('9'),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 14,
                    runSpacing: 14,
                    alignment: WrapAlignment.center,
                    children: [
                      keyBtn('C', onTap: () => setState(() {
                        _enteredPin = '';
                        _pinError = '';
                      })),
                      keyBtn('0'),
                      keyBtn('', icon: Icons.backspace_outlined, onTap: () {
                        if (_enteredPin.isNotEmpty) {
                          setState(() => _enteredPin =
                              _enteredPin.substring(0, _enteredPin.length - 1));
                        }
                      }),
                    ],
                  ),
                ],
              ),
            ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openBillOrQuotationDialog({required bool isQuotation}) async {
    final shopC = TextEditingController(text: 'SHREE KRISHNA GRAPHICS');
    final shopSubC = TextEditingController(
        text: 'PVC ID Cards, Lanyards, Holders & Commercial Printing | Jabalpur (M.P.)');
    final phoneC = TextEditingController(text: '8770179858, 9644940605');
    final clientC = TextEditingController(text: _design.orgName);
    final qtyC = TextEditingController(text: '${math.max(1, _students.length)}');
    final rateC = TextEditingController(text: '35');
    final lanyardRateC = TextEditingController(text: '15');
    final holderRateC = TextEditingController(text: '10');
    final discountC = TextEditingController(text: '0');
    final gstC = TextEditingController(text: '0');
    final advanceOrValidC =
        TextEditingController(text: isQuotation ? '15 Days' : '0');

    final docTitle = isQuotation ? 'QUOTATION' : 'TAX INVOICE / BILL';

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF0F172A),
        title: Row(
          children: [
            Icon(isQuotation ? Icons.request_quote : Icons.receipt_long,
                color: Colors.amber),
            const SizedBox(width: 8),
            Text(isQuotation ? 'Create Quotation PDF' : 'Create Bill / Invoice PDF'),
          ],
        ),
        content: SingleChildScrollView(
          child: SizedBox(
            width: 390,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _dialogField('Your Shop Name', shopC),
                _dialogField('Shop Tagline / Address', shopSubC),
                _dialogField('Shop Phone / WhatsApp', phoneC),
                _dialogField('Client / School Name', clientC),
                _dialogField('Card Quantity', qtyC),
                _dialogField('ID Card Rate (Rs/pc)', rateC),
                _dialogField('Lanyard Rate (Rs/pc, 0 if none)', lanyardRateC),
                _dialogField('Holder Rate (Rs/pc, 0 if none)', holderRateC),
                _dialogField('Discount (Rs)', discountC),
                _dialogField('GST % (0 or 18)', gstC),
                _dialogField(
                    isQuotation ? 'Quotation Validity (e.g. 15 Days)' : 'Advance Paid (Rs)',
                    advanceOrValidC),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor:
                  isQuotation ? const Color(0xFF0F766E) : const Color(0xFF1D4ED8),
            ),
            icon: const Icon(Icons.picture_as_pdf, size: 17),
            label: Text(isQuotation ? 'Generate Quotation' : 'Generate Bill'),
            onPressed: () async {
              Navigator.pop(ctx);
              final int qty = int.tryParse(qtyC.text.trim()) ?? 1;
              final double cardR = double.tryParse(rateC.text.trim()) ?? 0;
              final double lanR = double.tryParse(lanyardRateC.text.trim()) ?? 0;
              final double holR = double.tryParse(holderRateC.text.trim()) ?? 0;
              final double disc = double.tryParse(discountC.text.trim()) ?? 0;
              final double gstPct = double.tryParse(gstC.text.trim()) ?? 0;
              final double advPaid = isQuotation
                  ? 0.0
                  : (double.tryParse(advanceOrValidC.text.trim()) ?? 0.0);

              final double subTotal = qty * (cardR + lanR + holR);
              final double afterDisc = math.max(0.0, subTotal - disc);
              final double gstAmt = afterDisc * (gstPct / 100.0);
              final double grandTotal = afterDisc + gstAmt;
              final double balanceDue = math.max(0.0, grandTotal - advPaid);

              final pdf = pw.Document();
              final now = DateTime.now();
              final dateStr =
                  '${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year}';
              final docNo =
                  '${isQuotation ? "QT" : "INV"}-${now.year}${now.month.toString().padLeft(2, '0')}-${now.millisecondsSinceEpoch.toString().substring(9)}';

              final PdfColor brandDark = isQuotation
                  ? PdfColor.fromInt(0xFF064E3B)
                  : PdfColor.fromInt(0xFF1E3A8A);
              final PdfColor brandLight = isQuotation
                  ? PdfColor.fromInt(0xFFECFDF5)
                  : PdfColor.fromInt(0xFFEFF6FF);
              final PdfColor goldAccent = PdfColor.fromInt(0xFFF59E0B);

              final List<List<String>> rows = [
                [
                  '1',
                  'PVC ID Card Printing (CR80 HD Glossy)',
                  '$qty',
                  'Rs ${cardR.toStringAsFixed(2)}',
                  'Rs ${(qty * cardR).toStringAsFixed(2)}'
                ],
                if (lanR > 0)
                  [
                    '2',
                    'Printed School / Office Lanyard',
                    '$qty',
                    'Rs ${lanR.toStringAsFixed(2)}',
                    'Rs ${(qty * lanR).toStringAsFixed(2)}'
                  ],
                if (holR > 0)
                  [
                    lanR > 0 ? '3' : '2',
                    'Premium ID Card Holder',
                    '$qty',
                    'Rs ${holR.toStringAsFixed(2)}',
                    'Rs ${(qty * holR).toStringAsFixed(2)}'
                  ],
              ];

              pdf.addPage(
                pw.Page(
                  pageFormat: PdfPageFormat.a4,
                  margin: const pw.EdgeInsets.all(26),
                  build: (_) => pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                    children: [
                      // Rich Branded Header Banner
                      pw.Container(
                        decoration: pw.BoxDecoration(
                          color: brandDark,
                          borderRadius: pw.BorderRadius.circular(8),
                        ),
                        padding: const pw.EdgeInsets.all(18),
                        child: pw.Row(
                          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                          crossAxisAlignment: pw.CrossAxisAlignment.center,
                          children: [
                            pw.Expanded(
                              child: pw.Column(
                                crossAxisAlignment: pw.CrossAxisAlignment.start,
                                children: [
                                  pw.Text(shopC.text.trim().toUpperCase(),
                                      style: pw.TextStyle(
                                          color: PdfColors.white,
                                          fontSize: 20,
                                          fontWeight: pw.FontWeight.bold)),
                                  pw.SizedBox(height: 4),
                                  pw.Text(shopSubC.text.trim(),
                                      style: const pw.TextStyle(
                                          color: PdfColors.grey200, fontSize: 9.5)),
                                  pw.SizedBox(height: 4),
                                  pw.Row(
                                    children: [
                                      pw.Container(
                                        padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 1.5),
                                        decoration: pw.BoxDecoration(
                                          color: goldAccent,
                                          borderRadius: pw.BorderRadius.circular(3),
                                        ),
                                        child: pw.Text('CALL',
                                            style: pw.TextStyle(
                                                color: PdfColors.black,
                                                fontSize: 7.5,
                                                fontWeight: pw.FontWeight.bold)),
                                      ),
                                      pw.SizedBox(width: 5),
                                      pw.Text(phoneC.text.trim(),
                                          style: pw.TextStyle(
                                              color: goldAccent,
                                              fontSize: 10,
                                              fontWeight: pw.FontWeight.bold)),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            pw.Container(
                              padding: const pw.EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 8),
                              decoration: pw.BoxDecoration(
                                color: goldAccent,
                                borderRadius: pw.BorderRadius.circular(6),
                              ),
                              child: pw.Text(
                                docTitle,
                                style: pw.TextStyle(
                                    color: PdfColors.black,
                                    fontSize: 13,
                                    fontWeight: pw.FontWeight.bold),
                              ),
                            ),
                          ],
                        ),
                      ),
                      pw.SizedBox(height: 14),
                      // Client & Document Info Box
                      pw.Container(
                        padding: const pw.EdgeInsets.all(12),
                        decoration: pw.BoxDecoration(
                          color: brandLight,
                          borderRadius: pw.BorderRadius.circular(6),
                          border: pw.Border.all(color: brandDark, width: 0.7),
                        ),
                        child: pw.Row(
                          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                          children: [
                            pw.Column(
                              crossAxisAlignment: pw.CrossAxisAlignment.start,
                              children: [
                                pw.Text(isQuotation ? 'QUOTATION FOR:' : 'BILL TO:',
                                    style: pw.TextStyle(
                                        fontSize: 8.5,
                                        fontWeight: pw.FontWeight.bold,
                                        color: brandDark)),
                                pw.SizedBox(height: 3),
                                pw.Text(clientC.text.trim(),
                                    style: pw.TextStyle(
                                        fontSize: 13,
                                        fontWeight: pw.FontWeight.bold)),
                              ],
                            ),
                            pw.Column(
                              crossAxisAlignment: pw.CrossAxisAlignment.end,
                              children: [
                                pw.Text('${isQuotation ? "Quote" : "Invoice"} No: $docNo',
                                    style: pw.TextStyle(
                                        fontSize: 10,
                                        fontWeight: pw.FontWeight.bold,
                                        color: brandDark)),
                                pw.SizedBox(height: 2),
                                pw.Text('Date: $dateStr',
                                    style: const pw.TextStyle(fontSize: 10)),
                                if (isQuotation)
                                  pw.Text('Valid For: ${advanceOrValidC.text.trim()}',
                                      style: const pw.TextStyle(fontSize: 9.5)),
                              ],
                            ),
                          ],
                        ),
                      ),
                      pw.SizedBox(height: 16),
                      // Styled Zebra Table
                      pw.TableHelper.fromTextArray(
                        border: pw.TableBorder.all(
                            color: PdfColors.grey300, width: 0.6),
                        headerStyle: pw.TextStyle(
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColors.white,
                            fontSize: 10),
                        headerDecoration: pw.BoxDecoration(color: brandDark),
                        oddRowDecoration: pw.BoxDecoration(color: brandLight),
                        cellPadding: const pw.EdgeInsets.symmetric(
                            horizontal: 8, vertical: 8),
                        cellStyle: const pw.TextStyle(fontSize: 10),
                        headers: ['#', 'Item Description', 'Qty', 'Rate', 'Amount'],
                        data: rows,
                      ),
                      pw.SizedBox(height: 16),
                      // Summary Totals + Terms
                      pw.Row(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Expanded(
                            child: pw.Container(
                              padding: const pw.EdgeInsets.all(10),
                              decoration: pw.BoxDecoration(
                                border: pw.Border.all(
                                    color: PdfColors.grey300, width: 0.6),
                                borderRadius: pw.BorderRadius.circular(6),
                              ),
                              child: pw.Column(
                                crossAxisAlignment: pw.CrossAxisAlignment.start,
                                children: [
                                  pw.Text('Terms & Conditions:',
                                      style: pw.TextStyle(
                                          fontWeight: pw.FontWeight.bold,
                                          fontSize: 9.5,
                                          color: brandDark)),
                                  pw.SizedBox(height: 4),
                                  pw.Text(
                                    isQuotation
                                        ? '1. 50% advance required to start printing.\n2. Final design proof will be shared before bulk print.\n3. Delivery within 4-6 working days after approval.'
                                        : '1. Goods once printed cannot be returned.\n2. Please check all cards at the time of delivery.\n3. Thank you for choosing ${shopC.text.trim()}!',
                                    style: const pw.TextStyle(
                                        fontSize: 8.5, lineSpacing: 1.8),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          pw.SizedBox(width: 14),
                          pw.Container(
                            width: 215,
                            padding: const pw.EdgeInsets.all(12),
                            decoration: pw.BoxDecoration(
                              color: brandLight,
                              border: pw.Border.all(color: brandDark, width: 0.8),
                              borderRadius: pw.BorderRadius.circular(6),
                            ),
                            child: pw.Column(
                              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                              children: [
                                pw.Row(
                                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                                  children: [
                                    pw.Text('Subtotal:', style: const pw.TextStyle(fontSize: 10)),
                                    pw.Text('Rs ${subTotal.toStringAsFixed(2)}', style: const pw.TextStyle(fontSize: 10)),
                                  ],
                                ),
                                if (disc > 0)
                                  pw.Row(
                                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                                    children: [
                                      pw.Text('Discount:', style: const pw.TextStyle(fontSize: 10)),
                                      pw.Text('- Rs ${disc.toStringAsFixed(2)}', style: const pw.TextStyle(fontSize: 10, color: PdfColors.red700)),
                                    ],
                                  ),
                                if (gstPct > 0)
                                  pw.Row(
                                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                                    children: [
                                      pw.Text('GST ($gstPct%):', style: const pw.TextStyle(fontSize: 10)),
                                      pw.Text('Rs ${gstAmt.toStringAsFixed(2)}', style: const pw.TextStyle(fontSize: 10)),
                                    ],
                                  ),
                                pw.Divider(color: brandDark),
                                pw.Container(
                                  padding: const pw.EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 6),
                                  decoration: pw.BoxDecoration(
                                    color: brandDark,
                                    borderRadius: pw.BorderRadius.circular(4),
                                  ),
                                  child: pw.Row(
                                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                                    children: [
                                      pw.Text(
                                        isQuotation ? 'EST. TOTAL:' : 'GRAND TOTAL:',
                                        style: pw.TextStyle(
                                            fontWeight: pw.FontWeight.bold,
                                            fontSize: 10.5,
                                            color: PdfColors.white),
                                      ),
                                      pw.Text(
                                        'Rs ${grandTotal.toStringAsFixed(2)}',
                                        style: pw.TextStyle(
                                            fontWeight: pw.FontWeight.bold,
                                            fontSize: 11.5,
                                            color: goldAccent),
                                      ),
                                    ],
                                  ),
                                ),
                                if (!isQuotation && advPaid > 0) ...[
                                  pw.SizedBox(height: 5),
                                  pw.Row(
                                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                                    children: [
                                      pw.Text('Advance Paid:', style: const pw.TextStyle(fontSize: 9.5)),
                                      pw.Text('Rs ${advPaid.toStringAsFixed(2)}', style: const pw.TextStyle(fontSize: 9.5, color: PdfColors.green800)),
                                    ],
                                  ),
                                  pw.Row(
                                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                                    children: [
                                      pw.Text('Balance Due:', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
                                      pw.Text('Rs ${balanceDue.toStringAsFixed(2)}', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold, color: PdfColors.red800)),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                      pw.Spacer(),
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        children: [
                          pw.Text('Generated by CardNova PRO',
                              style: const pw.TextStyle(
                                  fontSize: 8.5, color: PdfColors.grey600)),
                          pw.Column(
                            children: [
                              pw.Container(
                                  width: 130,
                                  height: 1,
                                  color: PdfColors.grey700),
                              pw.SizedBox(height: 4),
                              pw.Text('Authorized Signatory',
                                  style: pw.TextStyle(
                                      fontSize: 9.5,
                                      fontWeight: pw.FontWeight.bold,
                                      color: brandDark)),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
              final bytes = await pdf.save();
              final prefix = isQuotation ? 'Quotation' : 'Bill';
              await _saveBytesWithFolderPopup(
                bytes,
                '${prefix}_${clientC.text.trim().replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}.pdf',
                'Save $prefix PDF',
              );
            },
          ),
        ],
      ),
    );
  }

  void _addFreeformLayer(String type, {String? imagePath}) {
    final id = 'layer_${DateTime.now().millisecondsSinceEpoch}';
    final layer = CardLayer(
      id: id,
      type: type,
      isBack: _showBack,
      x: 45,
      y: 95,
      width: type == 'line' ? 120 : (type == 'circle' ? 54 : 110),
      height: type == 'line' ? 3 : (type == 'circle' ? 54 : 34),
      text: type == 'text' ? 'New Text / हिंदी टेक्स्ट' : '',
      color: type == 'text' ? _design.primaryColor : _design.accentColor,
      borderColor: _design.primaryColor,
      borderWidth: type == 'rect' || type == 'circle' ? 1.5 : 0.0,
      imagePath: imagePath,
    );
    setState(() {
      _design.layers.add(layer);
      _selectedLayerId = id;
    });
    _saveData();
  }

  Future<void> _batchAutoFixAllPhotos() async {
    final targets = _students
        .where((s) =>
            _validFile(s.rawPhotoPath) != null ||
            _validFile(s.photoPath) != null)
        .toList();
    if (targets.isEmpty) {
      _toast('Kisi bhi student ki photo abhi uploaded nahi hai.');
      return;
    }
    setState(() {
      _busy = true;
      _busyText = 'Batch AI Auto-Fix (0/${targets.length})...';
    });
    int done = 0;
    try {
      try { await WakelockPlus.enable(); } catch (_) {}
      final int batchSize = _isDesktop ? 8 : 4;
      for (int i = 0; i < targets.length; i += batchSize) {
        final batch = targets.skip(i).take(batchSize).toList();
        setState(() => _busyText =
            'Fast Parallel AI Fix (${math.min(i + batch.length, targets.length)}/${targets.length})... Screen ON');
        await Future.wait(batch.map((s) async {
          final srcPath = _validFile(s.rawPhotoPath)?.path ??
              _validFile(s.photoPath)?.path;
          if (srcPath == null) return;
          final res = await ImageFxEngine.processAndSaveStudentPhoto(
            inputPath: srcPath,
            existingRawPath: s.rawPhotoPath,
            studentId: s.id,
            autoCorrect: _design.useAutoPhotoCorrection,
            faceAutoCrop: _design.useAutoFaceCrop,
            removeBg: _design.usePhotoBackgroundChanger,
            targetBgHexColor: _design.photoBgColor,
            bgSensitivity: _design.bgRemoveSensitivity,
          );
          s.photoPath = res.processedPath;
          s.rawPhotoPath = res.rawPath;
          done++;
        }));
      }
      setState(() => _busy = false);
      _saveData();
      _toast('Sabhi $done photos par AI Face-Crop & Studio BG apply ho gaya!');
    } catch (e) {
      setState(() => _busy = false);
      _toast('Batch Auto-Fix Error: $e');
    } finally {
      try { await WakelockPlus.disable(); } catch (_) {}
    }
  }

  Future<void> _openSavedTemplatesDialog() async {
    final nameCtrl = TextEditingController(
        text: '${_design.orgName.split(' ').first} Custom');
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          backgroundColor: const Color(0xFF0F172A),
          title: const Row(
            children: [
              Icon(Icons.bookmarks, color: Colors.amber),
              SizedBox(width: 8),
              Text('My Saved Templates'),
            ],
          ),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: nameCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Template Name',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      icon: const Icon(Icons.save, size: 16),
                      label: const Text('Save'),
                      onPressed: () {
                        final nm = nameCtrl.text.trim();
                        if (nm.isEmpty) return;
                        final entry = {
                          'id': DateTime.now().millisecondsSinceEpoch.toString(),
                          'name': nm,
                          'design': _design.toJson(),
                        };
                        setState(() => _savedTemplates.insert(0, entry));
                        setDlgState(() {});
                        _saveData();
                        _toast('Template "$nm" Saved!');
                      },
                    ),
                  ],
                ),
                const Divider(height: 20),
                if (_savedTemplates.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'Abhi koi custom template save nahi hai.\nUpar naam likh kar Save dabayein.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: Colors.white60),
                    ),
                  )
                else
                  SizedBox(
                    height: 220,
                    child: ListView.builder(
                      itemCount: _savedTemplates.length,
                      itemBuilder: (_, i) {
                        final t = _savedTemplates[i];
                        return Card(
                          color: const Color(0xFF1E293B),
                          child: ListTile(
                            dense: true,
                            title: Text(t['name']?.toString() ?? 'Template',
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold)),
                            trailing: IconButton(
                              icon: const Icon(Icons.delete,
                                  color: Colors.redAccent, size: 18),
                              onPressed: () {
                                setState(() => _savedTemplates.removeAt(i));
                                setDlgState(() {});
                                _saveData();
                              },
                            ),
                            onTap: () {
                              setState(() {
                                _design = CardDesign.fromJson(
                                    Map<String, dynamic>.from(t['design']));
                              });
                              _saveData();
                              Navigator.pop(ctx);
                              _toast('Loaded "${t['name']}"!');
                            },
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Close')),
          ],
        ),
      ),
    );
  }

  Future<void> _openCustomSheetPrintDialog(List<Student> targetList) async {
    String sheetType = 'SRA3_12x18_25UP';
    bool includeBack = false;
    bool showCropMarks = true;
    bool showSafeAreaGuide = false;
    double safeAreaGuideMm = 5.0;
    bool landscapePage = false;
    double bleedMm = 2.0;
    double marginMm = 5.0;
    final pageRangeC = TextEditingController(text: 'ALL');
    final customWC = TextEditingController(text: '210');
    final customHC = TextEditingController(text: '297');

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          backgroundColor: const Color(0xFF0F172A),
          title: const Row(
            children: [
              Icon(Icons.print_outlined, color: Colors.amber),
              SizedBox(width: 8),
              Text('Advanced Print & Page Setup'),
            ],
          ),
          content: SingleChildScrollView(
            child: SizedBox(
              width: 390,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<String>(
                    value: sheetType,
                    dropdownColor: const Color(0xFF0F172A),
                    decoration: const InputDecoration(
                      labelText: 'Page / Sheet Size',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: const [
                      DropdownMenuItem(
                          value: 'SRA3_12x18_25UP',
                          child: Text('12×18 Inch (25 Cards • 5×5 Exact 54×86mm)')),
                      DropdownMenuItem(
                          value: 'SRA3_12x18',
                          child: Text('12×18 Inch (21 Cards • 3×7 Landscape)')),
                      DropdownMenuItem(
                          value: 'A4_10UP',
                          child: Text('A4 Sheet (10 Cards • 2×5 Grid)')),
                      DropdownMenuItem(
                          value: 'A4_9UP',
                          child: Text('A4 Sheet (9 Cards • 3×3 Grid)')),
                      DropdownMenuItem(
                          value: 'A3', child: Text('A3 Sheet (18 Cards/Sheet)')),
                      DropdownMenuItem(
                          value: 'LEGAL_10UP',
                          child: Text('Legal Size (10 Cards/Sheet)')),
                      DropdownMenuItem(
                          value: 'LETTER_10UP',
                          child: Text('Letter Size (10 Cards/Sheet)')),
                      DropdownMenuItem(
                          value: 'PVC_TRAY_2UP',
                          child: Text('PVC Tray (2-Up Direct Card Print)')),
                      DropdownMenuItem(
                          value: 'CUSTOM',
                          child: Text('Custom Page Size (Width × Height mm)')),
                    ],
                    onChanged: (v) {
                      if (v != null) setDlg(() => sheetType = v);
                    },
                  ),
                  if (sheetType == 'CUSTOM') ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: customWC,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'Page Width (mm)',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: customHC,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'Page Height (mm)',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: pageRangeC,
                    decoration: const InputDecoration(
                      labelText: 'Page Selection (ALL or e.g. 1-3, 5)',
                      hintText: 'ALL, ya 1-2, 4',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Landscape Page Orientation'),
                    value: landscapePage,
                    onChanged: (v) => setDlg(() => landscapePage = v),
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Include Back Side (Duplex)'),
                    value: includeBack,
                    onChanged: (v) => setDlg(() => includeBack = v),
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Show Cutting Crop Marks'),
                    value: showCropMarks,
                    onChanged: (v) => setDlg(() => showCropMarks = v),
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Show Safe-Area Guide (PDF only)'),
                    value: showSafeAreaGuide,
                    onChanged: (v) => setDlg(() => showSafeAreaGuide = v),
                  ),
                  if (showSafeAreaGuide)
                    Row(
                      children: [
                        const Text('Safe inset:', style: TextStyle(fontSize: 12)),
                        const SizedBox(width: 8),
                        for (final mm in [3.0, 5.0, 8.0, 10.0])
                          Padding(
                            padding: const EdgeInsets.only(right: 5),
                            child: ChoiceChip(
                              visualDensity: VisualDensity.compact,
                              label: Text('${mm.toInt()}mm',
                                  style: const TextStyle(fontSize: 11)),
                              selected: safeAreaGuideMm == mm,
                              onSelected: (_) => setDlg(() => safeAreaGuideMm = mm),
                            ),
                          ),
                      ],
                    ),
                  Row(
                    children: [
                      const Text('Bleed:', style: TextStyle(fontSize: 12)),
                      const SizedBox(width: 8),
                      for (final b in [0.0, 1.0, 2.0, 3.0])
                        Padding(
                          padding: const EdgeInsets.only(right: 5),
                          child: ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            label: Text('${b.toInt()}mm',
                                style: const TextStyle(fontSize: 11)),
                            selected: bleedMm == b,
                            onSelected: (_) => setDlg(() => bleedMm = b),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      const Text('Margin:', style: TextStyle(fontSize: 12)),
                      const SizedBox(width: 8),
                      for (final m in [3.0, 5.0, 8.0, 12.0])
                        Padding(
                          padding: const EdgeInsets.only(right: 5),
                          child: ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            label: Text('${m.toInt()}mm',
                                style: const TextStyle(fontSize: 11)),
                            selected: marginMm == m,
                            onSelected: (_) => setDlg(() => marginMm = m),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel')),
            OutlinedButton.icon(
              icon: const Icon(Icons.save_alt, size: 16),
              label: const Text('Save PDF'),
              onPressed: () async {
                Navigator.pop(ctx);
                setState(() {
                  _busy = true;
                  _busyText = 'Generating $sheetType Sheet PDF...';
                });
                try {
                  final bytes = await PdfEngine.generateCustomSheetPdf(
                    targetList,
                    _design,
                    sheetType: sheetType,
                    includeBack: includeBack,
                    showCropMarks: showCropMarks,
                    showSafeAreaGuide: showSafeAreaGuide,
                    safeAreaGuideMm: safeAreaGuideMm,
                    bleedMm: bleedMm,
                    marginMm: marginMm,
                    landscapePage: landscapePage,
                    customPageWmm: double.tryParse(customWC.text.trim()) ?? 210,
                    customPageHmm: double.tryParse(customHC.text.trim()) ?? 297,
                    pageRange: pageRangeC.text.trim(),
                  );
                  setState(() => _busy = false);
                  await _saveBytesWithFolderPopup(
                    bytes,
                    'Krishna_${sheetType}_Sheet.pdf',
                    'Save $sheetType Print Sheet PDF',
                  );
                } catch (e) {
                  setState(() => _busy = false);
                  _toast('Sheet PDF Error: $e');
                }
              },
            ),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF16A34A)),
              icon: const Icon(Icons.print, size: 16),
              label: const Text('Print Now'),
              onPressed: () async {
                Navigator.pop(ctx);
                setState(() {
                  _busy = true;
                  _busyText = 'Preparing $sheetType for Print...';
                });
                try {
                  final bytes = await PdfEngine.generateCustomSheetPdf(
                    targetList,
                    _design,
                    sheetType: sheetType,
                    includeBack: includeBack,
                    showCropMarks: showCropMarks,
                    showSafeAreaGuide: showSafeAreaGuide,
                    safeAreaGuideMm: safeAreaGuideMm,
                    bleedMm: bleedMm,
                    marginMm: marginMm,
                    landscapePage: landscapePage,
                    customPageWmm: double.tryParse(customWC.text.trim()) ?? 210,
                    customPageHmm: double.tryParse(customHC.text.trim()) ?? 297,
                    pageRange: pageRangeC.text.trim(),
                  );
                  setState(() => _busy = false);
                  await Printing.layoutPdf(
                    name: 'Krishna_${sheetType}_Print.pdf',
                    onLayout: (_) async => bytes,
                  );
                } catch (e) {
                  setState(() => _busy = false);
                  _toast('Print Error: $e');
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _reprocessCurrentStudentPhoto() async {
    final target = _currentStudent;
    final srcPath = _validFile(target.rawPhotoPath)?.path ??
        _validFile(target.photoPath)?.path;
    if (srcPath == null) {
      _toast('Pehle is student ki photo click ya select karein!');
      return;
    }

    setState(() {
      _busy = true;
      _busyText = 'Applying Face-Crop & Studio BG...';
    });

    try {
      final res = await ImageFxEngine.processAndSaveStudentPhoto(
        inputPath: srcPath,
        existingRawPath: target.rawPhotoPath,
        studentId: target.id,
        autoCorrect: _design.useAutoPhotoCorrection,
        faceAutoCrop: _design.useAutoFaceCrop,
        removeBg: _design.usePhotoBackgroundChanger,
        targetBgHexColor: _design.photoBgColor,
        bgSensitivity: _design.bgRemoveSensitivity,
      );
      setState(() {
        target.photoPath = res.processedPath;
        target.rawPhotoPath = res.rawPath;
        _busy = false;
      });
      _saveData();
      _toast('Photo BG & Face Framing Updated!');
    } catch (e) {
      setState(() => _busy = false);
      _toast('Error: $e');
    }
  }

  // ==================== BULK PHOTO MATCH (3 RELIABLE MODES) ====================

  Future<void> _showBulkPhotoMatchSheet() async {
    if (_students.isEmpty) {
      _toast('Pehle Excel file import karein!');
      return;
    }
    await showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF111827),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Bulk Photo Match (Roll No / Name)',
                style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                    color: Colors.amber)),
            const SizedBox(height: 6),
            const Text(
              'Android Gallery aksar photo ka naam badal kar number (10001234.jpg) kar deti hai. Exact Roll No / Name match ke liye Folder ya File Manager chunein:',
              style: TextStyle(fontSize: 11.5, color: Colors.white70),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.amber,
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(vertical: 13),
              ),
              icon: const Icon(Icons.folder_zip),
              label: const Text('1. Upload Photos .ZIP File (Fastest & 100% Match)',
                  style: TextStyle(fontWeight: FontWeight.bold)),
              onPressed: () {
                Navigator.pop(ctx);
                _bulkPickFromZip();
              },
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF16A34A),
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
              icon: const Icon(Icons.folder_copy),
              label: const Text('2. Select Photo Folder (Real Names)'),
              onPressed: () {
                Navigator.pop(ctx);
                _bulkPickFromFolder();
              },
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF2563EB),
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
              icon: const Icon(Icons.checklist),
              label: const Text('2. Multi-Select Files (File Manager — Real Names)'),
              onPressed: () {
                Navigator.pop(ctx);
                _bulkPickFromFileManager();
              },
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
              icon: const Icon(Icons.photo_library),
              label: const Text('3. Gallery Multi-Select (Checkboxes / Sequence)'),
              onPressed: () {
                Navigator.pop(ctx);
                _bulkPickFromGalleryMulti();
              },
            ),
          ],
        ),
      ),
    );
  }

  bool _isImageFileName(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp');
  }


  Future<void> _bulkPickFromZip() async {
    try {
      final res = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['zip'],
      );
      final zipPath = res?.files.single.path;
      if (zipPath == null) return;

      setState(() {
        _busy = true;
        _busyText = 'Extracting Photos from ZIP...';
      });

      final bytes = await File(zipPath).readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes);
      final tempDir = await getTemporaryDirectory();
      final items = <_PickedPhotoItem>[];
      int idx = 0;

      for (final entry in archive) {
        if (!entry.isFile) continue;
        final rawName = entry.name.split('/').last.split('\\').last;
        if (rawName.startsWith('.') || !_isImageFileName(rawName)) continue;
        final outFile = File(
            '${tempDir.path}/zip_in_${DateTime.now().millisecondsSinceEpoch}_${idx++}_$rawName');
        await outFile.writeAsBytes(entry.content as List<int>);
        items.add(_PickedPhotoItem(outFile.path, rawName));
      }

      setState(() => _busy = false);
      if (items.isEmpty) {
        _toast('Is ZIP file me koi photo (.jpg/.png) nahi mili!');
        return;
      }
      await _processBulkPickedPhotos(items);
    } catch (e) {
      setState(() => _busy = false);
      _toast('ZIP Read Error: $e');
    }
  }

  Future<void> _exportCurrentExcel() async {
    if (_students.isEmpty) {
      _toast('Export karne ke liye koi student nahi hai!');
      return;
    }
    final excel = xl.Excel.createExcel();
    final sheet = excel['Students'];
    sheet.appendRow([
      xl.TextCellValue('Roll No'),
      xl.TextCellValue('Name'),
      xl.TextCellValue('Class'),
      xl.TextCellValue('Father Name'),
      xl.TextCellValue('DOB'),
      xl.TextCellValue('Mobile'),
      xl.TextCellValue('Blood Group'),
      xl.TextCellValue('Address'),
      xl.TextCellValue('PIN Code'),
      xl.TextCellValue('Photo Status'),
    ]);
    for (final s in _students) {
      final hasP = _validFile(s.photoPath) != null ? 'READY' : 'MISSING';
      sheet.appendRow([
        xl.TextCellValue(s.rollNo),
        xl.TextCellValue(s.name),
        xl.TextCellValue(s.className),
        xl.TextCellValue(s.fatherName),
        xl.TextCellValue(s.dob),
        xl.TextCellValue(s.mobile),
        xl.TextCellValue(s.bloodGroup),
        xl.TextCellValue(s.address),
        xl.TextCellValue(s.pinCode),
        xl.TextCellValue(hasP),
      ]);
    }
    final bytes = excel.save();
    if (bytes != null) {
      final safeOrg = _design.orgName.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
      await _saveBytesWithFolderPopup(
          Uint8List.fromList(bytes),
          '${safeOrg}_Updated_Students.xlsx',
          'Export Updated Excel Sheet');
    }
  }

  Future<void> _shareMissingPhotoList() async {
    final missing =
        _students.where((s) => _validFile(s.photoPath) == null).toList();
    if (missing.isEmpty) {
      _toast('Sabhi students ki photo ready hai!');
      return;
    }
    final buf = StringBuffer()
      ..writeln('*${_design.orgName}*')
      ..writeln('Missing Student Photos List (${missing.length}):')
      ..writeln('--------------------------------');
    for (int i = 0; i < missing.length; i++) {
      final s = missing[i];
      buf.writeln('${i + 1}. Roll: ${s.rollNo} - ${s.name} (${s.className})');
    }
    await Share.share(buf.toString(), subject: 'Missing Photos List');
  }

  void _checkDuplicatesAndErrors() {
    final rollCount = <String, int>{};
    int noPhoto = 0;
    int noMobile = 0;
    for (final s in _students) {
      final r = s.rollNo.trim().toLowerCase();
      if (r.isNotEmpty) rollCount[r] = (rollCount[r] ?? 0) + 1;
      if (_validFile(s.photoPath) == null) noPhoto++;
      if (s.mobile.trim().isEmpty) noMobile++;
    }
    final dupRolls = rollCount.entries
        .where((e) => e.value > 1)
        .map((e) => '${e.key} (${e.value}x)')
        .toList();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF0F172A),
        title: const Row(
          children: [
            Icon(Icons.fact_check, color: Colors.amber),
            SizedBox(width: 8),
            Text('Data & Print Audit'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Total Students: ${_students.length}',
                style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            Text('• Missing Photos: $noPhoto',
                style: TextStyle(
                    color: noPhoto > 0 ? Colors.orangeAccent : Colors.greenAccent)),
            Text('• Missing Mobile: $noMobile',
                style: TextStyle(
                    color: noMobile > 0 ? Colors.orangeAccent : Colors.greenAccent)),
            const SizedBox(height: 6),
            Text(
              dupRolls.isEmpty
                  ? '• Duplicate Roll Nos: None (All Clean!)'
                  : '• Duplicate Roll Nos: ${dupRolls.join(', ')}',
              style: TextStyle(
                  color: dupRolls.isNotEmpty
                      ? Colors.redAccent
                      : Colors.greenAccent),
            ),
          ],
        ),
        actions: [
          if (noPhoto > 0)
            TextButton.icon(
              icon: const Icon(Icons.share, size: 16),
              label: const Text('Share Missing List'),
              onPressed: () {
                Navigator.pop(ctx);
                _shareMissingPhotoList();
              },
            ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _exportSingleHdPng([Student? targetStudent]) async {
    final target = targetStudent ?? _currentStudent;
    final int? dpi = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('PNG Export Resolution'),
        content: const Text('Choose output resolution. Higher DPI creates a larger, sharper image.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, 150), child: const Text('150 DPI')),
          TextButton(onPressed: () => Navigator.pop(ctx, 300), child: const Text('300 DPI')),
          TextButton(onPressed: () => Navigator.pop(ctx, 450), child: const Text('450 DPI')),
          FilledButton(onPressed: () => Navigator.pop(ctx, 600), child: const Text('600 DPI')),
        ],
      ),
    );
    if (dpi == null || !mounted) return;
    setState(() {
      _busy = true;
      _busyText = 'Rendering $dpi DPI HD Card (${target.name})...';
    });
    try {
      final pdfBytes = await PdfEngine.generateSinglePdf(
          target, _design,
          isBack: _showBack);
      Uint8List? pngBytes;
      await for (final page in Printing.raster(pdfBytes, dpi: dpi.toDouble())) {
        pngBytes = await page.toPng();
        break;
      }
      if (!mounted) return;
      setState(() => _busy = false);
      if (pngBytes != null) {
        final safeName =
            '${target.rollNo}_${target.name.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}_HD_${dpi}DPI.png';
        await _saveBytesWithFolderPopup(
            pngBytes, safeName, 'Download HD ID Card (${target.name})');
      }
    } catch (e) {
      if (mounted) setState(() => _busy = false);
      _toast('HD PNG Error: $e');
    }
  }

  List<Student> get _exportTargetStudents {
    if (_exportClassFilter == 'ALL') return _students;
    return _students
        .where((s) => s.className.trim() == _exportClassFilter)
        .toList();
  }

  Future<void> _bulkPickFromFolder() async {
    try {
      final dirPath = await FilePicker.platform
          .getDirectoryPath(dialogTitle: 'Select Student Photos Folder');
      if (dirPath == null) return;
      final dir = Directory(dirPath);
      if (!dir.existsSync()) {
        _toast('Folder read nahi ho paya, Option 2 (File Manager) try karein.');
        return;
      }
      final items = <_PickedPhotoItem>[];
      for (final entity in dir.listSync()) {
        if (entity is File) {
          final fname = entity.path.split(Platform.pathSeparator).last;
          if (_isImageFileName(fname)) {
            items.add(_PickedPhotoItem(entity.path, fname));
          }
        }
      }
      if (items.isEmpty) {
        _toast('Is folder me koi image (.jpg/.png) nahi mili!');
        return;
      }
      items.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      await _processBulkPickedPhotos(items);
    } catch (e) {
      _toast('Folder permission issue: Option 2 (File Manager) use karein.');
    }
  }

  Future<void> _bulkPickFromFileManager() async {
    try {
      final res = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: true,
      );
      if (res == null || res.files.isEmpty) return;
      final items = <_PickedPhotoItem>[];
      for (final f in res.files) {
        final p = f.path;
        if (p != null && _isImageFileName(f.name)) {
          items.add(_PickedPhotoItem(p, f.name));
        }
      }
      if (items.isEmpty) {
        _toast('Koi image file select nahi hui!');
        return;
      }
      await _processBulkPickedPhotos(items);
    } catch (e) {
      _toast('File pick error: $e');
    }
  }

  Future<void> _bulkPickFromGalleryMulti() async {
    try {
      final files = await _picker.pickMultiImage(
        imageQuality: 95,
        maxWidth: 1600,
      );
      if (files.isEmpty) return;
      final items = files.map((x) => _PickedPhotoItem(x.path, x.name)).toList();
      await _processBulkPickedPhotos(items);
    } catch (e) {
      _toast('Gallery pick error: $e');
    }
  }

  String _cleanKey(String s) {
    return s
        .toLowerCase()
        .replaceAll(RegExp(r'\(\d+\)'), '')
        .replaceAll(RegExp(r'[^a-z0-9]'), '');
  }

  Student? _findBestStudentMatch(String fileName, Set<String> usedStudentIds) {
    final String base = fileName.contains('.')
        ? fileName.substring(0, fileName.lastIndexOf('.')).trim()
        : fileName.trim();
    final String baseLower = base.toLowerCase();
    final String baseAlphaNum = _cleanKey(base);
    final String baseCrossScript = _crossScriptPhotoKey(base);

    final List<String> tokens = baseLower
        .split(RegExp(r'[^a-z0-9]+'))
        .where((t) => t.isNotEmpty)
        .toList();

    // A duplicated roll number is not enough to choose a student safely.
    final rollMatches = _students.where((s) {
      if (!photoStudentCanReceiveAutoMatch(
        hasExistingPhoto: _validFile(s.photoPath) != null,
        alreadyUsed: usedStudentIds.contains(s.id),
      )) return false;
      final rLower = s.rollNo.trim().toLowerCase();
      if (rLower.isEmpty) return false;
      return photoFilenameMatchesRollNumber(
        baseName: base,
        rollNumber: rLower,
        tokens: tokens,
        cleanedBase: baseAlphaNum,
        cleanedRoll: _cleanKey(rLower),
      );
    }).toList();
    final uniqueRollMatch = uniquePhotoMatchCandidate(rollMatches);
    if (uniqueRollMatch != null) return uniqueRollMatch;

    // A full-name match is accepted only when it identifies one student.
    final nameMatches = _students.where((s) {
      if (!photoStudentCanReceiveAutoMatch(
        hasExistingPhoto: _validFile(s.photoPath) != null,
        alreadyUsed: usedStudentIds.contains(s.id),
      )) return false;
      final nClean = _cleanKey(s.name);
      final nCrossScript = _crossScriptPhotoKey(s.name);
      if (nClean.isEmpty) return false;
      return baseAlphaNum == nClean ||
          (nClean.length >= 4 && baseAlphaNum.contains(nClean)) ||
          (baseAlphaNum.length >= 4 && nClean.contains(baseAlphaNum)) ||
          (baseCrossScript.length >= 4 && baseCrossScript == nCrossScript) ||
          (baseCrossScript.length >= 5 && nCrossScript.length >= 5 &&
              (baseCrossScript.contains(nCrossScript) ||
                  nCrossScript.contains(baseCrossScript)));
    }).toList();
    final uniqueNameMatch = uniquePhotoMatchCandidate(nameMatches);
    if (uniqueNameMatch != null) return uniqueNameMatch;

    // First-name fallback is also safe only when the candidate is unique.
    final firstNameMatches = _students.where((s) {
      if (!photoStudentCanReceiveAutoMatch(
        hasExistingPhoto: _validFile(s.photoPath) != null,
        alreadyUsed: usedStudentIds.contains(s.id),
      )) return false;
      final name = s.name.trim().toLowerCase();
      if (name.isEmpty) return false;
      final firstWord = name.split(RegExp(r'\s+')).first;
      return firstWord.length >= 3 &&
          (baseAlphaNum == _cleanKey(firstWord) || tokens.contains(firstWord));
    }).toList();
    return uniquePhotoMatchCandidate(firstNameMatches);
  }

  Future<void> _processBulkPickedPhotos(List<_PickedPhotoItem> items) async {
    setState(() {
      _busy = true;
      _busyText = 'Matching ${items.length} photos with Excel...';
    });

    int matched = 0;
    final usedIds = <String>{};
    final unmatched = <_PickedPhotoItem>[];

    try {
      try { await WakelockPlus.enable(); } catch (_) {}
      final List<MapEntry<Student, _PickedPhotoItem>> pairs = [];
      for (final item in items) {
        final Student? target = _findBestStudentMatch(item.name, usedIds);
        if (target != null) {
          usedIds.add(target.id);
          pairs.add(MapEntry(target, item));
        } else {
          unmatched.add(item);
        }
      }
      final int batchSize = _isDesktop ? 8 : 4;
      for (int i = 0; i < pairs.length; i += batchSize) {
        final batch = pairs.skip(i).take(batchSize).toList();
        setState(() {
          _busyText =
              'Fast Parallel AI Processing (${math.min(i + batch.length, pairs.length)}/${pairs.length})... Screen ON rakha gaya hai';
        });
        await Future.wait(batch.map((entry) async {
          final saved = await ImageFxEngine.processAndSaveStudentPhoto(
            inputPath: entry.value.path,
            studentId: entry.key.id,
            autoCorrect: _design.useAutoPhotoCorrection,
            faceAutoCrop: _design.useAutoFaceCrop,
            removeBg: _design.usePhotoBackgroundChanger,
            targetBgHexColor: _design.photoBgColor,
            bgSensitivity: _design.bgRemoveSensitivity,
          );
          entry.key.photoPath = saved.processedPath;
          entry.key.rawPhotoPath = saved.rawPath;
        }));
        matched += batch.length;
      }

      setState(() => _busy = false);
      _saveData();

      if (unmatched.isEmpty) {
        _toast('Sabhi $matched photos Excel se auto-match ho gayi!');
      } else if (mounted) {
        final sampleNames =
            unmatched.take(4).map((e) => e.name).join(', ');
        final missingStudents = _students
            .where((s) => _validFile(s.photoPath) == null)
            .toList();

        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: const Color(0xFF0F172A),
            title: Text(
                'Matched: $matched / ${items.length} Photos'),
            content: Text(
              '${unmatched.length} photos ka naam Roll No ya Student Name se match nahi hua.\n\n'
              'Detected filenames:\n$sampleNames\n\n'
              'Tip: Exact Roll No/Name match ke liye "1. Select Photo Folder" use karein, ya niche dabakar in ${unmatched.length} photos ko sequence me bina-photo wale students par laga dein.',
              style: const TextStyle(fontSize: 12.5),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Close'),
              ),
              if (missingStudents.isNotEmpty)
                FilledButton.icon(
                  icon: const Icon(Icons.playlist_add_check),
                  label: Text(
                      'Attach in Sequence (${math.min(unmatched.length, missingStudents.length)})'),
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await _attachPhotosInSequence(unmatched, missingStudents);
                  },
                ),
            ],
          ),
        );
      }
    } catch (e) {
      setState(() => _busy = false);
      _toast('Bulk Match Error: $e');
    } finally {
      try { await WakelockPlus.disable(); } catch (_) {}
    }
  }

  Future<void> _attachPhotosInSequence(
    List<_PickedPhotoItem> photos,
    List<Student> targets,
  ) async {
    final int count = math.min(photos.length, targets.length);
    setState(() {
      _busy = true;
      _busyText = 'Attaching $count photos in sequence...';
    });
    try {
      try { await WakelockPlus.enable(); } catch (_) {}
      final int batchSize = _isDesktop ? 8 : 4;
      for (int i = 0; i < count; i += batchSize) {
        final end = math.min(i + batchSize, count);
        setState(() {
          _busyText = 'Fast Parallel Attach ($end/$count)... Screen ON';
        });
        await Future.wait(List.generate(end - i, (k) async {
          final idx = i + k;
          final target = targets[idx];
          final saved = await ImageFxEngine.processAndSaveStudentPhoto(
            inputPath: photos[idx].path,
            studentId: target.id,
            autoCorrect: _design.useAutoPhotoCorrection,
            faceAutoCrop: _design.useAutoFaceCrop,
            removeBg: _design.usePhotoBackgroundChanger,
            targetBgHexColor: _design.photoBgColor,
            bgSensitivity: _design.bgRemoveSensitivity,
          );
          target.photoPath = saved.processedPath;
          target.rawPhotoPath = saved.rawPath;
        }));
      }
      setState(() => _busy = false);
      _saveData();
      _toast('$count photos sequence me attach ho gayi!');
    } catch (e) {
      setState(() => _busy = false);
      _toast('Error: $e');
    } finally {
      try { await WakelockPlus.disable(); } catch (_) {}
    }
  }

  // Keep matching logic testable without changing the import/photo workflow.
  String _crossScriptPhotoKey(String value) => crossScriptPhotoMatchKey(value);

  bool _hasAnyHeader(String header, List<String> words) =>
      words.any((word) => header.contains(word));

  String _readExcelCell(xl.Data? cell) {
    final v = cell?.value;
    if (v == null) return '';
    if (v is xl.DoubleCellValue) {
      return v.value.toString().replaceAll(RegExp(r'\.0$'), '').trim();
    }
    if (v is xl.DateCellValue) {
      return '${v.day.toString().padLeft(2, '0')}/${v.month.toString().padLeft(2, '0')}/${v.year}';
    }
    return v.toString().trim();
  }

  Future<void> _downloadSampleExcel() async {
    final excel = xl.Excel.createExcel();
    final sheet = excel['Students'];
    sheet.appendRow([
      xl.TextCellValue('Roll No'),
      xl.TextCellValue('Name'),
      xl.TextCellValue('Class'),
      xl.TextCellValue('Father Name'),
      xl.TextCellValue('DOB'),
      xl.TextCellValue('Mobile'),
      xl.TextCellValue('Blood Group'),
      xl.TextCellValue('Address'),
      xl.TextCellValue('PIN Code'),
    ]);
    sheet.appendRow([
      xl.TextCellValue('105'),
      xl.TextCellValue('Rohan Gupta'),
      xl.TextCellValue('Class 9-B'),
      xl.TextCellValue('Manoj Gupta'),
      xl.TextCellValue('10/05/2012'),
      xl.TextCellValue('9876543210'),
      xl.TextCellValue('A+'),
      xl.TextCellValue('Golbazar, Jabalpur'),
      xl.TextCellValue('482002'),
    ]);
    final bytes = excel.save();
    if (bytes != null) {
      await _saveBytesWithFolderPopup(Uint8List.fromList(bytes),
          'Krishna_Sample_Students.xlsx', 'Save Sample Excel File');
    }
  }


  // ==================== PAPER TO EXCEL (OFFLINE AI OCR SCANNER) ====================

  Future<void> _openPaperToExcelSheet() async {
    await showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF111827),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Row(
              children: [
                Icon(Icons.document_scanner, color: Colors.amber, size: 22),
                SizedBox(width: 8),
                Text('Paper to Excel Scanner (Offline AI)',
                    style: TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.bold,
                        color: Colors.amber)),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Paper par likha hua admission form ya student register scan karein. App automatically Name, Father, Class, DOB, Mobile, Address nikal kar Excel (.xlsx) bana dega aur app mein bhi add kar dega.',
              style: TextStyle(fontSize: 11.5, color: Colors.white70),
            ),
            const SizedBox(height: 14),
            if (!_isDesktop) ...[
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.amber,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                ),
                icon: const Icon(Icons.camera_alt),
                label: const Text('1. Camera se Paper Scan Karein',
                    style: TextStyle(fontWeight: FontWeight.bold)),
                onPressed: () {
                  Navigator.pop(ctx);
                  _scanPaperImage(ImageSource.camera);
                },
              ),
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 13),
                ),
                icon: const Icon(Icons.photo_library),
                label: const Text('2. Gallery se Paper Photo Chunein'),
                onPressed: () {
                  Navigator.pop(ctx);
                  _scanPaperImage(ImageSource.gallery);
                },
              ),
              const SizedBox(height: 10),
            ],
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 13),
              ),
              icon: const Icon(Icons.paste),
              label: Text(_isDesktop
                  ? 'Paste / Type Register Text → Auto Excel (.xlsx)'
                  : '3. Paste Text (WhatsApp / Lens) → Excel'),
              onPressed: () {
                Navigator.pop(ctx);
                _showOcrReviewSheet(
                  'Name: Aarav Sharma\nFather: Rajesh Sharma\nClass: 10-A\nDOB: 14/08/2011\nMobile: 9826123456\nAddress: Civil Lines, Jabalpur',
                  [],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _scanPaperImage(ImageSource source) async {
    final XFile? file = await _picker.pickImage(
      source: source,
      imageQuality: 96,
      maxWidth: 2200,
    );
    if (file == null) return;

    setState(() {
      _busy = true;
      _busyText = 'Paper read ho raha hai (Offline AI OCR)...';
    });

    final textRecognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final inputImage = InputImage.fromFilePath(file.path);
      final recognizedText = await textRecognizer.processImage(inputImage);

      // Sort blocks/lines top-to-bottom so register rows stay in order
      final allLines = <TextLine>[];
      for (final block in recognizedText.blocks) {
        allLines.addAll(block.lines);
      }
      allLines.sort((a, b) {
        final dy = a.boundingBox.top - b.boundingBox.top;
        if (dy.abs() > 16) return dy.compareTo(0);
        return a.boundingBox.left.compareTo(b.boundingBox.left);
      });

      final String orderedText = allLines.map((l) => l.text.trim()).where((t) => t.isNotEmpty).join('\n');
      final String rawText = orderedText.isNotEmpty ? orderedText : recognizedText.text.trim();

      setState(() => _busy = false);

      if (rawText.isEmpty) {
        _toast('Paper par koi readable English text nahi mila. Saaf roshni mein dobara photo lein.');
        return;
      }

      final parsed = _parseOcrTextToStudents(rawText);
      if (mounted) {
        await _showOcrReviewSheet(rawText, parsed);
      }
    } catch (e) {
      setState(() => _busy = false);
      _toast('OCR Scan Error: $e');
    } finally {
      await textRecognizer.close();
    }
  }

  List<Student> _parseOcrTextToStudents(String rawText) {
    final lines = rawText
        .split(RegExp(r'\r?\n'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (lines.isEmpty) return [];

    final labelRegex = RegExp(
      r'^(name|student\s*name|s\.?name|father|father\s*name|f\.?name|mother|class|std|course|batch|roll|roll\s*no|id|emp\s*id|dob|d\.o\.b|date\s*of\s*birth|mobile|mob|phone|ph|contact|blood|b\.g|address|addr|pin|pincode)\s*[:\-\.]\s*(.+)$',
      caseSensitive: false,
    );

    int labeledCount = 0;
    for (final l in lines) {
      if (labelRegex.hasMatch(l)) labeledCount++;
    }

    final List<Student> results = [];
    final int baseTs = DateTime.now().millisecondsSinceEpoch;

    // Mode 1: Form-style paper (Key: Value lines)
    if (labeledCount >= 2) {
      Student cur = Student(
        id: '${baseTs}_0',
        rollNo: '',
        name: '',
        className: '',
        fatherName: '',
        dob: '',
        mobile: '',
        bloodGroup: '',
        address: '',
        pinCode: '',
      );
      int idx = 1;

      bool hasAnyData(Student s) =>
          s.name.isNotEmpty || s.rollNo.isNotEmpty || s.mobile.isNotEmpty;

      for (final line in lines) {
        final m = labelRegex.firstMatch(line);
        if (m != null) {
          final key = m.group(1)!.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
          final val = m.group(2)!.trim();
          if ((key.contains('name') && !key.contains('father') && !key.contains('mother')) &&
              cur.name.isNotEmpty) {
            results.add(cur);
            cur = Student(
              id: '${baseTs}_${idx++}',
              rollNo: '',
              name: '',
              className: '',
              fatherName: '',
              dob: '',
              mobile: '',
              bloodGroup: '',
              address: '',
              pinCode: '',
            );
          }
          if (key.contains('father') || key == 'f.name' || key == 'fname') {
            cur.fatherName = val;
          } else if (key.contains('name')) {
            cur.name = val;
          } else if (key.contains('class') || key.contains('std') || key.contains('course') || key.contains('batch')) {
            cur.className = val;
          } else if (key.contains('roll') || key == 'id' || key.contains('emp')) {
            cur.rollNo = val;
          } else if (key.contains('dob') || key.contains('d.o.b') || key.contains('birth')) {
            cur.dob = val;
          } else if (key.contains('mob') || key.contains('phone') || key == 'ph' || key.contains('contact')) {
            final d = val.replaceAll(RegExp(r'[^0-9]'), '');
            cur.mobile = d.length >= 10 ? d.substring(d.length - 10) : val;
          } else if (key.contains('blood') || key.contains('b.g')) {
            cur.bloodGroup = val.toUpperCase();
          } else if (key.contains('pin')) {
            cur.pinCode = val.replaceAll(RegExp(r'[^0-9]'), '');
          } else if (key.contains('addr')) {
            cur.address = cur.address.isEmpty ? val : '${cur.address}, $val';
          }
        } else {
          // If line has a 10-digit phone or date without label, attach it
          final mobM = RegExp(r'\b([6-9]\d{9})\b').firstMatch(line);
          if (mobM != null && cur.mobile.isEmpty) {
            cur.mobile = mobM.group(1)!;
          }
          final dobM = RegExp(r'\b(\d{1,2}[/\-\.]\d{1,2}[/\-\.]\d{2,4})\b').firstMatch(line);
          if (dobM != null && cur.dob.isEmpty) {
            cur.dob = dobM.group(1)!;
          }
        }
      }
      if (hasAnyData(cur)) {
        if (cur.rollNo.isEmpty) cur.rollNo = '${results.length + 1}';
        results.add(cur);
      }
      if (results.isNotEmpty) return results;
    }

    // Mode 2: Register / List-style paper (each row = 1 student)
    final mobRe = RegExp(r'\b([6-9]\d{9})\b');
    final dobRe = RegExp(r'\b(\d{1,2}[/\-\.]\d{1,2}[/\-\.]\d{2,4})\b');
    final bloodRe = RegExp(r'\b(AB|A|B|O)[\+\-]\b', caseSensitive: false);
    final pinRe = RegExp(r'\b(\d{6})\b');
    final classRe = RegExp(r'\b(class\s*[0-9a-zA-Z\-]+|nursery|lkg|ukg|kg\s*[12]?|[1-9][0-2]?\s*[\-\s]?[A-F])\b', caseSensitive: false);

    int autoRoll = 1;
    for (int i = 0; i < lines.length; i++) {
      String work = lines[i];
      final lower = work.toLowerCase();
      // Skip obvious table header lines
      if (lower.contains('roll') && lower.contains('name')) continue;
      if (work.length < 3) continue;

      String roll = '';
      String mob = '';
      String dob = '';
      String blood = '';
      String pin = '';
      String cls = '';

      final mm = mobRe.firstMatch(work);
      if (mm != null) {
        mob = mm.group(1)!;
        work = work.replaceFirst(mm.group(0)!, ' ');
      }
      final dm = dobRe.firstMatch(work);
      if (dm != null) {
        dob = dm.group(1)!;
        work = work.replaceFirst(dm.group(0)!, ' ');
      }
      final bm = bloodRe.firstMatch(work);
      if (bm != null) {
        blood = bm.group(0)!.toUpperCase();
        work = work.replaceFirst(bm.group(0)!, ' ');
      }
      final pm = pinRe.firstMatch(work);
      if (pm != null) {
        pin = pm.group(1)!;
        work = work.replaceFirst(pm.group(0)!, ' ');
      }

      // Leading roll/serial number like "101." or "101 -" or "101 "
      final rm = RegExp(r'^([0-9]{1,5})[\.\)\-\s]+(.+)$').firstMatch(work.trim());
      if (rm != null) {
        roll = rm.group(1)!;
        work = rm.group(2)!.trim();
      }

      final cm = classRe.firstMatch(work);
      if (cm != null && work.length > cm.group(0)!.length + 2) {
        cls = cm.group(0)!.trim();
        work = work.replaceFirst(cm.group(0)!, ' ');
      }

      // Clean leftover separators
      final parts = work
          .split(RegExp(r'[,|\t]+|\s{2,}|\s+\-\s+'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();

      final String name = parts.isNotEmpty ? parts[0] : work.trim();
      final String father = parts.length > 1 ? parts[1] : '';
      final String addr = parts.length > 2 ? parts.sublist(2).join(', ') : '';

      if (name.isEmpty && mob.isEmpty) continue;
      results.add(Student(
        id: '${baseTs}_$i',
        rollNo: roll.isEmpty ? '${autoRoll++}' : roll,
        name: name,
        className: cls,
        fatherName: father,
        dob: dob,
        mobile: mob,
        bloodGroup: blood,
        address: addr,
        pinCode: pin,
      ));
    }

    return results;
  }

  Future<void> _exportStudentsListToExcel(List<Student> list, String fileBaseName) async {
    if (list.isEmpty) {
      _toast('Excel banane ke liye kam se kam 1 student hona chahiye.');
      return;
    }
    final excel = xl.Excel.createExcel();
    final sheet = excel['Students'];
    sheet.appendRow([
      xl.TextCellValue('Roll No'),
      xl.TextCellValue('Name'),
      xl.TextCellValue('Class'),
      xl.TextCellValue('Father Name'),
      xl.TextCellValue('DOB'),
      xl.TextCellValue('Mobile'),
      xl.TextCellValue('Blood Group'),
      xl.TextCellValue('Address'),
      xl.TextCellValue('PIN Code'),
    ]);
    for (final s in list) {
      sheet.appendRow([
        xl.TextCellValue(s.rollNo),
        xl.TextCellValue(s.name),
        xl.TextCellValue(s.className),
        xl.TextCellValue(s.fatherName),
        xl.TextCellValue(s.dob),
        xl.TextCellValue(s.mobile),
        xl.TextCellValue(s.bloodGroup),
        xl.TextCellValue(s.address),
        xl.TextCellValue(s.pinCode),
      ]);
    }
    final bytes = excel.save();
    if (bytes != null) {
      final safeName = fileBaseName.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
      await _saveBytesWithFolderPopup(
        Uint8List.fromList(bytes),
        '${safeName}.xlsx',
        'Save Paper-Scanned Excel (.xlsx)',
      );
    }
  }

  Future<void> _showOcrReviewSheet(String initialRawText, List<Student> initialList) async {
    final List<Student> scanned = List<Student>.from(initialList);
    final TextEditingController rawCtrl = TextEditingController(text: initialRawText);
    bool showRawEditor = false;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0F172A),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          return Padding(
            padding: EdgeInsets.fromLTRB(
              14,
              14,
              14,
              MediaQuery.of(ctx).viewInsets.bottom + 14,
            ),
            child: SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.82,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.document_scanner, color: Colors.amber),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Scanned Data (${scanned.length} Rows)',
                          style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: Colors.amber),
                        ),
                      ),
                      TextButton.icon(
                        icon: Icon(showRawEditor ? Icons.list_alt : Icons.text_fields, size: 16),
                        label: Text(showRawEditor ? 'Table View' : 'Raw Text',
                            style: const TextStyle(fontSize: 11.5)),
                        onPressed: () => setSheetState(() => showRawEditor = !showRawEditor),
                      ),
                    ],
                  ),
                  const Text(
                    'Handwriting ya spelling check kar lein (Edit icon dabakar theek kar sakte hain), phir direct Excel (.xlsx) banayein ya App me add karein.',
                    style: TextStyle(fontSize: 11, color: Colors.white70),
                  ),
                  const SizedBox(height: 8),
                  if (showRawEditor)
                    Expanded(
                      child: Column(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: rawCtrl,
                              maxLines: null,
                              expands: true,
                              textAlignVertical: TextAlignVertical.top,
                              style: const TextStyle(fontSize: 12),
                              decoration: InputDecoration(
                                filled: true,
                                fillColor: const Color(0xFF1E293B),
                                border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10)),
                                hintText: 'Raw OCR text...',
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.tonalIcon(
                              icon: const Icon(Icons.refresh),
                              label: const Text('Re-Convert Edited Text to Table'),
                              onPressed: () {
                                final reparsed = _parseOcrTextToStudents(rawCtrl.text);
                                setSheetState(() {
                                  scanned
                                    ..clear()
                                    ..addAll(reparsed);
                                  showRawEditor = false;
                                });
                              },
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    Expanded(
                      child: scanned.isEmpty
                          ? const Center(
                              child: Text(
                                'Koi row parse nahi hui. Upar "Raw Text" khol kar text check karein.',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: Colors.white60, fontSize: 12),
                              ),
                            )
                          : ListView.builder(
                              itemCount: scanned.length,
                              itemBuilder: (_, i) {
                                final s = scanned[i];
                                return Card(
                                  color: const Color(0xFF1E293B),
                                  margin: const EdgeInsets.only(bottom: 6),
                                  child: ListTile(
                                    dense: true,
                                    title: Text(
                                      '${s.rollNo}. ${s.name.isEmpty ? "(No Name)" : s.name}',
                                      style: const TextStyle(
                                          fontWeight: FontWeight.bold, fontSize: 13),
                                    ),
                                    subtitle: Text(
                                      [
                                        if (s.className.isNotEmpty) 'Cls: ${s.className}',
                                        if (s.fatherName.isNotEmpty) 'F: ${s.fatherName}',
                                        if (s.dob.isNotEmpty) 'DOB: ${s.dob}',
                                        if (s.mobile.isNotEmpty) 'Mob: ${s.mobile}',
                                        if (s.bloodGroup.isNotEmpty) 'BG: ${s.bloodGroup}',
                                        if (s.address.isNotEmpty) 'Addr: ${s.address}',
                                      ].join(' • '),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontSize: 11, color: Colors.white70),
                                    ),
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          icon: const Icon(Icons.edit,
                                              size: 18, color: Colors.amber),
                                          onPressed: () async {
                                            await _openStudentDialog(existing: s);
                                            setSheetState(() {});
                                          },
                                        ),
                                        IconButton(
                                          icon: const Icon(Icons.delete,
                                              size: 18, color: Colors.redAccent),
                                          onPressed: () =>
                                              setSheetState(() => scanned.removeAt(i)),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF16A34A),
                            padding: const EdgeInsets.symmetric(vertical: 12),
                          ),
                          icon: const Icon(Icons.table_view, size: 17),
                          label: const Text('Save Excel (.xlsx)',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                          onPressed: () async {
                            Navigator.pop(ctx);
                            final ts = DateTime.now().millisecondsSinceEpoch;
                            await _exportStudentsListToExcel(scanned, 'Paper_Scan_$ts');
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF2563EB),
                            padding: const EdgeInsets.symmetric(vertical: 12),
                          ),
                          icon: const Icon(Icons.group_add, size: 17),
                          label: const Text('Add to App',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                          onPressed: () {
                            if (scanned.isEmpty) return;
                            setState(() {
                              _students.addAll(scanned);
                            });
                            _saveData();
                            Navigator.pop(ctx);
                            _toast('${scanned.length} Students Paper se App mein Add ho gaye!');
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _importExcel() async {
    final res = await FilePicker.platform
        .pickFiles(type: FileType.custom, allowedExtensions: ['xlsx']);
    final filePath = res?.files.single.path;
    if (filePath == null) return;
    try {
      final bytes = File(filePath).readAsBytesSync();
      final excel = xl.Excel.decodeBytes(bytes);
      final sheet = excel.tables.values.first;
      final imported = <Student>[];
      // Smart Header Detection: works even if Blood Group column is missing or columns are reordered!
      int iRoll = 0, iName = 1, iClass = 2, iFather = 3, iDob = 4, iMob = 5, iBlood = 6, iAddr = 7, iPin = 8, iBack = -1;
      if (sheet.rows.isNotEmpty) {
        final headerRow = sheet.rows.first;
        final headers = List.generate(headerRow.length, (c) => _readExcelCell(headerRow[c]).toLowerCase().trim());
        int findCol(List<String> keys, int fallback,
            {List<String> exclude = const []}) {
          // Normalize heading punctuation/spacing and prefer exact matches,
          // so "Name" never binds to "Father Name" or "Mother Name".
          return findExcelHeaderColumn(
            headers, keys, fallback, exclude: exclude,
          );
        }
        final hasHeader = headers.any((h) =>
            _hasAnyHeader(h, ['name','roll','id','नाम','विद्यार्थी','छात्र','अनुक्रमांक','रोल','क्रमांक']));
        if (hasHeader) {
          iName = findCol(['student name', 'employee name', 'member name', 'name', 'नाम','विद्यार्थी','छात्र का नाम','कर्मचारी का नाम'], 0, exclude: ['father name', 'mother name', 'guardian name', 'parent name']);
          iRoll = findCol(['roll no', 'roll number', 'admission no', 'student id', 'enrollment no', 'registration no', 'sr no', 's.no', 'roll', 'id', 'enroll', 'reg', 'pass', 'mem', 'sr','रोल','अनुक्रमांक','क्रमांक','प्रवेश क्रमांक','आईडी'], -1);
          if (iRoll == iName) iRoll = -1;
          iClass = findCol(['class', 'class name', 'section', 'course', 'batch', 'desig', 'post', 'role', 'purpose','कक्षा','वर्ग','कोर्स','पद','अनुभाग'], -1);
          iFather = findCol(['father name', 'father', 'parent name', 'parent', 'guardian name', 'guardian','पिता का नाम','पिता','पिताजी','अभिभावक','माता','विभाग'], -1);
          iDob = findCol(['date of birth', 'dob', 'birth date', 'birth', 'joining', 'valid', 'date','जन्म','जन्मतिथि','जन्म दिनांक','दिनांक','तिथि'], -1);
          iMob = findCol(['mobile number', 'mobile no', 'phone number', 'contact number', 'mobile', 'phone', 'contact', 'whatsapp', 'cell','मोबाइल','फोन','संपर्क','दूरभाष'], -1);
          iBlood = findCol(['blood', 'b.g', 'bg','रक्त','ब्लड ग्रुप'], -1);
          iAddr = findCol(['residential address', 'home address', 'address', 'addr', 'city', 'location', 'village', 'colony','पता','निवास','गांव','ग्राम','शहर'], -1);
          iPin = findCol(['pin', 'zip', 'postal','पिन','पिनकोड','डाक कोड'], -1);
          iBack = findCol(['back', 'rule', 'note', 'instruction','नोट','टिप्पणी','निर्देश'], -1);
        }
      }

      for (int i = 1; i < sheet.rows.length; i++) {
        final r = sheet.rows[i];
        String val(int idx) => (idx >= 0 && idx < r.length) ? _readExcelCell(r[idx]) : '';
        if (val(iRoll).isEmpty && val(iName).isEmpty) continue;
        String rawBlood = val(iBlood);
        String rawAddr = val(iAddr);
        // Auto-rescue if a long address was accidentally placed in the Blood Group column!
        if (rawBlood.length > 6 && rawAddr.isEmpty) {
          rawAddr = rawBlood;
          rawBlood = '';
        }
        imported.add(Student(
          id: '${DateTime.now().millisecondsSinceEpoch}_$i',
          rollNo: val(iRoll).isEmpty ? '$i' : val(iRoll),
          // Preserve Excel name exactly as entered; no automatic script conversion.
          name: val(iName),
          // Keep class/course values exactly as supplied in Excel (often English codes).
          className: val(iClass),
          fatherName: val(iFather),
          dob: val(iDob),
          mobile: val(iMob),
          bloodGroup: rawBlood,
          address: rawAddr,
          pinCode: val(iPin),
          customBackText: val(iBack),
        ));
      }
      if (imported.isNotEmpty) {
        setState(() {
          _students = imported;
          _selectedIdx = 0;
        });
        _saveData();
        _toast('${imported.length} Students Excel se Import ho gaye!');
      }
    } catch (e) {
      _toast('Excel Error: $e');
    }
  }

  Widget _buildDesktopSidebar() {
    final int photoReady =
        _students.where((s) => _validFile(s.photoPath) != null).length;
    final activeTpl =
        TemplateCatalog.getTemplate(_design.templateIndex, _design.isHorizontal);

    Widget navBtn(int index, IconData icon, String label, String sub) {
      final bool selected = _tab == index;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => setState(() => _tab = index),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: BoxDecoration(
              color: selected
                  ? const Color(0xFF2563EB).withOpacity(0.24)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected ? Colors.amber.withOpacity(0.8) : Colors.transparent,
                width: 1.2,
              ),
            ),
            child: Row(
              children: [
                Icon(icon,
                    size: 20,
                    color: selected ? Colors.amber : Colors.white70),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label,
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: selected
                                  ? FontWeight.bold
                                  : FontWeight.w500,
                              color: selected ? Colors.white : Colors.white70)),
                      Text(sub,
                          style: const TextStyle(
                              fontSize: 10, color: Colors.white54)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      width: 196,
      color: const Color(0xFF0F172A),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 12),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: Text('WORKSPACE',
                style: TextStyle(
                    fontSize: 10.5,
                    letterSpacing: 1.1,
                    fontWeight: FontWeight.bold,
                    color: Colors.white38)),
          ),
          navBtn(0, Icons.design_services, 'Design Studio', 'Live Front & Back'),
          navBtn(1, Icons.auto_fix_high, 'Photo & AI Studio', 'Face Crop & BG'),
          navBtn(2, Icons.table_chart, 'Bulk Data', '${_students.length} Records'),
          navBtn(3, Icons.picture_as_pdf, 'Print & Export', 'A4 PDF & 300 DPI'),
          const Divider(height: 24, color: Colors.white12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFF1E293B),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('ACTIVE PROJECT',
                      style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.bold,
                          color: Colors.amber)),
                  const SizedBox(height: 4),
                  Text(_design.orgName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 11.5, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  Text('Template: ${activeTpl.code}',
                      style:
                          const TextStyle(fontSize: 10.5, color: Colors.white70)),
                  Text('Photos: $photoReady / ${_students.length} Ready',
                      style: const TextStyle(
                          fontSize: 10.5, color: Colors.greenAccent)),
                ],
              ),
            ),
          ),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.grid_view_rounded, size: 16),
                  label: const Text('200 Designs',
                      style: TextStyle(fontSize: 12)),
                  onPressed: _open200DesignsGallery,
                ),
                const SizedBox(height: 6),
                OutlinedButton.icon(
                  icon: const Icon(Icons.bookmarks, size: 16, color: Colors.amber),
                  label: const Text('Saved Templates',
                      style: TextStyle(fontSize: 12, color: Colors.amber)),
                  onPressed: _openSavedTemplatesDialog,
                ),
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  icon: const Icon(Icons.save, size: 16),
                  label: const Text('Save Project',
                      style: TextStyle(fontSize: 12)),
                  onPressed: () => _saveCurrentSchoolToVault(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isWide = MediaQuery.of(context).size.width >= 900;
    final Widget mainContent = IndexedStack(
      index: _tab,
      children: [
        _buildStudioTab(),
        _buildShootTab(),
        _buildDataTab(),
        _buildExportTab(),
      ],
    );

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyP, control: true): () =>
            _directPrintProofPdf(perPage: 10, includeBack: false),
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
            _saveCurrentSchoolToVault(),
        const SingleActivator(LogicalKeyboardKey.keyI, control: true): () =>
            _importExcel(),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
          if (_selectedIdx > 0) setState(() => _selectedIdx--);
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight): () {
          if (_selectedIdx < _students.length - 1) {
            setState(() => _selectedIdx++);
          }
        },
      },
      child: Focus(
        autofocus: true,
        child: Stack(
          children: [
            Scaffold(
          appBar: AppBar(
            backgroundColor: const Color(0xFF0F172A),
            title: const Row(
              children: [
                CircleAvatar(
                  radius: 16,
                  backgroundColor: Colors.amber,
                  child:
                      Icon(Icons.auto_awesome, size: 16, color: Colors.black87),
                ),
                SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('CardNova PRO v10.4',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 14, fontWeight: FontWeight.bold)),
                      Text('SHREE KRISHNA GRAPHICS • DESKTOP & MOBILE PRO',
                          style: TextStyle(
                              fontSize: 8,
                              color: Colors.amber,
                              fontWeight: FontWeight.bold)),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              if (isWide)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.upload_file, size: 16),
                    label: const Text('Import Excel',
                        style: TextStyle(fontSize: 12)),
                    onPressed: _importExcel,
                  ),
                ),
              IconButton(
                tooltip: 'License Status & Renewal',
                icon: Icon(
                  Icons.verified_user,
                  color: _isLicensed ? Colors.greenAccent : Colors.redAccent,
                ),
                onPressed: _openLicenseInfoDialog,
              ),
              IconButton(
                tooltip: 'App PIN Lock',
                icon: Icon(
                  _appPin.isNotEmpty ? Icons.lock : Icons.lock_open,
                  color: _appPin.isNotEmpty ? Colors.greenAccent : Colors.white70,
                ),
                onPressed: _openPinSettingsDialog,
              ),
              IconButton(
                tooltip: 'Saved Projects & Backup',
                icon: const Icon(Icons.school_outlined,
                    color: Colors.lightBlueAccent),
                onPressed: _openSavedSchoolsSheet,
              ),
              IconButton(
                tooltip: 'App Update Settings',
                icon: const Icon(Icons.system_update_alt, color: Colors.amber),
                onPressed: _openUpdateSettingsDialog,
              ),
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF16A34A),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  ),
                  icon: const Icon(Icons.print, size: 16),
                  label: const Text('A4 Print',
                      style:
                          TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                  onPressed: () =>
                      _directPrintProofPdf(perPage: 10, includeBack: false),
                ),
              ),
            ],
          ),
          body: isWide
              ? Row(
                  children: [
                    _buildDesktopSidebar(),
                    const VerticalDivider(width: 1, color: Colors.white12),
                    Expanded(child: mainContent),
                  ],
                )
              : mainContent,
          bottomNavigationBar: isWide
              ? null
              : NavigationBar(
                  backgroundColor: const Color(0xFF0F172A),
                  selectedIndex: _tab,
                  onDestinationSelected: (i) => setState(() => _tab = i),
                  destinations: const [
                    NavigationDestination(
                        icon: Icon(Icons.design_services), label: 'Studio'),
                    NavigationDestination(
                        icon: Icon(Icons.camera_alt), label: 'Camera & AI'),
                    NavigationDestination(
                        icon: Icon(Icons.table_chart), label: 'Bulk Data'),
                    NavigationDestination(
                        icon: Icon(Icons.picture_as_pdf), label: 'Export'),
                  ],
                ),
        ),
            if (_isAppLocked && _appPin.length == 4)
              _buildPinLockOverlay(),
            if (_licenseChecked && (!_isLicensed || _isClockTampered))
              _buildLicenseLockOverlay(),
            if (_busy)
              Container(
                color: Colors.black87,
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(color: Colors.amber),
                      const SizedBox(height: 14),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Text(_busyText,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                decoration: TextDecoration.none,
                                fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ======================= TAB 1: STUDIO =======================

  Widget _buildStudioTab() {
    final activeTpl =
        TemplateCatalog.getTemplate(_design.templateIndex, _design.isHorizontal);
    final screenW = MediaQuery.of(context).size.width;
    final bool isWide = screenW >= 900;
    final double previewMaxW =
        _design.isHorizontal ? math.min(screenW - 36, 330.0) : 208.0;

    final Widget inspectorList = ListView(
      padding: const EdgeInsets.all(12),
      children: [
        // Universal All-Category Card Type Bar (School, Office, Hospital, Press, Event, Gym, etc.)
        SizedBox(
          height: 38,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: CardLabels.allCategories.map((cat) {
              final selected = _design.category == cat;
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  selectedColor: Colors.amber,
                  labelStyle: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: selected ? Colors.black : Colors.white,
                  ),
                  label: Text(cat),
                  selected: selected,
                  onSelected: (_) {
                    setState(() {
                      _design.category = cat;
                      _design.signLabel = CardLabels.defaultSignLabel(cat);
                    });
                    _saveData();
                    _toast('$cat ID Card Mode Active!');
                  },
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            ChoiceChip(
              label: const Text('FRONT'),
              selected: !_showBack,
              onSelected: (_) => setState(() => _showBack = false),
            ),
            const SizedBox(width: 6),
            ChoiceChip(
              label: const Text('BACK'),
              selected: _showBack,
              onSelected: (_) => setState(() => _showBack = true),
            ),
            const Spacer(),
            OutlinedButton.icon(
              icon: const Icon(Icons.screen_rotation, size: 15),
              label: Text(
                  _design.isHorizontal ? '86×54mm Horiz' : '54×86mm Vert',
                  style: const TextStyle(fontSize: 11.5)),
              onPressed: () {
                setState(() => _design.isHorizontal = !_design.isHorizontal);
                _saveData();
              },
            ),
          ],
        ),
        const SizedBox(height: 10),

        // Auto-Fit Card Preview Frame (Zero White Border Line, Zero Clip!)
        Center(
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFF111827),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white12),
            ),
            child: GestureDetector(
              onTap: () => showDialog(
                context: context,
                builder: (ctx) => Dialog(
                  backgroundColor: Colors.transparent,
                  insetPadding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: MediaQuery.of(ctx).size.width - 36,
                          maxHeight: MediaQuery.of(ctx).size.height * 0.72,
                        ),
                        child: LiveIdCardView(
                          student: _currentStudent,
                          design: _design,
                          showBack: _showBack,
                        ),
                      ),
                      const SizedBox(height: 14),
                      FilledButton.icon(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(ctx),
                        label: const Text('Close Full Preview'),
                      ),
                    ],
                  ),
                ),
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: previewMaxW,
                  maxHeight: 344,
                ),
                child: LiveIdCardView(
                  student: _currentStudent,
                  design: _design,
                  showBack: _showBack,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Center(
          child: Text(
              'CR80 Exact Size • ${activeTpl.code} (${activeTpl.name}) • Tap card to Zoom',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 11, color: Colors.white60)),
        ),
        const SizedBox(height: 12),

        // Quick Logo, Center Watermark & Principal Sign Bar
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: const Color(0xFF1E293B),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white12),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 10)),
                      icon: const Icon(Icons.school, size: 17),
                      label: const Text('Upload Logo',
                          style: TextStyle(fontSize: 11.5)),
                      onPressed: _pickAndCleanLogo,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 10)),
                      icon: const Icon(Icons.draw, size: 17),
                      label: const Text('Principal Sign',
                          style: TextStyle(fontSize: 11.5)),
                      onPressed: _pickPrincipalSign,
                    ),
                  ),
                ],
              ),
              if (_validFile(_design.logoPath) != null) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.black26,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.amber.withOpacity(0.35)),
                  ),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.water_drop_outlined,
                              size: 16, color: Colors.amber),
                          const SizedBox(width: 6),
                          const Expanded(
                            child: Text('Center BG Logo Watermark',
                                style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.bold)),
                          ),
                          Transform.scale(
                            scale: 0.8,
                            child: Switch(
                              value: _design.showCenterLogoWatermark,
                              onChanged: (v) {
                                setState(
                                    () => _design.showCenterLogoWatermark = v);
                                _saveData();
                              },
                            ),
                          ),
                          IconButton(
                            tooltip: 'Remove Uploaded Logo',
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                                minWidth: 30, minHeight: 30),
                            icon: const Icon(Icons.delete_outline,
                                size: 18, color: Colors.redAccent),
                            onPressed: () {
                              setState(() {
                                _design.logoPath = null;
                              });
                              _saveData();
                              _toast('School Logo Removed!');
                            },
                          ),
                        ],
                      ),
                      if (_design.showCenterLogoWatermark) ...[
                        _sliderRow(
                          'Center Logo Opacity (Halka ↔ Dark)',
                          _design.centerLogoOpacity,
                          0.05,
                          0.85,
                          (v) => _design.centerLogoOpacity = v,
                        ),
                        _sliderRow(
                          'Center Logo Size (Chhota ↔ Bada)',
                          _design.centerLogoScale,
                          0.45,
                          1.85,
                          (v) => _design.centerLogoScale = v,
                        ),
                        _sliderRow(
                          'Center Logo Up / Down Position',
                          _design.centerLogoOffsetY,
                          -80,
                          80,
                          (v) => _design.centerLogoOffsetY = v,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              if (_validFile(_design.logoPath) != null ||
                  _validFile(_design.signPath) != null) ...[
                const SizedBox(height: 4),
                SizedBox(
                  width: double.infinity,
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        visualDensity: VisualDensity.compact),
                    icon: const Icon(Icons.auto_fix_high,
                        size: 16, color: Colors.amber),
                    label: const Text(
                        'Auto-Trim & Enlarge Existing Logo + Sign',
                        style: TextStyle(fontSize: 11, color: Colors.amber)),
                    onPressed: _recleanExistingLogoAndSign,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),

        // Quick 60+ Google Fonts Selector (Right on Studio Home!)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFF1E293B),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.amber.withOpacity(0.45)),
          ),
          child: Row(
            children: [
              const Icon(Icons.font_download, color: Colors.amber, size: 22),
              const SizedBox(width: 10),
              const Text('Card Font:',
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 12.5,
                      color: Colors.amber)),
              const SizedBox(width: 10),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      isExpanded: true,
                      isDense: true,
                      dropdownColor: const Color(0xFF0F172A),
                      value: AppFonts.families.contains(_design.fontFamily)
                          ? _design.fontFamily
                          : 'Poppins',
                      items: AppFonts.families
                          .map((f) => DropdownMenuItem(
                                value: f,
                                child: Text(
                                  f,
                                  style: AppFonts.style(
                                    f,
                                    const TextStyle(
                                        fontSize: 13.5, color: Colors.white),
                                  ),
                                ),
                              ))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) {
                          setState(() {
                            _design.fontFamily = v;
                            _design.customFontPath = null;
                            _design.customFontName = '';
                          });
                          _saveData();
                          _toast('Font changed to $v!');
                        }
                      },
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              FilledButton.tonal(
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                ),
                onPressed: _openPcInstalledFontsPicker,
                child: Text(
                  _design.customFontName.isNotEmpty
                      ? 'PC: ${_design.customFontName.substring(0, math.min(8, _design.customFontName.length))}'
                      : 'PC Fonts',
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                ),
              ),
              const SizedBox(width: 5),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.amber,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                ),
                onPressed: _openSeparateFontsSheet,
                child: const Text('More',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),

        // 200 Rich Curved Graphic Designs Launcher
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF1E3A8A), Color(0xFF0F172A)],
            ),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.amber.withOpacity(0.6)),
          ),
          child: Row(
            children: [
              const CircleAvatar(
                backgroundColor: Colors.amber,
                child: Icon(Icons.grid_view_rounded, color: Colors.black87),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('200 Curved Graphic Designs',
                        style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                            color: Colors.amber)),
                    Text(
                        '100 Vertical + 100 Horizontal • Active: ${activeTpl.code}',
                        style: const TextStyle(
                            fontSize: 11, color: Colors.white70)),
                  ],
                ),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Colors.amber),
                onPressed: _open200DesignsGallery,
                child: const Text('Browse',
                    style: TextStyle(
                        color: Colors.black, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),

        // AI Brand Color Picker
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(12)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                children: [
                  Icon(Icons.auto_awesome, color: Colors.amber, size: 20),
                  SizedBox(width: 6),
                  Text('AI Branded Smart Color Picker',
                      style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                          color: Colors.amber)),
                ],
              ),
              const SizedBox(height: 6),
              const Text(
                'Upload school logo above and tap below to auto-extract matching colors.',
                style: TextStyle(fontSize: 11, color: Colors.white70),
              ),
              const SizedBox(height: 10),
              ElevatedButton.icon(
                icon: const Icon(Icons.colorize_outlined),
                label: const Text('Extract AI Palette From Uploaded Logo'),
                onPressed: () async {
                  final logoPath = _design.logoPath;
                  if (logoPath == null || logoPath.isEmpty) {
                    _toast('Upload your logo first!');
                    return;
                  }
                  setState(() {
                    _busy = true;
                    _busyText = 'Evaluating branding tones...';
                  });
                  final palette =
                      await ImageFxEngine.extractBrandingAIColors(logoPath);
                  setState(() {
                    _busy = false;
                    _design.primaryColor = palette.primary;
                    _design.accentColor = palette.accent;
                  });
                  _saveData();
                  _toast('AI Applied Custom Primary & Accent Colors!');
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),

        ExpansionTile(
          title: Text(
              '1. Quick Designs (${_design.isHorizontal ? "Horizontal" : "Vertical"} 1–20)',
              style: const TextStyle(fontWeight: FontWeight.bold)),
          children: [
            Builder(builder: (_) {
              final list = _design.isHorizontal
                  ? TemplateCatalog.horizontal100
                  : TemplateCatalog.vertical100;
              return Column(
                children: [
                  GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      childAspectRatio: 3.1,
                      crossAxisSpacing: 8,
                      mainAxisSpacing: 8,
                    ),
                    itemCount: 20,
                    itemBuilder: (_, i) {
                      final t = list[i];
                      final active = _design.templateIndex == t.id;
                      return InkWell(
                        onTap: () {
                          setState(
                              () => _design = _design.copyWithTemplate(t));
                          _saveData();
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          decoration: BoxDecoration(
                            color: active
                                ? t.primary.withOpacity(0.35)
                                : const Color(0xFF1E293B),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                                color: active ? Colors.amber : Colors.white12,
                                width: active ? 2 : 1),
                          ),
                          child: Row(
                            children: [
                              CircleAvatar(
                                  radius: 8,
                                  backgroundColor: t.primary,
                                  child: CircleAvatar(
                                      radius: 4, backgroundColor: t.accent)),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text('${t.code} ${t.name}',
                                    style: const TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w600),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.apps),
                      label: const Text(
                          'Open All 200 Designs (100 Vertical + 100 Horizontal)'),
                      onPressed: _open200DesignsGallery,
                    ),
                  ),
                ],
              );
            }),
            const SizedBox(height: 10),
          ],
        ),
        ExpansionTile(
          title: const Text('2. CorelDRAW Template & Fields to Show',
              style: TextStyle(fontWeight: FontWeight.bold)),
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Text(
                'Naya CorelDRAW template add karte hi purana template aur built-in header/footer auto-remove ho jayega. Neeche tick karein ki card par kya-kya details dikhani hain:',
                style: TextStyle(fontSize: 11, color: Colors.white70),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      icon: const Icon(Icons.file_upload, size: 17),
                      label: const Text('Add CorelDRAW Template',
                          style: TextStyle(fontSize: 11.5)),
                      onPressed: () async {
                        final res = await FilePicker.platform
                            .pickFiles(type: FileType.image);
                        final filePath = res?.files.single.path;
                        if (filePath != null) {
                          setState(() {
                            _busy = true;
                            _busyText = 'Auto-matching CorelDRAW Template Area...';
                          });
                          final zones = await ImageFxEngine.detectCorelSafeZones(
                              filePath, _design.isHorizontal);
                          setState(() {
                            _busy = false;
                            _design.corelDrawOverlayPath = filePath;
                            _design.applyOverlay = true;
                            _design.customHeaderHeight = zones['headerScale'] ?? 1.0;
                            _design.customFooterHeight = zones['footerScale'] ?? 1.0;
                            _design.overlayPhotoScale = zones['photoScale'] ?? 0.92;
                            _design.overlayPhotoTextGap = zones['gap'] ?? 10.0;
                            _design.overlayPhotoOffsetX = 0.0;
                            _design.overlayPhotoOffsetY = 0.0;
                            _design.overlayTextOffsetX = 0.0;
                            _design.overlayTextOffsetY = zones['textY'] ?? 2.0;
                          });
                          _saveData();
                          _toast('CorelDRAW Template Auto-Matched (Zero Overlap)!');
                        }
                      },
                    ),
                  ),
                  if (_design.corelDrawOverlayPath != null) ...[
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.delete_outline,
                          size: 17, color: Colors.redAccent),
                      label: const Text('Remove',
                          style: TextStyle(
                              fontSize: 11.5, color: Colors.redAccent)),
                      onPressed: () {
                        setState(() {
                          _design.corelDrawOverlayPath = null;
                          _design.applyOverlay = false;
                        });
                        _saveData();
                        _toast('CorelDRAW Template Removed!');
                      },
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Select Details to Show on Card:',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: Colors.amber)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  FilterChip(
                    label: const Text('Name', style: TextStyle(fontSize: 11)),
                    selected: _design.showName,
                    onSelected: (v) {
                      setState(() => _design.showName = v);
                      _saveData();
                    },
                  ),
                  FilterChip(
                    label: const Text('Class', style: TextStyle(fontSize: 11)),
                    selected: _design.showClass,
                    onSelected: (v) {
                      setState(() => _design.showClass = v);
                      _saveData();
                    },
                  ),
                  FilterChip(
                    label: const Text('Roll No', style: TextStyle(fontSize: 11)),
                    selected: _design.showRollNo,
                    onSelected: (v) {
                      setState(() => _design.showRollNo = v);
                      _saveData();
                    },
                  ),
                  FilterChip(
                    label: const Text('Father/Parents', style: TextStyle(fontSize: 11)),
                    selected: _design.showFather,
                    onSelected: (v) {
                      setState(() => _design.showFather = v);
                      _saveData();
                    },
                  ),
                  FilterChip(
                    label: const Text('DOB', style: TextStyle(fontSize: 11)),
                    selected: _design.showDob,
                    onSelected: (v) {
                      setState(() => _design.showDob = v);
                      _saveData();
                    },
                  ),
                  FilterChip(
                    label: const Text('Mobile', style: TextStyle(fontSize: 11)),
                    selected: _design.showMobile,
                    onSelected: (v) {
                      setState(() => _design.showMobile = v);
                      _saveData();
                    },
                  ),
                  FilterChip(
                    label: const Text('Blood Group', style: TextStyle(fontSize: 11)),
                    selected: _design.showBloodGroup,
                    onSelected: (v) {
                      setState(() => _design.showBloodGroup = v);
                      _saveData();
                    },
                  ),
                  FilterChip(
                    label: const Text('Address', style: TextStyle(fontSize: 11)),
                    selected: _design.showAddress,
                    onSelected: (v) {
                      setState(() => _design.showAddress = v);
                      _saveData();
                    },
                  ),
                  FilterChip(
                    label: const Text('PIN', style: TextStyle(fontSize: 11)),
                    selected: _design.showPinCode,
                    onSelected: (v) {
                      setState(() => _design.showPinCode = v);
                      _saveData();
                    },
                  ),
                  FilterChip(
                    label: Text(_design.customField1Label,
                        style: const TextStyle(fontSize: 11)),
                    selected: _design.showCustomField1,
                    onSelected: (v) {
                      setState(() => _design.showCustomField1 = v);
                      _saveData();
                    },
                  ),
                  FilterChip(
                    label: Text(_design.customField2Label,
                        style: const TextStyle(fontSize: 11)),
                    selected: _design.showCustomField2,
                    onSelected: (v) {
                      setState(() => _design.showCustomField2 = v);
                      _saveData();
                    },
                  ),
                  FilterChip(
                    label: const Text('QR Code', style: TextStyle(fontSize: 11)),
                    selected: _design.showQr,
                    onSelected: (v) {
                      setState(() => _design.showQr = v);
                      _saveData();
                    },
                  ),
                  FilterChip(
                    label: const Text('Barcode', style: TextStyle(fontSize: 11)),
                    selected: _design.showBarcode,
                    onSelected: (v) {
                      setState(() {
                        _design.showBarcode = v;
                        if (v) _design.showQr = false;
                      });
                      _saveData();
                    },
                  ),
                  FilterChip(
                    label: const Text('Principal Sign', style: TextStyle(fontSize: 11)),
                    selected: _design.showPrincipalSign,
                    onSelected: (v) {
                      setState(() => _design.showPrincipalSign = v);
                      _saveData();
                    },
                  ),
                ],
              ),
            ),

            const SizedBox(height: 10),
          ],
        ),
        ExpansionTile(
          title: const Text('3. School / Org Info, Logo & Principal Sign',
              style: TextStyle(fontWeight: FontWeight.bold)),
          children: [
            _textInput('School / Company Name', _design.orgName,
                (v) => _design.orgName = v),
            _textInput('Tagline / Affiliation', _design.tagline,
                (v) => _design.tagline = v),
            _textInput('Address & PIN', _design.orgAddress,
                (v) => _design.orgAddress = v),
            _textInput('Emergency Helpline', _design.emergencyPhone,
                (v) => _design.emergencyPhone = v),
            _textInput('Signature Title (e.g. Principal Sign)',
                _design.signLabel, (v) => _design.signLabel = v),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.image),
                    label: const Text('Upload Logo'),
                    onPressed: _pickAndCleanLogo,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.draw),
                    label: const Text('Principal Sign'),
                    onPressed: _pickPrincipalSign,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Align(
              alignment: Alignment.centerLeft,
              child: Text('Logo Shape (Round / Rounded / Square):',
                  style: TextStyle(fontSize: 11.5, color: Colors.amber, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(height: 4),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'circle', label: Text('Round')),
                ButtonSegment(value: 'rounded', label: Text('Rounded')),
                ButtonSegment(value: 'square', label: Text('Square')),
              ],
              selected: {_design.logoShape},
              onSelectionChanged: (s) {
                setState(() => _design.logoShape = s.first);
                _saveData();
              },
            ),
            SwitchListTile(
              dense: true,
              title: const Text('Place School Logo Centered Below School Name'),
              subtitle: const Text('Logo left side ke bajay school name ke neeche aayega'),
              value: _design.centerLogoUnderName,
              onChanged: (v) {
                setState(() => _design.centerLogoUnderName = v);
                _saveData();
              },
            ),
            const SizedBox(height: 6),
            _sliderRow('Logo Corner Side Shift (Left Margin)',
                _design.logoLeftPadding, 0, 26,
                (v) => _design.logoLeftPadding = v),
            SwitchListTile(
              title: const Text('Show Principal Sign on Card'),
              value: _design.showPrincipalSign,
              onChanged: (v) {
                setState(() => _design.showPrincipalSign = v);
                _saveData();
              },
            ),
            SwitchListTile(
              title: const Text('Show Box Above Principal Sign'),
              subtitle: const Text('Sign upload karne par is box me fit hoga',
                  style: TextStyle(fontSize: 10.5, color: Colors.white70)),
              value: _design.showSignBox,
              onChanged: (v) {
                setState(() => _design.showSignBox = v);
                _saveData();
              },
            ),
            CheckboxListTile(
              title: const Text('Auto Remove Signature White BG'),
              value: _design.useSignTransparent,
              onChanged: (v) {
                setState(() => _design.useSignTransparent = v ?? true);
                _saveData();
              },
            ),
            const SizedBox(height: 10),
          ],
        ),
        ExpansionTile(
          title: const Text('4. Photo Shape, Positions & Fonts',
              style: TextStyle(fontWeight: FontWeight.bold)),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Select Card Font (50+ Fonts):',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.amber)),
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        isExpanded: true,
                        dropdownColor: const Color(0xFF0F172A),
                        value: AppFonts.families.contains(_design.fontFamily) ? _design.fontFamily : 'Poppins',
                        items: AppFonts.families.map((f) => DropdownMenuItem(
                          value: f,
                          child: Text(f, style: AppFonts.style(f, const TextStyle(fontSize: 14, color: Colors.white))),
                        )).toList(),
                        onChanged: (v) {
                          if (v != null) {
                            setState(() => _design.fontFamily = v);
                            _saveData();
                          }
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),

            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'rounded', label: Text('Rounded')),
                  ButtonSegment(value: 'circle', label: Text('Circle')),
                  ButtonSegment(value: 'square', label: Text('Square')),
                ],
                selected: {_design.photoShape},
                onSelectionChanged: (s) {
                  setState(() => _design.photoShape = s.first);
                  _saveData();
                },
              ),
            ),
            _sliderRow('School Name Font Size', _design.orgFontSize, 7, 14,
                (v) => _design.orgFontSize = v),
            _sliderRow('Tagline Font Size', _design.taglineFontSize, 5, 9,
                (v) => _design.taglineFontSize = v),
            _colorPickerRow('School Name Text Color', _design.orgTextColor,
                (c) => _design.orgTextColor = c),
            _colorPickerRow('Tagline Text Color', _design.taglineTextColor,
                (c) => _design.taglineTextColor = c),
            _sliderRow('Student Info Font Size', _design.detailsFontSize, 5.5,
                9.5, (v) => _design.detailsFontSize = v),
            _sliderRow('Vertical Position (Push Down)', _design.detailsYOffset,
                0, 14, (v) => _design.detailsYOffset = v),
            _sliderRow('School Name Horizontal Stretch', _design.orgStretchX,
                0.75, 1.45, (v) => _design.orgStretchX = v),
            _sliderRow('Tagline Horizontal Stretch', _design.taglineStretchX,
                0.75, 1.45, (v) => _design.taglineStretchX = v),
            _sliderRow('Bottom Address Horizontal Stretch',
                _design.addressStretchX, 0.75, 1.45,
                (v) => _design.addressStretchX = v),
            const Divider(height: 14),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Bottom Address & Phone Full Customizer:',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.amber)),
              ),
            ),
            SwitchListTile(
              dense: true,
              title: const Text('Show Bottom Address'),
              value: _design.showFooterAddress,
              onChanged: (v) {
                setState(() => _design.showFooterAddress = v);
                _saveData();
              },
            ),
            SwitchListTile(
              dense: true,
              title: const Text('Show Bottom Phone Number'),
              value: _design.showFooterPhone,
              onChanged: (v) {
                setState(() => _design.showFooterPhone = v);
                _saveData();
              },
            ),
            SwitchListTile(
              dense: true,
              title: const Text('Bold Bottom Phone Number'),
              value: _design.footerPhoneBold,
              onChanged: (v) {
                setState(() => _design.footerPhoneBold = v);
                _saveData();
              },
            ),
            _sliderRow('Bottom Address Font Size', _design.footerAddressFontSize,
                4.2, 10.5, (v) => _design.footerAddressFontSize = v),
            _sliderRow('Bottom Phone Font Size', _design.footerPhoneFontSize,
                4.2, 10.5, (v) => _design.footerPhoneFontSize = v),
            _colorPickerRow('Bottom Address & Phone Color',
                _design.footerTextColor, (c) => _design.footerTextColor = c),
            const SizedBox(height: 6),
            _colorPickerRow('Header Color', _design.primaryColor,
                (c) => _design.primaryColor = c),
            _colorPickerRow('Accent Color', _design.accentColor,
                (c) => _design.accentColor = c),
            _colorPickerRow('Details Text Color', _design.detailsTextColor,
                (c) => _design.detailsTextColor = c),
            const Divider(height: 16),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Card Category Mode (Auto Labels):',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.amber)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(
                spacing: 6,
                children: CardLabels.allCategories.map((cat) {
                  return ChoiceChip(
                    label: Text(cat, style: const TextStyle(fontSize: 11)),
                    selected: _design.category == cat,
                    onSelected: (_) {
                      setState(() => _design.category = cat);
                      _saveData();
                    },
                  );
                }).toList(),
              ),
            ),
            const Divider(height: 16),
            SwitchListTile(
              title: const Text('Center School Logo Watermark'),
              subtitle: const Text('Card ke beech me school logo (density full se low tak)',
                  style: TextStyle(fontSize: 10.5, color: Colors.white70)),
              value: _design.showCenterLogoWatermark,
              onChanged: (v) {
                setState(() => _design.showCenterLogoWatermark = v);
                _saveData();
              },
            ),
            if (_design.showCenterLogoWatermark)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: _sliderRow(
                  'Center Logo Density (Low Blur ↔ Full)',
                  _design.centerLogoOpacity,
                  0.05,
                  1.0,
                  (v) => _design.centerLogoOpacity = v,
                ),
              ),
            SwitchListTile(
              title: const Text('Auto QR Code on Card'),
              value: _design.showQr,
              onChanged: (v) {
                setState(() {
                  _design.showQr = v;
                  if (v) _design.showBarcode = false;
                });
                _saveData();
              },
            ),
            SwitchListTile(
              title: const Text('Code128 Barcode on Card'),
              value: _design.showBarcode,
              onChanged: (v) {
                setState(() {
                  _design.showBarcode = v;
                  if (v) _design.showQr = false;
                });
                _saveData();
              },
            ),
          ],
        ),
        ExpansionTile(
          title: const Text('5. Back-Side Rules, Per-Card Back & Session',
              style: TextStyle(fontWeight: FontWeight.bold)),
          children: [
            _textInput('Session Text', _design.sessionText,
                (v) => _design.sessionText = v),
            _textInput('Common Back-Side Instructions (Sabhi Cards Ke Liye)',
                _design.backRules, (v) => _design.backRules = v,
                maxLines: 4),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    icon: const Icon(Icons.add_photo_alternate, size: 17),
                    label: Text(
                      _validFile(_design.backLogoPath) != null
                          ? 'Change Back Logo'
                          : 'Upload Back Logo',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    onPressed: _pickAndCleanBackLogo,
                  ),
                ),
                if (_validFile(_design.backLogoPath) != null) ...[
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.delete_outline,
                        size: 16, color: Colors.redAccent),
                    label: const Text('Remove',
                        style:
                            TextStyle(fontSize: 11.5, color: Colors.redAccent)),
                    onPressed: () {
                      setState(() => _design.backLogoPath = null);
                      _saveData();
                      _toast('Back Logo Removed!');
                    },
                  ),
                ],
              ],
            ),
            SwitchListTile(
              dense: true,
              title: const Text('Show Logo Watermark on Back Side'),
              value: _design.showBackLogo,
              onChanged: (v) {
                setState(() => _design.showBackLogo = v);
                _saveData();
              },
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: FilledButton.tonalIcon(
                icon: const Icon(Icons.edit_note, size: 18),
                label: Text(
                  _currentStudent.customBackText.trim().isNotEmpty
                      ? 'Edit Alag Back (${_currentStudent.name} • Active)'
                      : 'Set Alag Back Only For ${_currentStudent.name}',
                  style: const TextStyle(fontSize: 12),
                ),
                onPressed: () {
                  if (_students.isNotEmpty) {
                    _openStudentDialog(existing: _currentStudent);
                  }
                },
              ),
            ),
          ],
        ),
        if (_isDesktop)
          ExpansionTile(
            initiallyExpanded: true,
            title: const Row(
              children: [
                Icon(Icons.tune, color: Colors.amber, size: 18),
                SizedBox(width: 6),
                Text('6. PC Full Template Customizer',
                    style: TextStyle(
                        fontWeight: FontWeight.bold, color: Colors.amber)),
              ],
            ),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text('Graphic Style:',
                        style: TextStyle(fontSize: 11.5, color: Colors.white70)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: List.generate(TemplateCatalog.styles.length, (sIdx) {
                        final st = TemplateCatalog.styles[sIdx];
                        final activeStyle = TemplateCatalog.getTemplate(
                                _design.templateIndex, _design.isHorizontal)
                            .style ==
                            st.key;
                        return ChoiceChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(st.label,
                              style: const TextStyle(fontSize: 10.5)),
                          selected: activeStyle,
                          onSelected: (_) {
                            final palIdx = _design.templateIndex % 10;
                            final newId = sIdx * 10 + palIdx;
                            final tpl = TemplateCatalog.getTemplate(
                                newId, _design.isHorizontal);
                            setState(() {
                              _design.templateIndex = tpl.id;
                            });
                            _saveData();
                          },
                        );
                      }),
                    ),
                    const SizedBox(height: 8),
                    _sliderRow('Header Height', _design.customHeaderHeight,
                        0.75, 1.35, (v) => _design.customHeaderHeight = v),
                    _sliderRow('Footer Height', _design.customFooterHeight,
                        0.75, 1.35, (v) => _design.customFooterHeight = v),
                    _sliderRow('Photo Left / Right (X)',
                        _design.overlayPhotoOffsetX, -50, 50,
                        (v) => _design.overlayPhotoOffsetX = v),
                    _sliderRow('Photo Up / Down (Y)',
                        _design.overlayPhotoOffsetY, -50, 50,
                        (v) => _design.overlayPhotoOffsetY = v),
                    _sliderRow('Photo Size Scale', _design.overlayPhotoScale,
                        0.6, 1.5, (v) => _design.overlayPhotoScale = v),
                    _sliderRow('Photo Box Width', _design.customPhotoWidthScale,
                        0.5, 2.0, (v) => _design.customPhotoWidthScale = v),
                    _sliderRow('Photo Box Height', _design.customPhotoHeightScale,
                        0.5, 2.0, (v) => _design.customPhotoHeightScale = v),
                    _sliderRow('Photo Border Thickness',
                        _design.customPhotoBorderWidth, 0.5, 4.5,
                        (v) => _design.customPhotoBorderWidth = v),
                    _colorPickerRow('Photo Border Color', _design.photoBorderColor,
                        (c) => _design.photoBorderColor = c),
                    _sliderRow('Details Line Spacing',
                        _design.customDetailsLineSpacing, 0.5, 3.8,
                        (v) => _design.customDetailsLineSpacing = v),
                    _colorPickerRow('Header Text Color', _design.orgTextColor,
                        (c) => _design.orgTextColor = c),
                    const SizedBox(height: 6),
                    const Divider(height: 16),
                    const Text('Card Size (mm) & Duplex Back Shift:',
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: Colors.amber)),
                    _sliderRow('Card Width (CR80 = 54mm)', _design.cardWidthMm,
                        45, 90, (v) => _design.cardWidthMm = v),
                    _sliderRow('Card Height (CR80 = 86mm)', _design.cardHeightMm,
                        70, 125, (v) => _design.cardHeightMm = v),
                    _sliderRow('Duplex Back Shift Left/Right (mm)',
                        _design.backShiftXMm, -5, 5,
                        (v) => _design.backShiftXMm = v),
                    _sliderRow('Duplex Back Shift Up/Down (mm)',
                        _design.backShiftYMm, -5, 5,
                        (v) => _design.backShiftYMm = v),
                    const SizedBox(height: 6),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.restart_alt, size: 16),
                      label: const Text('Reset Customizer to Default'),
                      onPressed: () {
                        setState(() {
                          _design.customHeaderHeight = 1.0;
                          _design.customFooterHeight = 1.0;
                          _design.overlayPhotoOffsetX = 0.0;
                          _design.overlayPhotoOffsetY = 0.0;
                          _design.overlayPhotoScale = 1.0;
                          _design.customPhotoBorderWidth = 2.2;
                          _design.photoBorderColor = 0xFFF59E0B;
                          _design.customPhotoWidthScale = 1.0;
                          _design.customPhotoHeightScale = 1.0;
                          _design.customDetailsLineSpacing = 1.3;
                          _design.detailsYOffset = 2.0;
                          _design.cardWidthMm = 54.0;
                          _design.cardHeightMm = 86.0;
                          _design.backShiftXMm = 0.0;
                          _design.backShiftYMm = 0.0;
                        });
                        _saveData();
                        _toast('Template Customizer Reset!');
                      },
                    ),
                    const SizedBox(height: 10),
                  ],
                ),
              ),
            ],
          ),
        if (_isDesktop)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                icon: const Icon(Icons.design_services),
                label: const Text('Open Full CorelDRAW-Style Design Editor'),
                onPressed: _openCorelStyleEditor,
              ),
            ),
          ),
        if (_isDesktop)
          ExpansionTile(
            title: const Row(
              children: [
                Icon(Icons.layers, color: Colors.lightBlueAccent, size: 18),
                SizedBox(width: 6),
                Text('7. CorelDRAW Freeform Designer (Layers)',
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.lightBlueAccent)),
            ],
          ),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Add Text (Hindi/English), Shapes, Lines, or Stickers and drag them directly on the card:',
                    style: TextStyle(fontSize: 11, color: Colors.white70),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      FilledButton.tonalIcon(
                        icon: const Icon(Icons.title, size: 15),
                        label: const Text('+ Text', style: TextStyle(fontSize: 11)),
                        onPressed: () => _addFreeformLayer('text'),
                      ),
                      FilledButton.tonalIcon(
                        icon: const Icon(Icons.crop_square, size: 15),
                        label: const Text('+ Box', style: TextStyle(fontSize: 11)),
                        onPressed: () => _addFreeformLayer('rect'),
                      ),
                      FilledButton.tonalIcon(
                        icon: const Icon(Icons.circle_outlined, size: 15),
                        label: const Text('+ Circle', style: TextStyle(fontSize: 11)),
                        onPressed: () => _addFreeformLayer('circle'),
                      ),
                      FilledButton.tonalIcon(
                        icon: const Icon(Icons.horizontal_rule, size: 15),
                        label: const Text('+ Line', style: TextStyle(fontSize: 11)),
                        onPressed: () => _addFreeformLayer('line'),
                      ),
                      FilledButton.tonalIcon(
                        icon: const Icon(Icons.add_photo_alternate, size: 15),
                        label: const Text('+ Image', style: TextStyle(fontSize: 11)),
                        onPressed: () async {
                          final p = await _pickSingleImagePath(ImageSource.gallery);
                          if (p != null) _addFreeformLayer('image', imagePath: p);
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (_design.layers.isNotEmpty)
                    ..._design.layers.map((l) {
                      final isSel = _selectedLayerId == l.id;
                      return Card(
                        color: isSel
                            ? const Color(0xFF1E3A8A).withOpacity(0.5)
                            : const Color(0xFF1E293B),
                        child: ListTile(
                          dense: true,
                          title: Text(
                            '${l.type.toUpperCase()} (${l.isBack ? "Back" : "Front"}): ${l.type == "text" ? l.text : l.id.substring(l.id.length - 4)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete, size: 16, color: Colors.redAccent),
                            onPressed: () {
                              setState(() {
                                _design.layers.removeWhere((e) => e.id == l.id);
                                if (_selectedLayerId == l.id) _selectedLayerId = null;
                              });
                              _saveData();
                            },
                          ),
                          onTap: () => setState(() => _selectedLayerId = l.id),
                        ),
                      );
                    }),
                  Builder(builder: (_) {
                    final idx = _design.layers.indexWhere((e) => e.id == _selectedLayerId);
                    if (idx < 0) return const SizedBox.shrink();
                    final sel = _design.layers[idx];
                    return Container(
                      margin: const EdgeInsets.only(top: 6, bottom: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.amber.withOpacity(0.5)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text('Edit Selected Layer:',
                              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: Colors.amber)),
                          const SizedBox(height: 6),
                          if (sel.type == 'text') ...[
                            TextFormField(
                              key: ValueKey('txt_${sel.id}_$_textTokenInsertVersion'),
                              initialValue: sel.text,
                              decoration: const InputDecoration(
                                labelText: 'Text (English / Hindi)',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                              onChanged: (v) {
                                setState(() => sel.text = v);
                                _saveData();
                              },
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              'Dynamic fields — tap to insert at the end of the text above:',
                              style: TextStyle(fontSize: 10.5, color: Colors.white70),
                            ),
                            Wrap(
                              spacing: 5,
                              runSpacing: 2,
                              children: [
                                'student.name',
                                'student.rollNo',
                                'student.className',
                                'student.fatherName',
                                'student.dob',
                                'student.mobile',
                                'student.address',
                                'school.name',
                                'school.tagline',
                                'school.phone',
                                'school.session',
                              ].map((token) => ActionChip(
                                visualDensity: VisualDensity.compact,
                                label: Text(token, style: TextStyle(fontSize: 9.5)),
                                onPressed: () {
                                  setState(() {
                                    sel.text = '${sel.text}{{$token}}';
                                    _textTokenInsertVersion++;
                                  });
                                  _saveData();
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('Inserted {{$token}}'), duration: const Duration(seconds: 1)),
                                  );
                                },
                              )).toList(),
                            ),
                            _sliderRow('Font Size', sel.fontSize, 6, 30,
                                (v) => sel.fontSize = v),
                            DropdownButtonFormField<String>(
                              value: AppFonts.families.contains(sel.fontFamily)
                                  ? sel.fontFamily
                                  : (AppFonts.families.contains(_design.fontFamily)
                                      ? _design.fontFamily
                                      : 'Poppins'),
                              decoration: const InputDecoration(
                                  labelText: 'Font Family', isDense: true),
                              items: AppFonts.families
                                  .map((font) => DropdownMenuItem(
                                        value: font,
                                        child: Text(font,
                                            style: AppFonts.style(
                                                font,
                                                const TextStyle(fontSize: 12))),
                                      ))
                                  .toList(),
                              onChanged: (v) {
                                if (v != null) {
                                  setState(() => sel.fontFamily = v);
                                  _saveData();
                                }
                              },
                            ),
                            Wrap(
                              spacing: 6,
                              runSpacing: 2,
                              children: [
                                FilterChip(
                                  label: const Text('Bold'),
                                  selected: sel.bold,
                                  onSelected: (v) {
                                    setState(() => sel.bold = v);
                                    _saveData();
                                  },
                                ),
                                FilterChip(
                                  label: const Text('Italic'),
                                  selected: sel.italic,
                                  onSelected: (v) {
                                    setState(() => sel.italic = v);
                                    _saveData();
                                  },
                                ),
                                FilterChip(
                                  label: const Text('Underline'),
                                  selected: sel.underline,
                                  onSelected: (v) {
                                    setState(() => sel.underline = v);
                                    _saveData();
                                  },
                                ),
                              ],
                            ),
                            DropdownButtonFormField<String>(
                              value: sel.textAlign,
                              decoration: const InputDecoration(labelText: 'Text Alignment', isDense: true),
                              items: const [
                                DropdownMenuItem(value: 'left', child: Text('Left')),
                                DropdownMenuItem(value: 'center', child: Text('Center')),
                                DropdownMenuItem(value: 'right', child: Text('Right')),
                              ],
                              onChanged: (v) { if (v != null) setState(() => sel.textAlign = v); _saveData(); },
                            ),
                          ],
                          _sliderRow('X Position', sel.x, 0, 320,
                              (v) => sel.x = v),
                          _sliderRow('Y Position', sel.y, 0, 320,
                              (v) => sel.y = v),
                          _sliderRow('Width', sel.width, 10, 340,
                              (v) => sel.width = v),
                          _sliderRow('Height', sel.height, 2, 220,
                              (v) => sel.height = v),
                          _sliderRow('Rotation (Deg)', sel.rotation, -180, 180,
                              (v) => sel.rotation = v),
                          _sliderRow('Opacity', sel.opacity, 0.1, 1.0,
                              (v) => sel.opacity = v),
                          if (sel.type != 'image') ...[
                            _colorPickerRow('Layer Color / Text Color', sel.color,
                                (c) => sel.color = c),
                            _sliderRow('Border Thickness', sel.borderWidth, 0, 8,
                                (v) => sel.borderWidth = v),
                            _colorPickerRow('Border Color', sel.borderColor,
                                (c) => sel.borderColor = c),
                            if (sel.type == 'rect')
                              _sliderRow('Corner Radius', sel.borderRadius, 0, 60,
                                  (v) => sel.borderRadius = v),
                          ],
                        ],
                      ),
                    );
                  }),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 30),
      ],
    );

    if (!isWide) return inspectorList;

    // Desktop PC Split-Screen Studio: Left Fixed Front+Back Live Canvas | Right Inspector Panel
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          flex: 5,
          child: Container(
            color: const Color(0xFF090E1A),
            padding: const EdgeInsets.all(18),
            child: Column(
              children: [
                // Top Desktop Canvas Bar
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF111827),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.badge, color: Colors.amber, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'LIVE STUDIO CANVAS • ${activeTpl.code} (${activeTpl.name})',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: Colors.amber),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Previous Student',
                        icon: const Icon(Icons.chevron_left),
                        onPressed: _selectedIdx > 0
                            ? () => setState(() => _selectedIdx--)
                            : null,
                      ),
                      Text(
                        '${_selectedIdx + 1} / ${_students.length}',
                        style: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                      IconButton(
                        tooltip: 'Next Student',
                        icon: const Icon(Icons.chevron_right),
                        onPressed: _selectedIdx < _students.length - 1
                            ? () => setState(() => _selectedIdx++)
                            : null,
                      ),
                      const SizedBox(width: 4),
                      FilterChip(
                        visualDensity: VisualDensity.compact,
                        label: const Text('Proof Wall',
                            style: TextStyle(fontSize: 11)),
                        selected: _showProofWall,
                        onSelected: (v) => setState(() => _showProofWall = v),
                      ),
                      const SizedBox(width: 4),
                      FilterChip(
                        visualDensity: VisualDensity.compact,
                        label: const Text('Drag Photo',
                            style: TextStyle(fontSize: 11)),
                        selected: _dragPhotoMode,
                        onSelected: (v) => setState(() => _dragPhotoMode = v),
                      ),
                      const SizedBox(width: 6),
                      FilledButton.tonalIcon(
                        icon: const Icon(Icons.hd, size: 16),
                        label: const Text('HD PNG', style: TextStyle(fontSize: 11.5)),
                        onPressed: _exportSingleHdPng,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                // Live Front + Back Side-by-Side Preview OR Multi-Card Proofing Wall
                Expanded(
                  child: _showProofWall
                      ? GridView.builder(
                          padding: const EdgeInsets.all(6),
                          gridDelegate:
                              SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent:
                                _design.isHorizontal ? 290 : 195,
                            crossAxisSpacing: 12,
                            mainAxisSpacing: 12,
                            childAspectRatio:
                                _design.isHorizontal ? 1.38 : 0.62,
                          ),
                          itemCount: _students.length,
                          itemBuilder: (_, idx) {
                            final stu = _students[idx];
                            final isSel = idx == _selectedIdx;
                            return InkWell(
                              onTap: () => setState(() {
                                _selectedIdx = idx;
                                _showProofWall = false;
                              }),
                              child: Container(
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF111827),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: isSel
                                        ? Colors.amber
                                        : Colors.white12,
                                    width: isSel ? 2 : 1,
                                  ),
                                ),
                                child: Column(
                                  children: [
                                    Expanded(
                                      child: LiveIdCardView(
                                        student: stu,
                                        design: _design,
                                        showBack: _showBack,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      '${stu.rollNo} • ${stu.name}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.bold),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        )
                      : Center(
                          child: SingleChildScrollView(
                            child: Wrap(
                              spacing: 24,
                              runSpacing: 20,
                              alignment: WrapAlignment.center,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                        _dragPhotoMode
                                            ? 'FRONT SIDE (DRAG MOUSE TO MOVE PHOTO)'
                                            : 'FRONT SIDE',
                                        style: TextStyle(
                                            fontSize: 11,
                                            letterSpacing: 1,
                                            fontWeight: FontWeight.bold,
                                            color: _dragPhotoMode
                                                ? Colors.amber
                                                : Colors.white60)),
                                    const SizedBox(height: 8),
                                    GestureDetector(
                                      onPanUpdate: _dragPhotoMode
                                          ? (d) {
                                              setState(() {
                                                _design.overlayPhotoOffsetX =
                                                    (_design.overlayPhotoOffsetX +
                                                            d.delta.dx * 0.6)
                                                        .clamp(-60.0, 60.0);
                                                _design.overlayPhotoOffsetY =
                                                    (_design.overlayPhotoOffsetY +
                                                            d.delta.dy * 0.6)
                                                        .clamp(-60.0, 60.0);
                                              });
                                            }
                                          : null,
                                      onPanEnd: _dragPhotoMode
                                          ? (_) => _saveData()
                                          : null,
                                      child: ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth:
                                              _design.isHorizontal ? 330 : 215,
                                          maxHeight: 350,
                                        ),
                                        child: LiveIdCardView(
                                          student: _currentStudent,
                                          design: _design,
                                          showBack: false,
                                          selectedLayerId: _selectedLayerId,
                                          onSelectLayer: (id) =>
                                              setState(() => _selectedLayerId = id),
                                          onDragLayer: (id, dx, dy) {
                                            final i = _design.layers.indexWhere((e) => e.id == id);
                                            if (i >= 0) {
                                              setState(() {
                                                _selectedLayerId = id;
                                                _design.layers[i].x = (_design.layers[i].x + dx).clamp(0, 330);
                                                _design.layers[i].y = (_design.layers[i].y + dy).clamp(0, 330);
                                              });
                                              _saveData();
                                            }
                                          },
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Text('BACK SIDE',
                                        style: TextStyle(
                                            fontSize: 11,
                                            letterSpacing: 1,
                                            fontWeight: FontWeight.bold,
                                            color: Colors.white60)),
                                    const SizedBox(height: 8),
                                    ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxWidth:
                                            _design.isHorizontal ? 330 : 215,
                                        maxHeight: 350,
                                      ),
                                      child: LiveIdCardView(
                                        student: _currentStudent,
                                        design: _design,
                                        showBack: true,
                                        selectedLayerId: _selectedLayerId,
                                        onSelectLayer: (id) =>
                                            setState(() => _selectedLayerId = id),
                                        onDragLayer: (id, dx, dy) {
                                          final i = _design.layers.indexWhere((e) => e.id == id);
                                          if (i >= 0) {
                                            setState(() {
                                              _selectedLayerId = id;
                                              _design.layers[i].x = (_design.layers[i].x + dx).clamp(0, 330);
                                              _design.layers[i].y = (_design.layers[i].y + dy).clamp(0, 330);
                                            });
                                            _saveData();
                                          }
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                ),
                const SizedBox(height: 10),
                Text(
                  'Active: ${_currentStudent.name} (${_currentStudent.className} • Roll: ${_currentStudent.rollNo})   |   Shortcuts: Ctrl+P Print • Ctrl+S Save • Ctrl+I Excel • ←/→ Student',
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                ),
              ],
            ),
          ),
        ),
        const VerticalDivider(width: 1, color: Colors.white12),
        SizedBox(
          width: 360,
          child: inspectorList,
        ),
      ],
    );
  }

  // ======================= TAB 2: CAMERA & AI =======================

  Widget _buildShootTab() {
    final s = _currentStudent;
    final File? photoFile = _validFile(s.photoPath);

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(14)),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Student ${_selectedIdx + 1} of ${_students.length}',
                      style: const TextStyle(
                          color: Colors.amber, fontWeight: FontWeight.bold)),
                  Row(
                    children: [
                      const Text('Auto-Next', style: TextStyle(fontSize: 12)),
                      Switch(
                          value: _autoAdvanceShoot,
                          onChanged: (v) =>
                              setState(() => _autoAdvanceShoot = v)),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Container(
                width: 114,
                height: 146,
                decoration: BoxDecoration(
                  color: Colors.white12,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.amber, width: 2),
                ),
                clipBehavior: Clip.antiAlias,
                child: photoFile != null
                    ? Image.file(photoFile, fit: BoxFit.cover)
                    : const Icon(Icons.person, size: 54, color: Colors.white54),
              ),
              const SizedBox(height: 10),
              Text(s.name,
                  style: const TextStyle(
                      fontSize: 19, fontWeight: FontWeight.bold)),
              Text('${s.className}  •  Roll No: ${s.rollNo}',
                  style: const TextStyle(color: Colors.white70)),
              const SizedBox(height: 12),

              // AI Face Crop + Studio Background Remover Controls
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                    color: Colors.blue.withOpacity(0.14),
                    borderRadius: BorderRadius.circular(12),
                    border:
                        Border.all(color: Colors.blueAccent.withOpacity(0.3))),
                child: Column(
                  children: [
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Auto Face Area Zoom & Crop (3:4)',
                          style: TextStyle(
                              fontSize: 12, fontWeight: FontWeight.bold)),
                      subtitle: const Text(
                          'Badi/full-body photo se sirf face + shoulders auto-set karega',
                          style:
                              TextStyle(fontSize: 10, color: Colors.white70)),
                      value: _design.useAutoFaceCrop,
                      onChanged: (v) {
                        setState(() => _design.useAutoFaceCrop = v);
                        _saveData();
                      },
                    ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Auto Color & Light Enhancement',
                          style: TextStyle(
                              fontSize: 12, fontWeight: FontWeight.bold)),
                      value: _design.useAutoPhotoCorrection,
                      onChanged: (v) {
                        setState(() => _design.useAutoPhotoCorrection = v);
                        _saveData();
                      },
                    ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('AI Studio Background Remove & Replace',
                          style: TextStyle(
                              fontSize: 12, fontWeight: FontWeight.bold)),
                      subtitle: const Text(
                          'Wall/background hata kar smooth studio backdrop lagata hai',
                          style:
                              TextStyle(fontSize: 10, color: Colors.white70)),
                      value: _design.usePhotoBackgroundChanger,
                      onChanged: (v) {
                        setState(() => _design.usePhotoBackgroundChanger = v);
                        _saveData();
                      },
                    ),
                    if (_design.usePhotoBackgroundChanger) ...[
                      _sliderRow(
                        'BG Remove Strength (Agar wall bache toh badhayein)',
                        _design.bgRemoveSensitivity,
                        22,
                        82,
                        (v) => _design.bgRemoveSensitivity = v,
                      ),
                      _colorPickerRow('Studio BG Color', _design.photoBgColor,
                          (c) => _design.photoBgColor = c),
                      const SizedBox(height: 6),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF0F766E)),
                          icon: const Icon(Icons.auto_awesome, size: 17),
                          label: const Text(
                              'Apply This Studio BG Color to ALL Students'),
                          onPressed: () {
                            setState(() =>
                                _design.usePhotoBackgroundChanger = true);
                            _saveData();
                            _batchAutoFixAllPhotos();
                          },
                        ),
                      ),
                    ],
                    if (photoFile != null) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.tonalIcon(
                          icon: const Icon(Icons.auto_fix_high, size: 18),
                          label: const Text(
                              'Re-Apply Face Crop & AI BG on This Photo'),
                          onPressed: _reprocessCurrentStudentPhoto,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          backgroundColor: const Color(0xFF2563EB)),
                      icon: const Icon(Icons.camera_alt),
                      label: const Text('CLICK PHOTO'),
                      onPressed: () => _capturePhotoForStudent(
                          s, ImageSource.camera,
                          advanceIfShootTab: true),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14)),
                      icon: const Icon(Icons.photo_library),
                      label: const Text('GALLERY'),
                      onPressed: () => _capturePhotoForStudent(
                          s, ImageSource.gallery,
                          advanceIfShootTab: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton.icon(
                    icon: const Icon(Icons.arrow_back),
                    label: const Text('Previous'),
                    onPressed: _selectedIdx > 0
                        ? () => setState(() => _selectedIdx--)
                        : null,
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.arrow_forward),
                    label: const Text('Next Student'),
                    onPressed: _selectedIdx < _students.length - 1
                        ? () => setState(() => _selectedIdx++)
                        : null,
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        FilledButton.tonalIcon(
          style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14)),
          icon: const Icon(Icons.auto_fix_high),
          label: const Text('Bulk Auto-Match Photos (Folder / Multi-Select)'),
          onPressed: _showBulkPhotoMatchSheet,
        ),
      ],
    );
  }

  // ======================= TAB 3: BULK DATA (CLICK PHOTO ON EVERY ROW) =======================

  Widget _buildDataTab() {
    final photoDone =
        _students.where((s) => _validFile(s.photoPath) != null).length;

    final visible = _students.where((s) {
      if (_missingPhotoOnly && _validFile(s.photoPath) != null) {
        return false;
      }
      if (_searchQuery.isEmpty) return true;
      return s.name.toLowerCase().contains(_searchQuery) ||
          s.rollNo.toLowerCase().contains(_searchQuery) ||
          s.className.toLowerCase().contains(_searchQuery);
    }).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.amber,
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                  ),
                  icon: const Icon(Icons.document_scanner, size: 15),
                  label: const Text('Paper→Excel',
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
                  onPressed: _openPaperToExcelSheet,
                ),
                const SizedBox(width: 6),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                  ),
                  icon: const Icon(Icons.upload_file, size: 15),
                  label: const Text('Import', style: TextStyle(fontSize: 11.5)),
                  onPressed: _importExcel,
                ),
                const SizedBox(width: 6),
                FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                  ),
                  icon: const Icon(Icons.auto_fix_high, size: 15),
                  label: const Text('Bulk Photos', style: TextStyle(fontSize: 11.5)),
                  onPressed: _showBulkPhotoMatchSheet,
                ),
                const SizedBox(width: 6),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                  icon: const Icon(Icons.person_add, size: 15),
                  label: const Text('Add', style: TextStyle(fontSize: 11.5)),
                  onPressed: () => _openStudentDialog(),
                ),
                const SizedBox(width: 6),
                FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                  icon: const Icon(Icons.more_horiz, size: 16, color: Colors.amber),
                  label: const Text('More',
                      style: TextStyle(fontSize: 11.5, color: Colors.amber, fontWeight: FontWeight.bold)),
                  onPressed: () => showModalBottomSheet(
                    context: context,
                    backgroundColor: const Color(0xFF0F172A),
                    shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
                    builder: (ctx) => Padding(
                      padding: const EdgeInsets.all(16),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            icon: const Icon(Icons.download, size: 16),
                            label: const Text('Sample Excel'),
                            onPressed: () {
                              Navigator.pop(ctx);
                              _downloadSampleExcel();
                            },
                          ),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.save_alt, size: 16),
                            label: const Text('Export Excel'),
                            onPressed: () {
                              Navigator.pop(ctx);
                              _exportCurrentExcel();
                            },
                          ),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.fact_check, size: 16, color: Colors.amber),
                            label: const Text('Data Audit', style: TextStyle(color: Colors.amber)),
                            onPressed: () {
                              Navigator.pop(ctx);
                              _checkDuplicatesAndErrors();
                            },
                          ),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.share, size: 16, color: Colors.greenAccent),
                            label: const Text('Missing Photo List', style: TextStyle(color: Colors.greenAccent)),
                            onPressed: () {
                              Navigator.pop(ctx);
                              _shareMissingPhotoList();
                            },
                          ),
                          FilledButton.tonalIcon(
                            icon: const Icon(Icons.auto_fix_high, size: 16, color: Colors.amber),
                            label: const Text('Batch AI Fix All Photos'),
                            onPressed: () {
                              Navigator.pop(ctx);
                              _batchAutoFixAllPhotos();
                            },
                          ),
                          OutlinedButton.icon(
                            icon: Icon(
                              _selectedStudentIds.length == _students.length
                                  ? Icons.deselect
                                  : Icons.select_all,
                              size: 16,
                            ),
                            label: Text(
                              _selectedStudentIds.length == _students.length
                                  ? 'Unselect All'
                                  : 'Select All (${_students.length})',
                            ),
                            onPressed: () {
                              Navigator.pop(ctx);
                              setState(() {
                                if (_selectedStudentIds.length == _students.length) {
                                  _selectedStudentIds.clear();
                                } else {
                                  _selectedStudentIds
                                    ..clear()
                                    ..addAll(_students.map((s) => s.id));
                                }
                              });
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_selectedStudentIds.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 4),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF16A34A),
                      padding: const EdgeInsets.symmetric(vertical: 8),
                    ),
                    icon: const Icon(Icons.print, size: 15),
                    label: Text('Print (${_selectedStudentIds.length})',
                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
                    onPressed: () {
                      final selList = _students
                          .where((s) => _selectedStudentIds.contains(s.id))
                          .toList();
                      if (selList.isNotEmpty) {
                        _openCustomSheetPrintDialog(selList);
                      }
                    },
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.redAccent,
                      padding: const EdgeInsets.symmetric(vertical: 8),
                    ),
                    icon: const Icon(Icons.delete_sweep, size: 15),
                    label: Text('Delete (${_selectedStudentIds.length})',
                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
                    onPressed: () {
                      final count = _selectedStudentIds.length;
                      showDialog(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          backgroundColor: const Color(0xFF0F172A),
                          title: const Text('Delete Selected Cards?'),
                          content: Text(
                              'Kya aap selected $count students ke ID cards permanently delete karna chahte hain?'),
                          actions: [
                            TextButton(
                                onPressed: () => Navigator.pop(ctx),
                                child: const Text('Cancel')),
                            FilledButton(
                              style: FilledButton.styleFrom(
                                  backgroundColor: Colors.redAccent),
                              onPressed: () {
                                setState(() {
                                  _students.removeWhere(
                                      (s) => _selectedStudentIds.contains(s.id));
                                  _selectedStudentIds.clear();
                                  if (_selectedIdx >= _students.length) {
                                    _selectedIdx = 0;
                                  }
                                });
                                _saveData();
                                Navigator.pop(ctx);
                                _toast('$count Students Deleted!');
                              },
                              child: const Text('Delete'),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  onChanged: (v) =>
                      setState(() => _searchQuery = v.trim().toLowerCase()),
                  decoration: InputDecoration(
                    hintText: 'Search Roll No / Name...',
                    prefixIcon: const Icon(Icons.search, size: 18),
                    isDense: true,
                    filled: true,
                    fillColor: const Color(0xFF1E293B),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: Text('No Photo (${_students.length - photoDone})',
                    style: const TextStyle(fontSize: 11)),
                selected: _missingPhotoOnly,
                onSelected: (v) => setState(() => _missingPhotoOnly = v),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Photos Ready: $photoDone / ${_students.length}',
                style: const TextStyle(
                    fontSize: 11.5,
                    color: Colors.amber,
                    fontWeight: FontWeight.bold),
              ),
              Row(
                children: [
                  const Text('Auto Face + BG', style: TextStyle(fontSize: 11)),
                  Transform.scale(
                    scale: 0.78,
                    child: Switch(
                      value: _design.useAutoFaceCrop,
                      onChanged: (v) {
                        setState(() {
                          _design.useAutoFaceCrop = v;
                          _design.useAutoPhotoCorrection = v;
                        });
                        _saveData();
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: visible.length,
            itemBuilder: (_, i) {
              final s = visible[i];
              final realIdx = _students.indexOf(s);
              final File? photoFile = _validFile(s.photoPath);
              final bool hasPhoto = photoFile != null;

              return Card(
                color: const Color(0xFF1E293B),
                margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Row(
                    children: [
                      Checkbox(
                        visualDensity: VisualDensity.compact,
                        value: _selectedStudentIds.contains(s.id),
                        onChanged: (v) {
                          setState(() {
                            if (v == true) {
                              _selectedStudentIds.add(s.id);
                            } else {
                              _selectedStudentIds.remove(s.id);
                            }
                          });
                        },
                      ),
                      GestureDetector(
                        onTap: () {
                          setState(() {
                            _selectedIdx = realIdx;
                            _tab = 0;
                          });
                        },
                        child: CircleAvatar(
                          radius: 24,
                          backgroundColor: Colors.white12,
                          backgroundImage:
                              photoFile != null ? FileImage(photoFile) : null,
                          child: photoFile != null
                              ? null
                              : const Icon(Icons.person, color: Colors.white70),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: InkWell(
                          onTap: () {
                            setState(() {
                              _selectedIdx = realIdx;
                              _tab = 0;
                            });
                          },
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('${s.rollNo} - ${s.name}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13.5)),
                              Text('${s.className} • ${s.fatherName}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 11, color: Colors.white70)),
                            ],
                          ),
                        ),
                      ),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: hasPhoto
                              ? const Color(0xFF16A34A)
                              : const Color(0xFF2563EB),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 6),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        icon: const Icon(Icons.camera_alt, size: 15),
                        label: Text(hasPhoto ? 'Retake' : 'Click',
                            style: const TextStyle(
                                fontSize: 11, fontWeight: FontWeight.bold)),
                        onPressed: () =>
                            _capturePhotoForStudent(s, ImageSource.camera),
                      ),
                      const SizedBox(width: 2),
                      IconButton(
                        tooltip: 'Gallery Photo',
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints(minWidth: 30, minHeight: 30),
                        icon: const Icon(Icons.photo_library,
                            size: 18, color: Colors.amber),
                        onPressed: () =>
                            _capturePhotoForStudent(s, ImageSource.gallery),
                      ),
                      IconButton(
                        tooltip: 'Download HD Card',
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints(minWidth: 30, minHeight: 30),
                        icon: const Icon(Icons.download_for_offline,
                            size: 19, color: Colors.lightBlueAccent),
                        onPressed: () => _exportSingleHdPng(s),
                      ),
                      PopupMenuButton<String>(
                        padding: EdgeInsets.zero,
                        icon: const Icon(Icons.more_vert, size: 19),
                        onSelected: (action) {
                          if (action == 'download_hd') {
                            _exportSingleHdPng(s);
                          } else if (action == 'download_pdf') {
                            PdfEngine.generateSinglePdf(s, _design, isBack: _showBack).then((bytes) {
                              _saveBytesWithFolderPopup(bytes, '${s.rollNo}_CR80.pdf', 'Download CR80 PDF (${s.name})');
                            });
                          } else if (action == 'edit') {
                            _openStudentDialog(existing: s);
                          } else if (action == 'preview') {
                            setState(() {
                              _selectedIdx = realIdx;
                              _tab = 0;
                            });
                          } else if (action == 'bg') {
                            setState(() {
                              _selectedIdx = realIdx;
                              _tab = 1;
                            });
                          } else if (action == 'delete') {
                            setState(() => _students.removeAt(realIdx));
                            _saveData();
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                              value: 'download_hd',
                              child: Text('Download HD Card (PNG)')),
                          PopupMenuItem(
                              value: 'download_pdf',
                              child: Text('Download CR80 Card (PDF)')),
                          PopupMenuItem(
                              value: 'preview', child: Text('Preview Card')),
                          PopupMenuItem(
                              value: 'bg', child: Text('Edit Photo / BG')),
                          PopupMenuItem(
                              value: 'edit', child: Text('Edit Details')),
                          PopupMenuItem(
                              value: 'delete',
                              child: Text('Delete Student',
                                  style: TextStyle(color: Colors.redAccent))),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // ======================= TAB 4: EXPORT =======================

  Widget _buildExportTab() {
    final classes = <String>{'ALL'};
    for (final s in _students) {
      if (s.className.trim().isNotEmpty) classes.add(s.className.trim());
    }
    if (!classes.contains(_exportClassFilter)) _exportClassFilter = 'ALL';
    final targetList = _exportTargetStudents;

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        // Class-wise Print Filter
        Container(
          padding: const EdgeInsets.all(10),
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: const Color(0xFF1E293B),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.amber.withOpacity(0.5)),
          ),
          child: Row(
            children: [
              const Icon(Icons.filter_list, color: Colors.amber, size: 20),
              const SizedBox(width: 8),
              const Text('Print Filter:', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold)),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isDense: true,
                    dropdownColor: const Color(0xFF0F172A),
                    value: _exportClassFilter,
                    items: classes
                        .map((c) => DropdownMenuItem(
                              value: c,
                              child: Text(
                                c == 'ALL'
                                    ? 'All Students (${_students.length})'
                                    : '$c (${_students.where((s) => s.className.trim() == c).length})',
                                style: const TextStyle(fontSize: 12.5),
                              ),
                            ))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setState(() => _exportClassFilter = v);
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        _exportCard(
          '1. Direct Print Final A4 PDF (10 Cards/Sheet • ${targetList.length})',
          'Clean CR80 size (54×86mm / 86×54mm) ready for your own cutting.',
          Icons.print,
          const Color(0xFF16A34A),
          () async {
            setState(() {
              _busy = true;
              _busyText = 'Generating HD A4 PDF...';
            });
            try {
              final pdfBytes = await PdfEngine.generateA4ProofPdf(
                  targetList, _design,
                  perPage: 10, includeBack: false);
              setState(() => _busy = false);
              await Printing.layoutPdf(
                name: '${_design.orgName.replaceAll(' ', '_')}_A4.pdf',
                onLayout: (_) async => pdfBytes,
              );
            } catch (e) {
              setState(() => _busy = false);
              _toast('PDF Error: $e');
            }
          },
        ),
        _exportCard(
          '2. Direct Print Front + Back Duplex A4 PDF',
          'Auto-mirrored back side for double-sided printing (10 Cards/A4).',
          Icons.flip,
          const Color(0xFF2563EB),
          () async {
            setState(() {
              _busy = true;
              _busyText = 'Generating Duplex A4 PDF...';
            });
            try {
              final pdfBytes = await PdfEngine.generateA4ProofPdf(
                  targetList, _design,
                  perPage: 10, includeBack: true);
              setState(() => _busy = false);
              await Printing.layoutPdf(
                name: '${_design.orgName.replaceAll(' ', '_')}_Duplex_A4.pdf',
                onLayout: (_) async => pdfBytes,
              );
            } catch (e) {
              setState(() => _busy = false);
              _toast('PDF Error: $e');
            }
          },
        ),
        _exportCard(
          '3. Client Approval "SAMPLE PROOF" A4 PDF',
          'Adds red SAMPLE PROOF watermark for school approval before printing.',
          Icons.verified_outlined,
          const Color(0xFFEA580C),
          () async {
            setState(() {
              _busy = true;
              _busyText = 'Generating Client Proof PDF...';
            });
            try {
              final pdfBytes = await PdfEngine.generateA4ProofPdf(
                  targetList, _design,
                  perPage: 10, includeBack: false, isProof: true);
              setState(() => _busy = false);
              await _saveBytesWithFolderPopup(pdfBytes,
                  'Krishna_CLIENT_PROOF_A4.pdf', 'Share Client Proof PDF');
            } catch (e) {
              setState(() => _busy = false);
              _toast('Error: $e');
            }
          },
        ),
        _exportCard(
          '4. Save 9-Up Portrait A4 Sheet PDF',
          '3x3 upright CR80 A4 layout.',
          Icons.grid_view,
          const Color(0xFF7C3AED),
          () async {
            setState(() {
              _busy = true;
              _busyText = 'Generating 9-Up A4 PDF...';
            });
            try {
              final pdfBytes = await PdfEngine.generateA4ProofPdf(
                  targetList, _design,
                  perPage: 9, includeBack: false);
              setState(() => _busy = false);
              await _saveBytesWithFolderPopup(
                  pdfBytes, 'Krishna_A4_9Up.pdf', 'Save 9-Up A4 PDF');
            } catch (e) {
              setState(() => _busy = false);
              _toast('Error: $e');
            }
          },
        ),
        _exportCard(
          '5. Single Card HD PNG (300 DPI • ${_currentStudent.name})',
          'Ultra-sharp 300 DPI PNG image of single student card to download/share.',
          Icons.hd,
          const Color(0xFF059669),
          _exportSingleHdPng,
        ),
        _exportCard(
          '6. Bulk 300 DPI HD PNG Cards (ZIP)',
          'Exports all students as sharp 300 DPI HD PNG cards inside a ZIP.',
          Icons.archive,
          const Color(0xFF0891B2),
          _exportBulkHdZip,
        ),
        _exportCard(
          '7. Commercial Sheet (12×18 25-Up / 21-Up / A3 / PVC Tray)',
          '12×18 inch par exact 54×86mm ke 25 cards (5×5 grid) + Bleed & Crop Marks.',
          Icons.layers,
          const Color(0xFFD97706),
          () => _openCustomSheetPrintDialog(targetList),
        ),
        _exportCard(
          '8. Professional Bill / Invoice PDF (Shree Krishna Graphics)',
          'Branded Invoice with Advance Paid, Balance Due, GST & Authorized Signatory.',
          Icons.receipt_long,
          const Color(0xFF1D4ED8),
          () => _openBillOrQuotationDialog(isQuotation: false),
        ),
        _exportCard(
          '9. Professional Quotation PDF (Alag Quotation)',
          'Branded Client Quotation with Validity Days, Terms & Estimated Total.',
          Icons.request_quote,
          const Color(0xFF0F766E),
          () => _openBillOrQuotationDialog(isQuotation: true),
        ),
        _exportCard(
          '10. Single CR80 Card Vector PDF (${_currentStudent.name})',
          'Exact 54×86mm / 86×54mm PVC printer-ready PDF.',
          Icons.badge,
          const Color(0xFFDC2626),
          () async {
            final bytes = await PdfEngine.generateSinglePdf(
                _currentStudent, _design,
                isBack: _showBack);
            await _saveBytesWithFolderPopup(bytes,
                '${_currentStudent.rollNo}_CR80.pdf', 'Save Single CR80 PDF');
          },
        ),
      ],
    );
  }

  Widget _exportCard(String title, String sub, IconData icon, Color color,
      VoidCallback onTap) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
          color: const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white12)),
      child: ListTile(
        contentPadding: const EdgeInsets.all(14),
        leading: CircleAvatar(
            backgroundColor: color, child: Icon(icon, color: Colors.white)),
        title: Text(title,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
        subtitle: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(sub,
                style: const TextStyle(fontSize: 11, color: Colors.white70))),
        onTap: onTap,
      ),
    );
  }

  // ======================= HELPERS & DIALOGS =======================

  Widget _textInput(String label, String initial, Function(String) onChanged,
      {int maxLines = 1}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextFormField(
        initialValue: initial,
        maxLines: maxLines,
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          filled: true,
          fillColor: const Color(0xFF1E293B),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
        ),
        onChanged: (v) {
          setState(() => onChanged(v));
          _saveData();
        },
      ),
    );
  }

  Widget _sliderRow(String label, double val, double min, double max,
      Function(double) onChanged) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(child: Text(label, style: const TextStyle(fontSize: 11.5))),
            Text(val.toStringAsFixed(1),
                style: const TextStyle(
                    fontSize: 12,
                    color: Colors.amber,
                    fontWeight: FontWeight.bold)),
          ],
        ),
        Slider(
          value: val.clamp(min, max).toDouble(),
          min: min,
          max: max,
          onChanged: (v) {
            setState(() => onChanged(v));
            _saveData();
          },
        ),
      ],
    );
  }

  Widget _colorPickerRow(
      String label, int currentHex, Function(int) onPicked) {
    const swatches = [
      0xFF1D4ED8, // Studio Blue
      0xFF0284C7, // Sky Blue
      0xFFFFFFFF, // Pure White
      0xFFDC2626, // Studio Red
      0xFF1E3A8A, // Navy
      0xFF065F46, // Emerald
      0xFF64748B, // Studio Grey
      0xFF0F172A, // Charcoal
      0xFFC2410C, // Saffron
      0xFF581C87, // Purple
      0xFFF59E0B, // Gold
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontSize: 12)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: swatches.map((hex) {
              final selected = currentHex == hex;
              return GestureDetector(
                onTap: () {
                  setState(() => onPicked(hex));
                  _saveData();
                },
                child: Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: Color(hex),
                    shape: BoxShape.circle,
                    border: Border.all(
                        color: selected ? Colors.amber : Colors.white30,
                        width: selected ? 2.8 : 1),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Future<void> _openStudentDialog({Student? existing}) async {
    final rollC = TextEditingController(text: existing?.rollNo ?? '');
    final nameC = TextEditingController(text: existing?.name ?? '');
    final clsC = TextEditingController(text: existing?.className ?? '');
    final fatherC = TextEditingController(text: existing?.fatherName ?? '');
    final dobC = TextEditingController(text: existing?.dob ?? '');
    final mobC = TextEditingController(text: existing?.mobile ?? '');
    final bloodC = TextEditingController(text: existing?.bloodGroup ?? '');
    final addrC = TextEditingController(text: existing?.address ?? '');
    final pinC = TextEditingController(text: existing?.pinCode ?? '');
    final backC = TextEditingController(text: existing?.customBackText ?? '');
    final cf1C = TextEditingController(text: existing?.customField1 ?? '');
    final cf2C = TextEditingController(text: existing?.customField2 ?? '');

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF0F172A),
        title: Text(existing == null
            ? 'Add New ${CardLabels.personTitle(_design.category)}'
            : 'Edit ${CardLabels.personTitle(_design.category)}'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _dialogField(CardLabels.idLabel(_design.category), rollC),
              _dialogField('${CardLabels.personTitle(_design.category)} Name', nameC),
              _dialogField(CardLabels.classLabel(_design.category), clsC),
              _dialogField(CardLabels.fatherLabel(_design.category), fatherC),
              _dialogField(CardLabels.dobLabel(_design.category), dobC),
              _dialogField('Mobile Number', mobC),
              _dialogField('Blood Group', bloodC),
              _dialogField('Address', addrC),
              _dialogField('PIN Code', pinC),
              _dialogField(_design.customField1Label, cf1C),
              _dialogField(_design.customField2Label, cf2C),
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TextField(
                  controller: backC,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Custom Back Side Text (Optional - Alag Back)',
                    hintText: 'Khali chhodein toh common school rules dikhenge',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (nameC.text.trim().isEmpty) return;
              setState(() {
                if (existing != null) {
                  existing.rollNo = rollC.text.trim();
                  existing.name = nameC.text.trim();
                  existing.className = clsC.text.trim();
                  existing.fatherName = fatherC.text.trim();
                  existing.dob = dobC.text.trim();
                  existing.mobile = mobC.text.trim();
                  existing.bloodGroup = bloodC.text.trim();
                  existing.address = addrC.text.trim();
                  existing.pinCode = pinC.text.trim();
                  existing.customBackText = backC.text.trim();
                  existing.customField1 = cf1C.text.trim();
                  existing.customField2 = cf2C.text.trim();
                } else {
                  _students.add(Student(
                    id: DateTime.now().millisecondsSinceEpoch.toString(),
                    rollNo: rollC.text.trim(),
                    name: nameC.text.trim(),
                    className: clsC.text.trim(),
                    fatherName: fatherC.text.trim(),
                    dob: dobC.text.trim(),
                    mobile: mobC.text.trim(),
                    bloodGroup: bloodC.text.trim(),
                    address: addrC.text.trim(),
                    pinCode: pinC.text.trim(),
                    customBackText: backC.text.trim(),
                    customField1: cf1C.text.trim(),
                    customField2: cf2C.text.trim(),
                  ));
                }
              });
              _saveData();
              Navigator.pop(ctx);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Widget _dialogField(String label, TextEditingController controller) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextField(
        controller: controller,
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          border: const OutlineInputBorder(),
        ),
      ),
    );
  }
}

// Hindi/English matching helpers: transliterate Devanagari names so
// English photo filenames (e.g. Rahul_Sharma.jpg) can match Hindi Excel names.
String transliterateHindiToRoman(String input) {
  const consonants = <String, String>{
    'क':'k','ख':'kh','ग':'g','घ':'gh','ङ':'n','च':'ch','छ':'chh','ज':'j','झ':'jh','ञ':'ny',
    'ट':'t','ठ':'th','ड':'d','ढ':'dh','ण':'n','त':'t','थ':'th','द':'d','ध':'dh','न':'n',
    'प':'p','फ':'ph','ब':'b','भ':'bh','म':'m','य':'y','र':'r','ल':'l','व':'v',
    'श':'sh','ष':'sh','स':'s','ह':'h','क़':'q','ख़':'kh','ग़':'g','ज़':'z','ड़':'r','ढ़':'rh','फ़':'f',
  };
  const vowels = <String, String>{
    'अ':'a','आ':'a','इ':'i','ई':'i','उ':'u','ऊ':'u','ऋ':'ri','ए':'e','ऐ':'ai','ओ':'o','औ':'au',
    'ा':'a','ि':'i','ी':'i','ु':'u','ू':'u','ृ':'ri','े':'e','ै':'ai','ो':'o','ौ':'au',
  };
  final runes = input.toLowerCase().runes.map(String.fromCharCode).toList();
  final out = StringBuffer();
  for (int i=0; i<runes.length; i++) {
    final ch=runes[i];
    if (consonants.containsKey(ch)) {
      out.write(consonants[ch]);
      if (i+1<runes.length && runes[i+1]=='्') { i++; }
      else if (i+1<runes.length && vowels.containsKey(runes[i+1]) && runes[i+1].codeUnitAt(0)>=0x093E) {
        out.write(vowels[runes[++i]]);
      } else if (i+1>=runes.length || runes[i+1]!='़') {
        out.write('a');
      }
    } else if (vowels.containsKey(ch)) {
      out.write(vowels[ch]);
    } else if (ch=='ं' || ch=='ँ' || ch=='ः') {
      out.write('n');
    } else if (RegExp(r'[a-z0-9]').hasMatch(ch)) {
      out.write(ch);
    } else if (ch.trim().isEmpty) {
      out.write(' ');
    }
  }
  return out.toString();
}

String crossScriptPhotoMatchKey(String value) {
  final roman = transliterateHindiToRoman(value);
  // Remove vowels as a tolerant fallback for spellings such as Rahul/Raahul.
  return roman.replaceAll(RegExp(r'[^a-z0-9]'), '')
      .replaceAll(RegExp(r'[aeiou]'), '');
}



/// Normalizes common Excel heading separators without changing cell data.
String normalizeExcelHeader(String value) {
  final normalized = value.toLowerCase()
      .replaceAll(RegExp(r'[._/#()-]+'), ' ')
      .replaceAll('\t', ' ')
      .trim();
  return normalized.split(RegExp(' +')).where((part) => part.isNotEmpty).join(' ');
}

/// Finds an Excel column by exact normalized heading before safe partial matches.
int findExcelHeaderColumn(
  List<String> headers,
  List<String> keys,
  int fallback, {
  List<String> exclude = const [],
}) {
  final normalizedHeaders = headers.map(normalizeExcelHeader).toList();
  final normalizedKeys = keys.map(normalizeExcelHeader).toList();
  final normalizedExcludes = exclude.map(normalizeExcelHeader).toList();
  for (final key in normalizedKeys) {
    final index = normalizedHeaders.indexOf(key);
    if (index >= 0) return index;
  }
  for (final key in normalizedKeys) {
    for (var index = 0; index < normalizedHeaders.length; index++) {
      final header = normalizedHeaders[index];
      if (header.contains(key) &&
          !normalizedExcludes.any((word) => header.contains(word))) {
        return index;
      }
    }
  }
  return fallback;
}

/// Exact, leading-zero-tolerant roll-number matching for photo filenames.
/// Numeric tokens are matched as whole tokens so roll 101 never matches 1101.
bool photoFilenameMatchesRollNumber({
  required String baseName,
  required String rollNumber,
  required List<String> tokens,
  required String cleanedBase,
  required String cleanedRoll,
}) {
  final roll = rollNumber.trim().toLowerCase();
  if (roll.isEmpty) return false;
  final rollWithoutZeros = roll.replaceFirst(RegExp(r'^0+'), '');
  final baseLower = baseName.trim().toLowerCase();
  final baseDigits = baseName
      .replaceAll(RegExp(r'[^0-9]'), '')
      .replaceFirst(RegExp(r'^0+'), '');
  if (baseLower == roll || cleanedBase == cleanedRoll) return true;
  if (rollWithoutZeros.isNotEmpty &&
      baseDigits == rollWithoutZeros &&
      cleanedBase.length <= cleanedRoll.length + 5) {
    return true;
  }
  return tokens.any((token) {
    final normalized = token.trim().toLowerCase();
    final tokenWithoutZeros = normalized.replaceFirst(RegExp(r'^0+'), '');
    return normalized == roll ||
        (rollWithoutZeros.isNotEmpty && tokenWithoutZeros == rollWithoutZeros);
  });
}


/// Returns a candidate only when matching evidence identifies exactly one item.
T? uniquePhotoMatchCandidate<T>(List<T> candidates) {
  return candidates.length == 1 ? candidates.single : null;
}



/// Existing valid photos are treated as deliberate assignments and are not
/// replaced by automatic filename matching.
bool photoStudentCanReceiveAutoMatch({
  required bool hasExistingPhoto,
  required bool alreadyUsed,
}) {
  return !hasExistingPhoto && !alreadyUsed;
}

