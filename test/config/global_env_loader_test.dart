import 'dart:io';

import 'package:dmtools/dmtools.dart';
import 'package:test/test.dart';

late Directory _tmpDir;

void main() {
  setUp(() {
    _tmpDir = Directory.systemTemp.createTempSync('dmtools_global_env_');
    PropertyReader.testIsolation = true;
    PropertyReader.testEnvironment.clear();
  });

  tearDown(() {
    PropertyReader.clearOverrides();
    PropertyReader.testIsolation = false;
    PropertyReader.testEnvironment.clear();
    if (_tmpDir.existsSync()) {
      _tmpDir.deleteSync(recursive: true);
    }
  });

  _testDirResolution();
  _testFileLoading();
  _testPropertyReaderFallback();
  _testSeedingHelpers();
}

void _testDirResolution() {
  group('resolveGlobalDmtoolsDir', () {
    test('returns null under testIsolation when DMTOOLS_INSTALL_DIR is unset',
        () {
      expect(
        resolveGlobalDmtoolsDir(
          env: {'HOME': '/Users/alice'},
          testIsolation: true,
        ),
        isNull,
      );
      expect(
        loadGlobalEnvFiles(
          env: {'HOME': '/Users/alice'},
          testIsolation: true,
        ),
        isEmpty,
      );
    });

    test('resolves HOME/.dmtools and USERPROFILE/.dmtools outside isolation',
        () {
      expect(
        resolveGlobalDmtoolsDir(
          env: {'HOME': '/Users/alice'},
          testIsolation: false,
        ),
        '/Users/alice/.dmtools',
      );
      expect(
        resolveGlobalDmtoolsDir(
          env: {'USERPROFILE': r'C:\Users\alice'},
          testIsolation: false,
        ),
        r'C:\Users\alice/.dmtools',
      );
      expect(
        resolveGlobalDmtoolsDir(env: const {}, testIsolation: false),
        isNull,
      );
    });
  });
}

void _testFileLoading() {
  group('loadGlobalEnvFiles', () {
    test('loads ~/.dmtools/env and ~/.dmtools/dmtools.env with precedence', () {
      final globalDir = Directory('${_tmpDir.path}/global')..createSync();
      File('${globalDir.path}/env').writeAsStringSync(
        'GLOBAL_ENV_ONLY=from-env\nSHARED_GLOBAL=from-env\n',
      );
      File('${globalDir.path}/dmtools.env').writeAsStringSync(
        'GLOBAL_DMTOOLS_ONLY=from-dmtools-env\nSHARED_GLOBAL=from-dmtools-env\n',
      );
      final loaded = loadGlobalEnvFiles(
        env: {'DMTOOLS_INSTALL_DIR': globalDir.path},
        testIsolation: true,
      );
      expect(loaded['GLOBAL_ENV_ONLY'], 'from-env');
      expect(loaded['GLOBAL_DMTOOLS_ONLY'], 'from-dmtools-env');
      expect(loaded['SHARED_GLOBAL'], 'from-dmtools-env');
    });

    test('skips non-regular files and unreadable UTF-8 files safely', () {
      final globalDir = Directory('${_tmpDir.path}/global_edge')..createSync();
      Directory('${globalDir.path}/env').createSync();
      File('${globalDir.path}/dmtools.env')
          .writeAsBytesSync(const <int>[0xFF, 0xFE, 0x00]);
      final loaded = loadGlobalEnvFiles(
        env: {'DMTOOLS_INSTALL_DIR': globalDir.path},
        testIsolation: true,
      );
      expect(loaded, isEmpty);
    });
  });
}

void _testPropertyReaderFallback() {
  group('PropertyReader global env fallback & precedence', () {
    test(
        'local dmtools.env and OS env win over global ~/.dmtools/{env,dmtools.env}',
        () {
      final globalDir = Directory('${_tmpDir.path}/home_dmtools')..createSync();
      File('${globalDir.path}/env').writeAsStringSync(
        'FROM_GLOBAL_ENV=global-env\nFROM_GLOBAL_BOTH=global-env\n'
        'OS_WINS=global-env\nLOCAL_WINS=global-env\n',
      );
      File('${globalDir.path}/dmtools.env').writeAsStringSync(
        'FROM_GLOBAL_BOTH=global-dmtools-env\nOS_WINS=global-dmtools-env\n'
        'LOCAL_WINS=global-dmtools-env\n',
      );
      final projectDir = Directory('${_tmpDir.path}/repo')..createSync();
      File('${projectDir.path}/dmtools.env')
          .writeAsStringSync('LOCAL_WINS=local-project\n');

      PropertyReader.testEnvironment['DMTOOLS_INSTALL_DIR'] = globalDir.path;
      PropertyReader.testEnvironment['OS_WINS'] = 'os-env-value';
      PropertyReader.testEnvironment['EMPTY_OS_KEY'] = '';

      final reader = PropertyReader(basePath: projectDir.path);
      expect(reader.getValue('FROM_GLOBAL_ENV'), 'global-env');
      expect(reader.getValue('FROM_GLOBAL_BOTH'), 'global-dmtools-env');
      expect(reader.getValue('OS_WINS'), 'os-env-value');
      expect(reader.getValue('LOCAL_WINS'), 'local-project');
      expect(reader.getValue('EMPTY_OS_KEY'), '');

      reader.resetForTesting();
      File('${globalDir.path}/env')
          .writeAsStringSync('EMPTY_OS_KEY=filled-by-global\n');
      expect(reader.getValue('EMPTY_OS_KEY'), 'filled-by-global');
    });
  });
}

void _testSeedingHelpers() {
  group('subprocess global env seeding helpers', () {
    test(
        'seedGlobalEnvDefaults preserves non-empty OS env and fills missing/empty',
        () {
      final target = <String, String>{
        'KEEP_ME': 'already-set',
        'EMPTY_ME': '',
      };
      seedGlobalEnvDefaults(target, const {
        'KEEP_ME': 'from-global',
        'EMPTY_ME': 'filled-from-global',
        'NEW_KEY': 'added-from-global',
      });
      expect(target['KEEP_ME'], 'already-set');
      expect(target['EMPTY_ME'], 'filled-from-global');
      expect(target['NEW_KEY'], 'added-from-global');
    });

    test('platformEnvironmentWithGlobalDefaults seeds isolated global dir', () {
      final globalDir = Directory('${_tmpDir.path}/plat_global')..createSync();
      File('${globalDir.path}/dmtools.env').writeAsStringSync(
        'DMTOOLS_PLAT_SEEDED_TEST_KEY=seeded-ok\n',
      );
      final merged = platformEnvironmentWithGlobalDefaults(
        testIsolation: true,
        isolatedEnv: {'DMTOOLS_INSTALL_DIR': globalDir.path},
      );
      expect(merged['DMTOOLS_PLAT_SEEDED_TEST_KEY'], 'seeded-ok');
      expect(merged['PATH'], isNotNull);
    });
  });
}
