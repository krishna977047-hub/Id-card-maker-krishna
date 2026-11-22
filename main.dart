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

    
