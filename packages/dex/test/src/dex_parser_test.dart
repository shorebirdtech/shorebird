// cspell:words Lcom Ldalvik Ljava MUTF Uleb
import 'dart:io';
import 'dart:typed_data';

import 'package:dex/src/dex_parser.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group(DexParser, () {
    const parser = DexParser();

    late Uint8List baseDexBytes;

    setUp(() {
      baseDexBytes = File(
        p.join('test', 'fixtures', 'dex', 'base.dex'),
      ).readAsBytesSync();
    });

    group('parse', () {
      test('parses a valid DEX file', () {
        final dex = parser.parse(baseDexBytes);
        expect(dex.strings, hasLength(13));
        expect(dex.typeDescriptors, hasLength(5));
        expect(dex.protoIds, hasLength(2));
        expect(dex.fieldIds, hasLength(2));
        expect(dex.methodIds, hasLength(3));
        expect(dex.classDefs, hasLength(2));
      });

      test('resolves string table values', () {
        final dex = parser.parse(baseDexBytes);
        expect(dex.strings, contains('<init>'));
        expect(dex.strings, contains('Lcom/example/MyClass;'));
        expect(dex.strings, contains('Ljava/lang/Object;'));
        expect(dex.strings, contains('myField'));
        expect(dex.strings, contains('getValue'));
      });

      test('resolves type descriptors', () {
        final dex = parser.parse(baseDexBytes);
        expect(dex.typeDescriptors, contains('I'));
        expect(dex.typeDescriptors, contains('V'));
        expect(dex.typeDescriptors, contains('Lcom/example/MyClass;'));
        expect(dex.typeDescriptors, contains('Lcom/example/Helper;'));
        expect(dex.typeDescriptors, contains('Ljava/lang/Object;'));
      });

      test('resolves field descriptors', () {
        final dex = parser.parse(baseDexBytes);
        final valueField = dex.fieldIds.firstWhere(
          (f) => f.fieldName == 'value',
        );
        expect(valueField.className, equals('Lcom/example/Helper;'));
        expect(valueField.typeName, equals('I'));

        final myField = dex.fieldIds.firstWhere(
          (f) => f.fieldName == 'myField',
        );
        expect(myField.className, equals('Lcom/example/MyClass;'));
        expect(myField.typeName, equals('I'));
      });

      test('resolves method descriptors', () {
        final dex = parser.parse(baseDexBytes);
        final getValue = dex.methodIds.firstWhere(
          (m) => m.methodName == 'getValue',
        );
        expect(getValue.className, equals('Lcom/example/Helper;'));
        expect(getValue.proto.returnType, equals('I'));
        expect(getValue.proto.parameterTypes, isEmpty);
      });

      test('resolves class definitions', () {
        final dex = parser.parse(baseDexBytes);
        final myClass = dex.classDefs.firstWhere(
          (c) => c.className == 'Lcom/example/MyClass;',
        );
        expect(myClass.accessFlags, equals(1)); // public
        expect(myClass.superclass, equals('Ljava/lang/Object;'));
        expect(myClass.interfaces, isEmpty);
        expect(myClass.sourceFile, equals('MyClass.java'));
        expect(myClass.classData, isNotNull);
        expect(myClass.classData!.instanceFields, hasLength(1));
        expect(myClass.classData!.directMethods, hasLength(1));
      });

      test('resolves class data fields and methods', () {
        final dex = parser.parse(baseDexBytes);
        final helper = dex.classDefs.firstWhere(
          (c) => c.className == 'Lcom/example/Helper;',
        );
        expect(helper.classData, isNotNull);
        expect(helper.classData!.instanceFields, hasLength(1));
        expect(
          helper.classData!.instanceFields[0].field.fieldName,
          equals('value'),
        );
        expect(helper.classData!.directMethods, hasLength(1));
        expect(
          helper.classData!.directMethods[0].method.methodName,
          equals('<init>'),
        );
        expect(helper.classData!.virtualMethods, hasLength(1));
        expect(
          helper.classData!.virtualMethods[0].method.methodName,
          equals('getValue'),
        );
      });

      test('parses code items', () {
        final dex = parser.parse(
          File(
            p.join('test', 'fixtures', 'dex', 'base_with_code.dex'),
          ).readAsBytesSync(),
        );
        final method = dex.classDefs[0].classData!.directMethods[0];
        expect(method.code, isA<DexCodeItem>());
        expect(method.code!.registersSize, isNonZero);
      });

      test('DexCodeItem has expected field values', () {
        final dex = parser.parse(
          File(
            p.join('test', 'fixtures', 'dex', 'base_with_code.dex'),
          ).readAsBytesSync(),
        );
        final method = dex.classDefs[0].classData!.directMethods[0];
        final code = method.code!;
        expect(code.registersSize, equals(1));
        expect(code.insSize, equals(1));
        expect(code.outsSize, equals(0));
        expect(code.canonicalBytecode, isNotEmpty);
      });

      test('has null annotations and staticValues when a class has none', () {
        final dex = parser.parse(baseDexBytes);
        for (final classDef in dex.classDefs) {
          expect(classDef.annotations, isNull);
          expect(classDef.staticValues, isNull);
        }
      });
    });

    group('annotations and static values', () {
      const runtime = 1;
      const system = 2;

      late DexClassDef annotated;
      late DexClassDef anonymous;

      DexAnnotation tag(String value, {int visibility = runtime}) =>
          DexAnnotation(
            visibility: visibility,
            typeDescriptor: 'LTag;',
            elements: {'value': DexEncodedString(value)},
          );

      setUp(() {
        final dex = parser.parse(
          File(
            p.join('test', 'fixtures', 'dex', 'annotated.dex'),
          ).readAsBytesSync(),
        );
        DexClassDef named(String name) =>
            dex.classDefs.singleWhere((c) => c.className == name);
        annotated = named('LAnnotated;');
        anonymous = named(r'LAnnotated$1;');
      });

      test('resolves every kind of annotation element', () {
        final annotation = annotated.annotations!.classAnnotations.single;
        expect(annotation.visibility, runtime);
        expect(annotation.typeDescriptor, 'LEverything;');

        final elements = annotation.elements;
        expect(elements, hasLength(7));
        expect(elements['text'], const DexEncodedString('class'));
        expect(
          elements['number'],
          const DexEncodedPrimitive(typeTag: 0x04, value: -5),
        );
        expect(elements['flag'], const DexEncodedBoolean(value: true));
        expect(elements['type'], const DexEncodedType('Ljava/lang/Runnable;'));
        final choice = (elements['choice']! as DexEncodedEnum).field;
        expect(choice.className, 'Ljava/lang/annotation/ElementType;');
        expect(choice.fieldName, 'FIELD');
        // A nested annotation stores no visibility of its own.
        expect(
          elements['nested'],
          DexEncodedAnnotation(tag('inner', visibility: 0)),
        );
        expect(
          elements['numbers'],
          const DexEncodedArray([
            DexEncodedPrimitive(typeTag: 0x04, value: 1),
            DexEncodedPrimitive(typeTag: 0x04, value: 300),
            DexEncodedPrimitive(typeTag: 0x04, value: -70000),
          ]),
        );
      });

      test('keys member annotations by the member they are on', () {
        final annotations = annotated.annotations!;
        expect(annotations.fieldAnnotations, {
          'LAnnotated;.field:I': [tag('on field')],
        });
        expect(annotations.methodAnnotations, {
          'LAnnotated;.run()': [tag('on method')],
        });
        expect(annotations.parameterAnnotations, {
          'LAnnotated;.parameters(I,Ljava/lang/String;)': [
            <DexAnnotation>[],
            [tag('on parameter')],
          ],
        });
      });

      test('resolves method references and nulls', () {
        final annotations = {
          for (final a in anonymous.annotations!.classAnnotations)
            a.typeDescriptor: a,
        };
        final enclosing = annotations['Ldalvik/annotation/EnclosingMethod;']!;
        expect(enclosing.visibility, system);
        final method =
            (enclosing.elements['value']! as DexEncodedMethodRef).method;
        expect(method.className, 'LAnnotated;');
        expect(method.methodName, 'enclosing');

        final inner = annotations['Ldalvik/annotation/InnerClass;']!;
        expect(inner.elements['name'], const DexEncodedNull());
      });

      test('reads the initial value of each static field', () {
        final names = [
          for (final f in annotated.classData!.staticFields) f.field.fieldName,
        ];
        expect(Map.fromIterables(names, annotated.staticValues!), const {
          'ABSENT': DexEncodedNull(),
          'BOOLEAN': DexEncodedBoolean(value: true),
          'BYTE': DexEncodedPrimitive(typeTag: 0x00, value: 7),
          'CHAR': DexEncodedPrimitive(typeTag: 0x03, value: 0x41),
          // A float or double is kept as the bytes stored for it: the high
          // ones, with trailing zero bytes dropped. -2.5 is 0xC004 followed by
          // six zero bytes, and 1.5f is 0x3FC0 followed by two.
          'DOUBLE': DexEncodedPrimitive(typeTag: 0x11, value: 0xC004 - 0x10000),
          'FLOAT': DexEncodedPrimitive(typeTag: 0x10, value: 0x3FC0),
          'INT': DexEncodedPrimitive(typeTag: 0x04, value: -70000),
          'LONG': DexEncodedPrimitive(typeTag: 0x06, value: 1 << 40),
          'SHORT': DexEncodedPrimitive(typeTag: 0x02, value: -300),
          // Two- and three-byte MUTF-8 sequences.
          'STRING': DexEncodedString('caf\u00e9 \u20ac5'),
        });
      });

      test('resolves interfaces', () {
        expect(annotated.interfaces, ['Ljava/lang/Runnable;']);
      });

      test('resolves the exception type a catch handler names', () {
        final caught = annotated.classData!.virtualMethods.singleWhere(
          (m) => m.method.methodName == 'caught',
        );
        expect(
          caught.code!.canonicalTryCatch,
          contains('T:Ljava/lang/NumberFormatException;,'),
        );
      });
    });

    group('32-bit pool indices', () {
      // d8 only emits const-string/jumbo past 65536 strings, which no fixture
      // this size can reach. It is format 31c, the same three code units as
      // invoke-virtual, so overwriting one in place leaves every following
      // instruction at its original address.
      test('resolves a const-string/jumbo operand', () {
        final bytes = Uint8List.fromList(
          File(
            p.join('test', 'fixtures', 'dex', 'pool_refs.dex'),
          ).readAsBytesSync(),
        );

        final at = _indexOfInvokeVirtual(bytes);
        bytes[at] = 0x1b; // const-string/jumbo
        bytes[at + 1] = 0x01; // destination register
        bytes[at + 2] = 15; // string index, low half
        bytes[at + 3] = 0;
        bytes[at + 4] = 0; // string index, high half
        bytes[at + 5] = 0;

        final greet = parser
            .parse(bytes)
            .classDefs
            .expand(
              (c) => c.classData?.virtualMethods ?? const <DexEncodedMethod>[],
            )
            .firstWhere((m) => m.method.methodName == 'greet');
        final code = greet.code!;

        final rendered = [
          for (var i = 0; i < code.instructionCount; i++)
            code.instructionAt(i).render(showLiterals: true),
        ];

        expect(rendered[3], '283,S:hello ');
        expect(code.instructionAddresses[4], 10);

        // Swapping the halves makes the index 15 << 16, past the fixture's 20
        // strings. Reading only the low half would resolve it instead of
        // throwing, which is what pins the shift rather than the width.
        bytes[at + 2] = 0;
        bytes[at + 4] = 15;
        expect(() => parser.parse(bytes), throwsRangeError);
      });
    });

    group('error handling', () {
      test('throws FormatException for truncated file', () {
        expect(
          () => parser.parse(Uint8List.fromList([0x64, 0x65, 0x78])),
          throwsFormatException,
        );
      });

      test('throws FormatException for invalid magic bytes', () {
        final bad = Uint8List(112)..fillRange(0, 112, 0);
        expect(() => parser.parse(bad), throwsFormatException);
      });
    });

    // readUleb128, readUint16, and readUint32 are now internal to
    // _BinaryReader and exercised transitively through parse().
  });
}

/// File offset of the first `invoke-virtual` with a one-register argument
/// list: opcode `6e`, argument word count `20`, then its register list `0010`.
int _indexOfInvokeVirtual(Uint8List bytes) {
  for (var i = 0; i + 5 < bytes.length; i++) {
    if (bytes[i] == 0x6e &&
        bytes[i + 1] == 0x20 &&
        bytes[i + 4] == 0x10 &&
        bytes[i + 5] == 0x00) {
      return i;
    }
  }
  throw StateError('no invoke-virtual in fixture');
}
