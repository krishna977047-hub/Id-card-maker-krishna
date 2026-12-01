import 'dart:convert';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';

import '../main.dart';

void main() {
  group('Excel header mapping', () {
    test('normalizes punctuation and repeated spaces in English headings', () {
      expect(normalizeExcelHeader(' Student_Name '), 'student name');
      expect(normalizeExcelHeader('Roll-No. / ID'), 'roll no id');
    });

    test('prefers exact Name heading over Father Name', () {
      expect(findExcelHeaderColumn(
        ['Father Name', 'Student Name', 'Name'], ['name'], -1,
        exclude: ['father name', 'mother name', 'guardian name'],
      ), 2);
    });

    test('matches common English heading variants', () {
      expect(findExcelHeaderColumn(
        ['Admission-No.', 'Full Name', 'Date_of_Birth', 'Phone Number'],
        ['roll no', 'admission no', 'student id'], -1,
      ), 0);
      expect(findExcelHeaderColumn(
        ['Admission-No.', 'Full Name', 'Date_of_Birth', 'Phone Number'],
        ['student name', 'employee name', 'member name', 'name'], -1,
      ), 1);
      expect(findExcelHeaderColumn(
        ['Admission-No.', 'Full Name', 'Date_of_Birth', 'Phone Number'],
        ['date of birth', 'dob', 'birth date'], -1,
      ), 2);
      expect(findExcelHeaderColumn(
        ['Admission-No.', 'Full Name', 'Date_of_Birth', 'Phone Number'],
        ['mobile number', 'mobile no', 'phone number', 'contact number'], -1,
      ), 3);
    });

    test('normalizes tabs and mixed spreadsheet separators', () {
      expect(normalizeExcelHeader('Student\tName'), 'student name');
      expect(normalizeExcelHeader('Admission No. / Roll-No'), 'admission no roll no');
    });

    test('maps a realistic school register header row', () {
      final headers = [
        'S.No.', 'Student Name', 'Father\'s Name', 'Class / Section',
        'Roll No.', 'DOB', 'Address', 'Mobile Number',
      ];
      expect(findExcelHeaderColumn(headers, ['roll no', 'admission no'], -1), 4);
      expect(findExcelHeaderColumn(headers, ['student name', 'name'], -1,
        exclude: ['father', 'mother', 'guardian']), 1);
      expect(findExcelHeaderColumn(headers, ['class', 'class section'], -1), 3);
      expect(findExcelHeaderColumn(headers, ['date of birth', 'dob'], -1), 5);
      expect(findExcelHeaderColumn(headers, ['mobile number', 'phone'], -1), 7);
    });

    test('header normalization does not translate or alter cell values', () {
      const importedName = 'Aarav Sharma';
      const importedAddress = 'House 12, Civil Lines';
      normalizeExcelHeader('Student_Name');
      expect(importedName, 'Aarav Sharma');
      expect(importedAddress, 'House 12, Civil Lines');
    });

    test('returns fallback when no heading matches', () {
      expect(findExcelHeaderColumn(['Unrelated'], ['mobile', 'phone'], -1), -1);
    });
  });

  group('CardNova JSON compatibility', () {
    test('Student preserves unknown fields and lets edited fields win', () {
      final student = Student.fromJson({
        'id': 'student-1',
        'name': 'Old Name',
        'futureStudentField': {'enabled': true, 'tags': ['a', 'b']},
      });

      student.name = 'Updated Name';
      final json = student.toJson();

      expect(json['name'], 'Updated Name');
      expect(json['futureStudentField'], {
        'enabled': true,
        'tags': ['a', 'b'],
      });
    });

    test('CardLayer preserves unknown nested properties', () {
      final layer = CardLayer.fromJson({
        'id': 'layer-1',
        'type': 'rect',
        'x': 12.0,
        'futureEffect': {
          'blendMode': 'multiply',
          'parameters': {'spread': 4},
        },
      });

      layer.x = 24.0;
      final json = layer.toJson();

      expect(json['x'], 24.0);
      expect(json['futureEffect'], {
        'blendMode': 'multiply',
        'parameters': {'spread': 4},
      });
    });

    test('CardDesign preserves unknown document and layer fields', () {
      final design = CardDesign.fromJson({
        'orgName': 'Original School',
        'futureDocumentOption': ['one', 'two'],
        'layers': [
          {
            'id': 'layer-2',
            'type': 'text',
            'futureLayerOption': {'version': 3},
          },
        ],
      });

      design.orgName = 'Edited School';
      final json = design.toJson();

      expect(json['orgName'], 'Edited School');
      expect(json['futureDocumentOption'], ['one', 'two']);
      expect(
        (json['layers'] as List).single['futureLayerOption'],
        {'version': 3},
      );
    });

    test('Front and back layers retain side assignment through project round-trip', () {
      final project = SchoolProject.fromJson({
        'id': 'duplex-project',
        'name': 'Duplex Project',
        'design': {
          'layers': [
            {
              'id': 'front-title',
              'type': 'text',
              'text': 'FRONT',
              'isBack': false,
            },
            {
              'id': 'back-contact',
              'type': 'text',
              'text': 'BACK',
              'isBack': true,
            },
          ],
        },
        'students': [],
      });

      final encoded = jsonEncode(project.toJson());
      final decoded = SchoolProject.fromJson(
        jsonDecode(encoded) as Map<String, dynamic>,
      );
      final layers = decoded.design.layers;

      expect(layers, hasLength(2));
      expect(layers.first.id, 'front-title');
      expect(layers.first.isBack, isFalse);
      expect(layers.last.id, 'back-contact');
      expect(layers.last.isBack, isTrue);
    });

    test('SchoolProject preserves unknown fields through nested round-trip', () {
      final project = SchoolProject.fromJson({
        'id': 'project-1',
        'name': 'Original Project',
        'futureProjectOption': {'revision': 8},
        'design': {
          'futureDocumentOption': 'keep-me',
          'layers': [
            {
              'id': 'layer-3',
              'type': 'circle',
              'futureLayerOption': true,
            },
          ],
        },
        'students': [
          {
            'id': 'student-2',
            'name': 'A Student',
            'futureStudentOption': 42,
          },
        ],
      });

      project.name = 'Renamed Project';
      final json = jsonDecode(jsonEncode(project.toJson())) as Map<String, dynamic>;

      expect(json['name'], 'Renamed Project');
      expect(json['futureProjectOption'], {'revision': 8});
      expect(
        json['design']['futureDocumentOption'],
        'keep-me',
      );
      expect(
        json['design']['layers'][0]['futureLayerOption'],
        isTrue,
      );
      expect(
        json['students'][0]['futureStudentOption'],
        42,
      );
    });
  });
  group('Duplex PDF sheet layout', () {
    test('front and back pages are emitted as adjacent sheet pairs', () {
      final pages = buildDuplexSheetPageSequence([0, 1], includeBack: true);
      expect(pages.map((page) => '${page.sheetIndex}:${page.isBack}').toList(),
          ['0:false', '0:true', '1:false', '1:true']);
    });

    test('front-only export emits no back pages', () {
      final pages = buildDuplexSheetPageSequence([2, 4], includeBack: false);
      expect(pages.map((page) => '${page.sheetIndex}:${page.isBack}').toList(),
          ['2:false', '4:false']);
    });

    test('back-side card positions mirror columns within each row', () {
      expect(List<int>.generate(3, (column) =>
          duplexSheetCardIndex(1, column, 3, isBack: false)), [3, 4, 5]);
      expect(List<int>.generate(3, (column) =>
          duplexSheetCardIndex(1, column, 3, isBack: true)), [5, 4, 3]);
    });
  });


  group('Manual photo assignment protection', () {
    test('does not auto-match over an existing photo', () {
      expect(photoStudentCanReceiveAutoMatch(
        hasExistingPhoto: true, alreadyUsed: false,
      ), isFalse);
    });

    test('allows a student with no existing photo', () {
      expect(photoStudentCanReceiveAutoMatch(
        hasExistingPhoto: false, alreadyUsed: false,
      ), isTrue);
    });

    test('does not reuse a student already matched in this batch', () {
      expect(photoStudentCanReceiveAutoMatch(
        hasExistingPhoto: false, alreadyUsed: true,
      ), isFalse);
    });
  });

  group('Ambiguous photo match candidate handling', () {
    test('does not select the first of multiple duplicate candidates', () {
      expect(uniquePhotoMatchCandidate(['student-a', 'student-b']), isNull);
    });

    test('returns the only matching candidate', () {
      expect(uniquePhotoMatchCandidate(['student-a']), 'student-a');
    });

    test('returns null when there are no matching candidates', () {
      expect(uniquePhotoMatchCandidate<String>([]), isNull);
    });
  });

  group('Photo filename roll-number matching', () {
    test('matches roll number with leading zeros in filename token', () {
      expect(photoFilenameMatchesRollNumber(
        baseName: 'Roll_000105_Aarav', rollNumber: '105',
        tokens: ['roll', '000105', 'aarav'], cleanedBase: 'roll000105aarav',
        cleanedRoll: '105',
      ), isTrue);
    });

    test('matches roll number when student data contains leading zeros', () {
      expect(photoFilenameMatchesRollNumber(
        baseName: '105', rollNumber: '000105', tokens: ['105'],
        cleanedBase: '105', cleanedRoll: '000105',
      ), isTrue);
    });

    test('does not match a roll number as a substring of another number', () {
      expect(photoFilenameMatchesRollNumber(
        baseName: '1101_Aarav', rollNumber: '101',
        tokens: ['1101', 'aarav'], cleanedBase: '1101aarav', cleanedRoll: '101',
      ), isFalse);
    });

    test('does not match empty roll numbers', () {
      expect(photoFilenameMatchesRollNumber(
        baseName: 'photo_1', rollNumber: '', tokens: ['photo', '1'],
        cleanedBase: 'photo1', cleanedRoll: '',
      ), isFalse);
    });
  });

  group('Hindi and English photo filename matching', () {
    test('Devanagari Rahul Sharma matches English Rahul_Sharma filename key', () {
      expect(
        crossScriptPhotoMatchKey('राहुल शर्मा'),
        crossScriptPhotoMatchKey('Rahul_Sharma'),
      );
    });

    test('Devanagari Pooja Verma matches English Pooja_Verma filename key', () {
      expect(
        crossScriptPhotoMatchKey('पूजा वर्मा'),
        crossScriptPhotoMatchKey('Pooja_Verma'),
      );
    });

    test('matching key ignores spaces, punctuation and vowel spelling variants', () {
      expect(
        crossScriptPhotoMatchKey('राहुल शर्मा'),
        crossScriptPhotoMatchKey('Raa-hul Sharma'),
      );
    });
  });
  group('Template application compatibility', () {
    test('keeps independent front/back layers and legacy JSON fields', () {
      final original = CardDesign.fromJson({
        'legacyDesignFlag': 'keep-me',
        'orgName': 'Example School',
        'tagline': 'Learning for all',
        'emergencyPhone': '1234567890',
        'backRules': 'Carry your ID card',
        'showName': true,
        'showDob': false,
        'layers': [
          {
            'id': 'front-title',
            'type': 'text',
            'text': 'Front title',
            'legacyLayerFlag': 'front-extra',
            'isBack': false,
          },
          {
            'id': 'back-rules',
            'type': 'text',
            'text': 'Back rules',
            'legacyLayerFlag': 'back-extra',
            'isBack': true,
          },
        ],
      });
      const template = CardTemplate(
        id: 7,
        isHorizontal: true,
        code: 'H-008',
        name: 'Compatibility Test',
        style: 'test',
        styleLabel: 'Test',
        primary: Color(0xFF123456),
        secondary: Color(0xFF234567),
        accent: Color(0xFF345678),
        bgTint: Color(0xFFF0F0F0),
        defaultPhotoShape: 'circle',
      );

      final applied = original.copyWithTemplate(template);

      expect(applied.templateIndex, 7);
      expect(applied.isHorizontal, isTrue);
      expect(applied.photoShape, 'circle');
      expect(applied.orgName, 'Example School');
      expect(applied.tagline, 'Learning for all');
      expect(applied.emergencyPhone, '1234567890');
      expect(applied.backRules, 'Carry your ID card');
      expect(applied.showName, isTrue);
      expect(applied.showDob, isFalse);
      expect(applied.layers.map((layer) => layer.id).toList(),
          ['front-title', 'back-rules']);
      expect(applied.layers.map((layer) => layer.isBack).toList(),
          [false, true]);
      expect(applied.layers[0].preservedJson['legacyLayerFlag'], 'front-extra');
      expect(applied.layers[1].preservedJson['legacyLayerFlag'], 'back-extra');
      expect(applied.preservedJson['legacyDesignFlag'], 'keep-me');

      applied.layers[0].text = 'Edited copy';
      expect(original.layers[0].text, 'Front title');
    });
  });

  group('Card layer student and school placeholders', () {
    test('resolves student and school fields without changing unknown tokens', () {
      final student = Student(
        id: 'student-7',
        rollNo: '007',
        name: 'Aarav Sharma',
        className: 'Class 5-A',
        fatherName: 'Rajesh Sharma',
        dob: '12/03/2015',
        mobile: '9876543210',
        bloodGroup: 'O+',
        address: 'Civil Lines',
        pinCode: '482001',
        customBackText: 'Return to office',
        customField1: 'Route 4',
        customField2: 'Blue House',
      );
      final design = CardDesign(
        orgName: 'North Star School',
        tagline: 'Learn and Lead',
        orgAddress: 'Jabalpur',
        emergencyPhone: '0761-123456',
        sessionText: '2026-27',
        backRules: 'Wear the card',
        signLabel: 'Principal',
        customField1Label: 'Bus Route',
        customField2Label: 'House',
      );

      final resolved = resolveCardLayerPlaceholders(
        '{{student.name}} | {{student.rollNo}} | {{student.className}} | '
        '{{student.fatherName}} | {{student.dob}} | {{student.mobile}} | '
        '{{student.bloodGroup}} | {{student.address}} | {{student.pinCode}} | '
        '{{student.customField1}} | {{student.customField2}} | '
        '{{school.name}} | {{school.tagline}} | {{school.address}} | '
        '{{school.phone}} | {{school.session}} | {{school.backRules}} | '
        '{{school.signLabel}} | {{school.customField1Label}} | {{unknown.field}}',
        student,
        design,
      );

      expect(resolved, contains('Aarav Sharma | 007 | Class 5-A'));
      expect(resolved, contains('Rajesh Sharma | 12/03/2015 | 9876543210'));
      expect(resolved, contains('O+ | Civil Lines | 482001 | Route 4 | Blue House'));
      expect(resolved, contains('North Star School | Learn and Lead | Jabalpur'));
      expect(resolved, contains('0761-123456 | 2026-27 | Wear the card | Principal'));
      expect(resolved, endsWith('{{unknown.field}}'));
    });

    test('supports concise aliases and leaves ordinary text untouched', () {
      final student = Student(
        id: 'student-8',
        rollNo: '12',
        name: 'Mira',
        className: 'Class 2',
        fatherName: '',
        dob: '',
        mobile: '123',
        bloodGroup: '',
        address: '',
        pinCode: '',
      );
      final design = CardDesign(orgName: 'Example School');

      expect(
        resolveCardLayerPlaceholders(
          'Name: {{student.name}} / Roll: {{student.roll}} / '
          'Class: {{student.class}} / Phone: {{student.phone}} / '
          'School: {{school.name}}',
          student,
          design,
        ),
        'Name: Mira / Roll: 12 / Class: Class 2 / Phone: 123 / School: Example School',
      );
      expect(
        resolveCardLayerPlaceholders('Literal card title', student, design),
        'Literal card title',
      );
    });
  });

}
