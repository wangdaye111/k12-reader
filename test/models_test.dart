import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:k12_reader/models/annotation.dart';
import 'package:k12_reader/models/book.dart';

void main() {
  group('Book', () {
    test('解析 catalog.json 中的一本书', () {
      final Book book = Book.fromJson(<String, Object?>{
        'id': 'j7_sx_pep_a',
        'title': '数学 七年级上册',
        'stage': 'junior',
        'grade': 7,
        'edition': '人教版',
        'subject': '数学',
        'type': 'textbook',
        'volume': '上册',
        'file': 'assets/books/j7_sx_pep_a.pdf',
        'pages': 12,
      });

      expect(book.stage, Stage.junior);
      expect(book.type, ResourceType.textbook);
      expect(book.gradeLabel, '七年级');
      expect(book.subtitle, '七年级 · 人教版 · 教材');
    });

    test('各学段年级名称', () {
      Book make(String stage, int grade) => Book(
            id: 'x',
            title: 't',
            stage: Stage.fromKey(stage),
            grade: grade,
            edition: '人教版',
            subject: '数学',
            type: ResourceType.textbook,
            file: 'f',
          );

      expect(make('primary', 3).gradeLabel, '三年级');
      expect(make('senior', 10).gradeLabel, '高一');
      expect(make('senior', 12).gradeLabel, '高三');
    });
  });

  group('PageAnnotation', () {
    test('序列化与反序列化保持一致', () {
      const PageAnnotation data = PageAnnotation(
        strokes: <Stroke>[
          Stroke(
            kind: PenKind.highlighter,
            color: 0xFFF5B301,
            width: 0.012,
            points: <StrokePoint>[
              StrokePoint(0.1, 0.2, 0.5),
              StrokePoint(0.3, 0.4, 0.8),
            ],
          ),
        ],
      );

      final PageAnnotation restored =
          PageAnnotation.fromJsonString(jsonEncode(data.toJson()));

      expect(restored.strokes.length, 1);
      expect(restored.strokes.first.kind, PenKind.highlighter);
      expect(restored.strokes.first.color, 0xFFF5B301);
      expect(restored.strokes.first.points.length, 2);
      expect(restored.strokes.first.points[1].x, closeTo(0.3, 1e-9));
    });

    test('非法内容返回空批注', () {
      expect(PageAnnotation.fromJsonString('not json').isEmpty, isTrue);
      expect(PageAnnotation.fromJsonString('{}').isEmpty, isTrue);
    });
  });
}
