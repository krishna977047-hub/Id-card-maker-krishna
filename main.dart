import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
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

const String kGithubRepo =
    String.fromEnvironment('GITHUB_REPO', defaultValue: '');
const String kCurrentBuildTag =
    String.fromEnvironment('BUILD_TAG', defaultValue: 'local');

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const KrishnaIdMakerApp());
}

/// Background isolate worker: Auto Photo Correction + 3:4 Passport Crop + Optional Studio BG
Uint8List _photoAutoCorrectWorker(Map<String, dynamic> args) {
  final Uint8List rawBytes = args['bytes'] as Uint8List;
  final bool autoCorrect = args['autoCorrect'] as bool;
  final bool removeBg = args['removeBg'] as bool;
  final int targetBgHex = args['bgHex'] as int;

  final decoded = img_lib.decodeImage(rawBytes);
  if (decoded == null) return rawBytes;

  var image = img_lib.bakeOrientation(decoded);

  if (autoCorrect) {
    int targetW = image.width;
    int targetH = (image.width * 4 / 3).round();
    if (targetH > image.height) {
      targetH = image.height;
      targetW = (image.height * 3 / 4).round();
    }
    final int maxCropY = image.height - targetH;
    final int cropX = (image.width - targetW) ~/ 2;
    final int cropY =
        ((maxCropY) * 0.35).round().clamp(0, maxCropY > 0 ? maxCropY : 0).toInt();

    image = img_lib.copyCrop(
      image,
      x: cropX,
      y: cropY,
      width: targetW,
      height: targetH,
    );

    image = img_lib.copyResize(image, width: 450, height: 600);
    image = img_lib.adjustColor(
      image,
      brightness: 1.07,
      contrast: 1.12,
      saturation: 1.08,
    );
  } else if (image.width > 900) {
    image = img_lib.copyResize(image, width: 720);
  }

  if (removeBg) {
    final bgCol = img_lib.ColorRgb8(
      (targetBgHex >> 16) & 0xFF,
      (targetBgHex >> 8) & 0xFF,
      targetBgHex & 0xFF,
    );
    for (int y = 0; y < image.height; y++) {
      for (int x = 0; x < image.width; x++) {
        final pixel = image.getPixel(x, y);
        final r = pixel.r.toInt();
        final g = pixel.g.toInt();
        final b = pixel.b.toInt();
        if ((r > 195 && g > 195 && b > 195) ||
            (r > 240 && g > 210) ||
            (r < 110 && g > 170 && b < 110)) {
          image.setPixel(x, y, bgCol);
        }
      }
    }
  }

  return Uint8List.fromList(img_lib.encodeJpg(image, quality: 92));
}

class KrishnaIdMakerApp extends StatelessWidget {
  const KrishnaIdMakerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Krishna ID Card Maker PRO v2.5',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorSchemeSeed: const Color(0xFF2563EB),
        scaffoldBackgroundColor: const Color(0xFF0B1120),
      ),
      home: const MainShell(),
    );
  }
}

// ======================= DATA MODELS & 200 TEMPLATES =======================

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
  final int a;
  final int bg;
  const PaletteDef(this.name, this.p, this.a, this.bg);
}

class CardTemplate {
  final int id; // 0..99
  final bool isHorizontal;
  final String code; // V-001..V-100 or H-001..H-100
  final String name;
  final String style;
  final String styleLabel;
  final Color primary;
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
    required this.accent,
    required this.bgTint,
    required this.defaultPhotoShape,
  });
}

class TemplateCatalog {
  static const List<StyleDef> styles = [
    StyleDef('classic', 'Classic'),
    StyleDef('wave', 'Curved'),
    StyleDef('diagonal', 'Gradient'),
    StyleDef('sidebar', 'Left Strip'),
    StyleDef('modern', 'Soft Tint'),
    StyleDef('framed', 'Framed'),
    StyleDef('badge', 'Badge'),
    StyleDef('stripe', 'Right Strip'),
    StyleDef('split', 'Dual Split'),
    StyleDef('minimal', 'Minimal'),
  ];

  static const List<PaletteDef> palettes = [
    PaletteDef('Navy Gold', 0xFF1E3A8A, 0xFFF59E0B, 0xFFF1F5FF),
    PaletteDef('Emerald Mint', 0xFF065F46, 0xFF10B981, 0xFFECFDF5),
    PaletteDef('Royal Crimson', 0xFF991B1B, 0xFFFBBF24, 0xFFFEF2F2),
    PaletteDef('Corporate Slate', 0xFF0F172A, 0xFF0284C7, 0xFFF1F5F9),
    PaletteDef('Saffron Crest', 0xFFC2410C, 0xFF1E293B, 0xFFFFF7ED),
    PaletteDef('Indigo Royal', 0xFF3730A3, 0xFFEC4899, 0xFFEEF2FF),
    PaletteDef('Teal Executive', 0xFF115E59, 0xFF14B8A6, 0xFFF0FDFA),
    PaletteDef('Purple Crown', 0xFF581C87, 0xFFD946EF, 0xFFFAF5FF),
    PaletteDef('Maroon Heritage', 0xFF7F1D1D, 0xFFD97706, 0xFFFFF5F5),
    PaletteDef('Ocean Sapphire', 0xFF0369A1, 0xFF38BDF8, 0xFFF0F9FF),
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
  String? photoPath;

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
    this.photoPath,
  });

  Map<String, dynamic> toJson() => {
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
        'photoPath': photoPath,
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
        photoPath: m['photoPath']?.toString(),
      );
}

class CardDesign {
  String category;
  String orgName;
  String tagline;
  String orgAddress;
  String emergencyPhone;
  String sessionText;
  String backRules;
  int templateIndex; // 0..99
  bool isHorizontal;
  int primaryColor;
  int accentColor;
  int orgTextColor;
  int detailsTextColor;
  double orgFontSize;
  double taglineFontSize;
  double detailsFontSize;
  double detailsYOffset;
  bool showQr;
  String photoShape; // 'rounded', 'circle', 'square'
  String? logoPath;
  String? signPath;
  String? corelDrawOverlayPath;
  bool applyOverlay;
  bool useSignTransparent;
  bool usePhotoBackgroundChanger;
  bool useAutoPhotoCorrection;
  int photoBgColor;

  CardDesign({
    this.category = 'School',
    this.orgName = 'ST. XAVIER PUBLIC SCHOOL',
    this.tagline = 'Affiliated to CBSE, New Delhi | Excellence in Education',
    this.orgAddress = 'Station Road, Civil Lines, Jabalpur (M.P.) - 482001',
    this.emergencyPhone = '+91 87701 79858',
    this.sessionText = 'Session: 2026-2027',
    this.backRules =
        '1. This ID card must be worn daily on campus.\n2. Non-transferable & property of the institution.\n3. If found, please return to the school office.',
    this.templateIndex = 0,
    this.isHorizontal = false,
    this.primaryColor = 0xFF1E3A8A,
    this.accentColor = 0xFFF59E0B,
    this.orgTextColor = 0xFFFFFFFF,
    this.detailsTextColor = 0xFF0F172A,
    this.orgFontSize = 10.5,
    this.taglineFontSize = 6.2,
    this.detailsFontSize = 7.5,
    this.detailsYOffset = 3.0,
    this.showQr = true,
    this.photoShape = 'rounded',
    this.logoPath,
    this.signPath,
    this.corelDrawOverlayPath,
    this.applyOverlay = false,
    this.useSignTransparent = true,
    this.usePhotoBackgroundChanger = false,
    this.useAutoPhotoCorrection = true,
    this.photoBgColor = 0xFFFFFFFF,
  });

  CardDesign copyWithTemplate(CardTemplate t) => CardDesign(
        category: category,
        orgName: orgName,
        tagline: tagline,
        orgAddress: orgAddress,
        emergencyPhone: emergencyPhone,
        sessionText: sessionText,
        backRules: backRules,
        templateIndex: t.id,
        isHorizontal: t.isHorizontal,
        primaryColor: t.primary.value,
        accentColor: t.accent.value,
        orgTextColor: orgTextColor,
        detailsTextColor: detailsTextColor,
        orgFontSize: orgFontSize,
        taglineFontSize: taglineFontSize,
        detailsFontSize: detailsFontSize,
        detailsYOffset: detailsYOffset,
        showQr: showQr,
        photoShape: t.defaultPhotoShape,
        logoPath: logoPath,
        signPath: signPath,
        corelDrawOverlayPath: corelDrawOverlayPath,
        applyOverlay: false,
        useSignTransparent: useSignTransparent,
        usePhotoBackgroundChanger: usePhotoBackgroundChanger,
        useAutoPhotoCorrection: useAutoPhotoCorrection,
        photoBgColor: photoBgColor,
      );

  Map<String, dynamic> toJson() => {
        'category': category,
        'orgName': orgName,
        'tagline': tagline,
        'orgAddress': orgAddress,
        'emergencyPhone': emergencyPhone,
        'sessionText': sessionText,
        'backRules': backRules,
        'templateIndex': templateIndex,
        'isHorizontal': isHorizontal,
        'primaryColor': primaryColor,
        'accentColor': accentColor,
        'orgTextColor': orgTextColor,
        'detailsTextColor': detailsTextColor,
        'orgFontSize': orgFontSize,
        'taglineFontSize': taglineFontSize,
        'detailsFontSize': detailsFontSize,
        'detailsYOffset': detailsYOffset,
        'showQr': showQr,
        'photoShape': photoShape,
        'logoPath': logoPath,
        'signPath': signPath,
        'corelDrawOverlayPath': corelDrawOverlayPath,
        'applyOverlay': applyOverlay,
        'useSignTransparent': useSignTransparent,
        'usePhotoBackgroundChanger': usePhotoBackgroundChanger,
        'useAutoPhotoCorrection': useAutoPhotoCorrection,
        'photoBgColor': photoBgColor,
      };

  factory CardDesign.fromJson(Map<String, dynamic> m) => CardDesign(
        category: m['category']?.toString() ?? 'School',
        orgName: m['orgName']?.toString() ?? 'ST. XAVIER PUBLIC SCHOOL',
        tagline: m['tagline']?.toString() ?? 'Affiliated to CBSE, New Delhi',
        orgAddress: m['orgAddress']?.toString() ?? 'Jabalpur (M.P.) - 482001',
        emergencyPhone: m['emergencyPhone']?.toString() ?? '+91 87701 79858',
        sessionText: m['sessionText']?.toString() ?? 'Session: 2026-2027',
        backRules: m['backRules']?.toString() ??
            '1. Wear card daily.\n2. Return if found.',
        templateIndex:
            ((m['templateIndex'] ?? 0) as num).clamp(0, 99).toInt(),
        isHorizontal: (m['isHorizontal'] ?? false) == true,
        primaryColor: ((m['primaryColor'] ?? 0xFF1E3A8A) as num).toInt(),
        accentColor: ((m['accentColor'] ?? 0xFFF59E0B) as num).toInt(),
        orgTextColor: ((m['orgTextColor'] ?? 0xFFFFFFFF) as num).toInt(),
        detailsTextColor:
            ((m['detailsTextColor'] ?? 0xFF0F172A) as num).toInt(),
        orgFontSize: ((m['orgFontSize'] ?? 10.5) as num).toDouble(),
        taglineFontSize: ((m['taglineFontSize'] ?? 6.2) as num).toDouble(),
        detailsFontSize: ((m['detailsFontSize'] ?? 7.5) as num).toDouble(),
        detailsYOffset: ((m['detailsYOffset'] ?? 3.0) as num).toDouble(),
        showQr: (m['showQr'] ?? true) == true,
        photoShape: m['photoShape']?.toString() ?? 'rounded',
        logoPath: m['logoPath']?.toString(),
        signPath: m['signPath']?.toString(),
        corelDrawOverlayPath: m['corelDrawOverlayPath']?.toString(),
        applyOverlay: (m['applyOverlay'] ?? false) == true,
        useSignTransparent: (m['useSignTransparent'] ?? true) == true,
        usePhotoBackgroundChanger:
            (m['usePhotoBackgroundChanger'] ?? false) == true,
        useAutoPhotoCorrection: (m['useAutoPhotoCorrection'] ?? true) == true,
        photoBgColor: ((m['photoBgColor'] ?? 0xFFFFFFFF) as num).toInt(),
      );
}

// ======================= IMAGE, AUTO-CORRECT & BG UTILITIES =======================

class ImageFxEngine {
  static Future<String> processAndSaveStudentPhoto({
    required String inputPath,
    required String studentId,
    required bool autoCorrect,
    required bool removeBg,
    required int targetBgHexColor,
  }) async {
    final dir = await getApplicationDocumentsDirectory();
    final safeId = studentId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final outPath =
        '${dir.path}/photo_${safeId}_${DateTime.now().millisecondsSinceEpoch}.jpg';

    try {
      final rawBytes = await File(inputPath).readAsBytes();
      if (!autoCorrect && !removeBg) {
        await File(outPath).writeAsBytes(rawBytes);
        return outPath;
      }
      final processed = await compute(_photoAutoCorrectWorker, {
        'bytes': rawBytes,
        'autoCorrect': autoCorrect,
        'removeBg': removeBg,
        'bgHex': targetBgHexColor,
      });
      await File(outPath).writeAsBytes(processed);
      return outPath;
    } catch (_) {
      final copied = await File(inputPath).copy(outPath);
      return copied.path;
    }
  }

  static Future<String> processSignatureTransparent(String inputPath) async {
    try {
      final file = File(inputPath);
      final bytes = await file.readAsBytes();
      final image = img_lib.decodeImage(bytes);
      if (image == null) return inputPath;

      final outImage = img_lib.Image(
        width: image.width,
        height: image.height,
        numChannels: 4,
      );

      for (int y = 0; y < image.height; y++) {
        for (int x = 0; x < image.width; x++) {
          final pixel = image.getPixel(x, y);
          final r = pixel.r.toInt();
          final g = pixel.g.toInt();
          final b = pixel.b.toInt();

          if (r > 200 && g > 200 && b > 200) {
            outImage.setPixel(x, y, img_lib.ColorRgba8(r, g, b, 0));
          } else {
            outImage.setPixel(x, y, img_lib.ColorRgba8(r, g, b, 255));
          }
        }
      }

      final dir = await getApplicationDocumentsDirectory();
      final outPath =
          '${dir.path}/sig_transparent_${DateTime.now().millisecondsSinceEpoch}.png';
      final outBytes = img_lib.encodePng(outImage);
      await File(outPath).writeAsBytes(outBytes);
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

      for (int y = 0; y < image.height; y += 4) {
        for (int x = 0; x < image.width; x += 4) {
          final pixel = image.getPixel(x, y);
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
}

// ======================= PDF & HD RENDER ENGINE =======================

class PdfEngine {
  static pw.MemoryImage? _loadImg(String? path) {
    if (path == null || path.isEmpty) return null;
    try {
      final f = File(path);
      if (f.existsSync()) {
        return pw.MemoryImage(f.readAsBytesSync());
      }
    } catch (_) {}
    return null;
  }

  static pw.Widget buildPdfCard(Student s, CardDesign d, {bool isBack = false}) {
    final tpl = TemplateCatalog.getTemplate(d.templateIndex, d.isHorizontal);
    final primary = PdfColor.fromInt(d.primaryColor);
    final accent = PdfColor.fromInt(d.accentColor);
    final orgTxt = PdfColor.fromInt(d.orgTextColor);
    final detTxt = PdfColor.fromInt(d.detailsTextColor);
    final bgTint = PdfColor.fromInt(tpl.bgTint.value);
    final w = (d.isHorizontal ? 86.0 : 54.0) * PdfPageFormat.mm;
    final h = (d.isHorizontal ? 54.0 : 86.0) * PdfPageFormat.mm;

    if (isBack) {
      return pw.Container(
        width: w,
        height: h,
        decoration: pw.BoxDecoration(
          color: PdfColors.white,
          border: pw.Border.all(color: PdfColors.grey300, width: 0.4),
        ),
        child: pw.Column(
          children: [
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.symmetric(vertical: 6, horizontal: 8),
              color: primary,
              child: pw.Text(
                'RULES & INSTRUCTIONS',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(
                    color: orgTxt, fontSize: 8.5, fontWeight: pw.FontWeight.bold),
              ),
            ),
            ptailsFontSize = 7.5,
    this.detailsYOffset = 3.0,
    this.showQr = true,
    this.photoShape = 'rounded',
    this.logoPath,
    this.signPath,
    this.corelDrawOverlayPath,
    this.applyOverlay = false,
    this.useSignTransparent = true,
    this.usePhotoBackgroundChanger = false,
    this.useAutoPhotoCorrection = true,
    this.photoBgColor = 0xFFFFFFFF,
  });

  CardDesign copyWithTemplate(CardTemplate t) => CardDesign(
        category: category,
        orgName: orgName,
        tagline: tagline,
        orgAddress: orgAddress,
        emergencyPhone: emergencyPhone,
        sessionText: sessionText,
        backRules: backRules,
        templateIndex: t.id,
        isHorizontal: t.isHorizontal,
        primaryColor: t.primary.value,
        accentColor: t.accent.value,
        orgTextColor: orgTextColor,
        detailsTextColor: detailsTextColor,
        orgFontSize: orgFontSize,
        taglineFontSize: taglineFontSize,
        detailsFontSize: detailsFontSize,
        detailsYOffset: detailsYOffset,
        showQr: showQr,
        photoShape: t.defaultPhotoShape,
        logoPath: logoPath,
        signPath: signPath,
        corelDrawOverlayPath: corelDrawOverlayPath,
        applyOverlay: false,
        useSignTransparent: useSignTransparent,
        usePhotoBackgroundChanger: usePhotoBackgroundChanger,
        useAutoPhotoCorrection: useAutoPhotoCorrection,
        photoBgColor: photoBgColor,
      );

  Map<String, dynamic> toJson() => {
        'category': category,
        'orgName': orgName,
        'tagline': tagline,
        'orgAddress': orgAddress,
        'emergencyPhone': emergencyPhone,
        'sessionText': sessionText,
        'backRules': backRules,
        'templateIndex': templateIndex,
        'isHorizontal': isHorizontal,
        'primaryColor': primaryColor,
        'accentColor': accentColor,
        'orgTextColor': orgTextColor,
        'detailsTextColor': detailsTextColor,
        'orgFontSize': orgFontSize,
        'taglineFontSize': taglineFontSize,
        'detailsFontSize': detailsFontSize,
        'detailsYOffset': detailsYOffset,
        'showQr': showQr,
        'photoShape': photoShape,
        'logoPath': logoPath,
        'signPath': signPath,
        'corelDrawOverlayPath': corelDrawOverlayPath,
        'applyOverlay': applyOverlay,
        'useSignTransparent': useSignTransparent,
        'usePhotoBackgroundChanger': usePhotoBackgroundChanger,
        'useAutoPhotoCorrection': useAutoPhotoCorrection,
        'photoBgColor': photoBgColor,
      };

  factory CardDesign.fromJson(Map<String, dynamic> m) => CardDesign(
        category: m['category']?.toString() ?? 'School',
        orgName: m['orgName']?.toString() ?? 'ST. XAVIER PUBLIC SCHOOL',
        tagline: m['tagline']?.toString() ?? 'Affiliated to CBSE, New Delhi',
        orgAddress: m['orgAddress']?.toString() ?? 'Jabalpur (M.P.) - 482001',
        emergencyPhone: m['emergencyPhone']?.toString() ?? '+91 87701 79858',
        sessionText: m['sessionText']?.toString() ?? 'Session: 2026-2027',
        backRules: m['backRules']?.toString() ??
            '1. Wear card daily.\n2. Return if found.',
        templateIndex: ((m['templateIndex'] ?? 0) as num).toInt().clamp(0, 99),
        isHorizontal: (m['isHorizontal'] ?? false) == true,
        primaryColor: ((m['primaryColor'] ?? 0xFF1E3A8A) as num).toInt(),
        accentColor: ((m['accentColor'] ?? 0xFFF59E0B) as num).toInt(),
        orgTextColor: ((m['orgTextColor'] ?? 0xFFFFFFFF) as num).toInt(),
        detailsTextColor:
            ((m['detailsTextColor'] ?? 0xFF0F172A) as num).toInt(),
        orgFontSize: ((m['orgFontSize'] ?? 10.5) as num).toDouble(),
        taglineFontSize: ((m['taglineFontSize'] ?? 6.2) as num).toDouble(),
        detailsFontSize: ((m['detailsFontSize'] ?? 7.5) as num).toDouble(),
        detailsYOffset: ((m['detailsYOffset'] ?? 3.0) as num).toDouble(),
        showQr: (m['showQr'] ?? true) == true,
        photoShape: m['photoShape']?.toString() ?? 'rounded',
        logoPath: m['logoPath']?.toString(),
        signPath: m['signPath']?.toString(),
        corelDrawOverlayPath: m['corelDrawOverlayPath']?.toString(),
        applyOverlay: (m['applyOverlay'] ?? false) == true,
        useSignTransparent: (m['useSignTransparent'] ?? true) == true,
        usePhotoBackgroundChanger:
            (m['usePhotoBackgroundChanger'] ?? false) == true,
        useAutoPhotoCorrection: (m['useAutoPhotoCorrection'] ?? true) == true,
        photoBgColor: ((m['photoBgColor'] ?? 0xFFFFFFFF) as num).toInt(),
      );
}

// ======================= IMAGE, AUTO-CORRECT & BG UTILITIES =======================

class ImageFxEngine {
  static Future<String> processAndSaveStudentPhoto({
    required String inputPath,
    required String studentId,
    required bool autoCorrect,
    required bool removeBg,
    required int targetBgHexColor,
  }) async {
    final dir = await getApplicationDocumentsDirectory();
    final safeId = studentId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final outPath =
        '${dir.path}/photo_${safeId}_${DateTime.now().millisecondsSinceEpoch}.jpg';

    try {
      final rawBytes = await File(inputPath).readAsBytes();
      if (!autoCorrect && !removeBg) {
        await File(outPath).writeAsBytes(rawBytes);
        return outPath;
      }
      final processed = await compute(_photoAutoCorrectWorker, {
        'bytes': rawBytes,
        'autoCorrect': autoCorrect,
        'removeBg': removeBg,
        'bgHex': targetBgHexColor,
      });
      await File(outPath).writeAsBytes(processed);
      return outPath;
    } catch (_) {
      final copied = await File(inputPath).copy(outPath);
      return copied.path;
    }
  }

  static Future<String> processSignatureTransparent(String inputPath) async {
    try {
      final file = File(inputPath);
      final bytes = await file.readAsBytes();
      final image = img_lib.decodeImage(bytes);
      if (image == null) return inputPath;

      final outImage = img_lib.Image(
        width: image.width,
        height: image.height,
        numChannels: 4,
      );

      for (int y = 0; y < image.height; y++) {
        for (int x = 0; x < image.width; x++) {
          final pixel = image.getPixel(x, y);
          final r = pixel.r.toInt();
          final g = pixel.g.toInt();
          final b = pixel.b.toInt();

          if (r > 200 && g > 200 && b > 200) {
            outImage.setPixel(x, y, img_lib.ColorRgba8(r, g, b, 0));
          } else {
            outImage.setPixel(x, y, img_lib.ColorRgba8(r, g, b, 255));
          }
        }
      }

      final dir = await getApplicationDocumentsDirectory();
      final outPath =
          '${dir.path}/sig_transparent_${DateTime.now().millisecondsSinceEpoch}.png';
      final outBytes = img_lib.encodePng(outImage);
      await File(outPath).writeAsBytes(outBytes);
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

      for (int y = 0; y < image.height; y += 4) {
        for (int x = 0; x < image.width; x += 4) {
          final pixel = image.getPixel(x, y);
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
}

// ======================= PDF & HD RENDER ENGINE =======================

class PdfEngine {
  static pw.MemoryImage? _loadImg(String? path) {
    if (path == null || path.isEmpty) return null;
    try {
      final f = File(path);
      if (f.existsSync()) {
        return pw.MemoryImage(f.readAsBytesSync());
      }
    } catch (_) {}
    return null;
  }

  static pw.Widget buildPdfCard(Student s, CardDesign d, {bool isBack = false}) {
    final tpl = TemplateCatalog.getTemplate(d.templateIndex, d.isHorizontal);
    final primary = PdfColor.fromInt(d.primaryColor);
    final accent = PdfColor.fromInt(d.accentColor);
    final orgTxt = PdfColor.fromInt(d.orgTextColor);
    final detTxt = PdfColor.fromInt(d.detailsTextColor);
    final bgTint = PdfColor.fromInt(tpl.bgTint.value);
    final w = (d.isHorizontal ? 86.0 : 54.0) * PdfPageFormat.mm;
    final h = (d.isHorizontal ? 54.0 : 86.0) * PdfPageFormat.mm;

    if (isBack) {
      return pw.Container(
        width: w,
        height: h,
        decoration: pw.BoxDecoration(
          color: PdfColors.white,
          border: pw.Border.all(color: PdfColors.grey300, width: 0.4),
        ),
        child: pw.Column(
          children: [
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.symmetric(vertical: 6, horizontal: 8),
              color: primary,
              child: pw.Text(
                'RULES & INSTRUCTIONS',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(
                    color: orgTxt, fontSize: 8.5, fontWeight: pw.FontWeight.bold),
              ),
            ),
            pw.Container(height: 2.5, color: accent),
            pw.Expanded(
              child: pw.Padding(
     = 3.0,
    this.showQr = true,
    this.photoShape = 'rounded',
    this.logoPath,
    this.signPath,
    this.corelDrawOverlayPath,
    this.applyOverlay = false,
    this.useSignTransparent = true,
    this.usePhotoBackgroundChanger = false,
    this.useAutoPhotoCorrection = true,
    this.photoBgColor = 0xFFFFFFFF,
  });

  CardDesign copyWithTemplate(CardTemplate t) => CardDesign(
        category: category,
        orgName: orgName,
        tagline: tagline,
        orgAddress: orgAddress,
        emergencyPhone: emergencyPhone,
        sessionText: sessionText,
        backRules: backRules,
        templateIndex: t.id,
        isHorizontal: t.isHorizontal,
        primaryColor: t.primary.value,
        accentColor: t.accent.value,
        orgTextColor: orgTextColor,
        detailsTextColor: detailsTextColor,
        orgFontSize: orgFontSize,
        taglineFontSize: taglineFontSize,
        detailsFontSize: detailsFontSize,
        detailsYOffset: detailsYOffset,
        showQr: showQr,
        photoShape: t.defaultPhotoShape,
        logoPath: logoPath,
        signPath: signPath,
        corelDrawOverlayPath: corelDrawOverlayPath,
        applyOverlay: false,
        useSignTransparent: useSignTransparent,
        usePhotoBackgroundChanger: usePhotoBackgroundChanger,
        useAutoPhotoCorrection: useAutoPhotoCorrection,
        photoBgColor: photoBgColor,
      );

  Map<String, dynamic> toJson() => {
        'category': category,
        'orgName': orgName,
        'tagline': tagline,
        'orgAddress': orgAddress,
        'emergencyPhone': emergencyPhone,
        'sessionText': sessionText,
        'backRules': backRules,
        'templateIndex': templateIndex,
        'isHorizontal': isHorizontal,
        'primaryColor': primaryColor,
        'accentColor': accentColor,
        'orgTextColor': orgTextColor,
        'detailsTextColor': detailsTextColor,
        'orgFontSize': orgFontSize,
        'taglineFontSize': taglineFontSize,
        'detailsFontSize': detailsFontSize,
        'detailsYOffset': detailsYOffset,
        'showQr': showQr,
        'photoShape': photoShape,
        'logoPath': logoPath,
        'signPath': signPath,
        'corelDrawOverlayPath': corelDrawOverlayPath,
        'applyOverlay': applyOverlay,
        'useSignTransparent': useSignTransparent,
        'usePhotoBackgroundChanger': usePhotoBackgroundChanger,
        'useAutoPhotoCorrection': useAutoPhotoCorrection,
        'photoBgColor': photoBgColor,
      };

  factory CardDesign.fromJson(Map<String, dynamic> m) => CardDesign(
        category: m['category']?.toString() ?? 'School',
        orgName: m['orgName']?.toString() ?? 'ST. XAVIER PUBLIC SCHOOL',
        tagline: m['tagline']?.toString() ?? 'Affiliated to CBSE, New Delhi',
        orgAddress: m['orgAddress']?.toString() ?? 'Jabalpur (M.P.) - 482001',
        emergencyPhone: m['emergencyPhone']?.toString() ?? '+91 87701 79858',
        sessionText: m['sessionText']?.toString() ?? 'Session: 2026-2027',
        backRules: m['backRules']?.toString() ??
            '1. Wear card daily.\n2. Return if found.',
        templateIndex: ((m['templateIndex'] ?? 0) as num).toInt().clamp(0, 99),
        isHorizontal: (m['isHorizontal'] ?? false) == true,
        primaryColor: ((m['primaryColor'] ?? 0xFF1E3A8A) as num).toInt(),
        accentColor: ((m['accentColor'] ?? 0xFFF59E0B) as num).toInt(),
        orgTextColor: ((m['orgTextColor'] ?? 0xFFFFFFFF) as num).toInt(),
        detailsTextColor:
            ((m['detailsTextColor'] ?? 0xFF0F172A) as num).toInt(),
        orgFontSize: ((m['orgFontSize'] ?? 10.5) as num).toDouble(),
        taglineFontSize: ((m['taglineFontSize'] ?? 6.2) as num).toDouble(),
        detailsFontSize: ((m['detailsFontSize'] ?? 7.5) as num).toDouble(),
        detailsYOffset: ((m['detailsYOffset'] ?? 3.0) as num).toDouble(),
        showQr: (m['showQr'] ?? true) == true,
        photoShape: m['photoShape']?.toString() ?? 'rounded',
        logoPath: m['logoPath']?.toString(),
        signPath: m['signPath']?.toString(),
        corelDrawOverlayPath: m['corelDrawOverlayPath']?.toString(),
        applyOverlay: (m['applyOverlay'] ?? false) == true,
        useSignTransparent: (m['useSignTransparent'] ?? true) == true,
        usePhotoBackgroundChanger:
            (m['usePhotoBackgroundChanger'] ?? false) == true,
        useAutoPhotoCorrection: (m['useAutoPhotoCorrection'] ?? true) == true,
        photoBgColor: ((m['photoBgColor'] ?? 0xFFFFFFFF) as num).toInt(),
      );
}

// ======================= IMAGE, AUTO-CORRECT & BG UTILITIES =======================

class ImageFxEngine {
  static Future<String> processAndSaveStudentPhoto({
    required String inputPath,
    required String studentId,
    required bool autoCorrect,
    required bool removeBg,
    required int targetBgHexColor,
  }) async {
    final dir = await getApplicationDocumentsDirectory();
    final safeId = studentId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final outPath =
        '${dir.path}/photo_${safeId}_${DateTime.now().millisecondsSinceEpoch}.jpg';

    try {
      final rawBytes = await File(inputPath).readAsBytes();
      if (!autoCorrect && !removeBg) {
        await File(outPath).writeAsBytes(rawBytes);
        return outPath;
      }
      final processed = await compute(_photoAutoCorrectWorker, {
        'bytes': rawBytes,
        'autoCorrect': autoCorrect,
        'removeBg': removeBg,
        'bgHex': targetBgHexColor,
      });
      await File(outPath).writeAsBytes(processed);
      return outPath;
    } catch (_) {
      final copied = await File(inputPath).copy(outPath);
      return copied.path;
    }
  }

  static Future<String> processSignatureTransparent(String inputPath) async {
    try {
      final file = File(inputPath);
      final bytes = await file.readAsBytes();
      final image = img_lib.decodeImage(bytes);
      if (image == null) return inputPath;

      final outImage = img_lib.Image(
        width: image.width,
        height: image.height,
        numChannels: 4,
      );

      for (int y = 0; y < image.height; y++) {
        for (int x = 0; x < image.width; x++) {
          final pixel = image.getPixel(x, y);
          final r = pixel.r.toInt();
          final g = pixel.g.toInt();
          final b = pixel.b.toInt();

          if (r > 200 && g > 200 && b > 200) {
            outImage.setPixel(x, y, img_lib.ColorRgba8(r, g, b, 0));
          } else {
            outImage.setPixel(x, y, img_lib.ColorRgba8(r, g, b, 255));
          }
        }
      }

      final dir = await getApplicationDocumentsDirectory();
      final outPath =
          '${dir.path}/sig_transparent_${DateTime.now().millisecondsSinceEpoch}.png';
      final outBytes = img_lib.encodePng(outImage);
      await File(outPath).writeAsBytes(outBytes);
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

      for (int y = 0; y < image.height; y += 4) {
        for (int x = 0; x < image.width; x += 4) {
          final pixel = image.getPixel(x, y);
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
}

// ======================= PDF & HD RENDER ENGINE =======================

class PdfEngine {
  static pw.MemoryImage? _loadImg(String? path) {
    if (path == null || path.isEmpty) return null;
    try {
      final f = File(path);
      if (f.existsSync()) {
        return pw.MemoryImage(f.readAsBytesSync());
      }
    } catch (_) {}
    return null;
  }

  static pw.Widget buildPdfCard(Student s, CardDesign d, {bool isBack = false}) {
    final tpl = TemplateCatalog.getTemplate(d.templateIndex, d.isHorizontal);
    final primary = PdfColor.fromInt(d.primaryColor);
    final accent = PdfColor.fromInt(d.accentColor);
    final orgTxt = PdfColor.fromInt(d.orgTextColor);
    final detTxt = PdfColor.fromInt(d.detailsTextColor);
    final bgTint = PdfColor.fromInt(tpl.bgTint.value);
    final w = (d.isHorizontal ? 86.0 : 54.0) * PdfPageFormat.mm;
    final h = (d.isHorizontal ? 54.0 : 86.0) * PdfPageFormat.mm;

    if (isBack) {
      return pw.Container(
        width: w,
        height: h,
        decoration: pw.BoxDecoration(
          color: PdfColors.white,
          border: pw.Border.all(color: PdfColors.grey300, width: 0.4),
        ),
        child: pw.Column(
          children: [
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.symmetric(vertical: 6, horizontal: 8),
              color: primary,
              child: pw.Text(
                'RULES & INSTRUCTIONS',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(
                    color: orgTxt, fontSize: 8.5, fontWeight: pw.FontWeight.bold),
              ),
            ),
            pw.Container(height: 2.5, color: accent),
            pw.Expanded(
              child: pw.Padding(
                padding: const pw.EdgeInsets.all(8),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(d.backRules,
                        style: pw.TextStyle(
                            fontSize: 6.8, color: detTxt, lineSpacing: 2.5)),
                    pw.SizedBox(height: 8),
                    pw.Container(
                      width: double.infinity,
                      padding: const pw.EdgeInsets.all(5),
                      decoration: pw.BoxDecoration(
                        color: PdfColors.red50,
                        border:
                            pw.Border.all(color: PdfColors.red300, width: 0.6),
                        borderRadius: pw.BorderRadius.circular(3),
                      ),
                      child: pw.Text(
                        'Emergency Contact: ${d.emergencyPhone}',
                        textAlign: pw.TextAlign.center,
                        style: pw.TextStyle(
                            fontSize: 7,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColors.red900),
                      ),
                    ),
                    pw.Spacer(),
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text(d.sessionText,
                            style: pw.TextStyle(
                                fontSize: 6.5,
                                fontWeight: pw.FontWeight.bold,
                                color: detTxt)),
                        pw.Text('Principal / Authority',
                            style: pw.TextStyle(
                                fontSize: 6.5, color: PdfColors.grey700)),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 6),
              color: primary,
              child: pw.Text(
                d.orgAddress,
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(color: orgTxt, fontSize: 5.8),
              ),
            ),
          ],
        ),
      );
    }

    final logoImg = _loadImg(d.logoPath);
    final photoImg = _loadImg(s.photoPath);
    final signImg = _loadImg(d.signPath);
    final overlayImg = d.applyOverlay ? _loadImg(d.corelDrawOverlayPath) : null;
    final st = tpl.style;
    final bool hasLeftBar = st == 'sidebar';
    final bool hasRightBar = st == 'stripe';
    final bool useGrad = st == 'diagonal';
    final bool photoOnRight =
        d.isHorizontal && (st == 'stripe' || st == 'split');

    pw.BoxDecoration headerDeco({pw.BorderRadius? radius}) {
      if (useGrad) {
        return pw.BoxDecoration(
          gradient: pw.LinearGradient(
            colors: [primary, accent],
            begin: pw.Alignment.topLeft,
            end: pw.Alignment.bottomRight,
          ),
          borderRadius: radius,
        );
      }
      return pw.BoxDecoration(color: primary, borderRadius: radius);
    }

    pw.Widget photoBox(double pwW, double pwH) {
      final isCircle = d.photoShape == 'circle';
      final effW = isCircle ? (pwW < pwH ? pwW : pwH) : pwW;
      final effH = isCircle ? effW : pwH;
      final radius =
          isCircle ? effW / 2 : (d.photoShape == 'rounded' ? 5.0 : 0.0);
      return pw.Container(
        width: effW,
        height: effH,
        decoration: pw.BoxDecoration(
          color: PdfColors.grey200,
          border: pw.Border.all(
              color: st == 'minimal' ? primary : accent, width: 1.5),
          borderRadius: pw.BorderRadius.circular(radius),
        ),
        child: photoImg != null
            ? pw.ClipRRect(
                horizontalRadius: radius,
                verticalRadius: radius,
                child: pw.Image(photoImg, fit: pw.BoxFit.cover),
              )
            : pw.Center(
                child: pw.Text('PHOTO',
                    style: pw.TextStyle(fontSize: 6, color: PdfColors.grey600)),
              ),
      );
    }

    pw.Widget infoRow(String label, String val) {
      if (val.trim().isEmpty) return pw.SizedBox();
      return pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 1.4),
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.SizedBox(
              width: d.isHorizontal ? 40 : 36,
              child: pw.Text(
                label,
                style: pw.TextStyle(
                    fontSize: d.detailsFontSize - 0.8,
                    fontWeight: pw.FontWeight.bold,
                    color: primary),
              ),
            ),
            pw.Text(': ',
                style: pw.TextStyle(
                    fontSize: d.detailsFontSize - 0.8, color: detTxt)),
            pw.Expanded(
              child: pw.Text(
                val,
                maxLines: 2,
                style: pw.TextStyle(
                    fontSize: d.detailsFontSize - 0.8, color: detTxt),
              ),
            ),
          ],
        ),
      );
    }

    pw.Widget buildHeader() {
      if (st == 'minimal') {
        return pw.Column(
          children: [
            pw.Container(height: 3.5, color: primary),
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 6),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.center,
                children: [
                  if (logoImg != null)
                    pw.Container(
                      width: 18,
                      height: 18,
                      margin: const pw.EdgeInsets.only(right: 4),
                      child: pw.Image(logoImg, fit: pw.BoxFit.contain),
                    ),
                  pw.Expanded(
                    child: pw.Column(
                      children: [
                        pw.Text(
                          d.orgName,
                          textAlign: pw.TextAlign.center,
                          maxLines: 2,
                          style: pw.TextStyle(
                              color: primary,
                              fontSize: d.orgFontSize - 0.5,
                              fontWeight: pw.FontWeight.bold),
                        ),
                        if (d.tagline.isNotEmpty)
                          pw.Text(
                            d.tagline,
                            textAlign: pw.TextAlign.center,
                            maxLines: 1,
                            style: pw.TextStyle(
                                color: PdfColors.grey700,
                                fontSize: d.taglineFontSize),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            pw.Container(height: 1.5, width: 45, color: accent),
          ],
        );
      }

      if (st == 'badge') {
        return pw.Column(
          children: [
            pw.Container(height: 3, color: accent),
            pw.Container(
              margin: const pw.EdgeInsets.fromLTRB(6, 4, 6, 2),
              padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 6),
              decoration: headerDeco(radius: pw.BorderRadius.circular(10)),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.center,
                children: [
                  if (logoImg != null)
                    pw.Container(
                      width: 16,
                      height: 16,
                      margin: const pw.EdgeInsets.only(right: 4),
                      child: pw.Image(logoImg, fit: pw.BoxFit.contain),
                    ),
                  pw.Expanded(
                    child: pw.Text(
                      d.orgName,
                      textAlign: pw.TextAlign.center,
                      maxLines: 1,
                      style: pw.TextStyle(
                          color: orgTxt,
                          fontSize: d.orgFontSize - 1,
                          fontWeight: pw.FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      }

      return pw.Column(
        children: [
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.symmetric(vertical: 5, horizontal: 6),
            decoration: headerDeco(
              radius: st == 'wave'
                  ? const pw.BorderRadius.only(
                      bottomLeft: pw.Radius.circular(16),
                      bottomRight: pw.Radius.circular(16),
                    )
                  : null,
            ),
            child: pw.Row(
              children: [
                if (logoImg != null)
                  pw.Container(
                    width: 20,
                    height: 20,
                    margin: const pw.EdgeInsets.only(right: 5),
                    child: pw.Image(logoImg, fit: pw.BoxFit.contain),
                  ),
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: logoImg != null
                        ? pw.CrossAxisAlignment.start
                        : pw.CrossAxisAlignment.center,
                    children: [
                      pw.Text(
                        d.orgName,
                        textAlign: logoImg != null
                            ? pw.TextAlign.left
                            : pw.TextAlign.center,
                        maxLines: 2,
                        style: pw.TextStyle(
                            color: orgTxt,
                            fontSize: d.orgFontSize,
                            fontWeight: pw.FontWeight.bold),
                      ),
                      if (d.tagline.isNotEmpty)
                        pw.Text(
                          d.tagline,
                          textAlign: logoImg != null
                              ? pw.TextAlign.left
                              : pw.TextAlign.center,
                          maxLines: 1,
                          style: pw.TextStyle(
                              color: orgTxt, fontSize: d.taglineFontSize),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (st != 'wave') pw.Container(height: 2.5, color: accent),
        ],
      );
    }

    final photoColHoriz = pw.Column(
      mainAxisAlignment: pw.MainAxisAlignment.center,
      children: [
        photoBox(46, 58),
        pw.SizedBox(height: 3),
        pw.Text('ID: ${s.rollNo}',
            style: pw.TextStyle(
                fontSize: 6.5, fontWeight: pw.FontWeight.bold, color: primary)),
      ],
    );

    final detailsColHoriz = pw.Expanded(
      child: pw.Container(
        padding: pw.EdgeInsets.all(st == 'modern' ? 4 : 0),
        decoration: st == 'modern'
            ? pw.BoxDecoration(
                color: PdfColors.white,
                borderRadius: pw.BorderRadius.circular(4),
                border: pw.Border.all(color: primary, width: 0.4),
              )
            : null,
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(s.name.toUpperCase(),
                maxLines: 1,
                style: pw.TextStyle(
                    fontSize: d.detailsFontSize + 1.4,
                    fontWeight: pw.FontWeight.bold,
                    color: primary)),
            pw.Container(
              margin: const pw.EdgeInsets.only(top: 1, bottom: 3),
              padding:
                  const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: pw.BoxDecoration(
                  color: accent, borderRadius: pw.BorderRadius.circular(2)),
              child: pw.Text(s.className,
                  style: pw.TextStyle(
                      fontSize: 6.2,
                      fontWeight: pw.FontWeight.bold,
                      color: PdfColors.white)),
            ),
            infoRow('Father', s.fatherName),
            infoRow('DOB', s.dob),
            infoRow('Mobile', s.mobile),
            infoRow('Blood', s.bloodGroup),
            infoRow('Address', s.address),
            infoRow('PIN Code', s.pinCode),
          ],
        ),
      ),
    );

    final mainColumn = pw.Column(
      children: [
        if (overlayImg == null) buildHeader(),
        pw.Expanded(
          child: pw.Padding(
            padding:
                pw.EdgeInsets.fromLTRB(6, 3 + d.detailsYOffset * 0.4, 6, 3),
            child: d.isHorizontal
                ? pw.Row(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: photoOnRight
                        ? [
                            if (d.showQr) ...[
                              pw.BarcodeWidget(
                                barcode: pw.Barcode.qrCode(),
                                data:
                                    '${d.orgName}|${s.rollNo}|${s.name}|${s.mobile}',
                                width: 24,
                                height: 24,
                              ),
                              pw.SizedBox(width: 5),
                            ],
                            detailsColHoriz,
                            pw.SizedBox(width: 6),
                            photoColHoriz,
                          ]
                        : [
                            photoColHoriz,
                            pw.SizedBox(width: 6),
                            detailsColHoriz,
                            if (d.showQr) ...[
                              pw.SizedBox(width: 4),
                              pw.BarcodeWidget(
                                barcode: pw.Barcode.qrCode(),
                                data:
                                    '${d.orgName}|${s.rollNo}|${s.name}|${s.mobile}',
                                width: 25,
                                height: 25,
                              ),
                            ],
                          ],
                  )
                : pw.Column(
                    children: [
                      if (st == 'split')
                        pw.Container(
                          width: double.infinity,
                          padding: const pw.EdgeInsets.symmetric(vertical: 4),
                          color: bgTint,
                          alignment: pw.Alignment.center,
                          child: photoBox(50, 62),
                        )
                      else
                        photoBox(50, 62),
                      pw.SizedBox(height: 4),
                      pw.Text(
                        s.name.toUpperCase(),
                        textAlign: pw.TextAlign.center,
                        maxLines: 1,
                        style: pw.TextStyle(
                            fontSize: d.detailsFontSize + 1.4,
                            fontWeight: pw.FontWeight.bold,
                            color: primary),
                      ),
                      pw.Container(
                        margin: const pw.EdgeInsets.only(top: 1.5, bottom: 3.5),
                        padding: const pw.EdgeInsets.symmetric(
                            horizontal: 7, vertical: 1.5),
                        decoration: pw.BoxDecoration(
                            color: accent,
                            borderRadius: pw.BorderRadius.circular(8)),
                        child: pw.Text(
                          '${s.className}  |  Roll: ${s.rollNo}',
                          style: pw.TextStyle(
                              fontSize: 6.2,
                              fontWeight: pw.FontWeight.bold,
                              color: PdfColors.white),
                        ),
                      ),
                      pw.Container(
                        width: double.infinity,
                        padding: pw.EdgeInsets.all(st == 'modern' ? 4 : 0),
                        decoration: st == 'modern'
                            ? pw.BoxDecoration(
                                color: PdfColors.white,
                                borderRadius: pw.BorderRadius.circular(4),
                                border:
                                    pw.Border.all(color: primary, width: 0.4),
                              )
                            : null,
                        child: pw.Column(
                          children: [
                            infoRow('Father', s.fatherName),
                            infoRow('DOB', s.dob),
                            infoRow('Mobile', s.mobile),
                            infoRow('Blood Grp', s.bloodGroup),
                            infoRow('Address', s.address),
                            infoRow('PIN Code', s.pinCode),
                          ],
                        ),
                      ),
                      pw.Spacer(),
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: pw.CrossAxisAlignment.end,
                        children: [
                          if (d.showQr)
                            pw.BarcodeWidget(
                              barcode: pw.Barcode.qrCode(),
                              data:
                                  '${d.orgName}|${s.rollNo}|${s.name}|${s.mobile}',
                              width: 23,
                              height: 23,
                            )
                          else
                            pw.SizedBox(width: 23),
                          pw.Column(
                            children: [
                              if (signImg != null)
                                pw.Image(signImg, width: 32, height: 12),
                              pw.Text('Principal Sign',
                                  style: pw.TextStyle(
                                      fontSize: 5.5, color: PdfColors.grey700)),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
          ),
        ),
        if (overlayImg == null)
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.symmetric(vertical: 3, horizontal: 4),
            decoration: headerDeco(),
            child: pw.Text(
              '${d.orgAddress}  •  Ph: ${d.emergencyPhone}',
              textAlign: pw.TextAlign.center,
              maxLines: 1,
              style: pw.TextStyle(color: orgTxt, fontSize: 5.0),
            ),
          ),
      ],
    );

    return pw.Container(
      width: w,
      height: h,
      decoration: pw.BoxDecoration(
        color: (st == 'modern' || st == 'split') ? bgTint : PdfColors.white,
        border: pw.Border.all(
            color: st == 'framed' ? primary : PdfColors.grey300,
            width: st == 'framed' ? 2.2 : 0.4),
      ),
      child: pw.Stack(
        children: [
          if (overlayImg != null)
            pw.Positioned.fill(
              child: pw.Image(overlayImg, fit: pw.BoxFit.fill),
            ),
          pw.Row(
            children: [
              if (hasLeftBar && overlayImg == null)
                pw.Container(
                  width: 9,
                  child: pw.Column(
                    children: [
                      pw.Expanded(child: pw.Container(color: primary)),
                      pw.Container(height: 36, color: accent),
                    ],
                  ),
                ),
              pw.Expanded(child: mainColumn),
              if (hasRightBar && overlayImg == null)
                pw.Container(
                  width: 8,
                  decoration: pw.BoxDecoration(
                    gradient: pw.LinearGradient(
                      colors: [primary, accent],
                      begin: pw.Alignment.topCenter,
                      end: pw.Alignment.bottomCenter,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  static Future<Uint8List> generateSinglePdf(Student s, CardDesign d,
      {bool isBack = false}) async {
    final pdf = pw.Document();
    final format = d.isHorizontal
        ? const PdfPageFormat(86 * PdfPageFormat.mm, 54 * PdfPageFormat.mm)
        : const PdfPageFormat(54 * PdfPageFormat.mm, 86 * PdfPageFormat.mm);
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
  }) async {
    final pdf = pw.Document();
    final is10Up = perPage == 10;
    final cols = is10Up ? 2 : 3;
    final rows = is10Up ? 5 : 3;
    final pageCount = (students.length / perPage).ceil().clamp(1, 999);

    for (int p = 0; p < pageCount; p++) {
      final chunk = students.skip(p * perPage).take(perPage).toList();

      pdf.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(8 * PdfPageFormat.mm),
          build: (_) => _buildGridSheet(chunk, d, cols, rows,
              isBack: false, rotateFor10Up: is10Up && !d.isHorizontal),
        ),
      );

      if (includeBack) {
        pdf.addPage(
          pw.Page(
            pageFormat: PdfPageFormat.a4,
            margin: const pw.EdgeInsets.all(8 * PdfPageFormat.mm),
            build: (_) => _buildGridSheet(chunk, d, cols, rows,
                isBack: true, rotateFor10Up: is10Up && !d.isHorizontal),
          ),
        );
      }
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
  }) {
    return pw.Column(
      mainAxisAlignment: pw.MainAxisAlignment.spaceEvenly,
      children: List.generate(rows, (r) {
        return pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceEvenly,
          children: List.generate(cols, (c) {
            final idx = r * cols + (isBack ? (cols - 1 - c) : c);
            if (idx >= chunk.length) {
              return pw.SizedBox(
                  width: 54 * PdfPageFormat.mm, height: 54 * PdfPageFormat.mm);
            }
            pw.Widget card = buildPdfCard(chunk[idx], d, isBack: isBack);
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

// ======================= LIVE CARD PREVIEW WIDGET (200 STYLES) =======================

class LiveIdCardView extends StatelessWidget {
  final Student student;
  final CardDesign design;
  final bool showBack;
  final double scale;

  const LiveIdCardView({
    super.key,
    required this.student,
    required this.design,
    this.showBack = false,
    this.scale = 1.0,
  });

  File? _validFile(String? path) {
    if (path == null || path.isEmpty) return null;
    final f = File(path);
    return f.existsSync() ? f : null;
  }

  @override
  Widget build(BuildContext context) {
    final tpl =
        TemplateCatalog.getTemplate(design.templateIndex, design.isHorizontal);
    final w = (design.isHorizontal ? 260.0 : 180.0) * scale;
    final h = (design.isHorizontal ? 164.0 : 284.0) * scale;
    final primary = Color(design.primaryColor);
    final accent = Color(design.accentColor);
    final orgTxt = Color(design.orgTextColor);
    final detTxt = Color(design.detailsTextColor);

    if (showBack) {
      return Container(
        width: w,
        height: h,
        decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(8 * scale),
            boxShadow: const [
              BoxShadow(color: Colors.black54, blurRadius: 12)
            ]),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            Container(
              width: double.infinity,
              color: primary,
              padding: EdgeInsets.symmetric(
                  vertical: 6 * scale, horizontal: 8 * scale),
              child: Text('RULES & INSTRUCTIONS',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: orgTxt,
                      fontSize: 9 * scale,
                      fontWeight: FontWeight.bold)),
            ),
            Container(height: 3 * scale, color: accent),
            Expanded(
              child: Padding(
                padding: EdgeInsets.all(9 * scale),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(design.backRules,
                        style: TextStyle(
                            color: detTxt,
                            fontSize: 7.2 * scale,
                            height: 1.35)),
                    SizedBox(height: 6 * scale),
                    Container(
                      width: double.infinity,
                      padding: EdgeInsets.all(4 * scale),
                      decoration: BoxDecoration(
                          color: Colors.red.shade50,
                          border: Border.all(color: Colors.red.shade200),
                          borderRadius: BorderRadius.circular(4 * scale)),
                      child: Text('Emergency: ${design.emergencyPhone}',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              color: Colors.red.shade900,
                              fontSize: 7.2 * scale,
                              fontWeight: FontWeight.bold)),
                    ),
                    const Spacer(),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(design.sessionText,
                            style: TextStyle(
                                color: detTxt,
                                fontSize: 6.8 * scale,
                                fontWeight: FontWeight.bold)),
                        Text('Principal Sign',
                            style: TextStyle(
                                color: Colors.grey.shade700,
                                fontSize: 6.8 * scale)),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Container(
              width: double.infinity,
              color: primary,
              padding: EdgeInsets.all(4 * scale),
              child: Text(design.orgAddress,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: orgTxt, fontSize: 5.8 * scale)),
            ),
          ],
        ),
      );
    }

    final st = tpl.style;
    final hasLeftBar = st == 'sidebar';
    final hasRightBar = st == 'stripe';
    final useGrad = st == 'diagonal';
    final photoOnRight =
        design.isHorizontal && (st == 'stripe' || st == 'split');
    final File? overlayFile =
        design.applyOverlay ? _validFile(design.corelDrawOverlayPath) : null;
    final File? photoFile = _validFile(student.photoPath);
    final File? logoFile = _validFile(design.logoPath);
    final File? signFile = _validFile(design.signPath);

    BoxDecoration headerDeco({BorderRadius? radius}) {
      if (useGrad) {
        return BoxDecoration(
          gradient: LinearGradient(
            colors: [primary, Color.lerp(primary, accent, 0.45) ?? accent],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: radius,
        );
      }
      return BoxDecoration(color: primary, borderRadius: radius);
    }

    Widget photoWidget(double pwW, double pwH) {
      final isCircle = design.photoShape == 'circle';
      final effW = isCircle ? (pwW < pwH ? pwW : pwH) : pwW;
      final effH = isCircle ? effW : pwH;
      final rad = isCircle
          ? effW / 2
          : (design.photoShape == 'rounded' ? 6.0 * scale : 0.0);

      return Container(
        width: effW,
        height: effH,
        decoration: BoxDecoration(
          color: Colors.grey.shade200,
          border: Border.all(
              color: st == 'minimal' ? primary : accent, width: 1.8 * scale),
          borderRadius: BorderRadius.circular(rad),
        ),
        clipBehavior: Clip.antiAlias,
        child: photoFile != null
            ? Image.file(photoFile, fit: BoxFit.cover)
            : Icon(Icons.person, color: Colors.grey, size: effW * 0.5),
      );
    }

    Widget infoRow(String k, String v) {
      if (v.trim().isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: EdgeInsets.only(bottom: 1.2 * scale),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: (design.isHorizontal ? 38 : 36) * scale,
              child: Text(
                k,
                maxLines: 1,
                style: TextStyle(
                    fontSize: design.detailsFontSize * 0.85 * scale,
                    fontWeight: FontWeight.bold,
                    color: primary),
              ),
            ),
            Text(': ',
                style: TextStyle(
                    fontSize: design.detailsFontSize * 0.85 * scale,
                    color: detTxt)),
            Expanded(
              child: Text(
                v,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: design.detailsFontSize * 0.85 * scale,
                    color: detTxt),
              ),
            ),
          ],
        ),
      );
    }

    Widget buildLogo(double size) {
      if (logoFile != null) {
        return Padding(
          padding: EdgeInsets.only(right: 5 * scale),
          child: Image.file(
            logoFile,
            width: size,
            height: size,
            fit: BoxFit.contain,
          ),
        );
      }
      return const SizedBox.shrink();
    }

    Widget buildHeader() {
      if (st == 'minimal') {
        return Column(
          children: [
            Container(height: 4 * scale, color: primary),
            Padding(
              padding: EdgeInsets.symmetric(
                  vertical: 4 * scale, horizontal: 6 * scale),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  buildLogo(18 * scale),
                  Expanded(
                    child: Column(
                      children: [
                        Text(
                          design.orgName,
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: primary,
                              fontSize: design.orgFontSize * 0.9 * scale,
                              fontWeight: FontWeight.bold),
                        ),
                        if (design.tagline.isNotEmpty)
                          Text(
                            design.tagline,
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: Colors.grey.shade700,
                                fontSize: design.taglineFontSize * 0.9 * scale),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Container(height: 1.5 * scale, width: 45 * scale, color: accent),
          ],
        );
      }

      if (st == 'badge') {
        return Column(
          children: [
            Container(height: 3 * scale, color: accent),
            Container(
              margin: EdgeInsets.fromLTRB(
                  6 * scale, 4 * scale, 6 * scale, 2 * scale),
              padding: EdgeInsets.symmetric(
                  vertical: 4 * scale, horizontal: 6 * scale),
              decoration:
                  headerDeco(radius: BorderRadius.circular(12 * scale)),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  buildLogo(16 * scale),
                  Expanded(
                    child: Text(
                      design.orgName,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: orgTxt,
                          fontSize: design.orgFontSize * 0.85 * scale,
                          fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      }

      return Column(
        children: [
          Container(
            width: double.infinity,
            padding: EdgeInsets.symmetric(
                vertical: 5 * scale, horizontal: 6 * scale),
            decoration: headerDeco(
              radius: st == 'wave'
                  ? BorderRadius.only(
                      bottomLeft: Radius.circular(18 * scale),
                      bottomRight: Radius.circular(18 * scale),
                    )
                  : null,
            ),
            child: Row(
              children: [
                buildLogo(20 * scale),
                Expanded(
                  child: Column(
                    crossAxisAlignment: logoFile != null
                        ? CrossAxisAlignment.start
                        : CrossAxisAlignment.center,
                    children: [
                      Text(
                        design.orgName,
                        textAlign: logoFile != null
                            ? TextAlign.left
                            : TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: orgTxt,
                            fontSize: design.orgFontSize * 0.9 * scale,
                            fontWeight: FontWeight.bold),
                      ),
                      if (design.tagline.isNotEmpty)
                        Text(
                          design.tagline,
                          textAlign: logoFile != null
                              ? TextAlign.left
                              : TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: orgTxt.withOpacity(0.9),
                              fontSize: design.taglineFontSize * 0.9 * scale),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (st != 'wave') Container(height: 2.5 * scale, color: accent),
        ],
      );
    }

    final photoColH = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        photoWidget(48 * scale, 60 * scale),
        SizedBox(height: 3 * scale),
        Text(
          'ID: ${student.rollNo}',
          style: TextStyle(
              fontSize: 6.5 * scale,
              fontWeight: FontWeight.bold,
              color: primary),
        ),
      ],
    );

    final detailsColH = Expanded(
      child: Container(
        padding: EdgeInsets.all(st == 'modern' ? 4 * scale : 0),
        decoration: st == 'modern'
            ? BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(4 * scale),
                border: Border.all(color: primary.withOpacity(0.3)),
              )
            : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              student.name.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: (design.detailsFontSize + 1.2) * scale,
                  fontWeight: FontWeight.bold,
                  color: primary),
            ),
            Container(
              margin: EdgeInsets.only(top: 1 * scale, bottom: 2.5 * scale),
              padding: EdgeInsets.symmetric(
                  horizontal: 5 * scale, vertical: 1 * scale),
              decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(3 * scale)),
              child: Text(
                student.className,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 6.2 * scale,
                    fontWeight: FontWeight.bold,
                    color: Colors.white),
              ),
            ),
            infoRow('Father', student.fatherName),
            infoRow('DOB', student.dob),
            infoRow('Mobile', student.mobile),
            infoRow('Blood', student.bloodGroup),
            infoRow('Address', student.address),
          ],
        ),
      ),
    );

    final mainCol = Column(
      children: [
        if (overlayFile == null) buildHeader(),
        Expanded(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
                6 * scale,
                (3 + design.detailsYOffset * 0.4) * scale,
                6 * scale,
                3 * scale),
            child: design.isHorizontal
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: photoOnRight
                        ? [
                            if (design.showQr) ...[
                              QrImageView(
                                data:
                                    '${design.orgName}|${student.rollNo}|${student.name}|${student.mobile}',
                                size: 26 * scale,
                                padding: EdgeInsets.zero,
                                backgroundColor: Colors.white,
                              ),
                              SizedBox(width: 4 * scale),
                            ],
                            detailsColH,
                            SizedBox(width: 6 * scale),
                            photoColH,
                          ]
                        : [
                            photoColH,
                            SizedBox(width: 6 * scale),
                            detailsColH,
                            if (design.showQr) ...[
                              SizedBox(width: 4 * scale),
                              QrImageView(
                                data:
                                    '${design.orgName}|${student.rollNo}|${student.name}|${student.mobile}',
                                size: 26 * scale,
                                padding: EdgeInsets.zero,
                                backgroundColor: Colors.white,
                              ),
                            ],
                          ],
                  )
                : Column(
                    children: [
                      if (st == 'split')
                        Container(
                          width: double.infinity,
                          padding: EdgeInsets.symmetric(vertical: 4 * scale),
                          color: tpl.bgTint,
                          alignment: Alignment.center,
                          child: photoWidget(52 * scale, 64 * scale),
                        )
                      else
                        photoWidget(52 * scale, 64 * scale),
                      SizedBox(height: 4 * scale),
                      Text(
                        student.name.toUpperCase(),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: (design.detailsFontSize + 1.4) * scale,
                            fontWeight: FontWeight.bold,
                            color: primary),
                      ),
                      Container(
                        margin: EdgeInsets.only(
                            top: 2 * scale, bottom: 4 * scale),
                        padding: EdgeInsets.symmetric(
                            horizontal: 7 * scale, vertical: 1.5 * scale),
                        decoration: BoxDecoration(
                            color: accent,
                            borderRadius: BorderRadius.circular(8 * scale)),
                        child: Text(
                          '${student.className} | Roll: ${student.rollNo}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 6.2 * scale,
                              fontWeight: FontWeight.bold,
                              color: Colors.white),
                        ),
                      ),
                      Container(
                        width: double.infinity,
                        padding: EdgeInsets.all(st == 'modern' ? 4 * scale : 0),
                        decoration: st == 'modern'
                            ? BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(4 * scale),
                                border:
                                    Border.all(color: primary.withOpacity(0.3)),
                              )
                            : null,
                        child: Column(
                          children: [
                            infoRow('Father', student.fatherName),
                            infoRow('DOB', student.dob),
                            infoRow('Mobile', student.mobile),
                            infoRow('Blood', student.bloodGroup),
                            infoRow('Address', student.address),
                            infoRow('PIN', student.pinCode),
                          ],
                        ),
                      ),
                      const Spacer(),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          if (design.showQr)
                            QrImageView(
                              data:
                                  '${design.orgName}|${student.rollNo}|${student.name}|${student.mobile}',
                              size: 26 * scale,
                              padding: EdgeInsets.zero,
                              backgroundColor: Colors.white,
                            )
                          else
                            SizedBox(width: 24 * scale),
                          Column(
                            children: [
                              if (signFile != null)
                                Image.file(
                                  signFile,
                                  width: 34 * scale,
                                  height: 13 * scale,
                                  fit: BoxFit.contain,
                                ),
                              Text('Principal Sign',
                                  style: TextStyle(
                                      fontSize: 5.5 * scale,
                                      color: Colors.grey.shade700)),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
          ),
        ),
        if (overlayFile == null)
          Container(
            width: double.infinity,
            padding: EdgeInsets.symmetric(
                vertical: 3 * scale, horizontal: 4 * scale),
            decoration: headerDeco(),
            child: Text(
              '${design.orgAddress} • Ph: ${design.emergencyPhone}',
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: orgTxt, fontSize: 5.0 * scale),
            ),
          ),
      ],
    );

    return Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        color: (st == 'modern' || st == 'split') ? tpl.bgTint : Colors.white,
        borderRadius: BorderRadius.circular(8 * scale),
        border: Border.all(
            color: st == 'framed' ? primary : Colors.white24,
            width: st == 'framed' ? 2.4 * scale : 0.6),
        boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 10)],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          if (overlayFile != null)
            Positioned.fill(
              child: Image.file(overlayFile, fit: BoxFit.fill),
            ),
          Row(
            children: [
              if (hasLeftBar && overlayFile == null)
                SizedBox(
                  width: 10 * scale,
                  child: Column(
                    children: [
                      Expanded(child: Container(color: primary)),
                      Container(height: 40 * scale, color: accent),
                    ],
                  ),
                ),
              Expanded(child: mainCol),
              if (hasRightBar && overlayFile == null)
                Container(
                  width: 9 * scale,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [primary, accent],
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                    ),
                  ),
                ),
            ],
          ),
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
          title: const Text('200 ID Card Designs',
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
        childAspectRatio: horizontal ? 1.18 : 0.56,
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
                    child: FittedBox(
                      fit: BoxFit.contain,
                      child: LiveIdCardView(
                        student: widget.sampleStudent,
                        design: previewDesign,
                        scale: 0.9,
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

// ======================= MAIN SHELL =======================

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _tab = 0;
  bool _showBack = false;
  int _selectedIdx = 0;
  bool _autoAdvanceShoot = true;
  bool _missingPhotoOnly = false;
  bool _busy = false;
  String _busyText = '';
  String _searchQuery = '';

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

  Future<void> _checkForUpdate({bool manual = false}) async {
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
      for (final a in assets) {
        if (a['name'].toString().endsWith('.apk')) {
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
              'Krishna ID Card Maker ka naya update ($latestTag) aa gaya hai.\n\nUpdate Now dabate hi naya version download hokar seedha install ho jayega (aapka student data safe rahega).',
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
        final apkFile = File('${dir.path}/krishna_update_$tag.apk');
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
      setState(() => _design = CardDesign.fromJson(jsonDecode(dStr)));
    }
    if (sStr != null) {
      final list =
          (jsonDecode(sStr) as List).map((e) => Student.fromJson(e)).toList();
      if (list.isNotEmpty) {
        setState(() => _students = list);
      }
    }
  }

  Future<void> _saveData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('krishna_design_v2', jsonEncode(_design.toJson()));
    await prefs.setString('krishna_students_v2',
        jsonEncode(_students.map((e) => e.toJson()).toList()));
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
        SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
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
                'File: $fileName (${(bytes.length / 1024).toStringAsFixed(1)} KB)',
                style: const TextStyle(color: Colors.white70, fontSize: 12)),
            const SizedBox(height: 16),
            FilledButton.icon(
              icon: const Icon(Icons.folder_open),
              label: const Text('Select Folder & Save (Phone Storage)'),
              onPressed: () async {
                Navigator.pop(ctx);
                try {
                  String? dirPath = await FilePicker.platform
                      .getDirectoryPath(dialogTitle: 'Select Save Folder');
                  if (dirPath != null) {
                    final file = File('$dirPath/$fileName');
                    await file.writeAsBytes(bytes);
                    _toast('Saved in: $dirPath/$fileName');
                    return;
                  }
                } catch (_) {}
                final fallbackDir = await getApplicationDocumentsDirectory();
                final file = File('${fallbackDir.path}/$fileName');
                await file.writeAsBytes(bytes);
                await Share.shareXFiles([XFile(file.path)],
                    text: 'Saved from Krishna ID Card Maker');
              },
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              icon: const Icon(Icons.share),
              label: const Text('Share / Send on WhatsApp'),
              onPressed: () async {
                Navigator.pop(ctx);
                final dir = await getTemporaryDirectory();
                final file = File('${dir.path}/$fileName');
                await file.writeAsBytes(bytes);
                await Share.shareXFiles([XFile(file.path)],
                    text: 'Krishna ID Card Maker Pro');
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

  Future<void> _saveA4PdfToFolder(
      {int perPage = 10, bool includeBack = false}) async {
    setState(() {
      _busy = true;
      _busyText = 'Creating High-DPI A4 PDF...';
    });
    try {
      final pdfBytes = await PdfEngine.generateA4ProofPdf(_students, _design,
          perPage: perPage, includeBack: includeBack);
      setState(() => _busy = false);
      await _saveBytesWithFolderPopup(
          pdfBytes, 'Krishna_A4_Proof_${perPage}Up.pdf', 'Save A4 Proof PDF');
    } catch (e) {
      setState(() => _busy = false);
      _toast('Error: $e');
    }
  }

  Future<void> _exportBulkHdZip() async {
    setState(() {
      _busy = true;
      _busyText = 'Rendering 300 DPI HD Cards ZIP...';
    });
    try {
      final archive = Archive();
      for (int i = 0; i < _students.length; i++) {
        final s = _students[i];
        setState(() =>
            _busyText = 'Rendering HD Card ${i + 1}/${_students.length}...');
        final pdfBytes =
            await PdfEngine.generateSinglePdf(s, _design, isBack: false);
        await for (final page in Printing.raster(pdfBytes, dpi: 300)) {
          final png = await page.toPng();
          final safeName =
              '${s.rollNo}_${s.name.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}.png';
          archive.addFile(ArchiveFile(safeName, png.length, png));
          break;
        }
      }
      final zipBytes = ZipEncoder().encode(archive);
      setState(() => _busy = false);
      if (zipBytes != null) {
        await _saveBytesWithFolderPopup(
            Uint8List.fromList(zipBytes),
            'Krishna_HD_ID_Cards_300DPI.zip',
            'Save Bulk 300 DPI HD Cards ZIP');
      }
    } catch (e) {
      setState(() => _busy = false);
      _toast('ZIP Error: $e');
    }
  }

  Future<void> _capturePhotoForStudent(
    Student target,
    ImageSource source, {
    bool advanceIfShootTab = false,
  }) async {
    final XFile? file = await _picker.pickImage(
      source: source,
      imageQuality: 95,
      maxWidth: 1400,
    );
    if (file == null) return;

    setState(() {
      _busy = true;
      _busyText = _design.useAutoPhotoCorrection
          ? 'Auto-correcting ${target.name} photo...'
          : 'Saving photo...';
    });

    try {
      final savedPath = await ImageFxEngine.processAndSaveStudentPhoto(
        inputPath: file.path,
        studentId: target.id,
        autoCorrect: _design.useAutoPhotoCorrection,
        removeBg: _design.usePhotoBackgroundChanger,
        targetBgHexColor: _design.photoBgColor,
      );

      setState(() {
        target.photoPath = savedPath;
        _busy = false;
        if (advanceIfShootTab &&
            _autoAdvanceShoot &&
            _selectedIdx < _students.length - 1) {
          _selectedIdx++;
        }
      });
      _saveData();
      _toast('${target.name} ki photo save ho gayi!');
    } catch (e) {
      setState(() => _busy = false);
      _toast('Photo Error: $e');
    }
  }

  Future<void> _bulkAutoMatchPhotos() async {
    if (_students.isEmpty) {
      _toast('Pehle Excel file import karein!');
      return;
    }
    final res = await FilePicker.platform
        .pickFiles(type: FileType.image, allowMultiple: true);
    if (res == null || res.files.isEmpty) return;

    setState(() {
      _busy = true;
      _busyText = 'Matching & auto-correcting photos...';
    });

    int matched = 0;
    try {
      for (int i = 0; i < res.files.length; i++) {
        final f = res.files[i];
        final filePath = f.path;
        if (filePath == null) continue;
        final base = f.name.contains('.')
            ? f.name.substring(0, f.name.lastIndexOf('.')).toLowerCase().trim()
            : f.name.toLowerCase().trim();
        final baseNoZero = base.replaceFirst(RegExp(r'^0+'), '');

        Student? found;
        for (final s in _students) {
          final roll = s.rollNo.toLowerCase().trim();
          final rollNoZero = roll.replaceFirst(RegExp(r'^0+'), '');
          final name = s.name.toLowerCase().trim();
          if (roll == base ||
              (rollNoZero.isNotEmpty && rollNoZero == baseNoZero) ||
              name == base) {
            found = s;
            break;
          }
        }

        final Student? matchedStudent = found;
        if (matchedStudent != null) {
          setState(() {
            _busyText =
                'Auto-correcting (${matched + 1}) ${matchedStudent.name} (${matchedStudent.rollNo})...';
          });
          final savedPath = await ImageFxEngine.processAndSaveStudentPhoto(
            inputPath: filePath,
            studentId: matchedStudent.id,
            autoCorrect: _design.useAutoPhotoCorrection,
            removeBg: _design.usePhotoBackgroundChanger,
            targetBgHexColor: _design.photoBgColor,
          );
          matchedStudent.photoPath = savedPath;
          matched++;
        }
      }
      setState(() => _busy = false);
      _saveData();
      _toast(
          '$matched / ${res.files.length} Photos Excel se Auto-Match ho gayi!');
    } catch (e) {
      setState(() => _busy = false);
      _toast('Bulk Match Error: $e');
    }
  }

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

  Future<void> _importExcel() async {
    final res = await FilePicker.platform
        .pickFiles(type: FileType.custom, allowedExtensions: ['xlsx']);
    if (res == null || res.files.single.path == null) return;
    try {
      final bytes = File(res.files.single.path!).readAsBytesSync();
      final excel = xl.Excel.decodeBytes(bytes);
      final sheet = excel.tables.values.first;
      final imported = <Student>[];
      for (int i = 1; i < sheet.rows.length; i++) {
        final r = sheet.rows[i];
        String val(int idx) => idx < r.length ? _readExcelCell(r[idx]) : '';
        if (val(0).isEmpty && val(1).isEmpty) continue;
        imported.add(Student(
          id: '${DateTime.now().millisecondsSinceEpoch}_$i',
          rollNo: val(0).isEmpty ? '$i' : val(0),
          name: val(1),
          className: val(2),
          fatherName: val(3),
          dob: val(4),
          mobile: val(5),
          bloodGroup: val(6),
          address: val(7),
          pinCode: val(8),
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

  @override
  Widget build(BuildContext context) {
    return Stack(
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
                      Text('Krishna ID Studio PRO v2.5',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 14, fontWeight: FontWeight.bold)),
                      Text('SHREE KRISHNA GRAPHICS • 200 DESIGNS',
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
              IconButton(
                tooltip: 'Check App Update',
                icon: const Icon(Icons.system_update_alt, color: Colors.amber),
                onPressed: () => _checkForUpdate(manual: true),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF16A34A),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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
          body: IndexedStack(
            index: _tab,
            children: [
              _buildStudioTab(),
              _buildShootTab(),
              _buildDataTab(),
              _buildExportTab(),
            ],
          ),
          bottomNavigationBar: NavigationBar(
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
    );
  }

  // ======================= TAB 1: STUDIO =======================

  Widget _buildStudioTab() {
    final activeTpl =
        TemplateCatalog.getTemplate(_design.templateIndex, _design.isHorizontal);

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            ChoiceChip(
              label: const Text('FRONT VIEW'),
              selected: !_showBack,
              onSelected: (_) => setState(() => _showBack = false),
            ),
            const SizedBox(width: 8),
            ChoiceChip(
              label: const Text('BACK VIEW'),
              selected: _showBack,
              onSelected: (_) => setState(() => _showBack = true),
            ),
            const Spacer(),
            OutlinedButton.icon(
              icon: const Icon(Icons.screen_rotation, size: 16),
              label: Text(_design.isHorizontal ? 'Horizontal' : 'Vertical',
                  style: const TextStyle(fontSize: 12)),
              onPressed: () {
                setState(() => _design.isHorizontal = !_design.isHorizontal);
                _saveData();
              },
            ),
          ],
        ),
        const SizedBox(height: 10),
        Center(
          child: GestureDetector(
            onTap: () => showDialog(
              context: context,
              builder: (_) => Dialog(
                backgroundColor: Colors.transparent,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LiveIdCardView(
                      student: _currentStudent,
                      design: _design,
                      showBack: _showBack,
                      scale: 1.3,
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Close Zoom Preview')),
                  ],
                ),
              ),
            ),
            child: LiveIdCardView(
              student: _currentStudent,
              design: _design,
              showBack: _showBack,
              scale: 1.05,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Center(
          child: Text(
              'Design: ${activeTpl.code} (${activeTpl.name}) • Preview: ${_currentStudent.name}',
              style: const TextStyle(fontSize: 11, color: Colors.white60)),
        ),
        const SizedBox(height: 12),

        // 200 Designs Quick Launcher Card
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
                    const Text('200 Pro ID Card Designs',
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
                'Upload school logo in Section 3 and tap below to auto-extract matching colors.',
                style: TextStyle(fontSize: 11, color: Colors.white70),
              ),
              const SizedBox(height: 10),
              ElevatedButton.icon(
                icon: const Icon(Icons.colorize_outlined),
                label: const Text('Extract AI Palette From Uploaded Logo'),
                onPressed: () async {
                  final logoPath = _design.logoPath;
                  if (logoPath == null || logoPath.isEmpty) {
                    _toast('Upload your logo first in Section 3!');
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
          title: const Text('2. CorelDRAW Template Overlay',
              style: TextStyle(fontWeight: FontWeight.bold)),
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Text(
                'Import blank PNG/JPG designs exported from CorelDRAW to use as card background.',
                style: TextStyle(fontSize: 11, color: Colors.white70),
              ),
            ),
            CheckboxListTile(
              title: const Text('Enable CorelDRAW Overlay'),
              value: _design.applyOverlay,
              onChanged: (v) {
                setState(() => _design.applyOverlay = v ?? false);
                _saveData();
              },
            ),
            ListTile(
              title: const Text('Load CorelDRAW PNG / JPG'),
              subtitle: Text(_design.corelDrawOverlayPath != null
                  ? 'CorelDRAW Backdrop Loaded'
                  : 'No Template Set'),
              trailing: const Icon(Icons.file_upload),
              onTap: () async {
                final res =
                    await FilePicker.platform.pickFiles(type: FileType.image);
                if (res != null && res.files.single.path != null) {
                  setState(() {
                    _design.corelDrawOverlayPath = res.files.single.path;
                    _design.applyOverlay = true;
                  });
                  _saveData();
                  _toast('CorelDRAW Template Imported!');
                }
              },
            ),
            const SizedBox(height: 10),
          ],
        ),
        ExpansionTile(
          title: const Text('3. School / Org Info, Logo & Sign',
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
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.image),
                    label: const Text('Upload Logo'),
                    onPressed: () async {
                      final f =
                          await _picker.pickImage(source: ImageSource.gallery);
                      if (f != null) {
                        setState(() => _design.logoPath = f.path);
                        _saveData();
                        _toast('Logo Uploaded!');
                      }
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.draw),
                    label: const Text('Principal Sign'),
                    onPressed: () async {
                      final f =
                          await _picker.pickImage(source: ImageSource.gallery);
                      if (f == null) return;
                      String finalPath = f.path;

                      if (_design.useSignTransparent) {
                        setState(() {
                          _busy = true;
                          _busyText = 'Cleaning Signature Background...';
                        });
                        finalPath =
                            await ImageFxEngine.processSignatureTransparent(
                                f.path);
                        setState(() => _busy = false);
                      }

                      setState(() => _design.signPath = finalPath);
                      _saveData();
                      _toast('Signature Applied!');
                    },
                  ),
                ),
              ],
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
            _sliderRow('School Name Font Size', _design.orgFontSize, 7, 15,
                (v) => _design.orgFontSize = v),
            _sliderRow('Tagline Font Size', _design.taglineFontSize, 5, 10,
                (v) => _design.taglineFontSize = v),
            _sliderRow('Student Info Font Size', _design.detailsFontSize, 5.5,
                10, (v) => _design.detailsFontSize = v),
            _sliderRow('Vertical Position (Push Down)', _design.detailsYOffset,
                0, 18, (v) => _design.detailsYOffset = v),
            const SizedBox(height: 6),
            _colorPickerRow('Header Color', _design.primaryColor,
                (c) => _design.primaryColor = c),
            _colorPickerRow('Accent Color', _design.accentColor,
                (c) => _design.accentColor = c),
            _colorPickerRow('Details Text Color', _design.detailsTextColor,
                (c) => _design.detailsTextColor = c),
            SwitchListTile(
              title: const Text('Auto QR Code on Card'),
              value: _design.showQr,
              onChanged: (v) {
                setState(() => _design.showQr = v);
                _saveData();
              },
            ),
          ],
        ),
        ExpansionTile(
          title: const Text('5. Back-Side Rules & Session',
              style: TextStyle(fontWeight: FontWeight.bold)),
          children: [
            _textInput('Session Text', _design.sessionText,
                (v) => _design.sessionText = v),
            _textInput('Back-Side Instructions', _design.backRules,
                (v) => _design.backRules = v,
                maxLines: 4),
          ],
        ),
        const SizedBox(height: 30),
      ],
    );
  }

  // ======================= TAB 2: CAMERA & AI =======================

  Widget _buildShootTab() {
    final s = _currentStudent;
    final pPath = s.photoPath;
    final hasPhoto = pPath != null && File(pPath).existsSync();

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
              CircleAvatar(
                radius: 56,
                backgroundColor: Colors.white12,
                backgroundImage: hasPhoto ? FileImage(File(pPath)) : null,
                child: hasPhoto ? null : const Icon(Icons.person, size: 48),
              ),
              const SizedBox(height: 10),
              Text(s.name,
                  style: const TextStyle(
                      fontSize: 20, fontWeight: FontWeight.bold)),
              Text('${s.className}  •  Roll No: ${s.rollNo}',
                  style: const TextStyle(color: Colors.white70)),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                    color: Colors.blue.withOpacity(0.15),
                    borderRadius: BorderRadius.circular(10)),
                child: Column(
                  children: [
                    SwitchListTile(
                      dense: true,
                      title: const Text('Auto Photo Correction (3:4 + Color Fix)',
                          style: TextStyle(
                              fontSize: 12, fontWeight: FontWeight.bold)),
                      subtitle: const Text(
                          'Auto passport crop + brightness & contrast enhance',
                          style:
                              TextStyle(fontSize: 10, color: Colors.white70)),
                      value: _design.useAutoPhotoCorrection,
                      onChanged: (v) {
                        setState(() => _design.useAutoPhotoCorrection = v);
                        _saveData();
                      },
                    ),
                    SwitchListTile(
                      dense: true,
                      title: const Text('Auto Remove Photo Background',
                          style: TextStyle(
                              fontSize: 12, fontWeight: FontWeight.bold)),
                      subtitle: const Text(
                          'Replaces white/plain wall with selected studio color',
                          style:
                              TextStyle(fontSize: 10, color: Colors.white70)),
                      value: _design.usePhotoBackgroundChanger,
                      onChanged: (v) {
                        setState(() => _design.usePhotoBackgroundChanger = v);
                        _saveData();
                      },
                    ),
                    if (_design.usePhotoBackgroundChanger)
                      _colorPickerRow('Studio BG Color', _design.photoBgColor,
                          (c) => _design.photoBgColor = c),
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
          label: const Text('Bulk Auto-Match Photos with Excel (Roll No / Name)'),
          onPressed: _bulkAutoMatchPhotos,
        ),
      ],
    );
  }

  // ======================= TAB 3: BULK DATA (CLICK PHOTO ON EVERY ROW) =======================

  Widget _buildDataTab() {
    final photoDone = _students.where((s) {
      final p = s.photoPath;
      return p != null && File(p).existsSync();
    }).length;

    final visible = _students.where((s) {
      final p = s.photoPath;
      if (_missingPhotoOnly && p != null && File(p).existsSync()) {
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
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              FilledButton.icon(
                  icon: const Icon(Icons.upload_file, size: 16),
                  label: const Text('Import Excel',
                      style: TextStyle(fontSize: 12)),
                  onPressed: _importExcel),
              FilledButton.tonalIcon(
                  icon: const Icon(Icons.auto_fix_high, size: 16),
                  label: const Text('Bulk Photo Match',
                      style: TextStyle(fontSize: 12)),
                  onPressed: _bulkAutoMatchPhotos),
              OutlinedButton.icon(
                  icon: const Icon(Icons.person_add, size: 16),
                  label: const Text('Add', style: TextStyle(fontSize: 12)),
                  onPressed: () => _openStudentDialog()),
              OutlinedButton.icon(
                  icon: const Icon(Icons.download, size: 16),
                  label: const Text('Sample', style: TextStyle(fontSize: 12)),
                  onPressed: _downloadSampleExcel),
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
                  const Text('Auto Photo Fix', style: TextStyle(fontSize: 11)),
                  Transform.scale(
                    scale: 0.78,
                    child: Switch(
                      value: _design.useAutoPhotoCorrection,
                      onChanged: (v) {
                        setState(() => _design.useAutoPhotoCorrection = v);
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
              final pPath = s.photoPath;
              final hasPhoto = pPath != null && File(pPath).existsSync();

              return Card(
                color: const Color(0xFF1E293B),
                margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Row(
                    children: [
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
                              hasPhoto ? FileImage(File(pPath)) : null,
                          child: hasPhoto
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
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: 'Gallery Photo',
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints(minWidth: 32, minHeight: 32),
                        icon: const Icon(Icons.photo_library,
                            size: 19, color: Colors.amber),
                        onPressed: () =>
                            _capturePhotoForStudent(s, ImageSource.gallery),
                      ),
                      PopupMenuButton<String>(
                        padding: EdgeInsets.zero,
                        icon: const Icon(Icons.more_vert, size: 19),
                        onSelected: (action) {
                          if (action == 'edit') {
                            _openStudentDialog(existing: s);
                          } else if (action == 'preview') {
                            setState(() {
                              _selectedIdx = realIdx;
                              _tab = 0;
                            });
                          } else if (action == 'delete') {
                            setState(() => _students.removeAt(realIdx));
                            _saveData();
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                              value: 'preview', child: Text('Preview Card')),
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
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        _exportCard(
          '1. Direct Print Proof PDF (10 Cards / A4 Sheet)',
          'Opens native Android Print / Save PDF directly with cut marks.',
          Icons.print,
          const Color(0xFF16A34A),
          () => _directPrintProofPdf(perPage: 10, includeBack: false),
        ),
        _exportCard(
          '2. Direct Print Front + Back Duplex A4 PDF',
          'Auto-mirrored back side for double-sided printing (10 Cards/A4).',
          Icons.flip,
          const Color(0xFF2563EB),
          () => _directPrintProofPdf(perPage: 10, includeBack: true),
        ),
        _exportCard(
          '3. Save A4 Proof PDF to Custom Folder',
          'Choose your exact phone folder or share directly on WhatsApp.',
          Icons.folder,
          const Color(0xFFD97706),
          () => _saveA4PdfToFolder(perPage: 10, includeBack: true),
        ),
        _exportCard(
          '4. Save 9-Up Portrait A4 Sheet PDF',
          '3x3 upright A4 layout with cut marks.',
          Icons.grid_view,
          const Color(0xFF7C3AED),
          () => _saveA4PdfToFolder(perPage: 9, includeBack: false),
        ),
        _exportCard(
          '5. Bulk 300 DPI HD PNG Cards (ZIP + Folder Popup)',
          'Exports every student card as a sharp 300 DPI HD image inside a ZIP.',
          Icons.archive,
          const Color(0xFF0891B2),
          _exportBulkHdZip,
        ),
        _exportCard(
          '6. Single CR80 Card Vector PDF (${_currentStudent.name})',
          'Exact 54×86mm PVC printer-ready PDF.',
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
            Text(label, style: const TextStyle(fontSize: 12)),
            Text(val.toStringAsFixed(1),
                style: const TextStyle(
                    fontSize: 12,
                    color: Colors.amber,
                    fontWeight: FontWeight.bold)),
          ],
        ),
        Slider(
          value: val.clamp(min, max),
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
      0xFF1E3A8A,
      0xFF065F46,
      0xFF991B1B,
      0xFF0F172A,
      0xFFC2410C,
      0xFF3730A3,
      0xFF115E59,
      0xFF581C87,
      0xFFF59E0B,
      0xFF0284C7,
      0xFFFFFFFF,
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

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF0F172A),
        title: Text(existing == null ? 'Add New Student' : 'Edit Student'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _dialogField('Roll No', rollC),
              _dialogField('Student Name', nameC),
              _dialogField('Class & Section', clsC),
              _dialogField('Father Name', fatherC),
              _dialogField('Date of Birth', dobC),
              _dialogField('Mobile Number', mobC),
              _dialogField('Blood Group', bloodC),
              _dialogField('Address', addrC),
              _dialogField('PIN Code', pinC),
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
';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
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

const String kGithubRepo =
    String.fromEnvironment('GITHUB_REPO', defaultValue: '');
const String kCurrentBuildTag =
    String.fromEnvironment('BUILD_TAG', defaultValue: 'local');

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const KrishnaIdMakerApp());
}

/// Top-level background isolate worker for Auto Photo Correction + 3:4 Passport Crop + Optional Studio BG
Uint8List _photoAutoCorrectWorker(Map<String, dynamic> args) {
  final Uint8List rawBytes = args['bytes'] as Uint8List;
  final bool autoCorrect = args['autoCorrect'] as bool;
  final bool removeBg = args['removeBg'] as bool;
  final int targetBgHex = args['bgHex'] as int;

  final decoded = img_lib.decodeImage(rawBytes);
  if (decoded == null) return rawBytes;

  // 1. Fix phone camera EXIF rotation
  var image = img_lib.bakeOrientation(decoded);

  // 2. Auto 3:4 Passport Center Crop & Color Enhancement
  if (autoCorrect) {
    int targetW = image.width;
    int targetH = (image.width * 4 / 3).round();
    if (targetH > image.height) {
      targetH = image.height;
      targetW = (image.height * 3 / 4).round();
    }
    final cropX = (image.width - targetW) ~/ 2;
    final cropY = ((image.height - targetH) * 0.35).round().clamp(0, image.height - targetH);
    image = img_lib.copyCrop(
      image,
      x: cropX,
      y: cropY,
      width: targetW,
      height: targetH,
    );

    // Crisp print resolution for CR80 cards
    image = img_lib.copyResize(image, width: 450, height: 600);

    // Auto lighting, contrast & colour boost
    image = img_lib.adjustColor(
      image,
      brightness: 1.07,
      contrast: 1.12,
      saturation: 1.08,
    );
  } else if (image.width > 900) {
    image = img_lib.copyResize(image, width: 720);
  }

  // 3. Optional Plain-Wall / Green-Screen Studio Background Replacement
  if (removeBg) {
    final bgCol = img_lib.ColorRgb8(
      (targetBgHex >> 16) & 0xFF,
      (targetBgHex >> 8) & 0xFF,
      targetBgHex & 0xFF,
    );
    for (int y = 0; y < image.height; y++) {
      for (int x = 0; x < image.width; x++) {
        final pixel = image.getPixel(x, y);
        final r = pixel.r.toInt();
        final g = pixel.g.toInt();
        final b = pixel.b.toInt();
        if ((r > 195 && g > 195 && b > 195) ||
            (r > 240 && g > 210) ||
            (r < 110 && g > 170 && b < 110)) {
          image.setPixel(x, y, bgCol);
        }
      }
    }
  }

  return Uint8List.fromList(img_lib.encodeJpg(image, quality: 92));
}

class KrishnaIdMakerApp extends StatelessWidget {
  const KrishnaIdMakerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Krishna ID Card Maker PRO v2.5',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorSchemeSeed: const Color(0xFF2563EB),
        scaffoldBackgroundColor: const Color(0xFF0B1120),
      ),
      home: const MainShell(),
    );
  }
}

// ======================= DATA MODELS & 200 TEMPLATES =======================

class BrandPalette {
  final int primary;
  final int accent;
  const BrandPalette(this.primary, this.accent);
}

class CardTemplate {
  final int id; // 0..99
  final bool isHorizontal;
  final String code; // V-001..V-100 or H-001..H-100
  final String name;
  final String style;
  final String styleLabel;
  final Color primary;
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
    required this.accent,
    required this.bgTint,
    required this.defaultPhotoShape,
  });
}

class TemplateCatalog {
  static const List<({String key, String label})> styles = [
    (key: 'classic', label: 'Classic'),
    (key: 'wave', label: 'Curved'),
    (key: 'diagonal', label: 'Gradient'),
    (key: 'sidebar', label: 'Left Strip'),
    (key: 'modern', label: 'Soft Tint'),
    (key: 'framed', label: 'Framed'),
    (key: 'badge', label: 'Badge'),
    (key: 'stripe', label: 'Right Strip'),
    (key: 'split', label: 'Dual Split'),
    (key: 'minimal', label: 'Minimal'),
  ];

  static const List<({String name, int p, int a, int bg})> palettes = [
    (name: 'Navy Gold', p: 0xFF1E3A8A, a: 0xFFF59E0B, bg: 0xFFF1F5FF),
    (name: 'Emerald Mint', p: 0xFF065F46, a: 0xFF10B981, bg: 0xFFECFDF5),
    (name: 'Royal Crimson', p: 0xFF991B1B, a: 0xFFFBBF24, bg: 0xFFFEF2F2),
    (name: 'Corporate Slate', p: 0xFF0F172A, a: 0xFF0284C7, bg: 0xFFF1F5F9),
    (name: 'Saffron Crest', p: 0xFFC2410C, a: 0xFF1E293B, bg: 0xFFFFF7ED),
    (name: 'Indigo Royal', p: 0xFF3730A3, a: 0xFFEC4899, bg: 0xFFEEF2FF),
    (name: 'Teal Executive', p: 0xFF115E59, a: 0xFF14B8A6, bg: 0xFFF0FDFA),
    (name: 'Purple Crown', p: 0xFF581C87, a: 0xFFD946EF, bg: 0xFFFAF5FF),
    (name: 'Maroon Heritage', p: 0xFF7F1D1D, a: 0xFFD97706, bg: 0xFFFFF5F5),
    (name: 'Ocean Sapphire', p: 0xFF0369A1, a: 0xFF38BDF8, bg: 0xFFF0F9FF),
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
    return list[index.clamp(0, list.length - 1)];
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
  String? photoPath;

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
    this.photoPath,
  });

  Map<String, dynamic> toJson() => {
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
        'photoPath': photoPath,
      };

  factory Student.fromJson(Map<String, dynamic> m) => Student(
        id: m['id'] ?? DateTime.now().millisecondsSinceEpoch.toString(),
        rollNo: m['rollNo'] ?? '',
        name: m['name'] ?? '',
        className: m['className'] ?? '',
        fatherName: m['fatherName'] ?? '',
        dob: m['dob'] ?? '',
        mobile: m['mobile'] ?? '',
        bloodGroup: m['bloodGroup'] ?? '',
        address: m['address'] ?? '',
        pinCode: m['pinCode'] ?? '',
        photoPath: m['photoPath'],
      );
}

class CardDesign {
  String category;
  String orgName;
  String tagline;
  String orgAddress;
  String emergencyPhone;
  String sessionText;
  String backRules;
  int templateIndex; // 0..99
  bool isHorizontal;
  int primaryColor;
  int accentColor;
  int orgTextColor;
  int detailsTextColor;
  double orgFontSize;
  double taglineFontSize;
  double detailsFontSize;
  double detailsYOffset;
  bool showQr;
  String photoShape; // 'rounded', 'circle', 'square'
  String? logoPath;
  String? signPath;
  String? corelDrawOverlayPath;
  bool applyOverlay;
  bool useSignTransparent;
  bool usePhotoBackgroundChanger;
  bool useAutoPhotoCorrection;
  int photoBgColor;

  CardDesign({
    this.category = 'School',
    this.orgName = 'ST. XAVIER PUBLIC SCHOOL',
    this.tagline = 'Affiliated to CBSE, New Delhi | Excellence in Education',
    this.orgAddress = 'Station Road, Civil Lines, Jabalpur (M.P.) - 482001',
    this.emergencyPhone = '+91 87701 79858',
    this.sessionText = 'Session: 2026-2027',
    this.backRules =
        '1. This ID card must be worn daily on campus.\n2. Non-transferable & property of the institution.\n3. If found, please return to the school office.',
    this.templateIndex = 0,
    this.isHorizontal = false,
    this.primaryColor = 0xFF1E3A8A,
    this.accentColor = 0xFFF59E0B,
    this.orgTextColor = 0xFFFFFFFF,
    this.detailsTextColor = 0xFF0F172A,
    this.orgFontSize = 10.5,
    this.taglineFontSize = 6.2,
    this.detailsFontSize = 7.5,
    this.detailsYOffset = 3.0,
    this.showQr = true,
    this.photoShape = 'rounded',
    this.logoPath,
    this.signPath,
    this.corelDrawOverlayPath,
    this.applyOverlay = false,
    this.useSignTransparent = true,
    this.usePhotoBackgroundChanger = false,
    this.useAutoPhotoCorrection = true,
    this.photoBgColor = 0xFFFFFFFF,
  });

  CardDesign copyWithTemplate(CardTemplate t) => CardDesign(
        category: category,
        orgName: orgName,
        tagline: tagline,
        orgAddress: orgAddress,
        emergencyPhone: emergencyPhone,
        sessionText: sessionText,
        backRules: backRules,
        templateIndex: t.id,
        isHorizontal: t.isHorizontal,
        primaryColor: t.primary.value,
        accentColor: t.accent.value,
        orgTextColor: orgTextColor,
        detailsTextColor: detailsTextColor,
        orgFontSize: orgFontSize,
        taglineFontSize: taglineFontSize,
        detailsFontSize: detailsFontSize,
        detailsYOffset: detailsYOffset,
        showQr: showQr,
        photoShape: t.defaultPhotoShape,
        logoPath: logoPath,
        signPath: signPath,
        corelDrawOverlayPath: corelDrawOverlayPath,
        applyOverlay: false,
        useSignTransparent: useSignTransparent,
        usePhotoBackgroundChanger: usePhotoBackgroundChanger,
        useAutoPhotoCorrection: useAutoPhotoCorrection,
        photoBgColor: photoBgColor,
      );

  Map<String, dynamic> toJson() => {
        'category': category,
        'orgName': orgName,
        'tagline': tagline,
        'orgAddress': orgAddress,
        'emergencyPhone': emergencyPhone,
        'sessionText': sessionText,
        'backRules': backRules,
        'templateIndex': templateIndex,
        'isHorizontal': isHorizontal,
        'primaryColor': primaryColor,
        'accentColor': accentColor,
        'orgTextColor': orgTextColor,
        'detailsTextColor': detailsTextColor,
        'orgFontSize': orgFontSize,
        'taglineFontSize': taglineFontSize,
        'detailsFontSize': detailsFontSize,
        'detailsYOffset': detailsYOffset,
        'showQr': showQr,
        'photoShape': photoShape,
        'logoPath': logoPath,
        'signPath': signPath,
        'corelDrawOverlayPath': corelDrawOverlayPath,
        'applyOverlay': applyOverlay,
        'useSignTransparent': useSignTransparent,
        'usePhotoBackgroundChanger': usePhotoBackgroundChanger,
        'useAutoPhotoCorrection': useAutoPhotoCorrection,
        'photoBgColor': photoBgColor,
      };

  factory CardDesign.fromJson(Map<String, dynamic> m) => CardDesign(
        category: m['category'] ?? 'School',
        orgName: m['orgName'] ?? 'ST. XAVIER PUBLIC SCHOOL',
        tagline: m['tagline'] ?? 'Affiliated to CBSE, New Delhi',
        orgAddress: m['orgAddress'] ?? 'Jabalpur (M.P.) - 482001',
        emergencyPhone: m['emergencyPhone'] ?? '+91 87701 79858',
        sessionText: m['sessionText'] ?? 'Session: 2026-2027',
        backRules: m['backRules'] ?? '1. Wear card daily.\n2. Return if found.',
        templateIndex: (m['templateIndex'] ?? 0).clamp(0, 99),
        isHorizontal: m['isHorizontal'] ?? false,
        primaryColor: m['primaryColor'] ?? 0xFF1E3A8A,
        accentColor: m['accentColor'] ?? 0xFFF59E0B,
        orgTextColor: m['orgTextColor'] ?? 0xFFFFFFFF,
        detailsTextColor: m['detailsTextColor'] ?? 0xFF0F172A,
        orgFontSize: (m['orgFontSize'] ?? 10.5).toDouble(),
        taglineFontSize: (m['taglineFontSize'] ?? 6.2).toDouble(),
        detailsFontSize: (m['detailsFontSize'] ?? 7.5).toDouble(),
        detailsYOffset: (m['detailsYOffset'] ?? 3.0).toDouble(),
        showQr: m['showQr'] ?? true,
        photoShape: m['photoShape'] ?? 'rounded',
        logoPath: m['logoPath'],
        signPath: m['signPath'],
        corelDrawOverlayPath: m['corelDrawOverlayPath'],
        applyOverlay: m['applyOverlay'] ?? false,
        useSignTransparent: m['useSignTransparent'] ?? true,
        usePhotoBackgroundChanger: m['usePhotoBackgroundChanger'] ?? false,
        useAutoPhotoCorrection: m['useAutoPhotoCorrection'] ?? true,
        photoBgColor: m['photoBgColor'] ?? 0xFFFFFFFF,
      );
}

// ======================= IMAGE, AUTO-CORRECT & BG UTILITIES =======================

class ImageFxEngine {
  static Future<String> processAndSaveStudentPhoto({
    required String inputPath,
    required String studentId,
    required bool autoCorrect,
    required bool removeBg,
    required int targetBgHexColor,
  }) async {
    final dir = await getApplicationDocumentsDirectory();
    final safeId = studentId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final outPath =
        '${dir.path}/photo_${safeId}_${DateTime.now().millisecondsSinceEpoch}.jpg';

    try {
      final rawBytes = await File(inputPath).readAsBytes();
      if (!autoCorrect && !removeBg) {
        await File(outPath).writeAsBytes(rawBytes);
        return outPath;
      }
      final processed = await compute(_photoAutoCorrectWorker, {
        'bytes': rawBytes,
        'autoCorrect': autoCorrect,
        'removeBg': removeBg,
        'bgHex': targetBgHexColor,
      });
      await File(outPath).writeAsBytes(processed);
      return outPath;
    } catch (_) {
      final copied = await File(inputPath).copy(outPath);
      return copied.path;
    }
  }

  static Future<String> processSignatureTransparent(String inputPath) async {
    try {
      final file = File(inputPath);
      final bytes = await file.readAsBytes();
      final image = img_lib.decodeImage(bytes);
      if (image == null) return inputPath;

      final outImage = img_lib.Image(
        width: image.width,
        height: image.height,
        numChannels: 4,
      );

      for (int y = 0; y < image.height; y++) {
        for (int x = 0; x < image.width; x++) {
          final pixel = image.getPixel(x, y);
          final r = pixel.r.toInt();
          final g = pixel.g.toInt();
          final b = pixel.b.toInt();

          if (r > 200 && g > 200 && b > 200) {
            outImage.setPixel(x, y, img_lib.ColorRgba8(r, g, b, 0));
          } else {
            outImage.setPixel(x, y, img_lib.ColorRgba8(r, g, b, 255));
          }
        }
      }

      final dir = await getApplicationDocumentsDirectory();
      final outPath =
          '${dir.path}/sig_transparent_${DateTime.now().millisecondsSinceEpoch}.png';
      final outBytes = img_lib.encodePng(outImage);
      await File(outPath).writeAsBytes(outBytes);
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

      for (int y = 0; y < image.height; y += 4) {
        for (int x = 0; x < image.width; x += 4) {
          final pixel = image.getPixel(x, y);
          final r = pixel.r.toInt();
          final g = pixel.g.toInt();
          final b = pixel.b.toInt();
          // Skip near-white pixels for accurate brand extraction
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
      final accent =
          0xFF000000 | ((255 - avgR) << 16) | ((255 - avgG) << 8) | (255 - avgB);

      return BrandPalette(primary, accent);
    } catch (_) {
      return const BrandPalette(0xFF1E3A8A, 0xFFF59E0B);
    }
  }
}

// ======================= PDF & HD RENDER ENGINE =======================

class PdfEngine {
  static pw.MemoryImage? _loadImg(String? path) {
    if (path == null || path.isEmpty) return null;
    try {
      final f = File(path);
      if (f.existsSync()) {
        return pw.MemoryImage(f.readAsBytesSync());
      }
    } catch (_) {}
    return null;
  }

  static pw.Widget buildPdfCard(Student s, CardDesign d, {bool isBack = false}) {
    final tpl = TemplateCatalog.getTemplate(d.templateIndex, d.isHorizontal);
    final primary = PdfColor.fromInt(d.primaryColor);
    final accent = PdfColor.fromInt(d.accentColor);
    final orgTxt = PdfColor.fromInt(d.orgTextColor);
    final detTxt = PdfColor.fromInt(d.detailsTextColor);
    final bgTint = PdfColor.fromInt(tpl.bgTint.value);
    final w = (d.isHorizontal ? 86.0 : 54.0) * PdfPageFormat.mm;
    final h = (d.isHorizontal ? 54.0 : 86.0) * PdfPageFormat.mm;

    if (isBack) {
      return pw.Container(
        width: w,
        height: h,
        decoration: pw.BoxDecoration(
          color: PdfColors.white,
          border: pw.Border.all(color: PdfColors.grey300, width: 0.4),
        ),
        child: pw.Column(
          children: [
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.symmetric(vertical: 6, horizontal: 8),
              color: primary,
              child: pw.Text(
                'RULES & INSTRUCTIONS',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(
                    color: orgTxt, fontSize: 8.5, fontWeight: pw.FontWeight.bold),
              ),
            ),
            pw.Container(height: 2.5, color: accent),
            pw.Expanded(
              child: pw.Padding(
                padding: const pw.EdgeInsets.all(8),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(d.backRules,
                        style: pw.TextStyle(
                            fontSize: 6.8, color: dethis.detailsYOffset = 3.0,
    this.showQr = true,
    this.photoShape = 'rounded',
    this.logoPath,
    this.signPath,
    this.corelDrawOverlayPath,
    this.applyOverlay = false,
    this.useSignTransparent = true,
    this.usePhotoBackgroundChanger = false,
    this.useAutoPhotoCorrection = true,
    this.photoBgColor = 0xFFFFFFFF,
  });

  CardDesign copyWithTemplate(CardTemplate t) => CardDesign(
        category: category,
        orgName: orgName,
        tagline: tagline,
        orgAddress: orgAddress,
        emergencyPhone: emergencyPhone,
        sessionText: sessionText,
        backRules: backRules,
        templateIndex: t.id,
        isHorizontal: t.isHorizontal,
        primaryColor: t.primary.value,
        accentColor: t.accent.value,
        orgTextColor: orgTextColor,
        detailsTextColor: detailsTextColor,
        orgFontSize: orgFontSize,
        taglineFontSize: taglineFontSize,
        detailsFontSize: detailsFontSize,
        detailsYOffset: detailsYOffset,
        showQr: showQr,
        photoShape: t.defaultPhotoShape,
        logoPath: logoPath,
        signPath: signPath,
        corelDrawOverlayPath: corelDrawOverlayPath,
        applyOverlay: false,
        useSignTransparent: useSignTransparent,
        usePhotoBackgroundChanger: usePhotoBackgroundChanger,
        useAutoPhotoCorrection: useAutoPhotoCorrection,
        photoBgColor: photoBgColor,
      );

  Map<String, dynamic> toJson() => {
        'category': category,
        'orgName': orgName,
        'tagline': tagline,
        'orgAddress': orgAddress,
        'emergencyPhone': emergencyPhone,
        'sessionText': sessionText,
        'backRules': backRules,
        'templateIndex': templateIndex,
        'isHorizontal': isHorizontal,
        'primaryColor': primaryColor,
        'accentColor': accentColor,
        'orgTextColor': orgTextColor,
        'detailsTextColor': detailsTextColor,
        'orgFontSize': orgFontSize,
        'taglineFontSize': taglineFontSize,
        'detailsFontSize': detailsFontSize,
        'detailsYOffset': detailsYOffset,
        'showQr': showQr,
        'photoShape': photoShape,
        'logoPath': logoPath,
        'signPath': signPath,
        'corelDrawOverlayPath': corelDrawOverlayPath,
        'applyOverlay': applyOverlay,
        'useSignTransparent': useSignTransparent,
        'usePhotoBackgroundChanger': usePhotoBackgroundChanger,
        'useAutoPhotoCorrection': useAutoPhotoCorrection,
        'photoBgColor': photoBgColor,
      };

  factory CardDesign.fromJson(Map<String, dynamic> m) => CardDesign(
        category: m['category'] ?? 'School',
        orgName: m['orgName'] ?? 'ST. XAVIER PUBLIC SCHOOL',
        tagline: m['tagline'] ?? 'Affiliated to CBSE, New Delhi',
        orgAddress: m['orgAddress'] ?? 'Jabalpur (M.P.) - 482001',
        emergencyPhone: m['emergencyPhone'] ?? '+91 87701 79858',
        sessionText: m['sessionText'] ?? 'Session: 2026-2027',
        backRules: m['backRules'] ?? '1. Wear card daily.\n2. Return if found.',
        templateIndex: (m['templateIndex'] ?? 0).clamp(0, 99),
        isHorizontal: m['isHorizontal'] ?? false,
        primaryColor: m['primaryColor'] ?? 0xFF1E3A8A,
        accentColor: m['accentColor'] ?? 0xFFF59E0B,
        orgTextColor: m['orgTextColor'] ?? 0xFFFFFFFF,
        detailsTextColor: m['detailsTextColor'] ?? 0xFF0F172A,
        orgFontSize: (m['orgFontSize'] ?? 10.5).toDouble(),
        taglineFontSize: (m['taglineFontSize'] ?? 6.2).toDouble(),
        detailsFontSize: (m['detailsFontSize'] ?? 7.5).toDouble(),
        detailsYOffset: (m['detailsYOffset'] ?? 3.0).toDouble(),
        showQr: m['showQr'] ?? true,
        photoShape: m['photoShape'] ?? 'rounded',
        logoPath: m['logoPath'],
        signPath: m['signPath'],
        corelDrawOverlayPath: m['corelDrawOverlayPath'],
        applyOverlay: m['applyOverlay'] ?? false,
        useSignTransparent: m['useSignTransparent'] ?? true,
        usePhotoBackgroundChanger: m['usePhotoBackgroundChanger'] ?? false,
        useAutoPhotoCorrection: m['useAutoPhotoCorrection'] ?? true,
        photoBgColor: m['photoBgColor'] ?? 0xFFFFFFFF,
      );
}

// ======================= IMAGE, AUTO-CORRECT & BG UTILITIES =======================

class ImageFxEngine {
  static Future<String> processAndSaveStudentPhoto({
    required String inputPath,
    required String studentId,
    required bool autoCorrect,
    required bool removeBg,
    required int targetBgHexColor,
  }) async {
    final dir = await getApplicationDocumentsDirectory();
    final safeId = studentId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final outPath =
        '${dir.path}/photo_${safeId}_${DateTime.now().millisecondsSinceEpoch}.jpg';

    try {
      final rawBytes = await File(inputPath).readAsBytes();
      if (!autoCorrect && !removeBg) {
        await File(outPath).writeAsBytes(rawBytes);
        return outPath;
      }
      final processed = await compute(_photoAutoCorrectWorker, {
        'bytes': rawBytes,
        'autoCorrect': autoCorrect,
        'removeBg': removeBg,
        'bgHex': targetBgHexColor,
      });
      await File(outPath).writeAsBytes(processed);
      return outPath;
    } catch (_) {
      final copied = await File(inputPath).copy(outPath);
      return copied.path;
    }
  }

  static Future<String> processSignatureTransparent(String inputPath) async {
    try {
      final file = File(inputPath);
      final bytes = await file.readAsBytes();
      final image = img_lib.decodeImage(bytes);
      if (image == null) return inputPath;

      final outImage = img_lib.Image(
        width: image.width,
        height: image.height,
        numChannels: 4,
      );

      for (int y = 0; y < image.height; y++) {
        for (int x = 0; x < image.width; x++) {
          final pixel = image.getPixel(x, y);
          final r = pixel.r.toInt();
          final g = pixel.g.toInt();
          final b = pixel.b.toInt();

          if (r > 200 && g > 200 && b > 200) {
            outImage.setPixel(x, y, img_lib.ColorRgba8(r, g, b, 0));
          } else {
            outImage.setPixel(x, y, img_lib.ColorRgba8(r, g, b, 255));
          }
        }
      }

      final dir = await getApplicationDocumentsDirectory();
      final outPath =
          '${dir.path}/sig_transparent_${DateTime.now().millisecondsSinceEpoch}.png';
      final outBytes = img_lib.encodePng(outImage);
      await File(outPath).writeAsBytes(outBytes);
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

      for (int y = 0; y < image.height; y += 4) {
        for (int x = 0; x < image.width; x += 4) {
          final pixel = image.getPixel(x, y);
          final r = pixel.r.toInt();
          final g = pixel.g.toInt();
          final b = pixel.b.toInt();
          // Skip near-white pixels for accurate brand extraction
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
      final accent =
          0xFF000000 | ((255 - avgR) << 16) | ((255 - avgG) << 8) | (255 - avgB);

      return BrandPalette(primary, accent);
    } catch (_) {
      return const BrandPalette(0xFF1E3A8A, 0xFFF59E0B);
    }
  }
}

// ======================= PDF & HD RENDER ENGINE =======================

class PdfEngine {
  static pw.MemoryImage? _loadImg(String? path) {
    if (path == null || path.isEmpty) return null;
    try {
      final f = File(path);
      if (f.existsSync()) {
        return pw.MemoryImage(f.readAsBytesSync());
      }
    } catch (_) {}
    return null;
  }

  static pw.Widget buildPdfCard(Student s, CardDesign d, {bool isBack = false}) {
    final tpl = TemplateCatalog.getTemplate(d.templateIndex, d.isHorizontal);
    final primary = PdfColor.fromInt(d.primaryColor);
    final accent = PdfColor.fromInt(d.accentColor);
    final orgTxt = PdfColor.fromInt(d.orgTextColor);
    final detTxt = PdfColor.fromInt(d.detailsTextColor);
    final bgTint = PdfColor.fromInt(tpl.bgTint.value);
    final w = (d.isHorizontal ? 86.0 : 54.0) * PdfPageFormat.mm;
    final h = (d.isHorizontal ? 54.0 : 86.0) * PdfPageFormat.mm;

    if (isBack) {
      return pw.Container(
        width: w,
        height: h,
        decoration: pw.BoxDecoration(
          color: PdfColors.white,
          border: pw.Border.all(color: PdfColors.grey300, width: 0.4),
        ),
        child: pw.Column(
          children: [
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.symmetric(vertical: 6, horizontal: 8),
              color: primary,
              child: pw.Text(
                'RULES & INSTRUCTIONS',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(
                    color: orgTxt, fontSize: 8.5, fontWeight: pw.FontWeight.bold),
              ),
            ),
            pw.Container(height: 2.5, color: accent),
            pw.Expanded(
              child: pw.Padding(
                padding: const pw.EdgeInsets.all(8),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(d.backRules,
                        style: pw.TextStyle(
                            fontSize: 6.8, color: detlor) async {
    try {
      final file = File(inputPath);
      final bytes = await file.readAsBytes();
      final image = img_lib.decodeImage(bytes);
      if (image == null) return inputPath;

      final bgCol = img_lib.ColorRgb8(
        (targetBgHexColor >> 16) & 0xFF,
        (targetBgHexColor >> 8) & 0xFF,
        targetBgHexColor & 0xFF,
      );

      for (int y = 0; y < image.height; y++) {
        for (int x = 0; x < image.width; x++) {
          final pixel = image.getPixel(x, y);
          final r = pixel.r.toInt();
          final g = pixel.g.toInt();
          final b = pixel.b.toInt();

          if ((r > 190 && g > 190 && b > 190) ||
              (r > 240 && g > 210) ||
              (r < 110 && g > 170 && b < 110)) {
            image.setPixel(x, y, bgCol);
          }
        }
      }

      final tempDir = await getTemporaryDirectory();
      final outPath =
          '${tempDir.path}/bg_removed_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final outBytes = img_lib.encodeJpg(image, quality: 90);
      await File(outPath).writeAsBytes(outBytes);
      return outPath;
    } catch (_) {
      return inputPath;
    }
  }

  static Future<String> processSignatureTransparent(String inputPath) async {
    try {
      final file = File(inputPath);
      final bytes = await file.readAsBytes();
      final image = img_lib.decodeImage(bytes);
      if (image == null) return inputPath;

      final outImage = img_lib.Image(
        width: image.width,
        height: image.height,
        numChannels: 4,
      );

      for (int y = 0; y < image.height; y++) {
        for (int x = 0; x < image.width; x++) {
          final pixel = image.getPixel(x, y);
          final r = pixel.r.toInt();
          final g = pixel.g.toInt();
          final b = pixel.b.toInt();

          if (r > 200 && g > 200 && b > 200) {
            outImage.setPixel(x, y, img_lib.ColorRgba8(r, g, b, 0));
          } else {
            outImage.setPixel(x, y, img_lib.ColorRgba8(r, g, b, 255));
          }
        }
      }

      final tempDir = await getTemporaryDirectory();
      final outPath =
          '${tempDir.path}/sig_transparent_${DateTime.now().millisecondsSinceEpoch}.png';
      final outBytes = img_lib.encodePng(outImage);
      await File(outPath).writeAsBytes(outBytes);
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

      for (int y = 0; y < image.height; y += 4) {
        for (int x = 0; x < image.width; x += 4) {
          final pixel = image.getPixel(x, y);
          rSum += pixel.r.toInt();
          gSum += pixel.g.toInt();
          bSum += pixel.b.toInt();
          count++;
        }
      }

      if (count == 0) return const BrandPalette(0xFF1E3A8A, 0xFFF59E0B);

      final avgR = (rSum / count).round();
      final avgG = (gSum / count).round();
      final avgB = (bSum / count).round();

      final primary = 0xFF000000 | (avgR << 16) | (avgG << 8) | avgB;
      final accent =
          0xFF000000 | ((255 - avgR) << 16) | ((255 - avgG) << 8) | (255 - avgB);

      return BrandPalette(primary, accent);
    } catch (_) {
      return const BrandPalette(0xFF1E3A8A, 0xFFF59E0B);
    }
  }
}

// ======================= PDF & HD RENDER ENGINE =======================

class PdfEngine {
  static pw.MemoryImage? _loadImg(String? path) {
    if (path == null || path.isEmpty) return null;
    try {
      final f = File(path);
      if (f.existsSync()) {
        return pw.MemoryImage(f.readAsBytesSync());
      }
    } catch (_) {}
    return null;
  }

  static pw.Widget buildPdfCard(Student s, CardDesign d, {bool isBack = false}) {
    final primary = PdfColor.fromInt(d.primaryColor);
    final accent = PdfColor.fromInt(d.accentColor);
    final orgTxt = PdfColor.fromInt(d.orgTextColor);
    final detTxt = PdfColor.fromInt(d.detailsTextColor);
    final w = (d.isHorizontal ? 86.0 : 54.0) * PdfPageFormat.mm;
    final h = (d.isHorizontal ? 54.0 : 86.0) * PdfPageFormat.mm;

    if (isBack) {
      return pw.Container(
        width: w,
        height: h,
        decoration: pw.BoxDecoration(
          color: PdfColors.white,
          border: pw.Border.all(color: PdfColors.grey300, width: 0.4),
        ),
        child: pw.Column(
          children: [
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.symmetric(vertical: 6, horizontal: 8),
              color: primary,
              child: pw.Text(
                'RULES & INSTRUCTIONS',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(
                    color: orgTxt, fontSize: 8.5, fontWeight: pw.FontWeight.bold),
              ),
            ),
            pw.Container(height: 2.5, color: accent),
            pw.Expanded(
              child: pw.Padding(
                padding: const pw.EdgeInsets.all(8),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(d.backRules,
                        style: pw.TextStyle(
                            fontSize: 6.8, color: detTxt, lineSpacing: 2.5)),
                    pw.SizedBox(height: 8),
                    pw.Container(
                      width: double.infinity,
                      padding: const pw.EdgeInsets.all(5),
                      decoration: pw.BoxDecoration(
                        color: PdfColors.red50,
                        border: pw.Border.all(color: PdfColors.red300, width: 0.6),
                        borderRadius: pw.BorderRadius.circular(3),
                      ),
                      child: pw.Text(
                        'Emergency Contact: ${d.emergencyPhone}',
                        textAlign: pw.TextAlign.center,
                        style: pw.TextStyle(
                            fontSize: 7,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColors.red900),
                      ),
                    ),
                    pw.Spacer(),
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text(d.sessionText,
                            style: pw.TextStyle(
                                fontSize: 6.5,
                                fontWeight: pw.FontWeight.bold,
                                color: detTxt)),
                        pw.Text('Principal / Authority',
                            style: pw.TextStyle(
                                fontSize: 6.5, color: PdfColors.grey700)),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 6),
              color: primary,
              child: pw.Text(
                d.orgAddress,
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(color: orgTxt, fontSize: 5.8),
              ),
            ),
          ],
        ),
      );
    }

    final logoImg = _loadImg(d.logoPath);
    final photoImg = _loadImg(s.photoPath);
    final signImg = _loadImg(d.signPath);
    final tpl = kTemplates[d.templateIndex % kTemplates.length];
    final overlayImg = d.applyOverlay ? _loadImg(d.corelDrawOverlayPath) : null;

    pw.Widget photoBox(double pwW, double pwH) {
      final radius = d.photoShape == 'circle'
          ? pwW / 2
          : (d.photoShape == 'rounded' ? 5.0 : 0.0);
      return pw.Container(
        width: pwW,
        height: pwH,
        decoration: pw.BoxDecoration(
          color: PdfColors.grey200,
          border: pw.Border.all(color: accent, width: 1.5),
          borderRadius: pw.BorderRadius.circular(radius),
        ),
        child: photoImg != null
            ? pw.ClipRRect(
                horizontalRadius: radius,
                verticalRadius: radius,
                child: pw.Image(photoImg, fit: pw.BoxFit.cover),
              )
            : pw.Center(
                child: pw.Text('PHOTO',
                    style: pw.TextStyle(fontSize: 6, color: PdfColors.grey600)),
              ),
      );
    }

    pw.Widget infoRow(String label, String val) {
      if (val.trim().isEmpty) return pw.SizedBox();
      return pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 1.5),
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.SizedBox(
              width: d.isHorizontal ? 42 : 38,
              child: pw.Text(
                label,
                style: pw.TextStyle(
                    fontSize: d.detailsFontSize - 0.7,
                    fontWeight: pw.FontWeight.bold,
                    color: primary),
              ),
            ),
            pw.Text(': ',
                style: pw.TextStyle(
                    fontSize: d.detailsFontSize - 0.7, color: detTxt)),
            pw.Expanded(
              child: pw.Text(
                val,
                maxLines: 2,
                style: pw.TextStyle(
                    fontSize: d.detailsFontSize - 0.7, color: detTxt),
              ),
            ),
          ],
        ),
      );
    }

    return pw.Container(
      width: w,
      height: h,
      decoration: pw.BoxDecoration(
        color: PdfColors.white,
        border: pw.Border.all(
            color: tpl.style == 'framed' ? primary : PdfColors.grey300,
            width: tpl.style == 'framed' ? 2.0 : 0.4),
      ),
      child: pw.Stack(
        children: [
          if (overlayImg != null)
            pw.Positioned.fill(
              child: pw.Image(overlayImg, fit: pw.BoxFit.fill),
            ),
          pw.Column(
            children: [
              if (overlayImg == null) ...[
                pw.Container(
                  width: double.infinity,
                  padding:
                      const pw.EdgeInsets.symmetric(vertical: 5, horizontal: 6),
                  color: primary,
                  child: pw.Row(
                    children: [
                      if (logoImg != null)
                        pw.Container(
                          width: 22,
                          height: 22,
                          margin: const pw.EdgeInsets.only(right: 5),
                          child: pw.Image(logoImg, fit: pw.BoxFit.contain),
                        ),
                      pw.Expanded(
                        child: pw.Column(
                          crossAxisAlignment: logoImg != null
                              ? pw.CrossAxisAlignment.start
                              : pw.CrossAxisAlignment.center,
                          children: [
                            pw.Text(
                              d.orgName,
                              textAlign: logoImg != null
                                  ? pw.TextAlign.left
                                  : pw.TextAlign.center,
                              maxLines: 2,
                              style: pw.TextStyle(
                                  color: orgTxt,
                                  fontSize: d.orgFontSize,
                                  fontWeight: pw.FontWeight.bold),
                            ),
                            if (d.tagline.isNotEmpty)
                              pw.Text(
                                d.tagline,
                                textAlign: logoImg != null
                                    ? pw.TextAlign.left
                                    : pw.TextAlign.center,
                                maxLines: 1,
                                style: pw.TextStyle(
                                    color: orgTxt, fontSize: d.taglineFontSize),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                pw.Container(height: 3, color: accent),
              ],
              pw.Expanded(
                child: pw.Padding(
                  padding: pw.EdgeInsets.fromLTRB(
                      7, 4 + d.detailsYOffset * 0.5, 7, 3),
                  child: d.isHorizontal
                      ? pw.Row(
                          crossAxisAlignment: pw.CrossAxisAlignment.start,
                          children: [
                            pw.Column(
                              children: [
                                photoBox(48, 60),
                                pw.SizedBox(height: 3),
                                pw.Text('ID: ${s.rollNo}',
                                    style: pw.TextStyle(
                                        fontSize: 6.5,
                                        fontWeight: pw.FontWeight.bold,
                                        color: primary)),
                              ],
                            ),
                            pw.SizedBox(width: 8),
                            pw.Expanded(
                              child: pw.Column(
                                crossAxisAlignment: pw.CrossAxisAlignment.start,
                                children: [
                                  pw.Text(s.name.toUpperCase(),
                                      style: pw.TextStyle(
                                          fontSize: d.detailsFontSize + 1.5,
                                          fontWeight: pw.FontWeight.bold,
                                          color: primary)),
                                  pw.Container(
                                    margin: const pw.EdgeInsets.only(
                                        top: 1, bottom: 3),
                                    padding: const pw.EdgeInsets.symmetric(
                                        horizontal: 5, vertical: 1),
                                    decoration: pw.BoxDecoration(
                                        color: accent,
                                        borderRadius:
                                            pw.BorderRadius.circular(2)),
                                    child: pw.Text(s.className,
                                        style: pw.TextStyle(
                                            fontSize: 6.5,
                                            fontWeight: pw.FontWeight.bold,
                                            color: PdfColors.white)),
                                  ),
                                  infoRow('Father', s.fatherName),
                                  infoRow('DOB', s.dob),
                                  infoRow('Mobile', s.mobile),
                                  infoRow('Blood', s.bloodGroup),
                                  infoRow('Address', s.address),
                                  infoRow('PIN Code', s.pinCode),
                                ],
                              ),
                            ),
                            if (d.showQr)
                              pw.BarcodeWidget(
                                barcode: pw.Barcode.qrCode(),
                                data:
                                    '${d.orgName}|${s.rollNo}|${s.name}|${s.mobile}',
                                width: 28,
                                height: 28,
                              ),
                          ],
                        )
                      : pw.Column(
                          children: [
                            photoBox(52, 64),
                            pw.SizedBox(height: 4),
                            pw.Text(
                              s.name.toUpperCase(),
                              textAlign: pw.TextAlign.center,
                              style: pw.TextStyle(
                                  fontSize: d.detailsFontSize + 1.5,
                                  fontWeight: pw.FontWeight.bold,
                                  color: primary),
                            ),
                            pw.Container(
                              margin: const pw.EdgeInsets.only(top: 2, bottom: 4),
                              padding: const pw.EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 1.5),
                              decoration: pw.BoxDecoration(
                                  color: accent,
                                  borderRadius: pw.BorderRadius.circular(8)),
                              child: pw.Text(
                                '${s.className}  |  Roll: ${s.rollNo}',
                                style: pw.TextStyle(
                                    fontSize: 6.5,
                                    fontWeight: pw.FontWeight.bold,
                                    color: PdfColors.white),
                              ),
                            ),
                            infoRow('Father', s.fatherName),
                            infoRow('DOB', s.dob),
                            infoRow('Mobile', s.mobile),
                            infoRow('Blood Grp', s.bloodGroup),
                            infoRow('Address', s.address),
                            infoRow('PIN Code', s.pinCode),
                            pw.Spacer(),
                            pw.Row(
                              mainAxisAlignment:
                                  pw.MainAxisAlignment.spaceBetween,
                              crossAxisAlignment: pw.CrossAxisAlignment.end,
                              children: [
                                if (d.showQr)
                                  pw.BarcodeWidget(
                                    barcode: pw.Barcode.qrCode(),
                                    data:
                                        '${d.orgName}|${s.rollNo}|${s.name}|${s.mobile}',
                                    width: 24,
                                    height: 24,
                                  )
                                else
                                  pw.SizedBox(width: 24),
                                pw.Column(
                                  children: [
                                    if (signImg != null)
                                      pw.Image(signImg, width: 32, height: 12),
                                    pw.Text('Principal Sign',
                                        style: pw.TextStyle(
                                            fontSize: 5.5,
                                            color: PdfColors.grey700)),
                                  ],
                                ),
                              ],
                            ),
                          ],
                        ),
                ),
              ),
              if (overlayImg == null)
                pw.Container(
                  width: double.infinity,
                  padding:
                      const pw.EdgeInsets.symmetric(vertical: 3, horizontal: 4),
                  color: primary,
                  child: pw.Text(
                    '${d.orgAddress}  •  Ph: ${d.emergencyPhone}',
                    textAlign: pw.TextAlign.center,
                    maxLines: 1,
                    style: pw.TextStyle(color: orgTxt, fontSize: 5.2),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  static Future<Uint8List> generateSinglePdf(Student s, CardDesign d,
      {bool isBack = false}) async {
    final pdf = pw.Document();
    final format = d.isHorizontal
        ? const PdfPageFormat(86 * PdfPageFormat.mm, 54 * PdfPageFormat.mm)
        : const PdfPageFormat(54 * PdfPageFormat.mm, 86 * PdfPageFormat.mm);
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
  }) async {
    final pdf = pw.Document();
    final is10Up = perPage == 10;
    final cols = is10Up ? 2 : 3;
    final rows = is10Up ? 5 : 3;
    final pageCount = (students.length / perPage).ceil().clamp(1, 999);

    for (int p = 0; p < pageCount; p++) {
      final chunk = students.skip(p * perPage).take(perPage).toList();

      pdf.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(8 * PdfPageFormat.mm),
          build: (_) => _buildGridSheet(chunk, d, cols, rows,
              isBack: false, rotateFor10Up: is10Up && !d.isHorizontal),
        ),
      );

      if (includeBack) {
        pdf.addPage(
          pw.Page(
            pageFormat: PdfPageFormat.a4,
            margin: const pw.EdgeInsets.all(8 * PdfPageFormat.mm),
            build: (_) => _buildGridSheet(chunk, d, cols, rows,
                isBack: true, rotateFor10Up: is10Up && !d.isHorizontal),
          ),
        );
      }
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
  }) {
    return pw.Column(
      mainAxisAlignment: pw.MainAxisAlignment.spaceEvenly,
      children: List.generate(rows, (r) {
        return pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceEvenly,
          children: List.generate(cols, (c) {
            final idx = r * cols + (isBack ? (cols - 1 - c) : c);
            if (idx >= chunk.length) {
              return pw.SizedBox(
                  width: 54 * PdfPageFormat.mm, height: 54 * PdfPageFormat.mm);
            }
            pw.Widget card = buildPdfCard(chunk[idx], d, isBack: isBack);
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

// ======================= MAIN SHELL =======================

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _tab = 0;
  bool _showBack = false;
  int _selectedIdx = 0;
  bool _autoAdvanceShoot = true;
  bool _missingPhotoOnly = false;
  bool _busy = false;
  String _busyText = '';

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

  Future<void> _checkForUpdate({bool manual = false}) async {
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
      for (final a in assets) {
        if (a['name'].toString().endsWith('.apk')) {
          apkUrl = a['browser_download_url']?.toString();
          break;
        }
      }

      if (latestTag.isNotEmpty &&
          latestTag != kCurrentBuildTag &&
          apkUrl != null &&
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
              'Krishna ID Card Maker ka naya update ($latestTag) aa gaya hai.\n\nUpdate Now dabate hi naya version download hokar seedha install ho jayega (aapka student data safe rahega).',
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
                  _downloadAndInstallApk(apkUrl!, latestTag);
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
        final apkFile = File('${dir.path}/krishna_update_$tag.apk');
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
      setState(() => _design = CardDesign.fromJson(jsonDecode(dStr)));
    }
    if (sStr != null) {
      final list =
          (jsonDecode(sStr) as List).map((e) => Student.fromJson(e)).toList();
      if (list.isNotEmpty) {
        setState(() => _students = list);
      }
    }
  }

  Future<void> _saveData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('krishna_design_v2', jsonEncode(_design.toJson()));
    await prefs.setString('krishna_students_v2',
        jsonEncode(_students.map((e) => e.toJson()).toList()));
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
        SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  Future<void> _saveBytesWithFolderPopup(
      Uint8List bytes, String fileName, String title) async {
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
                'File: $fileName (${(bytes.length / 1024).toStringAsFixed(1)} KB)',
                style: const TextStyle(color: Colors.white70, fontSize: 12)),
            const SizedBox(height: 16),
            FilledButton.icon(
              icon: const Icon(Icons.folder_open),
              label: const Text('Select Folder & Save (Phone Storage)'),
              onPressed: () async {
                Navigator.pop(ctx);
                try {
                  String? dirPath = await FilePicker.platform
                      .getDirectoryPath(dialogTitle: 'Select Save Folder');
                  if (dirPath != null) {
                    final file = File('$dirPath/$fileName');
                    await file.writeAsBytes(bytes);
                    _toast('Saved in: $dirPath/$fileName');
                    return;
                  }
                } catch (_) {}
                final fallbackDir = await getApplicationDocumentsDirectory();
                final file = File('${fallbackDir.path}/$fileName');
                await file.writeAsBytes(bytes);
                await Share.shareXFiles([XFile(file.path)],
                    text: 'Saved from Krishna ID Card Maker');
              },
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              icon: const Icon(Icons.share),
              label: const Text('Share / Send on WhatsApp'),
              onPressed: () async {
                Navigator.pop(ctx);
                final dir = await getTemporaryDirectory();
                final file = File('${dir.path}/$fileName');
                await file.writeAsBytes(bytes);
                await Share.shareXFiles([XFile(file.path)],
                    text: 'Krishna ID Card Maker Pro');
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

  Future<void> _saveA4PdfToFolder(
      {int perPage = 10, bool includeBack = false}) async {
    setState(() {
      _busy = true;
      _busyText = 'Creating High-DPI A4 PDF...';
    });
    try {
      final pdfBytes = await PdfEngine.generateA4ProofPdf(_students, _design,
          perPage: perPage, includeBack: includeBack);
      setState(() => _busy = false);
      await _saveBytesWithFolderPopup(
          pdfBytes, 'Krishna_A4_Proof_${perPage}Up.pdf', 'Save A4 Proof PDF');
    } catch (e) {
      setState(() => _busy = false);
      _toast('Error: $e');
    }
  }

  Future<void> _exportBulkHdZip() async {
    setState(() {
      _busy = true;
      _busyText = 'Rendering 300 DPI HD Cards ZIP...';
    });
    try {
      final archive = Archive();
      for (int i = 0; i < _students.length; i++) {
        final s = _students[i];
        setState(() =>
            _busyText = 'Rendering HD Card ${i + 1}/${_students.length}...');
        final pdfBytes =
            await PdfEngine.generateSinglePdf(s, _design, isBack: false);
        await for (final page in Printing.raster(pdfBytes, dpi: 300)) {
          final png = await page.toPng();
          final safeName =
              '${s.rollNo}_${s.name.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}.png';
          archive.addFile(ArchiveFile(safeName, png.length, png));
          break;
        }
      }
      final zipBytes = ZipEncoder().encode(archive);
      setState(() => _busy = false);
      if (zipBytes != null) {
        await _saveBytesWithFolderPopup(
            Uint8List.fromList(zipBytes),
            'Krishna_HD_ID_Cards_300DPI.zip',
            'Save Bulk 300 DPI HD Cards ZIP');
      }
    } catch (e) {
      setState(() => _busy = false);
      _toast('ZIP Error: $e');
    }
  }

  Future<void> _captureStudentPhoto(ImageSource source) async {
    final XFile? file = await _picker.pickImage(
        source: source, imageQuality: 95, maxWidth: 1200);
    if (file == null) return;

    String finalPath = file.path;

    if (_design.usePhotoBackgroundChanger) {
      setState(() {
        _busy = true;
        _busyText = 'Removing Photo Background...';
      });
      finalPath = await ImageFxEngine.processAutomaticBackgroundRemoval(
          file.path, _design.photoBgColor);
      setState(() => _busy = false);
    }

    final dir = await getApplicationDocumentsDirectory();
    final saved = await File(finalPath).copy(
        '${dir.path}/photo_${_currentStudent.id}_${DateTime.now().millisecondsSinceEpoch}.jpg');
    setState(() {
      _currentStudent.photoPath = saved.path;
      if (_tab == 1 && _autoAdvanceShoot && _selectedIdx < _students.length - 1) {
        _selectedIdx++;
      }
    });
    _saveData();
    _toast('Photo Saved!');
  }

  Future<void> _bulkAutoMatchPhotos() async {
    final res = await FilePicker.platform
        .pickFiles(type: FileType.image, allowMultiple: true);
    if (res == null) return;
    int matched = 0;
    for (final f in res.files) {
      if (f.path == null) continue;
      final base = f.name.split('.').first.toLowerCase().trim();
      for (final s in _students) {
        if (s.rollNo.toLowerCase().trim() == base ||
            s.name.toLowerCase().trim() == base) {
          s.photoPath = f.path;
          matched++;
          break;
        }
      }
    }
    setState(() {});
    _saveData();
    _toast('$matched Student Photos Auto-Matched!');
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

  Future<void> _importExcel() async {
    final res = await FilePicker.platform
        .pickFiles(type: FileType.custom, allowedExtensions: ['xlsx']);
    if (res == null || res.files.single.path == null) return;
    try {
      final bytes = File(res.files.single.path!).readAsBytesSync();
      final excel = xl.Excel.decodeBytes(bytes);
      final sheet = excel.tables.values.first;
      final imported = <Student>[];
      for (int i = 1; i < sheet.rows.length; i++) {
        final r = sheet.rows[i];
        String val(int idx) =>
            idx < r.length ? (r[idx]?.value?.toString().trim() ?? '') : '';
        if (val(1).isEmpty) continue;
        imported.add(Student(
          id: '${DateTime.now().millisecondsSinceEpoch}_$i',
          rollNo: val(0),
          name: val(1),
          className: val(2),
          fatherName: val(3),
          dob: val(4),
          mobile: val(5),
          bloodGroup: val(6),
          address: val(7),
          pinCode: val(8),
        ));
      }
      if (imported.isNotEmpty) {
        setState(() {
          _students = imported;
          _selectedIdx = 0;
        });
        _saveData();
        _toast('${imported.length} Students Imported from Excel!');
      }
    } catch (e) {
      _toast('Excel Error: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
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
                      Text('Krishna ID Studio PRO v2.0',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 14, fontWeight: FontWeight.bold)),
                      Text('SHREE KRISHNA GRAPHICS',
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
              IconButton(
                tooltip: 'Check App Update',
                icon: const Icon(Icons.system_update_alt, color: Colors.amber),
                onPressed: () => _checkForUpdate(manual: true),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF16A34A),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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
          body: IndexedStack(
            index: _tab,
            children: [
              _buildStudioTab(),
              _buildShootTab(),
              _buildDataTab(),
              _buildExportTab(),
            ],
          ),
          bottomNavigationBar: NavigationBar(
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
        if (_busy)
          Container(
            color: Colors.black87,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(color: Colors.amber),
                  const SizedBox(height: 14),
                  Text(_busyText,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          decoration: TextDecoration.none,
                          fontWeight: FontWeight.bold)),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildStudioTab() {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            ChoiceChip(
              label: const Text('FRONT VIEW'),
              selected: !_showBack,
              onSelected: (_) => setState(() => _showBack = false),
            ),
            const SizedBox(width: 8),
            ChoiceChip(
              label: const Text('BACK VIEW'),
              selected: _showBack,
              onSelected: (_) => setState(() => _showBack = true),
            ),
            const Spacer(),
            OutlinedButton.icon(
              icon: const Icon(Icons.screen_rotation, size: 16),
              label: Text(_design.isHorizontal ? 'Horizontal' : 'Vertical',
                  style: const TextStyle(fontSize: 12)),
              onPressed: () {
                setState(() => _design.isHorizontal = !_design.isHorizontal);
                _saveData();
              },
            ),
          ],
        ),
        const SizedBox(height: 10),
        Center(
          child: GestureDetector(
            onTap: () => showDialog(
              context: context,
              builder: (_) => Dialog(
                backgroundColor: Colors.transparent,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildLiveCardWidget(scale: 1.35),
                    const SizedBox(height: 12),
                    FilledButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Close Zoom Preview')),
                  ],
                ),
              ),
            ),
            child: _buildLiveCardWidget(scale: 1.05),
          ),
        ),
        const SizedBox(height: 6),
        Center(
          child: Text('Preview: ${_currentStudent.name} (Tap card to Zoom)',
              style: const TextStyle(fontSize: 11, color: Colors.white60)),
        ),
        const SizedBox(height: 14),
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
                'Upload school logo in Section 3 and tap below to auto-extract matching colors.',
                style: TextStyle(fontSize: 11, color: Colors.white70),
              ),
              const SizedBox(height: 10),
              ElevatedButton.icon(
                icon: const Icon(Icons.colorize_outlined),
                label: const Text('Extract AI Palette From Uploaded Logo'),
                onPressed: () async {
                  if (_design.logoPath == null) {
                    _toast('Upload your logo first in Section 3!');
                    return;
                  }
                  setState(() {
                    _busy = true;
                    _busyText = 'Evaluating branding tones...';
                  });
                  final palette = await ImageFxEngine.extractBrandingAIColors(
                      _design.logoPath!);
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
          initiallyExpanded: true,
          title: const Text('1. Template Library (25 Presets)',
              style: TextStyle(fontWeight: FontWeight.bold)),
          children: [
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                childAspectRatio: 3.2,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
              ),
              itemCount: kTemplates.length,
              itemBuilder: (_, i) {
                final t = kTemplates[i];
                final active = _design.templateIndex == i;
                return InkWell(
                  onTap: () {
                    setState(() {
                      _design.templateIndex = i;
                      _design.primaryColor = t.primary.value;
                      _design.accentColor = t.accent.value;
                    });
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
                            child: Text('${i + 1}. ${t.name}',
                                style: const TextStyle(
                                    fontSize: 11, fontWeight: FontWeight.w600),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis)),
                      ],
                    ),
                  ),
                );
              },
            ),
            const SizedBox(height: 10),
          ],
        ),
        ExpansionTile(
          title: const Text('2. CorelDRAW Template Overlay',
              style: TextStyle(fontWeight: FontWeight.bold)),
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Text(
                'Import blank PNG/JPG designs exported from CorelDRAW to use as card background.',
                style: TextStyle(fontSize: 11, color: Colors.white70),
              ),
            ),
            CheckboxListTile(
              title: const Text('Enable CorelDRAW Overlay'),
              value: _design.applyOverlay,
              onChanged: (v) {
                setState(() => _design.applyOverlay = v ?? false);
                _saveData();
              },
            ),
            ListTile(
              title: const Text('Load CorelDRAW PNG / JPG'),
              subtitle: Text(_design.corelDrawOverlayPath != null
                  ? 'CorelDRAW Backdrop Loaded'
                  : 'No Template Set'),
              trailing: const Icon(Icons.file_upload),
              onTap: () async {
                final res =
                    await FilePicker.platform.pickFiles(type: FileType.image);
                if (res != null && res.files.single.path != null) {
                  setState(() {
                    _design.corelDrawOverlayPath = res.files.single.path;
                    _design.applyOverlay = true;
                  });
                  _saveData();
                  _toast('CorelDRAW Template Imported!');
                }
              },
            ),
            const SizedBox(height: 10),
          ],
        ),
        ExpansionTile(
          title: const Text('3. School / Org Info, Logo & Sign',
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
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.image),
                    label: const Text('Upload Logo'),
                    onPressed: () async {
                      final f =
                          await _picker.pickImage(source: ImageSource.gallery);
                      if (f != null) {
                        setState(() => _design.logoPath = f.path);
                        _saveData();
                        _toast('Logo Uploaded!');
                      }
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.draw),
                    label: const Text('Principal Sign'),
                    onPressed: () async {
                      final f =
                          await _picker.pickImage(source: ImageSource.gallery);
                      if (f == null) return;
                      String finalPath = f.path;

                      if (_design.useSignTransparent) {
                        setState(() {
                          _busy = true;
                          _busyText = 'Cleaning Signature Background...';
                        });
                        finalPath =
                            await ImageFxEngine.processSignatureTransparent(
                                f.path);
                        setState(() => _busy = false);
                      }

                      setState(() => _design.signPath = finalPath);
                      _saveData();
                      _toast('Signature Applied!');
                    },
                  ),
                ),
              ],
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
          title: const Text('4. Slider Positions & Fonts',
              style: TextStyle(fontWeight: FontWeight.bold)),
          children: [
            _sliderRow('School Name Font Size', _design.orgFontSize, 7, 16,
                (v) => _design.orgFontSize = v),
            _sliderRow('Tagline Font Size', _design.taglineFontSize, 5, 11,
                (v) => _design.taglineFontSize = v),
            _sliderRow('Student Info Font Size', _design.detailsFontSize, 5.5,
                11, (v) => _design.detailsFontSize = v),
            _sliderRow('Vertical Position (Push Down)', _design.detailsYOffset,
                0, 20, (v) => _design.detailsYOffset = v),
            const SizedBox(height: 6),
            _colorPickerRow('Header Color', _design.primaryColor,
                (c) => _design.primaryColor = c),
            _colorPickerRow('Accent Color', _design.accentColor,
                (c) => _design.accentColor = c),
            _colorPickerRow('Details Text Color', _design.detailsTextColor,
                (c) => _design.detailsTextColor = c),
            SwitchListTile(
              title: const Text('Auto QR Code on Card'),
              value: _design.showQr,
              onChanged: (v) {
                setState(() => _design.showQr = v);
                _saveData();
              },
            ),
          ],
        ),
        ExpansionTile(
          title: const Text('5. Back-Side Rules & Session',
              style: TextStyle(fontWeight: FontWeight.bold)),
          children: [
            _textInput('Session Text', _design.sessionText,
                (v) => _design.sessionText = v),
            _textInput('Back-Side Instructions', _design.backRules,
                (v) => _design.backRules = v,
                maxLines: 4),
          ],
        ),
        const SizedBox(height: 30),
      ],
    );
  }

  Widget _buildShootTab() {
    final s = _currentStudent;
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
              CircleAvatar(
                radius: 56,
                backgroundColor: Colors.white12,
                backgroundImage:
                    (s.photoPath != null && File(s.photoPath!).existsSync())
                        ? FileImage(File(s.photoPath!))
                        : null,
                child:
                    (s.photoPath == null || !File(s.photoPath!).existsSync())
                        ? const Icon(Icons.person, size: 48)
                        : null,
              ),
              const SizedBox(height: 10),
              Text(s.name,
                  style: const TextStyle(
                      fontSize: 20, fontWeight: FontWeight.bold)),
              Text('${s.className}  •  Roll No: ${s.rollNo}',
                  style: const TextStyle(color: Colors.white70)),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                    color: Colors.blue.withOpacity(0.15),
                    borderRadius: BorderRadius.circular(10)),
                child: Column(
                  children: [
                    SwitchListTile(
                      title: const Text('Auto Remove Photo Background',
                          style: TextStyle(
                              fontSize: 12, fontWeight: FontWeight.bold)),
                      subtitle: const Text(
                          'Replaces white/plain wall with selected studio color',
                          style:
                              TextStyle(fontSize: 10, color: Colors.white70)),
                      value: _design.usePhotoBackgroundChanger,
                      onChanged: (v) {
                        setState(() => _design.usePhotoBackgroundChanger = v);
                        _saveData();
                      },
                    ),
                    _colorPickerRow('Studio BG Color', _design.photoBgColor,
                        (c) => _design.photoBgColor = c),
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
                      label: const Text('NATIVE CAMERA'),
                      onPressed: () => _captureStudentPhoto(ImageSource.camera),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14)),
                      icon: const Icon(Icons.photo_library),
                      label: const Text('GALLERY'),
                      onPressed: () =>
                          _captureStudentPhoto(ImageSource.gallery),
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
          icon: const Icon(Icons.auto_fix_high),
          label: const Text('Bulk Auto-Match Photos (By Roll No / Name)'),
          onPressed: _bulkAutoMatchPhotos,
        ),
      ],
    );
  }

  Widget _buildDataTab() {
    final visible = _missingPhotoOnly
        ? _students.where((s) => s.photoPath == null).toList()
        : _students;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(10),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                  icon: const Icon(Icons.person_add, size: 16),
                  label: const Text('Add Student'),
                  onPressed: () => _openStudentDialog()),
              OutlinedButton.icon(
                  icon: const Icon(Icons.upload_file, size: 16),
                  label: const Text('Import Excel'),
                  onPressed: _importExcel),
              OutlinedButton.icon(
                  icon: const Icon(Icons.download, size: 16),
                  label: const Text('Sample Excel'),
                  onPressed: _downloadSampleExcel),
              FilterChip(
                label: const Text('Missing Photo'),
                selected: _missingPhotoOnly,
                onSelected: (v) => setState(() => _missingPhotoOnly = v),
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
              return ListTile(
                leading: CircleAvatar(
                  backgroundImage:
                      (s.photoPath != null && File(s.photoPath!).existsSync())
                          ? FileImage(File(s.photoPath!))
                          : null,
                  child:
                      (s.photoPath == null || !File(s.photoPath!).existsSync())
                          ? const Icon(Icons.person)
                          : null,
                ),
                title: Text('${s.name} (${s.rollNo})',
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle:
                    Text('${s.className} • PIN: ${s.pinCode} • ${s.mobile}'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                        icon: const Icon(Icons.edit, size: 18),
                        onPressed: () => _openStudentDialog(existing: s)),
                    IconButton(
                      icon: const Icon(Icons.delete,
                          size: 18, color: Colors.redAccent),
                      onPressed: () {
                        setState(() => _students.removeAt(realIdx));
                        _saveData();
                      },
                    ),
                  ],
                ),
                onTap: () {
                  setState(() {
                    _selectedIdx = realIdx;
                    _tab = 0;
                  });
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildExportTab() {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        _exportCard(
          '1. Direct Print Proof PDF (10 Cards / A4 Sheet)',
          'Opens native Android Print / Save PDF directly with cut marks.',
          Icons.print,
          const Color(0xFF16A34A),
          () => _directPrintProofPdf(perPage: 10, includeBack: false),
        ),
        _exportCard(
          '2. Direct Print Front + Back Duplex A4 PDF',
          'Auto-mirrored back side for double-sided printing (10 Cards/A4).',
          Icons.flip,
          const Color(0xFF2563EB),
          () => _directPrintProofPdf(perPage: 10, includeBack: true),
        ),
        _exportCard(
          '3. Save A4 Proof PDF to Custom Folder',
          'Choose your exact phone folder or share directly on WhatsApp.',
          Icons.folder,
          const Color(0xFFD97706),
          () => _saveA4PdfToFolder(perPage: 10, includeBack: true),
        ),
        _exportCard(
          '4. Save 9-Up Portrait A4 Sheet PDF',
          '3x3 upright A4 layout with cut marks.',
          Icons.grid_view,
          const Color(0xFF7C3AED),
          () => _saveA4PdfToFolder(perPage: 9, includeBack: false),
        ),
        _exportCard(
          '5. Bulk 300 DPI HD PNG Cards (ZIP + Folder Popup)',
          'Exports every student card as a sharp 300 DPI HD image inside a ZIP.',
          Icons.archive,
          const Color(0xFF0891B2),
          _exportBulkHdZip,
        ),
        _exportCard(
          '6. Single CR80 Card Vector PDF (${_currentStudent.name})',
          'Exact 54×86mm PVC printer-ready PDF.',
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

  Widget _buildLiveCardWidget({double scale = 1.0}) {
    final s = _currentStudent;
    final w = (_design.isHorizontal ? 260.0 : 180.0) * scale;
    final h = (_design.isHorizontal ? 164.0 : 284.0) * scale;
    final primary = Color(_design.primaryColor);
    final accent = Color(_design.accentColor);
    final orgTxt = Color(_design.orgTextColor);
    final detTxt = Color(_design.detailsTextColor);
    final overlayFile =
        _design.applyOverlay && _design.corelDrawOverlayPath != null
            ? File(_design.corelDrawOverlayPath!)
            : null;

    if (_showBack) {
      return Container(
        width: w,
        height: h,
        decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(8),
            boxShadow: const [
              BoxShadow(color: Colors.black54, blurRadius: 12)
            ]),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            Container(
              width: double.infinity,
              color: primary,
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
              child: Text('RULES & INSTRUCTIONS',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: orgTxt,
                      fontSize: 9 * scale,
                      fontWeight: FontWeight.bold)),
            ),
            Container(height: 3, color: accent),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_design.backRules,
                        style: TextStyle(
                            color: detTxt, fontSize: 7.5 * scale, height: 1.4)),
                    const SizedBox(height: 8),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(5),
                      decoration: BoxDecoration(
                          color: Colors.red.shade50,
                          border: Border.all(color: Colors.red.shade200),
                          borderRadius: BorderRadius.circular(4)),
                      child: Text('Emergency: ${_design.emergencyPhone}',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              color: Colors.red.shade900,
                              fontSize: 7.5 * scale,
                              fontWeight: FontWeight.bold)),
                    ),
                    const Spacer(),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(_design.sessionText,
                            style: TextStyle(
                                color: detTxt,
                                fontSize: 7 * scale,
                                fontWeight: FontWeight.bold)),
                        Text('Principal Sign',
                            style: TextStyle(
                                color: Colors.grey.shade700,
                                fontSize: 7 * scale)),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Container(
              width: double.infinity,
              color: primary,
              padding: const EdgeInsets.all(4),
              child: Text(_design.orgAddress,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: orgTxt, fontSize: 6 * scale)),
            ),
          ],
        ),
      );
    }

    Widget photoWidget(double pwW, double pwH) {
      final hasPhoto = s.photoPath != null && File(s.photoPath!).existsSync();
      return Container(
        width: pwW,
        height: pwH,
        decoration: BoxDecoration(
          color: Colors.grey.shade200,
          border: Border.all(color: accent, width: 2),
          borderRadius: BorderRadius.circular(
              _design.photoShape == 'circle' ? pwW / 2 : 6),
        ),
        clipBehavior: Clip.antiAlias,
        child: hasPhoto
            ? Image.file(File(s.photoPath!), fit: BoxFit.cover)
            : const Icon(Icons.person, color: Colors.grey),
      );
    }

    Widget row(String k, String v) {
      if (v.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 1.5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
                width: 42 * scale,
                child: Text(k,
                    style: TextStyle(
                        fontSize: _design.detailsFontSize * 0.9 * scale,
                        fontWeight: FontWeight.bold,
                        color: primary))),
            Text(': ',
                style: TextStyle(
                    fontSize: _design.detailsFontSize * 0.9 * scale,
                    color: detTxt)),
            Expanded(
                child: Text(v,
                    maxLines: 1,
