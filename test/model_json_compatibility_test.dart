import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import '../main.dart';

void main() {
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
}
