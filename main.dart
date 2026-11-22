import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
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

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const KrishnaIdMakerApp());
}

class KrishnaIdMakerApp extends StatelessWidget {
  const KrishnaIdMakerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Krishna ID Card Maker',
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

// ======================= DATA MODELS =======================

class CardTemplate {
  final int id;
  final String name;
  final Color primary;
  final Color accent;
  final String style;

  const CardTemplate(this.id, this.name, this.primary, this.accent, this.style);
}

const List<CardTemplate> kTemplates = [
  CardTemplate(0, 'Classic Navy Gold', Color(0xFF1E3A8A), Color(0xFFF59E0B), 'classic'),
  CardTemplate(1, 'Emerald Wave', Color(0xFF065F46), Color(0xFF34D399), 'wave'),
  CardTemplate(2, 'Royal Crimson', Color(0xFF991B1B), Color(0xFFFBBF24), 'diagonal'),
  CardTemplate(3, 'Corporate Slate', Color(0xFF0F172A), Color(0xFF38BDF8), 'sidebar'),
  CardTemplate(4, 'Saffron Heritage', Color(0xFFC2410C), Color(0xFF1E293B), 'classic'),
  CardTemplate(5, 'Indigo Modern', Color(0xFF3730A3), Color(0xFFA78BFA), 'modern'),
  CardTemplate(6, 'Teal Executive', Color(0xFF115E59), Color(0xFF2DD4BF), 'framed'),
  CardTemplate(7, 'Purple Crown', Color(0xFF581C87), Color(0xFFE879F9), 'badge'),
  CardTemplate(8, 'Ocean Breeze', Color(0xFF0369A1), Color(0xFF7DD3FC), 'wave'),
  CardTemplate(9, 'Forest Scholar', Color(0xFF14532D), Color(0xFF86EFAC), 'stripe'),
  CardTemplate(10, 'Maroon Classic', Color(0xFF7F1D1D), Color(0xFFFCA5A5), 'framed'),
  CardTemplate(11, 'Midnight Cyan', Color(0xFF164E63), Color(0xFF22D3EE), 'diagonal'),
  CardTemplate(12, 'Golden Elite', Color(0xFF1C1917), Color(0xFFD97706), 'modern'),
  CardTemplate(13, 'Cobalt Tech', Color(0xFF1D4ED8), Color(0xFF93C5FD), 'sidebar'),
  CardTemplate(14, 'Rose Academy', Color(0xFF9D174D), Color(0xFFF9A8D4), 'badge'),
  CardTemplate(15, 'Amber Prime', Color(0xFFB45309), Color(0xFFFDE68A), 'split'),
  CardTemplate(16, 'Steel Minimal', Color(0xFF334155), Color(0xFF94A3B8), 'minimal'),
  CardTemplate(17, 'Violet Spark', Color(0xFF4C1D95), Color(0xFFC4B5FD), 'wave'),
  CardTemplate(18, 'Ruby Corporate', Color(0xFFBE123C), Color(0xFFFDA4AF), 'stripe'),
  CardTemplate(19, 'Jade Institute', Color(0xFF047857), Color(0xFFA7F3D0), 'split'),
  CardTemplate(20, 'Sapphire Pro', Color(0xFF1E40AF), Color(0xFF60A5FA), 'diagonal'),
  CardTemplate(21, 'Bronze Crest', Color(0xFF78350F), Color(0xFFFCD34D), 'framed'),
  CardTemplate(22, 'Charcoal Red', Color(0xFF18181B), Color(0xFFEF4444), 'sidebar'),
  CardTemplate(23, 'Skyline Blue', Color(0xFF0284C7), Color(0xFFBAE6FD), 'modern'),
  CardTemplate(24, 'Regal Orchid', Color(0xFF701A75), Color(0xFFF0ABFC), 'classic'),
];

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
  int templateIndex;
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
  String photoShape;
  String? logoPath;
  String? signPath;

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
    this.orgFontSize = 11.0,
    this.taglineFontSize = 6.5,
    this.detailsFontSize = 7.5,
    this.detailsYOffset = 4.0,
    this.showQr = true,
    this.photoShape = 'rounded',
    this.logoPath,
    this.signPath,
  });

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
      };

  factory CardDesign.fromJson(Map<String, dynamic> m) => CardDesign(
        category: m['category'] ?? 'School',
        orgName: m['orgName'] ?? 'ST. XAVIER PUBLIC SCHOOL',
        tagline: m['tagline'] ?? 'Affiliated to CBSE, New Delhi',
        orgAddress: m['orgAddress'] ?? 'Jabalpur (M.P.) - 482001',
        emergencyPhone: m['emergencyPhone'] ?? '+91 87701 79858',
        sessionText: m['sessionText'] ?? 'Session: 2026-2027',
        backRules: m['backRules'] ?? '1. Wear card daily.\n2. Return if found.',
        templateIndex: m['templateIndex'] ?? 0,
        isHorizontal: m['isHorizontal'] ?? false,
        primaryColor: m['primaryColor'] ?? 0xFF1E3A8A,
        accentColor: m['accentColor'] ?? 0xFFF59E0B,
        orgTextColor: m['orgTextColor'] ?? 0xFFFFFFFF,
        detailsTextColor: m['detailsTextColor'] ?? 0xFF0F172A,
        orgFontSize: (m['orgFontSize'] ?? 11.0).toDouble(),
        taglineFontSize: (m['taglineFontSize'] ?? 6.5).toDouble(),
        detailsFontSize: (m['detailsFontSize'] ?? 7.5).toDouble(),
        detailsYOffset: (m['detailsYOffset'] ?? 4.0).toDouble(),
        showQr: m['showQr'] ?? true,
        photoShape: m['photoShape'] ?? 'rounded',
        logoPath: m['logoPath'],
        signPath: m['signPath'],
      );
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
                style: pw.TextStyle(color: orgTxt, fontSize: 8.5, fontWeight: pw.FontWeight.bold),
              ),
            ),
            pw.Container(height: 2.5, color: accent),
            pw.Expanded(
              child: pw.Padding(
                padding: const pw.EdgeInsets.all(8),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(d.backRules, style: pw.TextStyle(fontSize: 6.8, color: detTxt, lineSpacing: 2.5)),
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
                        style: pw.TextStyle(fontSize: 7, fontWeight: pw.FontWeight.bold, color: PdfColors.red900),
                      ),
                    ),
                    pw.Spacer(),
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text(d.sessionText, style: pw.TextStyle(fontSize: 6.5, fontWeight: pw.FontWeight.bold, color: detTxt)),
                        pw.Text('Principal / Authority', style: pw.TextStyle(fontSize: 6.5, color: PdfColors.grey700)),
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
                child: pw.Text('PHOTO', style: pw.TextStyle(fontSize: 6, color: PdfColors.grey600)),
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
                style: pw.TextStyle(fontSize: d.detailsFontSize - 0.7, fontWeight: pw.FontWeight.bold, color: primary),
              ),
            ),
            pw.Text(': ', style: pw.TextStyle(fontSize: d.detailsFontSize - 0.7, color: detTxt)),
            pw.Expanded(
              child: pw.Text(
                val,
                maxLines: 2,
                style: pw.TextStyle(fontSize: d.detailsFontSize - 0.7, color: detTxt),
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
        border: pw.Border.all(color: tpl.style == 'framed' ? primary : PdfColors.grey300, width: tpl.style == 'framed' ? 2.0 : 0.4),
      ),
      child: pw.Column(
        children: [
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.symmetric(vertical: 5, horizontal: 6),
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
                    crossAxisAlignment: logoImg != null ? pw.CrossAxisAlignment.start : pw.CrossAxisAlignment.center,
                    children: [
                      pw.Text(
                        d.orgName,
                        textAlign: logoImg != null ? pw.TextAlign.left : pw.TextAlign.center,
                        maxLines: 2,
                        style: pw.TextStyle(color: orgTxt, fontSize: d.orgFontSize, fontWeight: pw.FontWeight.bold),
                      ),
                      if (d.tagline.isNotEmpty)
                        pw.Text(
                          d.tagline,
                          textAlign: logoImg != null ? pw.TextAlign.left : pw.TextAlign.center,
                          maxLines: 1,
                          style: pw.TextStyle(color: orgTxt, fontSize: d.taglineFontSize),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          pw.Container(height: 3, color: accent),
          pw.Expanded(
            child: pw.Padding(
              padding: pw.EdgeInsets.fromLTRB(7, 4 + d.detailsYOffset * 0.5, 7, 3),
              child: d.isHorizontal
                  ? pw.Row(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Column(
                          children: [
                            photoBox(48, 60),
                            pw.SizedBox(height: 3),
                            pw.Text('ID: ${s.rollNo}', style: pw.TextStyle(fontSize: 6.5, fontWeight: pw.FontWeight.bold, color: primary)),
                          ],
                        ),
                        pw.SizedBox(width: 8),
                        pw.Expanded(
                          child: pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.start,
                            children: [
                              pw.Text(s.name.toUpperCase(), style: pw.TextStyle(fontSize: d.detailsFontSize + 1.5, fontWeight: pw.FontWeight.bold, color: primary)),
                              pw.Container(
                                margin: const pw.EdgeInsets.only(top: 1, bottom: 3),
                                padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                decoration: pw.BoxDecoration(color: accent, borderRadius: pw.BorderRadius.circular(2)),
                                child: pw.Text(s.className, style: pw.TextStyle(fontSize: 6.5, fontWeight: pw.FontWeight.bold, color: PdfColors.white)),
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
                            data: '${d.orgName}|${s.rollNo}|${s.name}|${s.mobile}',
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
                          style: pw.TextStyle(fontSize: d.detailsFontSize + 1.5, fontWeight: pw.FontWeight.bold, color: primary),
                        ),
                        pw.Container(
                          margin: const pw.EdgeInsets.only(top: 2, bottom: 4),
                          padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 1.5),
                          decoration: pw.BoxDecoration(color: accent, borderRadius: pw.BorderRadius.circular(8)),
                          child: pw.Text(
                            '${s.className}  |  Roll: ${s.rollNo}',
                            style: pw.TextStyle(fontSize: 6.5, fontWeight: pw.FontWeight.bold, color: PdfColors.white),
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
                          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                          crossAxis
