// cspell:words abbrev dsym dsyms sbsymbols strp vmaddr
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:elf/elf.dart';
import 'package:macho/macho.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/symbols/sbsymbols.dart';
import 'package:shorebird_cli/src/symbols/symbol_extractor.dart';
import 'package:test/test.dart';

import '../helpers.dart';
import '../mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(SymbolExtractor, () {
    const extractor = SymbolExtractor();

    late Directory workingDirectory;
    late ShorebirdLogger logger;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(body, values: {loggerRef.overrideWith(() => logger)});
    }

    setUp(() {
      workingDirectory = Directory.systemTemp.createTempSync();
      logger = MockShorebirdLogger();
    });

    File debugInfo({List<ElfSymbolSpec> staticSymbols = const []}) =>
        File(p.join(workingDirectory.path, 'app.android-arm64.symbols'))
          ..writeAsBytesSync(ElfBuilder.build(staticSymbols: staticSymbols));

    File output() =>
        File(p.join(workingDirectory.path, 'out', 'app.sbsymbols'));

    group('writeIndex', () {
      test('writes the index of the functions the debug info names', () {
        final index = runWithOverrides(
          () => extractor.writeIndex(
            debugInfo: debugInfo(
              staticSymbols: const [
                ElfSymbolSpec(name: 'main', value: 0x1200, size: 0x40),
                ElfSymbolSpec(name: 'other', value: 0x1240, size: 0x20),
              ],
            ),
            output: output(),
            image: SymbolImage.release,
          ),
        );

        expect(index, isNotNull);
        expect(
          index!.readAsBytesSync(),
          equals(
            encodeSbsymbols({
              SymbolImage.release: const [
                (start: 0x1200, size: 0x40, name: 'main'),
                (start: 0x1240, size: 0x20, name: 'other'),
              ],
            }),
          ),
        );
      });

      test('measures the ranges against the image it is given', () {
        final index = runWithOverrides(
          () => extractor.writeIndex(
            debugInfo: debugInfo(
              staticSymbols: const [
                ElfSymbolSpec(name: 'main', value: 0x1200, size: 0x40),
              ],
            ),
            output: output(),
            image: SymbolImage.vmcode,
          ),
        );

        expect(
          index!.readAsBytesSync(),
          equals(
            encodeSbsymbols({
              SymbolImage.vmcode: const [
                (start: 0x1200, size: 0x40, name: 'main'),
              ],
            }),
          ),
        );
      });

      test('leaves out everything that is not a sized, named function', () {
        final index = runWithOverrides(
          () => extractor.writeIndex(
            debugInfo: debugInfo(
              staticSymbols: const [
                ElfSymbolSpec(
                  name: 'a_table',
                  value: 0x2000,
                  size: 0x10,
                  type: ElfSymbolType.object,
                ),
                ElfSymbolSpec(name: 'zero_size', value: 0x1200, size: 0),
                ElfSymbolSpec(name: '', value: 0x1100, size: 0x10),
                ElfSymbolSpec(name: 'main', value: 0x1200, size: 0x40),
              ],
            ),
            output: output(),
            image: SymbolImage.release,
          ),
        );

        expect(
          index!.readAsBytesSync(),
          equals(
            encodeSbsymbols({
              SymbolImage.release: const [
                (start: 0x1200, size: 0x40, name: 'main'),
              ],
            }),
          ),
        );
      });

      test('creates the directory the index goes in', () {
        final target = output();
        expect(target.parent.existsSync(), isFalse);

        runWithOverrides(
          () => extractor.writeIndex(
            debugInfo: debugInfo(
              staticSymbols: const [
                ElfSymbolSpec(name: 'main', value: 0x1200, size: 0x40),
              ],
            ),
            output: target,
            image: SymbolImage.release,
          ),
        );

        expect(target.existsSync(), isTrue);
      });

      group('when the debug info names no functions', () {
        test('returns null and writes nothing', () {
          final target = output();

          expect(
            runWithOverrides(
              () => extractor.writeIndex(
                debugInfo: debugInfo(),
                output: target,
                image: SymbolImage.release,
              ),
            ),
            isNull,
          );
          expect(target.existsSync(), isFalse);
        });
      });

      group('when the debug info is a Mach-O dSYM', () {
        File fixture(String name) {
          final inPackage = File(p.join(fixturesDirectory, 'dsym', name));
          if (inPackage.existsSync()) return inPackage;
          return File(
            p.join(
              p.dirname(p.dirname(fixturesDirectory)),
              'packages',
              'shorebird_cli',
              'test',
              'fixtures',
              'dsym',
              name,
            ),
          );
        }

        Uint8List buildDwarfDsym({
          required int textVmaddr,
          required List<({String name, int lowPc, int size})> functions,
        }) {
          final strTable = BytesBuilder()..addByte(0);
          final nameOffsets = <int>[];
          for (final fn in functions) {
            nameOffsets.add(strTable.length);
            strTable
              ..add(utf8.encode(fn.name))
              ..addByte(0);
          }

          final abbrev = Uint8List.fromList([
            1, 0x2e, 0, // DW_TAG_subprogram
            0x03, 0x0e, // DW_AT_name, DW_FORM_strp
            0x11, 0x01, // DW_AT_low_pc, DW_FORM_addr
            0x12, 0x06, // DW_AT_high_pc, DW_FORM_data4
            0, 0,
            0,
          ]);

          final cuBody = BytesBuilder()
            ..add([4, 0, 0, 0, 0, 0, 8]); // v4, abbrev=0, addrSize=8
          for (var i = 0; i < functions.length; i++) {
            final fn = functions[i];
            final entry = Uint8List(1 + 4 + 8 + 4);
            entry[0] = 1;
            ByteData.sublistView(entry)
              ..setUint32(1, nameOffsets[i], Endian.little)
              ..setUint64(5, fn.lowPc, Endian.little)
              ..setUint32(13, fn.size, Endian.little);
            cuBody.add(entry);
          }
          final cuBytes = cuBody.takeBytes();
          final debugInfoBytes = Uint8List(4 + cuBytes.length)
            ..setRange(4, 4 + cuBytes.length, cuBytes);
          ByteData.sublistView(
            debugInfoBytes,
          ).setUint32(0, cuBytes.length, Endian.little);

          final bytes = MachOBuilder.buildThin(
            fileType: MachOFileType.dsym,
            textInstructions: const [],
            extraSections: [
              MachOSectionSpec(
                segname: '__TEXT',
                sectname: '__text',
                bytes: Uint8List(64),
                addr: textVmaddr,
                unbacked: true,
              ),
              MachOSectionSpec(
                segname: '__DWARF',
                sectname: '__debug_info',
                bytes: debugInfoBytes,
              ),
              MachOSectionSpec(
                segname: '__DWARF',
                sectname: '__debug_abbrev',
                bytes: abbrev,
              ),
              MachOSectionSpec(
                segname: '__DWARF',
                sectname: '__debug_str',
                bytes: strTable.takeBytes(),
              ),
            ],
          );

          // Patch __TEXT LC_SEGMENT_64.vmaddr (first command at offset 32).
          if (textVmaddr != 0) {
            ByteData.sublistView(
              bytes,
            ).setUint64(32 + 24, textVmaddr, Endian.little);
          }
          return bytes;
        }

        test('extracts DWARF subprograms from a real dSYM fixture', () {
          final index = runWithOverrides(
            () => extractor.writeIndex(
              debugInfo: fixture('with_debug_info.dwarf'),
              output: output(),
              image: SymbolImage.release,
            ),
          );

          expect(index, isNotNull);
          expect(
            index!.readAsBytesSync(),
            equals(
              encodeSbsymbols({
                SymbolImage.release: const [
                  (start: 0x2c8, size: 0x18, name: 'foo'),
                ],
              }),
            ),
          );
        });

        test('returns null when dSYM has no __debug_info section', () {
          final target = output();

          expect(
            runWithOverrides(
              () => extractor.writeIndex(
                debugInfo: fixture('no_debug_info.dwarf'),
                output: target,
                image: SymbolImage.release,
              ),
            ),
            isNull,
          );
          expect(target.existsSync(), isFalse);
        });

        test('subtracts non-zero __TEXT vmaddr for image-relative ranges', () {
          final dsymFile =
              File(
                p.join(workingDirectory.path, 'app.ios-arm64.symbols'),
              )..writeAsBytesSync(
                buildDwarfDsym(
                  textVmaddr: 0x100000000,
                  functions: const [
                    (name: 'main', lowPc: 0x100004000, size: 0x80),
                    (name: 'build', lowPc: 0x100004080, size: 0x40),
                  ],
                ),
              );

          final index = runWithOverrides(
            () => extractor.writeIndex(
              debugInfo: dsymFile,
              output: output(),
              image: SymbolImage.release,
            ),
          );

          expect(index, isNotNull);
          expect(
            index!.readAsBytesSync(),
            equals(
              encodeSbsymbols({
                SymbolImage.release: const [
                  (start: 0x4000, size: 0x80, name: 'main'),
                  (start: 0x4080, size: 0x40, name: 'build'),
                ],
              }),
            ),
          );
        });

        test('extracts DWARF subprograms from a fat Mach-O dSYM', () {
          final thin = buildDwarfDsym(
            textVmaddr: 0x100000000,
            functions: const [
              (name: 'main', lowPc: 0x100002000, size: 0x30),
            ],
          );
          final fatFile = File(
            p.join(workingDirectory.path, 'app.darwin-arm64.symbols'),
          )..writeAsBytesSync(MachOBuilder.buildFat([thin]));

          final index = runWithOverrides(
            () => extractor.writeIndex(
              debugInfo: fatFile,
              output: output(),
              image: SymbolImage.release,
            ),
          );

          expect(index, isNotNull);
          expect(
            index!.readAsBytesSync(),
            equals(
              encodeSbsymbols({
                SymbolImage.release: const [
                  (start: 0x2000, size: 0x30, name: 'main'),
                ],
              }),
            ),
          );
        });
      });

      group('when the debug info is neither an ELF nor a Mach-O', () {
        late File unreadable;

        setUp(() {
          unreadable = File(
            p.join(workingDirectory.path, 'app.ios-arm64.symbols'),
          )..writeAsStringSync('not a binary');
        });

        test('returns null and says so at --verbose', () {
          expect(
            runWithOverrides(
              () => extractor.writeIndex(
                debugInfo: unreadable,
                output: output(),
                image: SymbolImage.release,
              ),
            ),
            isNull,
          );
          verify(
            () => logger.detail(
              any(that: contains('is not readable as an ELF or Mach-O')),
            ),
          ).called(1);
        });
      });
    });

    group('compress', () {
      test('writes the gzipped source and returns it', () {
        final source = File(p.join(workingDirectory.path, 'app.symbols'))
          ..writeAsBytesSync(List<int>.filled(1024, 7));
        final destination = File(
          p.join(workingDirectory.path, 'out', 'app.symbols'),
        );

        final compressed = extractor.compress(
          source: source,
          destination: destination,
        );

        expect(compressed.path, equals(destination.path));
        expect(
          gzip.decode(compressed.readAsBytesSync()),
          equals(source.readAsBytesSync()),
        );
      });
    });
  });
}
