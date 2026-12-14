// cspell:words abbrev dsym dsyms dynsym ltmp sbsymbols stmt strp symtab vmaddr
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

    File debugInfo({
      List<ElfSymbolSpec> staticSymbols = const [],
      List<ElfSymbolSpec> dynamicSymbols = const [],
    }) =>
        File(p.join(workingDirectory.path, 'app.android-arm64.symbols'))
          ..writeAsBytesSync(
            ElfBuilder.build(
              symbols: dynamicSymbols,
              staticSymbols: staticSymbols,
            ),
          );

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

      group('when extracting SymbolImage.host from an ELF .so', () {
        test('extracts functions from .symtab when present', () {
          final index = runWithOverrides(
            () => extractor.writeIndex(
              debugInfo: debugInfo(
                staticSymbols: const [
                  ElfSymbolSpec(
                    name: 'Java_com_example_Native_init',
                    value: 0x2000,
                    size: 0x60,
                  ),
                ],
              ),
              output: output(),
              image: SymbolImage.host,
            ),
          );

          expect(index, isNotNull);
          expect(
            index!.readAsBytesSync(),
            equals(
              encodeSbsymbols({
                SymbolImage.host: const [
                  (
                    start: 0x2000,
                    size: 0x60,
                    name: 'Java_com_example_Native_init',
                  ),
                ],
              }),
            ),
          );
        });

        test('falls back to .dynsym for stripped host .so only', () {
          final strippedSo = debugInfo(
            dynamicSymbols: const [
              ElfSymbolSpec(
                name: 'Java_com_example_Native_run',
                value: 0x3000,
                size: 0x50,
              ),
            ],
          );

          final hostIndex = runWithOverrides(
            () => extractor.writeIndex(
              debugInfo: strippedSo,
              output: output(),
              image: SymbolImage.host,
            ),
          );
          expect(hostIndex, isNotNull);
          expect(
            hostIndex!.readAsBytesSync(),
            equals(
              encodeSbsymbols({
                SymbolImage.host: const [
                  (
                    start: 0x3000,
                    size: 0x50,
                    name: 'Java_com_example_Native_run',
                  ),
                ],
              }),
            ),
          );

          final releaseOut = File(
            p.join(workingDirectory.path, 'out', 'release.sbsymbols'),
          );
          expect(
            runWithOverrides(
              () => extractor.writeIndex(
                debugInfo: strippedSo,
                output: releaseOut,
                image: SymbolImage.release,
              ),
            ),
            isNull,
          );
        });
      });

      group('writeIndexes', () {
        test('combines release and host images into one SBSY v1 file', () {
          final releaseFile = File(p.join(workingDirectory.path, 'app.symbols'))
            ..writeAsBytesSync(
              ElfBuilder.build(
                staticSymbols: const [
                  ElfSymbolSpec(name: 'main', value: 0x1200, size: 0x40),
                ],
              ),
            );
          final hostFile = File(p.join(workingDirectory.path, 'host.so'))
            ..writeAsBytesSync(
              ElfBuilder.build(
                staticSymbols: const [
                  ElfSymbolSpec(name: 'hostInit', value: 0x2000, size: 0x30),
                ],
              ),
            );

          final index = runWithOverrides(
            () => extractor.writeIndexes(
              debugInfoByImage: {
                SymbolImage.release: releaseFile,
                SymbolImage.host: hostFile,
              },
              output: output(),
            ),
          );

          expect(index, isNotNull);
          expect(
            index!.readAsBytesSync(),
            equals(
              encodeSbsymbols({
                SymbolImage.release: const [
                  (start: 0x1200, size: 0x40, name: 'main'),
                ],
                SymbolImage.host: const [
                  (start: 0x2000, size: 0x30, name: 'hostInit'),
                ],
              }),
            ),
          );
        });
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
          int? textAddr,
          int textSize = 64,
          List<({String name, int lowPc, int size})> functions = const [],
          List<MachOSymbolSpec> symbols = const [],
          Uint8List? debugLine,
        }) {
          final strTable = BytesBuilder()..addByte(0);
          final nameOffsets = <int>[];
          for (final fn in functions) {
            nameOffsets.add(strTable.length);
            strTable
              ..add(utf8.encode(fn.name))
              ..addByte(0);
          }

          final hasLine = debugLine != null;
          final abbrev = Uint8List.fromList([
            if (hasLine) ...[
              1, 0x11, 1, // DW_TAG_compile_unit
              0x10, 0x17, // DW_AT_stmt_list, DW_FORM_sec_offset
              0, 0,
            ],
            if (hasLine) 2 else 1, 0x2e, 0, // DW_TAG_subprogram
            0x03, 0x0e, // DW_AT_name, DW_FORM_strp
            0x11, 0x01, // DW_AT_low_pc, DW_FORM_addr
            0x12, 0x06, // DW_AT_high_pc, DW_FORM_data4
            if (hasLine) ...[
              0x3a, 0x0b, // DW_AT_decl_file, DW_FORM_data1
              0x3b, 0x0b, // DW_AT_decl_line, DW_FORM_data1
            ],
            0, 0,
            0,
          ]);

          final cuBody = BytesBuilder()
            ..add([4, 0, 0, 0, 0, 0, 8]); // v4, abbrev=0, addrSize=8
          if (hasLine) {
            cuBody.add([1, 0, 0, 0, 0]); // CU abbrev 1, stmt_list = 0
          }
          for (var i = 0; i < functions.length; i++) {
            final fn = functions[i];
            final entry = Uint8List(1 + 4 + 8 + 4 + (hasLine ? 2 : 0));
            entry[0] = hasLine ? 2 : 1;
            ByteData.sublistView(entry)
              ..setUint32(1, nameOffsets[i], Endian.little)
              ..setUint64(5, fn.lowPc, Endian.little)
              ..setUint32(13, fn.size, Endian.little);
            if (hasLine) {
              entry[17] = 1; // decl_file = 1
              entry[18] = 42; // decl_line = 42
            }
            cuBody.add(entry);
          }
          if (hasLine) cuBody.addByte(0);
          final cuBytes = cuBody.takeBytes();
          final debugInfoBytes = Uint8List(4 + cuBytes.length)
            ..setRange(4, 4 + cuBytes.length, cuBytes);
          ByteData.sublistView(
            debugInfoBytes,
          ).setUint32(0, cuBytes.length, Endian.little);

          final bytes = MachOBuilder.buildThin(
            fileType: MachOFileType.dsym,
            textInstructions: const [],
            symbols: symbols,
            extraSections: [
              MachOSectionSpec(
                segname: '__TEXT',
                sectname: '__text',
                bytes: Uint8List(textSize),
                addr: textAddr ?? textVmaddr,
                unbacked: true,
              ),
              if (functions.isNotEmpty) ...[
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
              if (debugLine != null)
                MachOSectionSpec(
                  segname: '__DWARF',
                  sectname: '__debug_line',
                  bytes: debugLine,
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

        Uint8List buildDwarfV4DebugLine(String filePath) {
          final header = BytesBuilder()
            ..add([1, 1, 1, 251, 14, 1]) // standard v4 header fields, opBase=1
            ..addByte(0) // empty include_directories
            ..add(utf8.encode(filePath))
            ..add([0, 0, 0, 0, 0]); // nul, dirIdx=0, mtime=0, size=0, end=0
          final headerBytes = header.takeBytes();
          final body = BytesBuilder()
            ..add([4, 0]) // version = 4
            ..add(
              Uint8List(4)
                ..buffer.asByteData().setUint32(
                  0,
                  headerBytes.length,
                  Endian.little,
                ),
            )
            ..add(headerBytes);
          final bodyBytes = body.takeBytes();
          return Uint8List(4 + bodyBytes.length)
            ..buffer.asByteData().setUint32(0, bodyBytes.length, Endian.little)
            ..setRange(4, 4 + bodyBytes.length, bodyBytes);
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

        test(
          'falls back to LC_SYMTAB when dSYM has no __debug_info section',
          () {
            final index = runWithOverrides(
              () => extractor.writeIndex(
                debugInfo: fixture('no_debug_info.dwarf'),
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
          },
        );

        test(
          'returns null when dSYM has neither DWARF nor LC_SYMTAB symbols',
          () {
            final dsymFile = File(
              p.join(workingDirectory.path, 'empty.ios-arm64.symbols'),
            )..writeAsBytesSync(buildDwarfDsym(textVmaddr: 0x100000000));
            final target = output();

            expect(
              runWithOverrides(
                () => extractor.writeIndex(
                  debugInfo: dsymFile,
                  output: target,
                  image: SymbolImage.release,
                ),
              ),
              isNull,
            );
            expect(target.existsSync(), isFalse);
          },
        );

        test(
          'fills Dart AOT stubs from LC_SYMTAB without overlapping DWARF',
          () {
            const vmaddr = 0x100000000;
            final dsymFile =
                File(
                  p.join(workingDirectory.path, 'stubs.ios-arm64.symbols'),
                )..writeAsBytesSync(
                  buildDwarfDsym(
                    textVmaddr: vmaddr,
                    textAddr: vmaddr + 0x1000,
                    textSize: 0x200,
                    functions: const [
                      (name: 'main', lowPc: vmaddr + 0x1040, size: 0x80),
                    ],
                    symbols: const [
                      MachOSymbolSpec(
                        name: '_kDartIsolateSnapshotInstructions',
                        nValue: vmaddr + 0x1000,
                      ),
                      MachOSymbolSpec(
                        name: 'ltmp0',
                        nType: MachOSymbolType.nSect,
                        nValue: vmaddr + 0x1000,
                      ),
                      MachOSymbolSpec(
                        name: '_InvokeDartCode',
                        nValue: vmaddr + 0x1000,
                      ),
                      // Duplicate of DWARF `main`; DWARF wins.
                      MachOSymbolSpec(name: '_main', nValue: vmaddr + 0x1040),
                      MachOSymbolSpec(
                        name: '_CallToRuntime',
                        nValue: vmaddr + 0x10c0,
                      ),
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
                    (start: 0x1000, size: 0x40, name: 'InvokeDartCode'),
                    (start: 0x1040, size: 0x80, name: 'main'),
                    (start: 0x10c0, size: 0x140, name: 'CallToRuntime'),
                  ],
                }),
              ),
            );
          },
        );

        test('wires __debug_line into sanitized DWARF file:line names', () {
          const vmaddr = 0x100000000;
          final dsymFile =
              File(
                p.join(workingDirectory.path, 'lines.ios-arm64.symbols'),
              )..writeAsBytesSync(
                buildDwarfDsym(
                  textVmaddr: vmaddr,
                  textAddr: vmaddr + 0x4000,
                  textSize: 0x100,
                  functions: const [
                    (name: 'main', lowPc: vmaddr + 0x4000, size: 0x80),
                  ],
                  debugLine: buildDwarfV4DebugLine('package:app/main.dart'),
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
                  (
                    start: 0x4000,
                    size: 0x80,
                    name: 'main (package:app/main.dart:42)',
                  ),
                ],
              }),
            ),
          );
        });

        test('extracts Runner symbols under SymbolImage.host', () {
          const vmaddr = 0x100000000;
          final runnerFile = File(p.join(workingDirectory.path, 'Runner'))
            ..writeAsBytesSync(
              buildDwarfDsym(
                textVmaddr: vmaddr,
                textAddr: vmaddr + 0x2000,
                textSize: 0x100,
                symbols: const [
                  MachOSymbolSpec(
                    name: '-[AppDelegate application:didFinishLaunching:]',
                    nValue: vmaddr + 0x2000,
                  ),
                  MachOSymbolSpec(name: '_main', nValue: vmaddr + 0x2080),
                ],
              ),
            );

          final index = runWithOverrides(
            () => extractor.writeIndex(
              debugInfo: runnerFile,
              output: output(),
              image: SymbolImage.host,
            ),
          );

          expect(index, isNotNull);
          expect(
            index!.readAsBytesSync(),
            equals(
              encodeSbsymbols({
                SymbolImage.host: const [
                  (
                    start: 0x2000,
                    size: 0x80,
                    name: '-[AppDelegate application:didFinishLaunching:]',
                  ),
                  (start: 0x2080, size: 0x80, name: 'main'),
                ],
              }),
            ),
          );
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
